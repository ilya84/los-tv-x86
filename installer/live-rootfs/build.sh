#!/bin/bash
# build.sh — собирает live-rootfs установщика los-tv и install.sfs из
# source-controlled конфигов, без ручного unsquashfs/sed по готовому SFS.
#
#   ./build.sh                                  # полная сборка
#   ./build.sh --tree ~/android/los-tv-23-rc2    # откуда брать модули ядра
#   ./build.sh --reuse                           # переиспользовать build/rootfs
#   ./build.sh --out /path/install.sfs
#
# Запускать на build VM (kacnep@192.168.5.162) или в контейнере .30.
# Требуется root ИЛИ unshare+fakeroot; см. README.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=config.sh
. "$HERE/config.sh"
# shellcheck source=lib.sh
. "$HERE/lib.sh"

usage() {
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
}

MMDEBSTRAP="${MMDEBSTRAP:-mmdebstrap}"
OVERLAY="${OVERLAY:-$HERE/../overlay}"
REUSE=0
VERIFY=1
KEEP=1
while [ $# -gt 0 ]; do
    case "$1" in
        --tree)      TREE=$2; shift 2 ;;
        --modules)   MODULES_DIR=$2; shift 2 ;;
        --rootfs)    ROOTFS=$2; shift 2 ;;
        --out)       OUT_SFS=$2; shift 2 ;;
        --recipe)    RECIPE_DIR=$2; shift 2 ;;
        --overlay)   OVERLAY=$2; shift 2 ;;
        --reuse)     REUSE=1; shift ;;
        --no-verify) VERIFY=0; shift ;;
        --clean)     KEEP=0; shift ;;
        -h|--help)   usage; exit 0 ;;
        *)           die "неизвестный аргумент: $1" ;;
    esac
done

ROOTFS=$(realpath -m "$ROOTFS")
OUT_SFS=$(realpath -m "$OUT_SFS")
BUILD_DIR=$(dirname "$OUT_SFS")
mkdir -p "$BUILD_DIR"

export NET_PROXY
if [ -n "${NET_PROXY:-}" ]; then
    export http_proxy="http://$NET_PROXY" https_proxy="http://$NET_PROXY"
    export HTTP_PROXY="$http_proxy" HTTPS_PROXY="$https_proxy"
fi

MODULES_DIR=${MODULES_DIR:-}
RECIPE_DIR=${RECIPE_DIR:-}

check_host() {
    command -v "$MMDEBSTRAP" >/dev/null 2>&1 || die "нужен mmdebstrap (или задайте MMDEBSTRAP=/путь/к/mmdebstrap)"
    need_cmd mksquashfs
    need_cmd unsquashfs
    need_cmd curl
    need_cmd dpkg-deb
    need_cmd python3
    need_cmd sha256sum
    command -v fakeroot >/dev/null 2>&1 || warn "fakeroot не найден: владельцы файлов в SFS будут неправильными"
    if [ "$(id -u)" -ne 0 ]; then
        command -v unshare >/dev/null 2>&1 || die "нужен unshare (util-linux) для сборки без root"
        unshare -r true 2>/dev/null || die "unshare -r не работает: нужен root или user namespaces"
    fi
    log "host: $(hostname), user: $(id -un), mode: $MODE"
}

fetch_devuan_keyring() {
    local cache pkgs deb keyring
    cache="$BUILD_DIR/cache"
    pkgs="$cache/Packages.gz"
    deb="$cache/devuan-keyring.deb"
    keyring="$cache/keyring/usr/share/keyrings/devuan-archive-keyring.gpg"
    mkdir -p "$cache"
    if [ -s "$keyring" ]; then
        KEYRING=$keyring
        return
    fi
    [ -s "$pkgs" ] || curl -fsSL ${NET_PROXY:+-x "http://$NET_PROXY"} \
        "$DEVUAN_MIRROR/dists/$DEVUAN_SUITE/main/binary-amd64/Packages.gz" -o "$pkgs"
    local filename sha
    read -r filename sha < <(python3 - "$pkgs" <<'PY'
import gzip, re, sys
data = gzip.open(sys.argv[1], 'rt', errors='replace').read()
for block in data.split('\n\n'):
    if re.search(r'^Package: devuan-keyring$', block, re.M):
        fn = re.search(r'^Filename: (.+)$', block, re.M).group(1)
        sh = re.search(r'^SHA256: (.+)$', block, re.M).group(1)
        print(fn, sh)
        break
else:
    sys.exit('devuan-keyring not found in Packages')
PY
)
    [ -n "${filename:-}" ] || die "не удалось найти devuan-keyring в $DEVUAN_MIRROR"
    if [ ! -s "$deb" ]; then
        log "скачиваю devuan-keyring ($filename)"
        curl -fsSL ${NET_PROXY:+-x "http://$NET_PROXY"} "$DEVUAN_MIRROR/$filename" -o "$deb"
    fi
    echo "$sha  $deb" | sha256sum -c - >/dev/null || die "sha256 devuan-keyring не совпал"
    rm -rf "$cache/keyring"
    dpkg-deb -x "$deb" "$cache/keyring"
    KEYRING=$keyring
    [ -e "$KEYRING" ] || die "keyring не найден после распаковки: $KEYRING"
}

build_rootfs() {
    if [ "$REUSE" = 1 ] && [ -x "$ROOTFS/bin/sh" ]; then
        log "rootfs уже есть, переиспользую: $ROOTFS"
        return
    fi
    rm -rf "$ROOTFS"
    mkdir -p "$ROOTFS"
    local inc
    inc=$(package_csv)
    [ -n "$inc" ] || die "пустой список пакетов"
    log "пакетов в include: $(printf '%s' "$inc" | tr ',' '\n' | wc -l)"

    local -a opts=(
        --mode="$MODE"
        --variant=minbase
        --components="$DEVUAN_COMPONENTS"
        --keyring="$KEYRING"
        --include="$inc"
        --setup-hook="$HERE/hooks/setup-hook.sh"
    )
    if [ -n "${NET_PROXY:-}" ]; then
        opts+=(--aptopt="Acquire::http::Proxy \"http://$NET_PROXY\";")
        opts+=(--aptopt="Acquire::https::Proxy \"http://$NET_PROXY\";")
    fi

    log "mmdebstrap $DEVUAN_SUITE → $ROOTFS (это долго: 10–40 мин)"
    AAROPA_REPO="$AAROPA_REPO" AAROPA_SUITE="$AAROPA_SUITE" \
    AAROPA_PINNED="$AAROPA_PINNED" AAROPA_PINS="$AAROPA_PINS" \
    NET_PROXY="${NET_PROXY:-}" \
        "$MMDEBSTRAP" "${opts[@]}" "$DEVUAN_SUITE" "$ROOTFS" "$DEVUAN_MIRROR"
    [ -x "$ROOTFS/bin/bash" ] || die "mmdebstrap не создал rootfs"
    [ -x "$ROOTFS/usr/bin/calamares" ] || die "calamares не установился"
}

ensure_recipe() {
    if [ -n "${RECIPE_DIR:-}" ]; then
        printf '%s\n' "$RECIPE_DIR"
        return
    fi
    local d="$BUILD_DIR/src/installer-recipe"
    if [ ! -d "$d/.git" ]; then
        log "клонирую upstream installer recipe"
        git clone -q "$INSTALLER_RECIPE_URL" "$d"
    fi
    if [ "$(git -C "$d" rev-parse HEAD 2>/dev/null)" != "$INSTALLER_RECIPE_REF" ]; then
        git -C "$d" fetch -q origin 2>/dev/null || true
        git -C "$d" checkout -q "$INSTALLER_RECIPE_REF"
    fi
    printf '%s\n' "$d"
}

stage_modules() {
    local src="${MODULES_DIR:-}" parent
    if [ -n "$src" ]; then
        if [ -d "$src/$KVER" ]; then
            src="$src/$KVER"
        fi
    else
        src="$TREE/$MODULES_REL/$KVER"
    fi
    [ -d "$src" ] || die "нет модулей ядра: $src (укажите --tree или --modules)"
    [ -f "$src/modules.dep" ] || warn "в $src нет modules.dep"

    log "копирую модули ядра $KVER ($(du -sh "$src" | cut -f1))"
    mkdir -p "$ROOTFS/system/lib/modules"
    rm -rf "$ROOTFS/system/lib/modules/$KVER"
    cp -a "$src" "$ROOTFS/system/lib/modules/$KVER"
    rm -rf "$ROOTFS/usr/lib/modules"
    ln -s /system/lib/modules "$ROOTFS/usr/lib/modules"
    # /lib → usr/lib (merged-usr); initrd ждёт /lib/modules.
    [ -L "$ROOTFS/lib" ] || warn "/lib не symlink на usr/lib — проверьте initrd"
}

apply_overlays() {
    local recipe
    recipe=$(ensure_recipe)
    [ -d "$OVERLAY" ] || die "нет los-tv overlay: $OVERLAY"
    log "накладываю los-tv Calamares overlay ($OVERLAY)"
    cp -a "$OVERLAY/." "$ROOTFS/"
    log "накладываю live overlay (sshd/сеть/логи/serial)"
    cp -a "$HERE/overlay/." "$ROOTFS/"
    log "накладываю upstream desktop template"
    # template/system — это symlink на android/system (для Android-live). У нас
    # /system должен остаться настоящим каталогом с modules 6.18.21-zenith+,
    # поэтому system из template исключён; vendor-симлинк оставляем.
    tar -C "$recipe/template" --exclude=./system -cf - . | tar -C "$ROOTFS" -xpf -
    # /usr/lib/firmware должен быть настоящим каталогом, иначе firmware
    # NVIDIA/Intel/AMD из пакетов недоступна live-ядру.
    if [ -L "$ROOTFS/usr/lib/firmware" ]; then
        rm -f "$ROOTFS/usr/lib/firmware"
        mkdir -p "$ROOTFS/usr/lib/firmware"
        warn "/usr/lib/firmware был symlink — заменён каталогом"
    fi
}

run_chroot_setup() {
    log "настройка rootfs в chroot (пользователи, ssh, serial, depmod)"
    install -m 0755 "$HERE/hooks/chroot-setup.sh" "$ROOTFS/tmp/los-tv-chroot-setup.sh"
    chroot_exec "KVER='$KVER' bash /tmp/los-tv-chroot-setup.sh"
    rm -f "$ROOTFS/tmp/los-tv-chroot-setup.sh"
}

collect_packages() {
    log "сохраняю список установленных пакетов"
    chroot_exec "dpkg-query -W -f='\${Package}\t\${Version}\n'" >"$BUILD_DIR/packages.txt" || true
}

cleanup_rootfs() {
    log "чистка rootfs (кэши, документация, host keys)"
    rm -rf "$ROOTFS"/var/lib/apt/lists/* \
           "$ROOTFS"/var/cache/apt/* \
           "$ROOTFS"/var/cache/* \
           "$ROOTFS"/tmp/* \
           "$ROOTFS"/var/tmp/* \
           "$ROOTFS"/usr/share/doc/* \
           "$ROOTFS"/usr/share/doc-base/* \
           "$ROOTFS"/usr/share/man/* \
           "$ROOTFS"/usr/share/info/* \
           "$ROOTFS"/usr/include/* \
           "$ROOTFS"/etc/apt/apt.conf.d/99-los-tv-proxy \
           "$ROOTFS"/etc/apt/sources.list.d/aaropa.list
    # Ключи хоста должны генерироваться при первом старте, а не попадать в образ.
    rm -f "$ROOTFS"/etc/ssh/ssh_host_*
    rm -f "$ROOTFS"/etc/machine-id "$ROOTFS"/var/lib/dbus/machine-id
}

unmount_rootfs() {
    # Если chroot оставил /dev,/proc,/sys примонтированными, mksquashfs начнёт
    # паковать живой procfs. Всегда размонтируем перед упаковкой.
    local d
    for d in dev proc sys; do
        if mountpoint -q "$ROOTFS/$d" 2>/dev/null; then
            umount -l "$ROOTFS/$d" 2>/dev/null || true
        fi
    done
}

pack_sfs() {
    local helper="$ROOTFS/usr/lib/dbus-1.0/dbus-daemon-launch-helper" cmd
    cmd="chown -R 0:0 '$ROOTFS'"
    if [ -e "$helper" ]; then
        # dbus-daemon (messagebus) должен запускать helper; -all-root это ломает.
        cmd+="; chown 0:101 '$helper'; chmod 4754 '$helper'"
    fi
    cmd+="; mksquashfs '$ROOTFS' '$OUT_SFS' -noappend -comp zstd -b 131072 -no-progress"

    rm -f "$OUT_SFS"
    log "упаковываю $OUT_SFS (zstd, fakeroot)"
    if command -v fakeroot >/dev/null 2>&1; then
        fakeroot -- bash -c "$cmd"
    else
        bash -c "$cmd"
    fi
    [ -s "$OUT_SFS" ] || die "mksquashfs не создал $OUT_SFS"
}

verify_sfs() {
    log "проверки install.sfs"
    local fail=0
    local -a must=(
        /usr/bin/calamares
        /etc/calamares/settings.conf
        /etc/calamares/modules/make-ab.conf
        /etc/calamares/scripts/10_blissos
        /usr/share/calamares/los-tv/tvres.cfg
        /usr/lib/x86_64-linux-gnu/calamares/modules/bootcfg/main.py
        /usr/lib/x86_64-linux-gnu/calamares/modules/gen-img/main.py
        /usr/lib/x86_64-linux-gnu/calamares/modules/gen-fstab/main.py
        /usr/bin/aaropa-calamares
        /usr/local/bin/los-tv-live-probe
        /usr/sbin/sshd
        /usr/bin/ssh-keygen
        /usr/bin/ip
        /usr/local/bin/los-tv-ssh-boot
    )
    for f in "${must[@]}"; do
        if unsquashfs -cat "$OUT_SFS" "$f" >/dev/null 2>&1; then
            :
        else
            warn "нет в образе: $f"; fail=$((fail+1))
        fi
    done

    unsquashfs -cat "$OUT_SFS" /etc/inittab 2>/dev/null | grep -q '^T0:.*ttyS0' \
        || { warn "inittab: нет serial getty T0"; fail=$((fail+1)); }
    unsquashfs -cat "$OUT_SFS" /etc/ssh/sshd_config.d/10-los-tv.conf 2>/dev/null \
        | grep -q 'internal-sftp' || { warn "sshd: нет internal-sftp"; fail=$((fail+1)); }
    unsquashfs -cat "$OUT_SFS" /etc/ssh/sshd_config.d/10-los-tv.conf 2>/dev/null \
        | grep -q '^AllowUsers root' || { warn "sshd: нет AllowUsers root"; fail=$((fail+1)); }
    unsquashfs -cat "$OUT_SFS" /etc/inittab 2>/dev/null | grep -q '^SS:.*los-tv-ssh-boot' \
        || { warn "inittab: нет SS-строки автозапуска ssh"; fail=$((fail+1)); }
    if unsquashfs -cat "$OUT_SFS" /etc/passwd 2>/dev/null | grep -q '^los:'; then
        warn "в образе остался пользователь los (должен быть root-only)"; fail=$((fail+1))
    fi
    find "$ROOTFS/system/lib/modules/$KVER" -name 'ax88179_178a.ko' -print -quit 2>/dev/null \
        | grep -q . || warn "модули: нет ax88179_178a.ko в дереве модулей"
    local nmod
    nmod=$(unsquashfs -l "$OUT_SFS" 2>/dev/null | grep -c '\.ko$' || true)
    [ "$nmod" -gt 100 ] || { warn "мало модулей в образе: $nmod"; fail=$((fail+1)); }

    if [ "$fail" -gt 0 ]; then
        die "проверки install.sfs не прошли ($fail)"
    fi
    log "проверки OK: модулей $nmod"
}

write_manifest() {
    local sfs_size md5 sha nmod
    sfs_size=$(stat -c%s "$OUT_SFS")
    md5=$(md5sum "$OUT_SFS" | cut -d' ' -f1)
    sha=$(sha256sum "$OUT_SFS" | cut -d' ' -f1)
    nmod=$(unsquashfs -l "$OUT_SFS" 2>/dev/null | grep -c '\.ko$' || true)
    mkdir -p "$BUILD_DIR"
    {
        echo "# los-tv live-rootfs build manifest"
        echo "date_utc:      $(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "host:          $(hostname)"
        echo "user:          $(id -un)"
        echo "mode:          ${MODE}"
        echo "devuan_suite:  ${DEVUAN_SUITE}"
        echo "devuan_mirror: ${DEVUAN_MIRROR}"
        echo "aaropa_repo:   ${AAROPA_REPO} (${AAROPA_SUITE}), pinned=${AAROPA_PINNED}"
        echo "aaropa_pins:   ${AAROPA_PINS}"
        echo "recipe_ref:    ${INSTALLER_RECIPE_REF}"
        echo "kernel:        ${KVER}"
        echo "sfs:           ${OUT_SFS}"
        echo "sfs_bytes:     ${sfs_size}"
        echo "sfs_md5:       ${md5}"
        echo "sfs_sha256:    ${sha}"
        echo "kernel_modules:${nmod}"
    } >"$BUILD_DIR/manifest.txt"
    cat "$BUILD_DIR/manifest.txt"
}

main() {
    if [ "$(id -u)" -eq 0 ] && can_mknod; then MODE=root; else MODE=unshare; fi
    export MODE

    check_host
    fetch_devuan_keyring
    build_rootfs
    stage_modules
    apply_overlays
    run_chroot_setup
    collect_packages
    unmount_rootfs
    cleanup_rootfs
    pack_sfs
    [ "$VERIFY" = 1 ] && verify_sfs
    write_manifest
    if [ "$KEEP" = 0 ]; then
        log "удаляю rootfs $ROOTFS"
        rm -rf "$ROOTFS"
    fi
    log "готово: $OUT_SFS"
}

main "$@"
