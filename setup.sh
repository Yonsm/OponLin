#!/usr/bin/env bash
# ============================================================
#  OponLin setup.sh - Universal Debian/Ubuntu post-install
#  Auto-detects VM environment (Thufur / VMware / physical),
#  root disk size, and wired NIC count; supports OPT_* environment variable overrides.
#  Auto-elevates via sudo -E when invoked as non-root.
#  Args: -y/--yes  --zh/--en
# ============================================================
set -euo pipefail
export OPONLIN_SETUP_RUNNING=1

AUTO=0
LANG_FORCE=""
for _arg in "$@"; do
  case "$_arg" in
    -y|--yes) AUTO=1 ;;
    --zh) LANG_FORCE="zh" ;;
    --en) LANG_FORCE="en" ;;
    -h|--help)
      echo "Usage: ./setup.sh [-y|--yes] [--zh|--en]"
      echo "       Override any option via env (e.g. OPT_DESKTOP=xfce OPT_OVERLAY=1 ./setup.sh -y)"
      exit 0
      ;;
    *) echo "Unknown argument: $_arg" >&2; exit 1 ;;
  esac
done

IS_ZH=0
_lang="${LC_ALL:-${LANG:-${LANGUAGE:-}}}"
[[ "$_lang" == zh* ]] && IS_ZH=1
[[ "$LANG_FORCE" == "zh" ]] && IS_ZH=1
[[ "$LANG_FORCE" == "en" ]] && IS_ZH=0
T() { (( IS_ZH )) && printf '%s' "$1" || printf '%s' "$2"; }

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
  if command -v sudo >/dev/null 2>&1; then
    exec sudo -E bash "$0" "$@"
  fi
  printf '%s\n' "$(T "请以 root 身份运行（例如 sudo ./setup.sh）。" "Please run as root (e.g. sudo ./setup.sh).")" >&2
  exit 1
fi

SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_NOW="$(hostname -s 2>/dev/null || echo Lin)"

# Config priority: CLI env > internal setup.env (from build.sh) > built-in defaults
_ENV_VARS=(LIN_HOST LIN_USER LIN_NAME LIN_TZ LIN_MIRROR)
while IFS= read -r _ov; do
  [[ -n "$_ov" ]] && _ENV_VARS+=("$_ov")
done < <(compgen -e OPT_ || true)

for _v in "${_ENV_VARS[@]}"; do
  if [[ "${!_v+x}" == "x" ]]; then
    printf -v "_ENV_SET_${_v}" '1'
    printf -v "_ENV_VAL_${_v}" '%s' "${!_v}"
  fi
done

load_env_file() {
  local f="$1" line k v
  [[ -f "$f" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -z "$line" || "$line" =~ ^[[:space:]]*# || "$line" != *=* ]] && continue
    k="${line%%=*}"
    v="${line#*=}"
    k="${k#"${k%%[![:space:]]*}"}"
    k="${k%"${k##*[![:space:]]}"}"
    [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    v="${v#"${v%%[![:space:]]*}"}"
    v="${v%"${v##*[![:space:]]}"}"
    [[ "$v" == \"*\" && "$v" == *\" && ${#v} -ge 2 ]] && v="${v:1:${#v}-2}"
    [[ "$v" == \'*\' && "$v" == *\' && ${#v} -ge 2 ]] && v="${v:1:${#v}-2}"
    export "$k=$v"
  done < "$f"
}

load_env_file "$SD/setup.env"
for _v in "${_ENV_VARS[@]}"; do
  _f="_ENV_SET_${_v}"
  if [[ -n "${!_f:-}" ]]; then
    _val="_ENV_VAL_${_v}"
    export "$_v=${!_val}"
  fi
done

LIN_USER="${LIN_USER:-${SUDO_USER:-admin}}"
if [[ -z "${_ENV_SET_LIN_USER:-}" ]] && ! id "$LIN_USER" >/dev/null 2>&1 && [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != "root" ]] && id "$SUDO_USER" >/dev/null 2>&1; then
  printf '[INFO] %s\n' "$(T "本地不存在用户 ${LIN_USER}，已自动切换为当前用户 ${SUDO_USER}。" "Local user '$LIN_USER' not found; using current user '$SUDO_USER'.")"
  LIN_USER="$SUDO_USER"
fi
LIN_NAME="${LIN_NAME:-$LIN_USER}"
LIN_TZ="${LIN_TZ:-Asia/Shanghai}"
LIN_MIRROR="${LIN_MIRROR:-}"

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

# Auto-detect virtualization platform (thufur / vmware / other / none)
VM_KIND="none"
VIRT_RAW="$(systemd-detect-virt 2>/dev/null || true)"
DMI_STR="$(cat /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name /sys/class/dmi/id/board_vendor 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
if [[ -d "$SD/thufur-tools" || "$DMI_STR" == *thufur* ]]; then
  VM_KIND="thufur"
elif [[ "$VIRT_RAW" == "vmware" || "$DMI_STR" == *vmware* ]]; then
  VM_KIND="vmware"
elif [[ -n "$VIRT_RAW" && "$VIRT_RAW" != "none" ]]; then
  VM_KIND="$VIRT_RAW"
fi
IS_VM=0
[[ "$VM_KIND" != "none" ]] && IS_VM=1

# Detect small root disk (<= 32 GiB on physical hardware, e.g. 16G Optane / eMMC / SD)
ROOT_GB=$(df -BG --output=size / 2>/dev/null | awk 'NR==2{gsub(/[^0-9]/,""); print $1}' || echo 0)
IS_SMALL_DISK=0
(( IS_VM == 0 && ROOT_GB > 0 && ROOT_GB <= 32 )) && IS_SMALL_DISK=1

# Detect overlayroot state: none / off / pending / disabling / on
OVERLAY_ACTIVE=0
[[ "$(findmnt -no FSTYPE / 2>/dev/null || true)" == "overlay" ]] && OVERLAY_ACTIVE=1
OVERLAY_PKG=0
dpkg -s overlayroot >/dev/null 2>&1 && OVERLAY_PKG=1
OVERLAY_CFG_FILE="/etc/overlayroot.local.conf"
(( OVERLAY_ACTIVE == 1 )) && [[ -d /media/root-ro/etc ]] && OVERLAY_CFG_FILE="/media/root-ro/etc/overlayroot.local.conf"
OVERLAY_CFG=""
[[ -f "$OVERLAY_CFG_FILE" ]] && OVERLAY_CFG="$(awk -F= '/^[[:space:]]*overlayroot[[:space:]]*=/{v=$2} END{gsub(/["'"'"'[:space:]]/,"",v); print v}' "$OVERLAY_CFG_FILE" 2>/dev/null || true)"
OVERLAY_ENABLED_CFG=0
[[ -n "$OVERLAY_CFG" && "$OVERLAY_CFG" != "disabled" && "$OVERLAY_CFG" != "device:dev=" ]] && OVERLAY_ENABLED_CFG=1
OVERLAY_STATE="none"
if (( OVERLAY_ACTIVE == 1 )); then
  if [[ -f "$OVERLAY_CFG_FILE" && "$OVERLAY_ENABLED_CFG" == "0" ]]; then
    OVERLAY_STATE="disabling"
  else
    OVERLAY_STATE="on"
  fi
elif (( OVERLAY_PKG == 1 )); then
  (( OVERLAY_ENABLED_CFG == 1 )) && OVERLAY_STATE="pending" || OVERLAY_STATE="off"
fi

# Detect wired physical NICs
PHYS_NIC_COUNT=0
for nic in /sys/class/net/*; do
  [[ -e "$nic/device" && ! -d "$nic/wireless" ]] && PHYS_NIC_COUNT=$((PHYS_NIC_COUNT + 1))
done

BACKUP_DIR="/var/backups/oponlin"
backup_once() {
  local src="$1"
  [[ -f "$src" ]] || return 0
  mkdir -p "$BACKUP_DIR"
  local dst
  dst="$BACKUP_DIR/$(echo "${src#/}" | tr '/' '_').orig"
  [[ -f "$dst" ]] || cp -p "$src" "$dst"
}

norm_yn() {
  local v
  v="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
  case "$v" in
    y|yes|1|true) echo "Y" ;;
    n|no|0|false) echo "N" ;;
    *) echo "" ;;
  esac
}

SKIP_ASK="$AUTO"
ask() {
  local var="$1" t_zh="$2" t_en="$3" p_zh="$4" p_en="$5" c_zh="$6" c_en="$7" def="$8" ans="" preset=""
  if [[ -n "${!var:-}" ]]; then
    preset="$(norm_yn "${!var}")"
    if [[ -n "$preset" ]]; then
      printf -v "$var" '%s' "$preset"
      return 0
    fi
  fi
  printf -v "$var" '%s' "$def"
  [[ "$SKIP_ASK" == "1" ]] && return 0
  echo
  printf '%s\n' "$(T "$t_zh" "$t_en")"
  [[ -n "$p_zh$p_en" ]] && printf '   + %s\n' "$(T "$p_zh" "$p_en")"
  [[ -n "$c_zh$c_en" ]] && printf '   ! %s\n' "$(T "$c_zh" "$c_en")"
  if [[ "$def" == "Y" ]]; then
    read -r -p "   $(T "是否应用？" "Apply?") [Y/n/a]: " ans || true
  else
    read -r -p "   $(T "是否应用？" "Apply?") [y/N/a]: " ans || true
  fi
  ans="${ans// /}"
  case "${ans:0:1}" in
    y|Y) printf -v "$var" 'Y' ;;
    n|N) printf -v "$var" 'N' ;;
    a|A) SKIP_ASK=1 ;;
  esac
}

ask_choice() {
  local var="$1" t_zh="$2" t_en="$3" p_zh="$4" p_en="$5" c_zh="$6" c_en="$7" choices="$8" def="$9" ans="" preset=""
  if [[ -n "${!var:-}" ]]; then
    preset="$(printf '%s' "${!var}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    if [[ ",$choices," == *",$preset,"* ]]; then
      printf -v "$var" '%s' "$preset"
      return 0
    fi
  fi
  printf -v "$var" '%s' "$def"
  [[ "$SKIP_ASK" == "1" ]] && return 0
  echo
  printf '%s\n' "$(T "$t_zh" "$t_en")"
  [[ -n "$p_zh$p_en" ]] && printf '   %s\n' "$(T "$p_zh" "$p_en")"
  [[ -n "$c_zh$c_en" ]] && printf '   ! %s\n' "$(T "$c_zh" "$c_en")"
  read -r -p "   $(T "请选择 [$choices]（默认: ${def}，输入 a 采纳剩余全部默认）: " "Choose [$choices] (default: $def, or 'a' for remaining defaults): ")" ans || true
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

case "$OVERLAY_STATE" in
  none)      OVERLAY_LABEL="$(T "未安装" "not installed")" ;;
  off)       OVERLAY_LABEL="$(T "已安装未启用" "installed, disabled")" ;;
  pending)   OVERLAY_LABEL="$(T "已安装待重启启用" "installed, pending reboot")" ;;
  disabling) OVERLAY_LABEL="$(T "已关闭，待重启生效" "disabled, pending reboot")" ;;
  on)        OVERLAY_LABEL="$(T "已启用（只读保护中）" "active (read-only)")" ;;
esac
printf '%s\n' "$(T "主机: $HOST_NOW (环境: vm=$VM_KIND, 系统: $OS_ID $OS_VER $OS_CODENAME, 架构: $(uname -m), 根盘: ${ROOT_GB}G, 网卡: $PHYS_NIC_COUNT, 只读根: $OVERLAY_LABEL)" "Machine: $HOST_NOW (Env: vm=$VM_KIND, OS: $OS_ID $OS_VER $OS_CODENAME, Arch: $(uname -m), Root: ${ROOT_GB}G, NICs: $PHYS_NIC_COUNT, overlayroot: $OVERLAY_LABEL)")"
if [[ "$OVERLAY_STATE" == "on" ]]; then
  printf '[WARN] %s\n' "$(T "根分区正处于 overlayroot 只读保护中，本轮修改重启后会丢失。" "Root filesystem is under overlayroot read-only protection; changes will be lost on reboot.")"
  printf '       %s\n' "$(T "维护步骤: 1) 直接切入底层根: sudo overlayroot-chroot  或  2) 写入 overlayroot=\"\" 到 /etc/overlayroot.local.conf 并重启 -> 重跑 setup.sh -> 恢复时删掉该行或设为 tmpfs:swap=1,recurse=0 并重启" "Steps: 1) Enter writable root via: sudo overlayroot-chroot  or  2) Set overlayroot=\"\" in /etc/overlayroot.local.conf & reboot -> re-run setup.sh -> restore tmpfs:swap=1,recurse=0 & reboot")"
  if [[ "$SKIP_ASK" == "0" && -t 0 ]]; then
    read -r -p "$(T "是否现在写入禁用配置并退出（需重启后生效）？[y/N]: " "Disable overlayroot in /etc/overlayroot.local.conf and exit (reboot required)? [y/N]: ")" _ov_dis || true
    if [[ "${_ov_dis:-}" =~ ^[Yy] ]]; then
      if command -v overlayroot-chroot >/dev/null 2>&1 && overlayroot-chroot sh -c 'printf "overlayroot=\"\"\n" > /etc/overlayroot.local.conf'; then
        printf '%s\n' "$(T "已写入底层根禁用配置，请重启后再运行 setup.sh。" "overlayroot disabled on underlying root. Please reboot, then re-run setup.sh.")"
        exit 0
      else
        printf '[WARN] %s\n' "$(T "通过 overlayroot-chroot 写入失败，请手动执行 sudo overlayroot-chroot 后修改 /etc/overlayroot.local.conf。" "Failed to write via overlayroot-chroot; run sudo overlayroot-chroot and edit /etc/overlayroot.local.conf manually.")" >&2
      fi
    fi
  fi
elif [[ "$OVERLAY_STATE" == "disabling" ]]; then
  printf '[WARN] %s\n' "$(T "overlayroot 已配置关闭，但重启前根分区仍为只读，请先重启后再运行 setup.sh。" "overlayroot is disabled in config, but still active until reboot. Reboot first, then re-run setup.sh.")"
fi
[[ "$SKIP_ASK" == "0" ]] && printf '%s\n' "$(T "回车采纳默认，输入 y/n 选择，输入 a 采纳剩余全部默认。" "Press Enter for default, y/n to choose, or a to accept all remaining defaults.")"

DEF_MIRROR="N"
[[ -n "$LIN_MIRROR" ]] && DEF_MIRROR="Y"
DEF_FLASH="Y"
DEF_VMTOOLS="N"
(( IS_VM == 1 )) && DEF_VMTOOLS="Y"
DEF_DESKTOP="none"
(( IS_VM == 1 )) && DEF_DESKTOP="kde"
DEF_NOSLEEP="N"
(( IS_VM == 1 || IS_SMALL_DISK == 1 )) && DEF_NOSLEEP="Y"
DEF_NO_AUTO_UPG="N"
(( IS_VM == 1 || IS_SMALL_DISK == 1 )) && DEF_NO_AUTO_UPG="Y"
DEF_BRIDGE="N"

DEF_SSH_KEYS="N"
[[ -f "$SD/authorized_keys" ]] && DEF_SSH_KEYS="Y"

ask OPT_SUDO \
  "1) 配置免密 sudo" "1) Passwordless sudo" \
  "" "" "" "" Y
ask OPT_SSH_KEYS \
  "1a) 写入 SSH 公钥（authorized_keys）" "1a) Install SSH public keys (authorized_keys)" \
  "" "" "" "" "$DEF_SSH_KEYS"
ask OPT_SSH_KEYONLY \
  "1b) 加固 SSH（存在公钥时禁用 root 与密码登录）" "1b) Harden SSH (disable root & password auth when key exists)" \
  "" "" \
  "私钥丢失后将无法密码登录 SSH" "Locks out password SSH if private key is lost" N
ask OPT_BASE \
  "2) 安装基础命令行工具集（curl/git/vim/htop/tmux/jq/rg/fd/ncdu/rsync）" "2) Install basic CLI toolkit (curl/git/vim/htop/tmux/jq/rg/fd/ncdu/rsync)" \
  "" "" "" "" Y
ask OPT_MIRROR \
  "3) 切换 APT 软件镜像源（${LIN_MIRROR:-官方源}）" "3) Switch APT mirror (${LIN_MIRROR:-official})" \
  "" "" "" "" "$DEF_MIRROR"
ask OPT_SYSCTL \
  "4) 内核参数调优（BBR + fq、inotify 监视数、swappiness=10）" "4) Sysctl tuning (BBR + fq, inotify watches, swappiness=10)" \
  "" "" "" "" Y
ask OPT_NOSLEEP \
  "4b) 禁用系统休眠/挂起与控制台息屏（consoleblank=0）" "4b) Disable sleep/suspend & console blanking (consoleblank=0)" \
  "" "" "" "" "$DEF_NOSLEEP"
ask OPT_JOURNAL \
  "5) 限制 systemd-journald 日志容量（64MB；内存模式 32MB）" "5) Cap systemd-journald size (64MB; 32MB in volatile mode)" \
  "" "" "" "" Y
ask OPT_BLOAT \
  "6) 禁用无用后台服务（bluetooth/cups/avahi/ModemManager）" "6) Disable unused services (bluetooth/cups/avahi/ModemManager)" \
  "" "" "" "" Y
ask OPT_FLASH \
  "7) 纯内存日志 + 关闭已有 swap（重启不保留日志）" "7) Volatile in-memory journald + disable any existing swap" \
  "" "" \
  "重启后不保留系统日志" "System logs are cleared on reboot" "$DEF_FLASH"
ask OPT_OVERLAY \
  "7b) 启用 overlayroot 内存只读根（tmpfs 叠加层，类似 Windows UWF）" "7b) Enable overlayroot read-only root (tmpfs overlay, like Windows UWF)" \
  "" "" \
  "关闭保护前对根分区的所有修改重启后会丢失" "All root changes are lost on reboot until disabled" N
if (( PHYS_NIC_COUNT >= 2 )) || [[ -n "${OPT_BRIDGE:-}" ]]; then
  ask OPT_BRIDGE \
    "7c) 将全部有线网口桥接为 br0（已检测到 ${PHYS_NIC_COUNT} 个有线口，systemd-networkd）" "7c) Bridge all wired NICs into br0 (${PHYS_NIC_COUNT} detected via systemd-networkd)" \
    "" "" \
    "重启后生效，并接管 /etc/network/interfaces 有线配置" "Takes effect after reboot; replaces wired interfaces config" "$DEF_BRIDGE"
else
  OPT_BRIDGE="N"
fi
ask_choice OPT_DESKTOP \
  "8) 可选桌面环境（none / kde / gnome / xfce / lxqt / cinnamon / mate / budgie）" "8) Desktop Environment (none / kde / gnome / xfce / lxqt / cinnamon / mate / budgie)" \
  "KDE（默认,~2.5GB,150%缩放）；GNOME（~2.0GB）；XFCE/LXQt（~1.0-1.2GB）；Cinnamon/MATE/Budgie（~1.5-1.8GB）" "KDE (default,~2.5GB,150% HiDPI); GNOME (~2.0GB); XFCE/LXQt (~1.0-1.2GB); Cinnamon/MATE/Budgie (~1.5-1.8GB)" \
  "" "" "none,kde,gnome,xfce,lxqt,cinnamon,mate,budgie" "$DEF_DESKTOP"
if [[ "$OPT_DESKTOP" != "none" ]]; then
  ask OPT_AUTOLOGIN \
    "8a) 桌面自动登录为 ${LIN_USER}（KDE 用 X11 会话 + 禁用锁屏/息屏）" "8a) Auto-login GUI as $LIN_USER (X11 on KDE + disable lock/blanking)" \
    "" "" "" "" Y
  ask OPT_GUI_ZH \
    "8b) 中文界面/字体与 Fcitx5 拼音输入法（zh_CN.UTF-8 + noto-cjk + fcitx5）" "8b) Chinese locale/fonts + Fcitx5 Pinyin IME" \
    "" "" "" "" Y
  if [[ "$OPT_GUI_ZH" == "Y" ]]; then
    ask OPT_SHUANGPIN \
      "8b2) 默认启用 Fcitx5 微软双拼输入法（替代全拼）" "8b2) Default to Fcitx5 Microsoft Shuangpin instead of full Pinyin" \
      "" "" "" "" N
  else
    OPT_SHUANGPIN="N"
  fi
  ask OPT_BROWSER \
    "8c) 安装 Chromium 浏览器" "8c) Install Chromium browser" \
    "" "" "" "" Y
else
  OPT_AUTOLOGIN="N"
  OPT_GUI_ZH="N"
  OPT_SHUANGPIN="N"
  OPT_BROWSER="N"
fi
VMTOOLS_ZH="open-vm-tools（开启桌面时含图形增强组件）"
VMTOOLS_EN="open-vm-tools (+ desktop extras if GUI enabled)"
if [[ "$VM_KIND" == "thufur" ]]; then
  VMTOOLS_ZH="Thufur Tools（不可用时自动回退 open-vm-tools）"
  VMTOOLS_EN="Thufur Tools (auto fallback to open-vm-tools)"
fi
ask OPT_VMTOOLS \
  "8d) 安装 $VMTOOLS_ZH" "8d) Install $VMTOOLS_EN" \
  "" "" "" "" "$DEF_VMTOOLS"
ask OPT_NO_UU \
  "9) 禁用 unattended-upgrades 自动更新" "9) Disable unattended-upgrades" \
  "" "" "" "" "$DEF_NO_AUTO_UPG"
ask OPT_UFW \
  "10) 启用 UFW 防火墙（仅放行 OpenSSH）" "10) Enable UFW firewall (allow OpenSSH only)" \
  "" "" \
  "未手动放行前会拦截局域网/开发服务端口" "Blocks LAN/dev ports until allowed" N
ask_choice OPT_CONTAINER \
  "11) 可选容器运行时（none / docker / podman）" "11) Container Runtime (none / docker / podman)" \
  "docker（~400MB）；podman（~250MB，无守护进程）" "docker (~400MB); podman (~250MB, daemonless)" \
  "" "" "none,docker,podman" "none"
ask OPT_UPGRADE \
  "12) 执行 apt full-upgrade 并清理软件包缓存" "12) Run apt full-upgrade and clean apt cache" \
  "" "" "" "" Y

echo
printf '%s\n' "$(T "执行计划：免密Sudo=$OPT_SUDO SSH公钥=$OPT_SSH_KEYS 禁密码SSH=$OPT_SSH_KEYONLY 基础工具=$OPT_BASE 换源=$OPT_MIRROR 内核调优=$OPT_SYSCTL 禁休眠=$OPT_NOSLEEP" "Plan: Sudo=$OPT_SUDO SshKeys=$OPT_SSH_KEYS KeyOnly=$OPT_SSH_KEYONLY Base=$OPT_BASE Mirror=$OPT_MIRROR Sysctl=$OPT_SYSCTL NoSleep=$OPT_NOSLEEP")"
printf '%s\n' "$(T "          日志限容=$OPT_JOURNAL 精简服务=$OPT_BLOAT 闪存优化=$OPT_FLASH 只读根=$OPT_OVERLAY 桥接=$OPT_BRIDGE 桌面=$OPT_DESKTOP 自动登录=$OPT_AUTOLOGIN 中文环境=$OPT_GUI_ZH 双拼=$OPT_SHUANGPIN 浏览器=$OPT_BROWSER VM工具=$OPT_VMTOOLS 禁自动更新=$OPT_NO_UU 防火墙=$OPT_UFW 容器=$OPT_CONTAINER 全量升级=$OPT_UPGRADE" "      Journal=$OPT_JOURNAL Bloat=$OPT_BLOAT Flash=$OPT_FLASH Overlay=$OPT_OVERLAY Bridge=$OPT_BRIDGE Desktop=$OPT_DESKTOP AutoLogin=$OPT_AUTOLOGIN GuiZh=$OPT_GUI_ZH Shuangpin=$OPT_SHUANGPIN Browser=$OPT_BROWSER VMTools=$OPT_VMTOOLS NoUU=$OPT_NO_UU UFW=$OPT_UFW Container=$OPT_CONTAINER Upgrade=$OPT_UPGRADE")"

export DEBIAN_FRONTEND=noninteractive

USER_HOME=""
[[ -n "$LIN_USER" ]] && id "$LIN_USER" >/dev/null 2>&1 && USER_HOME="$(getent passwd "$LIN_USER" | cut -d: -f6)"
USER_AUTH_KEYS="${USER_HOME:+$USER_HOME/.ssh/authorized_keys}"

APT_UPDATED=0
apt_update_once() {
  [[ "$APT_UPDATED" == "1" ]] && return 0
  apt-get update -qq
  APT_UPDATED=1
}
apt_install() {
  apt_update_once
  apt-get install -y -qq --no-install-recommends -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" "$@" >/dev/null
}

# [1/12] Passwordless sudo + SSH keys + optional SSH hardening drop-in
echo
printf '%s\n' "$(T "[1/12] 免密 Sudo ($OPT_SUDO) + SSH 公钥 ($OPT_SSH_KEYS) + 禁密码 SSH ($OPT_SSH_KEYONLY)" "[1/12] Sudo ($OPT_SUDO) + SshKeys ($OPT_SSH_KEYS) + KeyOnly ($OPT_SSH_KEYONLY)")"
if [[ "$OPT_SUDO" == "Y" && -n "$USER_HOME" ]]; then
  echo "$LIN_USER ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-oponlin
  chmod 0440 /etc/sudoers.d/90-oponlin
fi
if [[ "$OPT_SSH_KEYS" == "Y" && -n "$USER_HOME" && -f "$SD/authorized_keys" ]]; then
  mkdir -p "$USER_HOME/.ssh"
  cp "$SD/authorized_keys" "$USER_AUTH_KEYS"
  chmod 700 "$USER_HOME/.ssh"
  chmod 600 "$USER_AUTH_KEYS"
  chown -R "$LIN_USER:$LIN_USER" "$USER_HOME/.ssh"
fi

# [2/12] APT mirror (optional, idempotent with backups outside /etc/apt)
printf '%s\n' "$(T "[2/12] 切换 APT 镜像源 ($OPT_MIRROR)" "[2/12] APT mirror ($OPT_MIRROR)")"
if [[ "$OPT_MIRROR" == "Y" && -n "$LIN_MIRROR" ]]; then
  MIRROR_BASE="${LIN_MIRROR%/}"
  if [[ "$OS_ID" == "debian" ]]; then
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/debian.sources /etc/apt/mirrors/debian.list /etc/apt/mirrors/debian-security.list; do
      if [[ -f "$f" ]]; then
        backup_once "$f"
        sed -i -E "s#https?://(deb|security)\.debian\.org#${MIRROR_BASE}#g" "$f"
      fi
    done
  elif [[ "$OS_ID" == "ubuntu" ]]; then
    for f in /etc/apt/sources.list /etc/apt/sources.list.d/ubuntu.sources; do
      if [[ -f "$f" ]]; then
        backup_once "$f"
        sed -i -E "s#https?://([a-z0-9-]+\.)?(archive|security|ports)\.ubuntu\.com#${MIRROR_BASE}#g" "$f"
      fi
    done
  fi
fi

# [3/12] Timezone (always applied from config) + base CLI tools + SSH drop-in
if command -v timedatectl >/dev/null 2>&1 && [[ -f "/usr/share/zoneinfo/$LIN_TZ" ]]; then
  timedatectl set-timezone "$LIN_TZ" >/dev/null 2>&1 || true
fi
printf '%s\n' "$(T "[3/12] 时区与基础 CLI 工具 ($OPT_BASE)" "[3/12] Base CLI toolkit ($OPT_BASE)")"
if [[ "$OPT_BASE" == "Y" ]]; then
  apt_install ca-certificates curl wget git vim htop tmux jq ripgrep fd-find ncdu iproute2 dnsutils net-tools gnupg unzip rsync openssh-server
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
    printf '  [WARN] %s\n' "$(T "未找到有效的 ${USER_AUTH_KEYS}，已跳过禁用 SSH 密码登录。" "Skipped PasswordAuthentication=no because $USER_AUTH_KEYS is missing or empty.")"
  fi
fi

# [4/12] Sysctl tuning + no-sleep / no-console-blank
printf '%s\n' "$(T "[4/12] 内核网络调优 ($OPT_SYSCTL) + 禁用休眠 ($OPT_NOSLEEP)" "[4/12] Sysctl ($OPT_SYSCTL) + NoSleep ($OPT_NOSLEEP)")"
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
printf '%s\n' "$(T "[5/12] 限制 journald 日志容量 ($OPT_JOURNAL / 纯内存=$OPT_FLASH)" "[5/12] Journald limits ($OPT_JOURNAL / volatile=$OPT_FLASH)")"
if [[ "$OPT_FLASH" == "Y" ]]; then
  mkdir -p /etc/systemd/journald.conf.d
  cat << 'EOF' > /etc/systemd/journald.conf.d/90-oponlin.conf
[Journal]
Storage=volatile
RuntimeMaxUse=32M
EOF
  systemctl restart systemd-journald >/dev/null 2>&1 || true
elif [[ "$OPT_JOURNAL" == "Y" ]]; then
  mkdir -p /etc/systemd/journald.conf.d
  cat << 'EOF' > /etc/systemd/journald.conf.d/90-oponlin.conf
[Journal]
SystemMaxUse=64M
RuntimeMaxUse=32M
EOF
  systemctl restart systemd-journald >/dev/null 2>&1 || true
fi

# [6/12] Disable unused services
printf '%s\n' "$(T "[6/12] 禁用无用后台服务 ($OPT_BLOAT)" "[6/12] Disable unused services ($OPT_BLOAT)")"
if [[ "$OPT_BLOAT" == "Y" ]]; then
  for svc in bluetooth cups cups-browsed avahi-daemon ModemManager; do
    if systemctl list-unit-files "${svc}.service" >/dev/null 2>&1; then
      systemctl disable --now "${svc}.service" >/dev/null 2>&1 || true
    fi
  done
fi

# [7/12] Flash / small-disk optimization + optional overlayroot + optional br0 bridge
printf '%s\n' "$(T "[7/12] 闪存优化 ($OPT_FLASH) + 只读根 ($OPT_OVERLAY) + 网口桥接 ($OPT_BRIDGE)" "[7/12] Flash ($OPT_FLASH) + OverlayRoot ($OPT_OVERLAY) + Bridge ($OPT_BRIDGE)")"
if [[ "$OPT_FLASH" == "Y" ]]; then
  swapoff -a >/dev/null 2>&1 || true
  if [[ -f /etc/fstab ]]; then
    backup_once /etc/fstab
    sed -i -E 's|^([^#].*[[:space:]]+swap[[:space:]].*)|# \1|' /etc/fstab
  fi
  (( IS_VM == 0 )) && printf '  %s\n' "$(T "提示：若使用 SD 卡 / 傲腾 / eMMC，可在 /etc/fstab 根分区挂载选项中追加 noatime 减少写入。" "Tip: add 'noatime' to root mount options in /etc/fstab if using SD/Optane/eMMC.")"
fi

if [[ "$OPT_OVERLAY" == "Y" ]]; then
  if (( OVERLAY_ACTIVE == 1 )); then
    if [[ "$OVERLAY_STATE" == "disabling" ]] && command -v overlayroot-chroot >/dev/null 2>&1; then
      overlayroot-chroot sh -c 'echo '''overlayroot="tmpfs:swap=1,recurse=0"''' > /etc/overlayroot.local.conf' && printf '  %s\n' "$(T "已在底层根重新启用 overlayroot。" "overlayroot re-enabled on underlying root.")"
    else
      printf '  %s\n' "$(T "overlayroot 已处于保护中。" "overlayroot is already active.")"
    fi
  else
    apt_update_once
    if apt-get install -y -qq overlayroot >/dev/null 2>&1; then
      backup_once /etc/overlayroot.conf
      echo 'overlayroot="tmpfs:swap=1,recurse=0"' > /etc/overlayroot.local.conf
      printf '  %s\n' "$(T "overlayroot 已配置完成（重启后生效）。" "overlayroot configured (takes effect after reboot).")"
    else
      printf '  [WARN] %s\n' "$(T "当前 APT 源中未找到 overlayroot 包，已跳过。" "overlayroot package unavailable in current APT repos; skipped.")"
    fi
  fi
fi

if [[ "$OPT_BRIDGE" == "Y" ]]; then
  printf '  %s\n' "$(T "正在通过 systemd-networkd 配置多网口二层桥接 br0（重启后生效）..." "Configuring multi-NIC L2 bridge br0 via systemd-networkd (effective after reboot)...")"
  apt_install systemd-resolved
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
  systemctl enable systemd-resolved >/dev/null 2>&1 || true
  systemctl disable networking >/dev/null 2>&1 || true
fi

# [8/12] Optional Desktop Environment + VM Tools (Thufur Tools / open-vm-tools)
printf '%s\n' "$(T "[8/12] 桌面环境 ($OPT_DESKTOP / 自动登录=$OPT_AUTOLOGIN / 中文=$OPT_GUI_ZH / 双拼=$OPT_SHUANGPIN / 浏览器=$OPT_BROWSER) + VM 工具 ($OPT_VMTOOLS)" "[8/12] Desktop ($OPT_DESKTOP / AutoLogin=$OPT_AUTOLOGIN / GuiZh=$OPT_GUI_ZH / Shuangpin=$OPT_SHUANGPIN / Browser=$OPT_BROWSER) + VMTools ($OPT_VMTOOLS)")"
if [[ "$OPT_DESKTOP" != "none" ]]; then
  [[ "$OPT_AUTOLOGIN" == "Y" && -z "$USER_HOME" ]] && printf '  [WARN] %s\n' "$(T "本地未找到用户 '$LIN_USER'，已跳过桌面自动登录。" "Local user '$LIN_USER' not found; skipping GUI auto-login.")"
  printf '  %s\n' "$(T "正在安装 ${OPT_DESKTOP} 桌面组件..." "Installing ${OPT_DESKTOP} desktop packages...")"
  if [[ "$OPT_DESKTOP" == "xfce" || "$OPT_DESKTOP" == "cinnamon" || "$OPT_DESKTOP" == "mate" || "$OPT_DESKTOP" == "budgie" ]]; then
    case "$OPT_DESKTOP" in
      xfce)     apt_install xorg lightdm xfce4 xfce4-terminal mousepad thunar-archive-plugin dbus-x11 ;;
      cinnamon) apt_install xorg lightdm cinnamon-core gnome-terminal dbus-x11 ;;
      mate)     apt_install xorg lightdm mate-desktop-environment-core mate-terminal dbus-x11 ;;
      budgie)   apt_install xorg lightdm budgie-desktop gnome-terminal dbus-x11 ;;
    esac
    systemctl set-default graphical.target >/dev/null 2>&1 || true
    if [[ "$OPT_AUTOLOGIN" == "Y" && -n "$USER_HOME" ]]; then
      mkdir -p /etc/lightdm/lightdm.conf.d
      cat << EOF > /etc/lightdm/lightdm.conf.d/90-oponlin.conf
[Seat:*]
autologin-user=$LIN_USER
autologin-user-timeout=0
EOF
    fi
  elif [[ "$OPT_DESKTOP" == "lxqt" ]]; then
    apt_install xorg sddm lxqt-core qterminal dbus-x11
    systemctl set-default graphical.target >/dev/null 2>&1 || true
    if [[ "$OPT_AUTOLOGIN" == "Y" && -n "$USER_HOME" ]]; then
      mkdir -p /etc/sddm.conf.d
      cat << EOF > /etc/sddm.conf.d/90-oponlin.conf
[Autologin]
User=$LIN_USER
Session=lxqt
EOF
    fi
  elif [[ "$OPT_DESKTOP" == "gnome" ]]; then
    apt_install gnome-core gdm3 dbus-x11
    systemctl set-default graphical.target >/dev/null 2>&1 || true
    if [[ "$OPT_AUTOLOGIN" == "Y" && -n "$USER_HOME" && -f /etc/gdm3/daemon.conf ]]; then
      backup_once /etc/gdm3/daemon.conf
      python3 - /etc/gdm3/daemon.conf "$LIN_USER" << 'PY'
import re, sys
p, user = sys.argv[1], sys.argv[2]
s = open(p, 'r', encoding='utf-8').read()
block = f"[daemon]\nAutomaticLoginEnable=true\nAutomaticLogin={user}\n"
if re.search(r'(?m)^\[daemon\]', s):
    s = re.sub(r'(?m)^#?\s*AutomaticLoginEnable\s*=.*\n?', '', s)
    s = re.sub(r'(?m)^#?\s*AutomaticLogin\s*=.*\n?', '', s)
    s = re.sub(r'(?m)^\[daemon\]\s*\n', block, s, count=1)
else:
    s = block + "\n" + s
open(p, 'w', encoding='utf-8').write(s)
PY
    fi
    if [[ "$OPT_NOSLEEP" == "Y" ]]; then
      mkdir -p /etc/dconf/profile /etc/dconf/db/local.d
      cat << 'EOF' > /etc/dconf/profile/user
user-db:user
system-db:local
EOF
      cat << 'EOF' > /etc/dconf/db/local.d/90-oponlin
[org/gnome/desktop/session]
idle-delay=uint32 0

[org/gnome/desktop/screensaver]
lock-enabled=false

[org/gnome/settings-daemon/plugins/power]
sleep-inactive-ac-type='nothing'
EOF
      command -v dconf >/dev/null 2>&1 && dconf update >/dev/null 2>&1 || true
    fi
  elif [[ "$OPT_DESKTOP" == "kde" ]]; then
    apt_install xorg sddm kde-plasma-desktop kwin-x11 systemsettings kscreen dolphin konsole kate plasma-nm
    systemctl set-default graphical.target >/dev/null 2>&1 || true
    if [[ "$OPT_AUTOLOGIN" == "Y" && -n "$USER_HOME" ]]; then
      KDE_SESSION="plasma"
      [[ -f /usr/share/xsessions/plasmax11.desktop ]] && KDE_SESSION="plasmax11"
      mkdir -p /etc/sddm.conf.d
      cat << EOF > /etc/sddm.conf.d/90-oponlin.conf
[Autologin]
User=$LIN_USER
Session=$KDE_SESSION
EOF
    fi
    if [[ -n "$USER_HOME" ]]; then
      mkdir -p /opt/oponlin "$USER_HOME/.config/autostart"
      if [[ "$OPT_AUTOLOGIN" == "Y" ]]; then
        cat << 'EOF' > "$USER_HOME/.config/kwalletrc"
[Wallet]
Enabled=false
First Use=false
EOF
      fi
      if [[ "$OPT_NOSLEEP" == "Y" ]]; then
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

[Battery][Display]
TurnOffDisplayWhenIdle=false
DimDisplayWhenIdle=false

[Battery][SuspendAndShutdown]
AutoSuspendAction=0
EOF
        if (( IS_VM == 1 )); then
          mkdir -p /etc/X11/xorg.conf.d /etc/xdg/autostart
          cat << 'EOF' > /etc/X11/xorg.conf.d/10-no-blank.conf
Section "ServerFlags"
    Option "BlankTime" "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime" "0"
EndSection

Section "Monitor"
    Identifier "DefaultMonitor"
    Option "DPMS" "false"
EndSection
EOF
          cat << 'EOF' > /etc/xdg/autostart/oponlin-nodpms.desktop
[Desktop Entry]
Type=Application
Name=OponLin Disable DPMS
Exec=/bin/sh -c "command -v xset >/dev/null 2>&1 && xset s off s noblank -dpms"
X-KDE-Autostart-Phase=2
OnlyShowIn=KDE;
EOF
        fi
      fi
      cat << 'EOF' > /opt/oponlin/apply-kde-wallpaper.sh
#!/usr/bin/env bash
set -e
RC="$HOME/.config/plasma-org.kde.plasma.desktop-appletsrc"
for _ in $(seq 1 30); do
  [[ -s "$RC" ]] && grep -q 'wallpaperplugin=' "$RC" && break
  sleep 1
done
[[ -s "$RC" ]] || exit 0
systemctl --user stop plasma-plasmashell.service >/dev/null 2>&1 || true
kquitapp6 plasmashell >/dev/null 2>&1 || true
for _ in $(seq 1 20); do
  pgrep -u "$USER" -x plasmashell >/dev/null 2>&1 || break
  sleep 0.5
done
pkill -u "$USER" -x plasmashell >/dev/null 2>&1 || true
sleep 0.5
python3 - "$RC" << 'PY'
import os, re, sys
p = sys.argv[1]
s = open(p, 'r', encoding='utf-8').read()
def upsert(text, sec, kv):
    pat = rf'(?ms)(^{re.escape(sec)}\n)(.*?)(?=\n\[|\Z)'
    k = kv.split('=', 1)[0]
    m = re.search(pat, text)
    if not m:
        return text.rstrip('\n') + f'\n\n{sec}\n{kv}\n'
    body = re.sub(rf'(?m)^{re.escape(k)}=.*', kv, m.group(2)) if re.search(rf'(?m)^{re.escape(k)}=', m.group(2)) else m.group(2).rstrip('\n') + f'\n{kv}'
    return text[:m.start()] + m.group(1) + body + text[m.end():]
for m in list(re.finditer(r'(?m)^\[Containments\]\[(\d+)\]\n(.*?)(?=\n\[|\Z)', s, re.S)):
    if 'plugin=org.kde.plasma.folder' in m.group(2) or 'plugin=org.kde.desktopcontainment' in m.group(2):
        cid = m.group(1)
        s = upsert(s, f'[Containments][{cid}]', 'wallpaperplugin=org.kde.color')
        s = upsert(s, f'[Containments][{cid}][Wallpaper][org.kde.color][General]', 'Color=29,153,243')
candidates = [
    'systemsettings.desktop',
    'org.kde.dolphin.desktop',
    'org.kde.konsole.desktop',
    'chromium.desktop',
]
launchers = [f'applications:{f}' for f in candidates if os.path.exists(f'/usr/share/applications/{f}')]
if not any('chromium' in x for x in launchers):
    launchers.append('preferred://browser')
m = re.search(r'(?m)^\[Containments\]\[(\d+)\]\[Applets\]\[(\d+)\]\n(?:[^\[]*?)plugin=org\.kde\.plasma\.icontasks\b', s)
if m:
    s = upsert(s, f'[Containments][{m.group(1)}][Applets][{m.group(2)}][Configuration][General]',
               'launchers=' + ','.join(launchers))
open(p, 'w', encoding='utf-8').write(s)
PY
rm -f "$HOME/.config/autostart/oponlin-wallpaper.desktop"
systemctl --user start plasma-plasmashell.service >/dev/null 2>&1 || true
EOF
      chmod +x /opt/oponlin/apply-kde-wallpaper.sh
      cat << 'EOF' > "$USER_HOME/.config/autostart/oponlin-wallpaper.desktop"
[Desktop Entry]
Type=Application
Name=OponLin KDE Init
Exec=/opt/oponlin/apply-kde-wallpaper.sh
X-KDE-Autostart-Phase=2
OnlyShowIn=KDE;
EOF
      if (( IS_VM == 1 )); then
        if command -v kwriteconfig6 >/dev/null 2>&1; then
          runuser -u "$LIN_USER" -- kwriteconfig6 --file kdeglobals --group KScreen --key ScaleFactor 1.5 </dev/null >/dev/null 2>&1 || true
          runuser -u "$LIN_USER" -- kwriteconfig6 --file kcmfonts --group General --key forceFontDPI 144 </dev/null >/dev/null 2>&1 || true
        else
          grep -q '^\[KScreen\]' "$USER_HOME/.config/kdeglobals" 2>/dev/null || printf '\n[KScreen]\nScaleFactor=1.5\n' >> "$USER_HOME/.config/kdeglobals"
          printf '[General]\nforceFontDPI=144\n' > "$USER_HOME/.config/kcmfonts"
        fi
      fi
      chown -R "$LIN_USER:$LIN_USER" "$USER_HOME/.config"
    fi
  fi
  if [[ "$OPT_GUI_ZH" == "Y" ]]; then
    printf '  %s\n' "$(T "正在安装中文语言包、字体与 Fcitx5 输入法..." "Installing Chinese locale, CJK fonts, and Fcitx5 IME...")"
    apt_install locales fonts-noto-cjk fonts-noto-color-emoji fcitx5 fcitx5-chinese-addons \
      fcitx5-frontend-gtk3 fcitx5-frontend-gtk4 im-config
    apt_install fcitx5-frontend-qt6 || true
    [[ "$OPT_DESKTOP" == "kde" ]] && apt_install kde-config-fcitx5 || true
    if [[ -f /etc/locale.gen ]]; then
      sed -i -E 's/^# *(zh_CN\.UTF-8 UTF-8)/\1/' /etc/locale.gen
      grep -q '^zh_CN\.UTF-8 UTF-8' /etc/locale.gen || echo 'zh_CN.UTF-8 UTF-8' >> /etc/locale.gen
      locale-gen >/dev/null 2>&1 || true
    else
      locale-gen zh_CN.UTF-8 >/dev/null 2>&1 || true
    fi
    command -v localectl >/dev/null 2>&1 && localectl set-locale LANG=zh_CN.UTF-8 >/dev/null 2>&1 || true
    command -v update-locale >/dev/null 2>&1 && update-locale LANG=zh_CN.UTF-8 LANGUAGE=zh_CN:en_US >/dev/null 2>&1 || true
    if [[ -n "$USER_HOME" ]]; then
      mkdir -p "$USER_HOME/.config/fcitx5"
      cat << 'EOF' > "$USER_HOME/.config/plasma-localerc"
[Formats]
LANG=zh_CN.UTF-8

[Translations]
LANGUAGE=zh_CN:en_US
EOF
      if [[ ! -f "$USER_HOME/.config/fcitx5/profile" ]]; then
        IME_ZH="pinyin"
        [[ "$OPT_SHUANGPIN" == "Y" ]] && IME_ZH="shuangpin"
        cat << EOF > "$USER_HOME/.config/fcitx5/profile"
[Groups/0]
Name=Default
Default Layout=us
DefaultIM=$IME_ZH

[Groups/0/Items/0]
Name=keyboard-us
Layout=

[Groups/0/Items/1]
Name=$IME_ZH
Layout=

[GroupOrder]
0=Default
EOF
      fi
      if [[ "$OPT_SHUANGPIN" == "Y" && ! -f "$USER_HOME/.config/fcitx5/conf/pinyin.conf" ]]; then
        mkdir -p "$USER_HOME/.config/fcitx5/conf"
        printf 'ShuangpinProfile=MS\n' > "$USER_HOME/.config/fcitx5/conf/pinyin.conf"
      fi
      chown -R "$LIN_USER:$LIN_USER" "$USER_HOME/.config"
      if command -v im-config >/dev/null 2>&1; then
        runuser -u "$LIN_USER" -- im-config -n fcitx5 </dev/null >/dev/null 2>&1 || true
      fi
    fi
  fi
  if [[ "$OPT_BROWSER" == "Y" ]]; then
    printf '  %s\n' "$(T "正在安装浏览器（Chromium）..." "Installing browser (Chromium)...")"
    if apt_install chromium; then
      [[ "$OPT_GUI_ZH" == "Y" ]] && apt_install chromium-l10n || true
      if [[ "$OPT_AUTOLOGIN" == "Y" ]]; then
        mkdir -p /etc/chromium.d
        echo 'export CHROMIUM_FLAGS="$CHROMIUM_FLAGS --password-store=basic"' > /etc/chromium.d/90-oponlin
      fi
    else
      apt_install firefox-esr || true
    fi
  fi
fi

if [[ "$OPT_VMTOOLS" == "Y" ]]; then
  THUFUR_INSTALLED=0
  if [[ "$VM_KIND" == "thufur" || -d "$SD/thufur-tools" ]]; then
    THUFUR_INSTALLER=""
    for candidate in "$SD/thufur-tools/install.sh" "$SD/thufur-tools/linux/install.sh"; do
      [[ -f "$candidate" ]] && { THUFUR_INSTALLER="$candidate"; break; }
    done
    if [[ -z "$THUFUR_INSTALLER" && -d "$SD/thufur-tools" ]]; then
      THUFUR_INSTALLER="$(find "$SD/thufur-tools" -maxdepth 3 -name 'install.sh' -type f 2>/dev/null | head -n 1 || true)"
    fi
    if [[ -n "$THUFUR_INSTALLER" ]]; then
      printf '  %s\n' "$(T "正在通过 $THUFUR_INSTALLER 安装 Thufur Tools ..." "Installing Thufur Tools via $THUFUR_INSTALLER ...")"
      if (cd "$(dirname "$THUFUR_INSTALLER")" && bash "$THUFUR_INSTALLER"); then
        THUFUR_INSTALLED=1
      else
        printf '  [WARN] %s\n' "$(T "Thufur Tools install.sh 安装失败，自动回退安装 open-vm-tools。" "Thufur Tools install.sh failed; falling back to open-vm-tools.")"
      fi
    elif [[ "$VM_KIND" == "thufur" ]]; then
      printf '  [INFO] %s\n' "$(T "未找到内置 thufur-tools/install.sh，改为安装兼容的 open-vm-tools。" "Bundled thufur-tools/install.sh not found; installing compatible open-vm-tools.")"
    fi
  fi
  if (( THUFUR_INSTALLED == 0 )); then
    printf '  %s\n' "$(T "正在安装 open-vm-tools..." "Installing open-vm-tools...")"
    apt_update_once
    if [[ "$OPT_DESKTOP" != "none" ]] || dpkg -l xserver-xorg-core >/dev/null 2>&1 || dpkg -l gdm3 >/dev/null 2>&1; then
      apt-get install -y -qq -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" open-vm-tools open-vm-tools-desktop >/dev/null
    else
      apt-get install -y -qq -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" open-vm-tools >/dev/null
    fi
    systemctl enable --now open-vm-tools >/dev/null 2>&1 || true
    if [[ "$VM_KIND" == "vmware" ]] && command -v vmhgfs-fuse >/dev/null 2>&1; then
      mkdir -p /mnt/hgfs
      if [[ -f /etc/fstab ]] && ! grep -q '[[:space:]]/mnt/hgfs[[:space:]]' /etc/fstab; then
        backup_once /etc/fstab
        echo '.host:/ /mnt/hgfs fuse.vmhgfs-fuse allow_other,nofail,x-systemd.automount 0 0' >> /etc/fstab
        systemctl daemon-reload >/dev/null 2>&1 || true
      fi
    fi
  fi
fi

# [9/12] Unattended-upgrades
printf '%s\n' "$(T "[9/12] 禁用后台自动更新 ($OPT_NO_UU)" "[9/12] Disable unattended-upgrades ($OPT_NO_UU)")"
if [[ "$OPT_NO_UU" == "Y" ]]; then
  systemctl disable --now unattended-upgrades apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || true
fi

# [10/12] UFW firewall
printf '%s\n' "$(T "[10/12] UFW 防火墙 ($OPT_UFW)" "[10/12] UFW firewall ($OPT_UFW)")"
if [[ "$OPT_UFW" == "Y" ]]; then
  apt_install ufw
  ufw allow OpenSSH >/dev/null
  ufw --force enable >/dev/null
fi

# [11/12] Optional Container Runtime (none / docker / podman)
printf '%s\n' "$(T "[11/12] 容器运行时 ($OPT_CONTAINER)" "[11/12] Container runtime ($OPT_CONTAINER)")"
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
  apt_install podman podman-compose
fi

# [12/12] Upgrade + safe cleanup
printf '%s\n' "$(T "[12/12] 全量升级与缓存清理 ($OPT_UPGRADE)" "[12/12] Upgrade + cleanup ($OPT_UPGRADE)")"
if [[ "$OPT_UPGRADE" == "Y" ]]; then
  apt_update_once
  apt-get full-upgrade -y -qq -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"
  apt-get autoremove --purge -y -qq
fi
apt-get clean -qq
rm -rf /var/lib/apt/lists/* /var/log/installer
command -v fstrim >/dev/null 2>&1 && fstrim -av >/dev/null 2>&1 || true
[[ -d /opt/oponlin ]] && touch /opt/oponlin/.done 2>/dev/null || true

echo
if (( IS_VM == 1 )); then
  printf '%s\n' "$(T "下一步：重启并验收桌面/网络/SSH 无误后，回到 macOS 运行 ./build.sh 收尾（清理/关机/弹出介质/创建基线快照）。" "Next: reboot and verify desktop/network/SSH, then run ./build.sh on macOS to finalize (clean/eject/snapshot).")"
fi
if [[ "$AUTO" == "0" && -t 0 ]]; then
  read -r -p "$(T "已完成。是否立即重启以应用全部更改？[y/N]: " "Done. Reboot now to apply all changes? [y/N]: ")" _rb || true
  if [[ "${_rb:-}" =~ ^[Yy] ]]; then
    printf '%s\n' "$(T "3 秒后重启..." "Rebooting in 3 seconds...")"
    sleep 3
    reboot
  fi
else
  printf '%s\n' "$(T "已完成，建议重启以应用全部更改。" "Done. Reboot recommended to apply all changes.")"
fi
