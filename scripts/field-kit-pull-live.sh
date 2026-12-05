#!/bin/bash
# field-kit-pull-live.sh — забрать live-ISO probe reports с USB-флешки.
#
# Использование:
#   ./scripts/field-kit-pull-live.sh /mnt/usb
#   sudo ./scripts/field-kit-pull-live.sh /dev/sdX2
#
# Ищет latest*.tar.gz / hwreport-*.tar.gz в:
#   EFI/los-tv/reports/, efi/los-tv/reports/, los-tv-reports/
# Копирует ВСЕ архивы в data/2026-11-25-live-probe/<timestamp>/,
# проверяет .sha256 и files.sha256, печатает selected для каждого.
set -euo pipefail

SRC=${1:-}
[ -n "$SRC" ] || { echo "usage: $0 <mounted-usb-dir|block-device>" >&2; exit 2; }

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUTBASE="$ROOT/data/2026-11-25-live-probe"
TS=$(date -u +%Y%m%d-%H%M%S)
OUT="$OUTBASE/$TS"
MNT=""
cleanup() {
    if [ -n "$MNT" ]; then
        umount "$MNT" 2>/dev/null || true
        rmdir "$MNT" 2>/dev/null || true
    fi
}
trap cleanup EXIT

if [ -b "$SRC" ]; then
    [ "$(id -u)" -eq 0 ] || { echo "block device: run as root or mount it first" >&2; exit 2; }
    MNT=$(mktemp -d /tmp/los-tv-live.XXXXXX)
    mount -o ro "$SRC" "$MNT"
    SRC=$MNT
fi

[ -d "$SRC" ] || { echo "not a directory: $SRC" >&2; exit 2; }

REPORT_DIR=""
for d in "$SRC/EFI/los-tv/reports" "$SRC/efi/los-tv/reports" "$SRC/los-tv-reports" "$SRC"; do
    [ -d "$d" ] || continue
    if find "$d" -maxdepth 1 -type f \( -name 'latest*.tar.gz' -o -name 'hwreport-*.tar.gz' \) -print -quit | grep -q .; then
        REPORT_DIR=$d
        break
    fi
done
[ -n "$REPORT_DIR" ] || { echo "no probe archives under $SRC" >&2; exit 1; }

mkdir -p "$OUT/report"
[ -f "$REPORT_DIR/README.txt" ] && cp -f "$REPORT_DIR/README.txt" "$OUT/README.txt"
[ -f "$REPORT_DIR/INDEX.txt" ] && cp -f "$REPORT_DIR/INDEX.txt" "$OUT/INDEX.txt"

shopt -s nullglob
ARCHIVES=("$REPORT_DIR"/latest*.tar.gz "$REPORT_DIR"/hwreport-*.tar.gz)
shopt -u nullglob
[ "${#ARCHIVES[@]}" -gt 0 ] || { echo "no archives found in $REPORT_DIR" >&2; exit 1; }

found=0
for a in "${ARCHIVES[@]}"; do
    [ -f "$a" ] || continue
    bn=$(basename "$a")
    found=1
    cp -f "$a" "$OUT/$bn"
    if [ -f "$REPORT_DIR/$bn.sha256" ]; then
        cp -f "$REPORT_DIR/$bn.sha256" "$OUT/$bn.sha256"
        ( cd "$OUT" && sha256sum -c "$bn.sha256" )
    else
        ( cd "$OUT" && sha256sum "$bn" > "$bn.sha256" && cat "$bn.sha256" )
    fi

    mkdir -p "$OUT/report/$bn"
    tar -xzf "$OUT/$bn" -C "$OUT/report/$bn"
    rd=$(find "$OUT/report/$bn" -mindepth 1 -maxdepth 1 -type d | head -n 1)
    [ -n "$rd" ] || { echo "$bn: no report directory" >&2; continue; }
    if [ -f "$rd/files.sha256" ]; then
        ( cd "$rd" && sha256sum -c files.sha256 > "$OUT/$bn.checksums.txt" 2>&1 ) \
            && echo "$bn: files.sha256 PASS" \
            || echo "$bn: files.sha256 FAIL (see $OUT/$bn.checksums.txt)" >&2
    fi
    echo "=== $bn"
    sed -n '1,10p' "$rd/extra/hwdetect-explain.txt" 2>/dev/null || true
done

[ "$found" -eq 1 ] || { echo "no readable archives in $REPORT_DIR" >&2; exit 1; }
echo
echo "saved: $OUT"
