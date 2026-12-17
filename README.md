# LOS-TV x86 — LineageOS 23.2 для x86_64 ТВ-приставок

** AI-assisted and/or generated **

Экспериментальная сборка Android TV (LineageOS 23.2 / Android 16) для
x86_64-приставок (ориентированная на использование непосредственно на железе)
с загрузкой через GRUB, A/B-слотами, установкой с ISO и обновлениями по сети.
База — только открытые компоненты; проприетарные Widevine L3, NDK
translation и Play Store ставятся отдельным add-on’ом с recovery.

An experimental Android TV (LineageOS 23.2 / Android 16) build for x86_64
TV boxes: GRUB boot, A/B slots, Calamares ISO installer, a recovery-based
add-on for Widevine L3 / NDK translation / Play Store, and full OTA updates
over HTTPS with the LineageOS Updater.

**RC2 (2026-12-02):** собственный installer/live-rootfs, hardware profiles,
YV12-фикс видео, поддержка NVIDIA nouveau и пять протестированных платформ
(AMD Kabini/radeon, Intel Haswell, Bay Trail, Ironlake Gen5, NVIDIA GT9500/730).

## Что умеет

- **ISO-установщик** (Calamares) с собственным live-rootfs, собираемым из
  исходников (`installer/live-rootfs`), установка на внутренний диск с
  A/B-слотами (`system_a/b.img`, kernel/initrd/recovery).
- **Hardware profiles**: `amd-radeon`, `intel-valleyview`, `intel-ironlake`,
  `generic-safe`, `virtio`; auto-выбор по fingerprint, safe graphics,
  recovery/GRUB probe и `/hw` для отчётов.
- **GRUB-меню**: основной пункт, Recovery (в т.ч. «Установить проприетарные
  компоненты»), ручной выбор слота, разрешение экрана, kmsg-лог; заголовок
  отражает запрошенный режим («(to Recovery)», «(to SideLoad)»), таймаут
  сокращается до 5 секунд.
- **База**: microG GmsCore, F-Droid, Jellyfin TV, VLC.
- **SELinux Enforcing** на обоих стендах (AMD/radeon и Intel): медиа-тракт,
  Widevine L3, Wink/Jellyfin (видео+звук), Bluetooth, boot animation.
- **Play Store (TV) + microG**: проверены запуск и вход. UX-особенность:
  после входа Play Store может вернуться на экран «Войти» — перезапустите
  его; для закачки нужен `appops set com.android.vending ACTIVATE_VPN allow`.
- **Add-on из recovery**: Widevine L3 (ChromeOS hatch), NDK translation
  (google_apis), Play Store/YouTube TV из APK пользователя. Payload-архив
  для повторной установки, режим «только APK», автовосстановление после
  полного OTA (sideload и сетевая установка).
- **Плитка «Проприетарные компоненты»**: объяснение, QR-ссылки, `LINKS.txt`,
  фоновая загрузка образов (foreground-сервис, докачка, sha256), запуск
  установки, скрытие/возврат плитки.
- **Видео**: H.264/VP9/AV1 через штатные/software-декодеры; на AMD/radeon —
  `c2.ffmpeg.h264` + VA-API (H.264 до 720p), на Intel — штатный путь;
  YV12-фикс в SurfaceFlinger/RenderEngine убирает падение на NVIDIA nouveau
  (GT9500/GT9600/GT730) и повтор кадров.
- **OTA**: полный A/B OTA в неактивный слот; после установки add-on
  восстанавливает компоненты на месте в активный слот. LineageOS Updater
  работает через HTTPS-JSON, поддерживает расписание (daily/weekly/monthly),
  опциональную автоустановку и автоперезагрузку, уведомления и `RebootActivity`.
- **Звук по RTP**: нативный сендер `AudioRecord(REMOTE_SUBMIX)` → UDP/L16
  на audiohub; управление из TV Settings (switch, host/port, статистика).

## Обновления

Текущая RC2 (2026-12-02): ISO `installer64` (`1796190350`, kernel-слоты 64 МиБ),
full OTA `1796207640` (проверена установкой в `_b` на e3000n).

- ISO: <https://atv.kacnep.ru/iso/lineage-23.2-20261202-UNOFFICIAL-x86_64_tv-installer64.iso>
  (`install.sfs` md5 `2e57dc60…`; старый ISO с 20-МиБ kernel-слотом оставлен
  только для истории)
- OTA: <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1796207640.zip>
- JSON для Updater: <https://atv.kacnep.ru/x86_64_tv.json>

OTA подписана собственными `release-keys` (CN `los-tv-x86`), payload
`initrd,kernel,ramdisk-recovery,system`, сервер отдаёт `Range: bytes`.
Установка: TV Settings → Система → Обновления системы, либо
`adb reboot sideload` + `adb sideload <zip>`. Caddy отдаёт файлы
`/ota/*` с `immutable`, поэтому каждая сборка публикуется под уникальным
именем `...-<incremental>.zip`.

Security patch — `2026-11-01`. `system.img` — 6,0 ГБ (фактический образ
5 999 996 928 Б, запас ~2,26 ГБ внутри ext4). Recovery по умолчанию
permissive (`system/core/init/selinux.cpp`: `IsRecoveryMode()`), normal
boot остаётся Enforcing; installer дополнительно передаёт
`androidboot.selinux=permissive` для recovery-пунктов GRUB.

## Железо (в данный момент)

| Стенд | Железо | Роль | Сборка / профиль |
|---|---|---|---|
| `intel` | ASRock H81M-E, Intel Haswell | production | `_b` `1796023769`, `intel-generic`, security `2026-11-01` |
| `e3000n` | Gigabyte E3000N, AMD Kabini | тестовый | `_a` `1796190350` (installer64 clean install PASS); `_b` `1796207640` (OTA PASS) |
| `X751MJ` | ASUS X751MJ, Bay Trail | тестовый | `_b` `1795515244` + add-on, `intel-valleyview` |
| `S1156` | ECS H55H-M, i3-540 Ironlake | тестовый | `1795899078` + `intel-ironlake`, Enforcing |
| `1155` | Gigabyte H61M-DS2H, NVIDIA nouveau | тестовый | YV12-ISO, GT9500/GT9600/GT730, USB-ETH |

Все — x86_64, Android 16 / SDK 36, `userdebug`, release-keys, SELinux
Enforcing. `1225b` (AMD C-60) **не поддерживается**: нет SSE4.1/4.2,
`linker64` падает до Android; live probe остаётся. Проверка правок —
сначала на `e3000n`/тестовых стендах, production `intel` не ломать.

## Загрузка

GRUB (UEFI и BIOS), разделы `esp`, `cdrom` (boot + data), `system_a/b`,
`misc`, A/B. Образы слотов и initrd/recovery лежат на `cdrom`; переключение
слота — через `android.cfg` и bootctl HAL.

## Репозитории

| Что | Где |
|---|---|
| Дерево устройства | `ilya84/android_device_generic_x86_64_tv`, ветка `los-tv-x86-23.2-rc2` (`758047e`/`923810c`) |
| Initrd/установщик | `ilya84/bootable_aaropa`, ветка `los-tv-x86-23.2-rc2` (`79dcb0c`) |
| Манифест | `ilya84/lineage_bass_android`, ветка/тег `los-tv-x86-23.2-rc2` / `los-tv-x86-23.2-r2` |
| Патчи к остальным проектам | `patches/` + `scripts/apply-patches.sh`; helper-тег `los-tv-x86-23.2-r2` |
| Оверлей Calamares | `installer/` (legacy) + `installer/live-rootfs/` |

## Статус и ограничения

- Сборка **userdebug**, SELinux **Enforcing** проверен на `e3000n`
  (`installer64` `1796190350` clean install — **PASS 2026-12-02**, OTA в `_b` — PASS),
  `intel` H81M, S1156 и 1155; текущие сборки — release-keys, security `2026-11-01`.
- Шифрование данных не настроено. Recovery работает permissive
  (исключение только для recovery; normal boot — Enforcing).
- `system.img` — 6,0 ГБ (файл 5 999 996 928 Б; внутри ext4 свободно
  ~2,1 GiB для содержимого; file-vs-slot ~3 КиБ по конструкции).
- Требуется x86_64 с SSE4.1/4.2 (Haswell/Bay Trail/Ironlake и новее);
  SSE2-эксперимент для C-60 провалил ISA-аудит (prebuilt libc++/linker64).
- После OTA возможен рассинхрон WMS↔InputDispatcher (ANR «no focused
  window» на первом key); в текущих сборках есть workaround через
  `display-fixups.sh` (`wm size ±1`), полноценный фикс в WMS — в работе.
- Long-running YouTube TV на ARM-трансляторе исчерпывает 4-МиБ code pool
  за ~28–55 ч; обход — периодический restart приложения.
- Delta OTA для устройств с add-on не поддерживается (add-on меняет
  `/system`, source hash не совпадает); публикуется full OTA.
- Play Store, YouTube TV, образы ChromeOS/google_apis **не публикуются**:
  их скачивает пользователь (ссылки в приложении/`LINKS.txt`).
- Два ТВ разведены портами RTP (5004/5006); каждый сендер имеет один SSRC.

## Лицензии

Код — Apache-2.0/иные лицензии соответствующих проектов AOSP/LineageOS.
Дерево устройства наследует BlissOS/aaropa (атрибуция сохранена). ZXing
core — Apache-2.0. Сторонние APK (F-Droid, microG, Jellyfin, VLC) не входят
в git; см. `prebuilt/README.md`.

## Быстрый старт

См. [BUILD.md](BUILD.md) и [CHANGELOG.md](CHANGELOG.md).

## Release 2 (2026-12-17)

ISO `20261217` и OTA `1797504296` опубликованы: звук по аналогу/HDMI,
приоритеты USB→аналог→HDMI, timezone-фикс, обновлённый recovery.
Подробности — [RELEASE-R2.md](RELEASE-R2.md).

## Release 1 (2026-12-13)

ISO `20261213` и OTA `1797122843` опубликованы. Подробности — [RELEASE-R1.md](RELEASE-R1.md).
