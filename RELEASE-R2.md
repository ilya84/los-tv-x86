# Release 2 — 2026-12-17 (audio / line-out)

## Артефакты

- ISO `lineage-23.2-20261217-UNOFFICIAL-x86_64_tv.iso` (2 854 119 424 Б),
  sha256 `f709d4a0f234dd0928db35a020eddd0f61faddcb853aa6290c124707666c121d`
  — <https://atv.kacnep.ru/iso/lineage-23.2-20261217-UNOFFICIAL-x86_64_tv.iso>
- OTA `lineage_x86_64_tv-ota-full-1797504296.zip` (1 765 701 807 Б),
  sha256 `d1e40fba06fbdad20e8299d6f990ba914d224106be4990075fd94aa937d91302`
  — <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1797504296.zip>
- JSON: <https://atv.kacnep.ru/x86_64_tv.json> (`datetime=1797504296`),
  backup `.bak-20261217`; HTTP 200, Range 206 проверены.

## Что исправлено

- Аналоговый Line Out/Headphone на PCH: jack-детект, helper-app,
  USB > analog > HDMI > BT, устранён конфликт `AUDIO_DEVICE_OUT_LINE`
  с HDMI-портом, h2w line-out → Wired Headphones.
- Primary HAL читает `mixer_paths.xml`; Master Volume/Switch поднимаются.
- HDA rebind пропускается, если карты уже есть (sysfs guard), PCH/ALC887
  больше не теряется.
- Timezone fallback не трогает валидный пояс.
- Recovery image с актуальными модулями ядра; прошит на стенды.
- Add-on auto-restore: payload должен быть на `/mnt/cdrom`/`/data`.

## Приёмка

- 1155: физический Line Out → wired headphone, звук и hotplug (ТВ/наушники)
  PASS; Enforcing; addon/YouTube/Play Store восстановлены; `/data`-переполнение
  тестовыми образами (91 ГБ) было причиной bootloop — очищено.
- intel: RTP-only 200 pps / 1600 kbps / rms=20 / err=0, звук PASS; timezone
  Asia/Vladivostok PASS; recovery обновлён.
- e3000n: timezone PASS, HDMI connected; recovery обновлён; addon установлен,
  Play/YouTube стоят; физический Line Out/наушники — PASS (подтверждено 2026-12-18).
- USB-аудио — не проверялось (DAC позже). RTP+physical одновременно —
  не реализовано; intel остаётся RTP-only.
