#!/usr/bin/env bash
# flash-pi.sh — One-click headless Ubuntu Server removable drive flasher + cloud-init
# provisioner for Raspberry Pi robotics labs (CoreBotics Lab).
#
# Usage:
#   ./flash-pi.sh [path/to/ubuntu-*-preinstalled-server-arm64+raspi.img.xz]

set -euo pipefail

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# --- Dependency checks -------------------------------------------------------
for cmd in lsblk xz xzcat dd partprobe udevadm mount umount mktemp python3 ssh-keygen eject; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: required command '$cmd' is not installed."
    exit 1
  fi
done

# --- Drive detection, selection & safety checks ------------------------------
list_sd_disks() {
  lsblk -b -d -p -n -o NAME,SIZE,TYPE,TRAN | awk '$3=="disk" && $2>0 && ($4=="usb" || $4=="mmc") {print $1}'
}

mapfile -t FOUND_DISKS < <(list_sd_disks)
if [[ "${#FOUND_DISKS[@]}" -eq 0 ]]; then
  echo "Warning: no removable drive detected (empty readers are ignored)."
  echo "Waiting for a removable drive to be connected (press Ctrl+C to exit)..."
  while [[ "${#FOUND_DISKS[@]}" -eq 0 ]]; do
    sleep 1
    mapfile -t FOUND_DISKS < <(list_sd_disks)
  done
  echo ""
fi

echo "=== Removable Drives ==="
lsblk -b -d -p -n -o NAME,SIZE,TYPE,TRAN | awk '$3=="disk" && $2>0 && ($4=="usb" || $4=="mmc") {print $1}' | xargs -r lsblk -d -p -o NAME,SIZE,MODEL,TRAN
echo ""

DEFAULT_DEVICE=""
if [[ "${#FOUND_DISKS[@]}" -eq 1 ]]; then
  DEFAULT_DEVICE="${FOUND_DISKS[0]}"
fi

if [[ -n "$DEFAULT_DEVICE" ]]; then
  read -rp "Target device (default: $DEFAULT_DEVICE): " DEVICE
  DEVICE="$(trim "${DEVICE:-$DEFAULT_DEVICE}")"
  DEVICE="${DEVICE:-$DEFAULT_DEVICE}"
else
  read -rp "Enter target device (e.g., /dev/sda): " DEVICE
  DEVICE="$(trim "$DEVICE")"
fi

if [[ ! -b "$DEVICE" ]]; then
  echo "Error: '$DEVICE' is not a valid block device."
  exit 1
fi

DEV_TYPE="$(lsblk -ndo TYPE "$DEVICE" | head -n1)"
if [[ "$DEV_TYPE" != "disk" ]]; then
  echo "Error: '$DEVICE' is type '$DEV_TYPE'. Select the whole disk (e.g., /dev/sda, not /dev/sda1)."
  exit 1
fi

DEV_BYTES="$(lsblk -b -ndo SIZE "$DEVICE" | head -n1)"
if [[ "${DEV_BYTES:-0}" -le 0 ]]; then
  echo "Error: '$DEVICE' reports 0B (no media present in the device)."
  exit 1
fi

# Refuse any disk hosting system mounts
if lsblk -no MOUNTPOINTS "$DEVICE" | grep -Eq '^(/|/boot|/boot/efi|/home)$'; then
  echo "Error: '$DEVICE' hosts a critical system partition. Refusing to erase."
  exit 1
fi

DEV_SIZE="$(lsblk -ndo SIZE "$DEVICE")"
DEV_MODEL="$(lsblk -ndo MODEL "$DEVICE")"
DEV_TRAN="$(lsblk -ndo TRAN "$DEVICE")"
echo ""

# --- OS image selection ------------------------------------------------------
DEFAULT_IMAGE="${1:-}"
if [[ -z "$DEFAULT_IMAGE" ]]; then
  mapfile -t FOUND_IMAGES < <(find "$HOME/Downloads" -maxdepth 1 -type f \( -name "*raspi*.img.xz" -o -name "*raspi*.img" -o -name "*.img.xz" -o -name "*.img" \) 2>/dev/null | sort)
  if [[ "${#FOUND_IMAGES[@]}" -gt 0 ]]; then
    DEFAULT_IMAGE="${FOUND_IMAGES[0]}"
  fi
fi

if [[ -n "$DEFAULT_IMAGE" ]]; then
  read -rep "OS image path (default: $DEFAULT_IMAGE): " INPUT_IMAGE
  INPUT_IMAGE="$(trim "$INPUT_IMAGE")"
  IMAGE_PATH="${INPUT_IMAGE:-$DEFAULT_IMAGE}"
else
  read -rep "OS image path (.img or .img.xz): " INPUT_IMAGE
  IMAGE_PATH="$(trim "$INPUT_IMAGE")"
fi

# Strip accidental surrounding quotes (e.g., drag-and-drop) and expand ~
IMAGE_PATH="${IMAGE_PATH#\'}"
IMAGE_PATH="${IMAGE_PATH%\'}"
IMAGE_PATH="${IMAGE_PATH#\"}"
IMAGE_PATH="${IMAGE_PATH%\"}"
IMAGE_PATH="${IMAGE_PATH/#\~/$HOME}"

if [[ -z "$IMAGE_PATH" || ! -f "$IMAGE_PATH" ]]; then
  echo "Error: image not found at: '${IMAGE_PATH:-<empty>}'"
  echo "Usage: $0 [/path/to/ubuntu-*-preinstalled-server-arm64+raspi.img.xz]"
  exit 1
fi

# --- Configuration prompts ---------------------------------------------------
echo ""
read -rp "Robot hostname (default: rpi-bot): " HOSTNAME
HOSTNAME="$(trim "${HOSTNAME:-rpi-bot}")"
HOSTNAME="${HOSTNAME:-rpi-bot}"

read -rp "Username (default: ubuntu): " PI_USER
PI_USER="$(trim "${PI_USER:-ubuntu}")"
PI_USER="${PI_USER:-ubuntu}"
if ! [[ "$PI_USER" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
  echo "Error: invalid Linux username '$PI_USER' (use lowercase letters, digits, _ or -)."
  exit 1
fi

read_secret() {
  local prompt="$1"
  local __var="$2"
  local password=""
  local char=""
  printf '%s' "$prompt"
  while IFS= read -rsn1 char; do
    # Enter / newline ends input
    if [[ -z "$char" || "$char" == $'\n' || "$char" == $'\r' ]]; then
      break
    fi
    # Backspace / Delete removes last character
    if [[ "$char" == $'\x7f' || "$char" == $'\b' ]]; then
      if [[ -n "$password" ]]; then
        password="${password%?}"
        printf '\b \b'
      fi
    else
      password+="$char"
      printf '*'
    fi
  done
  printf '\n'
  printf -v "$__var" '%s' "$password"
}

while true; do
  read_secret "Password for '${PI_USER}': " PI_PASS
  if [[ -z "$PI_PASS" ]]; then
    echo "Warning: password cannot be empty. Please set a custom password."
    continue
  fi
  if [[ "$PI_PASS" == "$PI_USER" ]]; then
    echo "Warning: password should not match the username '${PI_USER}'. Please choose another."
    continue
  fi
  read_secret "Retype password for '${PI_USER}': " PI_PASS_CONFIRM
  if [[ "$PI_PASS" != "$PI_PASS_CONFIRM" ]]; then
    echo "Warning: passwords do not match. Please start over."
    continue
  fi
  unset PI_PASS_CONFIRM
  break
done

read -rp "Wi-Fi SSID: " WIFI_SSID
WIFI_SSID="$(trim "$WIFI_SSID")"
if [[ -z "$WIFI_SSID" ]]; then
  echo "Error: Wi-Fi SSID cannot be empty."
  exit 1
fi

read_secret "Wi-Fi Password (leave empty for open network): " WIFI_PASS
if [[ -z "$WIFI_PASS" ]]; then
  echo "Warning: no Wi-Fi password entered."
  read_secret "Press Enter again for an open network, or type the password now: " WIFI_PASS
fi

read -rp "Static IP for Pi (default: 10.42.0.50): " STATIC_IP
STATIC_IP="$(trim "${STATIC_IP:-10.42.0.50}")"
STATIC_IP="${STATIC_IP:-10.42.0.50}"

DEFAULT_GW="$(echo "$STATIC_IP" | awk -F. '{print $1"."$2"."$3".1"}')"
read -rp "Gateway IP (default: ${DEFAULT_GW}): " GATEWAY_IP
GATEWAY_IP="$(trim "${GATEWAY_IP:-$DEFAULT_GW}")"
GATEWAY_IP="${GATEWAY_IP:-$DEFAULT_GW}"

DEFAULT_REG="$(python3 - << 'PY'
import os
from pathlib import Path

tz = ""
localtime = Path("/etc/localtime")
if localtime.is_symlink():
    target = str(os.readlink(localtime))
    if "zoneinfo/" in target:
        tz = target.split("zoneinfo/", 1)[1]
if not tz and Path("/etc/timezone").exists():
    tz = Path("/etc/timezone").read_text(encoding="utf-8", errors="ignore").strip()

code = "00"
for tab in ("/usr/share/zoneinfo/zone1970.tab", "/usr/share/zoneinfo/zone.tab"):
    tp = Path(tab)
    if not tp.exists():
        continue
    for line in tp.read_text(encoding="utf-8", errors="ignore").splitlines():
        if not line or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) >= 3 and cols[2] == tz:
            code = cols[0].split(",")[0].upper()
            break
    if code != "00":
        break

print(code)
PY
)"
read -rp "Wi-Fi regulatory domain (2-letter code, default: ${DEFAULT_REG}): " REG_DOMAIN
REG_DOMAIN="$(trim "${REG_DOMAIN:-$DEFAULT_REG}")"
REG_DOMAIN="${REG_DOMAIN:-$DEFAULT_REG}"
REG_DOMAIN="${REG_DOMAIN^^}"

# Validate IPv4 addresses
python3 - "$STATIC_IP" "$GATEWAY_IP" << 'PY'
import ipaddress, sys
for label, val in [("Static IP", sys.argv[1]), ("Gateway IP", sys.argv[2])]:
    try:
        ipaddress.IPv4Address(val)
    except ValueError:
        sys.exit(f"Error: invalid {label}: {val}")
PY

# --- Optional Raspberry Pi hardware peripherals (disabled by default) --------
ask_yn() {
  local prompt="$1"
  local reply=""
  read -rp "$prompt [y/N]: " reply
  reply="$(trim "$reply")"
  [[ "${reply^^}" == "Y" || "${reply^^}" == "YES" ]]
}

ENABLE_UART=0
ENABLE_I2C=0
ENABLE_SPI=0
ENABLE_I2S=0
ENABLED_PERIPHERALS=()

echo ""
if ask_yn "Configure Raspberry Pi hardware peripherals (UART, I2C, SPI, I2S)?"; then
  if ask_yn "  Enable UART (GPIO 14/15 serial, disables serial console)?"; then
    ENABLE_UART=1
    ENABLED_PERIPHERALS+=("UART")
  fi
  if ask_yn "  Enable I2C (IMUs, OLEDs, sensors)?"; then
    ENABLE_I2C=1
    ENABLED_PERIPHERALS+=("I2C")
  fi
  if ask_yn "  Enable SPI (displays, ADCs, motor drivers)?"; then
    ENABLE_SPI=1
    ENABLED_PERIPHERALS+=("SPI")
  fi
  if ask_yn "  Enable I2S (digital audio, mics, amps)?"; then
    ENABLE_I2S=1
    ENABLED_PERIPHERALS+=("I2S")
  fi
fi

if [[ "${#ENABLED_PERIPHERALS[@]}" -gt 0 ]]; then
  PERIPHERAL_SUMMARY="$(IFS=', '; echo "${ENABLED_PERIPHERALS[*]}") (reboot once after first boot)"
else
  PERIPHERAL_SUMMARY="none (default)"
fi

# --- Final confirmation ------------------------------------------------------
echo ""
echo "================ SUMMARY ================"
echo "Image:       $IMAGE_PATH"
echo "Target:      $DEVICE  ($DEV_SIZE, ${DEV_TRAN:-unknown}, ${DEV_MODEL:-unknown})"
echo "Hostname:    $HOSTNAME"
echo "User:        $PI_USER (SSH key + password auth)"
if [[ -n "$WIFI_PASS" ]]; then
  echo "Wi-Fi SSID:  $WIFI_SSID (reg domain: $REG_DOMAIN)"
else
  echo "Wi-Fi SSID:  $WIFI_SSID (open network, reg domain: $REG_DOMAIN)"
fi
echo "Static IP:   $STATIC_IP/24 (gateway: $GATEWAY_IP)"
echo "Peripherals: $PERIPHERAL_SUMMARY"
echo "========================================="
echo "WARNING: ALL DATA ON $DEVICE WILL BE PERMANENTLY ERASED!"
read -rp "Type yes to continue: " CONFIRM
CONFIRM="$(trim "$CONFIRM")"
[[ "${CONFIRM^^}" == "YES" || "${CONFIRM^^}" == "Y" ]] || { echo "Aborted."; exit 1; }

# --- Ensure SSH key exists on host PC ----------------------------------------
if [[ ! -f "$HOME/.ssh/id_ed25519.pub" ]]; then
  echo "Generating SSH key ~/.ssh/id_ed25519..."
  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh"
  ssh-keygen -t ed25519 -N "" -f "$HOME/.ssh/id_ed25519"
fi
PUBKEY="$(cat "$HOME/.ssh/id_ed25519.pub")"

# --- Pre-build safely YAML-escaped cloud-init files in temp dir --------------
WORK_DIR="$(mktemp -d)"
MOUNT_DIR="$(mktemp -d)"
trap 'sudo umount "$MOUNT_DIR" 2>/dev/null || true; rmdir "$MOUNT_DIR" 2>/dev/null || true; rm -rf "$WORK_DIR"' EXIT

export PI_USER WIFI_SSID WIFI_PASS STATIC_IP GATEWAY_IP REG_DOMAIN HOSTNAME PI_PASS PUBKEY WORK_DIR
export ENABLE_UART ENABLE_I2C ENABLE_SPI ENABLE_I2S
python3 - << 'PY'
import json, os
from pathlib import Path

q = json.dumps  # JSON double-quoted strings are valid YAML 1.2 scalars

work = Path(os.environ["WORK_DIR"])
pi_user = os.environ["PI_USER"]
ssid = os.environ["WIFI_SSID"]
wifi_pass = os.environ["WIFI_PASS"]
static_ip = os.environ["STATIC_IP"]
gw = os.environ["GATEWAY_IP"]
reg = os.environ["REG_DOMAIN"]
hostname = os.environ["HOSTNAME"]
pi_pass = os.environ["PI_PASS"]
pubkey = os.environ["PUBKEY"]
enable_uart = os.environ["ENABLE_UART"] == "1"
enable_i2c = os.environ["ENABLE_I2C"] == "1"
enable_spi = os.environ["ENABLE_SPI"] == "1"
enable_i2s = os.environ["ENABLE_I2S"] == "1"

if wifi_pass:
    ap_block = f"""        {q(ssid)}:
          password: {q(wifi_pass)}"""
else:
    ap_block = f"        {q(ssid)}: {{}}"

network_config = f"""network:
  version: 2
  renderer: networkd
  ethernets:
    eth0:
      dhcp4: true
      optional: true
  wifis:
    wlan0:
      dhcp4: false
      optional: true
      regulatory-domain: {q(reg)}
      addresses:
        - {q(f"{static_ip}/24")}
      routes:
        - to: default
          via: {q(gw)}
      nameservers:
        addresses:
          - {q(gw)}
          - 8.8.8.8
      access-points:
{ap_block}
"""

peripheral_cmds: list[str] = []
cfg_entries: list[str] = []
if enable_uart:
    cfg_entries.append("enable_uart=1")
if enable_i2c:
    cfg_entries.append("dtparam=i2c_arm=on")
if enable_spi:
    cfg_entries.append("dtparam=spi=on")
if enable_i2s:
    cfg_entries.append("dtparam=i2s=on")

if cfg_entries:
    set_lines = "\n".join(
        f"      if grep -qE '^#?{entry.rsplit('=', 1)[0]}=' \"$CFG\"; then\n"
        f"        sed -i 's|^#\\?{entry.rsplit('=', 1)[0]}=.*|{entry}|' \"$CFG\"\n"
        f"      else\n"
        f"        echo '{entry}' >> \"$CFG\"\n"
        f"      fi"
        for entry in cfg_entries
    )
    uart_cmdline = ""
    if enable_uart:
        uart_cmdline = (
            '\n    if [ -f "$CMDLINE" ]; then\n'
            "      sed -i -E 's/console=(serial0|ttyAMA0),[0-9]+ ?//g' \"$CMDLINE\"\n"
            "    fi\n"
            "    systemctl disable --now serial-getty@ttyS0.service serial-getty@ttyAMA0.service || true"
        )
    peripheral_cmds.append(
        "  - |\n"
        '    CFG="/boot/firmware/config.txt"\n'
        '    CMDLINE="/boot/firmware/cmdline.txt"\n'
        '    [ -f "$CFG" ] || CFG="/boot/config.txt"\n'
        '    [ -f "$CMDLINE" ] || CMDLINE="/boot/cmdline.txt"\n'
        '    if [ -f "$CFG" ]; then\n'
        f"{set_lines}\n"
        "    fi"
        f"{uart_cmdline}"
    )

peripheral_block = ("\n" + "\n".join(peripheral_cmds)) if peripheral_cmds else ""

user_data = f"""#cloud-config
hostname: {q(hostname)}
manage_etc_hosts: true
users:
  - name: {q(pi_user)}
    groups: [adm, dialout, sudo, video, plugdev, netdev]
    shell: /bin/bash
    sudo: ALL=(ALL:ALL) ALL
    lock_passwd: false
    plain_text_passwd: {q(pi_pass)}
    ssh_authorized_keys:
      - {q(pubkey)}
ssh_pwauth: true
bootcmd:
  - systemctl enable --no-reload systemd-networkd || true
package_update: true
packages:
  - avahi-daemon
  - curl
  - git
  - iw
runcmd:
  - |
    if [ ! -f /swapfile ]; then
      fallocate -l 2G /swapfile
      chmod 600 /swapfile
      mkswap /swapfile
      swapon /swapfile
    fi
  - grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  - systemctl disable --now ModemManager multipathd snapd.service snapd.socket snapd.seeded.service apt-daily.timer apt-daily-upgrade.timer || true
  - systemctl mask ModemManager || true{peripheral_block}
"""

(work / "network-config").write_text(network_config, encoding="utf-8")
(work / "user-data").write_text(user_data, encoding="utf-8")

# Validate YAML if PyYAML is available
try:
    import yaml
    yaml.safe_load(network_config)
    yaml.safe_load(user_data)
    print("YAML syntax validated successfully.")
except ImportError:
    pass
PY

# --- Step 1: Unmount existing partitions -------------------------------------
echo ""
echo "[1/4] Unmounting existing partitions on $DEVICE..."
while read -r part; do
  sudo umount "$part" 2>/dev/null || true
done < <(lsblk -lno NAME "$DEVICE" | tail -n +2 | sed 's|^|/dev/|')

# --- Step 2: Flash image with live percentage bar & ETA ----------------------
echo "[2/4] Flashing image to $DEVICE..."

if [[ "$IMAGE_PATH" == *.xz ]]; then
  TOTAL_BYTES="$(xz --robot -l "$IMAGE_PATH" | awk '$1=="totals" {print $5}')"
else
  TOTAL_BYTES="$(stat -c%s "$IMAGE_PATH")"
fi

progress_bar() {
  python3 -c '
import sys, time

total = int(sys.argv[1]) if sys.argv[1].isdigit() else 0
written = 0
start = time.monotonic()
last_draw = 0.0
chunk_size = 4 * 1024 * 1024
bar_width = 30
out = sys.stdout.buffer
inp = sys.stdin.buffer

def fmt_eta(seconds: float) -> str:
    s = max(0, int(seconds))
    h, rem = divmod(s, 3600)
    m, sec = divmod(rem, 60)
    if h:
        return f"{h}h{m:02d}m{sec:02d}s"
    return f"{m}m{sec:02d}s"

def draw(force: bool = False) -> None:
    global last_draw
    now = time.monotonic()
    if not force and (now - last_draw) < 0.25:
        return
    last_draw = now
    elapsed = max(now - start, 1e-6)
    speed = written / elapsed
    if total > 0:
        pct = min(100.0, (written / total) * 100.0)
        filled = int(bar_width * pct / 100.0)
        bar = "#" * filled + "-" * (bar_width - filled)
        eta = fmt_eta((total - written) / speed) if speed > 0 else "--:--"
        line = (
            f"\r[{bar}] {pct:5.1f}% | "
            f"{written / 1e9:4.2f}/{total / 1e9:4.2f} GB | "
            f"{speed / 1e6:4.1f} MB/s | ETA {eta}   "
        )
    else:
        line = f"\r{written / 1e9:4.2f} GB written | {speed / 1e6:4.1f} MB/s   "
    sys.stderr.write(line)
    sys.stderr.flush()

try:
    while True:
        chunk = inp.read(chunk_size)
        if not chunk:
            break
        out.write(chunk)
        out.flush()
        written += len(chunk)
        draw()
    draw(force=True)
    sys.stderr.write("\n")
    sys.stderr.flush()
except BrokenPipeError:
    sys.stderr.write("\n")
    sys.exit(1)
' "$1"
}

# Warm up sudo credentials before launching the piped progress bar
sudo -v

if [[ "$IMAGE_PATH" == *.xz ]]; then
  xzcat "$IMAGE_PATH" | progress_bar "${TOTAL_BYTES:-0}" | sudo dd of="$DEVICE" bs=8M iflag=fullblock oflag=dsync status=none
else
  progress_bar "${TOTAL_BYTES:-0}" < "$IMAGE_PATH" | sudo dd of="$DEVICE" bs=8M iflag=fullblock oflag=dsync status=none
fi
sudo partprobe "$DEVICE"
sudo udevadm settle

# Handle /dev/sda1 vs /dev/mmcblk0p1 naming
BOOT_PART="${DEVICE}1"
if [[ "$DEVICE" == *"mmcblk"* || "$DEVICE" == *"nvme"* ]]; then
  BOOT_PART="${DEVICE}p1"
fi

if [[ ! -b "$BOOT_PART" ]]; then
  echo "Error: boot partition '$BOOT_PART' did not appear after flashing."
  exit 1
fi

# --- Step 3: Write cloud-init files ------------------------------------------
echo "[3/4] Writing cloud-init config to $BOOT_PART..."
sudo mount "$BOOT_PART" "$MOUNT_DIR"
sudo cp "$WORK_DIR/network-config" "$MOUNT_DIR/network-config"
sudo cp "$WORK_DIR/user-data" "$MOUNT_DIR/user-data"
sync

# --- Step 4: Unmount and eject -----------------------------------------------
echo "[4/4] Unmounting and ejecting $DEVICE..."
sudo umount "$MOUNT_DIR"
sudo eject "$DEVICE" 2>/dev/null || true

# Clear stale SSH host key for this static IP
ssh-keygen -R "$STATIC_IP" >/dev/null 2>&1 || true

echo ""
echo "Done! Next steps:"
echo "  1. Ensure the Wi-Fi network '${WIFI_SSID}' is powered ON and in range."
echo "  2. Insert the flashed media into the Raspberry Pi and power it on."
echo "  3. Wait 2-3 minutes for first-boot cloud-init setup."
echo "  4. Connect with: ssh ${PI_USER}@${STATIC_IP}"
echo "     (or mDNS:     ssh ${PI_USER}@${HOSTNAME}.local)"
