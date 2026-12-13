# LOS-TV x86 23.2 — Release 1 (2026-12-13)

Android TV (LineageOS 23.2 / Android 16) для x86_64, A/B GRUB, ISO/OTA.

## Артефакты

- ISO `lineage-23.2-20261213-UNOFFICIAL-x86_64_tv.iso`
  - 2 853 992 448 Б
  - sha256 `eb85e139370970c59674e1ab2ca43ed3d64bbdd32f76c2535f5b814ca4f2d99a`
  - md5 `f8fb6aa51301989c146721547f9492aa`
- OTA `lineage_x86_64_tv-ota-full-1797122843.zip`
  - sha256 `90517845b493d4c095c6fe81e743f22ff4d733e2545ae03ce6841904aa33265d`
  - post-timestamp `1797122843`
- JSON: <https://atv.kacnep.ru/x86_64_tv.json>
- ISO: <https://atv.kacnep.ru/iso/lineage-23.2-20261213-UNOFFICIAL-x86_64_tv.iso>
- OTA: <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1797122843.zip>

## Что нового

- LineageOS 23.2 upstream, security patch `2026-12-01`, Android 16.
- Setup wizard: подсказка клавиатуры, BLE-пульты, auto-pair только input-класс;
  исправлен порядок `createBond`/подтверждения BLE-пульта.
- Двухпанельный `TvSettingsTwoPanel`.
- HDMI: ELD codec→PCM, автоматическое включение IEC958 при загрузке.
- Без add-on: GeoIP-fallback часового пояса (ipinfo.io → cmd alarm).
- Kernel 6.18.67; recovery/initrd-модули 6.18.67.
- Codec policy: `c2.ffmpeg.vp9`/HEVC, без падающего `c2.android.vp9`.

## Source tags

- device: `ilya84/android_device_generic_x86_64_tv` tag/branch `los-tv-x86-23.2-r3`
- aaropa: `ilya84/bootable_aaropa` tag/branch `los-tv-x86-23.2-r3`
- manifest: `ilya84/lineage_bass_android` tag/branch `los-tv-x86-23.2-r3`
- helper: `ilya84/los-tv-x86` main + tag `los-tv-x86-23.2-r3`

Публикация: ISO/OTA/JSON на atv.kacnep.ru; release1.
