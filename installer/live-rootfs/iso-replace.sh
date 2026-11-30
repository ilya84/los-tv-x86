#!/bin/bash
# iso-replace.sh — быстрый тестовый ISO: берёт последний рабочий ISO и заменяет
# только install.sfs + /boot/grub/grub.cfg (без пересборки soong/systemimage).
# Для релизной сборки используйте integrate-iso.sh --build-iso.
#
#   ./iso-replace.sh <base.iso> <install.sfs> <out.iso>
set -euo pipefail
BASE=${1:?base.iso}
SFS=${2:?install.sfs}
OUT=${3:?out.iso}

[ -f "$BASE" ] || { echo "нет $BASE" >&2; exit 1; }
[ -s "$SFS" ] || { echo "нет $SFS" >&2; exit 1; }
command -v xorriso >/dev/null || { echo "нужен xorriso" >&2; exit 1; }

TMP=$(mktemp -d /tmp/iso-replace.XXXXXX)
trap 'rm -rf "$TMP"' EXIT

xorriso -osirrox on -indev "$BASE" -extract /boot/grub/grub.cfg "$TMP/grub.cfg" >/dev/null 2>&1
[ -s "$TMP/grub.cfg" ] || { echo "не извлёк grub.cfg из $BASE" >&2; exit 1; }

python3 - "$TMP/grub.cfg" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'Install (nomodeset)' not in s:
    s = s.replace(
        'add_entry Install "INSTALL=install.sfs"',
        'add_entry Install "INSTALL=install.sfs" "console=ttyS0,115200"\n'
        'add_entry "Install (nomodeset)" "INSTALL=install.sfs" "console=ttyS0,115200" "nomodeset"',
        1)
    s = s.replace(
        'add_entry "Hardware probe (live)" "INSTALL=install.sfs" "los_tv_probe=1"',
        'add_entry "Hardware probe (live)" "INSTALL=install.sfs" "los_tv_probe=1" "console=ttyS0,115200"',
        1)
    open(p, 'w', encoding='utf-8').write(s)
    print('grub.cfg: добавлены console=ttyS0,115200 и Install (nomodeset)')
else:
    print('grub.cfg: nomodeset уже есть')
PY

rm -f "$OUT"
xorriso -indev "$BASE" -outdev "$OUT" -boot_image any replay \
    -map "$SFS" /install.sfs \
    -map "$TMP/grub.cfg" /boot/grub/grub.cfg \
    -commit 2>&1 | tail -5

echo "ISO: $OUT ($(stat -c%s "$OUT") Б)"
xorriso -indev "$OUT" -report_el_torito plain 2>/dev/null | grep -E 'El Torito (boot img|catalog)' | head -4
xorriso -osirrox on -indev "$OUT" -extract /boot/grub/grub.cfg "$TMP/check.cfg" >/dev/null 2>&1
grep -q 'Install (nomodeset)' "$TMP/check.cfg" && echo "grub.cfg в ISO: nomodeset OK"
xorriso -osirrox on -indev "$OUT" -extract /install.sfs "$TMP/check.sfs" >/dev/null 2>&1
echo "install.sfs в ISO: $(stat -c%s "$TMP/check.sfs") Б, md5 $(md5sum "$TMP/check.sfs" | cut -d' ' -f1)"
