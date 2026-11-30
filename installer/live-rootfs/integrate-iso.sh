#!/bin/bash
# integrate-iso.sh — положить собранный install.sfs в дерево AOSP, добавить
# GRUB-пункты (console=ttyS0, nomodeset) и при желании собрать ISO.
#
#   ./integrate-iso.sh --tree ~/android/los-tv-23-rc2 --sfs build/install.sfs
#   ./integrate-iso.sh --tree ... --build-iso
#   ./integrate-iso.sh --tree ... --restore      # вернуть старый установщик
#
# Старый install.sfs сохраняется в ~/install-sfs-backup/ и как
# bootable/aaropa/install.sfs.devuan-fallback (fallback до приёмки).
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TREE=${TREE:-$HOME/android/los-tv-23-rc2}
SFS=${SFS:-$HERE/build/install.sfs}
BACKUP_DIR=${BACKUP_DIR:-$HOME/install-sfs-backup}
BUILD_ISO=0
RESTORE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --tree)      TREE=$2; shift 2 ;;
        --sfs)       SFS=$2; shift 2 ;;
        --build-iso) BUILD_ISO=1; shift ;;
        --restore)   RESTORE=1; shift ;;
        -h|--help)   sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)           echo "неизвестный аргумент: $1" >&2; exit 2 ;;
    esac
done

ISO_DIR="$TREE/bootable/aaropa/iso"
INSTALL="$ISO_DIR/install.sfs"
GRUB="$ISO_DIR/boot/grub/grub.cfg"
FALLBACK="$TREE/bootable/aaropa/install.sfs.devuan-fallback"
mkdir -p "$BACKUP_DIR"

if [ "$RESTORE" = 1 ]; then
    latest=$(ls -1t "$BACKUP_DIR"/install.sfs.pre-own-* 2>/dev/null | head -1 || true)
    [ -n "$latest" ] || { echo "нет бэкапа в $BACKUP_DIR" >&2; exit 1; }
    cp -p "$latest" "$INSTALL"
    grub_backup="$BACKUP_DIR/grub.cfg.pre-own-$(basename "$latest" | sed 's/.*pre-own-//')"
    [ -f "$grub_backup" ] && cp -p "$grub_backup" "$GRUB"
    echo "восстановлен $latest"
    exit 0
fi

[ -d "$TREE" ] || { echo "нет дерева: $TREE" >&2; exit 1; }
[ -s "$SFS" ] || { echo "нет SFS: $SFS" >&2; exit 1; }
command -v unsquashfs >/dev/null || { echo "нужен unsquashfs" >&2; exit 1; }
unsquashfs -cat "$SFS" /usr/bin/calamares >/dev/null 2>&1 \
    || { echo "$SFS не похож на installer rootfs (нет /usr/bin/calamares)" >&2; exit 1; }

ts=$(date -u +%Y%m%dT%H%M%SZ)
if [ -f "$INSTALL" ]; then
    cp -p "$INSTALL" "$BACKUP_DIR/install.sfs.pre-own-$ts"
    echo "бэкап SFS: $BACKUP_DIR/install.sfs.pre-own-$ts ($(stat -c%s "$INSTALL") Б)"
fi
if [ -f "$GRUB" ]; then
    cp -p "$GRUB" "$BACKUP_DIR/grub.cfg.pre-own-$ts"
fi
# fallback: сохранить старый установщик рядом с iso/ (не попадает в ISO)
if [ ! -f "$FALLBACK" ] && [ -f "$INSTALL" ]; then
    cp -p "$INSTALL" "$FALLBACK"
    echo "fallback SFS: $FALLBACK"
fi

cp -f "$SFS" "$INSTALL"
echo "установлен $INSTALL ($(stat -c%s "$INSTALL") Б, md5 $(md5sum "$INSTALL" | cut -d' ' -f1))"

python3 - "$GRUB" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
if 'Install (nomodeset)' in s:
    print('GRUB уже содержит nomodeset-пункт — не меняю')
    sys.exit(0)

# console=ttyS0 на обычный Install и на probe; отдельный nomodeset-пункт.
s2 = s.replace(
    'add_entry Install "INSTALL=install.sfs"',
    'add_entry Install "INSTALL=install.sfs" "console=ttyS0,115200"\n'
    'add_entry "Install (nomodeset)" "INSTALL=install.sfs" "console=ttyS0,115200" "nomodeset"',
    1)
s2 = s2.replace(
    'add_entry "Hardware probe (live)" "INSTALL=install.sfs" "los_tv_probe=1"',
    'add_entry "Hardware probe (live)" "INSTALL=install.sfs" "los_tv_probe=1" "console=ttyS0,115200"',
    1)
if s2 == s:
    sys.exit('не найден add_entry Install в %s' % p)
open(p, 'w', encoding='utf-8').write(s2)
print('GRUB: добавлены console=ttyS0,115200 и Install (nomodeset)')
PY

if [ "$BUILD_ISO" = 1 ]; then
    echo "собираю ISO: TREE=$TREE bash \$HOME/build-image.sh iso_img"
    TREE="$TREE" bash "$HOME/build-image.sh" iso_img
    iso=$(ls -1t "$TREE"/out/target/product/x86_64_tv/lineage-*.iso 2>/dev/null | head -1 || true)
    [ -n "$iso" ] || { echo "ISO не найден после сборки" >&2; exit 1; }
    echo "ISO: $iso ($(stat -c%s "$iso") Б)"
    md5sum "$iso"
    # проверить, что в staging попал именно новый SFS
    if [ -f "$TREE/out/target/product/x86_64_tv/iso/install.sfs" ]; then
        a=$(md5sum "$SFS" | cut -d' ' -f1)
        b=$(md5sum "$TREE/out/target/product/x86_64_tv/iso/install.sfs" | cut -d' ' -f1)
        [ "$a" = "$b" ] && echo "staging install.sfs: md5 совпадает ($a)" \
            || { echo "staging install.sfs md5 НЕ совпадает ($a vs $b)" >&2; exit 1; }
    fi
fi
