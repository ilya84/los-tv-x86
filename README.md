# LOS-TV x86 — LineageOS 23.2 для x86_64 ТВ-приставок

** AI-assisted and/or generated **

Экспериментальная сборка Android TV (LineageOS 23.2 / Android 16) для
x86_64-приставок: GRUB, A/B-слоты, установка с ISO, обновления по сети,
аппаратное видео и звук. База — открытые компоненты; Widevine L3, NDK
translation, Play Store и YouTube TV ставятся отдельным add-on’ом.

Android TV 16 build for x86_64 boxes with GRUB, A/B slots, an ISO installer,
full OTA updates, hardware video and analog/HDMI/RTP audio. The proprietary
add-on (Widevine, NDK translation, Play Store/YouTube) is installed separately.

**Release 3 (2026-12-18):** WMS/InputDispatcher focus, Enforcing hal_audio без
permissive, самовосстанавливающиеся HDMI ELD-свойства и jack-детект, OTA с
addon за одну перезагрузку (Updater и `ota-update`), исправления HDMI/аналога
на 1155. Release 2 — 2026-12-17, Release 1 — 2026-12-13.

## Что умеет

- **ISO-установщик** (Calamares) с собственным live-rootfs; установка на
  внутренний диск с A/B-слотами (`system_a/b.img`, kernel/initrd/recovery).
- **Hardware profiles**: `amd-radeon`, `intel-valleyview`, `intel-ironlake`,
  `intel-generic`, `nvidia-nouveau`, `generic-safe`, `virtio`; auto-выбор,
  safe graphics, recovery/GRUB probe и `/hw`.
- **GRUB-меню**: обычная загрузка, Recovery, ручной выбор слота, разрешение
  экрана, kmsg-лог; Recovery-пункты используют `ramdisk-recovery.img`.
- **База**: microG GmsCore, F-Droid, Jellyfin TV, VLC.
- **SELinux Enforcing** на проверенных стендах (intel, e3000n, 1155):
  медиа-тракт, Widevine L3, Bluetooth, boot animation.
- **Play Store (TV) + microG**; Play Store и YouTube TV — отдельные APK,
  они лежат в `/sdcard/los-tv-proprietary` и ставятся вручную/через addon-app.
  Payload-архив `los-tv-proprietary.tar.gz` содержит системные компоненты
  (Widevine/NDK); без него addon-автоустановка не запускается.
- **Add-on**: Widevine L3, NDK translation, Play Store/YouTube TV из APK
  пользователя; восстановление после OTA через recovery/автоустановщик.
- **Видео**: H.264/VP9/AV1 через штатные/software-декодеры; на AMD/radeon —
  `c2.ffmpeg`/VA-API, на Intel — штатный путь; YV12-фикс для NVIDIA nouveau.
- **Звук**: аналоговые гнёзда PCH (Line Out/Headphones) с hotplug; HDMI
  (dGPU/PCH); приоритет USB → аналог → HDMI → BT → speaker.
  RTP-сендер (`AudioRecord(REMOTE_SUBMIX)`) → UDP/L16 на audiohub.
  На intel в эксплуатации используется **RTP-only**; одновременный
  physical + RTP пока не реализован.
- **Часовой пояс**: GeoIP-fallback только для GMT/UTC/пустого пояса;
  уже выбранный валидный пояс не перетирается.
- **OTA**: полный A/B OTA, release-keys, LineageOS Updater по HTTPS-JSON
  (расписание, уведомления, `RebootActivity`); payload
  `initrd,kernel,ramdisk-recovery,system`.

## Обновления

Release 3 (2026-12-18):

- ISO: <https://atv.kacnep.ru/iso/lineage-23.2-20261218-UNOFFICIAL-x86_64_tv.iso>
  — 2 854 164 480 Б, sha256
  `6a7f581ea93fc29084162f5bec2477602716469e2a9947429d2517ea32826fb2`
- OTA: <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1797592519.zip>
  — 1 765 692 307 Б, sha256
  `38698472b099a290bd3f8649ece5b93d0023c3ac34527e41006f95e053ab4c18`
- JSON для Updater: <https://atv.kacnep.ru/x86_64_tv.json>,
  `datetime=1797592519`

Release 2 (2026-12-17) остаётся на сервере как fallback: ISO `20261217`,
OTA `1797504296`.

Security patch — `2026-12-01`; `system.img` — 6,0 ГБ (5 999 996 928 Б).
Recovery-слоты (`recovery_a/b`) — это **padded `ramdisk-recovery.img`**, а не
полный `recovery.img`; нормальная загрузка остаётся Enforcing, recovery —
permissive. Установка: TV Settings → Система → Обновления системы, либо
`adb reboot sideload` + `adb sideload <zip>`.

## Железо (актуальная приёмка)

| Стенд | Железо | Роль | Состояние |
|---|---|---|---|
| `intel` | ASRock H81M-E, Haswell | тестовый, постоянная эксплуатация | `_b` build `1797584629`, `intel-generic`, PCH; RTP-only state ON (`200pps 1601kbps`), WMS PASS, timezone PASS |
| `e3000n` | Gigabyte E3000N, AMD Kabini | тестовый | `_b` build `1797584629`, addon/Play/YouTube; WMS PASS; физический Line Out/наушники PASS (ранее), timezone PASS |
| `1155` | Gigabyte H61M-DS2H, NVIDIA nouveau | тестовый | `_b` build `1797592519` (Updater OTA, одна перезагрузка); HDMI + аналог/hotplug PASS; addon/YouTube/Play Store |
| `X751MJ` | ASUS X751MJ, Bay Trail | тестовый | в приёмку Release 2 не входил; последняя проверка — до audio |
| `S1156` | ECS H55H-M, i3-540 Ironlake | тестовый | в приёмку Release 2 не входил; последняя проверка — до audio |

Все — x86_64, Android 16 / SDK 36, `userdebug`, release-keys, SELinux
Enforcing. `1225b` (AMD C-60) не поддерживается: нет SSE4.1/4.2. Проверки
сначала на тестовых стендах; intel — с разрешения пользователя.

## Загрузка

GRUB (UEFI и BIOS), разделы `esp`, `cdrom` (boot + data), `system_a/b`,
`misc`, A/B. Образы слотов, initrd и `recovery_a/b` лежат на `cdrom`;
переключение слота — через `android.cfg` и bootctl HAL.

## Репозитории

| Что | Где |
|---|---|
| Дерево устройства | `ilya84/android_device_generic_x86_64_tv`, ветка/тег `los-tv-x86-23.2-r5` |
| Initrd/установщик | `ilya84/bootable_aaropa`, ветка/тег `los-tv-x86-23.2-r3` |
| Манифест | `ilya84/lineage_bass_android`, ветка/тег `los-tv-x86-23.2-r3` |
| Helper/доки | `ilya84/los-tv-x86`, `main`, тег `los-tv-x86-23.2-r5` |
| Оверлей Calamares | `installer/` (legacy) + `installer/live-rootfs/` |

## Статус и ограничения

- Release 3 проверен на intel/e3000n/1155. HDMI + аналог/hotplug подтверждены
  на 1155; WMS focus и `hal_audio_default` Enforcing проверены на всех трёх.
  **USB-аудио** (DAC) пока не проверялось — тест отложен пользователем.
- **RTP + physical одновременно** не реализованы; на intel RTP-only.
- **Addon**: payload-архив нужен для системных компонентов; Play Store и
  YouTube TV — отдельные APK. Установка через recovery добавляет системные
  библиотеки, но не APK: их нужно положить в `/sdcard/los-tv-proprietary`.
- **OTA с addon**: Updater и host-CLI `ota-update <URL>` ставят addon до
  первого ребута (маркер `addon-pending`), один пользовательский ребут.
  Проверено на 1155 через Updater 2026-12-18.
- Recovery-слоты — `ramdisk-recovery.img`, не `recovery.img`; путать нельзя
  (kernel panic).
- Перед ручными манипуляциями проверять `df -h /data`: переполнение `/data`
  ломает загрузку и addon-автоустановку.
- WMS↔InputDispatcher: фикс в `Transition.finishTransition`;
  `display-fixups` workaround больше не срабатывает на проверенных стендах.
- Long-running YouTube TV на ARM-трансляторе исчерпывает 4-МиБ code pool
  за ~28–55 ч; обход — периодический restart.
- Delta OTA для addon-систем не поддерживается (addon меняет `/system`);
  публикуется full OTA.
- Play Store/YouTube/ChromeOS/google_apis APK **не публикуются**: их
  пользователь кладёт сам (ссылки в приложении/`LINKS.txt`).
- Чистая установка ISO `20261218` не проверялась; инсталлер и слоты не
  менялись с Release 2. AMD DMUB/PSR review — отложено до 7.x.

## Release 3 (2026-12-18)

ISO `20261218` и OTA `1797592519` опубликованы. Подробности —
[RELEASE-R3.md](RELEASE-R3.md).

## Release 2 (2026-12-17)

ISO `20261217` и OTA `1797504296` опубликованы. Подробности —
[RELEASE-R2.md](RELEASE-R2.md).

## Release 1 (2026-12-13)

ISO `20261213` и OTA `1797137757` опубликованы. Подробности —
[RELEASE-R1.md](RELEASE-R1.md).
