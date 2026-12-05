#!/system/bin/sh
# hwprobe-boot.sh - fast boot-time hardware probe.
#
# Writes only hwreport-*/manifest.json and hw.json, using sysfs/procfs.
# No dmesg/logcat/dumpsys, no USB/ACPI/firmware/storage inventory.
# Used by hwdetect --live --minimal; not a diagnostic report.

set -u

case "$0" in
    */*) _hpb_dir=${0%/*} ;;
    *) _hpb_dir=. ;;
esac
HWPROFILES_DIR=$(CDPATH= cd -- "$_hpb_dir" 2>/dev/null && pwd)
OUT_BASE=${1:-/data/local/tmp}
if [ "${1:-}" = "--out" ]; then
    OUT_BASE=${2:-/data/local/tmp}
fi
BASE=${HWPROBE_BASE:-23.2-rc2}

PATH="/system/bin:/system/xbin:/vendor/bin:/system_ext/bin:/product/bin:/sbin:/usr/sbin:/usr/bin:/bin:${PATH:-}"
export PATH
umask 077

CREATED=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)
[ -n "$CREATED" ] || CREATED=$(date -u +%FT%TZ)
TS=$(date -u +%Y%m%d-%H%M%S 2>/dev/null)
[ -n "$TS" ] || TS=$$
DIR="$OUT_BASE/hwreport-$TS"
mkdir -p "$DIR" || exit 1

WORK="$DIR/.work"
mkdir -p "$WORK" || exit 1
: > "$WORK/caps.txt"
: > "$WORK/gpu.jsonl"
: > "$WORK/display.jsonl"
: > "$WORK/audio.jsonl"
: > "$WORK/flags.jsonl"
: > "$WORK/modes.jsonl"
: > "$WORK/pci_ids.txt"

add_cap() {
    [ -n "$1" ] || return 0
    grep -qxF "$1" "$WORK/caps.txt" 2>/dev/null || printf '%s\n' "$1" >> "$WORK/caps.txt"
}

read_first() {
    [ -r "$1" ] || return 0
    IFS= read -r _v < "$1" 2>/dev/null || _v=""
    printf '%s' "$_v"
}

json_str() {
    printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')"
}

json_array_file() {
    awk '
        BEGIN { printf "[" }
        {
            if (NR > 1) printf ","
            gsub(/\\/, "\\\\")
            gsub(/"/, "\\\"")
            printf "\"%s\"", $0
        }
        END { printf "]" }
    ' "$1" 2>/dev/null
}

# Wrap already-valid JSON values (one per line) into an array.
json_array_jsonl() {
    awk '
        BEGIN { printf "[" }
        {
            if (NR > 1) printf ","
            printf "%s", $0
        }
        END { printf "]" }
    ' "$1" 2>/dev/null
}

# ---------- CPU ----------
CPU_MODEL=$(sed -n 's/^model name[[:space:]]*: //p' /proc/cpuinfo 2>/dev/null | head -n 1)
[ -n "$CPU_MODEL" ] || CPU_MODEL=$(sed -n 's/^Processor[[:space:]]*: //p' /proc/cpuinfo 2>/dev/null | head -n 1)
CPU_CORES=$(grep -c '^processor[[:space:]]*:' /proc/cpuinfo 2>/dev/null)
[ -n "$CPU_CORES" ] || CPU_CORES=0
CPU_FLAGS=$(sed -n 's/^flags[[:space:]]*: //p' /proc/cpuinfo 2>/dev/null | head -n 1)
printf '%s\n' "$CPU_FLAGS" | tr ' ' '\n' | sed '/^$/d' > "$WORK/flags.jsonl"
CPU_SSE42=false
printf '%s\n' "$CPU_FLAGS" | tr ' ' '\n' | grep -qx sse4_2 && CPU_SSE42=true
if [ "$CPU_SSE42" = true ]; then
    add_cap cpu.sse4_2
else
    add_cap cpu.no_sse4_2
fi
printf '%s\n' "$CPU_FLAGS" | tr ' ' '\n' | grep -qx sse4_1 && add_cap cpu.sse4_1
printf '%s\n' "$CPU_FLAGS" | tr ' ' '\n' | grep -qx avx && add_cap cpu.avx
printf '%s\n' "$CPU_FLAGS" | tr ' ' '\n' | grep -qx avx2 && add_cap cpu.avx2
printf '%s\n' "$CPU_FLAGS" | tr ' ' '\n' | grep -qx lm && add_cap cpu.x86_64

# ---------- DMI ----------
DMI=/sys/class/dmi/id
DMI_SYS_VENDOR=$(read_first "$DMI/sys_vendor")
DMI_PRODUCT_NAME=$(read_first "$DMI/product_name")
DMI_PRODUCT_VERSION=$(read_first "$DMI/product_version")
DMI_BOARD_VENDOR=$(read_first "$DMI/board_vendor")
DMI_BOARD_NAME=$(read_first "$DMI/board_name")
DMI_BIOS_VERSION=$(read_first "$DMI/bios_version")
DMI_BIOS_DATE=$(read_first "$DMI/bios_date")
DMI_CHASSIS_TYPE=$(read_first "$DMI/chassis_type")

# ---------- GPU / DRM ----------
GPU_SEEN=0
for _c in /sys/class/drm/card[0-9]*; do
    [ -d "$_c" ] || continue
    [ -e "$_c/device/vendor" ] || continue
    GPU_SEEN=1
    _card=$(basename "$_c")
    _v=$(read_first "$_c/device/vendor")
    _d=$(read_first "$_c/device/device")
    _drv=""
    if [ -L "$_c/device/driver" ]; then
        _drv=$(basename "$(readlink "$_c/device/driver" 2>/dev/null)" 2>/dev/null)
    elif [ -r "$_c/device/uevent" ]; then
        _drv=$(sed -n 's/^DRIVER=//p' "$_c/device/uevent" 2>/dev/null | head -n 1)
    fi
    _pci=""
    [ -n "$_v" ] && [ -n "$_d" ] && _pci="${_v#0x}:${_d#0x}"
    _addr=$(basename "$(readlink -f "$_c/device" 2>/dev/null)" 2>/dev/null)
    printf '%s\n' "$_pci" >> "$WORK/pci_ids.txt"
    printf '{"card": %s, "pci": %s, "address": %s, "driver": %s}\n' \
        "$(json_str "$_card")" "$(json_str "$_pci")" \
        "$(json_str "$_addr")" "$(json_str "$_drv")" >> "$WORK/gpu.jsonl"

    case "$_drv" in
        i915|xe)
            add_cap gpu.intel
            case "$_d" in
                0x0f31|0x0f32|0x0f33) add_cap gpu.intel.baytrail ;;
            esac
            _genf="/sys/kernel/debug/dri/${_card#card}/i915_capabilities"
            if [ -r "$_genf" ]; then
                _gen=$(grep -E 'gen|graphics version' "$_genf" 2>/dev/null | awk '{print $NF}' | head -n 1)
                [ -n "$_gen" ] && add_cap "gpu.intel.gen$_gen"
            fi
            ;;
        radeon) add_cap gpu.radeon ;;
        amdgpu) add_cap gpu.amdgpu ;;
        virtio_gpu|virtio-pci) add_cap gpu.virtio ;;
        nouveau) add_cap gpu.nouveau ;;
        vmwgfx) add_cap gpu.vmwgfx ;;
        bochs) add_cap gpu.bochs ;;
        mgag200) add_cap gpu.mgag200 ;;
        simpledrm) add_cap gpu.simpledrm ;;
        *) [ -n "$_drv" ] && add_cap "gpu.$_drv" ;;
    esac

    for _conn in "$_c"/card*-*; do
        [ -e "$_conn/status" ] || continue
        _conn_name=$(basename "$_conn" | sed "s/^${_card}-//")
        _status=$(read_first "$_conn/status")
        _enabled=$(read_first "$_conn/enabled")
        : > "$WORK/modes.jsonl"
        if [ -r "$_conn/modes" ]; then
            sed '/^$/d' "$_conn/modes" > "$WORK/modes.jsonl"
        fi
        printf '{"connector": %s, "status": %s, "enabled": %s, "modes": %s}\n' \
            "$(json_str "$_conn_name")" "$(json_str "$_status")" \
            "$(json_str "$_enabled")" "$(json_array_file "$WORK/modes.jsonl")" >> "$WORK/display.jsonl"
        if [ "$_status" = connected ]; then
            case "$_conn_name" in
                eDP*|*eDP*) add_cap display.edp ;;
                HDMI*|*HDMI*) add_cap display.hdmi ;;
                DP*|*DP*) add_cap display.dp ;;
                VGA*|*VGA*) add_cap display.vga ;;
                DVI*|*DVI*) add_cap display.dvi ;;
            esac
        fi
    done
done
[ "$GPU_SEEN" -eq 1 ] || true

# PCI fallback when no DRM card exists yet (recovery/live probe).  This keeps
# the minimal report useful on unknown hardware: the GPU is identified by PCI
# ID even before its kernel driver is loaded.
if [ "$GPU_SEEN" -eq 0 ]; then
    for _d in /sys/bus/pci/devices/*; do
        [ -e "$_d" ] || continue
        _class=$(read_first "$_d/class")
        case "$_class" in
            0x03*)
                _v=$(read_first "$_d/vendor")
                _dev=$(read_first "$_d/device")
                _pci=""
                [ -n "$_v" ] && [ -n "$_dev" ] && _pci="${_v#0x}:${_dev#0x}"
                _addr=$(basename "$_d")
                printf '%s\n' "$_pci" >> "$WORK/pci_ids.txt"
                printf '{"card": "pci", "pci": %s, "address": %s, "driver": null}\n' \
                    "$(json_str "$_pci")" "$(json_str "$_addr")" >> "$WORK/gpu.jsonl"
                case "$_pci" in
                    1002:9836|1002:9807) add_cap gpu.radeon ;;
                    1002:*) add_cap gpu.amd ;;
                    8086:0f31|8086:0f32|8086:0f33)
                        add_cap gpu.intel
                        add_cap gpu.intel.baytrail ;;
                    8086:*) add_cap gpu.intel ;;
                    1af4:*) add_cap gpu.virtio ;;
                    10de:*) add_cap gpu.nouveau ;;
                    15ad:*) add_cap gpu.vmwgfx ;;
                    1234:*) add_cap gpu.bochs ;;
                    102b:*) add_cap gpu.mgag200 ;;
                esac
                ;;
            0x0401*|0x0403*)
                add_cap audio.hda
                ;;
        esac
    done
fi

# ---------- Audio ----------
AUDIO_SEEN=0
if [ -r /proc/asound/cards ]; then
    while IFS= read -r _line; do
        case "$_line" in
            *HDA-Intel*|*HDA*)
                AUDIO_SEEN=1
                add_cap audio.hda
                ;;
        esac
    done < /proc/asound/cards
fi
for _card in /sys/class/sound/card[0-9]*; do
    [ -d "$_card" ] || continue
    _id=$(read_first "$_card/id")
    _num=$(basename "$_card" | sed 's/^card//')
    _drv=""
    if [ -L "$_card/device/driver" ]; then
        _drv=$(basename "$(readlink "$_card/device/driver" 2>/dev/null)" 2>/dev/null)
    fi
    printf '{"card": %s, "id": %s, "number": %s, "driver": %s}\n' \
        "$(json_str "card$_num")" "$(json_str "$_id")" \
        "$(json_str "$_num")" "$(json_str "$_drv")" >> "$WORK/audio.jsonl"
    case "$_drv" in
        snd_hda_intel) add_cap audio.hda ;;
    esac
done
[ "$AUDIO_SEEN" -eq 1 ] || true

# ---------- Network / boot / Android ----------
for _n in /sys/class/net/*; do
    [ -d "$_n" ] || continue
    _name=$(basename "$_n")
    case "$_name" in
        lo|sit*|ip6*) ;;
        eth*|enp*|eno*) add_cap network.ethernet ;;
        wlan*|wlp*) add_cap network.wifi ;;
    esac
done
SLOT_SUFFIX=$(getprop ro.boot.slot_suffix 2>/dev/null)
BOOT_MODE=$(getprop ro.boot.mode 2>/dev/null)
if [ -d /sys/firmware/efi ]; then
    add_cap boot.uefi
fi
[ -n "$SLOT_SUFFIX" ] && add_cap boot.ab
if [ "$(getenforce 2>/dev/null)" = Enforcing ]; then
    add_cap android.selinux_enforcing
fi
case "$(getprop ro.build.characteristics 2>/dev/null)" in
    *tv*) add_cap android.tv ;;
esac

KERNEL_RELEASE=$(uname -r 2>/dev/null)
KERNEL_ABI=$(printf '%s\n' "$KERNEL_RELEASE" | sed -n 's/^\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
[ -n "$KERNEL_ABI" ] || KERNEL_ABI=""
CPU_HASH=$(printf '%s' "$CPU_FLAGS" | cksum 2>/dev/null | awk '{print $1}')
[ -n "$CPU_HASH" ] || CPU_HASH=none
PCI_IDS=$(sort -u "$WORK/pci_ids.txt" 2>/dev/null | tr '\n' ',' | sed 's/,$//')
[ -n "$PCI_IDS" ] || PCI_IDS=none
FP="dmi:${DMI_BOARD_VENDOR:-${DMI_SYS_VENDOR:-unknown}}:${DMI_BOARD_NAME:-${DMI_PRODUCT_NAME:-unknown}};pci:${PCI_IDS};cpu:${CPU_HASH}"

# ---------- JSON ----------
{
    printf '{\n'
    printf '  "cpu": {"model": %s, "cores": %s, "flags": %s, "sse4_2": %s},\n' \
        "$(json_str "$CPU_MODEL")" "${CPU_CORES:-0}" \
        "$(json_array_file "$WORK/flags.jsonl")" "$CPU_SSE42"
    printf '  "gpu": %s,\n' "$(json_array_jsonl "$WORK/gpu.jsonl")"
    printf '  "audio": %s,\n' "$(json_array_jsonl "$WORK/audio.jsonl")"
    printf '  "sound_cards": %s,\n' "$(json_array_jsonl "$WORK/audio.jsonl")"
    printf '  "dmi": {"sys_vendor": %s, "product_name": %s, "product_version": %s, "board_vendor": %s, "board_name": %s, "bios_version": %s, "bios_date": %s, "chassis_type": %s},\n' \
        "$(json_str "$DMI_SYS_VENDOR")" "$(json_str "$DMI_PRODUCT_NAME")" \
        "$(json_str "$DMI_PRODUCT_VERSION")" "$(json_str "$DMI_BOARD_VENDOR")" \
        "$(json_str "$DMI_BOARD_NAME")" "$(json_str "$DMI_BIOS_VERSION")" \
        "$(json_str "$DMI_BIOS_DATE")" "$(json_str "$DMI_CHASSIS_TYPE")"
    printf '  "display": %s,\n' "$(json_array_jsonl "$WORK/display.jsonl")"
    printf '  "boot": {"slot_suffix": %s, "mode": %s, "uefi": %s},\n' \
        "$(json_str "$SLOT_SUFFIX")" "$(json_str "$BOOT_MODE")" \
        "$( [ -d /sys/firmware/efi ] && printf true || printf false )"
    printf '  "kernel": {"kind": "android", "release": %s, "abi": %s},\n' \
        "$(json_str "$KERNEL_RELEASE")" "$(json_str "$KERNEL_ABI")"
    printf '  "android": null,\n'
    printf '  "missing": []\n'
    printf '}\n'
} > "$DIR/hw.json"

sort -u "$WORK/caps.txt" 2>/dev/null | sed '/^$/d' > "$WORK/caps.sorted"
{
    printf '{\n'
    printf '  "schema": "los-tv.hwreport/1",\n'
    printf '  "tool": "hwprobe-boot/0.1",\n'
    printf '  "created": %s,\n' "$(json_str "$CREATED")"
    printf '  "base": %s,\n' "$(json_str "$BASE")"
    printf '  "host": "android",\n'
    printf '  "fingerprint": %s,\n' "$(json_str "$FP")"
    printf '  "kernel_abi": %s,\n' "$(json_str "$KERNEL_ABI")"
    printf '  "capabilities": %s,\n' "$(json_array_file "$WORK/caps.sorted")"
    printf '  "privacy": "sanitized",\n'
    printf '  "serial_policy": "redacted",\n'
    printf '  "build": {"kind": "android", "kernel": %s, "kernel_abi": %s}\n' \
        "$(json_str "$KERNEL_RELEASE")" "$(json_str "$KERNEL_ABI")"
    printf '}\n'
} > "$DIR/manifest.json"

rm -rf "$WORK"
printf '%s\n' "$DIR"
