los-tv hardware report
======================

Generated: 2026-11-25T10:17:34Z
Tool: hwprobe/0.1
Base: 23.2-rc2
Host: linux
Privacy: sanitized (serial_policy=redacted)

Files
-----
manifest.json   schema, tool, timestamp, base, host, fingerprint, capabilities, privacy
hw.json         machine-readable CPU/GPU/audio/DMI/display/PCI/USB/storage/network/modules
dmi.txt         DMI/SMBIOS fields (serials/UUIDs redacted unless --full)
pci.txt         sysfs PCI inventory + lspci -nnvv (sanitized)
usb.txt         lsusb + sysfs USB devices (serials redacted unless --full)
cpu.txt         /proc/cpuinfo + lscpu (if available)
cmdline.txt     kernel cmdline (UUIDs/IPs redacted in sanitized mode)
drm.txt         DRM cards/connectors/modes; EDID raw only with --full
audio.txt       /proc/asound, aplay -l, /sys/class/sound
storage.txt     partitions, lsblk/blkid/df, /sys/block
boot.txt        cmdline, uname, /boot/grub configs, efibootmgr
dmesg.txt       last 4000 kernel log lines (sanitized)
firmware.txt    firmware-related dmesg lines
modules.txt     /proc/modules and lsmod
module_params.txt  safe module parameters (allowlist)
android.txt     getprop, dumpsys SurfaceFlinger/display/audio, pm features, logcat
files.sha256    SHA-256 of every file above
README.txt      this file

Privacy
-------
Default reports are sanitized: DMI/USB/disk serials, UUIDs, MAC addresses and
IPv4 addresses are redacted or hashed.  EDID raw data is not included; only
connector, status, modes and an EDID SHA-256 are kept.  The tool does not read
/data or user files, and it does not collect accounts, Wi-Fi/BT secrets or
dumpsys account/wifi/bluetooth.

For maintainer diagnostics, run with --full.  It includes raw hardware
identifiers (DMI/USB/disk serials, raw EDID).  Add --no-serial to keep serials
redacted even in full mode.  Send full reports privately, never to a public
issue tracker.

Caveats
-------
Fields that could not be read are marked "unavailable" in text files and are
listed in hw.json -> "missing".  Android/toybox may not provide lscpu, lsblk,
edid-decode or other optional tools; the report is still valid without them.
