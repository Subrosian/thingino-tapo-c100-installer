# thingino-tapo-c100-installer

An unofficial, interactive Linux installer that automates the process of backing up the factory firmware and installing [Thingino](https://thingino.com/) on compatible TP-Link Tapo C100 cameras. Designed for repeatable installations across multiple cameras using a USB-to-TTL UART adapter and a single reusable microSD card.

> **Important:** This project is only an installer for the Tapo C100. It is not Thingino firmware, a fork of Thingino, or an official TP-Link or Thingino product. The firmware and original installation procedure come from the Thingino project.

## Upstream documentation

This installer is based on the UART and SD card procedure documented in the official Thingino wiki:

- [TP-Link Tapo C100/C110/C111 installation guide](https://github.com/themactep/thingino-firmware/wiki/Camera:-TP%E2%80%90Link-Tapo-C100-C110-C111)
- [Thingino firmware repository](https://github.com/themactep/thingino-firmware)
- [Thingino firmware releases](https://github.com/themactep/thingino-firmware/releases)

Read the upstream guide before opening or flashing your camera. Although that guide covers multiple Tapo models, this installer targets **the C100 only**.

## AI disclosure

This installer was created with AI assistance using OpenAI's ChatGPT. AI was used to generate and revise the Bash and embedded Python code, automate the upstream installation procedure, implement safety checks, troubleshoot errors from real camera installation attempts, and write this documentation.

AI-generated code can contain bugs or incorrect assumptions. Review the source and upstream documentation before use. This is an experimental community installer, not a professionally audited or manufacturer-supported flashing utility.

## Features

- Interactive hardware revision selection, pinned firmware release selection for all supported cameras and automatic firmware download.
- Firmware caching and verification against upstream SHA-256 checksums.
- Automatic U-Boot interruption and command execution over UART.
- Full 8 MiB factory SPI flash backup, with camera-to-host CRC32 verification and a saved SHA-256 checksum.
- Automatic SD card detection and reuse of the backup card for installation.
- Automatic MBR partitioning, FAT32 formatting, firmware copying and read-back verification.
- Automatic selection of a unique MAC candidate; manual selection or entry when ambiguous or missing. The physical label remains authoritative.
- MAC-specific, timestamped backup directories for multiple cameras.
- Camera flash CRC32 comparison against the archived backup before erasure.
- Automated flashing, full read-back comparison and reboot.
- Interrupted-backup recovery and pre-flash resume support.
- Colored stage indicators and persistent UART logs; verbose mode for troubleshooting.

## Hardware compatibility

The installer offers the following profiles. Verify the exact hardware revision on the camera label against the upstream wiki before proceeding.

| C100 hardware revision | SoC | Image sensor | Wi-Fi chipset |
| --- | --- | --- | --- |
| 4.20, 4.26, 4.60, 4.80 | Ingenic T31L | SC2336 | RTL8188FTV |
| 5.0, 5.4, 5.6 | Ingenic T23N | SC2336P | WQ9001 |

Other revisions, including Realtek-based variants, are not supported by this installer. C110 and C111 are also outside its scope. Inclusion in the table does not mean every revision has been physically tested with this script.

## Requirements

- Linux computer (Ubuntu/Debian recommended; automatic dependency installation uses APT).
- Compatible Tapo C100 and its original power supply.
- 3.3 V USB-to-TTL UART adapter and suitable wires.
- Tools to open the camera and solder or connect UART wires as necessary.
- One disposable microSD card (8–32 GB recommended) and a Linux-accessible card reader.
- Internet access to download firmware and upstream checksums, including when validating cached firmware.
- Python 3 with `pyserial`, standard Linux storage utilities, `fdisk`, `dosfstools`, `udev` and `sudo` access.

The installer offers to install missing dependencies on Debian/Ubuntu. macOS and Windows are not supported by this version.

### UART wiring

Disconnect camera power before making connections. Consult the upstream guide for revision-specific pad locations.

| Camera | UART adapter |
| --- | --- |
| GND | GND |
| TX | RX |
| RX | TX |
| VCC | **Do not connect** |

Use 3.3 V TTL logic, not 5 V or RS-232. Power the camera with its own supply. The serial connection uses 115200 baud, and the default Linux device is `/dev/ttyUSB0`.

## Usage

Download `thingino-tapo-c100-installer.sh` from the [repository](https://github.com/Subrosian/thingino-tapo-c100-installer) and open a terminal in the download directory. Run as your normal user, **not as root**; the installer requests `sudo` for operations that need it.

```bash
chmod +x thingino-tapo-c100-installer.sh
./thingino-tapo-c100-installer.sh
```

If you encounter a serial permission error on Ubuntu/Debian:

```bash
sudo usermod -aG dialout "$USER"
```

Log out and back in before running the installer again.

To specify a different serial port or enable verbose UART output:

```bash
./thingino-tapo-c100-installer.sh --port /dev/ttyUSB1
./thingino-tapo-c100-installer.sh --verbose
```

### Installation workflow

1. Select the camera's hardware revision and the firmware release. Normal runs always back up and flash.
2. Connect UART, insert a disposable microSD card into the powered-off camera and follow the power-on prompt. Type `BACKUP` when requested; the card's contents will be destroyed.
3. The installer interrupts U-Boot, reads the factory flash, calculates its CRC32, erases the 8 MiB raw backup region on the SD card, checks the erase response and writes the backup to that region. This is not a full-card erase.
4. Power off the camera and move the SD card to the computer. The installer automatically detects and verifies the backup.
5. A unique MAC candidate is selected automatically; if none or multiple are found, select or enter the label MAC. The archive is saved before the card is reformatted.
6. In normal installation mode, authorize formatting by typing `FORMAT` when prompted. The installer creates an MBR/FAT32 installation card and verifies the copied Thingino image.
7. Move the SD card back into the **same** powered-off camera and follow the prompts. The installer verifies the camera's original flash and loaded firmware image before requesting `FLASH`.
8. Once authorized, the installer erases, writes and verifies the camera flash, reboots the camera and captures first-boot output.
9. Confirm that Thingino actually booted, configure Wi-Fi and optionally restore the original factory MAC in Thingino's network settings. Process another camera if desired.

The installer is automated, not unattended: physical card transfers, power cycling, hardware selection and ambiguous MAC resolution and destructive-operation approvals are still required.

### Firmware release selection

| Release | Supported selection | Recommendation |
| --- | --- | --- |
| `firmware-2026-11-05` | All listed revisions | Normal pinned stable option; default for 5.X. The T31 image failed to mount its writable overlay on a tested v4.60 (256 KiB data, four 64 KiB erase blocks). |
| `firmware-2026-08-14` | 4.20, 4.26, 4.60, 4.80 | Option 2: recommended stable alternative; 704 KiB (11 blocks). |
| `firmware-2026-12-13` | All listed revisions | Option 3 for 4.X, option 2 for 5.X; newest pinned stable. T31 image has only 256 KiB (four blocks); not recommended for affected 4.X. Runtime on 5.X is unverified. |
| `master-2026-12-04` | 4.20, 4.26, 4.60, 4.80 | Option 4: recommended default for 4.X; development build, 768 KiB (12 blocks). |
| `firmware-2026-09-10` | 4.20, 4.26, 4.60, 4.80 | Option 5: legacy stable alternative; 448 KiB (seven blocks). A network watchdog reboot was observed during testing. |

The menu appears after hardware selection. For 4.X, pressing Enter selects December 4 development (option 4); August 14 stable (option 2) is the recommended stable fallback. For 5.X, pressing Enter selects November 5 (option 1), or choose December 13 (option 2). November and December stable T31 images leave only four 64 KiB erase blocks, below the five-block JFFS2 mount minimum observed on v4.60. This caused a read-only root filesystem with no persistent overlay. Local firmware scanner results show 12 blocks for December 4 development and 11 for August 14 stable. These are layout checks, not hardware runtime validation. Development firmware may have regressions; the recommendation for other supported 4.X revisions is precautionary. The new options' upstream checksum sidecars have not been independently tested. All releases retain mandatory upstream checksum verification; missing checksums stop installation before camera access. Firmware caches are separated by release. This is not a dedicated reflash or stock restoration feature; use normal installation only on factory-firmware cameras.

Related references: [Thingino December 4 development release notes (commit `66bb014`, JFFS2 erase-block sizing)](https://newreleases.io/project/github/themactep/thingino-firmware/release/master-2026-12-04) and [OpenWrt explanation of the JFFS2 “Too few erase blocks” error](https://openwrt.org/faq/too_few_erase_blocks). The development-branch fix does not establish that the pinned stable images contain it.

### First boot

Follow the upstream Thingino setup instructions. The installer directs you to connect to the Thingino Wi-Fi access point and visit `http://172.16.0.1`. Initial Wi-Fi provisioning and restoration of the original network MAC are manual. The factory MAC recorded in the archive does not automatically become the new firmware's active MAC.

## Backups and batch installations

Backups are stored privately under `~/thingino-backups/`, organized by detected or manually entered factory MAC (uppercase, without separators) and a unique UTC timestamp/run suffix. Repeated runs do not overwrite earlier backups.

```text
~/thingino-backups/
├── .firmware-cache/
│   ├── firmware-2026-11-05/
│   └── firmware-2026-09-10/
└── 78205128AF61/                # illustrative MAC
    └── 20261212T161550Z-abc123/
        ├── stock.bin
        ├── stock.sha256
        ├── upg.bin
        ├── firmware.sha256
        ├── device.json
        ├── uart.log
        └── status.txt
```

Recovery-only archives do not include the installation firmware files. Interrupted runs may leave `.pending-*` directories. The release is selected from pinned versions, not automatically updated to the newest release. Resume uses the original archived firmware URL, including for archives created before v4.15.

| File | Contents |
| --- | --- |
| `stock.bin` | Original full SPI flash backup (8,388,608 bytes) |
| `stock.sha256` | Backup SHA-256 checksum |
| `upg.bin` | Thingino image selected for this installation |
| `firmware.sha256` | Thingino image checksum |
| `device.json` | Hardware revision, detected or entered MAC, firmware URL and backup metadata |
| `uart.log` | Raw serial session output |
| `status.txt` | Backup or flashing status |

List archived backups and check their checksums:

```bash
find ~/thingino-backups -name stock.bin
find ~/thingino-backups -name stock.sha256 \
	-execdir sha256sum -c stock.sha256 \;
```

Keep a separate secure copy of these backups. Factory firmware dumps and logs may contain device-specific credentials and other sensitive information; do not commit them to GitHub or attach them to public issues.

## Resume and recovery

### Resume an installation after SD preparation fails

If a **Backup + flash** run has a verified archive and fails before camera flash erasure, use:

```bash
./thingino-tapo-c100-installer.sh --resume-flash \
	"$HOME/thingino-backups/MAC_ADDRESS/RUN_DIRECTORY"
```

Replace the example path with the actual run directory. The archive must still be in the verified-backup state and contain the matching firmware image and metadata. The installer checks the archived backup, prompts you to remove and reinsert a disposable SD card, and prepares it again. The SD card does **not** need to contain the raw backup in resume mode.

When prompted, type the complete confirmation including the detected device path, for example `FORMAT /dev/sdb` (only if `/dev/sdb` is your SD card). Typing just `FORMAT` in resume mode repeats the prompt. Incorrect confirmation inputs are retried; type `CANCEL` or press Ctrl+C to abort.

Before flashing, the installer compares the camera's current flash CRC32 against the archived original. Resume is not a recovery mechanism for a partially erased or flashed camera.

### Skip the factory backup (optional)

```bash
./thingino-tapo-c100-installer.sh --skipbackup
```

Use only when you accept losing the current flash contents or already have a separately verified backup of this exact camera. This mode does not create or verify a stock backup, and cannot be combined with `--resume-flash` or `--recover-backup`. The normal workflow still creates a full backup by default.

- Select hardware revision and firmware release as usual; verify the U-Boot processor family, RAM layout and SPI flash compatibility.
- Confirm `SKIPBACKUP`. No backup SD is needed in the camera. A read-only flash CRC is calculated in RAM for comparison before flashing; no factory image is saved.
- Power off, insert a disposable SD into the Linux reader when prompted, and confirm `FORMAT /dev/...` using the exact detected path.
- Move the prepared SD to the same camera. Hardware checks, flash CRC comparison, firmware RAM CRC, `FLASH` confirmation and flash readback verification remain mandatory.
- Logs, metadata and the selected firmware are saved in a unique `~/thingino-backups/no-backup-*` directory, without `stock.bin` or a factory MAC. Existing backups are untouched. This directory is not a recoverable factory backup.

The flag remains active for every camera in that invocation; each camera requires its own confirmation. A matching CRC is a continuity check, not proof of unique physical identity. Use the same camera throughout.

### Recover a pending backup

If the camera successfully wrote the backup SD but the host extraction was interrupted, preserve the original card and try:

```bash
./thingino-tapo-c100-installer.sh --recover-backup \
	"$HOME/thingino-backups/.pending-EXAMPLE"
```

This is backup-only recovery and requires a pending archive with a UART log confirming a successful SD write and a unique camera CRC32. It does not flash the camera.

## Safety and troubleshooting

**Flashing third-party firmware can permanently brick a camera, void its warranty and erase all contents of the selected SD card. Use at your own risk.**

- Confirm hardware compatibility and the SD device path before approving destructive actions.
- Never disconnect camera power during flash erasure, writing or verification.
- Do not use backups from another camera to restore your device.
- If a failure occurs after flash erasure has started, keep the camera powered and do not reset it. Inspect `status.txt` and `uart.log`; external SPI recovery may be necessary.
- If an unexpected U-Boot response stops the installer, use verbose mode for diagnosis when it is safe to restart. Do not bypass response checks blindly.
- The script does not provide automated restoration of the factory firmware.

### Testing status

Recognized model-only SPI flash responses include XM25QH64C, EN25QX64A and EN25QH64 (8 MiB). The T31 profile uses a lower firmware RAM buffer (`0x81000000`) after checking the reported bootloader RAM reservations; this is an installer-specific deviation from the upstream guide and has not been hardware-tested. The T23 profile retains `0x82000000`. Known default bootloader MACs are excluded from automatic detection. Unexpected UART responses are printed even without `--verbose`. Starting in v4.14, a copyable camera storage diagnostics summary is printed after each completed camera and on errors once camera details are available. It includes the detected SPI flash model, manufacturer ID, capacity (reported or inferred from a recognized model), probe result, storage-related UART lines and log path. Unknown models remain subject to the existing compatibility check.

Development has included iterative testing with a physical C100 v5.6 and corrections based on actual U-Boot and Linux SD card errors. Full end-to-end success across all listed hardware revisions has not been established. Automatic MAC detection is heuristic; a unique candidate is accepted without a prompt, but should be checked against the camera label. Checksums and read-back checks reduce risk but do not guarantee successful booting or hardware compatibility.

Test one camera of each revision before processing a large batch.

## Credits

- [Thingino project and contributors](https://github.com/themactep/thingino-firmware) — firmware and original installation documentation.
- [Echo Dot Assist](https://github.com/Gamer92000/echo-dot-assist) — inspiration for the installer's terminal presentation.
- OpenAI ChatGPT — AI-assisted implementation, revisions and documentation.

This project is independent and is not endorsed by or affiliated with TP-Link, Thingino or Echo Dot Assist. Please direct installer-specific issues to the [GitHub issue tracker](https://github.com/Subrosian/thingino-tapo-c100-installer/issues) and firmware-specific issues to the appropriate upstream project.
