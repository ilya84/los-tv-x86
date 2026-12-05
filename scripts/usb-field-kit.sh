#!/bin/bash
# usb-field-kit.sh — dd-совместимая подготовка field-kit флешки.
#
#   sudo ./scripts/usb-field-kit.sh init   [DEV] <iso|sftp://user@host/path.iso> [--yes]
#   sudo ./scripts/usb-field-kit.sh update [DEV] <iso|sftp://user@host/path.iso> [--yes]
#   sudo ./scripts/usb-field-kit.sh pull   [DEV]
#   sudo ./scripts/usb-field-kit.sh list   [DEV]
#
# DEV можно не указывать.  Если воткнута одна USB-флешка, скрипт сам её
# найдёт (init ещё и переспросит).  Если флешек несколько — попросит
# указать нужную первым параметром.
#
# sftp:// монтируется через sshfs во временный каталог (ro), ISO читается
# прямо с sshfs и размонтируется после dd. Промежуточная копия не нужна.
# Для ключа пользователя: sudo SSHFS_EXTRA="-o IdentityFile=/home/user/.ssh/id_ed25519" ...
#
# init:
#   * dd ISO на флешку (как обычно, загрузка не меняется);
#   * добавляет в GPT флешки раздел LOSTVREPORT после ISO;
#   * форматирует его FAT32 и создаёт los-tv-reports/.
#
# update:
#   * проверяет, что новый ISO не залезает на LOSTVREPORT;
#   * dd нового ISO;
#   * возвращает в GPT раздел LOSTVREPORT на прежнее место;
#   * НЕ форматирует его — отчёты сохраняются.
#
# Требования: root, dd, sfdisk (util-linux), mkfs.vfat (dosfstools),
# lsblk, blkid, partprobe/blockdev; sshfs — только для sftp://.
# Работает только с block device.
set -euo pipefail

CMD=${1:-}
[ -n "$CMD" ] && shift || true

YES=0
CONFIRMED=0
DEV=""
ISO=""
ISO_SOURCE=""
SFTP_MNT=""
SSHFS_EXTRA=${SSHFS_EXTRA:-}
POS=()
for a in "$@"; do
    case "$a" in
        --yes|-y) YES=1 ;;
        -h|--help|help) CMD=help ;;
        *) POS+=("$a") ;;
    esac
done

die() { echo "ОШИБКА: $*" >&2; exit 1; }
usage() {
    sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d'
    exit "${1:-2}"
}
confirm() {
    [ "$YES" -eq 1 ] && return 0
    printf '%s [y/N] ' "$1" >&2
    if [ ! -t 0 ]; then
        printf '\n' >&2
        die "нет TTY для подтверждения; добавь --yes"
    fi
    local ans
    read -r ans
    case "$ans" in
        y|Y|yes|YES|да|Да) return 0 ;;
        *) return 1 ;;
    esac
}

# ---------- разбор аргументов ----------
case "$CMD" in
    -h|--help|help) usage 0 ;;
    init|update)
        for p in "${POS[@]}"; do
            if [ -z "$DEV" ] && { [ -b "$p" ] || [[ "$p" == /dev/* ]]; }; then
                [ -b "$p" ] || die "не block device: $p"
                DEV=$p
            elif [ -z "$ISO" ]; then
                ISO=$p
            else
                die "лишний аргумент: $p"
            fi
        done
        [ -n "$ISO" ] || usage
        ;;
    pull|list)
        for p in "${POS[@]}"; do
            [ -z "$DEV" ] || die "лишний аргумент: $p"
            [ -b "$p" ] || die "не block device: $p"
            DEV=$p
        done
        ;;
    help) usage 0 ;;
    *) usage ;;
esac

need_root() {
    [ "$(id -u)" -eq 0 ] || die "нужен root (sudo)"
}
need_dev() {
    [ -n "$DEV" ] || die "не выбрана флешка"
    [ -b "$DEV" ] || die "$DEV не block device"
    need_root
}
need_iso() {
    [ -n "$ISO" ] || usage
    [ -f "$ISO" ] || die "нет ISO: $ISO"
}
need_tools() {
    local t
    for t in dd sfdisk mkfs.vfat lsblk blkid partprobe blockdev; do
        command -v "$t" >/dev/null 2>&1 || die "нет $t (util-linux/dosfstools)"
    done
}

cleanup_sftp() {
    if [ -n "${SFTP_MNT:-}" ] && [ -d "$SFTP_MNT" ]; then
        umount "$SFTP_MNT" 2>/dev/null || fusermount -u "$SFTP_MNT" 2>/dev/null || true
        rmdir "$SFTP_MNT" 2>/dev/null || true
    fi
    SFTP_MNT=""
}
trap cleanup_sftp EXIT
trap 'cleanup_sftp; exit 130' INT TERM HUP

# sftp://user@host[:port]/path/file.iso -> sshfs mount of the parent dir.
# The ISO is read directly from the FUSE mount by dd; no local copy.
mount_sftp_iso() {
    local url=$1 rest userhost path dir base user hostport host port remote
    local -a sshfs_opts=()
    command -v sshfs >/dev/null 2>&1 || die "нет sshfs (установи sshfs)"
    rest=${url#sftp://}
    case "$rest" in
        */*) ;;
        *) die "sftp URL должен указывать на файл: $url" ;;
    esac
    userhost=${rest%%/*}
    path=/${rest#*/}
    if command -v python3 >/dev/null 2>&1; then
        path=$(python3 -c 'import sys,urllib.parse; print(urllib.parse.unquote(sys.argv[1]))' "$path")
    fi
    dir=${path%/*}
    [ -n "$dir" ] || dir=/
    base=${path##*/}
    [ -n "$base" ] || die "sftp URL без имени файла: $url"

    user=""
    hostport=$userhost
    case "$userhost" in
        *@*) user=${userhost%@*}; hostport=${userhost##*@} ;;
    esac
    host=$hostport
    port=""
    case "$hostport" in
        \[*\]) ;;
        *:*) host=${hostport%:*}; port=${hostport##*:} ;;
    esac
    remote="${user:+$user@}$host:$dir"

    [ -n "$SSHFS_EXTRA" ] && read -r -a sshfs_opts <<< "$SSHFS_EXTRA"
    SFTP_MNT=$(mktemp -d /tmp/los-tv-sftp.XXXXXX) || die "mktemp"
    echo "sshfs $remote → $SFTP_MNT (ro)"
    if [ -n "$port" ]; then
        sshfs -p "$port" "${sshfs_opts[@]}" -o ro "$remote" "$SFTP_MNT" \
            || die "sshfs failed; для ключа пользователя задай SSHFS_EXTRA='-o IdentityFile=...'"
    else
        sshfs "${sshfs_opts[@]}" -o ro "$remote" "$SFTP_MNT" \
            || die "sshfs failed; для ключа пользователя задай SSHFS_EXTRA='-o IdentityFile=...'"
    fi
    ISO="$SFTP_MNT/$base"
    [ -f "$ISO" ] || die "не найден файл в sftp: $path"
    ISO_SOURCE=$url
}

resolve_iso() {
    [ -n "$ISO" ] || usage
    case "$ISO" in
        sftp://*) mount_sftp_iso "$ISO" ;;
    esac
}

# ---------- поиск USB-накопителей ----------
# Только целые диски: TYPE=disk, TRAN=usb (или removable mmc), не root.
# Телефоны MTP/ADB сюда не попадают — это не block devices.
list_usb_disks() {
    local line name type rm tran model size ro root_src root_disk
    root_src=$(findmnt -no SOURCE / 2>/dev/null || true)
    root_disk=""
    [ -n "$root_src" ] && root_disk=$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n1)

    while IFS= read -r line; do
        name=$(printf '%s\n' "$line" | sed -n 's/.*NAME="\([^"]*\)".*/\1/p')
        type=$(printf '%s\n' "$line" | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p')
        rm=$(printf '%s\n' "$line" | sed -n 's/.*RM="\([^"]*\)".*/\1/p')
        tran=$(printf '%s\n' "$line" | sed -n 's/.*TRAN="\([^"]*\)".*/\1/p')
        model=$(printf '%s\n' "$line" | sed -n 's/.*MODEL="\([^"]*\)".*/\1/p')
        size=$(printf '%s\n' "$line" | sed -n 's/.*SIZE="\([^"]*\)".*/\1/p')
        ro=$(printf '%s\n' "$line" | sed -n 's/.*RO="\([^"]*\)".*/\1/p')

        [ "$type" = "disk" ] || continue
        [ "$ro" = "1" ] && continue
        case "$name" in
            loop*|sr*|dm-*|md*|zram*|nbd*|ram*) continue ;;
        esac
        [ "$name" = "$root_disk" ] && continue
        if [ "$tran" = "mmc" ] && [ "$rm" != "1" ]; then
            continue
        fi
        if [ "$tran" != "usb" ] && [ "$tran" != "mmc" ]; then
            continue
        fi
        [ "$size" = "0B" ] && continue
        printf '%s\t%s\t%s\t%s\t%s\n' \
            "/dev/$name" "${model:-USB disk}" "$size" "${rm:-0}" "${tran:-?}"
    done < <(lsblk -dn -P -o NAME,TYPE,RM,TRAN,MODEL,SIZE,RO 2>/dev/null)
}

is_detected_usb() {
    local d=$1 line
    while IFS= read -r line; do
        [ "${line%%$'\t'*}" = "$d" ] && return 0
    done < <(list_usb_disks)
    return 1
}

drive_desc() {
    local d=$1 _m _s _r _t
    IFS=$'\t' read -r _ _m _s _r _t <<< "$d"
    printf '(«%s», %s, %s, %s)' \
        "$_m" "$_s" \
        "$([ "$_r" = "1" ] && echo removable || echo fixed)" "$_t"
}

select_dev() {
    local need=$1 d msg i
    if [ -n "$DEV" ]; then
        [ -b "$DEV" ] || die "не block device: $DEV"
        if ! is_detected_usb "$DEV"; then
            echo "ВНИМАНИЕ: $DEV не выглядит USB-флешкой (TRAN/RM не usb)"
        fi
        return 0
    fi

    local drives=()
    mapfile -t drives < <(list_usb_disks)
    if [ "${#drives[@]}" -eq 0 ]; then
        die "не вижу USB-флешек; укажи /dev/sdX явно"
    fi

    if [ "${#drives[@]}" -gt 1 ]; then
        msg="Вижу флешки на "
        for i in "${!drives[@]}"; do
            [ "$i" -gt 0 ] && msg+=", "
            msg+="${drives[$i]%%$'\t'*}"
        done
        # «, » перед последней заменить на « и »
        msg=$(printf '%s' "$msg" | sed 's/, \([^,]*\)$/ и \1/')
        echo "$msg — укажи первым параметром после команды (init/update/pull) нужную флешку." >&2
        exit 2
    fi

    d=${drives[0]}
    DEV=${d%%$'\t'*}
    case "$need" in
        init)
            confirm "Вижу флешку $DEV $(drive_desc "$d") — её переписываем?" || exit 1
            CONFIRMED=1
            ;;
        update|pull)
            if [ -z "$(report_line "$DEV")" ]; then
                die "на $DEV нет раздела LOSTVREPORT — это не field-kit флешка (сначала init)"
            fi
            echo "Использую $DEV $(drive_desc "$d"): LOSTVREPORT найден."
            ;;
        list)
            echo "Использую $DEV $(drive_desc "$d")."
            ;;
    esac
}

# ---------- проверки/утилиты ----------
is_mounted() {
    local m
    if lsblk -ln -o MOUNTPOINTS "$DEV" >/dev/null 2>&1; then
        m=$(lsblk -ln -o MOUNTPOINTS "$DEV" 2>/dev/null)
    else
        m=$(lsblk -ln -o MOUNTPOINT "$DEV" 2>/dev/null)
    fi
    printf '%s\n' "$m" | grep -qv '^$'
}

refuse_root_disk() {
    local root_src root_disk dev_disk
    root_src=$(findmnt -no SOURCE / 2>/dev/null || true)
    [ -n "$root_src" ] || return 0
    root_disk=$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n1)
    dev_disk=$(basename "$DEV")
    [ "$root_disk" = "$dev_disk" ] && die "$DEV — диск, на котором стоит система"
    return 0
}

part_name() {
    local dev=$1
    lsblk -lnpo NAME,TYPE "$dev" 2>/dev/null | awk '$2 == "part" {p=$1} END {if (p) print p}'
}

last_partition() {
    local dev=$1 p i
    for i in $(seq 1 40); do
        p=$(part_name "$dev")
        [ -n "$p" ] && [ -b "$p" ] && { echo "$p"; return 0; }
        sleep 0.25
    done
    return 1
}

reload_parts() {
    partprobe "$DEV" 2>/dev/null || blockdev --rereadpt "$DEV" 2>/dev/null || true
    command -v udevadm >/dev/null 2>&1 && udevadm settle 2>/dev/null || true
}

iso_sectors() {
    local bytes
    bytes=$(stat -c%s "$ISO")
    echo $(( (bytes + 511) / 512 ))
}

report_line() {
    local dev=${1:-$DEV}
    sfdisk -d "$dev" 2>/dev/null | grep -F 'name="LOSTVREPORT"' | head -n1 || true
}

show_layout() {
    echo "--- $DEV ---"
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS "$DEV"
    echo
    echo "LOSTVREPORT:"
    sfdisk -d "$DEV" 2>/dev/null | grep -F 'name="LOSTVREPORT"' || echo "  (нет)"
}

# ---------- команды ----------
do_init() {
    need_dev; need_iso; need_tools
    is_mounted && die "$DEV или его разделы смонтированы — отмонтируй"
    if [ -n "$ISO_SOURCE" ]; then echo "ISO source: $ISO_SOURCE"; fi
    refuse_root_disk

    if [ "$YES" -eq 0 ] && [ "$CONFIRMED" -eq 0 ]; then
        show_layout
        confirm "это уничтожит $DEV. Продолжить?" || exit 1
    fi

    local sec start
    sec=$(iso_sectors)
    start=$(( (sec + 2047) / 2048 * 2048 ))
    echo "ISO: $ISO ($(stat -c%s "$ISO") Б, $sec sectors)"
    echo "dd → $DEV"
    dd if="$ISO" of="$DEV" bs=4M status=progress conv=fsync
    sync
    reload_parts

    echo "GPT: добавляю LOSTVREPORT с LBA $start"
    sfdisk --force --append "$DEV" <<EOF
start=$start, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="LOSTVREPORT"
EOF
    sync
    reload_parts

    local part
    part=$(last_partition "$DEV") || die "не появился раздел LOSTVREPORT"
    echo "format $part (FAT32, label LOSTVREPORT)"
    mkfs.vfat -F 32 -n LOSTVREPORT "$part"

    local mnt
    mnt=$(mktemp -d /tmp/los-tv-usb.XXXXXX)
    mount "$part" "$mnt"
    mkdir -p "$mnt/los-tv-reports"
    cat > "$mnt/README.txt" <<'EOF'
los-tv field kit — report partition

This FAT32 partition is writable by the live hardware probe.
Reports are never overwritten: latest.tar.gz, latest1.tar.gz, latest2.tar.gz, ...
Copy them off before reformatting the stick.
EOF
    sync
    umount "$mnt"
    rmdir "$mnt"

    echo
    echo "ГОТОВО: $part (LOSTVREPORT)"
    echo "Обновление ISO:  sudo $0 update $DEV <new.iso> --yes"
}

do_update() {
    need_dev; need_iso; need_tools
    is_mounted && die "$DEV или его разделы смонтированы — отмонтируй"
    if [ -n "$ISO_SOURCE" ]; then echo "ISO source: $ISO_SOURCE"; fi
    refuse_root_disk

    local line start size sec usb_sec
    line=$(report_line)
    [ -n "$line" ] || die "на $DEV нет GPT-раздела LOSTVREPORT; сначала init"
    start=$(printf '%s\n' "$line" | sed -n 's/.*start= *\([0-9][0-9]*\).*/\1/p')
    size=$(printf '%s\n' "$line" | sed -n 's/.*size= *\([0-9][0-9]*\).*/\1/p')
    [ -n "$start" ] && [ -n "$size" ] || die "не разобрал LOSTVREPORT в sfdisk -d"

    sec=$(iso_sectors)
    usb_sec=$(blockdev --getsz "$DEV")
    [ "$sec" -le "$start" ] || die "новый ISO ($sec sectors) залезает на LOSTVREPORT (start=$start)"
    [ $((start + size)) -le "$usb_sec" ] || die "LOSTVREPORT выходит за пределы $DEV"

    echo "ISO: $ISO ($(stat -c%s "$ISO") Б, $sec sectors)"
    echo "LOSTVREPORT: start=$start size=$size (сохраняется)"
    echo "dd → $DEV"
    dd if="$ISO" of="$DEV" bs=4M status=progress conv=fsync
    sync
    reload_parts

    echo "GPT: возвращаю LOSTVREPORT на LBA $start"
    sfdisk --force --append "$DEV" <<EOF
start=$start, size=$size, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="LOSTVREPORT"
EOF
    sync
    reload_parts

    echo
    echo "ГОТОВО: $DEV обновлён, отчёты на LOSTVREPORT сохранены"
    blkid -t LABEL=LOSTVREPORT 2>/dev/null || true
}

do_list() {
    need_dev
    show_layout
}

do_pull() {
    need_dev
    local part mnt
    part=$(blkid -t LABEL=LOSTVREPORT -o device 2>/dev/null | head -n1 || true)
    [ -n "$part" ] || part=$(lsblk -lnpo NAME,LABEL "$DEV" 2>/dev/null | awk '$2=="LOSTVREPORT"{print $1; exit}')
    [ -n "$part" ] || die "не найден LOSTVREPORT на $DEV"
    mnt=$(mktemp -d /tmp/los-tv-pull.XXXXXX)
    mount -o ro "$part" "$mnt"
    "$(dirname "$0")/field-kit-pull-live.sh" "$mnt"
    umount "$mnt"
    rmdir "$mnt"
}

case "$CMD" in
    init)
        select_dev init
        resolve_iso
        do_init
        ;;
    update)
        select_dev update
        resolve_iso
        do_update
        ;;
    pull)
        select_dev pull
        do_pull
        ;;
    list)
        select_dev list
        do_list
        ;;
    help) usage 0 ;;
    *) usage ;;
esac
