# LOS-TV x86 23.2 RC2 — 2026-12-02

> Статус: **RC2 опубликована** (код/ISO/OTA); OTA `1796207640` проверена
> установкой в `_b` на e3000n (Enforcing, `amd-radeon`, `/hw`).
> Production `intel` не перепрошивался; `_a` на нём — старый fallback.

## Версия

| Параметр | Значение |
|---|---|
| Продукт | LineageOS 23.2 / Android 16, `lineage_x86_64_tv` |
| Build ID (ISO) | `1796190350` |
| OTA build | `1796207640` |
| Build date | 2026-12-02 |
| Вариант | `userdebug`, release-keys, SELinux Enforcing |
| Security patch | `2026-11-01` |
| Installer | собственный live-rootfs (`installer/live-rootfs`), `install.sfs` md5 `2e57dc60…`, kernel-слот 64 МиБ |
| Snapshot | `@los-23-tv-rc2` (283) |
| Helper | tag `los-tv-x86-23.2-r2` |
| Device tree | branch/tag `los-tv-x86-23.2-rc2` (`923810c`) |
| Aaropa | branch/tag `los-tv-x86-23.2-rc2` (`79dcb0c`) |
| Manifest | `ilya84/lineage_bass_android`, branch/tag `los-tv-x86-23.2-rc2` / `los-tv-x86-23.2-r2` |

## Артефакты

- ISO: `lineage-23.2-20261202-UNOFFICIAL-x86_64_tv-installer64.iso`,
  `2 620 456 960` Б, md5 `a7e3af643b80f527e409e0c903f78a61`, sha256
  `6b51ebc41f4e4f0a208c1e86358ac0a5d18ea8fd4d92c981f92b63a387cae902`.
  URL: <https://atv.kacnep.ru/iso/lineage-23.2-20261202-UNOFFICIAL-x86_64_tv-installer64.iso>.
  `install.sfs` md5 `2e57dc6071343911a5dc9487ece0f86e`; kernel-слоты
  64 МиБ (source fix `c11e68a`).
- `system.efs`: sha256 `352f6ee9d275e8b38027c2d90ce0d70a6e94f19b1f5a67dde0dc413caa2b8862`.
- `install.sfs`: 581 885 952 Б, md5 `2e57dc6071343911a5dc9487ece0f86e`.
- OTA: `lineage_x86_64_tv-ota-full-1796207640.zip`, 1 527 380 697 Б,
  sha256 `c9937a4fd9e03c0eebc8a89eeafe61fa5e8344a686662bbd4580bc0784d1c60d`;
  <https://atv.kacnep.ru/ota/lineage_x86_64_tv-ota-full-1796207640.zip>;
  JSON Updater обновлён.

## Железо (проверено)

| Стенд | Железо | Статус |
|---|---|---|
| `e3000n` | Gigabyte E3000N, AMD Kabini | own-installer `1796114381` clean install PASS; RC2 `1796190350` — установка pending |
| `intel` | ASRock H81M-E, Haswell | `_b` `1796023769`, `intel-generic`, security `2026-11-01`, YV12 |
| `S1156` | ECS H55H-M, i3-540 Ironlake | Enforcing, `intel-ironlake` auto PASS; видео Cobalt чёрное (EGL) |
| `1155` | Gigabyte H61M-DS2H, NVIDIA nouveau | H.264/VP9/AV1 PASS после YV12; GT9500/GT9600/GT730 |
| `X751MJ` | ASUS X751MJ, Bay Trail | `_b` `1795515244` + add-on; YV12-регрессия pending |
| `1225b` | AMD C-60 | **не поддерживается**: SSE2-эксперимент FAIL (libc++/linker64) |

## Что нового

- Собственный installer/live-rootfs, `ota` с `.efs`, метка ISO = `ROOT=LABEL`.
- `intel-ironlake` + capability `gpu.intel.ironlake`; HWC→allocator policy.
- YV12→RGBA (libyuv) + сброс texture-cache — NVIDIA nouveau и Intel.
- Widevine `drm-V1` в add-on; RTL8821AE D3cold reset + wifi-service.
- Заголовок «Rebooting to recovery»; qcom-firmware −221 MiB.
- Security patch `2026-11-01`.

## Известные ограничения

- `1225b`/C-60: SSE4.1/4.2 нет, `linker64` падает; live probe only.
- S1156: YouTube/Cobalt чёрный (EGL), Widevine V1 только overlay.
- 1155: live-installer виснет после GRUB; нужен `nomodeset`/логи.
- X751MJ/1155/S1156 — не постоянные стенды, включаются по окну.
- WMS↔InputDispatcher после OTA: workaround `wm size ±1`; первый boot после OTA проверять.
- Delta OTA для add-on не поддерживается — только full.
- На старых установках, сделанных ISO с 20-МиБ kernel-слотом, OTA
  может упасть `ENOSPC`; новый `installer64` создаёт 64-МиБ слоты.
