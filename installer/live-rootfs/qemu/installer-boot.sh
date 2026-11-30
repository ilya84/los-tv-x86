#!/bin/bash
# installer-boot.sh — GRUB-загрузка ISO (BIOS/UEFI), выбор пункта "Install"
# стрелками через QMP, затем скриншоты до появления Calamares.
#
#   ./installer-boot.sh bios /path/iso /out/dir [seconds]
set -euo pipefail
MODE=${1:?bios|uefi}
ISO=${2:?iso}
OUT=${3:?outdir}
SECS=${4:-300}
mkdir -p "$OUT/shots"
rm -f "$OUT/qmp.sock" "$OUT/serial.log" "$OUT"/shots/*.ppm

ARGS=(-enable-kvm -cpu host -smp 4 -m 4096 -display none -no-reboot
      -qmp "unix:$OUT/qmp.sock,server,nowait"
      -serial "file:$OUT/serial.log")
case "$MODE" in
    bios) ARGS+=(-machine pc) ;;
    uefi)
        cp /usr/share/kvm/OVMF_VARS-pure-efi.fd "$OUT/vars.fd"
        ARGS+=(-machine q35
               -drive if=pflash,format=raw,readonly=on,file=/usr/share/kvm/OVMF_CODE-pure-efi.fd
               -drive if=pflash,format=raw,file="$OUT/vars.fd") ;;
    *) echo "mode: bios|uefi" >&2; exit 2 ;;
esac

qemu-system-x86_64 "${ARGS[@]}" -cdrom "$ISO" -boot d &
PID=$!
trap 'kill "$PID" 2>/dev/null || true' EXIT

qmp() {
    local json=$1
    { printf '{"execute":"qmp_capabilities"}\n'; printf '%s\n' "$json"; } \
        | socat -t 3 - "UNIX-CONNECT:$OUT/qmp.sock" >/dev/null 2>&1 || true
}
shot() {
    mkdir -p "$OUT/shots"
    qmp "{\"execute\":\"screendump\",\"arguments\":{\"filename\":\"$OUT/shots/shot-$1.ppm\"}}"
}

# GRUB timeout=30: на 12-й секунде меню уже на экране.
sleep 12
shot 001-grub
qmp '{"execute":"sendkey","arguments":{"keys":["down"]}}'
sleep 1
qmp '{"execute":"sendkey","arguments":{"keys":["ret"]}}'

i=2
elapsed=12
while [ "$elapsed" -lt "$SECS" ]; do
    sleep 15
    elapsed=$((elapsed + 15))
    shot "$(printf '%03d' "$i")"; i=$((i + 1))
done

kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
echo "shots: $(ls "$OUT"/shots | wc -l), serial $(wc -c <"$OUT/serial.log" 2>/dev/null || echo 0) Б"
