#!/bin/sh
# hwprobe.sh - collect a sanitized hardware report for los-tv-x86.
#
# Target: Android (toybox) and generic Linux (busybox/dash/bash).
# Requirements: POSIX sh, `set -u`, no bashisms.  Every external tool is
# optional; missing data is written as `unavailable` and listed in
# hw.json -> "missing".
#
# Usage:
#   sh hwprobe.sh --out DIR [--full] [--no-serial] [--tar]
#
# Default output is a directory plus a .tar.gz archive.  `--tar` is accepted
# for explicit/backward-compatible invocation; the archive is always built
# when tar/gzip are available.
#
# Privacy: sanitized by default.  DMI/USB/disk serials, UUIDs, MAC addresses
# and IPv4 addresses are redacted or hashed.  EDID raw data is omitted.
# `--full` is for maintainers: raw hardware identifiers are included, but
# user data (/data, accounts, Wi-Fi/Bluetooth secrets) is still never read.
# `--no-serial` redacts serials even with --full.

set -u

TOOL="hwprobe/0.1"
SCHEMA="los-tv.hwreport/1"
DEFAULT_BASE="23.2-rc2"

PATH="/system/bin:/system/xbin:/vendor/bin:/system_ext/bin:/product/bin:/sbin:/usr/sbin:/usr/bin:/bin:/usr/local/bin:${PATH:-}"
export PATH
umask 077

OUT_BASE="/data/local/tmp"
FULL=0
NO_SERIAL=0
MAKE_TAR=0
MINIMAL=0

usage() {
    cat <<'EOF'
Usage: sh hwprobe.sh --out DIR [--full] [--no-serial] [--tar] [--minimal]

  --out DIR     directory for hwreport-YYYYMMDD-HHMMSS/ and .tar.gz
  --full        include raw hardware identifiers (maintainer use only)
  --no-serial   redact serials even with --full
  --tar         explicitly request the .tar.gz (also created by default)
  --minimal     boot-time probe: CPU/DMI/PCI/GPU/audio/display/boot only;
                skips dmesg/logcat/ACPI/firmware/USB/storage/network/Android
  -h, --help    this help
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --out)
            if [ $# -lt 2 ]; then
                p_err "--out requires a directory"
                exit 2
            fi
            OUT_BASE=$2
            shift 2
            ;;
        --full)
            FULL=1
            shift
            ;;
        --no-serial)
            NO_SERIAL=1
            shift
            ;;
        --tar)
            MAKE_TAR=1
            shift
            ;;
        --minimal)
            MINIMAL=1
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

if [ "$FULL" -eq 1 ]; then
    PRIVACY="full"
else
    PRIVACY="sanitized"
fi
if [ "$NO_SERIAL" -eq 1 ]; then
    SERIAL_POLICY="redacted"
else
    SERIAL_POLICY="raw"
fi
[ "$PRIVACY" = "sanitized" ] && SERIAL_POLICY="redacted"

BASE=${HWPROBE_BASE:-$DEFAULT_BASE}

# ---------- small helpers ----------

p_err() {
    printf '%s\n' "$*" >&2
}

have() {
    command -v "$1" >/dev/null 2>&1
}

now_utc() {
    date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date +%Y-%m-%dT%H:%M:%SZ
}

stamp_utc() {
    date -u +%Y%m%d-%H%M%S 2>/dev/null || date +%Y%m%d-%H%M%S
}

json_str() {
    _js_in=${1:-}
    # One sed instead of multiple tr+sed forks: Android fork/exec is the
    # dominant cost for reports with hundreds of ACPI/PCI entries.
    _js_out=$(printf '%s' "$_js_in" \
        | tr '\t\r\n' '   ' \
        | sed -e 's/[[:cntrl:]]//g' -e 's/\\/\\\\/g' -e 's/"/\\"/g')
    printf '"%s"' "$_js_out"
}

json_str_or_null() {
    if [ -n "${1:-}" ] && [ "$1" != "unavailable" ]; then
        json_str "$1"
    else
        printf 'null'
    fi
}

pci_pair_or_null() {
    # Two sysfs hex values -> "vendor:device" or null.  Avoids a bogus ":".
    if [ -n "${1:-}" ] && [ -n "${2:-}" ]; then
        json_str "${1#0x}:${2#0x}"
    else
        printf 'null'
    fi
}

json_array_from_json() {
    # File contains one already-valid JSON value per line.
    _ja_file=${1:-}
    _ja_first=1
    printf '['
    if [ -f "$_ja_file" ]; then
        while IFS= read -r _ja_line; do
            [ -n "$_ja_line" ] || continue
            if [ "$_ja_first" -eq 1 ]; then
                _ja_first=0
            else
                printf ', '
            fi
            printf '%s' "$_ja_line"
        done < "$_ja_file"
    fi
    printf ']'
}

json_array_from_raw() {
    # File contains one plain text value per line.
    _jr_file=${1:-}
    _jr_first=1
    printf '['
    if [ -f "$_jr_file" ]; then
        while IFS= read -r _jr_line; do
            [ -n "$_jr_line" ] || continue
            if [ "$_jr_first" -eq 1 ]; then
                _jr_first=0
            else
                printf ', '
            fi
            json_str "$_jr_line"
        done < "$_jr_file"
    fi
    printf ']'
}

sanitize_stream() {
    # Sanitized: hide serials, UUIDs, MACs and IPv4 addresses.
    # --full: keep raw hardware IDs except in --no-serial mode.
    if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ]; then
        cat
        return 0
    fi
    if [ "$NO_SERIAL" -eq 1 ]; then
        sed -E \
            -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]*[:=][[:space:]]*)"[^"]*"/\1"[redacted]"/g' \
            -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]*[:=][[:space:]]*)[^[:space:]]+/\1[redacted]/g' \
            -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]+)"[^"]*"/\1"[redacted]"/g' \
            -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]+)[^[:space:]]{3,}/\1[redacted]/g' \
            -e 's/(serialno=)[^[:space:]]+/\1[redacted]/g'
        return 0
    fi
    sed -E \
        -e 's/([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}/[redacted-mac]/g' \
        -e 's/[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/[redacted-uuid]/g' \
        -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]*[:=][[:space:]]*)"[^"]*"/\1"[redacted]"/g' \
        -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]*[:=][[:space:]]*)[^[:space:]]+/\1[redacted]/g' \
        -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]+)"[^"]*"/\1"[redacted]"/g' \
        -e 's/([Ss]erial([[:space:]][Nn]umber)?[[:space:]]+)[^[:space:]]{3,}/\1[redacted]/g' \
        -e 's/(serialno=)[^[:space:]]+/\1[redacted]/g' \
        -e 's/(PARTUUID=)"[^"]*"/\1"[redacted-uuid]"/g' \
        -e 's/(UUID=)"[^"]*"/\1"[redacted-uuid]"/g' \
        -e 's/(PARTUUID=)[^[:space:]]+/\1[redacted-uuid]/g' \
        -e 's/(UUID=)[^[:space:]]+/\1[redacted-uuid]/g' \
        -e 's/(PARTLABEL=)"[^"]*"/\1"[redacted-label]"/g' \
        -e 's/(LABEL=)"[^"]*"/\1"[redacted-label]"/g' \
        -e 's/(PARTLABEL=)[^[:space:]]+/\1[redacted-label]/g' \
        -e 's/(LABEL=)[^[:space:]]+/\1[redacted-label]/g' \
        -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/[redacted-email]/g' \
        -e 's/([0-9]{1,3}\.){3}[0-9]{1,3}/[redacted-ip]/g'
}

sanitize_value() {
    printf '%s' "${1:-}" | sanitize_stream
}

sanitize_log() {
    # Always remove secrets from logcat, even in --full mode.
    sanitize_stream | sed -E \
        -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/[redacted-email]/g' \
        -e 's/([Pp]assword|[Pp]asswd|[Pp]sk|[Ss]sid|[Bb]ssid|[Tt]oken|[Ss]ecret)([[:space:]]*[=:][[:space:]]*)"[^"]*"/\1\2"[redacted]"/g' \
        -e 's/([Pp]assword|[Pp]asswd|[Pp]sk|[Ss]sid|[Bb]ssid|[Tt]oken|[Ss]ecret)([[:space:]]*[=:][[:space:]]*)[^[:space:],"]+/\1\2[redacted]/g' \
        -e 's/(android_id|advertising_id|gsf_id|device_id)[[:space:]]*[=:][[:space:]]*[^[:space:],"]+/\1=[redacted]/g' \
        -e 's/(account|login)[[:space:]]*[=:][[:space:]]*"[^"]*"/\1="[redacted]"/g' \
        -e 's/(account|login)[[:space:]]*[=:][[:space:]]*[^[:space:],"]+/\1=[redacted]/g' \
        -e 's/(auth|credential)[[:space:]]*[=:][[:space:]]*[^[:space:],"]+/\1=[redacted]/g'
}

filter_props() {
    # Drop obvious secret-bearing properties from getprop output.
    grep -vEi '^\[[^]]*(password|passwd|token|secret|api[_-]?key|ssid|bssid|wpa|psk|account|serial|uuid|mac|imei|meid|android_id|gsf_id|advertising_id|oauth)[^]]*\]'
}

read_first() {
    # Builtin read only: no head/tr fork.  Sysfs/procfs values are LF-terminated;
    # CR is stripped for the rare text file that still uses CRLF.
    _rf_file=${1:-}
    _rf_val=""
    if [ -r "$_rf_file" ]; then
        IFS= read -r _rf_val < "$_rf_file" 2>/dev/null || :
        case "$_rf_val" in
            *'
') _rf_val=${_rf_val%'
'} ;;
        esac
        printf '%s' "$_rf_val"
    fi
}

read_trim() {
    _rt_file=${1:-}
    _rt_val=""
    if [ -r "$_rt_file" ]; then
        IFS= read -r _rt_val < "$_rt_file" 2>/dev/null || :
        printf '%s' "$_rt_val" | sed 's/[[:space:]]*$//'
    fi
}

driver_of() {
    _do_path=${1:-}
    _do_name=""
    if [ -L "$_do_path/driver" ]; then
        _do_name=$(basename "$(readlink "$_do_path/driver" 2>/dev/null)" 2>/dev/null)
    fi
    if [ -z "$_do_name" ] && [ -r "$_do_path/uevent" ]; then
        _do_name=$(sed -n 's/^DRIVER=//p' "$_do_path/uevent" 2>/dev/null | head -n 1)
    fi
    printf '%s' "$_do_name"
}

mac_hash() {
    _mh_val=${1:-}
    _mh_out=$(printf '%s' "$_mh_val" | sha256sum 2>/dev/null | cut -c1-12)
    if [ -z "$_mh_out" ]; then
        _mh_out=$(printf '%s' "$_mh_val" | cksum 2>/dev/null | awk '{print $1}')
    fi
    printf '%s' "${_mh_out:-redacted}"
}

mark_missing() {
    printf '%s\n' "${1:-unknown}" >> "$MISSING_FILE"
}

add_cap() {
    printf '%s\n' "${1:-}" >> "$CAP_FILE"
}

# ---------- report structure ----------

ANDROID=0
HOST="linux"
if have getprop; then
    _sdk_probe=$(getprop ro.build.version.sdk 2>/dev/null)
    [ -n "$_sdk_probe" ] && ANDROID=1
fi
if [ "$ANDROID" -eq 1 ]; then
    HOST="android"
fi

STAMP=$(stamp_utc)
CREATED=$(now_utc)
NAME="hwreport-$STAMP"
if [ ! -d "$OUT_BASE" ]; then
    mkdir -p "$OUT_BASE" 2>/dev/null || {
        p_err "cannot create output directory: $OUT_BASE"
        exit 1
    }
fi
DIR="$OUT_BASE/$NAME"
_n=1
while [ -e "$DIR" ]; do
    DIR="$OUT_BASE/$NAME-$_n"
    _n=$((_n + 1))
done
mkdir -p "$DIR" 2>/dev/null || {
    p_err "cannot create report directory: $DIR"
    exit 1
}
NAME=$(basename "$DIR")
WORK="$DIR/.work"
if ! mkdir -p "$WORK" 2>/dev/null; then
    WORK="$OUT_BASE/.hwprobe-work-$$"
    if ! mkdir -p "$WORK" 2>/dev/null; then
        p_err "cannot create work directory"
        exit 1
    fi
fi
MISSING_FILE="$WORK/missing"
CAP_FILE="$WORK/caps"
: > "$MISSING_FILE"
: > "$CAP_FILE"

# Data shared between collectors and the JSON writer.
CPU_MODEL=""
CPU_CORES=0
CPU_FLAGS_RAW="$WORK/cpu_flags.raw"
CPU_SSE42="false"
DMI_SYS_VENDOR=""
DMI_PRODUCT_NAME=""
DMI_PRODUCT_VERSION=""
DMI_BOARD_VENDOR=""
DMI_BOARD_NAME=""
DMI_BIOS_VERSION=""
DMI_BIOS_DATE=""
DMI_CHASSIS_TYPE=""
PCI_FP_IDS="$WORK/pci_fp_ids"
: > "$PCI_FP_IDS"
GPU_DRIVERS=""
DISPLAY_COUNT=0
CAPS_SUMMARY=""
AUDIO_COUNT=0
STORAGE_COUNT=0
NETWORK_COUNT=0
USB_COUNT=0
BLUETOOTH_COUNT=0
CMDLINE_SAN=""
SLOT_SUFFIX=""
BOOT_MODE=""
BOOTLOADER=""
UEFI="false"
KERNEL_RELEASE=$(uname -r 2>/dev/null)
KERNEL_ABI=""
if [ -n "$KERNEL_RELEASE" ]; then
    KERNEL_ABI=$(printf '%s\n' "$KERNEL_RELEASE" | sed -n 's/^\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p')
fi
KERNEL_KIND="linux"
[ "$ANDROID" -eq 1 ] && KERNEL_KIND="android"
ANDROID_JSON="null"
ANDROID_TV="false"
DMESG_OK=0
MODULES_RAW="$WORK/modules.raw"
FIRMWARE_RAW="$WORK/firmware.raw"
FEATURES_RAW="$WORK/features.raw"
BT_ADAPTERS_RAW="$WORK/bt_adapters.raw"
: > "$CPU_FLAGS_RAW"
: > "$MODULES_RAW"
: > "$FIRMWARE_RAW"
: > "$FEATURES_RAW"
: > "$BT_ADAPTERS_RAW"

# ---------- collectors ----------

collect_cpu() {
    : > "$DIR/cpu.txt"
    printf '# CPU\n' >> "$DIR/cpu.txt"

    if [ -r /proc/cpuinfo ]; then
        {
            printf '## /proc/cpuinfo\n'
            sanitize_stream < /proc/cpuinfo
            printf '\n'
        } >> "$DIR/cpu.txt"
    else
        printf '## /proc/cpuinfo\nunavailable\n\n' >> "$DIR/cpu.txt"
        mark_missing "cpu.cpuinfo"
    fi

    CPU_MODEL=$(sed -n 's/^model name[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    if [ -z "$CPU_MODEL" ]; then
        CPU_MODEL=$(sed -n 's/^Model[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    fi
    if [ -z "$CPU_MODEL" ]; then
        CPU_MODEL=$(sed -n 's/^Hardware[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    fi

    _cpu_flags=$(sed -n 's/^flags[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    if [ -z "$_cpu_flags" ]; then
        _cpu_flags=$(sed -n 's/^Features[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo 2>/dev/null | head -n 1)
    fi
    printf '%s\n' "$_cpu_flags" | tr ' ' '\n' | sed '/^$/d' | sort -u > "$CPU_FLAGS_RAW"

    CPU_CORES=$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || true)
    case "${CPU_CORES:-0}" in
        ''|*[!0-9]*) CPU_CORES=0 ;;
    esac

    if grep -qx 'sse4_2' "$CPU_FLAGS_RAW" 2>/dev/null; then
        CPU_SSE42="true"
        add_cap "cpu.sse4_2"
    else
        CPU_SSE42="false"
        add_cap "cpu.no_sse4_2"
    fi
    grep -qx 'sse4_1' "$CPU_FLAGS_RAW" 2>/dev/null && add_cap "cpu.sse4_1"
    grep -qx 'avx' "$CPU_FLAGS_RAW" 2>/dev/null && add_cap "cpu.avx"
    grep -qx 'avx2' "$CPU_FLAGS_RAW" 2>/dev/null && add_cap "cpu.avx2"
    grep -qx 'lm' "$CPU_FLAGS_RAW" 2>/dev/null && add_cap "cpu.x86_64"

    if have lscpu; then
        {
            printf '## lscpu\n'
            lscpu 2>/dev/null | sanitize_stream
            printf '\n'
        } >> "$DIR/cpu.txt"
    else
        printf '## lscpu\nunavailable\n\n' >> "$DIR/cpu.txt"
    fi
}

collect_dmi() {
    : > "$DIR/dmi.txt"
    printf '# DMI/SMBIOS fields (serials/UUIDs redacted unless --full)\n' >> "$DIR/dmi.txt"
    printf '# key: value\n' >> "$DIR/dmi.txt"

    for _f in sys_vendor product_name product_version product_serial product_uuid \
              board_vendor board_name board_version board_serial \
              bios_vendor bios_version bios_date \
              chassis_vendor chassis_type chassis_serial chassis_version \
              product_family product_sku; do
        _p="/sys/class/dmi/id/$_f"
        _v=""
        if [ -r "$_p" ]; then
            case "$_f" in
                *_serial|*_uuid)
                    if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ]; then
                        _v=$(read_first "$_p")
                    else
                        _v="[redacted]"
                    fi
                    ;;
                *)
                    _v=$(read_first "$_p")
                    ;;
            esac
            printf '%s: %s\n' "$_f" "${_v:-unavailable}" >> "$DIR/dmi.txt"
        else
            printf '%s: unavailable\n' "$_f" >> "$DIR/dmi.txt"
            mark_missing "dmi.$_f"
        fi
        case "$_f" in
            sys_vendor) DMI_SYS_VENDOR=$_v ;;
            product_name) DMI_PRODUCT_NAME=$_v ;;
            product_version) DMI_PRODUCT_VERSION=$_v ;;
            board_vendor) DMI_BOARD_VENDOR=$_v ;;
            board_name) DMI_BOARD_NAME=$_v ;;
            bios_version) DMI_BIOS_VERSION=$_v ;;
            bios_date) DMI_BIOS_DATE=$_v ;;
            chassis_type) DMI_CHASSIS_TYPE=$_v ;;
        esac
    done
}

collect_pci() {
    : > "$WORK/pci_all.json"
    : > "$WORK/pci_gpu.json"
    : > "$WORK/pci_audio.json"
    : > "$WORK/pci_net.json"
    : > "$WORK/pci_usbctl.json"
    : > "$WORK/pci_storage.json"
    : > "$WORK/pci_all.tsv"
    : > "$DIR/pci.txt"

    printf '# PCI sysfs inventory\n' >> "$DIR/pci.txt"
    printf '# address vendor device class subsystem driver\n' >> "$DIR/pci.txt"
    _pci_seen=0
    for _d in /sys/bus/pci/devices/*; do
        [ -e "$_d" ] || continue
        _pci_seen=1
        _addr=$(basename "$_d")
        _vendor=$(read_first "$_d/vendor")
        _device=$(read_first "$_d/device")
        _class=$(read_first "$_d/class")
        _subv=$(read_first "$_d/subsystem_vendor")
        _subd=$(read_first "$_d/subsystem_device")
        _drv=$(driver_of "$_d")
        _vshort=${_vendor#0x}
        _dshort=${_device#0x}
        [ -n "$_vshort" ] || _vshort="?"
        [ -n "$_dshort" ] || _dshort="?"
        [ -n "$_class" ] || _class="?"
        printf '%-14s %-8s %-8s %-10s %s:%s %s\n' \
            "$_addr" "$_vshort" "$_dshort" "$_class" "${_subv#0x}" "${_subd#0x}" "$_drv" >> "$DIR/pci.txt"

        printf '%s\t%s\t%s\t%s\t%s\n' \
            "$_addr" "$_vshort:$_dshort" "$_class" "$_drv" "${_subv#0x}:${_subd#0x}" \
            >> "$WORK/pci_all.tsv"
        case "$_class" in
            0x03*|0x0403*|0x02*)
                printf '%s:%s:%s\n' "$_class" "$_vshort" "$_dshort" >> "$PCI_FP_IDS"
                ;;
        esac
        case "$_class" in
            0x0101*) add_cap "storage.ide" ;;
            0x0106*) add_cap "storage.ahci" ;;
            0x0108*) add_cap "storage.nvme" ;;
        esac
        case "$_vendor" in
            0x1af4) add_cap "virtio" ;;
        esac
        # PCI fallback for probe environments that do not load the DRM driver
        # yet.  The probe report must still identify the GPU/audio hardware by
        # PCI ID; this is factual identification, not a guess from ro.hardware.
        case "$_class" in
            0x03*)
                case "$_vshort:$_dshort" in
                    # AMD Kaveri/Radeon legacy (e3000n, C-60) -> radeon
                    1002:9836|1002:9807)
                        add_cap "gpu.radeon" ;;
                    1002:*)
                        # Newer AMD families are handled by amdgpu profiles in
                        # S3; keep a factual capability for the report.
                        add_cap "gpu.amd" ;;
                    # Intel Bay Trail / Valleyview
                    8086:0f31|8086:0f32|8086:0f33)
                        add_cap "gpu.intel"
                        add_cap "gpu.intel.baytrail" ;;
                    8086:*)
                        add_cap "gpu.intel" ;;
                    1af4:*)
                        add_cap "gpu.virtio" ;;
                    10de:*)
                        add_cap "gpu.nouveau" ;;
                    15ad:*)
                        add_cap "gpu.vmwgfx" ;;
                    1234:*)
                        add_cap "gpu.bochs" ;;
                    102b:*)
                        add_cap "gpu.mgag200" ;;
                esac
                ;;
            0x0401*|0x0403*)
                add_cap "audio.hda"
                ;;
        esac
    done
    if [ -s "$WORK/pci_all.tsv" ]; then
        awk -F '\t' '
            function jstr(s) {
                if (s == "") return "null"
                gsub(/[[:cntrl:]]/, " ", s)
                gsub(/\\/, "\\\\", s)
                gsub(/"/, "\\\"", s)
                return "\"" s "\""
            }
            function obj() {
                return sprintf("{\"address\": %s, \"pci\": %s, \"class\": %s, \"driver\": %s, \"subsystem\": %s}",
                    jstr($1), jstr($2), jstr($3), jstr($4), jstr($5))
            }
            {
                all = obj()
                print all > allf
                if (index($3, "0x03") == 1) print all > gpuf
                else if (index($3, "0x0401") == 1 || index($3, "0x0403") == 1) print all > audiof
                else if (index($3, "0x02") == 1) print all > netf
                else if (index($3, "0x0c03") == 1) print all > usbf
                else if (index($3, "0x0101") == 1 || index($3, "0x0106") == 1 || index($3, "0x0108") == 1) print all > storagef
            }
        ' allf="$WORK/pci_all.json" \
          gpuf="$WORK/pci_gpu.json" \
          audiof="$WORK/pci_audio.json" \
          netf="$WORK/pci_net.json" \
          usbf="$WORK/pci_usbctl.json" \
          storagef="$WORK/pci_storage.json" \
          "$WORK/pci_all.tsv"
    fi
    if [ "$_pci_seen" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/pci.txt"
        mark_missing "pci.sysfs"
    fi

    if have lspci || [ -x /system_ext/bin/lspci ]; then
        _lspci=""
        for _lp in /system_ext/bin/lspci /usr/bin/lspci /usr/sbin/lspci /sbin/lspci /system/bin/lspci; do
            if [ -x "$_lp" ]; then
                _lspci=$_lp
                break
            fi
        done
        if [ -z "$_lspci" ]; then
            _lspci=lspci
        fi
        {
            printf '\n## lspci -nnvv\n'
            "$_lspci" -nnvv 2>/dev/null | sanitize_stream | head -n 4000
            printf '\n'
        } >> "$DIR/pci.txt"
    else
        printf '\n## lspci -nnvv\nunavailable\n\n' >> "$DIR/pci.txt"
    fi
}

collect_gpu_drm() {
    : > "$WORK/gpu.json"
    : > "$WORK/display.json"
    : > "$DIR/drm.txt"
    printf '# DRM / GPU / displays\n' >> "$DIR/drm.txt"
    _gpu_seen=0

    for _c in /sys/class/drm/card[0-9]*; do
        [ -d "$_c" ] || continue
        [ -e "$_c/device/vendor" ] || continue
        _gpu_seen=1
        _card=$(basename "$_c")
        _v=$(read_first "$_c/device/vendor")
        _d=$(read_first "$_c/device/device")
        _drv=$(driver_of "$_c/device")
        _pci_addr=$(basename "$(readlink -f "$_c/device" 2>/dev/null)" 2>/dev/null)
        _obj=$(printf '{"card": %s, "pci": %s, "address": %s, "driver": %s}' \
            "$(json_str "$_card")" \
            "$(pci_pair_or_null "$_v" "$_d")" \
            "$(json_str "$_pci_addr")" \
            "$(json_str "$_drv")")
        printf '%s\n' "$_obj" >> "$WORK/gpu.json"
        printf '%s: %s:%s driver=%s address=%s\n' \
            "$_card" "${_v#0x}" "${_d#0x}" "${_drv:-unavailable}" "${_pci_addr:-unavailable}" >> "$DIR/drm.txt"
        GPU_DRIVERS="$GPU_DRIVERS $_drv"

        case "$_drv" in
            i915|xe) add_cap "gpu.intel" ;;
            radeon) add_cap "gpu.radeon" ;;
            amdgpu) add_cap "gpu.amdgpu" ;;
            virtio_gpu|virtio-pci) add_cap "gpu.virtio" ;;
            nouveau) add_cap "gpu.nouveau" ;;
            vmwgfx) add_cap "gpu.vmwgfx" ;;
            bochs) add_cap "gpu.bochs" ;;
            mgag200) add_cap "gpu.mgag200" ;;
            simpledrm) add_cap "gpu.simpledrm" ;;
            *) [ -n "$_drv" ] && add_cap "gpu.$_drv" ;;
        esac

        if [ "$_drv" = "i915" ]; then
            # Valleyview/Bay Trail (0f31/0f32/0f33) needs the legacy
            # drmfb composer + gbm allocator on Android 16.
            case "$_d" in
                0x0f31|0x0f32|0x0f33) add_cap "gpu.intel.baytrail" ;;
            esac
            if [ -r "/sys/kernel/debug/dri/${_card#card}/i915_capabilities" ]; then
                _gen=$(grep -E 'gen|graphics version' "/sys/kernel/debug/dri/${_card#card}/i915_capabilities" 2>/dev/null \
                    | awk '{print $NF}' | head -n 1)
                [ -n "$_gen" ] && add_cap "gpu.intel.gen$_gen"
            fi
        fi
    done

    if [ "$_gpu_seen" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/drm.txt"
        mark_missing "gpu.drm"
        # Fall back to PCI display-class devices for the JSON list.
        if [ -s "$WORK/pci_gpu.json" ]; then
            cp "$WORK/pci_gpu.json" "$WORK/gpu.json"
        fi
    fi

    printf '\n## connectors\n' >> "$DIR/drm.txt"
    _disp_seen=0
    for _c in /sys/class/drm/card[0-9]*-*; do
        [ -d "$_c" ] || continue
        _disp_seen=1
        DISPLAY_COUNT=$((DISPLAY_COUNT + 1))
        _conn=$(basename "$_c")
        _conn=${_conn#card[0-9]*-}
        _status=$(read_first "$_c/status")
        _enabled_raw=$(read_first "$_c/enabled")
        case "$_enabled_raw" in
            enabled) _enabled_json="true" ;;
            disabled) _enabled_json="false" ;;
            *) _enabled_json="null" ;;
        esac
        _modes=$(tr '\n' ' ' < "$_c/modes" 2>/dev/null | sed 's/[[:space:]]*$//')
        printf '%s\n' "$_modes" | tr ' ' '\n' | sed '/^$/d' > "$WORK/modes.raw"

        _edid_bytes=0
        _edid_sha=""
        if [ -r "$_c/edid" ]; then
            _edid_bytes=$(wc -c < "$_c/edid" 2>/dev/null | tr -d ' ')
            case "${_edid_bytes:-0}" in ''|*[!0-9]*) _edid_bytes=0 ;; esac
            _edid_sha=$(sha256sum "$_c/edid" 2>/dev/null | cut -c1-16)
            [ "${_edid_bytes:-0}" -gt 0 ] || _edid_sha=""
        fi

        _obj=$(printf '{"connector": %s, "status": %s, "enabled": %s, "modes": %s, "edid_bytes": %s, "edid_sha256": %s}' \
            "$(json_str "$_conn")" \
            "$(json_str "$_status")" \
            "$_enabled_json" \
            "$(json_array_from_raw "$WORK/modes.raw")" \
            "${_edid_bytes:-0}" \
            "$(json_str_or_null "$_edid_sha")")
        printf '%s\n' "$_obj" >> "$WORK/display.json"

        printf 'connector=%s status=%s enabled=%s edid_bytes=%s edid_sha256=%s\n' \
            "$_conn" "${_status:-unavailable}" "${_enabled_raw:-unavailable}" \
            "${_edid_bytes:-0}" "${_edid_sha:-unavailable}" >> "$DIR/drm.txt"
        printf '  modes: %s\n' "${_modes:-unavailable}" >> "$DIR/drm.txt"

        if [ "$_status" = "connected" ]; then
            case "$_conn" in
                HDMI*|*HDMI*) add_cap "display.hdmi" ;;
                DP*|*DisplayPort*) add_cap "display.dp" ;;
                VGA*|*VGA*) add_cap "display.vga" ;;
                DVI*|*DVI*) add_cap "display.dvi" ;;
                eDP*|*eDP*) add_cap "display.edp" ;;
            esac
        fi

        # Raw EDID and edid-decode only for maintainers with raw serials.
        if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ]; then
            printf '\n## %s EDID raw\n' "$_conn" >> "$DIR/drm.txt"
            if have xxd; then
                xxd -p "$_c/edid" 2>/dev/null >> "$DIR/drm.txt"
            elif have od; then
                od -An -tx1 "$_c/edid" 2>/dev/null | tr -d ' \n' >> "$DIR/drm.txt"
                printf '\n' >> "$DIR/drm.txt"
            else
                printf 'unavailable\n' >> "$DIR/drm.txt"
            fi
            if have edid-decode; then
                printf '\n## %s edid-decode\n' "$_conn" >> "$DIR/drm.txt"
                edid-decode "$_c/edid" 2>/dev/null >> "$DIR/drm.txt"
            fi
        fi
    done
    if [ "$_disp_seen" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/drm.txt"
        mark_missing "display.connectors"
    fi
}

collect_audio() {
    : > "$DIR/audio.txt"
    : > "$WORK/sound_cards.json"
    printf '# Audio\n' >> "$DIR/audio.txt"

    if [ -r /proc/asound/cards ]; then
        printf '## /proc/asound/cards\n' >> "$DIR/audio.txt"
        cat /proc/asound/cards >> "$DIR/audio.txt" 2>/dev/null
        printf '\n' >> "$DIR/audio.txt"
    else
        printf '## /proc/asound/cards\nunavailable\n\n' >> "$DIR/audio.txt"
        mark_missing "audio.asound_cards"
    fi
    if [ -r /proc/asound/codecs ]; then
        printf '## /proc/asound/codecs\n' >> "$DIR/audio.txt"
        cat /proc/asound/codecs >> "$DIR/audio.txt" 2>/dev/null
        printf '\n' >> "$DIR/audio.txt"
    else
        printf '## /proc/asound/codecs\nunavailable (optional)\n\n' >> "$DIR/audio.txt"
    fi
    if have aplay; then
        printf '## aplay -l\n' >> "$DIR/audio.txt"
        aplay -l 2>&1 | sanitize_stream >> "$DIR/audio.txt"
        printf '\n' >> "$DIR/audio.txt"
    else
        printf '## aplay -l\nunavailable\n\n' >> "$DIR/audio.txt"
    fi

    printf '## /sys/class/sound\n' >> "$DIR/audio.txt"
    _audio_seen=0
    for _c in /sys/class/sound/card[0-9]*; do
        [ -d "$_c" ] || continue
        _audio_seen=1
        AUDIO_COUNT=$((AUDIO_COUNT + 1))
        _card=$(basename "$_c")
        _num=$(read_first "$_c/number")
        _id=$(read_first "$_c/id")
        _v=$(read_first "$_c/device/vendor")
        _d=$(read_first "$_c/device/device")
        _drv=$(driver_of "$_c/device")
        _obj=$(printf '{"card": %s, "id": %s, "number": %s, "pci": %s, "driver": %s}' \
            "$(json_str "$_card")" \
            "$(json_str "$_id")" \
            "$(json_str "$_num")" \
            "$(pci_pair_or_null "$_v" "$_d")" \
            "$(json_str "$_drv")")
        printf '%s\n' "$_obj" >> "$WORK/sound_cards.json"
        printf '%s id=%s number=%s pci=%s driver=%s\n' \
            "$_card" "${_id:-unavailable}" "${_num:-?}" \
            "${_v#0x}:${_d#0x}" "${_drv:-unavailable}" >> "$DIR/audio.txt"

        case "$_drv" in
            snd_hda_intel) add_cap "audio.hda" ;;
            snd_usb_audio) add_cap "audio.usb" ;;
            virtio*|snd_virtio*) add_cap "audio.virtio" ;;
        esac
    done
    if [ "$_audio_seen" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/audio.txt"
        mark_missing "audio.sysfs"
    fi
    if grep -qi 'HDMI' /proc/asound/cards 2>/dev/null; then
        add_cap "audio.hdmi"
    fi
    # USB audio devices (interface class 01) are reported via USB, but the
    # capability is useful for profile selection even without a card yet.
    for _i in /sys/bus/usb/devices/*:*; do
        [ -d "$_i" ] || continue
        _ic=$(read_first "$_i/bInterfaceClass")
        if [ "$_ic" = "01" ]; then
            add_cap "audio.usb"
            break
        fi
    done
}

collect_usb() {
    : > "$WORK/usb.json"
    : > "$WORK/usb.tsv"
    : > "$DIR/usb.txt"
    printf '# USB\n' >> "$DIR/usb.txt"

    if have lsusb; then
        printf '## lsusb\n' >> "$DIR/usb.txt"
        lsusb 2>/dev/null | sanitize_stream >> "$DIR/usb.txt"
        printf '\n' >> "$DIR/usb.txt"
    else
        printf '## lsusb\nunavailable\n\n' >> "$DIR/usb.txt"
    fi

    printf '## sysfs devices\n' >> "$DIR/usb.txt"
    _usb_seen=0
    for _u in /sys/bus/usb/devices/*; do
        [ -d "$_u" ] || continue
        [ -r "$_u/idVendor" ] || continue
        _usb_seen=1
        USB_COUNT=$((USB_COUNT + 1))
        _uv=$(read_first "$_u/idVendor")
        _up=$(read_first "$_u/idProduct")
        _ubus=$(read_first "$_u/busnum")
        _udev=$(read_first "$_u/devnum")
        _uprod=$(read_first "$_u/product")
        _uman=$(read_first "$_u/manufacturer")
        _ucls=$(read_first "$_u/bDeviceClass")
        _userial=""
        if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ] && [ -r "$_u/serial" ]; then
            _userial=$(read_first "$_u/serial")
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$_ubus" "$_udev" "$_uv:$_up" "$_ucls" "$_uprod" "$_uman" "$_userial" \
            >> "$WORK/usb.tsv"
        printf 'bus=%s dev=%s id=%s class=%s product=%s manufacturer=%s\n' \
            "${_ubus:-?}" "${_udev:-?}" "$_uv:$_up" "${_ucls:-?}" \
            "${_uprod:-unavailable}" "${_uman:-unavailable}" >> "$DIR/usb.txt"
    done
    if [ -s "$WORK/usb.tsv" ]; then
        awk -F '\t' '
            function jstr(s) {
                if (s == "") return "null"
                gsub(/[[:cntrl:]]/, " ", s)
                gsub(/\\/, "\\\\", s)
                gsub(/"/, "\\\"", s)
                return "\"" s "\""
            }
            {
                printf "{\"bus\": %s, \"device\": %s, \"id\": %s, \"class\": %s, \"product\": %s, \"manufacturer\": %s",
                    jstr($1), jstr($2), jstr($3), jstr($4), jstr($5), jstr($6)
                if ($7 != "") printf ", \"serial\": %s", jstr($7)
                printf "}\n"
            }
        ' "$WORK/usb.tsv" > "$WORK/usb.json"
    fi
    if [ "$_usb_seen" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/usb.txt"
        mark_missing "usb.sysfs"
    fi

    if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ] && have lsusb; then
        printf '\n## lsusb -v\n' >> "$DIR/usb.txt"
        if have timeout; then
            timeout 20 lsusb -v 2>/dev/null | head -n 6000 >> "$DIR/usb.txt"
        else
            lsusb -v 2>/dev/null | head -n 6000 >> "$DIR/usb.txt"
        fi
    fi
}

collect_bluetooth() {
    : > "$WORK/bt_usb.json"
    BLUETOOTH_COUNT=0
    for _h in /sys/class/bluetooth/hci*; do
        [ -e "$_h" ] || continue
        basename "$_h" >> "$BT_ADAPTERS_RAW"
        BLUETOOTH_COUNT=$((BLUETOOTH_COUNT + 1))
    done
    if [ "$BLUETOOTH_COUNT" -gt 0 ]; then
        add_cap "bt.hci"
        add_cap "bluetooth"
    fi

    for _i in /sys/bus/usb/devices/*:*; do
        [ -d "$_i" ] || continue
        _cls=$(read_first "$_i/bInterfaceClass")
        _sub=$(read_first "$_i/bInterfaceSubClass")
        _proto=$(read_first "$_i/bInterfaceProtocol")
        if [ "$_cls" = "e0" ] && [ "$_sub" = "01" ] && [ "$_proto" = "01" ]; then
            _iface=$(basename "$_i")
            _parent=${_iface%%:*}
            _vid=$(read_first "/sys/bus/usb/devices/$_parent/idVendor")
            _pid=$(read_first "/sys/bus/usb/devices/$_parent/idProduct")
            if [ -n "$_vid" ] && [ -n "$_pid" ]; then
                _id_json=$(json_str "$_vid:$_pid")
            else
                _id_json="null"
            fi
            _obj=$(printf '{"interface": %s, "parent": %s, "id": %s}' \
                "$(json_str "$_iface")" \
                "$(json_str "$_parent")" \
                "$_id_json")
            printf '%s\n' "$_obj" >> "$WORK/bt_usb.json"
            add_cap "bt.usb"
            add_cap "bluetooth"
        fi
    done
}

collect_storage() {
    : > "$WORK/storage.json"
    : > "$DIR/storage.txt"
    printf '# Storage\n' >> "$DIR/storage.txt"

    if [ -r /proc/partitions ]; then
        printf '## /proc/partitions\n' >> "$DIR/storage.txt"
        cat /proc/partitions >> "$DIR/storage.txt" 2>/dev/null
        printf '\n' >> "$DIR/storage.txt"
    else
        printf '## /proc/partitions\nunavailable\n\n' >> "$DIR/storage.txt"
        mark_missing "storage.partitions"
    fi

    if have lsblk; then
        printf '## lsblk\n' >> "$DIR/storage.txt"
        lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT 2>/dev/null | sanitize_stream >> "$DIR/storage.txt"
        printf '\n' >> "$DIR/storage.txt"
    else
        printf '## lsblk\nunavailable (optional)\n\n' >> "$DIR/storage.txt"
    fi

    if have blkid; then
        printf '## blkid (sanitized)\n' >> "$DIR/storage.txt"
        blkid 2>/dev/null | sanitize_stream >> "$DIR/storage.txt"
        printf '\n' >> "$DIR/storage.txt"
    else
        printf '## blkid\nunavailable (optional)\n\n' >> "$DIR/storage.txt"
    fi

    printf '## df -h\n' >> "$DIR/storage.txt"
    df -h 2>/dev/null | sanitize_stream | head -n 80 >> "$DIR/storage.txt"
    printf '\n' >> "$DIR/storage.txt"

    printf '## /sys/block\n' >> "$DIR/storage.txt"
    _st_seen=0
    for _b in /sys/block/*; do
        [ -d "$_b" ] || continue
        _name=$(basename "$_b")
        case "$_name" in
            loop*|ram*|zram*|dm-*|sr*) continue ;;
        esac
        _st_seen=1
        STORAGE_COUNT=$((STORAGE_COUNT + 1))
        _size=$(read_first "$_b/size")
        case "${_size:-0}" in ''|*[!0-9]*) _size=0 ;; esac
        _ro=$(read_first "$_b/ro")
        _rem=$(read_first "$_b/removable")
        _model=$(read_trim "$_b/device/model")
        _drv=$(driver_of "$_b/device")
        _size_bytes=$(awk -v s="$_size" 'BEGIN { printf "%.0f", s * 512 }' 2>/dev/null)
        case "${_size_bytes:-0}" in ''|*[!0-9]*) _size_bytes=0 ;; esac
        _serial_json="null"
        _wwid_json="null"
        if [ -e "$_b/device/serial" ]; then
            if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ]; then
                _serial_json=$(json_str "$(read_first "$_b/device/serial")")
            else
                _serial_json=$(json_str "[redacted]")
            fi
        fi
        if [ -e "$_b/wwid" ]; then
            if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ]; then
                _wwid_json=$(json_str "$(read_first "$_b/wwid")")
            else
                _wwid_json=$(json_str "[redacted]")
            fi
        fi
        case "${_ro:-0}" in 1) _ro_json="true" ;; *) _ro_json="false" ;; esac
        case "${_rem:-0}" in 1) _rem_json="true" ;; *) _rem_json="false" ;; esac
        _obj=$(printf '{"name": %s, "size_bytes": %s, "size_sectors": %s, "ro": %s, "removable": %s, "model": %s, "driver": %s, "serial": %s, "wwid": %s}' \
            "$(json_str "$_name")" \
            "$_size_bytes" \
            "$_size" \
            "$_ro_json" \
            "$_rem_json" \
            "$(json_str_or_null "$_model")" \
            "$(json_str "$_drv")" \
            "$_serial_json" \
            "$_wwid_json")
        printf '%s\n' "$_obj" >> "$WORK/storage.json"
        printf '%s size_bytes=%s size_sectors=%s ro=%s removable=%s model=%s driver=%s serial=%s wwid=%s\n' \
            "$_name" "$_size_bytes" "$_size" "${_ro:-?}" "${_rem:-?}" \
            "${_model:-unavailable}" "${_drv:-unavailable}" \
            "$(printf '%s' "$_serial_json" | tr -d '"')" \
            "$(printf '%s' "$_wwid_json" | tr -d '"')" >> "$DIR/storage.txt"

        case "$_drv" in
            ahci|ata_piix|ata_generic) add_cap "storage.ahci" ;;
            nvme) add_cap "storage.nvme" ;;
            virtio_blk|virtio-pci|virtio*) add_cap "storage.virtio" ;;
            usb-storage|uas) add_cap "storage.usb" ;;
        esac
    done
    if [ "$_st_seen" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/storage.txt"
        mark_missing "storage.block"
    fi
}

collect_network() {
    : > "$WORK/network.json"
    _net_seen=0
    for _n in /sys/class/net/*; do
        [ -d "$_n" ] || continue
        _name=$(basename "$_n")
        case "$_name" in
            lo|erspan*|gre*|gretap*|ip6*|sit*|tunl*|docker*|veth*|virbr*|br-*) continue ;;
        esac
        _net_seen=1
        NETWORK_COUNT=$((NETWORK_COUNT + 1))
        _mac=$(read_first "$_n/address")
        _mac_hash=""
        if [ -n "$_mac" ] && [ "$_mac" != "00:00:00:00:00:00" ]; then
            _mac_hash=$(mac_hash "$_mac")
        fi
        _drv=$(driver_of "$_n/device")
        _pci_raw=$(basename "$(readlink -f "$_n/device" 2>/dev/null)" 2>/dev/null)
        case "$_pci_raw" in
            [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F]:[0-9a-fA-F][0-9a-fA-F].[0-9a-fA-F])
                _pci=$_pci_raw
                ;;
            *)
                _pci=""
                ;;
        esac
        _state=$(read_first "$_n/operstate")
        _mtu=$(read_first "$_n/mtu")
        if [ "$PRIVACY" = "full" ] && [ "$NO_SERIAL" -eq 0 ]; then
            _mac_field=$(printf '"mac": %s, ' "$(json_str "$_mac")")
        else
            _mac_field=""
        fi
        _obj=$(printf '{%s"name": %s, "mac_hash": %s, "driver": %s, "pci": %s, "operstate": %s, "mtu": %s}' \
            "$_mac_field" \
            "$(json_str "$_name")" \
            "$(json_str_or_null "$_mac_hash")" \
            "$(json_str "$_drv")" \
            "$(json_str_or_null "$_pci")" \
            "$(json_str "$_state")" \
            "$(json_str "$_mtu")")
        printf '%s\n' "$_obj" >> "$WORK/network.json"

        case "$_drv" in
            r8169|e1000|e1000e|igb|igc|tg3|8139*|virtio_net|vmxnet3) add_cap "network.ethernet" ;;
            iwlwifi|iwlmvm|ath*|rtw*|rtl*|mt76*|brcmfmac|brcmsmac) add_cap "network.wifi" ;;
        esac
        [ -d "$_n/wireless" ] && add_cap "network.wifi"
    done
    if [ "$_net_seen" -eq 0 ]; then
        mark_missing "network.sysfs"
    fi
}

collect_boot() {
    : > "$DIR/boot.txt"
    printf '# Boot\n' >> "$DIR/boot.txt"

    if [ -r /proc/cmdline ]; then
        CMDLINE_SAN=$(cat /proc/cmdline 2>/dev/null | tr '\n' ' ' | sanitize_stream | sed 's/[[:space:]]*$//')
        printf '## /proc/cmdline\n%s\n\n' "$CMDLINE_SAN" >> "$DIR/boot.txt"
    else
        printf '## /proc/cmdline\nunavailable\n\n' >> "$DIR/boot.txt"
        mark_missing "boot.cmdline"
    fi

    if [ "$PRIVACY" = "full" ]; then
        printf '## uname -a\n' >> "$DIR/boot.txt"
        uname -a 2>/dev/null | sanitize_stream >> "$DIR/boot.txt"
    else
        printf '## uname -srm (hostname omitted in sanitized mode)\n' >> "$DIR/boot.txt"
        uname -srm 2>/dev/null | sanitize_stream >> "$DIR/boot.txt"
    fi
    printf '\n' >> "$DIR/boot.txt"

    for _f in /boot/grub/android.cfg /boot/grub/tvres.cfg /boot/grub/grubenv /boot/grub/grub.cfg; do
        printf '## %s\n' "$_f" >> "$DIR/boot.txt"
        if [ -r "$_f" ]; then
            sanitize_stream < "$_f" 2>/dev/null | head -n 800 >> "$DIR/boot.txt"
            printf '\n' >> "$DIR/boot.txt"
        else
            printf 'unavailable\n\n' >> "$DIR/boot.txt"
        fi
    done

    if have efibootmgr; then
        printf '## efibootmgr -v\n' >> "$DIR/boot.txt"
        efibootmgr -v 2>/dev/null | sanitize_stream | head -n 120 >> "$DIR/boot.txt"
        printf '\n' >> "$DIR/boot.txt"
    fi

    printf '## /boot listing\n' >> "$DIR/boot.txt"
    ls -l /boot 2>/dev/null >> "$DIR/boot.txt"
    ls -l /boot/grub 2>/dev/null | head -n 80 >> "$DIR/boot.txt"
    printf '\n' >> "$DIR/boot.txt"

    if [ "$ANDROID" -eq 1 ]; then
        SLOT_SUFFIX=$(getprop ro.boot.slot_suffix 2>/dev/null)
        BOOT_MODE=$(getprop ro.boot.mode 2>/dev/null)
        BOOTLOADER=$(getprop ro.boot.bootloader 2>/dev/null)
    fi
    if [ -z "$SLOT_SUFFIX" ] && [ -n "$CMDLINE_SAN" ]; then
        SLOT_SUFFIX=$(printf '%s' "$CMDLINE_SAN" | sed -n 's/.*androidboot.slot_suffix=\([^ ]*\).*/\1/p')
    fi
    if [ -z "$BOOT_MODE" ] && [ -n "$CMDLINE_SAN" ]; then
        BOOT_MODE=$(printf '%s' "$CMDLINE_SAN" | sed -n 's/.*androidboot.mode=\([^ ]*\).*/\1/p')
    fi
    if [ -d /sys/firmware/efi ]; then
        UEFI="true"
        add_cap "boot.uefi"
    fi
    [ -n "$SLOT_SUFFIX" ] && add_cap "boot.ab"

    printf '## summary\nslot_suffix=%s boot_mode=%s bootloader=%s uefi=%s\n' \
        "${SLOT_SUFFIX:-unavailable}" "${BOOT_MODE:-unavailable}" \
        "${BOOTLOADER:-unavailable}" "$UEFI" >> "$DIR/boot.txt"
}

collect_kernel() {
    : > "$DIR/modules.txt"
    : > "$DIR/dmesg.txt"
    : > "$DIR/firmware.txt"
    : > "$DIR/module_params.txt"
    : > "$WORK/module_params.raw"
    printf '# safe module parameters (allowlist)\n' >> "$WORK/module_params.raw"
    _mp_seen=0
    for _m in snd_hda_intel snd_hda_codec radeon amdgpu i915 btusb usbcore virtio_gpu drm; do
        [ -d "/sys/module/$_m/parameters" ] || continue
        _mp_seen=1
        printf '## %s\n' "$_m" >> "$WORK/module_params.raw"
        for _p in /sys/module/"$_m"/parameters/*; do
            [ -f "$_p" ] || continue
            _pv=$(read_first "$_p")
            printf '%s=%s\n' "$(basename "$_p")" "$_pv" >> "$WORK/module_params.raw"
        done
    done
    if [ "$_mp_seen" -eq 1 ]; then
        # One sanitize pass over the whole allowlist instead of one per
        # parameter (Android has large arrays and a slow toybox sed).
        sanitize_stream < "$WORK/module_params.raw" >> "$DIR/module_params.txt"
    else
        printf 'unavailable\n' >> "$DIR/module_params.txt"
    fi

    if [ -r /proc/modules ]; then
        awk '{print $1}' /proc/modules 2>/dev/null | sed '/^$/d' | sort -u > "$MODULES_RAW"
        printf '# /proc/modules\n' >> "$DIR/modules.txt"
        cat /proc/modules >> "$DIR/modules.txt" 2>/dev/null
        printf '\n' >> "$DIR/modules.txt"
    elif have lsmod; then
        lsmod 2>/dev/null | awk 'NR > 1 {print $1}' | sed '/^$/d' | sort -u > "$MODULES_RAW"
        printf '# lsmod\n' >> "$DIR/modules.txt"
        lsmod 2>/dev/null >> "$DIR/modules.txt"
        printf '\n' >> "$DIR/modules.txt"
    else
        printf 'unavailable\n' >> "$DIR/modules.txt"
        mark_missing "kernel.modules"
    fi
    if have lsmod; then
        printf '## lsmod\n' >> "$DIR/modules.txt"
        lsmod 2>/dev/null >> "$DIR/modules.txt"
        printf '\n' >> "$DIR/modules.txt"
    fi

    : > "$WORK/dmesg.raw"
    : > "$WORK/dmesg.full"
    if have dmesg; then
        dmesg 2>/dev/null > "$WORK/dmesg.full"
    fi
    if [ ! -s "$WORK/dmesg.full" ] && have logcat; then
        if have timeout; then
            timeout 30 logcat -d -b kernel -t 4000 2>/dev/null > "$WORK/dmesg.full"
        else
            logcat -d -b kernel -t 4000 2>/dev/null > "$WORK/dmesg.full"
        fi
    fi
    if [ ! -s "$WORK/dmesg.full" ] && have journalctl; then
        journalctl -k --no-pager 2>/dev/null > "$WORK/dmesg.full"
    fi
    if [ -s "$WORK/dmesg.full" ]; then
        tail -n 4000 "$WORK/dmesg.full" | sanitize_stream > "$WORK/dmesg.raw"
    fi

    if [ -s "$WORK/dmesg.raw" ]; then
        DMESG_OK=1
        printf '# dmesg (last 4000 lines, sanitized)\n' >> "$DIR/dmesg.txt"
        cat "$WORK/dmesg.raw" >> "$DIR/dmesg.txt"
        printf '\n' >> "$DIR/dmesg.txt"
        sanitize_stream < "$WORK/dmesg.full" 2>/dev/null \
            | grep -iE 'firmware|Direct firmware load' \
            | sort -u | head -n 80 > "$FIRMWARE_RAW"
        if [ -s "$FIRMWARE_RAW" ]; then
            printf '# firmware-related dmesg lines\n' >> "$DIR/firmware.txt"
            cat "$FIRMWARE_RAW" >> "$DIR/firmware.txt"
            printf '\n' >> "$DIR/firmware.txt"
        else
            printf 'no firmware-related lines in dmesg\n' >> "$DIR/firmware.txt"
        fi
    else
        printf 'unavailable\n' >> "$DIR/dmesg.txt"
        printf 'unavailable\n' >> "$DIR/firmware.txt"
        mark_missing "kernel.dmesg"
    fi
}

acpi_printable() {
    # Read a fixed-width ACPI header field and keep printable ASCII only.
    dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null \
        | tr -cd '[:print:]' | sed 's/[[:space:]]*$//'
}

collect_acpi() {
    : > "$DIR/acpi.txt"
    : > "$WORK/acpi_tables.json"
    : > "$WORK/acpi_devices.json"
    printf '# ACPI tables (header fields only; no serials/OEM payload)\n' >> "$DIR/acpi.txt"
    printf '# signature size oem_id oem_table_id revision\n' >> "$DIR/acpi.txt"
    _acpi_tables=0
    for _t in /sys/firmware/acpi/tables/*; do
        [ -f "$_t" ] || continue
        [ -r "$_t" ] || continue
        _sig=$(basename "$_t")
        _size=$(wc -c "$_t" 2>/dev/null | awk '{print $1}')
        case "${_size:-0}" in ''|*[!0-9]*) _size=0 ;; esac
        _oem=$(acpi_printable "$_t" 10 6)
        _oemtab=$(acpi_printable "$_t" 16 8)
        _rev=$(dd if="$_t" bs=1 skip=8 count=1 2>/dev/null \
            | od -An -tu1 2>/dev/null | tr -d ' \n')
        [ -n "$_rev" ] || _rev=0
        _acpi_tables=$((_acpi_tables + 1))
        _obj=$(printf '{"signature": %s, "size": %s, "oem_id": %s, "oem_table_id": %s, "revision": %s}' \
            "$(json_str "$_sig")" "${_size:-0}" \
            "$(json_str_or_null "$_oem")" "$(json_str_or_null "$_oemtab")" \
            "${_rev:-0}")
        printf '%s\n' "$_obj" >> "$WORK/acpi_tables.json"
        printf '%-4s %-8s %-6s %-8s %s\n' "$_sig" "${_size:-0}" \
            "${_oem:-?}" "${_oemtab:-?}" "${_rev:-0}" >> "$DIR/acpi.txt"
    done
    if [ "$_acpi_tables" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/acpi.txt"
        mark_missing "acpi.tables"
    fi

    printf '\n# ACPI devices (UID is hashed; no raw UID/serial)\n' >> "$DIR/acpi.txt"
    printf '# path hid cid uid_hash status driver modalias\n' >> "$DIR/acpi.txt"
    _acpi_devs=0
    _acpi_hids="$WORK/acpi.hids"
    _acpi_tsv="$WORK/acpi_devices.tsv"
    : > "$_acpi_hids"
    : > "$_acpi_tsv"
    for _d in /sys/bus/acpi/devices/*; do
        [ -d "$_d" ] || continue
        _acpi_devs=$((_acpi_devs + 1))
        _hid=""; _cid=""; _uid=""; _status=""; _modalias=""
        [ -r "$_d/hid" ] && IFS= read -r _hid < "$_d/hid"
        [ -r "$_d/cid" ] && IFS= read -r _cid < "$_d/cid"
        [ -r "$_d/uid" ] && IFS= read -r _uid < "$_d/uid"
        [ -r "$_d/status" ] && IFS= read -r _status < "$_d/status"
        [ -r "$_d/modalias" ] && IFS= read -r _modalias < "$_d/modalias"
        _uid_hash=""
        [ -n "$_uid" ] && _uid_hash=$(mac_hash "$_uid")
        _drv=$(driver_of "$_d")
        [ -n "$_hid" ] && printf '%s\n' "$_hid" >> "$_acpi_hids"
        for _c in $_cid; do
            [ -n "$_c" ] && printf '%s\n' "$_c" >> "$_acpi_hids"
        done
        _name=$(basename "$_d")
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
            "$_name" "$_hid" "$_cid" "$_uid_hash" "$_status" "$_drv" "$_modalias" \
            >> "$_acpi_tsv"
        printf '%s %s %s %s %s %s %s\n' "$_name" \
            "${_hid:-?}" "${_cid:--}" "${_uid_hash:--}" "${_status:-?}" \
            "${_drv:--}" "${_modalias:--}" >> "$DIR/acpi.txt"
    done
    if [ "$_acpi_devs" -gt 0 ]; then
        # Batch JSON conversion: one awk instead of six json_str forks per device.
        awk -F '\t' '
            function jstr(s) {
                if (s == "") return "null"
                gsub(/[[:cntrl:]]/, " ", s)
                gsub(/\\/, "\\\\", s)
                gsub(/"/, "\\\"", s)
                return "\"" s "\""
            }
            {
                printf "{\"path\": %s, \"hid\": %s, \"cid\": %s, \"uid_hash\": %s, \"status\": %s, \"driver\": %s, \"modalias\": %s}\n",
                    jstr($1), jstr($2), jstr($3), jstr($4), jstr($5), jstr($6), jstr($7)
            }
        ' "$_acpi_tsv" > "$WORK/acpi_devices.json"
    fi
    if [ "$_acpi_devs" -eq 0 ]; then
        printf 'unavailable\n' >> "$DIR/acpi.txt"
        mark_missing "acpi.devices"
    fi
    [ "$_acpi_tables" -gt 0 ] || [ "$_acpi_devs" -gt 0 ] && add_cap "acpi"
    sort -u "$_acpi_hids" 2>/dev/null | sed '/^$/d' | head -n 200 > "$DIR/acpi_hids.txt" 2>/dev/null || :
}

collect_modaliases() {
    : > "$DIR/modalias.txt"
    : > "$WORK/alias_sources.json"
    : > "$WORK/alias_resolved.json"
    : > "$WORK/modalias.list"
    : > "$WORK/aliases.combined"
    printf '# modalias -> module (modules.alias), read-only resolution\n' >> "$DIR/modalias.txt"

    # Collect device modaliases first (unique; first path wins).
    for _base in /sys/bus/pci/devices /sys/bus/usb/devices \
                 /sys/bus/acpi/devices /sys/bus/platform/devices; do
        for _d in "$_base"/*; do
            [ -r "$_d/modalias" ] || continue
            _m=$(read_first "$_d/modalias")
            [ -n "$_m" ] || continue
            printf '%s\t%s\n' "$_m" "$_d" >> "$WORK/modalias.list"
        done
    done
    if [ -s "$WORK/modalias.list" ]; then
        awk -F '\t' '!seen[$1]++' "$WORK/modalias.list" > "$WORK/modalias.uniq"
        mv "$WORK/modalias.uniq" "$WORK/modalias.list"
    fi

    _alias_seen=" "
    for _af in "/lib/modules/$KERNEL_RELEASE/modules.alias" \
               "/vendor/lib/modules/modules.alias" \
               "/system/lib/modules/modules.alias" \
               "/system/vendor/lib/modules/modules.alias" \
               "/usr/lib/modules/$KERNEL_RELEASE/modules.alias"; do
        [ -r "$_af" ] || continue
        _ar=$(readlink -f "$_af" 2>/dev/null)
        [ -n "$_ar" ] || _ar=$_af
        case "$_alias_seen" in *" $_ar "*) continue ;; esac
        _alias_seen="$_alias_seen$_ar "
        _lines=$(wc -l < "$_af" 2>/dev/null | tr -d ' ')
        case "${_lines:-0}" in ''|*[!0-9]*) _lines=0 ;; esac
        _sha=$(sha256sum "$_af" 2>/dev/null | cut -c1-16)
        [ -n "$_sha" ] || _sha=""
        _obj=$(printf '{"path": %s, "lines": %s, "sha256": %s}' \
            "$(json_str "$_ar")" "${_lines:-0}" "$(json_str_or_null "$_sha")")
        printf '%s\n' "$_obj" >> "$WORK/alias_sources.json"
        cat "$_af" >> "$WORK/aliases.combined" 2>/dev/null
    done
    if [ ! -s "$WORK/alias_sources.json" ]; then
        printf 'unavailable (modules.alias not found)\n' >> "$DIR/modalias.txt"
        mark_missing "kernel.modules_alias"
    fi

    if [ -s "$WORK/modalias.list" ] && [ -s "$WORK/aliases.combined" ]; then
        # Resolve without loading modules.  First matching alias wins, as in
        # libkmod.  Alias files are whitespace-separated; modalias.list lines
        # are "<modalias>\t<device>".
        awk '
            function glob2re(g,   i, n, c, c2, out, cls) {
                out = ""; n = length(g); i = 1
                while (i <= n) {
                    c = substr(g, i, 1)
                    if (c == "*") out = out ".*"
                    else if (c == "?") out = out "."
                    else if (c == "[") {
                        cls = "["
                        i++
                        c2 = substr(g, i, 1)
                        if (c2 == "!") { cls = cls "^"; i++ }
                        while (i <= n) {
                            c2 = substr(g, i, 1)
                            if (c2 == "]") break
                            cls = cls c2
                            i++
                        }
                        out = out cls "]"
                    } else if (index(".+()|^$\\{}", c) > 0) out = out "\\" c
                    else out = out c
                    i++
                }
                return "^" out "$"
            }
            NR == FNR {
                if ($1 != "alias" || NF < 3) next
                np++
                # Kernel alias files use lowercase hex; sysfs modalias may
                # use uppercase hex.  Match case-insensitively.
                pat[np] = tolower($2)
                mod[np] = $3
                next
            }
            {
                m = $1; dev = $2; found = ""; ml = tolower(m)
                for (i = 1; i <= np; i++) {
                    if (ml ~ glob2re(pat[i])) { found = mod[i]; break }
                }
                printf "%s\t%s\t%s\n", m, dev, (found == "" ? "-" : found)
            }
        ' "$WORK/aliases.combined" "$WORK/modalias.list" > "$WORK/modalias.resolved" 2>/dev/null
        _n=0
        while IFS='	' read -r _m _dev _mod; do
            [ -n "$_m" ] || continue
            if [ "$_mod" = "-" ]; then
                _mod_json="null"
            else
                _mod_json=$(json_str "$_mod")
                _n=$((_n + 1))
            fi
            _obj=$(printf '{"modalias": %s, "device": %s, "module": %s}' \
                "$(json_str "$_m")" "$(json_str "$_dev")" "$_mod_json")
            printf '%s\n' "$_obj" >> "$WORK/alias_resolved.json"
            printf '%s -> %s\n' "$_m" "${_mod:--}" >> "$DIR/modalias.txt"
        done < "$WORK/modalias.resolved"
        [ "$_n" -gt 0 ] && add_cap "modules.alias_match"
    else
        printf 'unavailable (no modaliases or no modules.alias)\n' >> "$DIR/modalias.txt"
        [ -s "$WORK/modalias.list" ] || mark_missing "modalias.devices"
    fi
}

collect_firmware_inventory() {
    : > "$DIR/firmware_files.txt"
    : > "$WORK/fw_dirs.json"
    : > "$WORK/fw_files.json"
    : > "$WORK/fw_files.tsv"
    printf '# firmware files (relative name and size; host paths relative to listed root)\n' >> "$DIR/firmware_files.txt"
    _fw_total=0
    _fw_bytes=0
    _fw_dirs=0
    _fw_seen=" "
    for _fd in /vendor/firmware /lib/firmware /system/lib/firmware \
               /system/vendor/firmware /usr/lib/firmware; do
        [ -d "$_fd" ] || continue
        _fr=$(readlink -f "$_fd" 2>/dev/null)
        [ -n "$_fr" ] || _fr=$_fd
        case "$_fw_seen" in *" $_fr "*) continue ;; esac
        _fw_seen="$_fw_seen$_fr "
        _fw_dirs=$((_fw_dirs + 1))
        find "$_fd" -type f 2>/dev/null | sort | head -n 20000 > "$WORK/fw.list"
        # Bulk stat to avoid one fork per firmware file (Android has thousands).
        if have xargs && have wc; then
            xargs -n 200 wc -c < "$WORK/fw.list" 2>/dev/null \
                | awk 'NF >= 2 && $NF != "total" { print $1 "\t" substr($0, index($0, $2)) }' \
                > "$WORK/fw.sizes"
        fi
        if [ ! -s "$WORK/fw.sizes" ] && [ -s "$WORK/fw.list" ]; then
            : > "$WORK/fw.sizes"
            while IFS= read -r _f; do
                [ -n "$_f" ] || continue
                _sz=$(wc -c "$_f" 2>/dev/null | awk '{print $1}')
                case "${_sz:-0}" in ''|*[!0-9]*) _sz=0 ;; esac
                printf '%s\t%s\n' "$_sz" "$_f" >> "$WORK/fw.sizes"
            done < "$WORK/fw.list"
        fi
        _count=0
        _bytes=0
        while IFS='	' read -r _sz _f; do
            [ -n "$_f" ] || continue
            case "${_sz:-0}" in ''|*[!0-9]*) _sz=0 ;; esac
            _rel=${_f#"$_fd"/}
            _count=$((_count + 1))
            _bytes=$((_bytes + _sz))
            printf '%s/%s %s\n' "$_fd" "$_rel" "$_sz" >> "$DIR/firmware_files.txt"
            if [ "$_fw_total" -lt 1000 ]; then
                printf '%s\t%s\n' "$_fd/$_rel" "$_sz" >> "$WORK/fw_files.tsv"
            fi
            _fw_total=$((_fw_total + 1))
            _fw_bytes=$((_fw_bytes + _sz))
        done < "$WORK/fw.sizes"
        _obj=$(printf '{"path": %s, "files": %s, "bytes": %s}' \
            "$(json_str "$_fr")" "$_count" "$_bytes")
        printf '%s\n' "$_obj" >> "$WORK/fw_dirs.json"
        printf '\n# %s: files=%s bytes=%s\n' "$_fd" "$_count" "$_bytes" >> "$DIR/firmware_files.txt"
    done
    if [ -s "$WORK/fw_files.tsv" ]; then
        awk -F '\t' '
            function jstr(s) {
                gsub(/[[:cntrl:]]/, " ", s)
                gsub(/\\/, "\\\\", s)
                gsub(/"/, "\\\"", s)
                return "\"" s "\""
            }
            { printf "{\"name\": %s, \"size\": %s}\n", jstr($1), $2 }
        ' "$WORK/fw_files.tsv" > "$WORK/fw_files.json"
    fi
    if [ "$_fw_dirs" -eq 0 ]; then
        printf 'unavailable (no firmware directories)\n' >> "$DIR/firmware_files.txt"
        mark_missing "firmware.inventory"
    else
        add_cap "firmware.inventory"
    fi
    printf '\n# total: files=%s bytes=%s (JSON list capped at 1000; full list in firmware_files.txt)\n' \
        "$_fw_total" "$_fw_bytes" >> "$DIR/firmware_files.txt"
    if [ -f "$DIR/firmware.txt" ]; then
        printf '\n# firmware inventory\n' >> "$DIR/firmware.txt"
        printf 'dirs=%s files=%s bytes=%s\n' "$_fw_dirs" "$_fw_total" "$_fw_bytes" >> "$DIR/firmware.txt"
    fi
}

collect_android() {
    [ "$ANDROID" -eq 1 ] || return 0
    : > "$DIR/android.txt"
    printf '# Android\n' >> "$DIR/android.txt"

    printf '## getprop (filtered)\n' >> "$DIR/android.txt"
    getprop 2>/dev/null | filter_props | sanitize_stream >> "$DIR/android.txt"
    printf '\n' >> "$DIR/android.txt"

    _af=$(getprop ro.build.fingerprint 2>/dev/null)
    [ -n "$_af" ] || _af=$(getprop ro.product.build.fingerprint 2>/dev/null)
    _ai=$(getprop ro.build.version.incremental 2>/dev/null)
    [ -n "$_ai" ] || _ai=$(getprop ro.product.build.version.incremental 2>/dev/null)
    _ar=$(getprop ro.build.version.release 2>/dev/null)
    [ -n "$_ar" ] || _ar=$(getprop ro.product.build.version.release 2>/dev/null)
    _as=$(getprop ro.build.version.sdk 2>/dev/null)
    [ -n "$_as" ] || _as=$(getprop ro.product.build.version.sdk 2>/dev/null)
    _ap=$(getprop ro.build.version.security_patch 2>/dev/null)
    [ -n "$_ap" ] || _ap=$(getprop ro.product.build.version.security_patch 2>/dev/null)
    _ah=$(getprop ro.hardware 2>/dev/null)
    _ag=$(getprop ro.hardware.gralloc 2>/dev/null)
    _ahw=$(getprop debug.sf.hwc_service_name 2>/dev/null)
    _ae=$(getprop ro.hardware.egl 2>/dev/null)
    _av=$(getprop ro.hardware.vulkan 2>/dev/null)
    _aa=$(getprop ro.hardware.audio.primary 2>/dev/null)
    _abc=$(getprop sys.boot_completed 2>/dev/null)

    _sel=""
    if have getenforce; then
        _sel=$(getenforce 2>/dev/null)
    fi
    if [ -z "$_sel" ] && [ -r /sys/fs/selinux/enforce ]; then
        _se=$(read_first /sys/fs/selinux/enforce)
        [ "$_se" = "1" ] && _sel="Enforcing"
        [ "$_se" = "0" ] && _sel="Permissive"
    fi
    [ "$_sel" = "Enforcing" ] && add_cap "android.selinux_enforcing"

    _tv="false"
    : > "$FEATURES_RAW"
    if have pm; then
        if have timeout; then
            timeout 30 pm list features 2>/dev/null | sed -n 's/^feature://p' | sort -u > "$FEATURES_RAW"
        else
            pm list features 2>/dev/null | sed -n 's/^feature://p' | sort -u > "$FEATURES_RAW"
        fi
        if [ -s "$FEATURES_RAW" ]; then
            grep -qx 'android.software.leanback' "$FEATURES_RAW" 2>/dev/null && _tv="true"
        fi
        printf '## pm list features\n' >> "$DIR/android.txt"
        cat "$FEATURES_RAW" >> "$DIR/android.txt"
        printf '\n' >> "$DIR/android.txt"
    else
        printf '## pm list features\nunavailable\n\n' >> "$DIR/android.txt"
        mark_missing "android.pm_features"
    fi
    [ "$_tv" = "true" ] && add_cap "android.tv"

    for _svc in SurfaceFlinger display audio; do
        printf '## dumpsys %s\n' "$_svc" >> "$DIR/android.txt"
        if have dumpsys; then
            if have timeout; then
                timeout 30 dumpsys "$_svc" 2>/dev/null | sanitize_stream | head -n 4000 >> "$DIR/android.txt"
            else
                dumpsys "$_svc" 2>/dev/null | sanitize_stream | head -n 4000 >> "$DIR/android.txt"
            fi
            printf '\n' >> "$DIR/android.txt"
        else
            printf 'unavailable\n\n' >> "$DIR/android.txt"
        fi
    done

    printf '## logcat (last 1500 lines, sanitized)\n' >> "$DIR/android.txt"
    if have logcat; then
        if have timeout; then
            timeout 30 logcat -d -b main -b system -b crash -t 1500 2>/dev/null \
                | sanitize_log | head -n 3000 >> "$DIR/android.txt"
        else
            logcat -d -b main -b system -b crash -t 1500 2>/dev/null \
                | sanitize_log | head -n 3000 >> "$DIR/android.txt"
        fi
        printf '\n' >> "$DIR/android.txt"
    else
        printf 'unavailable\n\n' >> "$DIR/android.txt"
    fi

    ANDROID_JSON=$(printf '{"fingerprint": %s, "incremental": %s, "release": %s, "sdk": %s, "security_patch": %s, "hardware": %s, "gralloc": %s, "hwcomposer": %s, "egl": %s, "vulkan": %s, "audio_primary": %s, "boot_completed": %s, "selinux": %s, "tv": %s, "features": %s}' \
        "$(json_str_or_null "$_af")" \
        "$(json_str_or_null "$_ai")" \
        "$(json_str_or_null "$_ar")" \
        "$(json_str_or_null "$_as")" \
        "$(json_str_or_null "$_ap")" \
        "$(json_str_or_null "$_ah")" \
        "$(json_str_or_null "$_ag")" \
        "$(json_str_or_null "$_ahw")" \
        "$(json_str_or_null "$_ae")" \
        "$(json_str_or_null "$_av")" \
        "$(json_str_or_null "$_aa")" \
        "$(json_str_or_null "$_abc")" \
        "$(json_str_or_null "$_sel")" \
        "$_tv" \
        "$(json_array_from_raw "$FEATURES_RAW")")
    ANDROID_TV=$_tv
}

# ---------- JSON writers ----------

build_fingerprint() {
    # Prefer board identity; fall back to system identity when firmware does
    # not expose board_vendor/board_name (common on QEMU/OVMF).
    _fv_src=${DMI_BOARD_VENDOR:-}
    [ -n "$_fv_src" ] || _fv_src=${DMI_SYS_VENDOR:-unknown}
    _fn_src=${DMI_BOARD_NAME:-}
    [ -n "$_fn_src" ] || _fn_src=${DMI_PRODUCT_NAME:-unknown}
    _fv=$(printf '%s' "$_fv_src" | tr ' ;:' '___')
    _fn=$(printf '%s' "$_fn_src" | tr ' ;:' '___')
    _fp=$(sort -u "$PCI_FP_IDS" 2>/dev/null | tr '\n' ',' | sed 's/,$//')
    [ -n "$_fp" ] || _fp="none"
    _fh=$(sha256sum "$CPU_FLAGS_RAW" 2>/dev/null | cut -c1-8)
    [ -n "$_fh" ] || _fh=$(cksum "$CPU_FLAGS_RAW" 2>/dev/null | awk '{print $1}')
    [ -n "$_fh" ] || _fh="none"
    printf 'dmi:%s:%s;pci:%s;cpu:%s' "$_fv" "$_fn" "$_fp" "$_fh"
}

write_hw_json() {
    _gpu_json=$(json_array_from_json "$WORK/gpu.json")
    _display_json=$(json_array_from_json "$WORK/display.json")
    _pci_json=$(json_array_from_json "$WORK/pci_all.json")
    _audio_json=$(json_array_from_json "$WORK/sound_cards.json")
    if [ "$_audio_json" = "[]" ] && [ -s "$WORK/pci_audio.json" ]; then
        _audio_json=$(json_array_from_json "$WORK/pci_audio.json")
    fi
    _usb_json=$(json_array_from_json "$WORK/usb.json")
    _storage_json=$(json_array_from_json "$WORK/storage.json")
    _network_json=$(json_array_from_json "$WORK/network.json")
    _bt_usb_json=$(json_array_from_json "$WORK/bt_usb.json")
    _modules_json=$(json_array_from_raw "$MODULES_RAW")
    _fw_json=$(json_array_from_raw "$FIRMWARE_RAW")
    _bt_adapters_json=$(json_array_from_raw "$BT_ADAPTERS_RAW")
    _acpi_json=$(printf '{"tables": %s, "devices": %s}' \
        "$(json_array_from_json "$WORK/acpi_tables.json")" \
        "$(json_array_from_json "$WORK/acpi_devices.json")")
    _modalias_json=$(printf '{"sources": %s, "resolved": %s}' \
        "$(json_array_from_json "$WORK/alias_sources.json")" \
        "$(json_array_from_json "$WORK/alias_resolved.json")")
    # Build the firmware inventory document in a file: even one huge argument
    # can hit MAX_ARG_STRLEN on Android toybox printf.
    {
        printf '{"dirs": '
        json_array_from_json "$WORK/fw_dirs.json"
        printf ', "listed_files": '
        json_array_from_json "$WORK/fw_files.json"
        printf ', "listed_files_capped": true}'
    } > "$WORK/fw_inv.json"
    sort -u "$MISSING_FILE" 2>/dev/null | sed '/^$/d' > "$WORK/missing.sorted"
    _missing_json=$(json_array_from_raw "$WORK/missing.sorted")

    {
        printf '{\n'
        printf '  "cpu": {"model": %s, "cores": %s, "flags": %s, "sse4_2": %s},\n' \
            "$(json_str_or_null "$CPU_MODEL")" "${CPU_CORES:-0}" \
            "$(json_array_from_raw "$CPU_FLAGS_RAW")" "$CPU_SSE42"
        printf '  "gpu": %s,\n' "$_gpu_json"
        printf '  "audio": %s,\n' "$_audio_json"
        printf '  "sound_cards": %s,\n' "$(json_array_from_json "$WORK/sound_cards.json")"
        printf '  "dmi": {"sys_vendor": %s, "product_name": %s, "product_version": %s, "board_vendor": %s, "board_name": %s, "bios_version": %s, "bios_date": %s, "chassis_type": %s},\n' \
            "$(json_str_or_null "$DMI_SYS_VENDOR")" \
            "$(json_str_or_null "$DMI_PRODUCT_NAME")" \
            "$(json_str_or_null "$DMI_PRODUCT_VERSION")" \
            "$(json_str_or_null "$DMI_BOARD_VENDOR")" \
            "$(json_str_or_null "$DMI_BOARD_NAME")" \
            "$(json_str_or_null "$DMI_BIOS_VERSION")" \
            "$(json_str_or_null "$DMI_BIOS_DATE")" \
            "$(json_str_or_null "$DMI_CHASSIS_TYPE")"
        printf '  "display": %s,\n' "$_display_json"
        printf '  "pci": %s,\n' "$_pci_json"
        printf '  "usb": %s,\n' "$_usb_json"
        printf '  "storage": %s,\n' "$_storage_json"
        printf '  "network": %s,\n' "$_network_json"
        printf '  "modules": %s,\n' "$_modules_json"
        printf '  "acpi": %s,\n' "$_acpi_json"
        printf '  "modaliases": %s,\n' "$_modalias_json"
        printf '  "firmware_requests": %s,\n' "$_fw_json"
        printf '  "firmware_inventory": '
        cat "$WORK/fw_inv.json"
        printf ',\n'
        printf '  "bluetooth": {"adapters": %s, "usb": %s},\n' "$_bt_adapters_json" "$_bt_usb_json"
        printf '  "boot": {"slot_suffix": %s, "mode": %s, "bootloader": %s, "uefi": %s, "cmdline": %s},\n' \
            "$(json_str_or_null "$SLOT_SUFFIX")" \
            "$(json_str_or_null "$BOOT_MODE")" \
            "$(json_str_or_null "$BOOTLOADER")" \
            "$UEFI" \
            "$(json_str_or_null "$CMDLINE_SAN")"
        printf '  "kernel": {"kind": %s, "release": %s, "abi": %s},\n' \
            "$(json_str "$KERNEL_KIND")" \
            "$(json_str_or_null "$KERNEL_RELEASE")" \
            "$(json_str_or_null "$KERNEL_ABI")"
        printf '  "android": %s,\n' "$ANDROID_JSON"
        printf '  "missing": %s\n' "$_missing_json"
        printf '}\n'
    } > "$DIR/hw.json"
}

write_manifest_json() {
    sort -u "$CAP_FILE" 2>/dev/null | sed '/^$/d' > "$WORK/caps.sorted"
    CAPS_SUMMARY=$(tr '\n' ' ' < "$WORK/caps.sorted" 2>/dev/null | sed 's/[[:space:]]*$//')
    _caps_json=$(json_array_from_raw "$WORK/caps.sorted")
    _fp=$(build_fingerprint)

    if [ "$ANDROID" -eq 1 ]; then
        _bf=$(getprop ro.build.fingerprint 2>/dev/null)
        [ -n "$_bf" ] || _bf=$(getprop ro.product.build.fingerprint 2>/dev/null)
        _bi=$(getprop ro.build.version.incremental 2>/dev/null)
        [ -n "$_bi" ] || _bi=$(getprop ro.product.build.version.incremental 2>/dev/null)
        _br=$(getprop ro.build.version.release 2>/dev/null)
        [ -n "$_br" ] || _br=$(getprop ro.product.build.version.release 2>/dev/null)
        _bs=$(getprop ro.build.version.sdk 2>/dev/null)
        [ -n "$_bs" ] || _bs=$(getprop ro.product.build.version.sdk 2>/dev/null)
        _build=$(printf '{"kind": "android", "fingerprint": %s, "incremental": %s, "release": %s, "sdk": %s, "kernel": %s, "kernel_abi": %s}' \
            "$(json_str_or_null "$_bf")" \
            "$(json_str_or_null "$_bi")" \
            "$(json_str_or_null "$_br")" \
            "$(json_str_or_null "$_bs")" \
            "$(json_str_or_null "$KERNEL_RELEASE")" \
            "$(json_str_or_null "$KERNEL_ABI")")
    else
        if [ "$PRIVACY" = "full" ]; then
            _uk=$(uname -a 2>/dev/null)
        else
            _uk=$(uname -srm 2>/dev/null)
        fi
        _build=$(printf '{"kind": "linux", "kernel": %s, "kernel_abi": %s}' \
            "$(json_str "$_uk")" "$(json_str_or_null "$KERNEL_ABI")")
    fi

    {
        printf '{\n'
        printf '  "schema": %s,\n' "$(json_str "$SCHEMA")"
        printf '  "tool": %s,\n' "$(json_str "$TOOL")"
        printf '  "created": %s,\n' "$(json_str "$CREATED")"
        printf '  "base": %s,\n' "$(json_str "$BASE")"
        printf '  "host": %s,\n' "$(json_str "$HOST")"
        printf '  "fingerprint": %s,\n' "$(json_str "$_fp")"
        printf '  "kernel_abi": %s,\n' "$(json_str_or_null "$KERNEL_ABI")"
        printf '  "capabilities": %s,\n' "$_caps_json"
        printf '  "privacy": %s,\n' "$(json_str "$PRIVACY")"
        printf '  "serial_policy": %s,\n' "$(json_str "$SERIAL_POLICY")"
        printf '  "build": %s\n' "$_build"
        printf '}\n'
    } > "$DIR/manifest.json"
}

write_readme() {
    {
        printf 'los-tv hardware report\n'
        printf '======================\n\n'
        printf 'Generated: %s\n' "$CREATED"
        printf 'Tool: %s\n' "$TOOL"
        printf 'Base: %s\n' "$BASE"
        printf 'Host: %s\n' "$HOST"
        printf 'Privacy: %s (serial_policy=%s)\n\n' "$PRIVACY" "$SERIAL_POLICY"
        printf 'Files\n'
        printf '%s\n' '-----'
        printf 'manifest.json   schema, tool, timestamp, base, host, fingerprint, capabilities, privacy\n'
        printf 'hw.json         machine-readable CPU/GPU/audio/DMI/display/PCI/USB/storage/network/modules\n'
        printf 'dmi.txt         DMI/SMBIOS fields (serials/UUIDs redacted unless --full)\n'
        printf 'pci.txt         sysfs PCI inventory + lspci -nnvv (sanitized)\n'
        printf 'usb.txt         lsusb + sysfs USB devices (serials redacted unless --full)\n'
        printf 'cpu.txt         /proc/cpuinfo + lscpu (if available)\n'
        printf 'cmdline.txt     kernel cmdline (UUIDs/IPs redacted in sanitized mode)\n'
        printf 'drm.txt         DRM cards/connectors/modes; EDID raw only with --full\n'
        printf 'audio.txt       /proc/asound, aplay -l, /sys/class/sound\n'
        printf 'storage.txt     partitions, lsblk/blkid/df, /sys/block\n'
        printf 'boot.txt        cmdline, uname, /boot/grub configs, efibootmgr\n'
        printf 'dmesg.txt       last 4000 kernel log lines (sanitized)\n'
        printf 'firmware.txt    firmware-related dmesg lines\n'
        printf 'modules.txt     /proc/modules and lsmod\n'
        printf 'module_params.txt  safe module parameters (allowlist)\n'
        printf 'android.txt     getprop, dumpsys SurfaceFlinger/display/audio, pm features, logcat\n'
        printf 'files.sha256    SHA-256 of every file above\n'
        printf 'README.txt      this file\n\n'
        printf 'Privacy\n'
        printf '%s\n' '-------'
        printf 'Default reports are sanitized: DMI/USB/disk serials, UUIDs, MAC addresses and\n'
        printf 'IPv4 addresses are redacted or hashed.  EDID raw data is not included; only\n'
        printf 'connector, status, modes and an EDID SHA-256 are kept.  The tool does not read\n'
        printf '/data or user files, and it does not collect accounts, Wi-Fi/BT secrets or\n'
        printf 'dumpsys account/wifi/bluetooth.\n\n'
        printf 'For maintainer diagnostics, run with --full.  It includes raw hardware\n'
        printf 'identifiers (DMI/USB/disk serials, raw EDID).  Add --no-serial to keep serials\n'
        printf 'redacted even in full mode.  Send full reports privately, never to a public\n'
        printf 'issue tracker.\n\n'
        printf 'Caveats\n'
        printf '%s\n' '-------'
        printf 'Fields that could not be read are marked "unavailable" in text files and are\n'
        printf 'listed in hw.json -> "missing".  Android/toybox may not provide lscpu, lsblk,\n'
        printf 'edid-decode or other optional tools; the report is still valid without them.\n'
    } > "$DIR/README.txt"
}

write_checksums() {
    if have sha256sum; then
        ( cd "$DIR" && sha256sum * > files.sha256 2>/dev/null )
    else
        printf 'sha256sum unavailable\n' > "$DIR/files.sha256"
    fi
}

make_archive() {
    _archive="$OUT_BASE/$NAME.tar.gz"
    if have tar; then
        if tar -czf "$_archive" -C "$OUT_BASE" "$NAME" 2>/dev/null; then
            printf '%s\n' "$_archive"
            return 0
        fi
        rm -f "$_archive"
        if have gzip; then
            if ( cd "$OUT_BASE" && tar -cf - "$NAME" 2>/dev/null | gzip > "$_archive" 2>/dev/null ); then
                printf '%s\n' "$_archive"
                return 0
            fi
        fi
        rm -f "$_archive"
    fi
    printf ''
    return 1
}

# cmdline.txt is part of the required file set; boot.txt already covers the
# details, but keep a dedicated short file for quick review.
write_cmdline_txt() {
    {
        printf '# /proc/cmdline (sanitized)\n'
        if [ -r /proc/cmdline ]; then
            cat /proc/cmdline 2>/dev/null | tr '\n' ' ' | sanitize_stream
            printf '\n'
        else
            printf 'unavailable\n'
        fi
    } > "$DIR/cmdline.txt"
}

# ---------- run ----------

collect_cpu
collect_dmi
collect_pci
collect_gpu_drm
collect_audio
if [ "$MINIMAL" -eq 0 ]; then
    collect_usb
    collect_bluetooth
    collect_storage
    collect_network
fi
collect_boot
if [ "$MINIMAL" -eq 0 ]; then
    collect_kernel
    collect_acpi
    collect_modaliases
    collect_firmware_inventory
    collect_android
fi
write_cmdline_txt

write_hw_json
write_manifest_json
write_readme

rm -rf "$WORK"
write_checksums

ARCHIVE=$(make_archive)

printf 'hwprobe: report directory: %s\n' "$DIR"
if [ -n "$ARCHIVE" ]; then
    printf 'hwprobe: archive: %s\n' "$ARCHIVE"
else
    printf 'hwprobe: archive: unavailable (tar/gzip missing)\n' >&2
fi
printf 'hwprobe: host=%s privacy=%s\n' "$HOST" "$PRIVACY"
printf 'hwprobe: capabilities: %s\n' "${CAPS_SUMMARY:-none}"
exit 0
