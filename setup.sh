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

