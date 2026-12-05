#!/system/bin/sh
# hwprofile-backend.sh - resolve profile backend env before init_hal_gralloc.
#
# Usage:
#   sh hwprofile-backend.sh --boot
#   sh hwprofile-backend.sh --profile FILE
#   sh hwprofile-backend.sh --fingerprint
#
# --boot prints shell assignments for GRALLOC/HWC/HWC_HIDL/HWACCEL:
#   manual ro.boot.hwprofile > state override > cached backend.env
#   (cache only if hardware fingerprint matches).
# It never executes actions.

set -u

case "$0" in
    */*) _hpb_dir=${0%/*} ;;
    *) _hpb_dir=. ;;
esac
HWPROFILES_DIR=$(CDPATH= cd -- "$_hpb_dir" 2>/dev/null && pwd)
if [ -z "${HWPROFILES_DIR:-}" ]; then
    echo "hwprofile-backend: cannot resolve script directory" >&2
    exit 1
fi
STATE_ROOT=${HWPROFILE_STATE_ROOT:-/metadata}
# init.sh runs before /data is guaranteed; use /metadata for temp files.
if [ -z "${TMPDIR:-}" ]; then
    TMPDIR="$STATE_ROOT/hwprofile/tmp"
    mkdir -p "$TMPDIR" 2>/dev/null || TMPDIR=/tmp
    export TMPDIR
fi
HWPROFILES_LIB_DIR="$HWPROFILES_DIR/lib"
. "$HWPROFILES_LIB_DIR/hwprofile_common.sh" || exit 1
tmpdir_init || exit 1
PROFILES_DIR=${HWPROFILE_PROFILES_DIR:-$HWPROFILES_DIR/profiles}
CACHE="$STATE_ROOT/hwprofile/backend.env"

MODE="boot"
PROFILE=""
while [ $# -gt 0 ]; do
    case "$1" in
        --boot) MODE="boot"; shift ;;
        --fingerprint) MODE="fingerprint"; shift ;;
        --profile)
            [ $# -ge 2 ] || { echo "--profile requires a file" >&2; exit 2; }
            MODE="profile"
            PROFILE=$2
            shift 2
            ;;
        -h|--help)
            echo "usage: sh hwprofile-backend.sh --boot|--fingerprint|--profile FILE"
            exit 0
            ;;
        *)
            echo "unknown argument: $1" >&2
            exit 2
            ;;
    esac
done


backend_fingerprint() {
    _bf_v=$(cat /sys/class/dmi/id/board_vendor 2>/dev/null)
    _bf_n=$(cat /sys/class/dmi/id/board_name 2>/dev/null)
    [ -n "$_bf_v" ] || _bf_v=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)
    [ -n "$_bf_n" ] || _bf_n=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
    [ -n "$_bf_v" ] || _bf_v=unknown
    [ -n "$_bf_n" ] || _bf_n=unknown
    : > "$HWPROFILES_TMPDIR/backend-pci.$$"
    # GPU class 0x03 is present before DRM cards; use it for a stable
    # early-boot fingerprint (DRM nodes appear later in init_hal_gralloc).
    for _bf_c in /sys/bus/pci/devices/*; do
        [ -e "$_bf_c/class" ] || continue
        case "$(cat "$_bf_c/class" 2>/dev/null)" in
            0x03*)
                _bf_vv=$(cat "$_bf_c/vendor" 2>/dev/null)
                _bf_dd=$(cat "$_bf_c/device" 2>/dev/null)
                [ -n "$_bf_vv" ] && [ -n "$_bf_dd" ] && printf '%s:%s\n' "${_bf_vv#0x}" "${_bf_dd#0x}" >> "$HWPROFILES_TMPDIR/backend-pci.$$"
                ;;
        esac
    done
    _bf_pci=$(sort -u "$HWPROFILES_TMPDIR/backend-pci.$$" 2>/dev/null | tr '\n' ',' | sed 's/,$//')
    [ -n "$_bf_pci" ] || _bf_pci=none
    rm -f "$HWPROFILES_TMPDIR/backend-pci.$$" 2>/dev/null
    _bf_flags=$(sed -n 's/^flags[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    _bf_hash=$(printf '%s' "$_bf_flags" | cksum 2>/dev/null | awk '{print $1}')
    [ -n "$_bf_hash" ] || _bf_hash=none
    printf 'dmi:%s:%s;pci:%s;cpu:%s' "$_bf_v" "$_bf_n" "$_bf_pci" "$_bf_hash"
}

valid_backend_value() {
    case "$1=$2" in
        GRALLOC=gbm|GRALLOC=minigbm|GRALLOC=minigbm_gbm_mesa|GRALLOC=minigbm_arcvm|GRALLOC=minigbm_nouveau|GRALLOC=default) return 0 ;;
        HWC=drmfb|HWC=drm_minigbm|HWC=drm_minigbm_celadon|HWC=drm_celadon) return 0 ;;
        HWC_HIDL=drmfb|HWC_HIDL=default-2.1|HWC_HIDL=default-2.4|HWC_HIDL=default) return 0 ;;
        HWACCEL=0|HWACCEL=1) return 0 ;;
    esac
    return 1
}

extract_backend() {
    _eb_file=$1
    [ -r "$_eb_file" ] || return 0
    _eb_dump="$HWPROFILES_TMPDIR/backend.dump"
    _eb_err="$HWPROFILES_TMPDIR/backend.err"
    if ! dump_json "$_eb_file" "$_eb_dump" "$_eb_err"; then
        return 1
    fi
    for _eb_key in GRALLOC HWC HWC_HIDL HWACCEL; do
        _eb_val=$(jd_get "$_eb_dump" "backend.$_eb_key")
        [ -n "$_eb_val" ] || continue
        valid_backend_value "$_eb_key" "$_eb_val" || continue
        printf "%s='%s'\n" "$_eb_key" "$_eb_val"
    done
    return 0
}

resolve_profile() {
    _rp_id=$1
    case "$_rp_id" in
        ''|auto|reset) return 1 ;;
    esac
    if [ -r "$PROFILES_DIR/$_rp_id.json" ]; then
        printf '%s\n' "$PROFILES_DIR/$_rp_id.json"
        return 0
    fi
    if [ -r "$STATE_ROOT/hwprofiles/$_rp_id/profile.json" ]; then
        printf '%s\n' "$STATE_ROOT/hwprofiles/$_rp_id/profile.json"
        return 0
    fi
    return 1
}

case "$MODE" in
    fingerprint)
        backend_fingerprint
        printf '\n'
        exit 0
        ;;
    profile)
        extract_backend "$PROFILE"
        exit $?
        ;;
    boot)
        BOOT_ID=$(getprop ro.boot.hwprofile 2>/dev/null)
        if [ -z "$BOOT_ID" ] && [ -r /proc/cmdline ]; then
            BOOT_ID=$(sed -n 's/.*androidboot\.hwprofile=\([^ ]*\).*/\1/p' /proc/cmdline 2>/dev/null | head -n 1)
        fi
        case "$BOOT_ID" in
            ''|auto|reset) BOOT_ID="" ;;
        esac
        if [ -n "$BOOT_ID" ]; then
            _bp=$(resolve_profile "$BOOT_ID" 2>/dev/null) || _bp=""
            if [ -n "$_bp" ]; then
                extract_backend "$_bp"
                exit 0
            fi
        fi

        # Boot-guard override (safe mode/previous) wins over cache.
        if [ -r "$STATE_ROOT/hwprofile/state.json" ]; then
            _bd="$HWPROFILES_TMPDIR/boot-state.dump"
            _be="$HWPROFILES_TMPDIR/boot-state.err"
            if dump_json "$STATE_ROOT/hwprofile/state.json" "$_bd" "$_be"; then
                OVERRIDE=$(jd_get "$_bd" override)
                case "$OVERRIDE" in
                    ''|auto) OVERRIDE="" ;;
                esac
                if [ -n "$OVERRIDE" ]; then
                    _bp=$(resolve_profile "$OVERRIDE" 2>/dev/null) || _bp=""
                    if [ -n "$_bp" ]; then
                        extract_backend "$_bp"
                        exit 0
                    fi
                fi
            fi
        fi

        # Auto: use the previous boot's selection only if hardware matches.
        if [ -r "$CACHE" ]; then
            (
                . "$CACHE" 2>/dev/null || exit 0
                [ -n "${HWPROFILE_FP:-}" ] || exit 0
                [ "$HWPROFILE_FP" = "$(backend_fingerprint)" ] || exit 0
                for _ck in GRALLOC HWC HWC_HIDL HWACCEL; do
                    eval "_cv=\${$_ck:-}"
                    [ -n "$_cv" ] || continue
                    valid_backend_value "$_ck" "$_cv" || continue
                    printf "%s='%s'\n" "$_ck" "$_cv"
                done
            )
            exit 0
        fi
        ;;
esac

exit 0
