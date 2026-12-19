# Release 4 — 2026-12-19

Опубликовано по явному PUBLISH (2026-12-19). Release 3 оставлен fallback.

## Артефакты

- ISO: `lineage-23.2-20261219-UNOFFICIAL-x86_64_tv.iso`
  - 2 854 164 480 Б
  - sha256 `338f59dfcf24ba62d071c574afa0ec888fb35e0657e03cb1a1b9f2c712a66aae`
  - <https://atv.kacnep.ru/iso/lineage-23.2-20261219-UNOFFICIAL-x86_64_tv.iso>
  - build в образе: `1797639748`
- OTA: `lineage_x86_64_tv-ota-full-1797656474.zip`
  - 1 765 709 406 Б
  - sha256 `4a2991cebba9aa4ff18936a5d23fa7a9d3fa70a6e4aa4f9a014d2bba7bf562b9`
  - <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1797656474.zip>
  - post-build-incremental / post-timestamp: `1797656474`
- JSON: <https://atv.kacnep.ru/x86_64_tv.json> (`datetime=1797656474`), sha256
  `4f96847cf72e47d6bad4e3c61e44c33ae9bc7d1479b1af02df8a5af5b71a008c`.
- Публичные URL: HTTP 200, Range 206; sha256 на сервере совпадают.

**Важно:** OTA-сборка перегенерировала incremental (`1797656474`); ISO
собран до неё с `1797639748` из того же чистого исходного дерева. Updater
(X751) использует OTA `1797656474`; перед будущей публикацией желателен
согласованный rebuild ISO, чтобы build в ISO/OTA совпадал.

## Основное

- **RTP + физический вывод одновременно**: media apps остаются на remote
  submix (RTP-захват не меняется), `audio-rtp-sender` играет захваченный PCM
  локально (usage MEDIA, stream MUSIC, маркер `AUDIO_FLAG_HW_HOTWORD`,
  отдельный поток, media-громкость, локальный gain +6 dB). `Engine` исключает
  remote для локального трека; `AudioPolicyManager` не выбирает duplicate и
  маршрутизирует output по атрибутам локального клиента; `ProductStrategyMap`
  даёт media-volume-group. Hotplug-скрипты перезапускают sender.
- **X751MJ WiFi BCM4313 D3cold**: kernel DMI quirk `de9fa36b9a2b`; kernel
  `6.18.67-zenith+ #5`; association `kacnep_wifi` `.101` при Ethernet off.
- Временные `RTPDBG`-логи удалены; коммиты device/av см. в
  `tasks/2026-12-19-rtp-physical.md` и `data/2026-12-19-rtp-physical/SUMMARY.md`.

## Приёмка

- **intel**: RTP+наушники PASS; hotplug PASS; громкость с пульта меняет и RTP,
  и наушники; локальный трек на `WIRED_HEADPHONE`; +6 dB установлен.
- **1155**: RTP+HDMI PASS (HDMI-эталон); локальный трек на `HDMI`; задержка
  локального HDMI 5–15 мс (несущественно).
- **e3000n**: RTP PASS; локальный трек на HDMI active, но HDMI-звук не слышен —
  отдельный открытый нюанс (HDMI-эталон 1155).
- Тестовые стенды — точечные патчи поверх release3/`1797639748`, не финальный
  полный образ. Clean install ISO 20261219 не проверялся.
- **X751MJ**: Release 4 OTA `1797656474` доступна через публичный JSON для
  ручного обновления через Updater; WiFi D3cold fix включён в kernel #5.

## Сервер

- Release 3 (`20261218`/`1797592519`) и Release 2 оставлены как fallback;
  старые OTA/ISO не удалялись.
- JSON backup: `/srv/ota/x86_64_tv.json.bak-20261219`.
- Сервер: `/srv/ota/ota/lineage_x86_64_tv-ota-full-1797656474.zip`,
  `/srv/ota/iso/lineage-23.2-20261219-UNOFFICIAL-x86_64_tv.iso`;
  hashes на сервере совпали с локальными.

## GitHub

- device: тег `los-tv-x86-23.2-r6` @ `442de6a` — **опубликован**
  (push через `git@github.com:ilya84/android_device_generic_x86_64_tv.git`,
  SSH-ключ build VM).
- helper: `RELEASE-R4.md`, `README.md`, `CHANGELOG.md` обновлены; тег
  `los-tv-x86-23.2-r6` — **опубликован** в `ilya84/los-tv-x86`.
- manifest: без изменений (RTP-изменения в frameworks/av/device, не в manifest).
- frameworks/av изменения в публичный GitHub не выкладывались.
