#!/bin/bash
# mmdebstrap --setup-hook: runs after apt/dpkg configuration but before any
# package is downloaded.  $1 is the target root directory (not chrooted yet).
set -euo pipefail

root=$1
mkdir -p "$root/etc/apt/sources.list.d"

# Ananda-Aropa Calamares/A-B/theme packages.  trusted=yes + version pins in
# config.sh; HTTPS transport, SHA256 still checked by apt.
cat >"$root/etc/apt/sources.list.d/aaropa.list" <<EOF
deb [trusted=yes] ${AAROPA_REPO} ${AAROPA_SUITE} main
EOF

# Proxy for the in-chroot apt (removed again in build.sh cleanup).
if [ -n "${NET_PROXY:-}" ]; then
    mkdir -p "$root/etc/apt/apt.conf.d"
    cat >"$root/etc/apt/apt.conf.d/99-los-tv-proxy" <<EOF
Acquire::http::Proxy "http://${NET_PROXY}";
Acquire::https::Proxy "http://${NET_PROXY}";
EOF
fi

echo "los-tv-installer" >"$root/etc/hostname"
