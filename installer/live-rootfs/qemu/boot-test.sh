#!/bin/bash
# boot-test.sh — грузит ISO в QEMU (BIOS или UEFI), снимает экран и serial.
#
#   ./boot-test.sh bios /path/to.iso /out/dir [seconds]
#   ./boot-test.sh uefi /path/to.iso /out/dir [seconds]
#
# Требуется: qemu-system-x86_64, KVM, socat; для uefi — OVMF в /usr/share/kvm.
set -euo pipefail
MODE=${1:?bios|uefi}
ISO=${2:?iso}
OUT=${3:?outdir}
SECS=${4:-360}
mkdir -p "$OUT"
rm -f "$OUT/serial.log" "$OUT/qmp.sock" "$OUT"/shot-*.ppm
rm -rf "$OUT/shots"; mkdir -p "$OUT/shots"

ARGS=(-enable-kvm -cpu host -smp 4 -m 4096
      -display none -no-reboot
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

sleep 20
for i in $(seq 1 $((SECS / 20))); do
    {
        printf '{"execute":"qmp_capabilities"}\n'
        printf '{"execute":"screendump","arguments":{"filename":"%s/shots/shot-%03d.ppm"}}\n' "$OUT" "$i"
    } >"$OUT/qmp-cmd"
    socat -t 3 - "UNIX-CONNECT:$OUT/qmp.sock" <"$OUT/qmp-cmd" >/dev/null 2>&1 || true
    sleep 20
done

kill "$PID" 2>/dev/null || true
wait "$PID" 2>/dev/null || true
echo "serial: $OUT/serial.log ($(wc -c <"$OUT/serial.log" 2>/dev/null || echo 0) Б)"
ls -1 "$OUT/shots" | tail -3
