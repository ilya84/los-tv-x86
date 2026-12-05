#!/system/bin/sh
# hwprofile-boot.sh - early/runtime hardware-profile boot hook.
#
# Usage: sh hwprofile-boot.sh early|runtime
#
# early:  fast detect -> boot-begin -> save selection -> apply early actions
# runtime: apply runtime actions -> boot-ok (guard reset)
#
# This script is called from init.sh (init domain).  It never executes
# arbitrary profile code; actions go through hwprofile-apply.sh allowlist.

set -u

PATH="/system/bin:/system/xbin:/vendor/bin:/system_ext/bin:/product/bin:/sbin:/usr/sbin:/usr/bin:/bin"
export PATH

case "$0" in
    */*) _hpb_dir=${0%/*} ;;
    *) _hpb_dir=. ;;
esac
HWPROFILES_DIR=$(CDPATH= cd -- "$_hpb_dir" 2>/dev/null && pwd)
if [ -z "${HWPROFILES_DIR:-}" ]; then
    echo "hwprofile-boot: cannot resolve script directory" >&2
    exit 1
fi
HWPROFILES_LIB_DIR="$HWPROFILES_DIR/lib"
. "$HWPROFILES_LIB_DIR/hwprofile_common.sh" || exit 1

MODE=${1:-}
case "$MODE" in
    early|runtime) ;;
    *)
        echo "usage: sh hwprofile-boot.sh early|runtime" >&2
        exit 2
        ;;
esac

STATE_ROOT=${HWPROFILE_STATE_ROOT:-/metadata}
BOOT_DIR="$STATE_ROOT/hwprofile"
TMPDIR="$BOOT_DIR/tmp"
export TMPDIR
mkdir -p "$BOOT_DIR" "$TMPDIR" 2>/dev/null || true
tmpdir_init || true

LOG_FILE="$BOOT_DIR/boot.log"
log() {
    printf 'hwprofile-boot: %s\n' "$*" >> "$LOG_FILE" 2>/dev/null || true
    printf 'hwprofile-boot: %s\n' "$*" >> /dev/kmsg 2>/dev/null || true
}

run_detect() {
    _rd_out=$1
    sh "$HWPROFILES_DIR/hwdetect.sh" --live --minimal \
        --state "$STATE_ROOT" --explain > "$_rd_out" 2>&1
}

parse_field() {
    _pf_field=$1
    _pf_file=$2
    sed -n "s/^${_pf_field}: //p" "$_pf_file" 2>/dev/null | head -n 1
}

display_connected() {
    for _dc_file in /sys/class/drm/card*-*/status; do
        [ -r "$_dc_file" ] || continue
        [ "$(cat "$_dc_file" 2>/dev/null)" = "connected" ] && return 0
    done
    return 1
}

# Runtime UI sanity check.  sys.boot_completed can be set even when
# SurfaceFlinger/HWC failed; without this check the guard would mark a
# black-screen boot as successful and never fall back to safe graphics.
display_health() {
    _dh_disable=$(getprop persist.vendor.hw.display_check 2>/dev/null)
    if [ "$_dh_disable" = "0" ]; then
        log "display check: disabled by property"
        return 0
    fi
    if ! display_connected; then
        log "display check: no connected DRM connector; headless, skip"
        return 0
    fi
    _dh_sf=$(getprop init.svc.surfaceflinger 2>/dev/null)
    if [ "$_dh_sf" != "running" ]; then
        log "display check: surfaceflinger=${_dh_sf:-missing}"
        return 1
    fi
    _dh_hwc_name=$(getprop debug.sf.hwc_service_name 2>/dev/null)
    case "$_dh_hwc_name" in
        drmfb) _dh_hwc=vendor.hwcomposer-2-1.drmfb ;;
        default_clone) _dh_hwc=vendor.hwcomposer-2-1-clone ;;
        default) _dh_hwc=vendor.hwcomposer-2-4 ;;
        '') _dh_hwc="" ;;
        *) _dh_hwc=$_dh_hwc_name ;;
    esac
    if [ -z "$_dh_hwc" ]; then
        log "display check: no debug.sf.hwc_service_name"
        return 1
    fi
    _dh_hwc_state=$(getprop "init.svc.$_dh_hwc" 2>/dev/null)
    if [ "$_dh_hwc_state" != "running" ]; then
        log "display check: hwc=$_dh_hwc state=${_dh_hwc_state:-missing}"
        return 1
    fi
    log "display check: ok sf=running hwc=$_dh_hwc"
    return 0
}

save_selection() {
    _ss_id=$1
    _ss_path=$2
    _ss_fp=$3
    printf '%s\n' "$_ss_id" > "$BOOT_DIR/selected.id" 2>/dev/null || true
    printf '%s\n' "$_ss_path" > "$BOOT_DIR/selected.path" 2>/dev/null || true
    printf '%s\n' "$_ss_fp" > "$BOOT_DIR/selected.fingerprint" 2>/dev/null || true
}

case "$MODE" in
    early)
        : > "$LOG_FILE" 2>/dev/null || true
        : > "$BOOT_DIR/actions.log" 2>/dev/null || true
        # GRUB "Reset profile state" entry.  hwdetect ignores the literal
        # "reset" override; clearing state here makes the next selection auto.
        if [ "$(getprop ro.boot.hwprofile 2>/dev/null)" = "reset" ]; then
            if [ -f "$STATE_ROOT/hwprofile/state.json" ]; then
                RESET_OUT="$BOOT_DIR/reset.out"
                if sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" \
                    reset > "$RESET_OUT" 2>&1; then
                    log "profile state reset requested by GRUB"
                else
                    log "profile state reset failed: $(tr '\n' ' ' < "$RESET_OUT" 2>/dev/null | tail -c 300)"
                fi
            fi
        fi

        DETECT_OUT="$TMPDIR/detect.out"
        DETECT_RC=0
        run_detect "$DETECT_OUT" || DETECT_RC=$?
        ID=$(parse_field selected "$DETECT_OUT" | awk '{print $1}')
        PROFILE=$(parse_field profile "$DETECT_OUT")
        FP=$(parse_field fingerprint "$DETECT_OUT")

        if [ "$DETECT_RC" -ne 0 ] || [ -z "$ID" ] || [ ! -r "$PROFILE" ]; then
            log "detect failed rc=$DETECT_RC; fallback generic-safe"
            ID="generic-safe"
            PROFILE="$HWPROFILES_DIR/profiles/generic-safe.json"
            FP=""
        fi

        save_selection "$ID" "$PROFILE" "$FP"

        BEGIN_OUT="$BOOT_DIR/boot-begin.out"
        if sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" \
            boot-begin --fingerprint "${FP:-}" > "$BEGIN_OUT" 2>&1; then
            log "boot-begin ok id=$ID"
        else
            BRC=$?
            BOUT=$(tr '\n' ' ' < "$BEGIN_OUT" 2>/dev/null | tail -c 400)
            log "boot-begin failed id=$ID rc=$BRC out=$BOUT"
        fi

        # Guard active means the previous three boots did not reach boot-ok.
        # Mark the current profile bad and roll back; boot-ok below will
        # record the guard-selected profile as the new current.
        if grep -qi '^boot-guard: active' "$DETECT_OUT" 2>/dev/null; then
            FAIL_OUT="$BOOT_DIR/boot-fail.out"
            if sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" \
                boot-fail > "$FAIL_OUT" 2>&1; then
                log "boot-guard active; boot-fail recorded"
            else
                BRC=$?
                BOUT=$(tr '\n' ' ' < "$FAIL_OUT" 2>/dev/null | tail -c 400)
                log "boot-guard active; boot-fail failed rc=$BRC out=$BOUT"
            fi
        fi

        if [ -r "$PROFILE" ]; then
            APPLY_OUT="$BOOT_DIR/early-apply.out"
            if sh "$HWPROFILES_DIR/hwprofile-apply.sh" --profile "$PROFILE" \
                --phase early --log "$BOOT_DIR/actions.log" > "$APPLY_OUT" 2>&1; then
                log "early actions ok id=$ID"
            else
                log "early actions failed id=$ID (continuing)"
            fi
        fi

        # Cache backend for the next boot; init.sh applies it before
        # init_hal_gralloc only when the hardware fingerprint still matches.
        if [ -r "$HWPROFILES_DIR/hwprofile-backend.sh" ]; then
            BACKEND_ENV="$BOOT_DIR/backend.env"
            BACKEND_TMP="$BACKEND_ENV.tmp"
            BACKEND_FP=$FP
            [ -n "$BACKEND_FP" ] || BACKEND_FP=$(sh "$HWPROFILES_DIR/hwprofile-backend.sh" \
                --fingerprint 2>/dev/null | head -n 1)
            {
                printf "HWPROFILE_ID='%s'\n" "$ID"
                printf "HWPROFILE_FP='%s'\n" "$BACKEND_FP"
                sh "$HWPROFILES_DIR/hwprofile-backend.sh" --profile "$PROFILE" 2>/dev/null
            } > "$BACKEND_TMP" 2>/dev/null && mv "$BACKEND_TMP" "$BACKEND_ENV" 2>/dev/null
            log "backend cache id=$ID fp=${BACKEND_FP:-unknown}"
        fi

        log "early selected=$ID profile=$(basename "$PROFILE") fp=${FP:-unknown}"
        ;;
    runtime)
        PROFILE=$(cat "$BOOT_DIR/selected.path" 2>/dev/null)
        ID=$(cat "$BOOT_DIR/selected.id" 2>/dev/null)
        if [ -z "$ID" ] || [ ! -r "$PROFILE" ]; then
            ID="generic-safe"
            PROFILE="$HWPROFILES_DIR/profiles/generic-safe.json"
        fi

        APPLY_OUT="$BOOT_DIR/runtime-apply.out"
        if sh "$HWPROFILES_DIR/hwprofile-apply.sh" --profile "$PROFILE" \
            --phase runtime --log "$BOOT_DIR/actions.log" > "$APPLY_OUT" 2>&1; then
            log "runtime actions ok id=$ID"
        else
            log "runtime actions failed id=$ID (boot already complete)"
        fi

        OK_OUT="$BOOT_DIR/boot-ok.out"
        if display_health; then
            if sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" \
                boot-ok --current "$ID" > "$OK_OUT" 2>&1; then
                log "boot-ok id=$ID"
            else
                BRC=$?
                BOUT=$(tr '\n' ' ' < "$OK_OUT" 2>/dev/null | tail -c 400)
                log "boot-ok failed id=$ID rc=$BRC out=$BOUT"
            fi
        else
            log "display health failed; boot-fail instead of boot-ok id=$ID"
            FAIL_OUT="$BOOT_DIR/display-fail.out"
            if sh "$HWPROFILES_DIR/hwprofile.sh" --root "$STATE_ROOT" \
                boot-fail > "$FAIL_OUT" 2>&1; then
                log "boot-fail id=$ID (guard at 3)"
            else
                BRC=$?
                BOUT=$(tr '\n' ' ' < "$FAIL_OUT" 2>/dev/null | tail -c 400)
                log "boot-fail failed id=$ID rc=$BRC out=$BOUT"
            fi
        fi
        ;;
esac

exit 0
