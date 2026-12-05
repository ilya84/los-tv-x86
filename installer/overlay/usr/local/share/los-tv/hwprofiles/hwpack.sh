#!/system/bin/sh
# hwpack.sh - install/verify/mount external hardware packs (v1, SHA256 only).
#
# Usage:
#   sh hwpack.sh [--pack-root DIR] [--state-root DIR] verify FILE|ID
#   sh hwpack.sh [--pack-root DIR] [--state-root DIR] install FILE [--force]
#   sh hwpack.sh [--pack-root DIR] [--state-root DIR] list
#   sh hwpack.sh [--pack-root DIR] [--state-root DIR] remove ID [--force]
#   sh hwpack.sh [--pack-root DIR] [--state-root DIR] mount ID
#   sh hwpack.sh [--pack-root DIR] [--state-root DIR] unmount ID
#   sh hwpack.sh [--pack-root DIR] [--state-root DIR] status ID
#
# Packs live in /hw/packs (dedicated persistent volume on the cdrom
# container); profiles and state stay in /metadata.  The payload is mounted
# read-only at /mnt/hwpack/<id> for a profile's mount-pack action.  No
# /system, sepolicy, init.rc or scripts.  Signature is not implemented in
# v1: SHA256 + explicit install only.

set -u
umask 022

case "$0" in
    */*) _hp_dir=${0%/*} ;;
    *) _hp_dir=. ;;
esac
HWPROFILES_DIR=$(CDPATH= cd -- "$_hp_dir" 2>/dev/null && pwd)
[ -n "${HWPROFILES_DIR:-}" ] || { echo "hwpack: cannot resolve script directory" >&2; exit 1; }
HWPROFILES_LIB_DIR="$HWPROFILES_DIR/lib"
. "$HWPROFILES_LIB_DIR/hwprofile_common.sh" || exit 1
TMPDIR=${TMPDIR:-/tmp}
tmpdir_init || exit 1

PACK_ROOT=${HWPROFILE_PACK_ROOT:-/hw}
STATE_ROOT=${HWPROFILE_STATE_ROOT:-/metadata}
FORCE=0
MOUNT_BASE=/mnt/hwpack
BASE=${HWPROFILE_BASE:-23.2-rc2}
COMMAND=
ARG=
BUNDLE_TMP=
VALIDATE_MNT=
VALIDATE_LOOP=
MDUMP=

log() {
    printf 'hwpack: %s\n' "$*" >&2
    printf 'hwpack: %s\n' "$*" > /dev/kmsg 2>/dev/null || true
}
die() { log "$*"; exit 1; }

usage() {
    cat <<'EOF'
Usage: sh hwpack.sh [--pack-root DIR] [--state-root DIR] <command> [args]

  --pack-root DIR     pack volume (default: /hw, packs at DIR/packs)
  --state-root DIR    profile/state root (default: /metadata)

Commands:
  verify FILE|ID      validate manifest, payload hash and path allowlist
  install FILE        install pack under PACK_ROOT/packs/<id>
  list                list installed packs and hash status
  remove ID [--force] remove pack (unmount first)
  mount ID            mount payload.erofs read-only at /mnt/hwpack/<id>
  unmount ID          unmount pack payload
  status ID           show installed/mounted state
EOF
}

cleanup() {
    [ -n "${VALIDATE_MNT:-}" ] && umount "$VALIDATE_MNT" 2>/dev/null
    [ -n "${VALIDATE_LOOP:-}" ] && losetup -d "$VALIDATE_LOOP" 2>/dev/null
    [ -n "${BUNDLE_TMP:-}" ] && rm -rf "$BUNDLE_TMP" 2>/dev/null
}
trap cleanup EXIT HUP INT TERM

while [ $# -gt 0 ]; do
    case "$1" in
        --pack-root) [ $# -ge 2 ] || { usage >&2; exit 2; }; PACK_ROOT=$2; shift 2 ;;
        --state-root) [ $# -ge 2 ] || { usage >&2; exit 2; }; STATE_ROOT=$2; shift 2 ;;
        --root) [ $# -ge 2 ] || { usage >&2; exit 2; }; PACK_ROOT=$2; shift 2 ;;
        --force) FORCE=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) break ;;
    esac
done
[ $# -ge 1 ] || { usage >&2; exit 2; }
COMMAND=$1
shift
ARG=
while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=1 ;;
        *) [ -z "$ARG" ] && ARG=$1 ;;
    esac
    shift
done
case "$PACK_ROOT" in
    /) die "refusing to use / as pack root" ;;
    /boot|/boot/*|/system|/system/*) die "refusing to use $PACK_ROOT as pack root" ;;
esac
case "$STATE_ROOT" in
    /) die "refusing to use / as state root" ;;
    /boot|/boot/*|/system|/system/*) die "refusing to use $STATE_ROOT as state root" ;;
esac
PACK_ROOT=${PACK_ROOT%/}
STATE_ROOT=${STATE_ROOT%/}
PACKROOT="$PACK_ROOT/packs"

ensure_packroot() {
    # /hw is a bind mount of /mnt/cdrom/hw on the persistent cdrom
    # container.  Self-heal for existing installs and recovery: create the
    # backing directory and bind mount when possible.
    if [ "$PACK_ROOT" = "/hw" ] && ! grep -q " /hw " /proc/mounts 2>/dev/null; then
        mkdir -p /mnt/cdrom/hw/packs 2>/dev/null || true
        [ -d /hw ] || mkdir -p /hw 2>/dev/null || true
        mount none /mnt/cdrom/hw /hw bind 2>/dev/null || true
    fi
    mkdir -p "$PACKROOT" 2>/dev/null || return 1
    command -v restorecon >/dev/null 2>&1 && restorecon -R "$PACK_ROOT" >/dev/null 2>&1 || true
    return 0
}

sha_of() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

# alloc_loop - find a free loop device, tolerating the early-boot race where
# /dev/loop-control and the loop nodes are created after hwprofile-early.
alloc_loop() {
    _al_try=0
    while [ "$_al_try" -lt 10 ]; do
        _al=$(losetup -f 2>/dev/null) || _al=
        if [ -n "$_al" ]; then
            printf '%s\n' "$_al"
            return 0
        fi
        sleep 1 2>/dev/null || true
        _al_try=$((_al_try + 1))
    done
    return 1
}

get_field() { jd_get "$MDUMP" "$1"; }

parse_manifest() {
    _pm_manifest=$1
    [ -r "$_pm_manifest" ] || die "manifest not readable: $_pm_manifest"
    MDUMP="$HWPROFILES_TMPDIR/manifest.dump"
    _pm_err="$HWPROFILES_TMPDIR/manifest.err"
    dump_json "$_pm_manifest" "$MDUMP" "$_pm_err" || die "invalid manifest JSON: $(cat "$_pm_err" 2>/dev/null)"
    M_SCHEMA=$(get_field schema)
    M_ID=$(get_field id)
    M_VER=$(get_field version)
    M_ARCH=$(get_field arch)
    M_KERNEL=$(get_field kernel_abi)
    M_BASE_MIN=$(get_field base_min)
    M_BASE_MAX=$(get_field base_max)
    M_PAYLOAD_SHA=$(get_field payload_sha256)
    M_SIGNATURE=$(get_field signature)
    [ "$M_SCHEMA" = "los-tv.hwpack/1" ] || die "unsupported manifest schema: ${M_SCHEMA:-missing}"
    case "$M_ID" in ''|*[!a-z0-9-]*) die "invalid pack id: ${M_ID:-missing}" ;; esac
    [ -n "$M_VER" ] || die "manifest has no version"
    [ -n "$M_KERNEL" ] || die "manifest has no kernel_abi"
    [ -n "$M_BASE_MIN" ] && [ -n "$M_BASE_MAX" ] || die "manifest has no base range"
    [ -n "$M_PAYLOAD_SHA" ] || die "manifest has no payload_sha256"
    [ -n "$M_SIGNATURE" ] && log "warning: signature present but not verified in pack v1"
}

check_compat() {
    [ "$M_ARCH" = "x86_64" ] || die "unsupported arch: ${M_ARCH:-missing}"
    _k=$(uname -r 2>/dev/null | awk -F. '{print $1"."$2}')
    [ -n "$_k" ] || die "cannot determine kernel ABI"
    case "$M_KERNEL" in "$_k"|"$_k"-*) : ;; *) die "kernel_abi $M_KERNEL does not match $_k" ;; esac
    case "$BASE" in 23.2*) : ;; *) die "unsupported base: $BASE" ;; esac
    case "$M_BASE_MIN$M_BASE_MAX" in *23.2*) : ;; *) die "pack base range is not 23.2" ;; esac
    log "compat: base=$BASE kernel=$_k pack=[$M_BASE_MIN,$M_BASE_MAX]"
}

check_payload_hash() {
    _cph=$1
    _actual=$(sha_of "$_cph")
    [ -n "$_actual" ] || die "cannot hash payload"
    [ "$_actual" = "$M_PAYLOAD_SHA" ] || die "payload_sha256 mismatch: manifest=$M_PAYLOAD_SHA actual=$_actual"
}

mount_payload_ro() {
    _mp=$1
    VALIDATE_MNT="$HWPROFILES_TMPDIR/payload.mnt"
    mkdir -p "$VALIDATE_MNT" || die "cannot create $VALIDATE_MNT"
    VALIDATE_LOOP=$(alloc_loop) || die "no free loop device"
    # toybox losetup warns/returns 1 when the backing path is longer than
    # LO_NAME_SIZE (64 bytes) but still attaches the loop.  Let mount decide.
    losetup -r "$VALIDATE_LOOP" "$_mp" 2>/dev/null || true
    if ! mount -t erofs -o ro "$VALIDATE_LOOP" "$VALIDATE_MNT" 2>/dev/null; then
        losetup -d "$VALIDATE_LOOP" 2>/dev/null
        VALIDATE_LOOP=
        die "cannot mount payload (erofs)"
    fi
}

umount_payload_ro() {
    [ -n "${VALIDATE_MNT:-}" ] && umount "$VALIDATE_MNT" 2>/dev/null
    [ -n "${VALIDATE_LOOP:-}" ] && losetup -d "$VALIDATE_LOOP" 2>/dev/null
    VALIDATE_MNT=
    VALIDATE_LOOP=
}

check_payload_tree() {
    _root=$1
    for _e in "$_root"/*; do
        [ -e "$_e" ] || continue
        _b=${_e##*/}
        case "$_b" in firmware|lib|vendor) : ;; *) die "forbidden payload root: $_b" ;; esac
    done
    [ -z "$(find "$_root" -type l -print -quit 2>/dev/null)" ] || die "payload contains symlinks"
    [ -z "$(find "$_root" -path '*/selinux/*' -print -quit 2>/dev/null)" ] || die "payload contains selinux"
    [ -z "$(find "$_root" \( -name '*.sh' -o -name '*.py' -o -name '*.pl' -o -name 'init.rc' -o -name '*.rc' \) -print -quit 2>/dev/null)" ] || die "payload contains scripts/init files"
    if [ -d "$_root/lib" ]; then
        for _e in "$_root/lib"/*; do
            [ -e "$_e" ] || continue
            [ "${_e##*/}" = modules ] || die "payload lib/ only supports modules"
        done
    fi
    if [ -d "$_root/vendor" ]; then
        for _e in "$_root/vendor"/*; do
            [ -e "$_e" ] || continue
            case "${_e##*/}" in etc|bin|lib64) : ;; *) die "payload vendor/ allows etc,bin,lib64 only" ;; esac
        done
    fi
}

validate_payload() {
    _vp=$1
    check_payload_hash "$_vp"
    mount_payload_ro "$_vp"
    check_payload_tree "$VALIDATE_MNT"
    umount_payload_ro
}

extract_bundle() {
    _eb=$1
    BUNDLE_TMP="$TMPDIR/hwpack.$$"
    rm -rf "$BUNDLE_TMP" 2>/dev/null
    mkdir -p "$BUNDLE_TMP" || die "cannot create temp dir"
    if [ -d "$_eb" ]; then
        cp -a "$_eb"/. "$BUNDLE_TMP"/ 2>/dev/null || die "cannot copy bundle directory"
    else
        [ -r "$_eb" ] || die "cannot read bundle: $_eb"
        tar -tzf "$_eb" > "$BUNDLE_TMP.list" 2>/dev/null || die "bundle is not tar.gz"
        while IFS= read -r _p; do
            case "$_p" in /*|..|../*|*/../*|*\\*) die "unsafe bundle path: $_p" ;; esac
        done < "$BUNDLE_TMP.list"
        rm -f "$BUNDLE_TMP.list"
        tar -xzf "$_eb" -C "$BUNDLE_TMP" 2>/dev/null || die "cannot extract bundle"
        [ -z "$(find "$BUNDLE_TMP" -type l -print -quit 2>/dev/null)" ] || die "bundle contains symlinks"
    fi
    BUNDLE_MANIFEST=$(find "$BUNDLE_TMP" -name manifest.json -print -quit 2>/dev/null)
    BUNDLE_PAYLOAD=$(find "$BUNDLE_TMP" -name payload.erofs -print -quit 2>/dev/null)
    BUNDLE_PROFILE=$(find "$BUNDLE_TMP" -name profile.json -print -quit 2>/dev/null)
    BUNDLE_SUMS=$(find "$BUNDLE_TMP" -name SHA256SUMS -print -quit 2>/dev/null)
    [ -n "$BUNDLE_MANIFEST" ] || die "bundle has no manifest.json"
    [ -n "$BUNDLE_PAYLOAD" ] || die "bundle has no payload.erofs"
    if [ -n "$BUNDLE_SUMS" ]; then
        (cd "$BUNDLE_TMP" && sha256sum -c SHA256SUMS >/dev/null 2>&1) || die "SHA256SUMS check failed"
    fi
}

installed_manifest() {
    _im_id=$1
    printf '%s\n' "$PACKROOT/$_im_id/manifest.json"
}
installed_payload() {
    _ip_id=$1
    printf '%s\n' "$PACKROOT/$_ip_id/payload.erofs"
}

cmd_verify() {
    if [ -d "$ARG" ] || [ -f "$ARG" ]; then
        extract_bundle "$ARG"
        parse_manifest "$BUNDLE_MANIFEST"
        check_compat
        validate_payload "$BUNDLE_PAYLOAD"
        printf 'OK: id=%s version=%s payload=%s\n' "$M_ID" "$M_VER" "$M_PAYLOAD_SHA"
        return 0
    fi
    [ -n "$ARG" ] || die "verify requires FILE or ID"
    _m=$(installed_manifest "$ARG")
    _p=$(installed_payload "$ARG")
    parse_manifest "$_m"
    [ "$M_ID" = "$ARG" ] || die "manifest id mismatch: $M_ID != $ARG"
    check_compat
    check_payload_hash "$_p"
    mount_payload_ro "$_p"
    check_payload_tree "$VALIDATE_MNT"
    umount_payload_ro
    printf 'OK: id=%s version=%s\n' "$M_ID" "$M_VER"
}

cmd_install() {
    [ -n "$ARG" ] || die "install requires bundle"
    extract_bundle "$ARG"
    parse_manifest "$BUNDLE_MANIFEST"
    check_compat
    validate_payload "$BUNDLE_PAYLOAD"
    _profile_id=
    if [ -n "$BUNDLE_PROFILE" ]; then
        _pout=$(sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" validate "$BUNDLE_PROFILE" 2>&1) ||
            die "profile.json in pack is invalid: $_pout"
        _profile_id=$(printf '%s\n' "$_pout" | sed -n 's/^OK: id=\([a-z0-9-]*\).*/\1/p' | head -n 1)
        [ -n "$_profile_id" ] || die "cannot determine profile id from pack"
    fi

    ensure_packroot || die "cannot create pack root $PACKROOT"
    _dst="$PACKROOT/$M_ID"
    if [ -e "$_dst" ]; then
        [ "$FORCE" -eq 1 ] || die "pack already installed: $M_ID (use --force)"
        _bak="$PACKROOT/.backup"
        mkdir -p "$_bak" || die "cannot create backup dir"
        mv "$_dst" "$_bak/$M_ID-$(date +%Y%m%d-%H%M%S)" || die "cannot back up old pack"
    fi
    mkdir -p "$_dst" || die "cannot create $_dst"
    cp "$BUNDLE_MANIFEST" "$_dst/manifest.json" || die "cannot copy manifest"
    cp "$BUNDLE_PAYLOAD" "$_dst/payload.erofs" || die "cannot copy payload"
    [ -n "$BUNDLE_PROFILE" ] && cp "$BUNDLE_PROFILE" "$_dst/profile.json"
    [ -n "$BUNDLE_SUMS" ] && cp "$BUNDLE_SUMS" "$_dst/SHA256SUMS"
    chmod 644 "$_dst/manifest.json" "$_dst/payload.erofs" 2>/dev/null
    [ -f "$_dst/profile.json" ] && chmod 644 "$_dst/profile.json"

    if [ -n "$BUNDLE_PROFILE" ]; then
        if sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" install "$BUNDLE_PROFILE" --force >/dev/null 2>&1; then
            printf '%s\n' "$_profile_id" > "$_dst/profile.installed"
            log "profile installed from pack: $_profile_id (not selected)"
        else
            log "warning: profile from pack was not installed (see hwprofile.sh); pack remains"
        fi
    fi
    log "installed $M_ID $M_VER -> $_dst"
    printf 'installed %s %s -> %s\n' "$M_ID" "$M_VER" "$_dst"
}

cmd_list() {
    [ -d "$PACKROOT" ] || { printf 'no installed packs under %s\n' "$PACKROOT"; return 0; }
    _n=0
    for _m in "$PACKROOT"/*/manifest.json; do
        [ -f "$_m" ] || continue
        parse_manifest "$_m"
        _d=${_m%/manifest.json}
        _ok=hash=ok
        [ "$(sha_of "$_d/payload.erofs")" = "$M_PAYLOAD_SHA" ] || _ok="hash=BAD"
        printf '  %-24s version=%-10s %s\n' "$M_ID" "$M_VER" "$_ok"
        _n=$((_n + 1))
    done
    [ "$_n" -eq 0 ] && printf 'no installed packs under %s\n' "$PACKROOT"
    return 0
}

cmd_remove() {
    [ -n "$ARG" ] || die "remove requires ID"
    case "$ARG" in ''|*[!a-z0-9-]*) die "invalid pack id: $ARG" ;; esac
    [ -d "$PACKROOT/$ARG" ] || die "pack not installed: $ARG"
    [ "$FORCE" -eq 1 ] || die "confirmation required; use --force"
    cmd_unmount >/dev/null 2>&1 || true
    _pid=$(cat "$PACKROOT/$ARG/profile.installed" 2>/dev/null)
    if [ -n "$_pid" ]; then
        sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" remove "$_pid" --force >/dev/null 2>&1 || true
        log "profile removed with pack: $_pid"
    fi
    rm -rf "$PACKROOT/$ARG" || die "cannot remove pack"
    printf 'removed %s\n' "$ARG"
}

cmd_mount() {
    [ -n "$ARG" ] || die "mount requires ID"
    _m=$(installed_manifest "$ARG")
    _p=$(installed_payload "$ARG")
    [ -f "$_m" ] && [ -f "$_p" ] || die "pack not installed: $ARG"
    parse_manifest "$_m"
    check_payload_hash "$_p"
    mkdir -p "$MOUNT_BASE" 2>/dev/null || die "cannot create $MOUNT_BASE"
    _t="$MOUNT_BASE/$ARG"
    if grep -q " $_t " /proc/mounts 2>/dev/null; then
        printf 'mounted %s -> %s\n' "$ARG" "$_t"
        return 0
    fi
    mkdir -p "$_t" || die "cannot create $_t"
    _l=$(alloc_loop) || die "no free loop device"
    losetup -r "$_l" "$_p" 2>/dev/null || true
    if ! mount -t erofs -o ro "$_l" "$_t" 2>/dev/null; then
        losetup -d "$_l" 2>/dev/null
        die "cannot mount payload"
    fi
    printf '%s\n' "$_l" > "$PACKROOT/$ARG/mount.loop"
    printf '%s\n' "$_t" > "$PACKROOT/$ARG/mount.target"
    printf 'mounted %s -> %s\n' "$ARG" "$_t"
}

cmd_unmount() {
    [ -n "$ARG" ] || die "unmount requires ID"
    _pd="$PACKROOT/$ARG"
    _t=$(cat "$_pd/mount.target" 2>/dev/null || printf '%s\n' "$MOUNT_BASE/$ARG")
    if grep -q " $_t " /proc/mounts 2>/dev/null; then
        umount "$_t" 2>/dev/null || die "cannot unmount $_t"
    fi
    _l=$(cat "$_pd/mount.loop" 2>/dev/null)
    [ -n "$_l" ] && losetup -d "$_l" 2>/dev/null
    rm -f "$_pd/mount.loop" "$_pd/mount.target" 2>/dev/null
    printf 'unmounted %s\n' "$ARG"
}

cmd_status() {
    [ -n "$ARG" ] || die "status requires ID"
    _pd="$PACKROOT/$ARG"
    [ -d "$_pd" ] || die "pack not installed: $ARG"
    _m="$_pd/manifest.json"
    parse_manifest "$_m"
    printf 'id: %s\nversion: %s\npath: %s\npayload_sha256: %s\n' "$M_ID" "$M_VER" "$_pd" "$M_PAYLOAD_SHA"
    _t=$(cat "$_pd/mount.target" 2>/dev/null || printf '%s\n' "$MOUNT_BASE/$ARG")
    if grep -q " $_t " /proc/mounts 2>/dev/null; then
        printf 'mount: %s\n' "$_t"
    else
        printf 'mount: not mounted\n'
    fi
}

ensure_packroot >/dev/null 2>&1 || true

case "$COMMAND" in
    verify) cmd_verify ;;
    install) cmd_install ;;
    list) cmd_list ;;
    remove) cmd_remove ;;
    mount) cmd_mount ;;
    unmount) cmd_unmount ;;
    status) cmd_status ;;
    *) die "unknown command: $COMMAND" ;;
esac
exit 0
