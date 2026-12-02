# Собственный live-rootfs установщика los-tv

> **Статус 2026-12-02:** собрано и проверено. `install.sfs` 581 836 800 Б,
> md5 `dcccf0e0a253bf56a6233fd8d23bb54b`, 4860 модулей 6.18.21-zenith+;
> own-installer ISO `20261201` (build `1796114381`) — физический clean
> install на e3000n PASS. Live на NVIDIA 1155 виснет после GRUB —
> отдельная проблема (нужны `nomodeset`/TTY/логи Xorg/Calamares).

Сборка `install.sfs` (live-rootfs инсталлятора) **из исходников**, без
`unsquashfs`/`sed`/`mksquashfs` по чужому бинарному образу.

Заменяет `installer/patch-install-sfs.sh` для основного пути: тот патчил
готовый Devuan-SFS от Ananda-Aropa. Здесь тот же Devuan ceres + пакеты
Ananda-Aropa + наш оверлей, но rootfs собирается одной командой и наши
изменения (ядро, модули, firmware, sshd, сеть, serial, логи) лежат в git.

```
installer/live-rootfs/
├── build.sh                 # одна команда: rootfs → install.sfs + manifest
├── config.sh                # пины: Devuan ceres, aaropa repo, ядро
├── lib.sh                   # chroot/unshare, список пакетов
├── packages/                # upstream pkglist + наши добавления + exclude
├── hooks/setup-hook.sh      # mmdebstrap: apt sources (aaropa), proxy
├── hooks/chroot-setup.sh    # внутри rootfs: ssh, inittab, users, depmod
├── overlay/                 # live-специфика: sshd, motd, логи, init-скрипт
├── vendor/                  # stage-1 inventory старого SFS (reference)
├── integrate-iso.sh         # положить SFS в дерево + GRUB + собрать ISO
└── README.md
```

## Что внутри

* **База** — Devuan ceres (sysvinit, без systemd), как у upstream
  `aaropa_rootfs_base`. Пакетные списки — из upstream `aaropa_rootfs_base`
  и `aaropa_rootfs_installer_blissos` (пины в `config.sh`), плюс
  `packages/los-tv-live.list`.
* **Calamares** — `aaropa-calamares` (Provides: calamares) и
  `calamares-settings-blissos` из pinned Ananda-Aropa apt-репозитория;
  наши конфиги и A/B-модули — в `installer/overlay` (bootcfg, gen-img,
  gen-fstab, `10_blissos`, `make-ab.conf`, `settings.conf`, обёртки
  `grub-install-los-tv`/`grub-mkconfig-los-tv`, live-probe, loghttp).
* **Ядро** — берётся **не из дистрибутива**: модули
  `6.18.21-zenith+` копируются из дерева AOSP
  (`out/target/product/x86_64_tv/system/lib/modules/`).
  В образе `/system/lib/modules/6.18.21-zenith+`, а `/usr/lib/modules` —
  симлинк на него (так же, как в старом SFS; `/system` — настоящий каталог,
  его не перекрывает initrd).
* **Firmware** — `firmware-misc-nonfree` (nouveau/nv*, i915), 
  `firmware-amd-graphics`, `firmware-intel-graphics`, `firmware-realtek`,
  `firmware-iwlwifi`; каталог `/usr/lib/firmware` настоящий (не симлинк).
* **Сеть/доступ** — `network-manager` + DHCP, `openssh-server`,
  AX88179 (`ax88179_178a` в `/etc/modules`), serial getty `ttyS0`.
* **Логи** — `dmesg`, `/var/log/syslog` (rsyslog), Xorg, Calamares,
  `los-tv-live-logs` (tar.gz), `los-tv-loghttp` (HTTP :8080).

## Зависимости хоста

Сборка проверена на контейнере `los-opencode` (Debian 12, root):
`mmdebstrap`, `squashfs-tools`, `uidmap`, `git`, `python3`, `curl`.
`fakeroot` — для сборки без root.

Диск: ~3.5–4 ГБ на rootfs+cache+SFS. Время: 20–45 мин (сеть).

## Сборка

На контейнере `.30` (root, есть uidmap; `mknod` заблокирован seccomp,
поэтому mmdebstrap идёт в режиме `unshare`, это нормально):

```sh
cd /root/los-tv-project/installer/live-rootfs
NET_PROXY=192.168.5.252:10809 \
  ./build.sh --modules /path/to/6.18.21-zenith+
```

`--modules` — каталог с содержимым `6.18.21-zenith+` (модули + modules.dep).
Без него модули берутся из `TREE`:

```sh
TREE=$HOME/android/los-tv-23-rc2 NET_PROXY=192.168.5.252:10809 ./build.sh
```

Переиспользовать уже собранный rootfs (перепаковать SFS после правки
оверлея):

```sh
./build.sh --reuse --out build/install.sfs
```

Результат:

```
build/install.sfs        # готовый образ
build/manifest.txt       # дата, пины, md5/sha256, число модулей
build/packages.txt       # dpkg-query: точные версии всех пакетов
build/rootfs/            # дерево rootfs (для отладки; --clean удалит)
```

`build/manifest.txt` и `build/packages.txt` — evidence для приёмки; их
нужно сохранять вместе с SFS.

## Добавить пакет/драйвер

1. Пакет из Devuan — в `packages/los-tv-live.list`, затем полная сборка.
2. Модуль ядра — он уже в дереве модулей AOSP; для autoload добавить имя
   в `hooks/chroot-setup.sh` (`/etc/modules`) или в
   `overlay/etc/modules-load.d/los-tv-live.conf`.
3. Firmware — пакет в `packages/los-tv-live.list`; либо положить файл в
   `overlay/usr/lib/firmware/...`.
4. Конфиг Calamares — `installer/overlay/etc/calamares/...` (этот же
   оверлей использует старый `patch-install-sfs.sh`).

## Интеграция в ISO

```sh
cd /root/los-tv-project/installer/live-rootfs
./integrate-iso.sh --tree ~/android/los-tv-23-rc2 --sfs build/install.sfs --build-iso
```

Скрипт:
* делает бэкап текущего `iso/install.sfs` (и `install.sfs.devuan-fallback`
  в дереве — старый установщик остаётся как fallback);
* копирует новый SFS;
* добавляет в GRUB пункт `Install (nomodeset)` и `console=ttyS0,115200`
  (idempotent);
* по `--build-iso` запускает `bash ~/build-image.sh iso_img`.

Откат: `./integrate-iso.sh --restore` вернёт бэкап SFS и grub.cfg.

## SSH / SFTP / SCP в live (handoff §6a)

В live-среде есть **только root** (бесправного пользователя нет и он не
создаётся). Политика доступа:

* `PermitRootLogin yes`, `AllowUsers root`, `PasswordAuthentication yes`;
* `PermitEmptyPasswords no` — вход без пароля запрещён;
* в образе root **заблокирован** (`passwd -l`), пароль не зашивается.

Поэтому до `passwd root` ssh/sftp/scp не пускают, после — пускают под root.

На консоли/TTY live-системы:

```sh
passwd root          # после этого ssh/sftp/scp под root работают
```

Конфиг: `overlay/etc/ssh/sshd_config.d/10-los-tv.conf` (первый Include в
`sshd_config`), `Subsystem sftp internal-sftp`.
sshd стартует детерминированно: `S02ssh` + inittab `SS:23:once:` →
`/usr/local/bin/los-tv-ssh-boot` (генерирует host keys и поднимает sshd).
Host keys в образ не попадают. Сеть: AX88179 + NetworkManager DHCP.

Проверка (с другой машины): `ssh root@<ip>`, `sftp root@<ip>`,
`scp file root@<ip>:/tmp/` — до `passwd` отказ, после — успех.

## Логи и диагностика

* TTY: `Ctrl+Alt+F2` (в initrd открыты tty2/tty3, в rootfs — tty2..6).
* Serial: `ttyS0` 115200 (getty `T0` в `/etc/inittab`); в GRUB Install
  добавлен `console=ttyS0,115200`.
* `los-tv-live-logs` — tar.gz с dmesg/Xorg/calamares/lsblk/lspci.
* `http://<ip>:8080/` — `los-tv-loghttp` (session.log + diag).
* Calamares: `/root/.cache/calamares/session.log`.

## NVIDIA / nomodeset

Пункт GRUB **`Install (nomodeset)`** поднимает live на VESA/modesetting.
Если на NVIDIA Calamares не стартует — грузиться этим пунктом и снимать
логи через serial/ssh/TTY. `nouveau.ko` и firmware в образе есть; модули
ядра — полный набор 6.18.21-zenith+.

## Проверки, которые делает build.sh

* в SFS есть `calamares`, `/etc/calamares/settings.conf`, `10_blissos`,
  A/B-модули, `aaropa-calamares`, live-probe, `sshd`, `ssh-keygen`;
* `T0` serial getty в inittab, `internal-sftp` в sshd;
* >100 модулей `.ko`, включая `ax88179_178a.ko`;
* пишутся `manifest.txt` (md5/sha256) и `packages.txt`.

## Ограничения / риски

* `mknod` в контейнере `.30` заблокирован seccomp → mmdebstrap в
  `unshare`; это проверенный путь (minbase + полная сборка).
* На build VM `.162` нет `newuidmap`: `--mode=unshare` там не работает
  без `uidmap`/`fakechroot`. Собирайте в `.30` или поставьте uidmap.
* apt-репозиторий aaropa помечен `trusted=yes` (ключ не распространяется),
  но версии пакетов запинены в `config.sh`, HTTPS, sha256 из Packages
  проверяется apt; точные версии — в `build/packages.txt`.
* `install.sfs` вырос (полный набор модулей + firmware): проверять размер
  ISO/USB (4 ГБ флешка, LOSTVREPORT ~1.3 ГБ).
* Физический тест на 1155 (GT730/9500/9600) остаётся за человеком:
  QEMU BIOS/UEFI проверяет загрузку/Calamares, но не NVIDIA-драйвер.

## Provenance

* Devuan ceres: `http://deb.devuan.org/merged`, пакеты — на дату сборки;
  точные версии в `build/packages.txt`.
* Ananda-Aropa: installer recipe `da5f3295ba68a50a724d434088dfac7a4b10f6b1`,
  пакеты `aaropa-calamares=3.3.14-1`, `calamares-settings-blissos=1.1.0-24`,
  `grub-theme-blissos-white-1080p=1.2.0-5`, `busybox-aaropa=1:1.37.0-10.1`.
* los-tv overlay: `installer/overlay` (тот же, что у патчера) +
  `installer/live-rootfs/overlay`.
* Stage-1 inventory старого SFS — `vendor/` (см. `vendor/inventory.txt`,
  `vendor/MANIFEST.md5`).

## Serial-консоль и диагностический root-shell

`ttyS0` всегда доступен как обычный login (getty, 115200). Логин-программа —
`/usr/local/bin/los-tv-serial-login`: она запускает штатный `/bin/login`, а если
в cmdline явно передан `los_tv_serial_shell=1` (в GRUB: `e`, дописать в строку
`linux`), то сразу даёт root-shell без пароля. По умолчанию backdoor выключен.

## Результаты приёмки (2026-11-30)

Собрано на pve1 (локальный SSD, root): Devuan ceres + пакеты Ananda-Aropa
(pins совпали) + наше ядро/модули.

* `install.sfs`: 581 836 800 Б (554 MiB), md5 `dcccf0e0a253bf56a6233fd8d23bb54b`,
  sha256 `26cce2ba2ff356f07b9cedc17030e3be24820472dcc770922b8641ae11f51f14`,
  модулей `.ko`: 4860, пакетов: 612 (`build/packages.txt`).
* Тестовый ISO: 2 847 539 200 Б, md5 `1fba5a4cf46590340dd5a87453516a19`
  (старый known-good ISO + новый install.sfs + GRUB-пункты; собрано
  `iso-replace.sh`, без пересборки soong).
* QEMU BIOS и UEFI: GRUB-меню рисуется, видны пункты `Install` и
  `Install (nomodeset)` — `qemu/grub-bios.ppm`, `qemu/grub-uefi.ppm`.
* Calamares стартует в live (Welcome, Partitions, Summary, Install, Finish) —
  `qemu/calamares.ppm`. В QEMU без диска ожидаемо «no partitions / <24 GiB».
* §6a SSH/SFTP/SCP — PASS:
  `qemu/section6a-acceptance.log`:
  до `passwd` ssh и scp отказ (`root:!*`), после `passwd root` —
  ssh (uid=0), scp (md5 совпал), sftp (`ls -l /tmp`) работают.
* Serial root-shell проверен (`los_tv_serial_shell=1`), NetworkManager
  поднимает DHCP на e1000/AX88179.

Физический тест NVIDIA (GT730/9500/9600, 1155) остаётся за человеком:
QEMU проверяет загрузку/Calamares/SSH, но не драйвер nouveau на железе.

## Живые каталоги и ota (2026-12-02)

`chroot-setup.sh` создаёт `/android /cdrom /source /data /boot/grub /boot/efi`
— их ожидает initrd (`mount --move /mnt`/`bind ... /install/source`). Без них
Calamares падает на `ota`: «The source file `/source/system.img` does not exist».

`ota/main.py` в оверлее умеет fallback: если `source` не существует, пробует
`.efs`, `.img`, `.sfs` (на ISO сейчас `system.efs`, а конфиг исторически
указывает `system.img`).

## Метка ISO и скорость старта (2026-12-02)

`ROOT=LABEL=` в grub.cfg и метка ISO теперь совпадают (`DISK_LABEL`,
`LOS21_YYJJJ`). Раньше grub ждал `LineageOS_YYYYMMDDHH`, метки не было,
и initrd тратил ~30 с (`ROOTWAIT=30`) до перебора устройств — это и был
долгий чёрный старт.
