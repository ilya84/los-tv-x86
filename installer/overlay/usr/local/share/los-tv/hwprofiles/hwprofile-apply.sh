#!/system/bin/sh
# hwprofile-apply.sh - apply allowlisted hardware-profile actions.
#
# Usage:
#   sh hwprofile-apply.sh --profile FILE --phase early|runtime [--dry-run] [--log FILE]
#
# Only the documented allowlist is executed.  No shell/exec from profile data.
# G5b/G5c: setprop, start, stop, modprobe.  Pack v1 adds mount-pack;
# set-display-mode remains handled by display-fixups.

set -u

case "$0" in
    */*) _hpa_dir=${0%/*} ;;
    *) _hpa_dir=. ;;
esac
HWPROFILES_DIR=$(CDPATH= cd -- "$_hpa_dir" 2>/dev/null && pwd)
if [ -z "${HWPROFILES_DIR:-}" ]; then
    echo "hwprofile-apply: cannot resolve script directory" >&2
    exit 1
fi
HWPROFILES_LIB_DIR="$HWPROFILES_DIR/lib"
. "$HWPROFILES_LIB_DIR/hwprofile_common.sh" || exit 1
tmpdir_init || exit 1

PROFILE=""
PHASE=""
DRY_RUN=0
LOG="/dev/kmsg"
STATE_ROOT=${HWPROFILE_STATE_ROOT:-/metadata}
PACK_ROOT=${HWPROFILE_PACK_ROOT:-/hw}
while [ $# -gt 0 ]; do
    case "$1" in
        --profile)
            [ $# -ge 2 ] || { echo "--profile requires a file" >&2; exit 2; }
            PROFILE=$2
            shift 2
            ;;
        --phase)
            [ $# -ge 2 ] || { echo "--phase requires early|runtime" >&2; exit 2; }
            PHASE=$2
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --log)
            [ $# -ge 2 ] || { echo "--log requires a file" >&2; exit 2; }
            LOG=$2
            shift 2
            ;;
        -h|--help)
            echo "usage: sh hwprofile-apply.sh --profile FILE --phase early|runtime [--dry-run] [--log FILE]"
            exit 0
            ;;
        *)
            echo "unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

[ -n "$PROFILE" ] || { echo "--profile is required" >&2; exit 2; }
case "$PHASE" in
    early|runtime) ;;
    *) echo "--phase must be early or runtime" >&2; exit 2 ;;
esac
[ -r "$PROFILE" ] || { echo "profile not readable: $PROFILE" >&2; exit 1; }

log() {
    if [ "$LOG" = "-" ]; then
        printf 'hwprofile-apply: %s\n' "$*"
    else
        printf 'hwprofile-apply: %s\n' "$*" >> "$LOG" 2>/dev/null || true
    fi
}

is_safe_prop_key() {
    case "$1" in
        ro.hardware.gralloc|ro.hardware.hwcomposer|ro.hardware.egl|ro.hardware.vulkan)
            return 0 ;;
        debug.sf.*)
            return 0 ;;
        ro.vendor.hwc.drm.present_fence_not_reliable)
            return 0 ;;
        vendor.hwc.*)
            return 0 ;;
        persist.vendor.hw.*|persist.vendor.ffmpeg-codec2.*)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

is_safe_value() {
    # Whitespace/control characters are not allowed in profile values.
    case "$1" in
        *[!A-Za-z0-9._:/,@+-]*) return 1 ;;
    esac
    return 0
}

is_safe_service() {
    case "$1" in
        ''|*[!A-Za-z0-9_.@-]*) return 1 ;;
    esac
    return 0
}

is_safe_module() {
    case "$1" in
        ''|*[!A-Za-z0-9_]*) return 1 ;;
    esac
    return 0
}

D="$HWPROFILES_TMPDIR/profile.dump"
E="$HWPROFILES_TMPDIR/profile.err"
if ! dump_json "$PROFILE" "$D" "$E"; then
    log "invalid JSON: $PROFILE: $(head -n 1 "$E" 2>/dev/null)"
    exit 1
fi

N=$(jd_count "$D" actions)
[ -n "$N" ] || N=0
APPLIED=0
SKIPPED=0
FAILED=0
i=0
while [ "$i" -lt "$N" ]; do
    TYPE=$(jd_get "$D" "actions.$i.type")
    APHASE=$(jd_get "$D" "actions.$i.phase")
    if [ "$APHASE" != "$PHASE" ]; then
        SKIPPED=$((SKIPPED + 1))
        i=$((i + 1))
        continue
    fi
    case "$TYPE" in
        setprop)
            KEY=$(jd_get "$D" "actions.$i.key")
            VALUE=$(jd_get "$D" "actions.$i.value")
            case "$PHASE:$KEY" in
                runtime:ro.*)
                    log "reject runtime ro.* property: $KEY"
                    FAILED=$((FAILED + 1))
                    ;;
                *)
                    if ! is_safe_prop_key "$KEY"; then
                        log "reject property key not in allowlist: $KEY"
                        FAILED=$((FAILED + 1))
                    elif ! is_safe_value "$VALUE"; then
                        log "reject property value: $KEY=$VALUE"
                        FAILED=$((FAILED + 1))
                    elif [ "$DRY_RUN" -eq 1 ]; then
                        log "dry-run setprop $KEY=$VALUE ($PHASE)"
                        APPLIED=$((APPLIED + 1))
                    elif [ "$(getprop "$KEY" 2>/dev/null)" = "$VALUE" ]; then
                        log "already set: $KEY=$VALUE ($PHASE)"
                        APPLIED=$((APPLIED + 1))
                    elif setprop "$KEY" "$VALUE" 2>/dev/null; then
                        log "setprop $KEY=$VALUE ($PHASE)"
                        APPLIED=$((APPLIED + 1))
                    else
                        log "setprop failed: $KEY=$VALUE ($PHASE)"
                        FAILED=$((FAILED + 1))
                    fi
                    ;;
            esac
            ;;
        start|stop)
            SERVICE=$(jd_get "$D" "actions.$i.service")
            if ! is_safe_service "$SERVICE"; then
                log "reject service name: $SERVICE"
                FAILED=$((FAILED + 1))
            elif [ "$DRY_RUN" -eq 1 ]; then
                log "dry-run $TYPE $SERVICE ($PHASE)"
                APPLIED=$((APPLIED + 1))
            elif "$TYPE" "$SERVICE" 2>/dev/null; then
                log "$TYPE $SERVICE ($PHASE)"
                APPLIED=$((APPLIED + 1))
            else
                log "$TYPE failed: $SERVICE ($PHASE)"
                FAILED=$((FAILED + 1))
            fi
            ;;
        modprobe)
            MODULE=$(jd_get "$D" "actions.$i.module")
            if ! is_safe_module "$MODULE"; then
                log "reject module name: $MODULE"
                FAILED=$((FAILED + 1))
            elif [ "$DRY_RUN" -eq 1 ]; then
                log "dry-run modprobe $MODULE ($PHASE)"
                APPLIED=$((APPLIED + 1))
            elif modprobe "$MODULE" 2>/dev/null; then
                log "modprobe $MODULE ($PHASE)"
                APPLIED=$((APPLIED + 1))
            else
                log "modprobe failed: $MODULE ($PHASE)"
                FAILED=$((FAILED + 1))
            fi
            ;;
        mount-pack)
            PACK=$(jd_get "$D" "actions.$i.pack")
            if [ -z "$PACK" ]; then
                log "mount-pack: empty pack id"
                FAILED=$((FAILED + 1))
            elif [ "$DRY_RUN" -eq 1 ]; then
                log "dry-run mount-pack $PACK ($PHASE)"
                APPLIED=$((APPLIED + 1))
            elif [ ! -r "$HWPROFILES_DIR/hwpack.sh" ]; then
                log "mount-pack: missing $HWPROFILES_DIR/hwpack.sh"
                FAILED=$((FAILED + 1))
            elif sh "$HWPROFILES_DIR/hwpack.sh" --pack-root "$PACK_ROOT" --state-root "$STATE_ROOT" mount "$PACK" >> "$LOG" 2>&1; then
                log "mount-pack $PACK ($PHASE)"
                APPLIED=$((APPLIED + 1))
            else
                log "mount-pack failed: $PACK ($PHASE)"
                FAILED=$((FAILED + 1))
            fi
            ;;
        set-display-mode)
            log "deferred: set-display-mode is handled by display-fixups in G5b"
            SKIPPED=$((SKIPPED + 1))
            ;;
        *)
            log "unknown/unsafe action type: $TYPE"
            FAILED=$((FAILED + 1))
            ;;
    esac
    i=$((i + 1))
done

log "phase=$PHASE applied=$APPLIED skipped=$SKIPPED failed=$FAILED profile=$(basename "$PROFILE")"
[ "$FAILED" -eq 0 ]
