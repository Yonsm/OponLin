#!/usr/bin/env bash
# ============================================================
#  OponLin setup.sh - Universal Debian/Ubuntu post-install
#    LinO (Optane/Small) : common + flash-friendly + volatile journal + optional overlayroot
#    LinW (VMware VM)    : common + open-vm-tools + no-sleep/no-blank
#    LinS (Standard/VPS) : common only
#  Run as root (or via sudo). Args: -y/--yes, --mode LinO|LinW|LinS
# ============================================================
set -euo pipefail

AUTO=0
MODE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes) AUTO=1; shift ;;
    --mode) MODE="${2:-}"; shift 2 ;;
    --mode=*) MODE="${1#*=}"; shift ;;
    -h|--help)
      echo "Usage: sudo ./setup.sh [-y|--yes] [--mode LinO|LinW|LinS]"
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  echo "Please run as root (e.g. sudo ./setup.sh)." >&2
  exit 1
fi

SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_NOW="$(hostname -s 2>/dev/null || echo LinS)"
[[ -z "$MODE" ]] && MODE="$HOST_NOW"
MODE_LC="$(printf '%s' "$MODE" | tr '[:upper:]' '[:lower:]')"

# Defaults (replaced by build.sh when packaged, or overridden by config.env)
LIN_USER="__USER__"
LIN_FULLNAME="__FULLNAME__"
LIN_TZ="__TZ__"
LIN_MIRROR="__MIRROR__"
[[ "$LIN_USER" == "__USER__" ]] && LIN_USER="${SUDO_USER:-admin}"
[[ "$LIN_FULLNAME" == "__FULLNAME__" ]] && LIN_FULLNAME="Yonsm"
[[ "$LIN_TZ" == "__TZ__" ]] && LIN_TZ="Asia/Shanghai"
[[ "$LIN_MIRROR" == "__MIRROR__" ]] && LIN_MIRROR=""

if [[ -f "$SD/config.env" ]]; then
  # shellcheck disable=SC1091
  source "$SD/config.env"
fi

# Detect OS (Debian / Ubuntu / apt-based)
OS_ID="unknown"
OS_VER=""
OS_CODENAME=""
if [[ -f /etc/os-release ]]; then
  # shellcheck disable=SC1091
  source /etc/os-release
  OS_ID="${ID:-unknown}"
  OS_VER="${VERSION_ID:-}"
  OS_CODENAME="${VERSION_CODENAME:-}"
fi
if ! command -v apt-get >/dev/null 2>&1; then
  echo "OponLin setup.sh currently supports apt-based distros (Debian/Ubuntu). Detected: $OS_ID" >&2
  exit 1
fi

BACKUP_DIR="/var/backups/oponlin"
backup_once() {
  local src="$1"
  [[ -f "$src" ]] || return 0
  mkdir -p "$BACKUP_DIR"
  local dst
  dst="$BACKUP_DIR/$(echo "${src#/}" | tr '/' '_').orig"
  [[ -f "$dst" ]] || cp -p "$src" "$dst"
}

SKIP_ASK="$AUTO"
ask() {
  local var="$1" title="$2" pro="$3" con="$4" def="$5" ans=""
  printf -v "$var" '%s' "$def"
  [[ "$SKIP_ASK" == "1" ]] && return 0
  echo
  echo "$title"
  echo "   + Pro: $pro"
  echo "   - Con: $con"
  if [[ "$def" == "Y" ]]; then
    read -r -p "   Apply? [Y/n/a]: " ans || true
  else
    read -r -p "   Apply? [y/N/a]: " ans || true
  fi
  ans="${ans// /}"
  case "${ans:0:1}" in
    y|Y) printf -v "$var" 'Y' ;;
    n|N) printf -v "$var" 'N' ;;
    a|A) SKIP_ASK=1 ;;
  esac
}

ask_choice() {
  local var="$1" title="$2" pro="$3" con="$4" choices="$5" def="$6" ans=""
  printf -v "$var" '%s' "$def"
  [[ "$SKIP_ASK" == "1" ]] && return 0
  echo
  echo "$title"
  echo "   + Pro: $pro"
  echo "   - Con: $con"
  read -r -p "   Choose [$choices] (default: $def, or 'a' for remaining defaults): " ans || true
  ans="$(printf '%s' "${ans// /}" | tr '[:upper:]' '[:lower:]')"
  [[ -z "$ans" ]] && return 0
  if [[ "$ans" == "a" ]]; then
    SKIP_ASK=1
    return 0
  fi
  if [[ ",$choices," == *",$ans,"* ]]; then
    printf -v "$var" '%s' "$ans"
  fi
}

echo "Machine: $HOST_NOW (Mode: $MODE, OS: $OS_ID $OS_VER $OS_CODENAME, Arch: $(uname -m))"
[[ "$SKIP_ASK" == "0" ]] && echo "Press Enter for default, y/n to choose, or a to accept all remaining defaults."

DEF_MIRROR="N"
[[ -n "$LIN_MIRROR" ]] && DEF_MIRROR="Y"
DEF_VOLATILE="N"
[[ "$MODE_LC" == "lino" ]] && DEF_VOLATILE="Y"
DEF_VMTOOLS="N"
[[ "$MODE_LC" == "linw" ]] && DEF_VMTOOLS="Y"
DEF_DESKTOP="none"
[[ "$MODE_LC" == "linw" ]] && DEF_DESKTOP="kde"
DEF_NOSLEEP="N"
[[ "$MODE_LC" == "linw" || "$MODE_LC" == "lino" ]] && DEF_NOSLEEP="Y"
DEF_NO_AUTO_UPG="Y"
[[ "$MODE_LC" == "lins" ]] && DEF_NO_AUTO_UPG="N"

PHYS_NIC_COUNT=0
for nic in /sys/class/net/*; do
  [[ -e "$nic/device" && ! -d "$nic/wireless" ]] && PHYS_NIC_COUNT=$((PHYS_NIC_COUNT + 1))
done
DEF_BRIDGE="N"
[[ "$MODE_LC" == "lino" && "$PHYS_NIC_COUNT" -ge 2 ]] && DEF_BRIDGE="Y"

ask OPT_SUDO        "1) Passwordless sudo + SSH key setup (authorized_keys)" "Zero password friction for admin automation" "Lower local privilege barrier on shared hosts" Y
ask OPT_SSH_KEYONLY "1b) Harden SSH (disable root login & password auth when key exists)" "Blocks SSH password brute-force via sshd_config.d drop-in" "Locks out password SSH if your private key is lost" N
ask OPT_BASE        "2) Timezone ($LIN_TZ) + basic CLI toolkit (curl/git/vim/htop/tmux/jq/rg/fd/ncdu/rsync)" "Ready-to-use ops environment" "Adds ~60-120MB packages" Y
ask OPT_MIRROR      "3) Switch APT mirror (${LIN_MIRROR:-official})" "Faster package downloads in China" "Overwrites default mirror URLs (originals backed up)" "$DEF_MIRROR"
ask OPT_SYSCTL      "4) Sysctl tuning (BBR + fq, inotify watches, lower swappiness)" "Better TCP throughput and dev ergonomics" "Modifies kernel network defaults" Y
ask OPT_NOSLEEP     "4b) Disable sleep/suspend & console blanking (consoleblank=0)" "Prevents VM/server sleep interrupts and black console" "Higher idle power on battery laptops" "$DEF_NOSLEEP"
ask OPT_JOURNAL     "5) Cap systemd-journald size (64MB; volatile on LinO)" "Prevents log bloat and SSD writes" "Shorter persistent log retention" Y
ask OPT_BLOAT       "6) Disable unused background services (bluetooth/cups/avahi/ModemManager)" "Lower RAM and fewer idle processes" "Disables printing, mDNS, Bluetooth if used" Y
ask OPT_FLASH       "7) Flash/small-disk optimizations (disable swap)" "Reduces writes on Optane/eMMC/SD drives" "Higher OOM risk on low-RAM hosts" "$DEF_VOLATILE"
ask OPT_OVERLAY     "7b) Enable overlayroot read-only root (tmpfs overlay, like WinO UWF)" "Protects root disk from writes; clean state on reboot" "All root changes are lost on reboot until disabled" N
ask OPT_BRIDGE      "7c) Bridge all wired NICs into br0 (detected ${PHYS_NIC_COUNT} wired NICs, switch/AP bridge via systemd-networkd)" "Turns multi-port boxes (e.g. N5105) into a transparent L2 switch/bridge with DHCP on br0" "Takes effect after reboot; replaces /etc/network/interfaces wired config" "$DEF_BRIDGE"
ask_choice OPT_DESKTOP "8) Optional Desktop Environment (none / xfce / kde)" "XFCE (~1.2GB, ultra-light); KDE (~2.5GB, native 150% scaling)" "Adds GUI disk/RAM footprint vs headless (~0MB)" "none,xfce,kde" "$DEF_DESKTOP"
OPT_GUI_ZH="N"
OPT_BROWSER="N"
OPT_AUTOLOGIN="N"
if [[ "$OPT_DESKTOP" != "none" ]]; then
  ask OPT_AUTOLOGIN "8a) Auto-login GUI as $LIN_USER (X11 session on KDE + disable KDE lock/screen blanking)" "Matches WinW zero-login desktop experience and stable VMware clipboard" "Skips graphical login password prompt" Y
  ask OPT_GUI_ZH    "8b) Chinese Locale/UI + Fonts + Fcitx5 IME (zh_CN.UTF-8 + fonts-noto-cjk + fcitx5-chinese-addons)" "Full Chinese desktop/browser UI, clean CJK rendering and ready-to-use Pinyin IME" "Adds ~200-300MB disk" Y
  ask OPT_BROWSER   "8c) Install Chromium Browser" "Ready-to-use GUI web browser from official Debian repo" "Adds ~350-450MB disk" Y
fi
ask OPT_VMTOOLS     "8d) Install open-vm-tools (+ desktop extras if GUI enabled)" "Clean shutdown, IP reporting, clipboard and display resize" "Unnecessary on physical hardware" "$DEF_VMTOOLS"
ask OPT_NO_UU       "9) Disable unattended-upgrades" "Prevents surprise background apt locks/reboots" "No automatic security patches" "$DEF_NO_AUTO_UPG"
ask OPT_UFW         "10) Enable UFW firewall (allow OpenSSH only)" "Blocks unsolicited inbound traffic" "May block LAN/dev service ports until allowed" N
ask_choice OPT_CONTAINER "11) Optional Container Runtime (none / docker / podman)" "docker (~400MB, standard ecosystem); podman (~250MB, daemonless)" "Adds disk/runtime footprint if containers are not needed" "none,docker,podman" "none"
ask OPT_UPGRADE     "12) Run apt full-upgrade and clean apt cache" "Up-to-date packages and reclaimed cache" "Requires internet and takes 1-3 min" Y

echo
echo "Plan: Sudo=$OPT_SUDO KeyOnly=$OPT_SSH_KEYONLY Base=$OPT_BASE Mirror=$OPT_MIRROR Sysctl=$OPT_SYSCTL NoSleep=$OPT_NOSLEEP"
echo "      Journal=$OPT_JOURNAL Bloat=$OPT_BLOAT Flash=$OPT_FLASH Overlay=$OPT_OVERLAY Bridge=$OPT_BRIDGE Desktop=$OPT_DESKTOP AutoLogin=$OPT_AUTOLOGIN GuiZh=$OPT_GUI_ZH Browser=$OPT_BROWSER VMTools=$OPT_VMTOOLS NoUU=$OPT_NO_UU UFW=$OPT_UFW Container=$OPT_CONTAINER Upgrade=$OPT_UPGRADE"

export DEBIAN_FRONTEND=noninteractive

# [1/12] Passwordless sudo + SSH keys + optional SSH hardening drop-in
echo
echo "[1/12] Sudo + SSH ($OPT_SUDO / KeyOnly=$OPT_SSH_KEYONLY)"
USER_AUTH_KEYS=""
if [[ "$OPT_SUDO" == "Y" && -n "$LIN_USER" ]] && id "$LIN_USER" >/dev/null 2>&1; then
  echo "$LIN_USER ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-oponlin
  chmod 0440 /etc/sudoers.d/90-oponlin
  USER_HOME="$(getent passwd "$LIN_USER" | cut -d: -f6)"
  USER_AUTH_KEYS="$USER_HOME/.ssh/authorized_keys"
  if [[ -f "$SD/authorized_keys" ]]; then
    mkdir -p "$USER_HOME/.ssh"
    cp "$SD/authorized_keys" "$USER_AUTH_KEYS"
    chmod 700 "$USER_HOME/.ssh"
    chmod 600 "$USER_AUTH_KEYS"
    chown -R "$LIN_USER:$LIN_USER" "$USER_HOME/.ssh"
  fi
fi

# [2/12] APT mirror (optional, idempotent with backups outside /etc/apt)
echo "[2/12] APT mirror ($OPT_MIRROR)"
if [[ "$OPT_MIRROR" == "Y" && -n "$LIN_MIRROR" ]]; then
  MIRROR_BASE="${LIN_MIRROR%/}"
  if [[ "$OS_ID" == "debian" ]]; then
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources /etc/apt/mirrors/debian.list /etc/apt/mirrors/debian-security.list; do
      if [[ -f "$f" ]]; then
        backup_once "$f"
        sed -i -E "s|https?://(deb|security)\.debian\.org|${MIRROR_BASE}|g" "$f"
      fi
    done
  elif [[ "$OS_ID" == "ubuntu" ]]; then
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/ubuntu.sources; do
      if [[ -f "$f" ]]; then
        backup_once "$f"
        sed -i -E "s|https?://([a-z0-9-]+\.)?(archive|security|ports)\.ubuntu\.com|${MIRROR_BASE}|g" "$f"
      fi
    done
  fi
fi

# [3/12] Timezone + base CLI tools + SSH drop-in
echo "[3/12] Timezone + base CLI toolkit ($OPT_BASE)"
if [[ "$OPT_BASE" == "Y" ]]; then
  if command -v timedatectl >/dev/null 2>&1 && [[ -f "/usr/share/zoneinfo/$LIN_TZ" ]]; then
    timedatectl set-timezone "$LIN_TZ" >/dev/null 2>&1 || true
  fi
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends \
    ca-certificates curl wget git vim htop tmux jq ripgrep fd-find ncdu iproute2 dnsutils net-tools gnupg unzip rsync openssh-server >/dev/null
  systemctl enable --now ssh >/dev/null 2>&1 || systemctl enable --now sshd >/dev/null 2>&1 || true
fi

if [[ "$OPT_SSH_KEYONLY" == "Y" && -d /etc/ssh ]]; then
  mkdir -p /etc/ssh/sshd_config.d
  if [[ -n "$USER_AUTH_KEYS" && -s "$USER_AUTH_KEYS" ]]; then
    cat << 'EOF' > /etc/ssh/sshd_config.d/90-oponlin.conf
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication no
EOF
    systemctl reload ssh >/dev/null 2>&1 || systemctl reload sshd >/dev/null 2>&1 || true
  else
    echo "  [WARN] Skipped PasswordAuthentication=no because $USER_AUTH_KEYS is missing or empty."
  fi
fi

# [4/12] Sysctl tuning + no-sleep / no-console-blank
echo "[4/12] Sysctl ($OPT_SYSCTL) + NoSleep ($OPT_NOSLEEP)"
if [[ "$OPT_SYSCTL" == "Y" ]]; then
  cat << 'EOF' > /etc/sysctl.d/90-oponlin.conf
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
fs.inotify.max_user_watches = 524288
vm.swappiness = 10
EOF
  sysctl --system >/dev/null 2>&1 || true
fi

if [[ "$OPT_NOSLEEP" == "Y" ]]; then
  systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1 || true
  if [[ -f /etc/default/grub ]] && ! grep -q 'consoleblank=0' /etc/default/grub; then
    backup_once /etc/default/grub
    sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT="[^"]*)"/\1 consoleblank=0"/' /etc/default/grub
    command -v update-grub >/dev/null 2>&1 && update-grub >/dev/null 2>&1 || true
  fi
fi

# [5/12] Journald cap
echo "[5/12] Journald limits ($OPT_JOURNAL)"
if [[ "$OPT_JOURNAL" == "Y" ]]; then
  mkdir -p /etc/systemd/journald.conf.d
  if [[ "$OPT_FLASH" == "Y" ]]; then
    cat << 'EOF' > /etc/systemd/journald.conf.d/90-oponlin.conf
[Journal]
Storage=volatile
RuntimeMaxUse=32M
EOF
  else
    cat << 'EOF' > /etc/systemd/journald.conf.d/90-oponlin.conf
[Journal]
SystemMaxUse=64M
RuntimeMaxUse=32M
EOF
  fi
  systemctl restart systemd-journald >/dev/null 2>&1 || true
fi

# [6/12] Disable unused services
echo "[6/12] Disable unused services ($OPT_BLOAT)"
if [[ "$OPT_BLOAT" == "Y" ]]; then
  for svc in bluetooth cups cups-browsed avahi-daemon ModemManager; do
    if systemctl list-unit-files "${svc}.service" >/dev/null 2>&1; then
      systemctl disable --now "${svc}.service" >/dev/null 2>&1 || true
    fi
  done
fi

# [7/12] Flash / small-disk optimization + optional overlayroot
echo "[7/12] Flash ($OPT_FLASH) + OverlayRoot ($OPT_OVERLAY)"
if [[ "$OPT_FLASH" == "Y" ]]; then
  swapoff -a >/dev/null 2>&1 || true
  if [[ -f /etc/fstab ]]; then
    backup_once /etc/fstab
    sed -i -E 's|^([^#].*[[:space:]]+swap[[:space:]].*)|# \1|' /etc/fstab
  fi
  echo "  Tip: add 'noatime' to root mount options in /etc/fstab if using SD/Optane/eMMC."
fi

if [[ "$OPT_OVERLAY" == "Y" ]]; then
  apt-get update -qq
  if apt-get install -y -qq overlayroot >/dev/null 2>&1; then
    backup_once /etc/overlayroot.conf
    echo 'overlayroot="tmpfs:swap=1,recurse=0"' > /etc/overlayroot.local.conf
    echo "  overlayroot configured (takes effect after reboot)."
  else
    echo "  [WARN] overlayroot package unavailable in current APT repos; skipped."
  fi
fi

if [[ "$OPT_BRIDGE" == "Y" ]]; then
  echo "  Configuring multi-NIC L2 bridge br0 via systemd-networkd (effective after reboot)..."
  mkdir -p /etc/systemd/network
  cat << 'EOF' > /etc/systemd/network/10-br0.netdev
[NetDev]
Name=br0
Kind=bridge

[Bridge]
STP=yes
EOF
  cat << 'EOF' > /etc/systemd/network/20-br0-ports.network
[Match]
Type=ether
Name=!br* !docker* !veth* !virbr* !tailscale* !wg* !lo

[Network]
Bridge=br0
EOF
  cat << 'EOF' > /etc/systemd/network/30-br0.network
[Match]
Name=br0

[Network]
DHCP=yes
EOF
  if [[ -f /etc/network/interfaces ]]; then
    backup_once /etc/network/interfaces
    cat << 'EOF' > /etc/network/interfaces
# Managed by OponLin (systemd-networkd br0 bridge; original backed up in /var/backups/oponlin)
source /etc/network/interfaces.d/*
auto lo
iface lo inet loopback
EOF
  fi
  systemctl enable systemd-networkd >/dev/null 2>&1 || true
  systemctl disable networking >/dev/null 2>&1 || true
fi

# [8/12] Optional Desktop Environment + VMware Tools
echo "[8/12] Desktop ($OPT_DESKTOP / AutoLogin=$OPT_AUTOLOGIN / GuiZh=$OPT_GUI_ZH / Browser=$OPT_BROWSER) + open-vm-tools ($OPT_VMTOOLS)"
if [[ "$OPT_DESKTOP" != "none" ]]; then
  apt-get update -qq
  if [[ "$OPT_DESKTOP" == "xfce" ]]; then
    apt-get install -y -qq --no-install-recommends \
      xorg lightdm xfce4 xfce4-terminal mousepad thunar-archive-plugin dbus-x11 >/dev/null
    systemctl set-default graphical.target >/dev/null 2>&1 || true
    if [[ "$OPT_AUTOLOGIN" == "Y" && -n "$LIN_USER" ]]; then
      mkdir -p /etc/lightdm/lightdm.conf.d
      cat << EOF > /etc/lightdm/lightdm.conf.d/90-oponlin.conf
[Seat:*]
autologin-user=$LIN_USER
autologin-user-timeout=0
EOF
    fi
  elif [[ "$OPT_DESKTOP" == "kde" ]]; then
    apt-get install -y -qq --no-install-recommends \
      xorg sddm kde-plasma-desktop kwin-x11 systemsettings kscreen dolphin konsole kate plasma-nm >/dev/null
    systemctl set-default graphical.target >/dev/null 2>&1 || true
    if [[ "$OPT_AUTOLOGIN" == "Y" && -n "$LIN_USER" ]]; then
      KDE_SESSION="plasma"
      [[ -f /usr/share/xsessions/plasmax11.desktop ]] && KDE_SESSION="plasmax11"
      mkdir -p /etc/sddm.conf.d
      cat << EOF > /etc/sddm.conf.d/90-oponlin.conf
[Autologin]
User=$LIN_USER
Session=$KDE_SESSION
EOF
    fi
    if [[ "$OPT_NOSLEEP" == "Y" && -n "$LIN_USER" ]] && id "$LIN_USER" >/dev/null 2>&1; then
      USER_HOME="$(getent passwd "$LIN_USER" | cut -d: -f6)"
      mkdir -p "$USER_HOME/.config"
      cat << 'EOF' > "$USER_HOME/.config/kscreenlockerrc"
[Daemon]
Autolock=false
LockOnResume=false
EOF
      cat << 'EOF' > "$USER_HOME/.config/powerdevilrc"
[AC][Display]
TurnOffDisplayWhenIdle=false
DimDisplayWhenIdle=false

[AC][SuspendAndShutdown]
AutoSuspendAction=0
EOF
      chown -R "$LIN_USER:$LIN_USER" "$USER_HOME/.config"
    fi
    if [[ -n "$LIN_USER" ]] && id "$LIN_USER" >/dev/null 2>&1; then
      USER_HOME="$(getent passwd "$LIN_USER" | cut -d: -f6)"
      mkdir -p /opt/oponlin "$USER_HOME/.config/autostart"
      cat << 'EOF' > /opt/oponlin/apply-kde-wallpaper.sh
#!/usr/bin/env bash
set -e
RC="$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc"
for _ in $(seq 1 30); do
  [[ -s "$RC" ]] && grep -q 'wallpaperplugin=' "$RC" && break
  sleep 1
done
[[ -s "$RC" ]] || exit 0
python3 - "$RC" << 'PY'
import re, sys
p = sys.argv[1]
with open(p, 'r', encoding='utf-8') as f:
    s = f.read()
ids = [m.group(1) for m in re.finditer(r'(?m)^\[Containments\]\[(\d+)\]\n(.*?)(?=\n\[|\Z)', s, re.S)
       if 'plugin=org.kde.plasma.folder' in m.group(2) or 'plugin=org.kde.desktopcontainment' in m.group(2)]
for cid in ids:
    pat = rf'(?ms)(^\[Containments\]\[{cid}\]\n.*?)(?=\n\[|\Z)'
    def repl(m):
        blk = m.group(1)
        return re.sub(r'(?m)^wallpaperplugin=.*', 'wallpaperplugin=org.kde.color', blk) if re.search(r'(?m)^wallpaperplugin=', blk) else blk.rstrip('\n') + '\nwallpaperplugin=org.kde.color'
    s = re.sub(pat, repl, s)
    sec = f'[Containments][{cid}][Wallpaper][org.kde.color][General]'
    if sec in s:
        s = re.sub(rf'(?ms)^\[Containments\]\[{cid}\]\[Wallpaper\]\[org\.kde\.color\]\[General\]\n.*?(?=\n\[|\Z)', f'{sec}\nColor=58,110,165\n', s)
    else:
        s = s.rstrip('\n') + f'\n\n{sec}\nColor=58,110,165\n'
m = re.search(r'(?m)^\[Containments\]\[(\d+)\]\[Applets\]\[(\d+)\]\n(?:[^\[]*?)plugin=org\.kde\.plasma\.icontasks\b', s)
if m:
    c, a = m.group(1), m.group(2)
    sec = f'[Containments][{c}][Applets][{a}][Configuration][General]'
    val = 'launchers=applications:systemsettings.desktop,preferred://filemanager,applications:org.kde.konsole.desktop,preferred://browser'
    if sec in s:
        if re.search(rf'(?ms)^\[Containments\]\[{c}\]\[Applets\]\[{a}\]\[Configuration\]\[General\]\n.*?^launchers=', s):
            s = re.sub(r'(?m)^launchers=.*', val, s)
        else:
            s = s.replace(sec, f'{sec}\n{val}', 1)
    else:
        s = s.rstrip('\n') + f'\n\n{sec}\n{val}\n'
with open(p, 'w', encoding='utf-8') as f:
    f.write(s)
PY
rm -f "$HOME/.config/autostart/oponlin-wallpaper.desktop"
systemctl --user restart plasma-plasmashell.service >/dev/null 2>&1 || true
EOF
      chmod +x /opt/oponlin/apply-kde-wallpaper.sh
      cat << 'EOF' > "$USER_HOME/.config/autostart/oponlin-wallpaper.desktop"
[Desktop Entry]
Type=Application
Name=OponLin Solid Blue Wallpaper
Exec=/opt/oponlin/apply-kde-wallpaper.sh
X-KDE-Autostart-Phase=2
OnlyShowIn=KDE;
EOF
      if [[ "$MODE_LC" == "linw" ]]; then
        if command -v kwriteconfig6 >/dev/null 2>&1; then
          su - "$LIN_USER" -c "kwriteconfig6 --file kdeglobals --group KScreen --key ScaleFactor 1.5" >/dev/null 2>&1 || true
          su - "$LIN_USER" -c "kwriteconfig6 --file kcmfonts --group General --key forceFontDPI 144" >/dev/null 2>&1 || true
        else
          cat << 'EOF' >> "$USER_HOME/.config/kdeglobals"

[KScreen]
ScaleFactor=1.5
EOF
          cat << 'EOF' > "$USER_HOME/.config/kcmfonts"
[General]
forceFontDPI=144
EOF
        fi
      fi
      chown -R "$LIN_USER:$LIN_USER" "$USER_HOME/.config"
    fi
  fi
  if [[ "$OPT_GUI_ZH" == "Y" ]]; then
    apt-get install -y -qq --no-install-recommends \
      locales fonts-noto-cjk fonts-noto-color-emoji fcitx5 fcitx5-chinese-addons \
      fcitx5-frontend-qt6 fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 im-config >/dev/null
    [[ "$OPT_DESKTOP" == "kde" ]] && apt-get install -y -qq --no-install-recommends kde-config-fcitx5 >/dev/null 2>&1 || true
    if [[ -f /etc/locale.gen ]]; then
      sed -i -E 's/^# *(zh_CN\.UTF-8 UTF-8)/\1/' /etc/locale.gen
      grep -q '^zh_CN\.UTF-8 UTF-8' /etc/locale.gen || echo 'zh_CN.UTF-8 UTF-8' >> /etc/locale.gen
      locale-gen >/dev/null 2>&1 || true
    fi
    command -v localectl >/dev/null 2>&1 && localectl set-locale LANG=zh_CN.UTF-8 >/dev/null 2>&1 || true
    command -v update-locale >/dev/null 2>&1 && update-locale LANG=zh_CN.UTF-8 LANGUAGE=zh_CN:en_US >/dev/null 2>&1 || true
    if [[ -n "$LIN_USER" ]] && id "$LIN_USER" >/dev/null 2>&1; then
      USER_HOME="$(getent passwd "$LIN_USER" | cut -d: -f6)"
      mkdir -p "$USER_HOME/.config/fcitx5"
      cat << 'EOF' > "$USER_HOME/.config/plasma-localerc"
[Formats]
LANG=zh_CN.UTF-8

[Translations]
LANGUAGE=zh_CN:en_US
EOF
      if [[ ! -f "$USER_HOME/.config/fcitx5/profile" ]]; then
        cat << 'EOF' > "$USER_HOME/.config/fcitx5/profile"
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=pinyin

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=pinyin
Layout=

[GroupOrder]
0=Default
EOF
      fi
      chown -R "$LIN_USER:$LIN_USER" "$USER_HOME/.config"
      if command -v im-config >/dev/null 2>&1; then
        su - "$LIN_USER" -c "im-config -n fcitx5" >/dev/null 2>&1 || true
      fi
    fi
  fi
  if [[ "$OPT_BROWSER" == "Y" ]]; then
    if apt-get install -y -qq --no-install-recommends chromium >/dev/null; then
      [[ "$OPT_GUI_ZH" == "Y" ]] && apt-get install -y -qq --no-install-recommends chromium-l10n >/dev/null 2>&1 || true
    else
      apt-get install -y -qq --no-install-recommends firefox-esr >/dev/null || true
    fi
  fi
fi

if [[ "$OPT_VMTOOLS" == "Y" ]]; then
  apt-get update -qq
  if [[ "$OPT_DESKTOP" != "none" ]] || dpkg -l xserver-xorg-core >/dev/null 2>&1 || dpkg -l gdm3 >/dev/null 2>&1; then
    apt-get install -y -qq open-vm-tools open-vm-tools-desktop >/dev/null
  else
    apt-get install -y -qq open-vm-tools >/dev/null
  fi
  systemctl enable --now open-vm-tools >/dev/null 2>&1 || true
fi

# [9/12] Unattended-upgrades
echo "[9/12] Disable unattended-upgrades ($OPT_NO_UU)"
if [[ "$OPT_NO_UU" == "Y" ]]; then
  systemctl disable --now unattended-upgrades apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || true
fi

# [10/12] UFW firewall
echo "[10/12] UFW firewall ($OPT_UFW)"
if [[ "$OPT_UFW" == "Y" ]]; then
  apt-get install -y -qq ufw >/dev/null
  ufw allow OpenSSH >/dev/null
  ufw --force enable >/dev/null
fi

# [11/12] Optional Container Runtime (none / docker / podman)
echo "[11/12] Container runtime ($OPT_CONTAINER)"
if [[ "$OPT_CONTAINER" == "docker" ]]; then
  if ! command -v docker >/dev/null 2>&1; then
    curl -fsSL https://get.docker.com | sh
  fi
  if [[ -n "$LIN_USER" ]] && id "$LIN_USER" >/dev/null 2>&1; then
    usermod -aG docker "$LIN_USER" >/dev/null 2>&1 || true
  fi
  mkdir -p /etc/docker
  if [[ ! -f /etc/docker/daemon.json ]]; then
    cat << 'EOF' > /etc/docker/daemon.json
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
    systemctl restart docker >/dev/null 2>&1 || true
  fi
elif [[ "$OPT_CONTAINER" == "podman" ]]; then
  apt-get update -qq
  apt-get install -y -qq --no-install-recommends podman podman-compose >/dev/null
fi

# [12/12] Upgrade + safe cleanup
echo "[12/12] Upgrade + cleanup ($OPT_UPGRADE)"
if [[ "$OPT_UPGRADE" == "Y" ]]; then
  apt-get update -qq
  apt-get full-upgrade -y -qq
  apt-get autoremove --purge -y -qq
fi
apt-get clean -qq
rm -rf /var/lib/apt/lists/* /var/log/installer
command -v fstrim >/dev/null 2>&1 && fstrim -av >/dev/null 2>&1 || true

echo
echo "Done. Reboot recommended if kernel, grub, overlayroot, or open-vm-tools updated."
