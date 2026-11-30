# Pinned, source-controlled inputs for the los-tv live installer rootfs.
#
# The base OS is Devuan ceres (no systemd), matching the stock Ananda-Aropa
# installer image that the old binary patch was applied to.  Calamares and the
# A/B modules come from the pinned Ananda-Aropa packages, not from a patched
# install.sfs.

# --- base distribution -------------------------------------------------------
DEVUAN_SUITE="${DEVUAN_SUITE:-ceres}"
DEVUAN_MIRROR="${DEVUAN_MIRROR:-http://deb.devuan.org/merged}"
DEVUAN_COMPONENTS="${DEVUAN_COMPONENTS:-main,contrib,non-free,non-free-firmware}"

# --- Ananda-Aropa Calamares package repository (GitHub Pages) ----------------
# The repo is HTTPS and the packages are pinned below.  We do not have a
# detached copy of the signing key, so the repo is marked trusted=yes; apt still
# checks the SHA256 of every .deb against the Packages index, and the versions
# are pinned so a silent upgrade cannot slip in.
AAROPA_REPO="${AAROPA_REPO:-https://ananda-aropa.github.io/aaropa_deb_repo/}"
AAROPA_SUITE="${AAROPA_SUITE:-unstable}"
AAROPA_PINNED="${AAROPA_PINNED:-1}"
AAROPA_PINS="${AAROPA_PINS:-aaropa-calamares=3.3.14-1 calamares-settings-blissos=1.1.0-24 grub-theme-blissos-white-1080p=1.2.0-5 busybox-aaropa=1:1.37.0-10.1}"

# Upstream installer recipe (provides the JWM/desktop template, pinned).
INSTALLER_RECIPE_URL="${INSTALLER_RECIPE_URL:-https://github.com/Ananda-Aropa/aaropa_rootfs_installer_blissos.git}"
INSTALLER_RECIPE_REF="${INSTALLER_RECIPE_REF:-da5f3295ba68a50a724d434088dfac7a4b10f6b1}"

# --- our kernel --------------------------------------------------------------
# The live rootfs must use the AOSP kernel built for los-tv, never a distro
# kernel: modules/firmware and the initrd live flow are built for it.
KVER="${KVER:-6.18.21-zenith+}"
TREE="${TREE:-$HOME/android/los-tv-23-rc2}"
MODULES_REL="out/target/product/x86_64_tv/system/lib/modules"

# --- network -----------------------------------------------------------------
# Optional host:port HTTP proxy for apt/curl/git (e.g. 192.168.5.252:10809).
NET_PROXY="${NET_PROXY:-}"

# --- output ------------------------------------------------------------------
ROOTFS="${ROOTFS:-${HERE:-$PWD}/build/rootfs}"
OUT_SFS="${OUT_SFS:-${HERE:-$PWD}/build/install.sfs}"
