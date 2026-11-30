#!/bin/bash
# direct-boot.sh — грузит kernel+initrd напрямую (без GRUB), с serial-shell,
# сетью и пробросом ssh на 127.0.0.1:2222. Нужен для проверки §6a (ssh/sftp/scp).
#
#   ./direct-boot.sh /path/iso /path/kernel /path/initrd.img /out/dir
set -euo pipefail
ISO=${1:?iso}
KERNEL=${2:?kernel}
INITRD=${3:?initrd}
OUT=${4:?outdir}
mkdir -p "$OUT"
rm -f "$OUT/serial.sock" "$OUT/serial.log" "$OUT/qmp.sock"

# ROOT не задаём: initrd сам найдёт install.sfs на cdrom (ROOT_SEARCH_FILES).
APPEND="root=/dev/ram0 androidboot.live=true INSTALL=install.sfs \
console=tty0 console=ttyS0,115200 los_tv_serial_shell=1"

qemu-system-x86_64 -enable-kvm -cpu host -smp 4 -m 4096 \
    -display none -no-reboot \
    -kernel "$KERNEL" -initrd "$INITRD" -append "$APPEND" \
    -cdrom "$ISO" -boot d \
    -qmp "unix:$OUT/qmp.sock,server,nowait" \
    -serial "unix:$OUT/serial.sock,server,nowait" \
    -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 \
    -device e1000,netdev=n0 \
    >"$OUT/qemu.log" 2>&1 &
echo $! >"$OUT/qemu.pid"
echo "qemu pid $(cat "$OUT/qemu.pid"), serial $OUT/serial.sock, ssh 127.0.0.1:2222"
