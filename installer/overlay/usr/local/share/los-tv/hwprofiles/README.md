# hwprobe / hwdetect / hwprofile — прототипы hardware profiles

> Статус: **spike S1–S6 PASS; G5a–G5c PASS; external JSON CLI и
> recovery import PASS; pack v1 и `/hw` PASS; S1 safe graphics PASS
> на e3000n/X751MJ (2026-11-24, build `1795515244`); S2 probe PASS
> (e3000n/X751MJ direct+recovery).**
> G5a: профили/инструменты в ISO.
> G5b: `hwprobe-boot` fast path, `hwprofile-boot early/runtime`,
> allowlist actions (`setprop`/`start`/`stop`/`modprobe`), boot-guard
> в init, ручной GRUB-выбор — PASS.
> G5c: profile `backend` (`GRALLOC/HWC/HWC_HIDL/HWACCEL`) применяется
> в `init.sh` до `init_hal_gralloc`; manual/override — сразу, auto —
> из кэша с проверкой fingerprint.
> Roadmap 2: external JSON install/select/rollback/remove/auto PASS на
> X751MJ; recovery/GRUB import PASS; cache fix `120cfc9`.
> Pack v1: `hwpack.sh` verify/install/list/mount/unmount/remove,
> read-only `/mnt/hwpack/<id>`, early `mount-pack`, recovery
> `pack-install*`; storage `/hw/packs` (bind `/mnt/cdrom/hw`), profiles/
> state в `/metadata`. **Активация** содержимого пакета — следующий
> slice, см. `docs/plan-hardware-coverage.md`.
> Схемы — черновики `schema/hwreport.schema.json` и
> `schema/hwprofile.schema.json`.
> Sample-отчёты — `data/2026-11-20-hwprofiles/`.
> Отчёты шагов — `data/2026-11-20-hwprobe-report.md` (S1),
> `data/2026-11-20-hwdetect-report.md` (S2+S3),
> `data/2026-11-20-hwprofiles-s4-report.md` (S4),
> `data/2026-11-21-hwprofiles-s5-report.md` (S5),
> `data/2026-11-20-hwprofiles-spike-report.md` (S6),
> `data/2026-11-23-hwprofiles-g5c-report.md` и
> `data/2026-11-24-hw-volume/`.
>
> S4: actions имеют фазу `early`/`runtime`, внешние профили не выбираются
> автоматически, в отчёт добавлен kernel ABI, есть boot-guard CLI/state.
> S5: `hwprobe` проверен без Android (installer live-root), добавлены
> ACPI devices/tables, `modules.alias`→module, firmware inventory и
> early firmware lines. На реальном 1225b (AMD C-60) подтверждено
> отсутствие SSE4.2 и автоматический выбор `amd-c60-compat`; первый
> boot Android падает в `bootstrap/linker64` (`roundss`, SSE4.1) —
> нужен baseline rebuild/variant.
> S6: решение — **JSON-only MVP**; X751MJ (Bay Trail) требует
> `intel-valleyview`; `intel-generic` с `minigbm`/`drm_minigbm` для
> него неверен. QEMU/1225b не выдаются за hardware PASS.
> G5a–G5c: профили/инструменты упакованы в `/system/etc/hwprofiles`,
> actions выполняются по allowlist, backend выбирается до
> `init_hal_gralloc`. QEMU/1225b по-прежнему не hardware PASS.

`hwprobe.sh` собирает переносимый (POSIX `sh`) отчёт о железе на Android
(toybox) и обычном Linux. По умолчанию отчёт **sanitized**: серийники,
UUID, MAC-адреса и IPv4-адреса вырезаются или хешируются. Никаких данных
из `/data` и пользовательских файлов скрипт не читает.

## 1. Запуск

### Android (устройство уже загружено)

```sh
adb push work/hwprofiles/hwprobe.sh /data/local/tmp/
adb shell 'su 0 sh /data/local/tmp/hwprobe.sh --out /data/local/tmp'
# получить архив (он принадлежит root, поэтому обычный adb pull не сработает):
adb exec-out su 0 cat /data/local/tmp/hwreport-YYYYMMDD-HHMMSS.tar.gz \
  > hwreport-YYYYMMDD-HHMMSS.tar.gz
```

Если `su`/`adb root` недоступны, запустите без root:

```sh
adb shell 'sh /data/local/tmp/hwprobe.sh --out /data/local/tmp'
```

Часть полей будет `unavailable` (DMI serial, dmesg, некоторые `/sys`-файлы,
`dumpsys`/`logcat` под shell uid). Это нормально; отчёт всё равно валиден.

### Linux / recovery / live-среда

```sh
sh hwprobe.sh --out /tmp
# или явно:
sh hwprobe.sh --out /tmp --tar
```

В recovery/live-среде скрипт запускается как root и собирает то, что есть
в этой среде; Android-раздел (`android.txt`, `getprop`, `dumpsys`) будет
отсутствовать или помечен `unavailable`.

### Опции

| Опция | Значение |
|---|---|
| `--out DIR` | куда положить `hwreport-YYYYMMDD-HHMMSS/` и `.tar.gz` |
| `--full` | сырые hardware-идентификаторы (DMI/USB/disk serials, raw EDID); только для maintainer’а |
| `--no-serial` | вырезать серийники даже с `--full` |
| `--tar` | явно запросить архив (архив и так создаётся по умолчанию) |
| `--minimal` | boot-time probe без dmesg/logcat/ACPI/firmware/USB/storage/Android; для диагностики |
| `-h`, `--help` | справка |

> Для early boot используется отдельный `hwprobe-boot.sh` (только
> manifest.json/hw.json); `hwdetect --live --minimal` вызывает его
> автоматически.

`base` в `manifest.json` по умолчанию `23.2-rc2`; переопределяется
переменной окружения `HWPROBE_BASE` (например, `HWPROBE_BASE=23.2-rc3`).

## 2. Что внутри

```text
hwreport-YYYYMMDD-HHMMSS/
├── manifest.json      schema, tool, created, base, host, fingerprint,
│                      capabilities, privacy, serial_policy, build
├── hw.json            машиночитаемые CPU/GPU/audio/DMI/display/PCI/USB/
│                      storage/network/modules/firmware/missing
├── dmi.txt            DMI/SMBIOS (серийники/UUID → redacted)
├── pci.txt            sysfs-таблица + lspci -nnvv (sanitized)
├── usb.txt            lsusb + sysfs (без serial в sanitized)
├── cpu.txt            /proc/cpuinfo + lscpu (если есть)
├── cmdline.txt        /proc/cmdline (UUID/IP → redacted)
├── drm.txt            DRM cards/connectors/modes; EDID только в --full
├── audio.txt          /proc/asound, aplay -l, /sys/class/sound
├── storage.txt        partitions, lsblk/blkid/df, /sys/block
├── boot.txt           cmdline, uname, /boot/grub/*, efibootmgr
├── dmesg.txt          последние 4000 строк kernel log (sanitized)
├── firmware.txt       строки dmesg про firmware + сводка inventory
├── firmware_files.txt inventory /vendor/firmware, /lib/firmware и др.
│                      (относительные имена + размеры; без содержимого)
├── acpi.txt           ACPI tables (только header) + ACPI-устройства
├── acpi_hids.txt      уникальные ACPI HID/CID (до 200)
├── modalias.txt       device modalias -> module по modules.alias
├── modules.txt        /proc/modules и lsmod
├── module_params.txt  безопасные параметры модулей (allowlist)
├── android.txt        getprop (filtered), dumpsys SurfaceFlinger/display/audio,
│                      pm list features, logcat (ограничен, sanitized)
├── files.sha256       SHA-256 всех файлов выше
└── README.txt         пояснение для получателя отчёта
```

### Ключевые поля `hw.json`

- `cpu`: `model`, `cores`, `flags[]`, `sse4_2` (boolean).
- `gpu[]`: `card`, `pci`, `address`, `driver` (radeon/i915/amdgpu/virtio…).
- `audio[]` / `sound_cards[]`: card/id/number, PCI ID, driver.
- `dmi`: board/product/BIOS (без серийников).
- `display[]`: connector, status, enabled, modes[], `edid_bytes`,
  `edid_sha256` (raw EDID — только `--full`).
- `pci[]`: address, vendor:device, class, driver, subsystem.
- `usb[]`: bus/device, id, class, product/manufacturer; `serial` — только `--full`.
- `storage[]`: name, size_bytes, size_sectors, ro, removable, model, driver;
  `serial`/`wwid` — `null`/`[redacted]` в sanitized.
- `network[]`: name, `mac_hash`, driver, PCI, operstate, mtu; `mac` — только `--full`.
- `modules[]`, `firmware_requests[]`.
- `acpi`: `tables[]` (`signature`, `size`, `oem_id`, `oem_table_id`,
  `revision`) и `devices[]` (`hid`, `cid`, hashed `uid_hash`, `status`,
  `driver`, `modalias`). Сырые UID/серийники не сохраняются.
- `modaliases`: `sources[]` (`modules.alias` path/lines/sha256) и
  `resolved[]` (`modalias`, `device`, `module` или `null`). Резолв
  read-only, case-insensitive, модули не загружаются.
- `firmware_inventory`: `dirs[]` (`path`, `files`, `bytes`) и
  `listed_files[]` (до 1000 имён/размеров; полный список —
  `firmware_files.txt`). Содержимое firmware не читается.
- `bluetooth`: adapters (`hci0`), USB-интерфейсы `e0/01/01`.
- `boot`: slot_suffix, mode, bootloader, uefi, cmdline.
- `kernel`: `kind` (android/linux), `release` (`uname -r`), `abi`
  (major.minor, например `6.18`).
- `android`: build fingerprint/incremental/release/sdk, security_patch,
  gralloc/hwcomposer/egl/vulkan/audio_primary, selinux, tv, features[].
- `missing[]`: список источников, которые не удалось прочитать.

### Actions и фазы (S4)

Каждое действие профиля обязано иметь `phase`:

```json
{"type": "setprop", "phase": "early",   "key": "ro.hardware.gralloc", "value": "minigbm"}
{"type": "setprop", "phase": "runtime", "key": "persist.vendor.hw.gpu",  "value": "radeon"}
{"type": "set-display-mode", "phase": "runtime", "mode": "1280x720"}
```

- `early` — initrd/early init/GRUB cmdline: `ro.*`, `modprobe`,
  `mount-pack`; `start/stop` — только если сервис ещё не стартовал.
- `runtime` — после boot: `persist.*`/`vendor.*`, `set-display-mode`,
  `start/stop` существующих сервисов.
- `ro.*` в `runtime` — ошибка валидации (`hwprofile validate` и
  `hwdetect` отклоняют профиль).
- `persist.*` в `early` не запрещён, но предпочтителен `runtime`.
- `exec`/`command`/`script`/`shell`/`run`/`argv`/`system`/`popen`
  запрещены.

`hwdetect --explain`/`--json` показывают фазу. В G5b/G5c действия
выполняет `hwprofile-apply.sh` из `hwprofile-boot.sh`:
`setprop`, `start`/`stop`, `modprobe`, `mount-pack` — по allowlist;
`set-display-mode` пока deferred (display-fixups остаётся основным
путём). `exec`/shell из профиля по-прежнему запрещены.

### Kernel ABI (S4)

`hwprobe.sh` пишет `manifest.kernel_abi` (major.minor), `build.kernel`
(Android: `uname -r`) и `hw.json.kernel {kind,release,abi}`. `hwdetect`
проверяет `kernel_abi` профиля, если ядро известно. Для sample без
kernel — warning, не reject. `hwprofile validate` также печатает warning,
если `kernel_abi` объявлен, а target kernel неизвестен.

### Boot guard (S4, CLI/state)

```sh
sh hwprofile.sh --root DIR boot-begin [--fingerprint FP]
sh hwprofile.sh --root DIR boot-ok
sh hwprofile.sh --root DIR boot-fail
sh hwprofile.sh --root DIR guard
```

- `boot-begin` — `attempts++`, обновляет `last_fingerprint`; при смене
  fingerprint печатает `warning: hardware changed` (кэши не чистит).
- `boot-ok` — `attempts=0`, `last_ok=current`.
- `boot-fail` — `attempts++` (или использует уже учтённый `boot-begin`);
  при `attempts>=3` добавляет текущий профиль в `bad` и переключает
  `current`/`override` на `previous` или `generic-safe`.
- `guard` — печатает `previous`/`generic-safe`, если `attempts>=3`;
  exit 1, если guard неактивен.
- `hwdetect` при `attempts>=3` выбирает guard-цель (`source=guard`) и
  пишет warning; pinned override игнорируется.

В G5b boot-guard подключён к init: сервис `hwprofile-early` вызывает
`hwprofile-boot.sh early` после `post-fs`, сервис `hwprofile-runtime` —
после `sys.boot_completed=1`. `boot-begin` считает попытки,
`boot-ok --current ID` сбрасывает их и запоминает выбранный профиль;
при `attempts>=3` guard выбирает previous/generic-safe, помечает
текущий профиль bad и пишет override. Состояние — `/metadata/hwprofile`.

### Boot hook (G5b)

```sh
sh hwprofile-boot.sh early
sh hwprofile-boot.sh runtime
```

- `early`: быстрый `hwdetect --live --minimal` → `boot-begin` →
  сохранить выбор → применить `early` actions.
- `runtime`: применить `runtime` actions → `boot-ok --current ID`.
- `androidboot.hwprofile=reset` (GRUB «Reset profile state») очищает
  state перед auto-детектом.
- `hwprofile-apply.sh --profile FILE --phase early|runtime [--dry-run]`
  — allowlist-executor.

### G5c: backend до init_hal_gralloc

Профиль может содержать:

```json
"backend": {
  "GRALLOC": "gbm",
  "HWC": "drmfb",
  "HWC_HIDL": "drmfb",
  "HWACCEL": "0"
}
```

`hwprofile-backend.sh --boot` выбирает backend:
1. `ro.boot.hwprofile` (GRUB manual; не auto/reset);
2. `override` из `/metadata/hwprofile/state.json` (boot-guard);
3. `/metadata/hwprofile/backend.env` — только если fingerprint
   (DMI+GPU PCI+CPU) совпадает.

`init.sh` вызывает его в начале `do_init` и делает `eval` только для
allowlisted ключей. `hwprofile-boot early` пишет `backend.env` для
следующего boot. При смене железа fingerprint не совпадает — первый
boot идёт через штатный `init.sh`, затем кэш обновляется. `HWACCEL`
в нормальных профилях не задаётся, чтобы не перебивать `nomodeset`;
`generic-safe` задаёт `HWACCEL=0`, `GRALLOC=gbm` и
`HWC_HIDL=default-2.1` (fbdev clone). `gralloc.default` проверен и
зависает на e3000n — не использовать. `hwprofile-boot runtime` проверяет
SurfaceFlinger/HWC и при провале делает `boot-fail` вместо `boot-ok`
(display-health; отключается `persist.vendor.hw.display_check=0`).

### Внешние профили (S4)

Автоматический выбор — **только built-in** профили. External
`/metadata/hwprofiles/<id>/profile.json` участвует только при явном
`select` (state override), `--force-profile` или `androidboot.hwprofile`.
Установленный, но не выбранный external профиль показывается в
`hwdetect --explain`/`--json` как `source=external` с причиной
`external requires explicit select (auto=builtin only)` и warning.
External `generic-safe` в auto не участвует. Будущий auto с
`auto: true` + подпись — не S4.

При `select`, `select auto`, `rollback` и `remove` `backend.env`
удаляется: иначе `init.sh` на следующем boot применил бы backend
предыдущего профиля. Explicit select/rollback применяется через
`state.override`; auto один boot идёт через stock `init.sh`, затем
`hwprofile-boot early` пишет свежий cache. Fix — `120cfc9`.

### Hardware packs v1 (2026-11-24)

`hwpack.sh` — CLI для внешних hardware packs. Пакет — tar.gz:

```text
manifest.json       los-tv.hwpack/1: id/version/base/kernel_abi/arch/
                    payload_sha256/provides
payload.erofs       read-only; только firmware/, lib/modules/,
                    vendor/{etc,bin,lib64}
profile.json        optional: ставится в /metadata/hwprofiles, не выбирается
SHA256SUMS          optional
```

```sh
sh hwpack.sh --pack-root /hw --state-root /metadata verify pack.hwpack
sh hwpack.sh --pack-root /hw --state-root /metadata install pack.hwpack
sh hwpack.sh --pack-root /hw --state-root /metadata list
sh hwpack.sh --pack-root /hw --state-root /metadata mount <id>
sh hwpack.sh --pack-root /hw --state-root /metadata unmount <id>
sh hwpack.sh --pack-root /hw --state-root /metadata remove <id> --force
```

- storage: `/hw/packs/<id>/` (persistent `/mnt/cdrom/hw`, bind `/hw`);
  профили/state остаются в `/metadata`;
- mount-pack action mounts payload read-only в `/mnt/hwpack/<id>`;
- allowlist rejects system/product/apex/selinux, symlinks, scripts,
  `init.rc`; payload SHA256 обязателен;
- **activation** firmware/modules/backend — следующий slice; mount сам по
  себе ещё не даёт kernel/Android увидеть файлы;
- signature/Ed25519 отложена до стабильного boot coverage;
- pack profile не выбирается автоматически; `pack-install-select` в
  recovery выбирает единственный установленный external profile.

### Recovery probe (S2)

GRUB submenu «Hardware probe (collect report)» запускает recovery с
`androidboot.los_tv_hwprofile_action=probe`. `recovery-import.sh`
собирает `hwprobe.sh` в `/hw/reports/`, добавляет `extra/`:
`hwdetect --explain`, `hwprofile status/list`, `hwpack list/status`,
graphics props, `boot.log`/`actions.log`/`backend.env`; обновляет
`files.sha256`, делает tar.gz и `latest.tar.gz`, показывает путь,
затем reboot. Профили/packs/system не меняются. Проверено direct и recovery на
e3000n/X751MJ (`data/2026-11-24-probe/`); GRUB/clean install — pending.

### Capabilities (для S2)

`manifest.json -> capabilities[]` — стабильные абстрактные признаки, а не
модель платы. Примеры с e3000n:

```text
gpu.radeon audio.hda audio.hdmi display.hdmi bt.usb bt.hci bluetooth
cpu.sse4_2 cpu.avx network.ethernet storage.ahci boot.ab boot.uefi
android.tv android.selinux_enforcing
```

На 1225b/AMD C-60 ожидается `cpu.no_sse4_2`; на QEMU — `gpu.virtio`;
на Intel — `gpu.intel` (и, при доступе, `gpu.intel.genN`);
на Bay Trail `0f31/0f32/0f33` — `gpu.intel.baytrail`.

### Fingerprint

```text
dmi:<board_vendor>:<board_name>;pci:<class:vendor:device,...>;cpu:<flags-hash>
```

Fingerprint **не содержит** MAC, серийников дисков/плат и других
volatile-полей. Он предназначен для обнаружения замены железа и
инвалидации кэшей в S2/S3.

## 3. Privacy

Sanitized (по умолчанию):

- DMI `*_serial`, `*_uuid` → `[redacted]`.
- USB serial → не читается/`[redacted]`; `lsusb -v` в sanitized не
  включается.
- Disk `serial`/`wwid` → `null`/`[redacted]`.
- MAC → `mac_hash` (sha256, первые 12 hex), без raw MAC.
- UUID (включая FAT `1234-ABCD`), `UUID=`, `PARTUUID=`, `LABEL=` →
  `redacted`.
- IPv4 → `[redacted-ip]`; email → `[redacted-email]`.
- EDID raw/`edid-decode` не включаются; остаются connector/status/modes и
  SHA-256 EDID.
- `getprop` фильтруется от `persist.*`/`ro.*` с password/token/ssid/
  serial/uuid/mac/account; `dumpsys` — только SurfaceFlinger/display/audio;
  `logcat` ограничен 1500 строками на буфер и очищается от секретов.
- `/data` не читается; пользовательские файлы не собираются.

`--full` (maintainer):

- Включает сырые DMI/USB/disk serials, raw EDID и `lsusb -v`.
- `--no-serial` оставляет серийники вырезанными даже в full-режиме.
- Даже full-отчёт не содержит аккаунтов, Wi-Fi/BT-секретов и данных
  пользователя. Передавайте full-отчёт только приватно.

## 4. Ограничения

- **toybox**: нет `lscpu`, `lsblk`, `edid-decode`, `journalctl`; скрипт
  проверяет `command -v` и пишет `unavailable`. В Android есть два
  `lspci`: рабочий pciutils в `/system_ext/bin` и урезанный в
  `/system/bin`; скрипт явно предпочитает первый.
- **root**: без root недоступны DMI serials (в sanitized они и не нужны),
  `dmesg` (fallback `logcat -b kernel`), часть `dumpsys`/`logcat`.
- **dmesg**: ring buffer может не содержать сообщений о firmware с
  момента загрузки; тогда `firmware_requests` пуст, а `firmware.txt`
  пишет `no firmware-related lines`. Это не ошибка сбора.
- **EDID**: в sanitized нет raw EDID, поэтому нельзя восстановить
  монитор; `edid_sha256` — только для сравнения «тот же монитор».
- **Архив**: создаётся, если есть `tar`; при отсутствии `gzip` будет
  fallback `tar | gzip`. Если нет и `tar`, останется только каталог.
- **Права**: `--out /data/local/tmp` создаёт файлы root с `umask 077`;
  обычный `adb pull` не прочитает их — используйте `adb exec-out su 0 cat`
  либо `adb root`.
- **SELinux**: скрипт ничего не меняет, работает в текущем домене
  (`su`/`shell`); Enforcing не отключается.

## 5. Проверка

```sh
sh -n work/hwprofiles/hwprobe.sh
sh work/hwprofiles/tests/step2-selftest.sh
sh work/hwprofiles/tests/step3-selftest.sh

tar -tzf hwreport-*.tar.gz
tar -xzf hwreport-*.tar.gz -C /tmp
python3 -m json.tool /tmp/hwreport-*/manifest.json >/dev/null
python3 -m json.tool /tmp/hwreport-*/hw.json >/dev/null

# в sanitized не должно быть реальных серийников/MAC/UUID:
grep -RInE '([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}' /tmp/hwreport-* || true
grep -RInE '[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}' /tmp/hwreport-* || true
grep -RIni 'serial' /tmp/hwreport-* | head
```

Схема — черновик; её можно проверить любым JSON Schema 2020-12
валидатором (например, `python3 -m jsonschema -i manifest.json
schema/hwreport.schema.json`). В контейнере `jsonschema` не установлен,
поэтому в spike проверялись `json.tool` и соответствие полей вручную.

## 6. Sample-отчёты

- `data/2026-11-20-hwprofiles/e3000n/` — Android, AMD E2-3000/radeon,
  HDMI 1366x768, HDA HDMI+Analog, USB BT, AHCI.
- `data/2026-11-20-hwprofiles/linux-container/` — Debian-контейнер,
  Intel i5-4670/i915, демонстрация Linux-ветки и `missing[]`.
- `data/2026-11-20-hwprofiles/README.md` — что проверено и SHA-256.

## 7. S2: `hwdetect` (dry-run)

```sh
sh hwdetect.sh --report DIR [--profiles DIR] [--state DIR] [--json]
sh hwdetect.sh --live [--profiles DIR] [--state DIR] [--json]
sh hwdetect.sh --report DIR --force-profile ID
sh hwdetect.sh --report DIR --explain
```

Селектор S4: boot guard (`attempts>=3`) → `--force-profile` /
`ro.boot.hwprofile` / state override (external или built-in) →
**встроенные** `profiles/*.json` → `generic-safe`. Внешние профили
(`<state>/hwprofiles/*/profile.json`) автоматически **не** выбираются;
они видны в candidates как `source=external` с причиной
`external requires explicit select`. `actions` не выполняются;
состояние не пишется. `--live` вызывает `hwprobe.sh` во временный
каталог.

Профили: `amd-radeon`, `intel-generic`, `intel-valleyview`,
`amd-c60-compat`, `virtio`, `generic-safe`. Fixtures
`virtio`/`c60`/`valleyview`/`broken` — **synthetic** или sanitized, не
hardware-тест. `virtio` теперь safe: `gbm` + fbdev clone; fixture
`hwdetect` PASS, полный QEMU boot — pending (см.
`data/2026-11-24-qemu-support/`).
В образе профили лежат в `/system/etc/hwprofiles` (G5a); запуск:
`sh /system/etc/hwprofiles/hwdetect.sh --live --explain`.

## 8. S3: `hwprofile` (состояние)

```sh
sh hwprofile.sh --root DIR validate FILE
sh hwprofile.sh --root DIR install FILE [--force]
sh hwprofile.sh --root DIR list
sh hwprofile.sh --root DIR remove ID [--force]
sh hwprofile.sh --root DIR select ID|auto
sh hwprofile.sh --root DIR status
sh hwprofile.sh --root DIR rollback
sh hwprofile.sh --root DIR boot-begin [--fingerprint FP]
sh hwprofile.sh --root DIR boot-ok
sh hwprofile.sh --root DIR boot-fail
sh hwprofile.sh --root DIR guard
```

Раскладка: `DIR/hwprofiles/<id>/profile.json` + `profile.sha256`,
`DIR/hwprofile/state.json`, backups в `DIR/hwprofile/backups/<id>/`.
Запись state атомарная, изменяющие команды — под lock. `DIR` — это
`/metadata` или sandbox. Загрузчик, слоты, `/boot`, `/system`,
sepolicy и props не меняются.

Отчёт шага 2: `data/2026-11-20-hwdetect-report.md`; тесты:
`data/2026-11-20-hwprofiles-step2/`; host self-test:
`sh tests/step2-selftest.sh`.
Отчёт шага 3 (S4): `data/2026-11-20-hwprofiles-s4-report.md`; тесты:
`data/2026-11-20-hwprofiles-step3/`; host self-test:
`sh tests/step3-selftest.sh`.
G5a: `data/2026-11-22-hwprofiles-g5a-report.md`; host self-test:
`sh tests/g5a-selftest.sh`.
G5b: `data/2026-11-23-hwprofiles-g5b-report.md`; host self-test:
`sh tests/g5b-selftest.sh`.
G5c: `data/2026-11-23-hwprofiles-g5c-report.md`; host self-test:
`sh tests/g5c-selftest.sh`.
S1 safe graphics: `data/2026-11-24-safe-graphics/` (e3000n/X751MJ PASS,
gbm + fbdev clone; `gralloc.default` hang).
