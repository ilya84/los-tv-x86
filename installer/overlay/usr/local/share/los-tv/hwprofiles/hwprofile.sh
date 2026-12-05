#!/bin/sh
# hwprofile.sh - manage JSON hardware profiles and their selected state.
#
# S3/S4 spike: installs only under <root>/hwprofiles, writes
# <root>/hwprofile/state.json and keeps boot-guard state.  It never touches
# /boot, GRUB, slots, /system, sepolicy or boot properties, and never reboots.
#
# Usage:
#   sh hwprofile.sh --root DIR validate FILE
#   sh hwprofile.sh --root DIR install FILE [--force]
#   sh hwprofile.sh --root DIR list
#   sh hwprofile.sh --root DIR remove ID [--force]
#   sh hwprofile.sh --root DIR select ID|auto
#   sh hwprofile.sh --root DIR status
#   sh hwprofile.sh --root DIR rollback
#
# Boot guard (S4 CLI/state prototype; init hookup is a later step):
#   sh hwprofile.sh --root DIR boot-begin [--fingerprint FP]
#   sh hwprofile.sh --root DIR boot-ok
#   sh hwprofile.sh --root DIR boot-fail
#   sh hwprofile.sh --root DIR guard
#
# Layout:
#   DIR/hwprofiles/<id>/profile.json
#   DIR/hwprofiles/<id>/profile.sha256
#   DIR/hwprofile/state.json
#   DIR/hwprofile/backups/<id>/profile-<timestamp>.json
#   DIR/hwprofile/.lock                       (mkdir lock during writes)
#
# Exit: 0 ok, 1 validation/state error, 2 usage, 3 already installed.

set -u
umask 022

case "$0" in
    */*) _hwprofile_dir=${0%/*} ;;
    *) _hwprofile_dir=. ;;
esac
HWPROFILES_DIR=$(CDPATH= cd -- "$_hwprofile_dir" 2>/dev/null && pwd)
if [ -z "${HWPROFILES_DIR:-}" ]; then
    echo "hwprofile: cannot resolve script directory" >&2
    exit 1
fi
HWPROFILES_LIB_DIR="$HWPROFILES_DIR/lib"
. "$HWPROFILES_LIB_DIR/hwprofile_common.sh" || exit 1
tmpdir_init || exit 1

SCHEMA_FILE="$HWPROFILES_DIR/schema/hwprofile.schema.json"

ROOT=""
FORCE=0
BASE_OVERRIDE=""
KERNEL_OVERRIDE=""
FP_OVERRIDE=""
DEFAULT_BASE="23.2-rc2"

usage() {
    cat <<'EOF'
Usage: sh hwprofile.sh --root DIR <command> [args]

Commands:
  validate FILE       validate schema, required fields, base/kernel/actions
  install FILE [--force]
                      copy to DIR/hwprofiles/<id>/profile.json
                      (an existing profile is backed up; --force required)
  list                list installed profiles and integrity status
  remove ID [--force] remove a profile and repair state
  select ID|auto      pin a profile (override) or return to auto
  status              show current/override/attempts/last_ok/bad
  rollback            go back to previous/last_ok, else reset to auto

Boot guard (state simulation; not wired to init yet):
  boot-begin          attempts++, update last_fingerprint (warn on change)
  boot-ok [--current ID] attempts=0, last_ok=current (or ID)
  boot-fail           attempts++ (or consume boot-begin); at >=3 rollback
  guard               print previous/generic-safe if attempts>=3
  reset               clear current/override/attempts/bad/previous

Diagnostics:
  --base VERSION      target base for compatibility checks (default 23.2-rc2)
  --kernel ABI        override kernel ABI (default: uname -r on Android only)
  --fingerprint FP    override hardware fingerprint for boot-begin

DIR may be /metadata (real) or a sandbox such as /data/local/tmp/....
This tool does not change /boot, GRUB, slots, /system or boot properties.
EOF
}

p_err() {
    printf '%s\n' "$*" >&2
}

die() {
    p_err "hwprofile: $*"
    exit 1
}

if [ $# -lt 1 ]; then
    usage >&2
    exit 2
fi

while [ $# -gt 0 ]; do
    case "$1" in
        --root)
            [ $# -ge 2 ] || { p_err "--root requires a directory"; exit 2; }
            ROOT=$2
            shift 2
            ;;
        --force)
            FORCE=1
            shift
            ;;
        --base)
            [ $# -ge 2 ] || { p_err "--base requires a version"; exit 2; }
            BASE_OVERRIDE=$2
            shift 2
            ;;
        --kernel)
            [ $# -ge 2 ] || { p_err "--kernel requires an ABI"; exit 2; }
            KERNEL_OVERRIDE=$2
            shift 2
            ;;
        --fingerprint)
            [ $# -ge 2 ] || { p_err "--fingerprint requires a value"; exit 2; }
            FP_OVERRIDE=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            break
            ;;
        -*)
            p_err "unknown option: $1"
            usage >&2
            exit 2
            ;;
        *)
            break
            ;;
    esac
done

if [ -z "$ROOT" ]; then
    p_err "--root DIR is required (e.g. /metadata or a sandbox)"
    usage >&2
    exit 2
fi
case "$ROOT" in
    /) die "refusing to use / as root" ;;
    /boot|/boot/*) die "refusing to use /boot as root" ;;
    /system|/system/*) die "refusing to use /system as root" ;;
esac
ROOT=${ROOT%/}

CMD=${1:-}
[ $# -gt 0 ] && shift

TARGET_BASE=${BASE_OVERRIDE:-$DEFAULT_BASE}
TARGET_KERNEL=$KERNEL_OVERRIDE
if [ -z "$TARGET_KERNEL" ] && have getprop; then
    if [ -n "$(getprop ro.build.version.sdk 2>/dev/null)" ]; then
        TARGET_KERNEL=$(uname -r 2>/dev/null)
    fi
fi

PROFILEROOT="$ROOT/hwprofiles"
STATEDIR="$ROOT/hwprofile"
STATEFILE="$STATEDIR/state.json"
BACKUPDIR="$STATEDIR/backups"
LOCKDIR="$STATEDIR/.lock"
HWPROFILE_LOCK_HELD=0

cleanup_all() {
    if [ "${HWPROFILE_LOCK_HELD:-0}" -eq 1 ]; then
        rm -rf "$LOCKDIR" 2>/dev/null
        HWPROFILE_LOCK_HELD=0
    fi
    rm -f "$STATEFILE.tmp.$$" 2>/dev/null
    cleanup_tmpfiles
}
trap 'cleanup_all' EXIT INT TERM HUP

STATE_LOADED=0
ST_CURRENT=""
ST_OVERRIDE=""
ST_ATTEMPTS=0
ST_LAST_OK=""
ST_LAST_FP=""
ST_BAD=""
ST_PREVIOUS=""

resolve_root() {
    if [ -d "$ROOT" ]; then
        _rr=$(CDPATH= cd -- "$ROOT" 2>/dev/null && pwd)
        [ -n "$_rr" ] && ROOT=$_rr
        PROFILEROOT="$ROOT/hwprofiles"
        STATEDIR="$ROOT/hwprofile"
        STATEFILE="$STATEDIR/state.json"
        BACKUPDIR="$STATEDIR/backups"
        LOCKDIR="$STATEDIR/.lock"
    fi
}

lock_acquire() {
    mkdir -p "$STATEDIR" "$BACKUPDIR" 2>/dev/null || return 1
    if mkdir "$LOCKDIR" 2>/dev/null; then
        printf '%s\n' "$$" > "$LOCKDIR/pid" 2>/dev/null
        HWPROFILE_LOCK_HELD=1
        return 0
    fi
    # Recover a lock left by a dead process on the same device.
    if [ -r "$LOCKDIR/pid" ]; then
        _lp=$(cat "$LOCKDIR/pid" 2>/dev/null)
        case "$_lp" in
            ''|*[!0-9]*) _lp="" ;;
        esac
        if [ -n "$_lp" ] && ! kill -0 "$_lp" 2>/dev/null; then
            rm -rf "$LOCKDIR" 2>/dev/null
            if mkdir "$LOCKDIR" 2>/dev/null; then
                printf '%s\n' "$$" > "$LOCKDIR/pid" 2>/dev/null
                HWPROFILE_LOCK_HELD=1
                return 0
            fi
        fi
    fi
    return 1
}

state_write_defaults() {
    ST_CURRENT=""
    ST_OVERRIDE=""
    ST_ATTEMPTS=0
    ST_LAST_OK=""
    ST_LAST_FP=""
    ST_BAD=""
    ST_PREVIOUS=""
    state_write
}

state_write() {
    mkdir -p "$STATEDIR" 2>/dev/null || return 1
    _sw_tmp="$STATEFILE.tmp.$$"
    {
        printf '{\n'
        printf '  "schema": "los-tv.hwstate/1",\n'
        printf '  "current": "%s",\n' "$(json_escape "$ST_CURRENT")"
        printf '  "override": "%s",\n' "$(json_escape "$ST_OVERRIDE")"
        printf '  "attempts": %s,\n' "${ST_ATTEMPTS:-0}"
        printf '  "last_ok": "%s",\n' "$(json_escape "$ST_LAST_OK")"
        printf '  "last_fingerprint": "%s",\n' "$(json_escape "$ST_LAST_FP")"
        printf '  "bad": "%s",\n' "$(json_escape "$ST_BAD")"
        printf '  "previous": "%s"\n' "$(json_escape "$ST_PREVIOUS")"
        printf '}\n'
    } > "$_sw_tmp" 2>/dev/null || { rm -f "$_sw_tmp"; return 1; }
    chmod 644 "$_sw_tmp" 2>/dev/null
    mv "$_sw_tmp" "$STATEFILE" 2>/dev/null || { rm -f "$_sw_tmp"; return 1; }
    return 0
}

# invalidate_backend_cache - drop the previous boot's backend cache whenever
# the selected profile changes.  An explicit select/rollback is still applied
# by hwprofile-backend.sh through state.override; auto falls back to stock
# init.sh for one boot, then hwprofile-boot early writes a fresh cache.
invalidate_backend_cache() {
    rm -f "$STATEDIR/backend.env" "$STATEDIR/backend.env.tmp" 2>/dev/null || true
}

state_load() {
    [ "$STATE_LOADED" -eq 1 ] && return 0
    if [ ! -f "$STATEFILE" ]; then
        ST_CURRENT=""
        ST_OVERRIDE=""
        ST_ATTEMPTS=0
        ST_LAST_OK=""
        ST_LAST_FP=""
        ST_BAD=""
        ST_PREVIOUS=""
        STATE_LOADED=1
        return 0
    fi
    _sl_dump=$(make_tmpfile) || return 1
    if ! dump_json "$STATEFILE" "$_sl_dump" "$_sl_dump.err"; then
        p_err "invalid state.json: $(cat "$_sl_dump.err" 2>/dev/null)"
        return 1
    fi
    ST_CURRENT=$(jd_get "$_sl_dump" current)
    ST_OVERRIDE=$(jd_get "$_sl_dump" override)
    ST_ATTEMPTS=$(jd_get "$_sl_dump" attempts)
    ST_LAST_OK=$(jd_get "$_sl_dump" last_ok)
    ST_LAST_FP=$(jd_get "$_sl_dump" last_fingerprint)
    ST_BAD=$(jd_get "$_sl_dump" bad)
    ST_PREVIOUS=$(jd_get "$_sl_dump" previous)
    [ -n "$ST_ATTEMPTS" ] || ST_ATTEMPTS=0
    case "$ST_ATTEMPTS" in *[!0-9]*) ST_ATTEMPTS=0 ;; esac
    STATE_LOADED=1
    return 0
}

profile_metadata() {
    # profile_metadata FILE -> id version priority
    _pm_out=$(make_tmpfile) || return 1
    profile_check "$1" "$_pm_out" >/dev/null 2>&1
    _pm_id=$(profile_field "$_pm_out" ID)
    _pm_ver=$(profile_field "$_pm_out" VERSION)
    _pm_prio=$(profile_field "$_pm_out" PRIORITY)
    [ -n "$_pm_prio" ] || _pm_prio=0
    printf '%s %s %s\n' "$_pm_id" "$_pm_ver" "$_pm_prio"
}

# profile_compat FILE OUT - base/kernel compatibility for this target.
# Prints one error line and returns 1 on mismatch.
profile_compat() {
    _pc_file=$1
    _pc_out=$2
    _pc_id=$(profile_field "$_pc_out" ID)
    _pc_bmin=$(profile_field "$_pc_out" BASE_MIN)
    _pc_bmax=$(profile_field "$_pc_out" BASE_MAX)
    _pc_kabi=$(profile_field "$_pc_out" KERNEL_ABI)
    if ! base_in_range "$TARGET_BASE" "$_pc_bmin" "$_pc_bmax"; then
        printf 'base %s outside [%s, %s]\n' "$TARGET_BASE" "$_pc_bmin" "$_pc_bmax"
        return 1
    fi
    if [ "$_pc_id" != "generic-safe" ] && [ -n "$_pc_kabi" ] && [ -n "$TARGET_KERNEL" ]; then
        if ! kernel_matches "$_pc_kabi" "$TARGET_KERNEL"; then
            printf 'kernel ABI %s != %s\n' "$_pc_kabi" "$TARGET_KERNEL"
            return 1
        fi
    fi
    return 0
}

verify_installed() {
    # verify_installed ID: 0 ok, 1 missing/invalid/hash mismatch (reason in VI_REASON)
    VI_REASON=""
    _vi_id=$1
    case "$_vi_id" in
        ''|*[!a-z0-9-]*) VI_REASON="invalid id"; return 1 ;;
    esac
    _vi_dir="$PROFILEROOT/$_vi_id"
    _vi_file="$_vi_dir/profile.json"
    if [ ! -f "$_vi_file" ]; then
        VI_REASON="not installed"
        return 1
    fi
    if [ ! -f "$_vi_dir/profile.sha256" ]; then
        VI_REASON="profile.sha256 missing"
        return 1
    fi
    _vi_stored=$(cat "$_vi_dir/profile.sha256" 2>/dev/null)
    _vi_calc=$(hash_file "$_vi_file")
    if [ -z "$_vi_stored" ] || [ "$_vi_stored" != "$_vi_calc" ]; then
        VI_REASON="hash mismatch"
        return 1
    fi
    _vi_out=$(make_tmpfile) || { VI_REASON="tmpfile error"; return 1; }
    if ! profile_check "$_vi_file" "$_vi_out"; then
        VI_REASON="invalid: $(profile_error_summary "$_vi_out")"
        return 1
    fi
    return 0
}

# profile_ref_exists ID - installed external or built-in profile file present.
profile_ref_exists() {
    _pre_id=$1
    case "$_pre_id" in
        ''|auto) return 1 ;;
    esac
    [ -f "$PROFILEROOT/$_pre_id/profile.json" ] && return 0
    [ -f "$HWPROFILES_DIR/profiles/$_pre_id.json" ] && return 0
    return 1
}

# append_bad ID - add a failed profile to the space-separated bad list once.
append_bad() {
    _ab_id=$1
    [ -n "$_ab_id" ] || return 0
    [ "$_ab_id" = "auto" ] && return 0
    case " $ST_BAD " in
        *" $_ab_id "*) : ;;
        *) ST_BAD=$(printf '%s %s' "${ST_BAD:-}" "$_ab_id" | sed 's/^ //; s/[[:space:]]*$//') ;;
    esac
}

# guard_target - set GUARD_ID to previous if usable, else generic-safe.
guard_target() {
    GUARD_ID=""
    if [ -n "$ST_PREVIOUS" ] && [ "$ST_PREVIOUS" != "auto" ] && \
       [ "$ST_PREVIOUS" != "$ST_CURRENT" ] && profile_ref_exists "$ST_PREVIOUS"; then
        GUARD_ID=$ST_PREVIOUS
        return 0
    fi
    if profile_ref_exists "generic-safe"; then
        GUARD_ID="generic-safe"
        return 0
    fi
    return 1
}

write_hash() {
    _wh_file=$1
    _wh_side="$(dirname "$_wh_file")/profile.sha256"
    _wh_hash=$(hash_file "$_wh_file")
    [ -n "$_wh_hash" ] || return 1
    printf '%s\n' "$_wh_hash" > "$_wh_side.tmp.$$" 2>/dev/null || return 1
    chmod 644 "$_wh_side.tmp.$$" 2>/dev/null
    mv "$_wh_side.tmp.$$" "$_wh_side" 2>/dev/null
}

backup_existing() {
    # backup_existing ID -> prints backup path
    _be_id=$1
    _be_src="$PROFILEROOT/$_be_id/profile.json"
    _be_dir="$BACKUPDIR/$_be_id"
    mkdir -p "$_be_dir" 2>/dev/null || return 1
    _be_stamp=$(date -u +%Y%m%d-%H%M%S 2>/dev/null || date +%Y%m%d-%H%M%S)
    _be_dst="$_be_dir/profile-$_be_stamp.json"
    _be_n=1
    while [ -e "$_be_dst" ]; do
        _be_dst="$_be_dir/profile-$_be_stamp-$_be_n.json"
        _be_n=$((_be_n + 1))
    done
    cp "$_be_src" "$_be_dst" 2>/dev/null || return 1
    if [ -f "$PROFILEROOT/$_be_id/profile.sha256" ]; then
        cp "$PROFILEROOT/$_be_id/profile.sha256" "$_be_dst.sha256" 2>/dev/null
    fi
    printf '%s\n' "$_be_dst"
}

cmd_validate() {
    [ $# -ge 1 ] || { p_err "validate requires a profile file"; exit 2; }
    _cv_file=$1
    if [ ! -r "$_cv_file" ]; then
        p_err "cannot read profile: $_cv_file"
        exit 1
    fi
    _cv_out=$(make_tmpfile) || exit 1
    profile_check "$_cv_file" "$_cv_out"
    _cv_rc=$?
    if [ "$_cv_rc" -ne 0 ]; then
        _cv_id=$(profile_field "$_cv_out" ID)
        printf 'INVALID'
        [ -n "$_cv_id" ] && printf ' %s' "$_cv_id"
        printf '\n'
        awk -F '\t' '$1 == "ERROR" { msg = $0; sub(/^ERROR\t/, "", msg); print "  - " msg }' "$_cv_out"
        if [ "$_cv_rc" -eq 3 ]; then
            p_err "malformed JSON: $_cv_file"
        fi
        exit 1
    fi

    _cv_compat_err=$(profile_compat "$_cv_file" "$_cv_out")
    if [ -n "$_cv_compat_err" ]; then
        printf 'INCOMPATIBLE: %s\n  - %s\n' "$_cv_file" "$_cv_compat_err"
        exit 1
    fi

    _cv_id=$(profile_field "$_cv_out" ID)
    _cv_ver=$(profile_field "$_cv_out" VERSION)
    _cv_prio=$(profile_field "$_cv_out" PRIORITY)
    _cv_kabi=$(profile_field "$_cv_out" KERNEL_ABI)
    _cv_bmin=$(profile_field "$_cv_out" BASE_MIN)
    _cv_bmax=$(profile_field "$_cv_out" BASE_MAX)
    printf 'OK: id=%s version=%s priority=%s arch=x86_64 base=[%s,%s] target_base=%s kernel_abi=%s target_kernel=%s\n' \
        "$_cv_id" "$_cv_ver" "$_cv_prio" "$_cv_bmin" "$_cv_bmax" "$TARGET_BASE" \
        "${_cv_kabi:-unchecked}" "${TARGET_KERNEL:-unchecked}"
    if [ -n "$_cv_kabi" ] && [ -z "$TARGET_KERNEL" ] && [ "$_cv_id" != "generic-safe" ]; then
        printf 'warning: kernel_abi=%s declared but target kernel is unknown; not enforced (report/sample only)\n' \
            "$_cv_kabi"
    fi

    # Optional machine validation when python3 + jsonschema are available.
    # The shell validator above is the portable primary check.
    if [ -f "$SCHEMA_FILE" ] && have python3 && python3 -c 'import jsonschema' >/dev/null 2>&1; then
        if python3 - "$_cv_file" "$SCHEMA_FILE" <<'PY'
import json
import sys

try:
    import jsonschema
except ImportError:
    sys.exit(2)

with open(sys.argv[1], "r", encoding="utf-8") as fh:
    instance = json.load(fh)
with open(sys.argv[2], "r", encoding="utf-8") as fh:
    schema = json.load(fh)

validator = jsonschema.Draft202012Validator(schema)
errors = sorted(validator.iter_errors(instance), key=lambda e: list(e.path))
for err in errors:
    path = ".".join(str(p) for p in err.path) or "<root>"
    print("  - jsonschema: %s: %s" % (path, err.message))
sys.exit(1 if errors else 0)
PY
        then
            printf 'jsonschema: PASS\n'
        else
            _js_rc=$?
            if [ "$_js_rc" -eq 2 ]; then
                printf 'jsonschema: unavailable (shell validation only)\n'
            else
                printf 'jsonschema: FAILED\n'
                exit 1
            fi
        fi
    else
        printf 'jsonschema: unavailable (shell validation only)\n'
    fi
    exit 0
}

cmd_install() {
    [ $# -ge 1 ] || { p_err "install requires a profile file"; exit 2; }
    _ci_file=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --force) FORCE=1 ;;
            *) [ -z "$_ci_file" ] && _ci_file=$1 || die "unexpected argument: $1" ;;
        esac
        shift
    done
    [ -n "$_ci_file" ] || { p_err "install requires a profile file"; exit 2; }
    if [ ! -r "$_ci_file" ]; then
        p_err "cannot read profile: $_ci_file"
        exit 1
    fi

    _ci_out=$(make_tmpfile) || exit 1
    if ! profile_check "$_ci_file" "$_ci_out"; then
        printf 'INVALID: %s\n' "$_ci_file" >&2
        awk -F '\t' '$1 == "ERROR" { msg = $0; sub(/^ERROR\t/, "", msg); print "  - " msg }' "$_ci_out" >&2
        exit 1
    fi
    _ci_compat_err=$(profile_compat "$_ci_file" "$_ci_out")
    if [ -n "$_ci_compat_err" ]; then
        printf 'INCOMPATIBLE: %s\n  - %s\n' "$_ci_file" "$_ci_compat_err" >&2
        exit 1
    fi
    _ci_id=$(profile_field "$_ci_out" ID)
    _ci_ver=$(profile_field "$_ci_out" VERSION)
    [ -n "$_ci_id" ] || die "profile has no id"

    resolve_root
    mkdir -p "$PROFILEROOT" 2>/dev/null || die "cannot create $PROFILEROOT"
    lock_acquire || die "state lock is busy: $LOCKDIR"
    if [ -f "$STATEFILE" ]; then
        state_load || die "cannot read state.json"
    else
        state_write_defaults
    fi

    _ci_dir="$PROFILEROOT/$_ci_id"
    _ci_dst="$_ci_dir/profile.json"
    if [ -f "$_ci_dst" ]; then
        if [ "$FORCE" -ne 1 ]; then
            p_err "profile already installed: $_ci_id (use --force)"
            exit 3
        fi
        _ci_backup=$(backup_existing "$_ci_id") || die "cannot back up existing profile"
        printf 'backup: %s\n' "$_ci_backup"
    fi

    mkdir -p "$_ci_dir" 2>/dev/null || die "cannot create $_ci_dir"
    _ci_tmp="$_ci_dst.tmp.$$"
    cp "$_ci_file" "$_ci_tmp" 2>/dev/null || die "cannot copy profile to $_ci_tmp"
    chmod 644 "$_ci_tmp" 2>/dev/null
    mv "$_ci_tmp" "$_ci_dst" 2>/dev/null || die "cannot install profile"
    write_hash "$_ci_dst" || die "cannot write profile hash"
    printf 'installed %s %s -> %s\n' "$_ci_id" "$_ci_ver" "$_ci_dst"
    printf 'state: %s\n' "$STATEFILE"
    exit 0
}

cmd_list() {
    resolve_root
    _cl_state_ok=1
    if ! state_load; then
        _cl_state_ok=0
    fi
    _cl_count=0
    for _cl_dir in "$PROFILEROOT"/*/profile.json; do
        [ -f "$_cl_dir" ] || continue
        _cl_count=$((_cl_count + 1))
        _cl_id=$(basename "$(dirname "$_cl_dir")")
        _cl_meta=$(profile_metadata "$_cl_dir")
        _cl_ver=$(printf '%s' "$_cl_meta" | awk '{print $2}')
        _cl_prio=$(printf '%s' "$_cl_meta" | awk '{print $3}')
        if verify_installed "$_cl_id"; then
            _cl_integrity="hash=ok"
        else
            _cl_integrity="INVALID($VI_REASON)"
        fi
        _cl_mark=" "
        if [ "$_cl_state_ok" -eq 1 ] && [ "$ST_CURRENT" = "$_cl_id" ]; then
            _cl_mark="*"
        fi
        printf '%s %-20s version=%-8s priority=%-4s %s\n' \
            "$_cl_mark" "$_cl_id" "${_cl_ver:-?}" "${_cl_prio:-0}" "$_cl_integrity"
    done
    if [ "$_cl_count" -eq 0 ]; then
        printf 'no installed profiles under %s\n' "$PROFILEROOT"
    fi
    if [ "$_cl_state_ok" -eq 0 ]; then
        printf 'warning: state.json is invalid; run status/select to repair explicitly\n'
    fi
    exit 0
}

cmd_remove() {
    [ $# -ge 1 ] || { p_err "remove requires a profile id"; exit 2; }
    _cr_id=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --force) FORCE=1 ;;
            *) [ -z "$_cr_id" ] && _cr_id=$1 || die "unexpected argument: $1" ;;
        esac
        shift
    done
    [ -n "$_cr_id" ] || { p_err "remove requires a profile id"; exit 2; }
    case "$_cr_id" in
        ''|*[!a-z0-9-]*) die "invalid profile id: $_cr_id" ;;
    esac
    resolve_root
    _cr_dir="$PROFILEROOT/$_cr_id"
    [ -d "$_cr_dir" ] || die "profile not installed: $_cr_id"
    if [ "$FORCE" -ne 1 ]; then
        if [ -t 0 ]; then
            printf 'remove %s? [y/N] ' "$_cr_id"
            read -r _cr_ans
            case "$_cr_ans" in
                y|Y|yes|YES) : ;;
                *) printf 'cancelled\n'; exit 0 ;;
            esac
        else
            p_err "confirmation required; use --force"
            exit 2
        fi
    fi
    lock_acquire || die "state lock is busy: $LOCKDIR"
    state_load || die "cannot read state.json"
    rm -rf "$_cr_dir" || die "cannot remove $_cr_dir"
    [ "$ST_CURRENT" = "$_cr_id" ] && ST_CURRENT="auto"
    [ "$ST_OVERRIDE" = "$_cr_id" ] && ST_OVERRIDE=""
    [ "$ST_PREVIOUS" = "$_cr_id" ] && ST_PREVIOUS=""
    [ "$ST_LAST_OK" = "$_cr_id" ] && ST_LAST_OK=""
    state_write || die "cannot write state.json"
    invalidate_backend_cache
    printf 'removed %s\n' "$_cr_id"
    exit 0
}

cmd_select() {
    [ $# -ge 1 ] || { p_err "select requires an id or auto"; exit 2; }
    _cs_id=$1
    resolve_root
    mkdir -p "$PROFILEROOT" 2>/dev/null || die "cannot create $PROFILEROOT"
    lock_acquire || die "state lock is busy: $LOCKDIR"
    state_load || die "cannot read state.json"

    if [ "$_cs_id" = "auto" ]; then
        if [ "$ST_CURRENT" != "auto" ] && [ -n "$ST_CURRENT" ]; then
            ST_PREVIOUS=$ST_CURRENT
        fi
        ST_CURRENT="auto"
        ST_OVERRIDE=""
        ST_ATTEMPTS=0
        rm -f "$STATEDIR/.boot-in-progress" 2>/dev/null
        state_write || die "cannot write state.json"
        invalidate_backend_cache
        printf 'selected auto (override cleared)\n'
        exit 0
    fi

    case "$_cs_id" in
        ''|*[!a-z0-9-]*) die "invalid profile id: $_cs_id" ;;
    esac
    verify_installed "$_cs_id" || die "profile $_cs_id is not usable: $VI_REASON"
    if [ "$ST_CURRENT" != "$_cs_id" ] && [ -n "$ST_CURRENT" ] && [ "$ST_CURRENT" != "auto" ]; then
        ST_PREVIOUS=$ST_CURRENT
    fi
    ST_CURRENT=$_cs_id
    ST_OVERRIDE=$_cs_id
    ST_ATTEMPTS=0
    rm -f "$STATEDIR/.boot-in-progress" 2>/dev/null
    state_write || die "cannot write state.json"
    invalidate_backend_cache
    printf 'selected %s (override pinned; use "select auto" to clear)\n' "$_cs_id"
    exit 0
}

cmd_status() {
    resolve_root
    if [ ! -d "$ROOT" ]; then
        p_err "root does not exist: $ROOT"
        exit 1
    fi
    if [ -f "$STATEFILE" ]; then
        state_load || die "cannot read state.json"
        printf 'root: %s\n' "$ROOT"
        printf 'state: %s\n' "$STATEFILE"
    else
        printf 'root: %s\n' "$ROOT"
        printf 'state: missing (%s)\n' "$STATEFILE"
    fi
    printf 'current: %s\n' "${ST_CURRENT:-}"
    printf 'override: %s\n' "${ST_OVERRIDE:-}"
    printf 'attempts: %s\n' "${ST_ATTEMPTS:-0}"
    printf 'last_ok: %s\n' "${ST_LAST_OK:-}"
    printf 'last_fingerprint: %s\n' "${ST_LAST_FP:-}"
    printf 'bad: %s\n' "${ST_BAD:-}"
    printf 'previous: %s\n' "${ST_PREVIOUS:-}"
    if [ -f "$STATEDIR/.boot-in-progress" ]; then
        printf 'boot_in_progress: yes\n'
    else
        printf 'boot_in_progress: no\n'
    fi
    if [ "${ST_ATTEMPTS:-0}" -ge 3 ]; then
        if guard_target; then
            printf 'guard: %s\n' "$GUARD_ID"
        else
            printf 'guard: unavailable\n'
        fi
    else
        printf 'guard: inactive\n'
    fi

    _st_count=0
    _st_ids=""
    for _st_f in "$PROFILEROOT"/*/profile.json; do
        [ -f "$_st_f" ] || continue
        _st_count=$((_st_count + 1))
        _st_ids="$_st_ids $(basename "$(dirname "$_st_f")")"
    done
    printf 'installed (%s):%s\n' "$_st_count" "${_st_ids:- (none)}"

    if [ -n "${ST_CURRENT:-}" ] && [ "$ST_CURRENT" != "auto" ]; then
        if [ -f "$PROFILEROOT/$ST_CURRENT/profile.json" ]; then
            printf 'current_profile: present\n'
        elif [ -f "$HWPROFILES_DIR/profiles/$ST_CURRENT.json" ]; then
            printf 'current_profile: present (built-in)\n'
        else
            printf 'current_profile: MISSING\n'
        fi
    fi
    if [ -n "${ST_OVERRIDE:-}" ]; then
        if [ -f "$PROFILEROOT/$ST_OVERRIDE/profile.json" ]; then
            printf 'override_profile: present\n'
        elif [ -f "$HWPROFILES_DIR/profiles/$ST_OVERRIDE.json" ]; then
            printf 'override_profile: present (built-in)\n'
        else
            printf 'override_profile: MISSING\n'
        fi
    fi
    exit 0
}

cmd_rollback() {
    resolve_root
    mkdir -p "$PROFILEROOT" 2>/dev/null || die "cannot create $PROFILEROOT"
    lock_acquire || die "state lock is busy: $LOCKDIR"
    state_load || die "cannot read state.json"

    _rb_target=""
    _rb_old=$ST_CURRENT
    if [ -n "$ST_PREVIOUS" ] && [ "$ST_PREVIOUS" != "auto" ] && profile_ref_exists "$ST_PREVIOUS"; then
        _rb_target=$ST_PREVIOUS
    elif [ -n "$ST_LAST_OK" ] && [ "$ST_LAST_OK" != "$ST_CURRENT" ] && profile_ref_exists "$ST_LAST_OK"; then
        _rb_target=$ST_LAST_OK
    fi

    if [ -n "$_rb_target" ]; then
        ST_CURRENT=$_rb_target
        ST_OVERRIDE=$_rb_target
        if [ -n "$_rb_old" ] && [ "$_rb_old" != "auto" ] && [ "$_rb_old" != "$_rb_target" ]; then
            ST_PREVIOUS=$_rb_old
        else
            ST_PREVIOUS=""
        fi
        ST_ATTEMPTS=0
        rm -f "$STATEDIR/.boot-in-progress" 2>/dev/null
        state_write || die "cannot write state.json"
        invalidate_backend_cache
        printf 'rolled back to %s (override pinned; previous=%s)\n' "$_rb_target" "${ST_PREVIOUS:-none}"
        exit 0
    fi

    ST_CURRENT="auto"
    ST_OVERRIDE=""
    ST_PREVIOUS=""
    ST_ATTEMPTS=0
    rm -f "$STATEDIR/.boot-in-progress" 2>/dev/null
    state_write || die "cannot write state.json"
    invalidate_backend_cache
    printf 'no rollback target installed; state reset to auto\n'
    exit 0
}

cmd_boot_begin() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --fingerprint)
                [ $# -ge 2 ] || { p_err "--fingerprint requires a value"; exit 2; }
                FP_OVERRIDE=$2
                shift 2
                ;;
            *)
                die "unexpected argument for boot-begin: $1"
                ;;
        esac
    done
    resolve_root
    mkdir -p "$PROFILEROOT" "$STATEDIR" 2>/dev/null || die "cannot create $STATEDIR"
    lock_acquire || die "state lock is busy: $LOCKDIR"
    state_load || die "cannot read state.json"

    _bb_fp=$FP_OVERRIDE
    [ -n "$_bb_fp" ] || _bb_fp=$(hardware_fingerprint)
    if [ -n "$ST_LAST_FP" ] && [ -n "$_bb_fp" ] && [ "$ST_LAST_FP" != "$_bb_fp" ]; then
        printf 'warning: hardware changed: last_fingerprint=%s current=%s\n' \
            "$ST_LAST_FP" "$_bb_fp"
    fi
    ST_LAST_FP=$_bb_fp
    ST_ATTEMPTS=$((ST_ATTEMPTS + 1))
    : > "$STATEDIR/.boot-in-progress" 2>/dev/null
    state_write || die "cannot write state.json"
    printf 'boot-begin: attempts=%s fingerprint=%s\n' "$ST_ATTEMPTS" "${ST_LAST_FP:-unknown}"
    exit 0
}

cmd_boot_ok() {
    _bo_current=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --current)
                [ $# -ge 2 ] || { p_err "--current requires an id"; exit 2; }
                _bo_current=$2
                shift 2
                ;;
            *)
                die "unexpected argument for boot-ok: $1"
                ;;
        esac
    done
    resolve_root
    lock_acquire || die "state lock is busy: $LOCKDIR"
    state_load || die "cannot read state.json"
    _bo_old=$ST_ATTEMPTS
    ST_ATTEMPTS=0
    [ -n "$_bo_current" ] && ST_CURRENT=$_bo_current
    case "$ST_CURRENT" in
        ''|auto) ST_LAST_OK="" ;;
        *) ST_LAST_OK=$ST_CURRENT ;;
    esac
    rm -f "$STATEDIR/.boot-in-progress" 2>/dev/null
    state_write || die "cannot write state.json"
    printf 'boot-ok: attempts=%s->0 last_ok=%s\n' "$_bo_old" "${ST_LAST_OK:-none}"
    exit 0
}

cmd_boot_fail() {
    resolve_root
    mkdir -p "$STATEDIR" 2>/dev/null || die "cannot create $STATEDIR"
    lock_acquire || die "state lock is busy: $LOCKDIR"
    state_load || die "cannot read state.json"

    # boot-begin already counted this boot; otherwise count it here.
    if [ -f "$STATEDIR/.boot-in-progress" ]; then
        rm -f "$STATEDIR/.boot-in-progress" 2>/dev/null
    else
        ST_ATTEMPTS=$((ST_ATTEMPTS + 1))
    fi

    _bf_failed=$ST_CURRENT
    if [ "$ST_ATTEMPTS" -ge 3 ]; then
        if guard_target; then
            _bf_target=$GUARD_ID
            if [ -n "$_bf_failed" ] && [ "$_bf_failed" != "$_bf_target" ]; then
                append_bad "$_bf_failed"
            fi
            if [ "$ST_LAST_OK" = "$_bf_failed" ]; then
                ST_LAST_OK=""
            fi
            ST_CURRENT=$_bf_target
            ST_OVERRIDE=$_bf_target
            state_write || die "cannot write state.json"
            printf 'boot-fail: attempts=%s bad=%s rollback=%s (previous=%s)\n' \
                "$ST_ATTEMPTS" "${ST_BAD:-none}" "$ST_CURRENT" "${ST_PREVIOUS:-none}"
            exit 0
        fi
        ST_CURRENT="auto"
        ST_OVERRIDE=""
        ST_ATTEMPTS=0
        state_write || die "cannot write state.json"
        printf 'boot-fail: attempts>=3 but no previous/generic-safe; state reset to auto\n' >&2
        exit 1
    fi

    state_write || die "cannot write state.json"
    printf 'boot-fail: attempts=%s (guard at 3)\n' "$ST_ATTEMPTS"
    exit 0
}

cmd_guard() {
    resolve_root
    state_load || die "cannot read state.json"
    if [ "$ST_ATTEMPTS" -ge 3 ] && guard_target; then
        printf '%s\n' "$GUARD_ID"
        exit 0
    fi
    exit 1
}

cmd_reset() {
    resolve_root
    lock_acquire || die "state lock is busy: $LOCKDIR"
    state_load || die "cannot read state.json"
    ST_CURRENT=""
    ST_OVERRIDE=""
    ST_ATTEMPTS=0
    ST_LAST_OK=""
    ST_BAD=""
    ST_PREVIOUS=""
    rm -f "$STATEDIR/.boot-in-progress" 2>/dev/null
    state_write || die "cannot write state.json"
    printf 'reset: current/override/attempts/bad/previous cleared (last_fingerprint kept)\n'
    exit 0
}

case "$CMD" in
    validate) cmd_validate "$@" ;;
    install) cmd_install "$@" ;;
    list) cmd_list ;;
    remove) cmd_remove "$@" ;;
    select) cmd_select "$@" ;;
    status) cmd_status ;;
    rollback) cmd_rollback ;;
    boot-begin) cmd_boot_begin "$@" ;;
    boot-ok) cmd_boot_ok "$@" ;;
    boot-fail) cmd_boot_fail "$@" ;;
    guard) cmd_guard "$@" ;;
    reset) cmd_reset ;;
    ''|--help|-h) usage; exit 0 ;;
    *) p_err "unknown command: $CMD"; usage >&2; exit 2 ;;
esac
