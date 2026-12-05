los-tv live hardware probe
==========================

Reports are never overwritten.  Each run adds a new
latest.tar.gz / latest1.tar.gz / latest2.tar.gz ...

Extract on a PC:
  tar -xzf latestN.tar.gz
  cd hwreport-*
  sha256sum -c files.sha256

The report is sanitized by default (serials/UUIDs/MACs redacted).

2026-11-25T10:18:56Z
  archive: latest.tar.gz
  selected: generic-safe (source=safe, priority=0)
  fingerprint: dmi:QEMU:Standard_PC_(i440FX_+_PIIX,_1996);pci:0x020000:1af4:1000,0x030000:1234:1111;cpu:7e67da2a

2026-11-25T10:20:17Z
  archive: latest1.tar.gz
  selected: generic-safe (source=safe, priority=0)
  fingerprint: dmi:QEMU:Standard_PC_(i440FX_+_PIIX,_1996);pci:0x020000:1af4:1000,0x030000:1234:1111;cpu:7e67da2a
