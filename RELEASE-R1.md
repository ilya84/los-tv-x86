# LOS-TV x86 23.2 — Release 1 (2026-12-13)

Android TV (LineageOS 23.2 / Android 16) для x86_64, A/B GRUB, ISO/OTA.

## Артефакты

- ISO `lineage-23.2-20261213-UNOFFICIAL-x86_64_tv.iso`
  - 2 853 992 448 Б
  - sha256 `30a220b2af3a04898d6c34cc7f56b64a78e574e8527562d5b8206826c2a2f6e2`
  - <https://atv.kacnep.ru/iso/lineage-23.2-20261213-UNOFFICIAL-x86_64_tv.iso>
- OTA `lineage_x86_64_tv-ota-full-1797137757.zip`
  - 1 765 656 661 Б
  - sha256 `0798ada055884fedbfe3b2ef34e816024fcb55ba2dbf9dbae37dec704c3df6ba`
  - post-timestamp `1797137757`
  - <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1797137757.zip>
- JSON: <https://atv.kacnep.ru/x86_64_tv.json>

## Что нового

- LineageOS 23.2 upstream, security patch `2026-12-01`, Android 16.
- Setup wizard: подсказка клавиатуры, BLE-пульты, auto-pair только input-класс;
  исправлен порядок `createBond`/подтверждения BLE-пульта.
- Двухпанельный `TvSettingsTwoPanel`.
- HDMI: ELD codec→PCM, автоматическое включение IEC958 при загрузке.
- GeoIP-fallback часового пояса работает и **с add-on** (в базе нет
  TimeZoneProviderService); ручной выбор не перетирается.
- Kernel 6.18.67; recovery/initrd-модули 6.18.67.
- Codec policy: `c2.ffmpeg.vp9`/HEVC, без падающего `c2.android.vp9`.

## Source tags

- device: `ilya84/android_device_generic_x86_64_tv` tag/branch `los-tv-x86-23.2-r3`
  @ `edc35be`
- aaropa: `ilya84/bootable_aaropa` tag/branch `los-tv-x86-23.2-r3`
- manifest: `ilya84/lineage_bass_android` tag/branch `los-tv-x86-23.2-r3`
- helper: `ilya84/los-tv-x86` main + tag `los-tv-x86-23.2-r3`

Публикация: ISO/OTA/JSON на atv.kacnep.ru; release1.
