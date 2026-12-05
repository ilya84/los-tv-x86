#!/bin/sh
# hwdetect.sh - detect hardware capabilities and choose a JSON hardware profile.
#
# S2/S4 spike: DRY-RUN ONLY.  This script never executes profile actions,
# never writes to /metadata, /boot, GRUB, slots or /system, and never reboots.
#
# Usage:
#   sh hwdetect.sh --report DIR [--profiles DIR] [--state DIR] [--json]
#   sh hwdetect.sh --live [--profiles DIR] [--state DIR] [--json]
#   sh hwdetect.sh --report DIR --force-profile ID
#   sh hwdetect.sh --report DIR --explain
#
# Input is a hwprobe report (manifest.json + hw.json) or a live collection
# via hwprobe.sh --out.  Output is human-readable or --json.
#
# Selector order (S4):
#   0. boot guard: state.json attempts >= 3 -> previous, else generic-safe
#   1. --force-profile / ro.boot.hwprofile / androidboot.hwprofile /
#      state.json override (external or built-in)
#   2. built-in profiles: <profiles>/<id>.json  (automatic)
#   3. generic-safe
# External <state>/hwprofiles/<id>/profile.json take part only through an
# explicit override/select; in automatic mode they are reported but not used.
#
# Exit: 0 selected, 1 error/no selection, 2 usage.

set -u

case "$0" in
    */*) _hwdetect_dir=${0%/*} ;;
    *) _hwdetect_dir=. ;;
esac
HWPROFILES_DIR=$(CDPATH= cd -- "$_hwdetect_dir" 2>/dev/null && pwd)
if [ -z "${HWPROFILES_DIR:-}" ]; then
    echo "hwdetect: cannot resolve script directory" >&2
    exit 1
fi
HWPROFILES_LIB_DIR="$HWPROFILES_DIR/lib"
. "$HWPROFILES_LIB_DIR/hwprofile_common.sh" || exit 1
tmpdir_init || exit 1

DEFAULT_BASE="23.2-rc2"
PROFILES_DIR="$HWPROFILES_DIR/profiles"
STATE_DIR=""
MODE=""
REPORT_DIR=""
FORCE_PROFILE=""
BASE_OVERRIDE=""
KERNEL_OVERRIDE=""
JSON_OUT=0
EXPLAIN=0
MINIMAL=0
SEEN_REPORT=0
SEEN_LIVE=0

usage() {
    cat <<'EOF'
Usage: sh hwdetect.sh --report DIR [options]
       sh hwdetect.sh --live [options]

  --report DIR       hwprobe report directory (manifest.json + hw.json)
  --live             run hwprobe.sh --out in a temp dir and parse it
  --minimal          with --live: fast boot probe (CPU/DMI/PCI/GPU/audio/
                     display/boot only; no dmesg/logcat/ACPI/firmware)
  --profiles DIR     built-in profiles (default: <scriptdir>/profiles)
  --state DIR        state root: DIR/hwprofiles/*/profile.json and
                     DIR/hwprofile/state.json (e.g. /metadata or a sandbox)
  --force-profile ID manual override for tests
  --json             machine-readable output
  --explain          show candidate accept/reject reasons (human output)
  --base VERSION     diagnostic override of base version (default from report)
  --kernel ABI       diagnostic override of running kernel ABI
  -h, --help         this help

hwdetect never executes actions and never writes state.
EOF
}

p_err() {
    printf '%s\n' "$*" >&2
}

while [ $# -gt 0 ]; do
    case "$1" in
        --report)
            [ $# -ge 2 ] || { p_err "--report requires a directory"; exit 2; }
            REPORT_DIR=$2
            MODE="report"
            SEEN_REPORT=1
            shift 2
            ;;
        --live)
            MODE="live"
            SEEN_LIVE=1
            shift
            ;;
        --minimal)
            MINIMAL=1
            shift
            ;;
        --profiles)
            [ $# -ge 2 ] || { p_err "--profiles requires a directory"; exit 2; }
            PROFILES_DIR=$2
            shift 2
            ;;
        --state)
            [ $# -ge 2 ] || { p_err "--state requires a directory"; exit 2; }
            STATE_DIR=$2
            shift 2
            ;;
        --force-profile)
            [ $# -ge 2 ] || { p_err "--force-profile requires an id"; exit 2; }
            FORCE_PROFILE=$2
            shift 2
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
        --json)
            JSON_OUT=1
            shift
            ;;
        --explain)
            EXPLAIN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            p_err "unknown argument: $1"
            usage >&2
            exit 2
            ;;
    esac
done

if [ "$SEEN_REPORT" -eq 1 ] && [ "$SEEN_LIVE" -eq 1 ]; then
    p_err "use either --report or --live"
    exit 2
fi
if [ "$MODE" = "" ]; then
    p_err "one of --report DIR or --live is required"
    usage >&2
    exit 2
fi
if [ "$MODE" = "report" ] && [ ! -d "$REPORT_DIR" ]; then
    p_err "report directory not found: $REPORT_DIR"
    exit 1
fi
if [ ! -d "$PROFILES_DIR" ]; then
    p_err "profiles directory not found: $PROFILES_DIR"
    exit 1
fi

LIVE_TMP=""
trap 'if [ -n "${LIVE_TMP:-}" ]; then rm -rf "$LIVE_TMP"; fi; cleanup_tmpfiles' EXIT INT TERM HUP

# ---------- live collection ----------

if [ "$MODE" = "live" ]; then
    if [ ! -r "$HWPROFILES_DIR/hwprobe.sh" ]; then
        p_err "--live requires hwprobe.sh next to hwdetect.sh"
        exit 1
    fi
    if have mktemp; then
        LIVE_TMP=$(mktemp -d "$TMPDIR/hwdetect-live.XXXXXX" 2>/dev/null) || LIVE_TMP=""
    fi
    if [ -z "$LIVE_TMP" ]; then
        LIVE_TMP="$TMPDIR/hwdetect-live.$$"
        mkdir -p "$LIVE_TMP" 2>/dev/null || {
            p_err "cannot create temp directory: $LIVE_TMP"
            exit 1
        }
    fi
    if [ "$MINIMAL" -eq 1 ] && [ -r "$HWPROFILES_DIR/hwprobe-boot.sh" ]; then
        sh "$HWPROFILES_DIR/hwprobe-boot.sh" --out "$LIVE_TMP" \
            > "$LIVE_TMP/hwprobe.out" 2> "$LIVE_TMP/hwprobe.err"
    elif [ "$MINIMAL" -eq 1 ]; then
        sh "$HWPROFILES_DIR/hwprobe.sh" --out "$LIVE_TMP" --minimal \
            > "$LIVE_TMP/hwprobe.out" 2> "$LIVE_TMP/hwprobe.err"
    else
        sh "$HWPROFILES_DIR/hwprobe.sh" --out "$LIVE_TMP" \
            > "$LIVE_TMP/hwprobe.out" 2> "$LIVE_TMP/hwprobe.err"
    fi
    if [ $? -ne 0 ]; then
        p_err "hwprobe failed:"
        cat "$LIVE_TMP/hwprobe.err" >&2
        exit 1
    fi
    REPORT_DIR=""
    for _ld in "$LIVE_TMP"/hwreport-*; do
        [ -d "$_ld" ] && REPORT_DIR=$_ld
    done
    if [ -z "$REPORT_DIR" ] || [ ! -d "$REPORT_DIR" ]; then
        p_err "hwprobe did not create a report directory under $LIVE_TMP"
        exit 1
    fi
fi

# Allow passing the parent of a single unpacked hwreport-* directory.
if [ ! -f "$REPORT_DIR/manifest.json" ]; then
    _found=""
    _count=0
    for _rd in "$REPORT_DIR"/*; do
        [ -d "$_rd" ] || continue
        if [ -f "$_rd/manifest.json" ]; then
            _found=$_rd
            _count=$((_count + 1))
        fi
    done
    if [ "$_count" -eq 1 ]; then
        REPORT_DIR=$_found
    fi
fi
MANIFEST="$REPORT_DIR/manifest.json"
HW_JSON="$REPORT_DIR/hw.json"
if [ ! -r "$MANIFEST" ]; then
    p_err "manifest.json not found in report: $REPORT_DIR"
    exit 1
fi

MANIFEST_DUMP=$(make_tmpfile) || exit 1
if ! dump_json "$MANIFEST" "$MANIFEST_DUMP" "$MANIFEST_DUMP.err"; then
    p_err "invalid manifest.json: $(cat "$MANIFEST_DUMP.err" 2>/dev/null)"
    exit 1
fi
HW_DUMP=""
HAVE_HW=0
if [ -r "$HW_JSON" ]; then
    HW_DUMP=$(make_tmpfile) || exit 1
    if ! dump_json "$HW_JSON" "$HW_DUMP" "$HW_DUMP.err"; then
        p_err "invalid hw.json: $(cat "$HW_DUMP.err" 2>/dev/null)"
        exit 1
    fi
    HAVE_HW=1
fi

# ---------- report data ----------

WARNINGS=$(make_tmpfile) || exit 1
CAPS_FILE=$(make_tmpfile) || exit 1
MISSING_FILE=$(make_tmpfile) || exit 1
CANDIDATES=$(make_tmpfile) || exit 1
SEEN_IDS=$(make_tmpfile) || exit 1

warn() {
    printf '%s\n' "$*" >> "$WARNINGS"
}

FINGERPRINT=$(jd_get "$MANIFEST_DUMP" fingerprint)
BASE=$(jd_get "$MANIFEST_DUMP" base)
if [ -z "$BASE" ]; then
    BASE=$DEFAULT_BASE
    warn "manifest.base missing; assuming $DEFAULT_BASE"
fi
[ -n "$BASE_OVERRIDE" ] && BASE=$BASE_OVERRIDE

if [ -n "$STATE_DIR" ] && [ ! -d "$STATE_DIR" ]; then
    warn "state directory not found: $STATE_DIR"
fi

SYNTHETIC=0
if [ "$(jd_get "$MANIFEST_DUMP" synthetic)" = "true" ]; then
    SYNTHETIC=1
    warn "synthetic fixture: not a hardware test"
fi

BUILD_KIND=$(jd_get "$MANIFEST_DUMP" build.kind)
BUILD_KERNEL=$(jd_get "$MANIFEST_DUMP" build.kernel)
MANIFEST_KERNEL_ABI=$(jd_get "$MANIFEST_DUMP" kernel_abi)
if [ -z "$MANIFEST_KERNEL_ABI" ]; then
    MANIFEST_KERNEL_ABI=$(jd_get "$MANIFEST_DUMP" build.kernel_abi)
fi
if [ -z "$MANIFEST_KERNEL_ABI" ] && [ "$HAVE_HW" -eq 1 ]; then
    MANIFEST_KERNEL_ABI=$(jd_get "$HW_DUMP" kernel.abi)
fi
if [ -z "$BUILD_KERNEL" ] && [ "$HAVE_HW" -eq 1 ]; then
    BUILD_KERNEL=$(jd_get "$HW_DUMP" kernel.release)
    BUILD_KIND=$(jd_get "$HW_DUMP" kernel.kind)
fi

if [ -n "$KERNEL_OVERRIDE" ]; then
    KERNEL_ABI=$KERNEL_OVERRIDE
    KERNEL_NOTE=""
elif [ -n "$MANIFEST_KERNEL_ABI" ]; then
    KERNEL_ABI=$MANIFEST_KERNEL_ABI
    KERNEL_NOTE=""
elif [ "$MODE" = "live" ]; then
    KERNEL_ABI=$(uname -r 2>/dev/null)
    KERNEL_NOTE=""
elif [ -n "$BUILD_KERNEL" ] && [ "$BUILD_KIND" = "android" ]; then
    KERNEL_ABI=$BUILD_KERNEL
    KERNEL_NOTE=""
else
    KERNEL_ABI=""
    if [ -n "$BUILD_KERNEL" ]; then
        KERNEL_NOTE="kernel $BUILD_KERNEL is the report collector host; kernel_abi not enforced"
    else
        KERNEL_NOTE="kernel ABI not present in report; kernel_abi not checked"
    fi
fi
[ -n "$KERNEL_NOTE" ] && warn "$KERNEL_NOTE"

# Capabilities: manifest.capabilities as-is when present, otherwise derive
# from hw.json (S2 contract; do not guess from ro.hardware).
if jd_has "$MANIFEST_DUMP" capabilities; then
    jd_array "$MANIFEST_DUMP" capabilities | sed '/^$/d' | sort -u > "$CAPS_FILE"
else
    if [ "$HAVE_HW" -eq 0 ]; then
        warn "manifest.capabilities missing and hw.json not available"
    else
        _gpu_n=$(jd_count "$HW_DUMP" gpu)
        [ -n "$_gpu_n" ] || _gpu_n=0
        _i=0
        while [ "$_i" -lt "$_gpu_n" ]; do
            _drv=$(jd_get "$HW_DUMP" "gpu.$_i.driver")
            case "$_drv" in
                radeon) add_cap_file "$CAPS_FILE" "gpu.radeon" ;;
                i915|xe) add_cap_file "$CAPS_FILE" "gpu.intel" ;;
                amdgpu) add_cap_file "$CAPS_FILE" "gpu.amdgpu" ;;
                virtio_gpu|virtio-pci) add_cap_file "$CAPS_FILE" "gpu.virtio" ;;
                nouveau) add_cap_file "$CAPS_FILE" "gpu.nouveau" ;;
                vmwgfx) add_cap_file "$CAPS_FILE" "gpu.vmwgfx" ;;
                bochs) add_cap_file "$CAPS_FILE" "gpu.bochs" ;;
                mgag200) add_cap_file "$CAPS_FILE" "gpu.mgag200" ;;
                simpledrm) add_cap_file "$CAPS_FILE" "gpu.simpledrm" ;;
                "") : ;;
                *) add_cap_file "$CAPS_FILE" "gpu.$_drv" ;;
            esac
            _i=$((_i + 1))
        done

        _sse=$(jd_get "$HW_DUMP" cpu.sse4_2)
        case "$_sse" in
            true) add_cap_file "$CAPS_FILE" "cpu.sse4_2" ;;
            false) add_cap_file "$CAPS_FILE" "cpu.no_sse4_2" ;;
        esac

        for _alist in audio sound_cards; do
            _an=$(jd_count "$HW_DUMP" "$_alist")
            [ -n "$_an" ] || _an=0
            _i=0
            while [ "$_i" -lt "$_an" ]; do
                _adrv=$(jd_get "$HW_DUMP" "$_alist.$_i.driver")
                _aid=$(jd_get "$HW_DUMP" "$_alist.$_i.id")
                case "$_adrv" in
                    snd_hda_intel) add_cap_file "$CAPS_FILE" "audio.hda" ;;
                    snd_usb_audio) add_cap_file "$CAPS_FILE" "audio.usb" ;;
                    virtio*|snd_virtio*) add_cap_file "$CAPS_FILE" "audio.virtio" ;;
                esac
                case "$_aid" in
                    *[Hh][Dd][Mm][Ii]*) add_cap_file "$CAPS_FILE" "audio.hdmi" ;;
                esac
                _i=$((_i + 1))
            done
        done

        _dn=$(jd_count "$HW_DUMP" display)
        [ -n "$_dn" ] || _dn=0
        _i=0
        while [ "$_i" -lt "$_dn" ]; do
            _dstatus=$(jd_get "$HW_DUMP" "display.$_i.status")
            _dconn=$(jd_get "$HW_DUMP" "display.$_i.connector")
            if [ "$_dstatus" = "connected" ]; then
                case "$_dconn" in
                    HDMI*|*HDMI*) add_cap_file "$CAPS_FILE" "display.hdmi" ;;
                    DP*|*DisplayPort*) add_cap_file "$CAPS_FILE" "display.dp" ;;
                    VGA*|*VGA*) add_cap_file "$CAPS_FILE" "display.vga" ;;
                    DVI*|*DVI*) add_cap_file "$CAPS_FILE" "display.dvi" ;;
                    eDP*|*eDP*) add_cap_file "$CAPS_FILE" "display.edp" ;;
                esac
            fi
            _i=$((_i + 1))
        done

        if [ "$(jd_get "$HW_DUMP" boot.uefi)" = "true" ]; then
            add_cap_file "$CAPS_FILE" "boot.uefi"
        fi
        sort -u "$CAPS_FILE" > "$CAPS_FILE.sorted" && mv "$CAPS_FILE.sorted" "$CAPS_FILE"
    fi
fi

# Compatibility for reports produced before a capability existed: derive
# factual PCI-based capabilities from hw.json even if manifest.capabilities
# is present.  This never guesses from ro.hardware.
if [ "$HAVE_HW" -eq 1 ]; then
    _gpu_n=$(jd_count "$HW_DUMP" gpu)
    [ -n "$_gpu_n" ] || _gpu_n=0
    _i=0
    while [ "$_i" -lt "$_gpu_n" ]; do
        _pci=$(jd_get "$HW_DUMP" "gpu.$_i.pci")
        case "$_pci" in
            8086:0f31|8086:0f32|8086:0f33)
                add_cap_file "$CAPS_FILE" "gpu.intel.baytrail"
                ;;
        esac
        _i=$((_i + 1))
    done

    # Recovery/live probes have PCI data even when no DRM driver is loaded.
    # Classify the display controllers by PCI ID so the report can choose the
    # same profile as a normal boot instead of falling back to generic-safe.
    _pn=$(jd_count "$HW_DUMP" pci)
    [ -n "$_pn" ] || _pn=0
    _i=0
    while [ "$_i" -lt "$_pn" ]; do
        _pclass=$(jd_get "$HW_DUMP" "pci.$_i.class")
        _ppci=$(jd_get "$HW_DUMP" "pci.$_i.pci")
        case "$_pclass" in
            0x03*)
                case "$_ppci" in
                    1002:9836|1002:9807)
                        add_cap_file "$CAPS_FILE" "gpu.radeon" ;;
                    1002:*)
                        add_cap_file "$CAPS_FILE" "gpu.amd" ;;
                    8086:0f31|8086:0f32|8086:0f33)
                        add_cap_file "$CAPS_FILE" "gpu.intel"
                        add_cap_file "$CAPS_FILE" "gpu.intel.baytrail" ;;
                    8086:*)
                        add_cap_file "$CAPS_FILE" "gpu.intel" ;;
                    1af4:*)
                        add_cap_file "$CAPS_FILE" "gpu.virtio" ;;
                    10de:*)
                        add_cap_file "$CAPS_FILE" "gpu.nouveau" ;;
                    15ad:*)
                        add_cap_file "$CAPS_FILE" "gpu.vmwgfx" ;;
                    1234:*)
                        add_cap_file "$CAPS_FILE" "gpu.bochs" ;;
                    102b:*)
                        add_cap_file "$CAPS_FILE" "gpu.mgag200" ;;
                esac
                ;;
            0x0401*|0x0403*)
                add_cap_file "$CAPS_FILE" "audio.hda" ;;
        esac
        _i=$((_i + 1))
    done
    sort -u "$CAPS_FILE" > "$CAPS_FILE.sorted" && mv "$CAPS_FILE.sorted" "$CAPS_FILE"
fi

if [ "$HAVE_HW" -eq 1 ] && jd_has "$HW_DUMP" missing; then
    jd_array "$HW_DUMP" missing | sed '/^$/d' | sort -u > "$MISSING_FILE"
elif jd_has "$MANIFEST_DUMP" missing; then
    jd_array "$MANIFEST_DUMP" missing | sed '/^$/d' | sort -u > "$MISSING_FILE"
fi
while IFS= read -r _miss; do
    [ -n "$_miss" ] || continue
    warn "missing: $_miss"
done < "$MISSING_FILE"

# Critical data: no CPU ISA capability or no GPU capability -> only safe.
CRITICAL=""
if ! grep -Eq '^cpu\.(sse4_2|no_sse4_2)$' "$CAPS_FILE" 2>/dev/null; then
    CRITICAL="cpu"
fi
if ! grep -Eq '^gpu\.' "$CAPS_FILE" 2>/dev/null; then
    if [ -n "$CRITICAL" ]; then
        CRITICAL="$CRITICAL gpu"
    else
        CRITICAL="gpu"
    fi
fi
if [ -n "$CRITICAL" ]; then
    warn "critical data missing: $CRITICAL; only generic-safe allowed"
fi

# ---------- fingerprint fallback ----------

if [ -z "$FINGERPRINT" ]; then
    if [ "$HAVE_HW" -eq 1 ]; then
        _fv=$(jd_get "$HW_DUMP" dmi.board_vendor)
        _fn=$(jd_get "$HW_DUMP" dmi.board_name)
        [ -n "$_fv" ] || _fv="unknown"
        [ -n "$_fn" ] || _fn="unknown"
        _fv=$(printf '%s' "$_fv" | tr ' ;:' '___')
        _fn=$(printf '%s' "$_fn" | tr ' ;:' '___')
        _pci_raw=$(make_tmpfile)
        _pn=$(jd_count "$HW_DUMP" pci)
        [ -n "$_pn" ] || _pn=0
        _i=0
        while [ "$_i" -lt "$_pn" ]; do
            _pclass=$(jd_get "$HW_DUMP" "pci.$_i.class")
            _ppci=$(jd_get "$HW_DUMP" "pci.$_i.pci")
            case "$_pclass" in
                0x03*|0x04*|0x02*)
                    [ -n "$_ppci" ] && printf '%s:%s\n' "$_pclass" "$_ppci" >> "$_pci_raw"
                    ;;
            esac
            _i=$((_i + 1))
        done
        _pci_sum=$(sort -u "$_pci_raw" 2>/dev/null | awk 'BEGIN { s = "" } { if (s != "") s = s ","; s = s $0 } END { print s }')
        [ -n "$_pci_sum" ] || _pci_sum="none"
        _flags=$(make_tmpfile)
        jd_array "$HW_DUMP" cpu.flags | sort -u > "$_flags"
        _fh=""
        if have sha256sum; then
            _fh=$(sha256sum "$_flags" 2>/dev/null | cut -c1-8)
        fi
        [ -n "$_fh" ] || _fh=$(cksum "$_flags" 2>/dev/null | awk '{print $1}')
        [ -n "$_fh" ] || _fh="none"
        FINGERPRINT="dmi:$_fv:$_fn;pci:$_pci_sum;cpu:$_fh"
    else
        FINGERPRINT="unknown"
        warn "fingerprint missing and hw.json not available"
    fi
fi

# ---------- profiles ----------

INSTALLED_IDS=""
if [ -n "$STATE_DIR" ] && [ -d "$STATE_DIR/hwprofiles" ]; then
    for _ip in "$STATE_DIR"/hwprofiles/*/profile.json; do
        [ -f "$_ip" ] || continue
        _iid=$(basename "$(dirname "$_ip")")
        INSTALLED_IDS="$INSTALLED_IDS $_iid"
    done
fi

guess_id() {
    _gi_path=$1
    case "$_gi_path" in
        */profile.json) basename "$(dirname "$_gi_path")" ;;
        *) _gi_b=$(basename "$_gi_path"); printf '%s\n' "${_gi_b%.json}" ;;
    esac
}

# assess_profile FILE SOURCE SKIP_MATCH
# Sets AP_ID, AP_PRIORITY, AP_ACCEPTED, AP_REASON.
assess_profile() {
    _ap_file=$1
    _ap_source=$2
    _ap_skip=$3
    _ap_out=$(make_tmpfile)
    profile_check "$_ap_file" "$_ap_out"
    _ap_rc=$?
    AP_ID=$(profile_field "$_ap_out" ID)
    AP_PRIORITY=$(profile_field "$_ap_out" PRIORITY)
    [ -n "$AP_ID" ] || AP_ID=$(guess_id "$_ap_file")
    [ -n "$AP_PRIORITY" ] || AP_PRIORITY=0
    AP_ACCEPTED=0
    AP_REASON=""

    if [ "$_ap_rc" -ne 0 ]; then
        if [ "$_ap_rc" -eq 3 ]; then
            AP_REASON=$(profile_error_summary "$_ap_out")
            [ -n "$AP_REASON" ] || AP_REASON="invalid JSON"
        else
            AP_REASON="invalid: $(profile_error_summary "$_ap_out")"
        fi
        return 0
    fi

    _ap_side="$(dirname "$_ap_file")/profile.sha256"
    if [ -f "$_ap_side" ]; then
        _ap_stored=$(cat "$_ap_side" 2>/dev/null)
        _ap_calc=$(hash_file "$_ap_file")
        if [ -z "$_ap_stored" ] || [ "$_ap_stored" != "$_ap_calc" ]; then
            AP_REASON="hash mismatch: $_ap_side"
            return 0
        fi
    fi

    if [ -n "$CRITICAL" ] && [ "$AP_ID" != "generic-safe" ]; then
        AP_REASON="critical data missing: $CRITICAL; only generic-safe allowed"
        return 0
    fi

    _ap_bmin=$(profile_field "$_ap_out" BASE_MIN)
    _ap_bmax=$(profile_field "$_ap_out" BASE_MAX)
    if ! base_in_range "$BASE" "$_ap_bmin" "$_ap_bmax"; then
        AP_REASON="base $BASE outside [$_ap_bmin, $_ap_bmax]"
        return 0
    fi

    _ap_kabi=$(profile_field "$_ap_out" KERNEL_ABI)
    if [ "$AP_ID" = "generic-safe" ]; then
        _ap_kabi=""
    fi
    if [ -n "$_ap_kabi" ] && [ -n "$KERNEL_ABI" ]; then
        if ! kernel_matches "$_ap_kabi" "$KERNEL_ABI"; then
            AP_REASON="kernel ABI $_ap_kabi != $KERNEL_ABI"
            return 0
        fi
    elif [ -n "$_ap_kabi" ] && [ -z "$KERNEL_ABI" ]; then
        case "$_ap_source" in
            external|override)
                warn "profile $AP_ID declares kernel_abi $_ap_kabi; running kernel unknown, not enforced"
                ;;
        esac
    fi

    if [ "$_ap_skip" -eq 0 ]; then
        for _ap_cap in $(profile_values "$_ap_out" MATCH_ALL); do
            if ! grep -qxF "$_ap_cap" "$CAPS_FILE" 2>/dev/null; then
                AP_REASON="capabilities_all not matched: $_ap_cap"
                return 0
            fi
        done
        _ap_any=$(profile_values "$_ap_out" MATCH_ANY)
        if [ -n "$_ap_any" ]; then
            _ap_any_ok=0
            for _ap_cap in $_ap_any; do
                if grep -qxF "$_ap_cap" "$CAPS_FILE" 2>/dev/null; then
                    _ap_any_ok=1
                    break
                fi
            done
            if [ "$_ap_any_ok" -ne 1 ]; then
                AP_REASON="capabilities_any not matched"
                return 0
            fi
        fi
        for _ap_cap in $(profile_values "$_ap_out" MATCH_NONE); do
            if grep -qxF "$_ap_cap" "$CAPS_FILE" 2>/dev/null; then
                AP_REASON="capabilities_none matched: $_ap_cap"
                return 0
            fi
        done
    fi

    for _ap_cid in $(profile_values "$_ap_out" CONFLICT); do
        if [ -n "$INSTALLED_IDS" ] && printf '%s\n' $INSTALLED_IDS | grep -qxF "$_ap_cid"; then
            AP_REASON="conflict with installed profile: $_ap_cid"
            return 0
        fi
    done

    AP_ACCEPTED=1
    if [ "$_ap_skip" -eq 1 ]; then
        AP_REASON="override: match"
    else
        AP_REASON="match"
    fi
    return 0
}

record_candidate() {
    _rc_source=$1
    _rc_path=$2
    _rc_id=$3
    _rc_prio=$4
    _rc_acc=$5
    _rc_reason=$6
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$_rc_source" "$_rc_path" "$_rc_id" "$_rc_prio" "$_rc_acc" "$_rc_reason" \
        >> "$CANDIDATES"
}

add_seen() {
    printf '%s\n' "$1" >> "$SEEN_IDS"
}

was_seen() {
    grep -qxF "$1" "$SEEN_IDS" 2>/dev/null
}

# eval_external_dir DIR - record installed profiles, never auto-select them.
# S4 policy: external profiles require an explicit select/override.  An
# installed profile is reported with source=external and the reason it was
# not chosen automatically.
eval_external_dir() {
    _ee_dir=$1
    for _ee_f in "$_ee_dir"/*/profile.json; do
        [ -f "$_ee_f" ] || continue
        _ee_guess=$(guess_id "$_ee_f")
        if was_seen "$_ee_guess"; then
            continue
        fi
        assess_profile "$_ee_f" "external" 0
        if [ "$AP_ACCEPTED" -eq 1 ]; then
            AP_ACCEPTED=0
            AP_REASON="external requires explicit select (auto=builtin only)"
            warn "external profile installed but not auto-selected: $AP_ID (source=external; use select or androidboot.hwprofile)"
        fi
        record_candidate "external" "$_ee_f" "$AP_ID" "$AP_PRIORITY" "$AP_ACCEPTED" "$AP_REASON"
        # Deliberately do not add_seen: a built-in with the same id may still
        # take part in automatic selection.
    done
}

# eval_builtin_dir DIR - automatic selection among built-in profiles.
# Sets BUILTIN_BEST_ID / PRIO / PATH for the best accepted candidate.
eval_builtin_dir() {
    _eb_dir=$1
    BUILTIN_BEST_ID=""
    BUILTIN_BEST_PRIO=-1
    BUILTIN_BEST_PATH=""
    for _eb_f in "$_eb_dir"/*.json; do
        [ -f "$_eb_f" ] || continue
        _eb_guess=$(guess_id "$_eb_f")
        if was_seen "$_eb_guess"; then
            continue
        fi
        assess_profile "$_eb_f" "builtin" 0
        record_candidate "builtin" "$_eb_f" "$AP_ID" "$AP_PRIORITY" "$AP_ACCEPTED" "$AP_REASON"
        if [ "$AP_ACCEPTED" -eq 1 ]; then
            add_seen "$AP_ID"
        fi
        if [ "$AP_ACCEPTED" -eq 1 ] && [ "$AP_ID" != "generic-safe" ]; then
            if [ "$AP_PRIORITY" -gt "$BUILTIN_BEST_PRIO" ]; then
                BUILTIN_BEST_ID=$AP_ID
                BUILTIN_BEST_PRIO=$AP_PRIORITY
                BUILTIN_BEST_PATH=$_eb_f
            fi
        fi
    done
}

find_profile_by_id() {
    _fpb_id=$1
    if [ -n "$STATE_DIR" ] && [ -f "$STATE_DIR/hwprofiles/$_fpb_id/profile.json" ]; then
        printf '%s\n' "$STATE_DIR/hwprofiles/$_fpb_id/profile.json"
        return 0
    fi
    if [ -f "$PROFILES_DIR/$_fpb_id.json" ]; then
        printf '%s\n' "$PROFILES_DIR/$_fpb_id.json"
        return 0
    fi
    return 1
}

# Override sources: --force-profile > ro.boot/androidboot > state override.
BOOT_OVERRIDE=""
if have getprop; then
    BOOT_OVERRIDE=$(getprop ro.boot.hwprofile 2>/dev/null)
fi
if [ -z "$BOOT_OVERRIDE" ] && [ -r /proc/cmdline ]; then
    BOOT_OVERRIDE=$(sed -n 's/.*androidboot\.hwprofile=\([^ ]*\).*/\1/p' /proc/cmdline 2>/dev/null | head -n 1)
fi
# GRUB "reset" entry: hwprofile-boot.sh clears state, then normal auto
# detection should run.  Do not treat it as a profile id.
case "$BOOT_OVERRIDE" in
    reset|auto-reset) BOOT_OVERRIDE="" ;;
esac
STATE_OVERRIDE=""
STATE_ATTEMPTS=0
STATE_LAST_OK=""
STATE_PREVIOUS=""
STATE_LAST_FP=""
if [ -n "$STATE_DIR" ] && [ -r "$STATE_DIR/hwprofile/state.json" ]; then
    _state_dump=$(make_tmpfile)
    if dump_json "$STATE_DIR/hwprofile/state.json" "$_state_dump" "$_state_dump.err"; then
        STATE_OVERRIDE=$(jd_get "$_state_dump" override)
        STATE_ATTEMPTS=$(jd_get "$_state_dump" attempts)
        STATE_LAST_OK=$(jd_get "$_state_dump" last_ok)
        STATE_PREVIOUS=$(jd_get "$_state_dump" previous)
        STATE_LAST_FP=$(jd_get "$_state_dump" last_fingerprint)
        [ -n "$STATE_ATTEMPTS" ] || STATE_ATTEMPTS=0
        case "$STATE_ATTEMPTS" in *[!0-9]*) STATE_ATTEMPTS=0 ;; esac
    else
        warn "invalid state.json ignored: $(cat "$_state_dump.err" 2>/dev/null)"
    fi
fi

# Fingerprint change is reported, never auto-cleared (cache invalidation is S5).
if [ -n "$STATE_LAST_FP" ] && [ -n "$FINGERPRINT" ] && [ "$STATE_LAST_FP" != "$FINGERPRINT" ]; then
    warn "hardware changed: state last_fingerprint=$STATE_LAST_FP current=$FINGERPRINT (caches not cleared in S4)"
fi

OVERRIDE=""
OVERRIDE_SOURCE=""
if [ -n "$FORCE_PROFILE" ]; then
    OVERRIDE=$FORCE_PROFILE
    OVERRIDE_SOURCE="override"
elif [ -n "$BOOT_OVERRIDE" ]; then
    OVERRIDE=$BOOT_OVERRIDE
    OVERRIDE_SOURCE="override"
elif [ -n "$STATE_OVERRIDE" ]; then
    OVERRIDE=$STATE_OVERRIDE
    OVERRIDE_SOURCE="override"
fi

SELECTED=""
SELECTED_SOURCE=""
SELECTED_PATH=""
SELECTED_PRIORITY=-1
GUARD_ACTIVE=0

# Boot guard: after 3 consecutive failed boots choose previous/safe and make
# the warning loud.  The guard takes precedence over a pinned override.
if [ "$STATE_ATTEMPTS" -ge 3 ]; then
    GUARD_ACTIVE=1
    _gt_id=""
    _gt_path=""
    _gt_reason=""
    if [ -n "$STATE_PREVIOUS" ] && [ "$STATE_PREVIOUS" != "auto" ]; then
        _gt_path=$(find_profile_by_id "$STATE_PREVIOUS" 2>/dev/null || true)
        if [ -n "$_gt_path" ]; then
            _gt_id=$STATE_PREVIOUS
            assess_profile "$_gt_path" "guard" 1
        else
            AP_ID=""
            AP_PRIORITY=0
            AP_ACCEPTED=0
            AP_REASON="previous profile not found"
        fi
    else
        AP_ID=""
        AP_PRIORITY=0
        AP_ACCEPTED=0
        AP_REASON="no previous profile"
    fi
    if [ "$AP_ACCEPTED" -ne 1 ]; then
        _gt_reason="previous unusable: $AP_REASON"
        _gt_id="generic-safe"
        if [ -f "$PROFILES_DIR/generic-safe.json" ]; then
            _gt_path="$PROFILES_DIR/generic-safe.json"
        else
            _gt_path=$(find_profile_by_id "generic-safe" 2>/dev/null || true)
        fi
        if [ -n "$_gt_path" ]; then
            assess_profile "$_gt_path" "guard" 0
        else
            AP_ACCEPTED=0
            AP_REASON="generic-safe not found"
        fi
    fi
    record_candidate "guard" "$_gt_path" "$_gt_id" "$AP_PRIORITY" "$AP_ACCEPTED" \
        "boot-guard attempts=$STATE_ATTEMPTS${_gt_reason:+; $_gt_reason}"
    if [ "$AP_ACCEPTED" -eq 1 ]; then
        SELECTED=$_gt_id
        SELECTED_SOURCE="guard"
        SELECTED_PATH=$_gt_path
        SELECTED_PRIORITY=$AP_PRIORITY
        warn "boot-guard: attempts=$STATE_ATTEMPTS >= 3; selected $SELECTED (previous/safe); actions not executed"
    else
        warn "boot-guard: no usable previous/safe profile: $AP_REASON"
    fi
    if [ -z "$SELECTED" ]; then
        p_err "boot-guard is active (attempts=$STATE_ATTEMPTS) but no usable previous/generic-safe target"
        exit 1
    fi
fi

if [ -n "$OVERRIDE" ]; then
    if [ "$GUARD_ACTIVE" -eq 1 ]; then
        if [ "$OVERRIDE" != "$SELECTED" ]; then
            warn "override $OVERRIDE ignored: boot-guard is active (attempts=$STATE_ATTEMPTS)"
        fi
    else
        _ov_path=$(find_profile_by_id "$OVERRIDE" 2>/dev/null || true)
        if [ -z "$_ov_path" ]; then
            warn "override profile not found: $OVERRIDE"
        else
            assess_profile "$_ov_path" "override" 1
            record_candidate "override" "$_ov_path" "$AP_ID" "$AP_PRIORITY" "$AP_ACCEPTED" "$AP_REASON"
            if [ "$AP_ACCEPTED" -eq 1 ]; then
                SELECTED=$AP_ID
                SELECTED_SOURCE="override"
                SELECTED_PATH=$_ov_path
                SELECTED_PRIORITY=$AP_PRIORITY
            else
                warn "override profile rejected: $AP_ID: $AP_REASON"
            fi
            if [ "$AP_ACCEPTED" -eq 1 ]; then
                add_seen "$AP_ID"
            fi
        fi
    fi
fi

if [ -n "$STATE_DIR" ] && [ -d "$STATE_DIR/hwprofiles" ]; then
    eval_external_dir "$STATE_DIR/hwprofiles"
fi

eval_builtin_dir "$PROFILES_DIR"
if [ -z "$SELECTED" ] && [ -n "$BUILTIN_BEST_ID" ]; then
    SELECTED=$BUILTIN_BEST_ID
    SELECTED_SOURCE="builtin"
    SELECTED_PATH=$BUILTIN_BEST_PATH
    SELECTED_PRIORITY=$BUILTIN_BEST_PRIO
fi

if [ -z "$SELECTED" ]; then
    if [ -f "$PROFILES_DIR/generic-safe.json" ]; then
        _safe_path="$PROFILES_DIR/generic-safe.json"
    else
        _safe_path=$(find_profile_by_id "generic-safe" 2>/dev/null || true)
    fi
    if [ -z "$_safe_path" ]; then
        p_err "no profile selected and generic-safe not found"
        exit 1
    fi
    assess_profile "$_safe_path" "safe" 0
    record_candidate "safe" "$_safe_path" "$AP_ID" "$AP_PRIORITY" "$AP_ACCEPTED" "fallback"
    if [ "$AP_ACCEPTED" -eq 1 ]; then
        SELECTED="generic-safe"
        SELECTED_SOURCE="safe"
        SELECTED_PATH=$_safe_path
        SELECTED_PRIORITY=$AP_PRIORITY
    else
        p_err "generic-safe is not usable: $AP_REASON"
        exit 1
    fi
fi

if [ -z "$SELECTED" ] || [ -z "$SELECTED_PATH" ] || [ ! -r "$SELECTED_PATH" ]; then
    p_err "no compatible hardware profile found"
    exit 1
fi

# Profile warnings become detection warnings (visible, but never executed).
SEL_PROFILE_DUMP=$(make_tmpfile) || exit 1
if ! dump_json "$SELECTED_PATH" "$SEL_PROFILE_DUMP" "$SEL_PROFILE_DUMP.err"; then
    p_err "selected profile became unreadable: $SELECTED_PATH"
    exit 1
fi
SEL_PROFILE_CHECK=$(make_tmpfile) || exit 1
SEL_WARN_FILE=$(make_tmpfile) || exit 1
profile_check "$SELECTED_PATH" "$SEL_PROFILE_CHECK" >/dev/null 2>&1
profile_values "$SEL_PROFILE_CHECK" WARNING > "$SEL_WARN_FILE"
while IFS= read -r _pw; do
    [ -n "$_pw" ] || continue
    warn "$_pw"
done < "$SEL_WARN_FILE"

# Deduplicate warnings, keep order.
WARN_DEDUP=$(make_tmpfile) || exit 1
awk '!seen[$0]++' "$WARNINGS" > "$WARN_DEDUP"

json_array_from_lines() {
    awk '
        BEGIN { printf "[" }
        {
            if (n++) printf ", "
            gsub(/\\/, "\\\\")
            gsub(/"/, "\\\"")
            printf "\"%s\"", $0
        }
        END { printf "]" }
    ' "$1"
}

json_array_from_dump() {
    # json_array_from_dump DUMP PATH
    _jad_n=$(jd_count "$1" "$2")
    [ -n "$_jad_n" ] || { printf '[]'; return 0; }
    _jad_i=0
    _jad_first=1
    printf '['
    while [ "$_jad_i" -lt "$_jad_n" ]; do
        _jad_v=$(jd_get "$1" "$2.$_jad_i")
        if [ "$_jad_first" -eq 1 ]; then _jad_first=0; else printf ', '; fi
        printf '"%s"' "$(json_escape "$_jad_v")"
        _jad_i=$((_jad_i + 1))
    done
    printf ']'
}

actions_json() {
    _aj_n=$(jd_count "$SEL_PROFILE_DUMP" actions)
    [ -n "$_aj_n" ] || _aj_n=0
    _aj_i=0
    _aj_first=1
    printf '['
    while [ "$_aj_i" -lt "$_aj_n" ]; do
        _aj_type=$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.type")
        _aj_phase=$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.phase")
        if [ "$_aj_first" -eq 1 ]; then _aj_first=0; else printf ', '; fi
        printf '{"type": "%s", "phase": "%s"' \
            "$(json_escape "$_aj_type")" "$(json_escape "$_aj_phase")"
        case "$_aj_type" in
            setprop)
                printf ', "key": "%s", "value": "%s"' \
                    "$(json_escape "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.key")")" \
                    "$(json_escape "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.value")")"
                ;;
            start|stop)
                printf ', "service": "%s"' \
                    "$(json_escape "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.service")")"
                ;;
            modprobe)
                printf ', "module": "%s"' \
                    "$(json_escape "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.module")")"
                ;;
            mount-pack)
                printf ', "pack": "%s"' \
                    "$(json_escape "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.pack")")"
                ;;
            set-display-mode)
                printf ', "mode": "%s"' \
                    "$(json_escape "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_aj_i.mode")")"
                ;;
        esac
        printf '}'
        _aj_i=$((_aj_i + 1))
    done
    printf ']'
}

actions_human() {
    _ah_n=$(jd_count "$SEL_PROFILE_DUMP" actions)
    [ -n "$_ah_n" ] || _ah_n=0
    _ah_i=0
    while [ "$_ah_i" -lt "$_ah_n" ]; do
        _ah_type=$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.type")
        _ah_phase=$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.phase")
        case "$_ah_type" in
            setprop)
                printf '  - [%s] setprop %s=%s\n' "$_ah_phase" \
                    "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.key")" \
                    "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.value")"
                ;;
            start|stop)
                printf '  - [%s] %s %s\n' "$_ah_phase" "$_ah_type" \
                    "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.service")"
                ;;
            modprobe)
                printf '  - [%s] modprobe %s\n' "$_ah_phase" \
                    "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.module")"
                ;;
            mount-pack)
                printf '  - [%s] mount-pack %s\n' "$_ah_phase" \
                    "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.pack")"
                ;;
            set-display-mode)
                printf '  - [%s] set-display-mode %s\n' "$_ah_phase" \
                    "$(jd_get "$SEL_PROFILE_DUMP" "actions.$_ah_i.mode")"
                ;;
        esac
        _ah_i=$((_ah_i + 1))
    done
    [ "$_ah_n" -eq 0 ] && printf '  (none)\n'
    return 0
}

if [ "$JSON_OUT" -eq 1 ]; then
    printf '{\n'
    printf '  "schema": "los-tv.hwdetect/1",\n'
    printf '  "fingerprint": "%s",\n' "$(json_escape "$FINGERPRINT")"
    printf '  "base": "%s",\n' "$(json_escape "$BASE")"
    printf '  "kernel_abi": %s,\n' "$( [ -n "$KERNEL_ABI" ] && printf '"%s"' "$(json_escape "$KERNEL_ABI")" || printf 'null' )"
    printf '  "capabilities": %s,\n' "$(json_array_from_lines "$CAPS_FILE")"
    printf '  "selected": "%s",\n' "$(json_escape "$SELECTED")"
    printf '  "source": "%s",\n' "$(json_escape "$SELECTED_SOURCE")"
    printf '  "profile_path": "%s",\n' "$(json_escape "$SELECTED_PATH")"
    printf '  "attempts": %s,\n' "$STATE_ATTEMPTS"
    printf '  "boot_guard": %s,\n' "$( [ "$GUARD_ACTIVE" -eq 1 ] && printf 'true' || printf 'false' )"
    printf '  "warnings": %s,\n' "$(json_array_from_lines "$WARN_DEDUP")"
    printf '  "quirks": %s,\n' "$(json_array_from_dump "$SEL_PROFILE_DUMP" quirks)"
    printf '  "actions": %s,\n' "$(actions_json)"
    printf '  "candidates": [\n'
    _cj_first=1
    TAB=$(printf '\t')
    while IFS="$TAB" read -r _c_src _c_path _c_id _c_prio _c_acc _c_reason; do
        [ -n "${_c_id:-}" ] || continue
        if [ "$_cj_first" -eq 1 ]; then _cj_first=0; else printf ',\n'; fi
        printf '    {"id": "%s", "priority": %s, "accepted": %s, "reason": "%s", "source": "%s", "path": "%s"}' \
            "$(json_escape "$_c_id")" "${_c_prio:-0}" \
            "$( [ "$_c_acc" = "1" ] && printf 'true' || printf 'false' )" \
            "$(json_escape "$_c_reason")" "$(json_escape "$_c_src")" "$(json_escape "$_c_path")"
    done < "$CANDIDATES"
    printf '\n  ]\n'
    printf '}\n'
    exit 0
fi

# ---------- human output ----------

printf 'fingerprint: %s\n' "$FINGERPRINT"
printf 'base: %s   kernel: %s\n' "$BASE" "${KERNEL_ABI:-unknown}"
printf 'capabilities: %s\n' "$(tr '\n' ' ' < "$CAPS_FILE" | sed 's/[[:space:]]*$//')"
printf 'selected: %s (source=%s, priority=%s)\n' "$SELECTED" "$SELECTED_SOURCE" "$SELECTED_PRIORITY"
printf 'profile: %s\n' "$SELECTED_PATH"
printf 'boot-guard: %s (attempts=%s)\n' \
    "$( [ "$GUARD_ACTIVE" -eq 1 ] && printf 'ACTIVE' || printf 'inactive' )" "$STATE_ATTEMPTS"

printf 'warnings:\n'
_warn_count=0
while IFS= read -r _w; do
    [ -n "$_w" ] || continue
    printf '  - %s\n' "$_w"
    _warn_count=$((_warn_count + 1))
done < "$WARN_DEDUP"
[ "$_warn_count" -eq 0 ] && printf '  (none)\n'

printf 'actions (not executed in S4; phase shown):\n'
actions_human

if [ "$EXPLAIN" -eq 1 ]; then
    printf 'candidates:\n'
    TAB=$(printf '\t')
    while IFS="$TAB" read -r _c_src _c_path _c_id _c_prio _c_acc _c_reason; do
        [ -n "${_c_id:-}" ] || continue
        if [ "$_c_acc" = "1" ]; then _mark="x"; else _mark=" "; fi
        printf '  [%s] %-18s p=%-4s source=%-9s %s\n' \
            "$_mark" "$_c_id" "${_c_prio:-0}" "$_c_src" "$_c_reason"
    done < "$CANDIDATES"
fi

exit 0
