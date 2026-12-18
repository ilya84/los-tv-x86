# Release 3 — 2026-12-18

Публикация выполнена по явному PUBLISH.

## Артефакты

- ISO `lineage-23.2-20261218-UNOFFICIAL-x86_64_tv.iso` — 2 854 164 480 Б,
  sha256 `6a7f581ea93fc29084162f5bec2477602716469e2a9947429d2517ea32826fb2`
  — <https://atv.kacnep.ru/iso/lineage-23.2-20261218-UNOFFICIAL-x86_64_tv.iso>
- OTA `lineage_x86_64_tv-ota-full-1797592519.zip` — 1 765 692 307 Б,
  sha256 `38698472b099a290bd3f8649ece5b93d0023c3ac34527e41006f95e053ab4c18`
  — <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1797592519.zip>
- JSON: <https://atv.kacnep.ru/x86_64_tv.json> (`datetime=1797592519`),
  backup `.bak-20261218`; HTTP 200, Range 206 проверены.
- Release 2 (`20261217`/`1797504296`) оставлен на сервере как fallback.
  Старые Release 1 и архивные OTA/ISO удалены для освобождения места.

## Что исправлено

- WMS/InputDispatcher: принудительный refresh input windows после
  `Transition.finishTransition`; первый key после boot/OTA без ANR.
- `hal_audio_default`: permissive удалён; HDMI/primary HAL и init читают
  `vendor.audio.*`; SELinux Enforcing.
- HDMI: `los-tv-hdmi-props` — постоянный root-сервис, ждёт ELD, выбирает
  PCM через `ls -d`, самовосстанавливает `vendor.audio.hdmi.*`.
- Аналог: jack-скрипт читает только строку `: values=...` (раньше принимал
  `access=...,values=1` за `on`), вызывается как постоянный сервис.
- OTA с addon: Updater `AddonRebootHelper` + `los-tv-ota-addon` ставят
  `addon-pending` до ребута; GRUB autoinstaller ставит addon в новый слот.
  Host-CLI `scripts/ota-update` — единая входная точка URL (OTA/JSON).
- Host-CLI проверена на intel/e3000n/1155; Updater-приложение — на 1155
  (1797584629 -> 1797592519, одна перезагрузка, addon=1).
- AMD DMUB/PSR: review; патчи 6.18 не применимы, отложено до 7.x.
- Recovery/модули/ядра не менялись относительно Release 2.

## Проверка

| Проверка | Результат |
|---|---|
| 1155 HDMI | PASS: звук, hotplug наушники/HDMI |
| 1155 аналог (Line Out) | PASS: hotplug, TV↔наушники |
| 1155 Updater OTA | PASS: public JSON, одна перезагрузка, build 1797592519, addon=1 |
| WMS focus (intel/e3000n/1155) | PASS; `display-fixups` workaround не срабатывает |
| hal_audio Enforcing | PASS; `hal_audio_default` AVC нет |
| intel RTP | state ON, 200 pps/1601 kbps; RTP-only |
| e3000n | build 1797584629, addon/YouTube, WMS; аналог подтверждён ранее |
| Clean install ISO 20261218 | не проверялась |
| USB DAC | не проверялось (отложено) |

## GitHub

- device `los-tv-x86-23.2-r5` @ `0337cc4`
- helper `main` + tag `los-tv-x86-23.2-r5`

## Примечание

Старые артефакты Release 1 удалены с `/srv/ota`; Release 2 сохранён для
отката. На 1155 после Updater OTA установлена `1797592519`; intel/e3000n
остаются на `1797584629` до следующего OTA.
