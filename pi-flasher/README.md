# pi-flasher

One-script headless **Ubuntu Server for Raspberry Pi** flasher and `cloud-init` provisioner for robotics labs. Works with microSD cards, USB drives, USB-to-NVMe/SSD adapters, and Compute Module (CM4/CM5) eMMC exposed via `rpiboot`.

## Requirements

- Linux host (x86_64 or arm64) with `sudo` access
- Standard utilities: `bash`, `lsblk`, `xz`, `xzcat`, `dd`, `partprobe`, `udevadm`, `mount`, `umount`, `mktemp`, `python3`, `ssh-keygen`, `eject`
- Ubuntu Server ARM64 Raspberry Pi image (`.img.xz` or `.img`), e.g., 24.04 LTS or 26.04

## Usage

```bash
chmod +x flash-pi.sh
./flash-pi.sh
```

Or pass a specific image path directly:

```bash
./flash-pi.sh /path/to/ubuntu-server-arm64+raspi.img.xz
```

## What It Automates

1. **Drive detection and safety checks:** Waits automatically if no removable drive is connected (ignores `0B` empty readers), auto-selects when one USB/MMC disk is attached, and refuses to erase disks hosting `/`, `/boot`, `/boot/efi`, or `/home`.
2. **OS image selection:** Auto-detects `.img.xz` / `.img` files in `~/Downloads/` or accepts any dragged/typed path (supports both compressed `.img.xz` and raw `.img`).
3. **Interactive configuration:**
   - Custom hostname (default: `rpi-bot`) and username (default: `ubuntu`).
   - Required non-default user password with `*` masking, Backspace support, and retype confirmation.
   - Wi-Fi SSID and `*`-masked password (press Enter twice for an open network).
   - Static IPv4 address (default: `10.42.0.50`) and auto-derived gateway (default: `10.42.0.1`).
   - Wi-Fi regulatory domain auto-detected from the host system timezone (e.g., `Asia/Kolkata` -> `IN`, `Europe/Rome` -> `IT`, fallback `00`).
   - Optional hardware peripheral toggles (all disabled by default, `[y/N]`): **UART** (enables `enable_uart=1` and disables the serial login console on GPIO 14/15), **I2C** (`dtparam=i2c_arm=on`), **SPI** (`dtparam=spi=on`), and **I2S** (`dtparam=i2s=on`). Reboot once after first boot to activate enabled overlays.
4. **SSH key provisioning:** Reuses `~/.ssh/id_ed25519.pub` or generates a new Ed25519 key pair automatically, injects it into `user-data`, and clears stale host keys for the configured static IP.
5. **Pre-flash validation:** Escapes all YAML scalars safely via JSON quoting and validates both `network-config` and `user-data` with PyYAML (when installed) before erasing the drive.
6. **Live progress flashing:** Displays a real percentage bar, write speed, and ETA using `bs=8M iflag=fullblock oflag=dsync` for steady, accurate progress.
7. **Robotics-ready first boot (`cloud-init`):**
   - Explicitly sets `renderer: networkd` and enables `systemd-networkd` without deadlocking `cloud-init-local`.
   - Grants hardware groups (`adm`, `dialout`, `sudo`, `video`, `plugdev`, `netdev`) and configures standard password-prompted `sudo`.
   - Installs `avahi-daemon` (for `<hostname>.local`), `curl`, `git`, and `iw`.
   - Creates a 2 GB `/swapfile` and registers it in `/etc/fstab`.
   - Masks `ModemManager` (prevents AT-command probing on `/dev/ttyUSB*` and `/dev/ttyACM*` serial devices such as LiDARs, servo adapters, and microcontrollers) and disables `multipathd`, `snapd.*`, and `apt-daily*` timers.

## Compute Module (CM4 / CM5) eMMC Notes

1. Set the carrier board to boot/USB mode (`nRPI_BOOT` jumper or boot button) and connect USB to the host PC.
2. Run `sudo rpiboot` so the onboard eMMC appears as a removable USB disk in `lsblk`.
3. Run `./flash-pi.sh` normally.
4. Remove the `nRPI_BOOT` jumper, disconnect USB, and power-cycle the carrier board.

## First Boot & Connection

1. Ensure the configured Wi-Fi network is powered on and in range (internet access is needed on first boot for `apt` packages such as `avahi-daemon`).
2. Insert the flashed media into the Raspberry Pi and power it on.
3. Wait 2-4 minutes for `cloud-init` to complete.
4. Connect over SSH:

```bash
ssh <username>@10.42.0.50
# or via mDNS once avahi-daemon finishes installing:
ssh <username>@<hostname>.local
```

## Notes

- **Security:** `ssh_pwauth: true` is enabled as a fallback for logging in from a second machine. Use a strong custom password if connecting to a shared network.
- **Verification after login (read-only):**

```bash
cloud-init status; systemctl is-enabled systemd-networkd ModemManager; free -h
```

## Platform Support

- Currently targets **Linux hosts** (`x86_64` and `arm64`).
- On Windows, dual-boot Ubuntu or an Ubuntu VM with USB passthrough is recommended (WSL2 requires `usbipd-win` for USB card-reader passthrough).
