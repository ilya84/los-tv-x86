# Shared helpers for build.sh.  Sourced, not executed.

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "нужна команда '$1' (см. README, раздел «Зависимости»)"
}

# mknod is blocked by seccomp on the project container; mmdebstrap can still
# bootstrap in a user namespace, and fakeroot fixes file ownership at pack time.
can_mknod() {
    local f
    f=$(mktemp -u "${TMPDIR:-/tmp}/mknod-test.XXXXXX") || return 1
    if mknod "$f" c 1 3 2>/dev/null; then
        rm -f "$f"
        return 0
    fi
    return 1
}

# Run a command inside ROOTFS with /dev, /proc and /sys available.
# Works as real root (bind mounts) and unprivileged (user namespace + mounts).
chroot_exec() {
    local cmd="$1"
    mkdir -p "$ROOTFS/dev" "$ROOTFS/proc" "$ROOTFS/sys" "$ROOTFS/tmp"
    [ -f "$ROOTFS/etc/resolv.conf" ] || cp -L /etc/resolv.conf "$ROOTFS/etc/resolv.conf" 2>/dev/null || true

    if [ "$(id -u)" -eq 0 ] && [ "${MODE:-}" = "root" ]; then
        local mounted=0
        mount --bind /dev  "$ROOTFS/dev"  && mounted=1
        mount -t proc proc "$ROOTFS/proc" 2>/dev/null || true
        mount -t sysfs sys "$ROOTFS/sys"  2>/dev/null || true
        local rc=0
        chroot "$ROOTFS" /bin/bash -c "$cmd" || rc=$?
        umount "$ROOTFS/sys"  2>/dev/null || true
        umount "$ROOTFS/proc" 2>/dev/null || true
        [ "$mounted" = 1 ] && umount "$ROOTFS/dev" 2>/dev/null || true
        return $rc
    fi

    unshare -r -m --propagation private bash -c '
        root=$1; shift
        mkdir -p "$root/dev" "$root/proc" "$root/sys"
        mount --bind /dev "$root/dev"
        mount -t proc proc "$root/proc" 2>/dev/null || true
        mount -t sysfs sys "$root/sys" 2>/dev/null || true
        exec chroot "$root" /bin/bash -c "$*"
    ' bash "$ROOTFS" "$cmd"
}

# Print the package include list: all lists, comments/blank lines removed,
# exclusions applied, duplicates dropped, comma separated.
package_csv() {
    local f p excl="$HERE/packages/exclude.list"
    local -a out=()
    for f in "$HERE"/packages/upstream-base.list \
             "$HERE"/packages/upstream-installer.list \
             "$HERE"/packages/los-tv-live.list; do
        while IFS= read -r p; do
            p="${p%%#*}"
            p="${p//[[:space:]]/}"
            [ -n "$p" ] || continue
            if [ -f "$excl" ] && grep -qxF -- "$p" "$excl"; then
                continue
            fi
            out+=("$p")
        done < "$f"
    done
    printf '%s\n' "${out[@]}" | awk '!seen[$0]++' | paste -sd, -
}
