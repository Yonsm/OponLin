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

OPT_SUDO="N"; OPT_SSH_KEYS="N"; OPT_SSH_KEYONLY="N"; OPT_BASE="N"; OPT_MIRROR="N"; OPT_SYSCTL="N"; OPT_NOSLEEP="N"; OPT_JOURNAL="N"; OPT_BLOAT="N"; OPT_FLASH="N"; OPT_OVERLAY="N"; OPT_BRIDGE="N"; OPT_DESKTOP="none"; OPT_AUTOLOGIN="N"; OPT_GUI_ZH="N"; OPT_SHUANGPIN="N"; OPT_BROWSER="N"; OPT_VMTOOLS="N"; OPT_NO_UU="N"; OPT_UFW="N"; OPT_CONTAINER="none"; OPT_UPGRADE="N"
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

