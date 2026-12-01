#!/bin/bash
# Runs inside the new rootfs (chroot) as the last build step.
# Everything here must be non-interactive and idempotent.
set -euo pipefail

: "${KVER:?KVER не задан}"

# --- hostname / init ---------------------------------------------------------
echo "los-tv-installer" >/etc/hostname
ln -sfn sbin/init /init

# --- console: autologin on tty1 + serial getty -------------------------------
if [ -f /etc/inittab ]; then
    # Заменяем строку целиком: idempotentно и не двоит аргументы getty.
    sed -i -E 's@^1:2345:.*@1:2345:respawn:/sbin/getty -n -l /usr/sbin/autologin -8 --noclear 38400 tty1@' /etc/inittab
    # getty запускает наш login-wrapper: обычный /bin/login, а при
    # los_tv_serial_shell=1 — root-shell (без правки inittab на лету).
    # Детерминированный старт ssh при входе в runlevel 2 (sysvinit "once"),
    # независимо от порядка/сбоев rc2.d.
    grep -q '^SS:' /etc/inittab || \
        echo 'SS:23:once:/usr/local/bin/los-tv-ssh-boot' >>/etc/inittab
    if grep -q '^T0:' /etc/inittab; then
        sed -i -E 's@^T0:.*@T0:23:respawn:/sbin/getty -L -l /usr/local/bin/los-tv-serial-login ttyS0 115200 vt100@' /etc/inittab
    else
        echo 'T0:23:respawn:/sbin/getty -L -l /usr/local/bin/los-tv-serial-login ttyS0 115200 vt100' >>/etc/inittab
    fi
else
    echo "WARN: нет /etc/inittab — serial getty не настроен" >&2
fi

# --- live-каталоги, которые создаёт upstream post-setup.sh -------------------
# Без них initrd не может сделать mount --move /mnt -> /install/cdrom и
# bind /install/cdrom -> /install/source, и Calamares не находит /source.
mkdir -p /android /cdrom /source /data /boot/grub /boot/efi

# --- root-only live access ---------------------------------------------------
# В live-среде бесправного пользователя нет: всё работает от root. Старый
# пользователь los (из ранних сборок) удаляется, если он есть.
if id los >/dev/null 2>&1; then
    userdel -r los >/dev/null 2>&1 || true
fi
rm -f /etc/sudoers.d/90-los-tv-live
# Пароль не зашиваем: root заблокирован, вход по ssh невозможен до `passwd root`.
passwd -l root >/dev/null 2>&1 || true

# --- ssh: sftp/scp, password auth, root locked until passwd ------------------
install -d -m 0755 /etc/ssh/sshd_config.d
if ! grep -qE '^Include +/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config; then
    sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi
# host keys при первом старте, не в образе
rm -f /etc/ssh/ssh_host_*
update-rc.d ssh defaults >/dev/null 2>&1 || update-rc.d ssh enable >/dev/null 2>&1 || true
update-rc.d los-tv-live defaults 18 82 >/dev/null 2>&1 || true
update-rc.d dbus defaults >/dev/null 2>&1 || true
update-rc.d udev defaults >/dev/null 2>&1 || true
update-rc.d eudev defaults >/dev/null 2>&1 || true
update-rc.d rsyslog defaults >/dev/null 2>&1 || true
update-rc.d network-manager defaults >/dev/null 2>&1 || true

# --- kernel modules / firmware ----------------------------------------------
grep -qx 'ax88179_178a' /etc/modules 2>/dev/null || echo 'ax88179_178a' >>/etc/modules
grep -qx 'usbnet' /etc/modules 2>/dev/null || echo 'usbnet' >>/etc/modules
grep -qx 'mii' /etc/modules 2>/dev/null || echo 'mii' >>/etc/modules

mkdir -p /var/log /var/lib/misc
ldconfig || true
depmod -a "$KVER" || echo "WARN: depmod $KVER не удался (модули уже с modules.dep)" >&2

# --- Calamares welcome: A/B требует 24 ГиБ (как в patch-install-sfs.sh) ------
W=/etc/calamares/modules/welcome.conf
if [ -f "$W" ]; then
    sed -i -E 's/^([[:space:]]*requiredStorage:).*/\1    24.0/' "$W"
fi

# --- misc --------------------------------------------------------------------
mkdir -p /root/.cache/calamares
chmod 0700 /root/.cache/calamares
cat >/etc/adjtime <<'EOF'
0.0 0 0.0
0
UTC
EOF

echo "chroot-setup: готово"
