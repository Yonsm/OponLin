#!/usr/bin/env bash
set -euo pipefail
WORK_DIR="$(pwd)"
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$REPO_DIR"

# 自动检测中英文界面（优先 LC_ALL/LANG，回退 macOS AppleLanguages）
IS_ZH=0
_lang="${LC_ALL:-${LANG:-}}"
if [[ -z "$_lang" || "$_lang" == C* || "$_lang" == POSIX* ]]; then
  _lang=$(defaults read -g AppleLanguages 2>/dev/null | awk -F'"' 'NR==2{print $2}' || true)
fi
[[ "$_lang" == zh* ]] && IS_ZH=1
T() { (( IS_ZH )) && printf '%s' "$1" || printf '%s' "$2"; }

if [[ "$(uname -s)" != "Darwin" ]]; then
  printf '%s\n' "$(T "build.sh 需在 macOS 上运行；已有 Linux 系统请直接运行 ./setup.sh。" "build.sh runs on macOS; on an existing Linux system run ./setup.sh directly.")" >&2
  exit 1
fi

# 配置优先级：命令行环境变量 > 脚本内置默认（新建时可按 e 交互修改）
_SETUP_VARS=(
  LIN_HOST LIN_USER LIN_NAME LIN_PASS LIN_TZ LIN_MIRROR LIN_CD_MIRROR
)

DO_FETCH=0
USE_CN=0
SHOW_HELP=0
POSITIONAL=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fetch) DO_FETCH=1; shift ;;
    --cn) USE_CN=1; shift ;;
    -h|--help)
      SHOW_HELP=1
      shift
      ;;
    -*)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
    *)
      POSITIONAL+=("$1")
      shift
      ;;
  esac
done

# 默认值（均可通过交互自定义或命令行环境变量覆盖）
LIN_HOST="${LIN_HOST-Lin}"
LIN_USER="${LIN_USER-admin}"
LIN_PASS="${LIN_PASS-12345678}"
LIN_TZ="${LIN_TZ-Asia/Shanghai}"
SSH_KEYS="${SSH_KEYS-~/.ssh/authorized_keys}"
LIN_ISO_DIR="${LIN_ISO_DIR-.}"
VM_DISK_GB="${VM_DISK_GB-60}"
SSH_PORT="${SSH_PORT-2223}"

resolve_path() {
  local p="${1:-}"
  [[ -z "$p" ]] && return 0
  p="${p/#\~/$HOME}"
  [[ "$p" != /* ]] && p="$WORK_DIR/$p"
  if [[ -d "$p" ]]; then
    (cd "$p" 2>/dev/null && pwd) || echo "$p"
  else
    p="${p%/.}"
    [[ "$p" != "/" ]] && p="${p%/}"
    echo "$p"
  fi
}
for _var in SRC_ISO LIN_ISO_DIR VM_DIR THUFUR_TOOLS_ISO; do
  [[ -n "${!_var:-}" && "${!_var}" != "auto" ]] && printf -v "$_var" '%s' "$(resolve_path "${!_var}")"
done
VMWARE_VM_DIR="$WORK_DIR/${LIN_HOST:-Lin}.vmwarevm"
THUFUR_VM_DIR="$WORK_DIR/${LIN_HOST:-Lin}.thufur"
if [[ -n "${VM_DIR:-}" ]]; then
  case "$VM_DIR" in
    *.vmwarevm) VMWARE_VM_DIR="$VM_DIR" ;;
    *.thufur) THUFUR_VM_DIR="$VM_DIR" ;;
    *) VMWARE_VM_DIR="$VM_DIR"; THUFUR_VM_DIR="$VM_DIR" ;;
  esac
else
  if [[ ! -f "$THUFUR_VM_DIR/config.toml" ]]; then
    _t_found=()
    shopt -s nullglob
    for _d in "$WORK_DIR"/*.thufur; do
      [[ -f "$_d/config.toml" ]] || continue
      _bn=$(basename "$_d" .thufur)
      _is_snap=0
      _p="$_bn"
      while [[ "$_p" == *-* ]]; do
        _p="${_p%-*}"
        [[ -f "$WORK_DIR/${_p}.thufur/config.toml" ]] && { _is_snap=1; break; }
      done
      (( _is_snap == 0 )) && _t_found+=("$_d")
    done
    shopt -u nullglob
    (( ${#_t_found[@]} == 1 )) && THUFUR_VM_DIR="${_t_found[0]}"
    unset _t_found _d _bn _is_snap _p
  fi
  if [[ ! -f "$VMWARE_VM_DIR/Lin.vmx" ]]; then
    _w_found=()
    shopt -s nullglob
    for _d in "$WORK_DIR"/*.vmwarevm; do
      [[ -f "$_d/Lin.vmx" ]] && _w_found+=("$_d")
    done
    shopt -u nullglob
    (( ${#_w_found[@]} == 1 )) && VMWARE_VM_DIR="${_w_found[0]}"
    unset _w_found _d
  fi
fi
if [[ "$USE_CN" == "1" || "$IS_ZH" == "1" ]]; then
  [[ -z "${LIN_CD_MIRROR:-}" ]] && LIN_CD_MIRROR="https://mirrors.tuna.tsinghua.edu.cn/debian-cd"
  [[ -z "${LIN_MIRROR:-}" ]] && LIN_MIRROR="https://mirrors.tuna.tsinghua.edu.cn"
fi

STAGE="/tmp/oponlin_stage"
TOOLS_MNT="/tmp/oponlin_tools"
IMG_MNT="/tmp/oponlin_img"
TMP_ISO="/tmp/oponlin_vmware.iso"
TMP_IMG="/tmp/oponlin_thufur.img"
PICKED_ISO=""
PICKED_ARCH=""

cleanup() {
  for mnt in "$TOOLS_MNT" "$IMG_MNT"; do
    [[ -d "$mnt" ]] && hdiutil detach -force "$mnt" >/dev/null 2>&1 || true
  done
  rm -rf "$STAGE" "$TOOLS_MNT" "$IMG_MNT" "$TMP_ISO" "$TMP_IMG" /tmp/oponlin_setup_raw.img
}
trap cleanup EXIT

find_first() {
  local flag="$1" p; shift
  for p in "$@"; do
    [[ -n "$p" ]] && test "$flag" "$p" && { echo "$p"; return 0; }
  done
  return 1
}

vmware_lib() {
  find_first "$1" \
    "/Applications/VMware Fusion.app/Contents/Library/$2" \
    "$HOME/Applications/VMware Fusion.app/Contents/Library/$2" \
    "$HOME/Applications/VMWare.app/Contents/Library/$2" || true
}

thufur_tools_iso() {
  find_first -f \
    "${THUFUR_TOOLS_ISO:-}" \
    "/Applications/Thufur.app/Contents/Resources/Thufur Tools.iso" \
    "$HOME/Applications/Thufur.app/Contents/Resources/Thufur Tools.iso" || true
}

thufur_cli() {
  local b
  b=$(command -v thufur 2>/dev/null || true)
  [[ -n "$b" ]] && "$b" --version >/dev/null 2>&1 && echo "$b" || true
}

arch_from_name() {
  case "$(basename "$1" | tr '[:upper:]' '[:lower:]')" in
    *arm64*|*aarch64*) echo "arm64" ;;
    *x64*|*amd64*|*x86_64*) echo "amd64" ;;
  esac
}

# 单次 bsdtar -tf 校验可引导 Linux 安装 ISO（排除仅含 setup.sh 的配置 ISO 与 Windows ISO）并识别架构（arm64/amd64）
probe_lin_iso() {
  local f="$1" res
  [[ -f "$f" ]] || return 1
  command -v bsdtar >/dev/null 2>&1 || return 1
  res=$(bsdtar -tf "$f" 2>/dev/null | awk '
    {
      l = tolower($0)
      if (l ~ /(^|\/)efi\/boot\/bootaa64\.efi$/) { boot = 1; aa64 = 1 }
      else if (l ~ /(^|\/)efi\/boot\/bootx64\.efi$/) { boot = 1; x64 = 1 }
      else if (l ~ /(^|\/)(install\.|isolinux\/|boot\/grub\/|casper\/)/) boot = 1
      else if (l ~ /(^|\/)sources\/install\.(wim|esd|swm)$/) win = 1
    }
    END {
      if (!boot || win) exit 1
      if (aa64 && !x64) print "arm64"
      else if (x64 && !aa64) print "amd64"
      else print "unknown"
    }') || return 1
  [[ "$res" == "unknown" ]] && res=$(arch_from_name "$f")
  echo "${res:-unknown}"
}

# 在当前 shell 选中原版 Linux ISO（写入 CUR_ISO / CUR_ARCH 并缓存 PICKED_ISO / PICKED_ARCH）
pick_src_iso() {
  local override="${1:-}"
  CUR_ISO=""; CUR_ARCH=""
  if [[ -n "$override" && "$override" != "auto" ]]; then CUR_ISO="$override"; [[ -f "$CUR_ISO" ]] && printf '%s %s\n' "$(T "使用指定 ISO：" "Using ISO:")" "$(basename "$CUR_ISO")" >&2; return 0; fi
  if [[ -n "${SRC_ISO:-}" ]]; then CUR_ISO="$SRC_ISO"; [[ -f "$CUR_ISO" ]] && printf '%s %s\n' "$(T "使用指定 ISO：" "Using ISO:")" "$(basename "$CUR_ISO")" >&2; return 0; fi
  if [[ -n "$PICKED_ISO" ]]; then CUR_ISO="$PICKED_ISO"; CUR_ARCH="$PICKED_ARCH"; return 0; fi

  local host_arch="amd64"
  case "$(uname -m)" in arm64|aarch64) host_arch="arm64" ;; esac

  local dirs=("$LIN_ISO_DIR")
  [[ "$WORK_DIR" != "$LIN_ISO_DIR" ]] && dirs+=("$WORK_DIR")
  [[ "$REPO_DIR" != "$WORK_DIR" && "$REPO_DIR" != "$LIN_ISO_DIR" ]] && dirs+=("$REPO_DIR")
  local match_isos=() match_archs=() other_isos=() other_archs=()
  local dir f arch
  shopt -s nullglob nocaseglob
  for dir in "${dirs[@]}"; do
    for f in "$dir"/*.iso; do
      arch=$(probe_lin_iso "$f") || continue
      if [[ "$arch" == "$host_arch" ]]; then
        match_isos+=("$f"); match_archs+=("$arch")
      else
        other_isos+=("$f"); other_archs+=("$arch")
      fi
    done
  done
  shopt -u nullglob nocaseglob

  local isos=(${match_isos[@]+"${match_isos[@]}"} ${other_isos[@]+"${other_isos[@]}"})
  local archs=(${match_archs[@]+"${match_archs[@]}"} ${other_archs[@]+"${other_archs[@]}"})
  local n=${#isos[@]}
  (( n == 0 )) && return 0

  local idx=0
  if (( n == 1 )) || [[ ! -t 0 ]]; then
    printf '%s %s [%s]\n' "$(T "自动选中 ISO：" "Auto-selected ISO:")" "$(basename "${isos[0]}")" "${archs[0]}" >&2
  else
    printf '%s\n' "$(T "检测到多个原版 Linux ISO：" "Multiple Linux ISOs found:")" >&2
    local i pick
    for (( i=0; i<n; i++ )); do
      printf '  [%d] %s [%s]\n' "$((i+1))" "$(basename "${isos[i]}")" "${archs[i]}" >&2
    done
    read -r -p "$(T "请选择 ISO [默认 1]: " "Select ISO [default 1]: ")" pick || return 1
    pick="${pick:-1}"
    if ! [[ "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > n )); then
      printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2
      return 1
    fi
    idx=$((pick - 1))
  fi
  PICKED_ISO="${isos[idx]}"; PICKED_ARCH="${archs[idx]}"
  CUR_ISO="$PICKED_ISO"; CUR_ARCH="$PICKED_ARCH"
}

detect_arch() {
  local iso_path="${1:-}" override="${2:-auto}" cached="${3:-}" val res
  val=$(printf '%s' "$override" | tr '[:upper:]' '[:lower:]')
  case "$val" in
    arm64|aarch64) echo "arm64"; return 0 ;;
    x64|amd64|x86_64) echo "amd64"; return 0 ;;
    ""|auto) ;;
    *) echo "Unsupported architecture: $override (use auto|arm64|x64)" >&2; return 1 ;;
  esac
  [[ "$cached" == "arm64" || "$cached" == "amd64" ]] && { echo "$cached"; return 0; }
  if [[ -n "$iso_path" && -f "$iso_path" ]]; then
    res=$(probe_lin_iso "$iso_path" || true)
    [[ "$res" == "arm64" || "$res" == "amd64" ]] && { echo "$res"; return 0; }
  fi
  if [[ -n "$iso_path" ]]; then
    res=$(arch_from_name "$iso_path")
    [[ -n "$res" ]] && { echo "$res"; return 0; }
  fi
  case "$(uname -m)" in arm64|aarch64) echo "arm64" ;; *) echo "amd64" ;; esac
}

# 按宿主机硬件自适应 CPU（逻辑核 1/2 向上取偶，[2..8]）与内存（总内存 1/3 对齐 2GB，[4096..8192]）
calc_vm_resources() {
  local cpus_override="${1:-}" mem_override="${2:-}" host_cpus host_mem_mb
  host_cpus=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)
  host_mem_mb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1048576 ))
  if [[ -n "$cpus_override" ]]; then
    VM_CPUS="$cpus_override"
  else
    VM_CPUS=$(( ((host_cpus / 2 + 1) / 2) * 2 ))
    (( VM_CPUS < 2 )) && VM_CPUS=2
    (( VM_CPUS > 8 )) && VM_CPUS=8
  fi
  if [[ -n "$mem_override" ]]; then
    VM_MEM_MB="$mem_override"
  else
    VM_MEM_MB=$(( ((host_mem_mb / 3 + 1024) / 2048) * 2048 ))
    (( VM_MEM_MB < 4096 )) && VM_MEM_MB=4096
    (( VM_MEM_MB > 8192 )) && VM_MEM_MB=8192
  fi
  return 0
}

confirm_vm_config() {
  local plat="$1" ans inp pass_txt ssh_txt mem_gb=$(( VM_MEM_MB / 1024 ))
  [[ ! -t 0 ]] && return 0
  pass_txt="${LIN_PASS:-$(T "<空>" "<empty>")}"
  if [[ "$plat" == "disk" ]]; then
    printf '%s\n' "$(T "即将构建物理机完整无人值守安装盘：oponlin-auto.img（约 750MB，将原盘内容 + 自动应答 + setup.sh 合并为单张可启动镜像）" "Building full physical unattended installer image: oponlin-auto.img (~750MB, combines original ISO + preseed + setup.sh into one bootable image)")"
    printf '%s\n' "$(T "  默认系统配置：主机名 ${CUR_HOST}，账号 ${LIN_USER}（生成后写入 1 张 U 盘或拷进 FAT32 分区根目录即可 UEFI 自动装机）" "  Defaults: host ${CUR_HOST}, user ${LIN_USER} (flash to 1 USB drive or copy to a FAT32 partition root for UEFI unattended install)")"
  elif [[ "$plat" == "thufur" ]]; then
    ssh_txt="${CUR_SSH_PORT:-$(T "关闭" "off")}"
    printf '%s\n' "$(T "即将创建 Thufur 无人值守虚拟机：$(basename "$CUR_VM_DIR")（内含约 120MB 无人值守引导盘，不重打包原盘 ISO）" "Creating unattended Thufur VM: $(basename "$CUR_VM_DIR") (includes ~120MB unattended boot disk, no ISO repack)")"
    printf '%s\n' "$(T "  默认配置：主机名 ${CUR_HOST}，账号 ${LIN_USER}，${VM_CPUS} vCPU / ${mem_gb} GB / ${CUR_DISK_GB} GB / SSH ${ssh_txt}" "  Defaults: host ${CUR_HOST}, user ${LIN_USER}, ${VM_CPUS} vCPU / ${mem_gb} GB / ${CUR_DISK_GB} GB / SSH ${ssh_txt}")"
  else
    printf '%s\n' "$(T "即将创建 VMware 无人值守虚拟机：$(basename "$CUR_VM_DIR") + 引导盘 vmware-setup.iso（约 100MB，不重打包原盘 ISO）" "Creating unattended VMware VM: $(basename "$CUR_VM_DIR") + boot ISO vmware-setup.iso (~100MB, no ISO repack)")"
    printf '%s\n' "$(T "  默认配置：主机名 ${CUR_HOST}，账号 ${LIN_USER}，${VM_CPUS} vCPU / ${mem_gb} GB / ${CUR_DISK_GB} GB" "  Defaults: host ${CUR_HOST}, user ${LIN_USER}, ${VM_CPUS} vCPU / ${mem_gb} GB / ${CUR_DISK_GB} GB")"
  fi
  read -r -p "$(T "按回车使用默认配置，输入 e 逐项自定义，输入 n 取消 [Y/e/n]: " "Press Enter for defaults, e to customize, n to cancel [Y/e/n]: ")" ans || return 1
  case "${ans:-Y}" in
    [Yy]*)
      read -r -p "$(T "  登录密码（回车保持 ${pass_txt}）: " "  Login password (Enter to keep ${pass_txt}): ")" inp || return 1
      [[ -n "$inp" ]] && export LIN_PASS="$inp"
      return 0
      ;;
    [Nn]*) printf '%s\n' "$(T "已取消创建。" "Cancelled.")"; return 1 ;;
    [Ee]*)
      read -r -p "$(T "  主机名（系统主机名，虚拟机同步作为目录名）[${CUR_HOST}]: " "  Hostname (also VM bundle name) [${CUR_HOST}]: ")" inp || return 1
      if [[ -n "$inp" ]]; then
        CUR_HOST="$inp"
        if [[ "$plat" != "disk" && -z "${VM_DIR:-}" ]]; then
          [[ "$plat" == "thufur" ]] && CUR_VM_DIR="$WORK_DIR/${CUR_HOST}.thufur" || CUR_VM_DIR="$WORK_DIR/${CUR_HOST}.vmwarevm"
        fi
      fi
      read -r -p "$(T "  管理员用户名（sudo 与 SSH 登录账号）[${LIN_USER}]: " "  Admin username (sudo & SSH login) [${LIN_USER}]: ")" inp || return 1
      [[ -n "$inp" ]] && export LIN_USER="$inp"
      read -r -p "$(T "  登录密码（用于控制台与 sudo，不建议留空）[${LIN_PASS}]: " "  Login password (required for console & sudo) [${LIN_PASS}]: ")" inp || return 1
      [[ -n "$inp" ]] && export LIN_PASS="$inp"
      read -r -p "$(T "  用户全名（GECOS 显示名，留空默认同用户名）[${LIN_NAME:-}]: " "  Full name (GECOS display name, blank=username) [${LIN_NAME:-}]: ")" inp || return 1
      [[ -n "$inp" ]] && export LIN_NAME="$inp"
      if [[ "$plat" != "disk" ]]; then
        read -r -p "$(T "  CPU 核数（分配给虚拟机的逻辑核心）[${VM_CPUS}]: " "  vCPUs (virtual CPU cores) [${VM_CPUS}]: ")" inp || return 1
        [[ "$inp" =~ ^[0-9]+$ ]] && (( inp >= 1 )) && VM_CPUS="$inp"
        read -r -p "$(T "  内存 GB（分配给虚拟机的内存）[${mem_gb}]: " "  Memory GB (RAM allocated to VM) [${mem_gb}]: ")" inp || return 1
        [[ "$inp" =~ ^[0-9]+$ ]] && (( inp >= 1 )) && VM_MEM_MB=$(( inp * 1024 ))
        read -r -p "$(T "  磁盘容量 GB（系统盘上限，按需动态占用）[${CUR_DISK_GB}]: " "  Disk size GB (thin-provisioned max) [${CUR_DISK_GB}]: ")" inp || return 1
        [[ "$inp" =~ ^[0-9]+$ ]] && (( inp >= 16 )) && CUR_DISK_GB="$inp"
        if [[ "$plat" == "thufur" ]]; then
          read -r -p "$(T "  SSH 宿主机端口（映射至客户机 22，填 0 关闭）[${CUR_SSH_PORT:-0}]: " "  SSH host port (forwards to guest 22, 0=off) [${CUR_SSH_PORT:-0}]: ")" inp || return 1
          if [[ "$inp" == "0" ]]; then CUR_SSH_PORT=""; elif [[ "$inp" =~ ^[0-9]+$ ]]; then CUR_SSH_PORT="$inp"; fi
        fi
      fi
      return 0
      ;;
    *) printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$ans" >&2; return 1 ;;
  esac
}

download_file() {
  local url="$1" dest="$2"
  if command -v aria2c >/dev/null 2>&1; then
    aria2c -c -x 8 -s 8 -k 1M --file-allocation=none --max-tries=5 --retry-wait=2 \
      -d "$(dirname "$dest")" -o "$(basename "$dest")" "$url"
  else
    curl -fL -C - --retry 5 --retry-delay 2 --progress-bar -o "$dest" "$url"
  fi
}

fetch_debian_netinst() {
  local arch="$1"
  mkdir -p "$LIN_ISO_DIR"
  local official_base="https://cdimage.debian.org/debian-cd/current/${arch}/iso-cd"
  local dl_base="${LIN_CD_MIRROR:+${LIN_CD_MIRROR%/}/current/${arch}/iso-cd}"
  dl_base="${dl_base:-$official_base}"
  local sums line expected iso_name
  sums=$(curl -fsSL "$official_base/SHA256SUMS")
  line=$(printf '%s\n' "$sums" | awk -v a="$arch" '$2 ~ ("-" a "-netinst\\.iso$") {print; exit}')
  expected=$(printf '%s' "$line" | awk '{print $1}')
  iso_name=$(printf '%s' "$line" | awk '{print $2}')
  [[ -n "$iso_name" && -n "$expected" ]] || { echo "Failed to resolve latest Debian ${arch} netinst ISO." >&2; exit 1; }
  if [[ -f "$LIN_ISO_DIR/$iso_name" ]] && (cd "$LIN_ISO_DIR" && printf '%s  %s\n' "$expected" "$iso_name" | shasum -a 256 -c - >/dev/null 2>&1); then
    echo "Already up to date: $LIN_ISO_DIR/$iso_name"
  else
    echo "Fetching $iso_name from $dl_base ..."
    download_file "$dl_base/$iso_name" "$LIN_ISO_DIR/$iso_name"
    (cd "$LIN_ISO_DIR" && printf '%s  %s\n' "$expected" "$iso_name" | shasum -a 256 -c -)
  fi
  ls -lh "$LIN_ISO_DIR/$iso_name"
  PICKED_ISO="$LIN_ISO_DIR/$iso_name"
  PICKED_ARCH="$arch"
}

prompt_fetch_netinst() {
  local arch="$1" hint
  [[ -t 0 ]] || return 1
  if [[ "${LIN_CD_MIRROR:-}" == *tuna* ]]; then
    hint=$(T "清华源加速，校验官方 SHA256" "TUNA mirror, official SHA256")
  else
    hint=$(T "校验官方 SHA256" "official SHA256")
  fi
  if ask_yn "$(T "当前目录未找到原版 Linux ISO，是否自动下载最新官方 Debian 13 (${arch}) netinst ISO（${hint}）？" "No Linux ISO found here. Download latest official Debian 13 (${arch}) netinst ISO (${hint})?")" Y; then
    fetch_debian_netinst "$arch"
    return 0
  fi
  return 1
}

extract_iso() {
  local iso_path="$1" dest_dir="$2" dev
  hdiutil detach -force "$TOOLS_MNT" >/dev/null 2>&1 || true
  rm -rf "$TOOLS_MNT"
  mkdir -p "$TOOLS_MNT" "$dest_dir"
  dev=$(hdiutil attach "$iso_path" -nobrowse -readonly -mountpoint "$TOOLS_MNT" 2>/dev/null | awk 'NR==1{print $1}')
  cp -RX "$TOOLS_MNT"/* "$dest_dir/"
  hdiutil detach -force "${dev:-$TOOLS_MNT}" >/dev/null 2>&1 || true
  chmod -R u+w "$dest_dir"
}

# 渲染公共部署目录（setup.env、setup.sh、preseed.cfg、authorized_keys）
render_stage() {
  local host_name="$1"
  rm -rf "$STAGE"
  mkdir -p "$STAGE"

  # 写入合并后的有效 setup.env（含核心变量及所有已设置的 OPT_* 开关）
  {
    printf 'LIN_HOST=%s\n' "$host_name"
    local v
    for v in "${_SETUP_VARS[@]}"; do
      [[ "$v" == "LIN_HOST" || "$v" == "LIN_PASS" || "$v" == "LIN_CD_MIRROR" ]] && continue
      [[ "${!v+x}" == "x" ]] && printf '%s=%s\n' "$v" "${!v}"
    done
    while IFS= read -r v; do
      [[ -n "$v" ]] && printf '%s=%s\n' "$v" "${!v}"
    done < <(compgen -e OPT_ | sort || true)
  } > "$STAGE/setup.env"

  cp setup.sh "$STAGE/setup.sh"
  chmod +x "$STAGE/setup.sh"

  if [[ -n "${SSH_KEYS:-}" ]]; then
    : > "$STAGE/authorized_keys"
    local kp
    for kp in $SSH_KEYS; do
      kp="${kp/#\~/$HOME}"
      [[ -f "$kp" ]] && awk 'NF' "$kp" >> "$STAGE/authorized_keys"
    done
    [[ ! -s "$STAGE/authorized_keys" ]] && rm -f "$STAGE/authorized_keys"
  fi

  STAGE="$STAGE" TARGET_HOST="$host_name" python3 - << 'PY'
import base64, os
from urllib.parse import urlparse

stage = os.environ['STAGE']
mirror = os.environ.get('LIN_MIRROR', '').strip()
mirror_host = urlparse(mirror).netloc if mirror else 'deb.debian.org'
if not mirror_host:
    mirror_host = mirror.split('/')[0] if mirror else 'deb.debian.org'
security_host = mirror_host if mirror else 'security.debian.org'

user = os.environ.get('LIN_USER', 'admin')
fullname = os.environ.get('LIN_NAME') or os.environ.get('LIN_USER', 'admin')
password = os.environ.get('LIN_PASS', '12345678')
host = os.environ['TARGET_HOST']
tz = os.environ.get('LIN_TZ', 'Asia/Shanghai')

reps = {
    '__USER__': user,
    '__FULLNAME__': fullname,
    '__PASS_B64__': base64.b64encode(f'{user}:{password}\n'.encode('utf-8')).decode('ascii'),
    '__HOST__': host,
    '__TZ__': tz,
    '__MIRROR_HOST__': mirror_host,
    '__SECURITY_HOST__': security_host,
}
with open('preseed.cfg', 'r', encoding='utf-8') as f:
    s = f.read().replace('\r\n', '\n')
for k, v in reps.items():
    s = s.replace(k, v)
with open(f'{stage}/preseed.cfg', 'wb') as f:
    f.write(s.encode('utf-8'))
PY
  return 0
}

# 从 Debian netinst ISO 抽取 UEFI 引导与内核，将 preseed.cfg 追加进 initrd-auto.gz 并写入自动引导 GRUB 配置
# mode=minimal（虚拟机 ~45MB 无人值守引导盘，不重打包原盘 ISO）；mode=full（物理机单张完整镜像）
prepare_unattended_boot() {
  local src_iso="$1" lin_arch="$2" mode="${3:-minimal}" inst_dir="install.a64"
  [[ "$lin_arch" != "arm64" ]] && inst_dir="install.amd"
  [[ -n "$src_iso" && -f "$src_iso" ]] || return 1

  if [[ "$mode" == "full" ]]; then
    bsdtar -xf "$src_iso" -C "$STAGE"
  else
    bsdtar -xf "$src_iso" -C "$STAGE" \
      --include 'EFI/*' --include 'boot/grub/*' \
      --include "${inst_dir}/vmlinuz" --include "${inst_dir}/initrd.gz" 2>/dev/null || true
  fi
  chmod -R u+w "$STAGE"

  if [[ ! -f "$STAGE/${inst_dir}/vmlinuz" || ! -f "$STAGE/${inst_dir}/initrd.gz" ]]; then
    printf '[WARN] %s\n' "$(T "未在 ISO 中找到 Debian ${inst_dir} 内核，跳过无人值守引导注入。" "Debian ${inst_dir} kernel not found in ISO; skipping unattended boot injection.")" >&2
    return 1
  fi

  # 将渲染后的 preseed.cfg 压成 cpio.gz 并串联到 initrd.gz 尾部（Linux 内核自动解包到 /preseed.cfg）
  (cd "$STAGE" && printf 'preseed.cfg\n' | cpio -H newc -o --quiet | gzip -9) > "$STAGE/.preseed.cpio.gz"
  cat "$STAGE/${inst_dir}/initrd.gz" "$STAGE/.preseed.cpio.gz" > "$STAGE/${inst_dir}/initrd-auto.gz"
  rm -f "$STAGE/.preseed.cpio.gz"

  mkdir -p "$STAGE/EFI/debian" "$STAGE/boot/grub"
  cat << 'EOF' > "$STAGE/EFI/debian/grub.cfg"
search --no-floppy --label --set=root OPONLIN
set prefix=($root)/boot/grub
configfile ($root)/boot/grub/grub.cfg
EOF

  cat << EOF > "$STAGE/boot/grub/grub.cfg"
set default=0
set timeout=3
set menu_color_normal=cyan/blue
set menu_color_highlight=white/blue
insmod gzio

menuentry 'OponLin Unattended Install (Debian)' {
    linux /${inst_dir}/vmlinuz auto=true priority=critical file=/preseed.cfg --- quiet
    initrd /${inst_dir}/initrd-auto.gz
}
menuentry 'Manual Install (Debian)' {
    linux /${inst_dir}/vmlinuz --- quiet
    initrd /${inst_dir}/initrd.gz
}
EOF

  # FAT32 不支持符号链接：全量模式下去掉自环链接（如 debian -> .）并实体化其他符号链接
  if [[ "$mode" == "full" ]]; then
    python3 - "$STAGE" << 'PY'
import os, shutil, sys
root = os.path.realpath(sys.argv[1])
for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
    for name in list(dirnames) + list(filenames):
        p = os.path.join(dirpath, name)
        if not os.path.islink(p):
            continue
        target = os.path.realpath(p)
        os.unlink(p)
        if not os.path.exists(target) or target == root or dirpath.startswith(target + os.sep) or target == dirpath:
            continue
        if os.path.isdir(target):
            shutil.copytree(target, p, symlinks=False)
        else:
            shutil.copy2(target, p)
PY
  fi
  return 0
}

patch_efi_img() {
  local efi_img="$1" dev
  [[ -f "$efi_img" && -f "$STAGE/EFI/debian/grub.cfg" ]] || return 0
  hdiutil detach -force "$IMG_MNT" >/dev/null 2>&1 || true
  rm -rf "$IMG_MNT"
  mkdir -p "$IMG_MNT"
  dev=$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nobrowse -mountpoint "$IMG_MNT" "$efi_img" 2>/dev/null | awk 'NR==1{print $1}') || return 0
  if [[ -d "$IMG_MNT/EFI/debian" ]]; then
    cp "$STAGE/EFI/debian/grub.cfg" "$IMG_MNT/EFI/debian/grub.cfg"
  fi
  sync
  hdiutil detach -force "${dev:-$IMG_MNT}" >/dev/null 2>&1 || true
}

make_fat_img() {
  local src_dir="$1" out_img="$2" vol_label="${3:-OPONLIN}" pad_mb="${4:-24}"
  local stage_mb img_mb img_dev
  stage_mb=$(du -sm "$src_dir" | awk '{print $1}')
  img_mb=$(( stage_mb + pad_mb ))
  (( img_mb < 64 )) && img_mb=64

  hdiutil detach -force "$IMG_MNT" >/dev/null 2>&1 || true
  rm -rf "$IMG_MNT" "$TMP_IMG"
  mkdir -p "$IMG_MNT"
  dd if=/dev/zero of="$TMP_IMG" bs=1m count="$img_mb" 2>/dev/null
  img_dev=$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nomount "$TMP_IMG" 2>/dev/null | awk 'NR==1{print $1}')
  [[ -n "$img_dev" ]] || { echo "Failed to attach temp image: $TMP_IMG" >&2; return 1; }
  diskutil eraseDisk MS-DOS "$vol_label" MBRFormat "$img_dev" >/dev/null
  diskutil unmount "${img_dev}s1" >/dev/null 2>&1 || true
  diskutil mount -mountPoint "$IMG_MNT" "${img_dev}s1" >/dev/null
  COPYFILE_DISABLE=1 cp -RX "$src_dir"/* "$IMG_MNT/"
  if [[ -d "$src_dir/.disk" ]]; then
    COPYFILE_DISABLE=1 cp -RX "$src_dir/.disk" "$IMG_MNT/"
  fi
  find "$IMG_MNT" -name '._*' -delete
  sync
  hdiutil detach -force "${img_dev:-$IMG_MNT}" >/dev/null 2>&1 || true

  mkdir -p "$(dirname "$out_img")"
  mv -f "$TMP_IMG" "$out_img"
  ls -lh "$out_img"
}

raw_to_qcow2() {
  local raw_img="$1" out_qcow2="$2"
  mkdir -p "$(dirname "$out_qcow2")"
  python3 - "$raw_img" "$out_qcow2" << 'PY'
import os, struct, sys
src, dst = sys.argv[1], sys.argv[2]
raw_size = os.path.getsize(src)
bits = 16
cluster = 1 << bits
size = ((raw_size + 511) // 512) * 512
n_clusters = (size + cluster - 1) // cluster
l2_entries = cluster // 8
l1_size = max(1, (n_clusters + l2_entries - 1) // l2_entries)
l1_clusters = max(1, (l1_size * 8 + cluster - 1) // cluster)
max_host = 2 + 1 + l1_clusters + l1_size + n_clusters
rb_clusters = max(1, (max_host + (cluster // 2) - 1) // (cluster // 2))
l1_start = 2 + rb_clusters
l2_start = l1_start + l1_clusters
next_c = l2_start + l1_size

l1 = bytearray(l1_size * 8)
for i in range(l1_size):
    struct.pack_into('>Q', l1, i * 8, (1 << 63) | ((l2_start + i) * cluster))
l2 = bytearray(l1_size * cluster)
zero = bytes(cluster)

tmp = dst + '.tmp'
with open(src, 'rb') as fin, open(tmp, 'wb') as fout:
    fout.seek(next_c * cluster)
    for idx in range(n_clusters):
        buf = fin.read(cluster)
        if not buf:
            break
        if len(buf) < cluster:
            buf += bytes(cluster - len(buf))
        if buf == zero:
            continue
        fout.write(buf)
        struct.pack_into('>Q', l2, idx * 8, (1 << 63) | (next_c * cluster))
        next_c += 1

    hdr = bytearray(104)
    hdr[0:4] = b'QFI\xfb'
    struct.pack_into('>I', hdr, 4, 3)
    struct.pack_into('>IQ', hdr, 20, bits, size)
    struct.pack_into('>IQQI', hdr, 36, l1_size, l1_start * cluster, cluster, 1)
    struct.pack_into('>II', hdr, 96, 4, 104)
    fout.seek(0)
    fout.write(hdr)

    rt = bytearray(rb_clusters * 8)
    for i in range(rb_clusters):
        struct.pack_into('>Q', rt, i * 8, (2 + i) * cluster)
    fout.seek(cluster)
    fout.write(rt)

    fout.seek(2 * cluster)
    fout.write(b'\x00\x01' * next_c)

    fout.seek(l1_start * cluster)
    fout.write(l1)

    fout.seek(l2_start * cluster)
    fout.write(l2)

os.replace(tmp, dst)
PY
  ls -lh "$out_qcow2"
}

build_vmware() {
  local iso_out="$WORK_DIR/vmware-setup.iso" src_iso lin_arch vdisk_mgr
  CUR_HOST="${LIN_HOST:-Lin}"; CUR_VM_DIR="$VMWARE_VM_DIR"; CUR_DISK_GB="${VM_DISK_GB:-60}"
  pick_src_iso ""
  src_iso="$CUR_ISO"
  lin_arch=$(detect_arch "$src_iso" "${VM_ARCH:-auto}" "$CUR_ARCH")
  [[ "$DO_FETCH" == "1" ]] && fetch_debian_netinst "$lin_arch"
  [[ "$DO_FETCH" == "1" && -n "$PICKED_ISO" ]] && src_iso="$PICKED_ISO"

  if [[ -z "$src_iso" || ! -f "$src_iso" ]]; then
    if [[ -n "$CUR_VM_DIR" && ! -f "$CUR_VM_DIR/Lin.vmx" ]]; then
      if prompt_fetch_netinst "$lin_arch"; then
        src_iso="$PICKED_ISO"
      else
        printf '%s %s\n' "$(T "未找到原版 Linux ISO：" "Linux ISO not found:")" "${src_iso:-<none>}" >&2
        printf '%s\n' "$(T "请将原版 Debian ISO 放到当前目录，或运行 ./build.sh vmware --fetch 自动拉取。" "Place a Debian ISO in the current directory, or run ./build.sh vmware --fetch.")" >&2
        return 1
      fi
    else
      printf '[WARN] %s %s\n' "$(T "未找到原版 ISO，仅刷新配置盘：" "Linux ISO not found; refreshing config ISO only:")" "$iso_out" >&2
    fi
  fi

  vdisk_mgr=$(vmware_lib -x vmware-vdiskmanager)
  if [[ -n "$CUR_VM_DIR" && ! -f "$CUR_VM_DIR/Lin.vmx" && -n "$vdisk_mgr" ]]; then
    calc_vm_resources "${VM_CPUS:-}" "${VM_MEM_MB:-}"
    confirm_vm_config vmware || return 0
    VMWARE_VM_DIR="$CUR_VM_DIR"
  fi
  local host_name="$CUR_HOST"
  echo "==> Building ${host_name} (VMware Fusion, ${lin_arch})..."
  render_stage "$host_name"
  if [[ -n "$src_iso" && -f "$src_iso" ]]; then
    prepare_unattended_boot "$src_iso" "$lin_arch" minimal || true
  fi

  local mkisofs_bin vol_label="OPONLIN"
  mkisofs_bin=$(vmware_lib -x mkisofs)

  rm -f "$TMP_ISO"
  if [[ -n "$mkisofs_bin" ]]; then
    if [[ -f "$STAGE/boot/grub/efi.img" ]]; then
      patch_efi_img "$STAGE/boot/grub/efi.img"
      "$mkisofs_bin" -J -joliet-long -r -V "$vol_label" -eltorito-platform efi -b boot/grub/efi.img -no-emul-boot -o "$TMP_ISO" "$STAGE" >/dev/null 2>&1
    else
      "$mkisofs_bin" -J -joliet-long -r -V "$vol_label" -o "$TMP_ISO" "$STAGE" >/dev/null 2>&1
    fi
  else
    hdiutil makehybrid -quiet -iso -joliet -default-volume-name "$vol_label" -o "$TMP_ISO" "$STAGE"
  fi
  mkdir -p "$(dirname "$iso_out")"
  mv -f "$TMP_ISO" "$iso_out"
  ls -lh "$iso_out"

  if [[ -n "${VMWARE_VM_DIR:-}" && -f "$VMWARE_VM_DIR/Lin.vmx" ]]; then
    if vmware_is_running; then
      printf '[WARN] %s\n' "$(T "VMware 虚拟机正在运行，引导盘已更新，建议关机后再刷新以生效。" "VMware VM is running; setup ISO updated—shut down VM to apply .vmx changes.")" >&2
    fi
    python3 - "$VMWARE_VM_DIR/Lin.vmx" "$iso_out" << 'PY'
import re, sys
p, iso = sys.argv[1], sys.argv[2]
with open(p, 'r', encoding='utf-8') as f:
    s = f.read()
s2 = re.sub(r'(?m)^sata0:1\.fileName\s*=\s*".*"$', f'sata0:1.fileName = "{iso}"', s)
s2 = re.sub(r'(?m)^sata0:1\.present\s*=\s*".*"$', 'sata0:1.present = "TRUE"', s2)
if s2 != s:
    with open(p, 'w', encoding='utf-8') as f:
        f.write(s2)
    print(f'Re-attached setup ISO: {p}')
PY
    printf '%s\n' "$(T "已刷新引导盘：$(basename "$iso_out")" "Refreshed boot ISO: $(basename "$iso_out")")"
    printf '%s\n' "$(T "下一步：" "Next steps:")"
    printf '  1. %s\n' "$(T "启动 $(basename "$VMWARE_VM_DIR")，登录后运行 /opt/oponlin/setup.sh" "Start $(basename "$VMWARE_VM_DIR") and run /opt/oponlin/setup.sh")"
    printf '  2. %s\n' "$(T "完成后回到 macOS 运行 $0 finish 收尾" "Return to macOS and run $0 finish to finalize")"
    return 0
  fi

  if [[ -n "${VMWARE_VM_DIR:-}" && ! -f "$VMWARE_VM_DIR/Lin.vmx" && -n "$vdisk_mgr" ]]; then
    local vm_vram_kb=4194304 vm_disk_gb="$CUR_DISK_GB" guest_os="arm-debian12-64" vm_uuid
    (( VM_MEM_MB >= 12288 )) && vm_vram_kb=8388608
    [[ "$lin_arch" != "arm64" ]] && guest_os="debian12-64"
    vm_uuid=$(python3 -c 'import uuid; b=uuid.uuid4().bytes; print("52 "+" ".join(f"{x:02x}" for x in b[1:8])+"-"+" ".join(f"{x:02x}" for x in b[8:16]))')

    mkdir -p "$VMWARE_VM_DIR"
    if [[ ! -f "$VMWARE_VM_DIR/Lin.vmdk" ]]; then
      "$vdisk_mgr" -c -s "${vm_disk_gb}GB" -a lsilogic -t 0 "$VMWARE_VM_DIR/Lin.vmdk" >/dev/null
    fi

    cat << VMXEOF > "$VMWARE_VM_DIR/Lin.vmx"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "22"
mks.enable3d = "TRUE"
svga.graphicsMemoryKB = "$vm_vram_kb"
gui.fitGuestUsingNativeDisplayResolution = "TRUE"
mainMem.useNamedFile = "FALSE"
pciBridge4.present = "TRUE"
pciBridge4.virtualDev = "pcieRootPort"
pciBridge4.functions = "8"
pciBridge5.present = "TRUE"
pciBridge5.virtualDev = "pcieRootPort"
pciBridge5.functions = "8"
pciBridge6.present = "TRUE"
pciBridge6.virtualDev = "pcieRootPort"
pciBridge6.functions = "8"
pciBridge7.present = "TRUE"
pciBridge7.virtualDev = "pcieRootPort"
pciBridge7.functions = "8"
vmci0.present = "TRUE"
hpet0.present = "TRUE"
nvram = "Lin.nvram"
virtualHW.productCompatibility = "hosted"
powerType.powerOff = "soft"
powerType.powerOn = "soft"
powerType.suspend = "soft"
powerType.reset = "soft"
displayName = "$host_name"
firmware = "efi"
guestOS = "$guest_os"
tools.syncTime = "TRUE"
tools.remindInstall = "FALSE"
tools.upgrade.policy = "upgradeAtPowerCycle"
sound.autoDetect = "TRUE"
sound.virtualDev = "hdaudio"
sound.fileName = "-1"
sound.present = "TRUE"
numvcpus = "$VM_CPUS"
cpuid.coresPerSocket = "$VM_CPUS"
memsize = "$VM_MEM_MB"
sata0.present = "TRUE"
nvme0.present = "TRUE"
nvme0:0.fileName = "Lin.vmdk"
nvme0:0.present = "TRUE"
sata0:1.deviceType = "cdrom-image"
sata0:1.fileName = "$iso_out"
sata0:1.present = "TRUE"
sata0:2.deviceType = "cdrom-image"
sata0:2.fileName = "${src_iso:-}"
sata0:2.present = "TRUE"
usb.present = "TRUE"
usb_xhci.present = "TRUE"
ethernet0.connectionType = "nat"
ethernet0.addressType = "generated"
ethernet0.linkStatePropagation.enable = "TRUE"
ethernet0.virtualDev = "vmxnet3"
ethernet0.present = "TRUE"
floppy0.present = "FALSE"
extendedConfigFile = "Lin.vmxf"
cleanShutdown = "TRUE"
uuid.action = "keep"
VMXEOF
    cat << VMXFEOF > "$VMWARE_VM_DIR/Lin.vmxf"
<?xml version="1.0"?>
<Foundry>
<VM>
<VMId type="string">$vm_uuid</VMId>
<ClientMetaData>
<clientMetaDataAttributes/>
<HistoryEventList/></ClientMetaData>
<vmxPathName type="string">Lin.vmx</vmxPathName></VM></Foundry>
VMXFEOF
    echo "Created VM: $VMWARE_VM_DIR (${VM_CPUS} vCPU, $((VM_MEM_MB/1024)) GB RAM, ${vm_disk_gb} GB disk)"
    printf '%s\n' "$(T "已生成：$(basename "$VMWARE_VM_DIR")（已自动挂载 $(basename "$iso_out") + 原盘 ISO）。" "Generated: $(basename "$VMWARE_VM_DIR") (auto-attached $(basename "$iso_out") + original ISO).")"
    printf '%s\n' "$(T "下一步：" "Next steps:")"
    printf '  1. %s\n' "$(T "打开 $(basename "$VMWARE_VM_DIR")，3 秒自动开始无人值守装机并重启" "Open $(basename "$VMWARE_VM_DIR") (auto-installs in 3s and reboots)")"
    printf '  2. %s\n' "$(T "首次登录自动运行 /opt/oponlin/setup.sh" "First login auto-runs /opt/oponlin/setup.sh")"
    printf '  3. %s\n' "$(T "回到 macOS 运行 $0 finish 收尾并建快照" "Return to macOS and run $0 finish to finalize & snapshot")"
    prompt_start_vm vmware "$VMWARE_VM_DIR"
  elif [[ -n "${VMWARE_VM_DIR:-}" && ! -f "$VMWARE_VM_DIR/Lin.vmx" && -z "$vdisk_mgr" ]]; then
    printf '[WARN] %s\n' "$(T "未检测到 VMware Fusion，已仅生成引导盘：${iso_out}。如需自动建机，请安装 VMware Fusion 后重跑 $0 vmware。" "VMware Fusion not found; generated setup ISO only: ${iso_out}. Install VMware Fusion and re-run $0 vmware to create the VM.")" >&2
  fi
}

build_thufur() {
  local src_iso img_out="$WORK_DIR/thufur-setup.img" lin_arch thufur_arch thufur_chipset
  CUR_HOST="${LIN_HOST:-Lin}"; CUR_VM_DIR="$THUFUR_VM_DIR"; CUR_DISK_GB="${VM_DISK_GB:-60}"; CUR_SSH_PORT="${SSH_PORT:-}"
  pick_src_iso ""
  src_iso="$CUR_ISO"
  lin_arch=$(detect_arch "$src_iso" "${VM_ARCH:-auto}" "$CUR_ARCH")
  [[ "$DO_FETCH" == "1" ]] && fetch_debian_netinst "$lin_arch"
  [[ "$DO_FETCH" == "1" && -n "$PICKED_ISO" ]] && src_iso="$PICKED_ISO"

  if [[ -z "$src_iso" || ! -f "$src_iso" ]]; then
    if [[ -n "$CUR_VM_DIR" && ! -f "$CUR_VM_DIR/config.toml" ]]; then
      if prompt_fetch_netinst "$lin_arch"; then
        src_iso="$PICKED_ISO"
      else
        printf '%s %s\n' "$(T "未找到原版 Linux ISO：" "Linux ISO not found:")" "${src_iso:-<none>}" >&2
        printf '%s\n' "$(T "请将原版 Debian ISO 放到当前目录，或运行 ./build.sh thufur --fetch 自动拉取。" "Place a Debian ISO in the current directory, or run ./build.sh thufur --fetch.")" >&2
        return 1
      fi
    else
      local warn_img="$img_out"
      [[ -n "$CUR_VM_DIR" ]] && warn_img="$CUR_VM_DIR/Disks/Setup.qcow2"
      printf '[WARN] %s %s\n' "$(T "未找到原版 ISO，仅刷新配置盘：" "Linux ISO not found; refreshing config image only:")" "$warn_img" >&2
    fi
  fi

  if [[ "$lin_arch" == "arm64" ]]; then
    thufur_arch="aarch64"; thufur_chipset="virt"
  else
    thufur_arch="x86_64"; thufur_chipset="q35"
  fi
  if [[ -n "$CUR_VM_DIR" && ! -f "$CUR_VM_DIR/config.toml" ]]; then
    calc_vm_resources "${VM_CPUS:-}" "${VM_MEM_MB:-}"
    confirm_vm_config thufur || return 0
    THUFUR_VM_DIR="$CUR_VM_DIR"
  fi
  local qcow2_out=""
  if [[ -n "${THUFUR_VM_DIR:-}" ]]; then
    qcow2_out="$THUFUR_VM_DIR/Disks/Setup.qcow2"
    img_out="/tmp/oponlin_setup_raw.img"
    if [[ -f "$THUFUR_VM_DIR/config.toml" ]] && thufur_is_running; then
      printf '[WARN] %s\n' "$(T "Thufur 虚拟机正在运行，建议关机后再刷新引导盘以避免客户机缓存不一致。" "Thufur VM is running; shut down VM before refreshing setup image to avoid stale FAT cache.")" >&2
    fi
  fi
  local host_name="$CUR_HOST"
  echo "==> Building ${host_name} (Thufur, ${lin_arch}/${thufur_chipset})..."
  render_stage "$host_name"
  if [[ -n "$src_iso" && -f "$src_iso" ]]; then
    prepare_unattended_boot "$src_iso" "$lin_arch" minimal || true
  fi

  local tools_iso=""
  tools_iso=$(thufur_tools_iso)
  if [[ -n "$tools_iso" ]]; then
    extract_iso "$tools_iso" "$STAGE/thufur-tools"
  else
    printf '[WARN] %s\n' "$(T "未找到 Thufur Tools.iso，引导盘不含驱动/剪贴板；可安装 Thufur 或设置 THUFUR_TOOLS_ISO 后重跑 $0 thufur 刷新（装完 Linux 也会自动回退 open-vm-tools）。" "Thufur Tools.iso not found; setup image omits Thufur Tools (install Thufur or set THUFUR_TOOLS_ISO and re-run $0 thufur; setup.sh falls back to open-vm-tools).")" >&2
  fi

  make_fat_img "$STAGE" "$img_out" OPONLIN 24
  if [[ -n "$qcow2_out" ]]; then
    raw_to_qcow2 "$img_out" "$qcow2_out"
    rm -f "$img_out"
  fi

  if [[ -z "${THUFUR_VM_DIR:-}" ]]; then
    printf '%s\n' "$(T "下一步：将 $img_out 挂载为虚拟机磁盘并从 UEFI 启动，自动装完后运行 /opt/oponlin/setup.sh。" "Next: attach $img_out, boot UEFI for unattended install, then run /opt/oponlin/setup.sh.")"
    return 0
  fi

  if [[ -f "$THUFUR_VM_DIR/config.toml" ]]; then
    python3 - "$THUFUR_VM_DIR/config.toml" << 'PY'
import re, sys
p = sys.argv[1]
with open(p, 'r', encoding='utf-8') as f:
    s = f.read()
s2 = re.sub(r'"Removable/Setup\.img"\s*,?\s*', '', s)
s2 = re.sub(r'(?m)^removable\s*=\s*"Removable/Setup\.img"\n?', '', s2)
if 'Disks/Setup.qcow2' not in s2:
    s2 = re.sub(r'(?m)^(media\s*=\s*\[[^\]]*?)(\])', lambda m: m.group(1) + (', ' if m.group(1).rstrip().endswith('"') else '') + '"Disks/Setup.qcow2"' + m.group(2), s2, count=1)
if s2 != s:
    with open(p, 'w', encoding='utf-8') as f:
        f.write(s2)
PY
    rm -f "$THUFUR_VM_DIR/Removable/Setup.img"
    echo "Updated setup disk: $THUFUR_VM_DIR/Disks/Setup.qcow2"
    printf '%s\n' "$(T "下一步：" "Next steps:")"
    printf '  1. %s\n' "$(T "启动 $(basename "$THUFUR_VM_DIR")，运行 /opt/oponlin/setup.sh" "Start $(basename "$THUFUR_VM_DIR") and run /opt/oponlin/setup.sh")"
    printf '  2. %s\n' "$(T "完成后回到 macOS 运行 $0 finish 收尾" "Return to macOS and run $0 finish to finalize")"
    return 0
  fi

  local thufur_bin qemu_img_bin
  thufur_bin=$(thufur_cli)
  qemu_img_bin=$(command -v qemu-img 2>/dev/null || true)

  local vm_disk_gb="$CUR_DISK_GB" vm_uuid media_list='"Disks/Disk.qcow2", "Disks/Setup.qcow2"' ssh_port_toml=""
  vm_uuid=$(python3 -c 'import uuid; print(uuid.uuid4())')
  if [[ -n "${CUR_SSH_PORT:-}" ]]; then
    ssh_port_toml=$(printf '\n[[network.port_mappings]]\nprotocol = "tcp"\nhost_port = %s\nguest_port = 22' "$CUR_SSH_PORT")
  fi

  mkdir -p "$THUFUR_VM_DIR/Disks" "$THUFUR_VM_DIR/Images" "$THUFUR_VM_DIR/Removable"
  if [[ ! -f "$THUFUR_VM_DIR/Disks/Disk.qcow2" ]]; then
    if [[ -n "$thufur_bin" ]]; then
      "$thufur_bin" disk create "$THUFUR_VM_DIR/Disks/Disk.qcow2" "${vm_disk_gb}G" >/dev/null
    elif [[ -n "$qemu_img_bin" ]]; then
      "$qemu_img_bin" create -q -f qcow2 "$THUFUR_VM_DIR/Disks/Disk.qcow2" "${vm_disk_gb}G"
    else
      python3 - "$THUFUR_VM_DIR/Disks/Disk.qcow2" "$vm_disk_gb" << 'PY'
import struct, sys
path = sys.argv[1]
size_gb = int(sys.argv[2])
bits, size = 16, size_gb << 30
cluster = 1 << bits
l1_size = (size + cluster * (cluster // 8) - 1) // (cluster * (cluster // 8))
l1_clusters = max(1, (l1_size * 8 + cluster - 1) // cluster)
used = 3 + l1_clusters
hdr = bytearray(104)
hdr[0:4] = b'QFI\xfb'
struct.pack_into('>I', hdr, 4, 3)
struct.pack_into('>IQ', hdr, 20, bits, size)
struct.pack_into('>IQQI', hdr, 36, l1_size, 3 * cluster, cluster, 1)
struct.pack_into('>II', hdr, 96, 4, 104)
with open(path, 'wb') as f:
    f.write(hdr)
    f.seek(cluster)
    f.write(struct.pack('>Q', 2 * cluster))
    f.seek(2 * cluster)
    f.write(b'\x00\x01' * used)
    f.truncate(used * cluster)
PY
    fi
  fi

  if [[ -n "$src_iso" && -f "$src_iso" ]]; then
    local iso_base
    iso_base=$(basename "$src_iso")
    cp -c "$src_iso" "$THUFUR_VM_DIR/Images/$iso_base" 2>/dev/null || cp "$src_iso" "$THUFUR_VM_DIR/Images/$iso_base"
    media_list="\"Disks/Disk.qcow2\", \"Disks/Setup.qcow2\", \"Images/$iso_base\""
  fi

  cat << TOMLEOF > "$THUFUR_VM_DIR/config.toml"
id = "$vm_uuid"
name = "$host_name"

[guest]
kind = "linux"

[hardware]
architecture = "$thufur_arch"
chipset = "$thufur_chipset"
cpus = $VM_CPUS
memory = $VM_MEM_MB
tpm = true
serial = false
vmport = true

[boot]
firmware = "uefi"
secure_boot = false

[graphics]
enabled = true
auto_resize = true

[audio]
enabled = true
input = true

[network]
enabled = true
mode = "nat"
${ssh_port_toml}

[storage]
media = [$media_list]

[tools]
clipboard = "both"
commands = true
TOMLEOF

  [[ -n "$thufur_bin" ]] && "$thufur_bin" check "$THUFUR_VM_DIR" >/dev/null 2>&1 || true
  echo "Created VM: $THUFUR_VM_DIR (${VM_CPUS} vCPU, $((VM_MEM_MB/1024)) GB RAM, ${vm_disk_gb} GB disk)"
  printf '%s\n' "$(T "已生成：$(basename "$THUFUR_VM_DIR")（内含系统盘 + 无人值守引导盘 Disks/Setup.qcow2 + 原盘 ISO 副本）。" "Generated: $(basename "$THUFUR_VM_DIR") (system disk + unattended Disks/Setup.qcow2 + original ISO).")"
  printf '%s\n' "$(T "下一步：" "Next steps:")"
  printf '  1. %s\n' "$(T "启动 $(basename "$THUFUR_VM_DIR")，3 秒自动开始无人值守装机并重启" "Start $(basename "$THUFUR_VM_DIR") (auto-installs in 3s and reboots)")"
  printf '  2. %s\n' "$(T "SSH 就绪后自动运行 /opt/oponlin/setup.sh（或首次登录自动触发）" "Auto-runs /opt/oponlin/setup.sh via SSH (or on first login)")"
  printf '  3. %s\n' "$(T "回到 macOS 运行 $0 finish 收尾并建快照" "Return to macOS and run $0 finish to finalize & snapshot")"
  prompt_start_vm thufur "$THUFUR_VM_DIR"
  if (( VM_STARTED == 1 )); then
    wait_thufur_install_and_setup
  fi
}

build_disk() {
  local src_iso img_out="$WORK_DIR/oponlin-auto.img" lin_arch
  CUR_HOST="${LIN_HOST:-Lin}"
  pick_src_iso ""
  src_iso="$CUR_ISO"
  lin_arch=$(detect_arch "$src_iso" "${VM_ARCH:-auto}" "$CUR_ARCH")
  [[ "$DO_FETCH" == "1" ]] && fetch_debian_netinst "$lin_arch"
  [[ "$DO_FETCH" == "1" && -n "$PICKED_ISO" ]] && src_iso="$PICKED_ISO"

  if [[ -z "$src_iso" || ! -f "$src_iso" ]]; then
    if prompt_fetch_netinst "$lin_arch"; then
      src_iso="$PICKED_ISO"
    else
      printf '%s %s\n' "$(T "未找到原版 Linux ISO：" "Linux ISO not found:")" "${src_iso:-<none>}" >&2
      printf '%s\n' "$(T "请将原版 Debian ISO 放到当前目录，或运行 ./build.sh disk --fetch 自动拉取。" "Place a Debian ISO in the current directory, or run ./build.sh disk --fetch.")" >&2
      return 1
    fi
  fi

  confirm_vm_config disk || return 0
  local host_name="$CUR_HOST"
  echo "==> Building ${host_name} (physical unattended image, ${lin_arch})..."
  render_stage "$host_name"
  if ! prepare_unattended_boot "$src_iso" "$lin_arch" full; then
    printf '%s\n' "$(T "物理机无人值守镜像需要官方 Debian netinst ISO。" "Physical unattended image requires an official Debian netinst ISO.")" >&2
    return 1
  fi
  make_fat_img "$STAGE" "$img_out" OPONLIN 48
  printf '%s\n' "$(T "已生成完整无人值守安装盘：$(basename "$img_out")。" "Generated full unattended installer image: $(basename "$img_out").")"
  printf '%s\n' "$(T "下一步：" "Next steps:")"
  printf '  1. %s\n' "$(T "写入 1 张 U 盘（或挂载后把全部文件拷到目标机 FAT32 分区根目录）" "Flash to 1 USB drive (or copy all files to a FAT32 partition root)")"
  printf '  2. %s\n' "$(T "目标机 UEFI 启动，自动装完并重启" "Boot target machine via UEFI for unattended install & reboot")"
  printf '  3. %s\n' "$(T "首次登录自动运行 /opt/oponlin/setup.sh" "First login auto-runs /opt/oponlin/setup.sh")"
  prompt_flash_usb "$img_out"
}

prompt_flash_usb() {
  local img_path="$1" devs=() names=() sizes=() d info name size i pick idx target confirm
  [[ -t 0 && -f "$img_path" ]] || return 0
  while IFS= read -r d; do
    [[ -n "$d" ]] && devs+=("$d")
  done < <(diskutil list external physical 2>/dev/null | awk '/^\/dev\/disk[0-9]+/{sub("^/dev/","",$1); print $1}')
  (( ${#devs[@]} == 0 )) && return 0
  printf '%s\n' "$(T "检测到外置物理 U 盘：" "Detected external physical USB drive(s):")"
  for (( i=0; i<${#devs[@]}; i++ )); do
    info=$(diskutil info "/dev/${devs[i]}" 2>/dev/null || true)
    name=$(printf '%s\n' "$info" | awk -F': *' '/Device \/ Media Name/{print $2; exit}')
    size=$(printf '%s\n' "$info" | awk -F': *' '/Disk Size/{print $2; exit}')
    names+=("${name:-USB}")
    sizes+=("${size:-?}")
    printf '  [%d] /dev/%s  %s (%s)\n' "$((i+1))" "${devs[i]}" "${names[i]}" "${sizes[i]}"
  done
  ask_yn "$(T "是否直接将 $(basename "$img_path") 写入上述外置 U 盘？（将清空所选 U 盘）" "Flash $(basename "$img_path") directly to one of the USB drive(s) above? (erases selected drive)")" N || return 0
  if (( ${#devs[@]} == 1 )); then
    idx=0
  else
    read -r -p "$(T "请选择要写入的 U 盘编号 [1-${#devs[@]}]: " "Select USB drive [1-${#devs[@]}]: ")" pick || return 0
    if ! [[ "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > ${#devs[@]} )); then
      printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2
      return 0
    fi
    idx=$((pick - 1))
  fi
  target="${devs[idx]}"
  read -r -p "$(T "确认清空并写入 /dev/${target}（${names[idx]}，${sizes[idx]}）？输入 WIPE 继续: " "Confirm wiping and flashing /dev/${target} (${names[idx]}, ${sizes[idx]})? Type WIPE to continue: ")" confirm || return 0
  if [[ "$confirm" != "WIPE" ]]; then
    printf '%s\n' "$(T "已取消写盘。" "USB flash cancelled.")"
    return 0
  fi
  diskutil unmountDisk "/dev/$target" >/dev/null
  local dd_opts=()
  dd if=/dev/null of=/dev/null status=progress 2>/dev/null && dd_opts=(status=progress)
  sudo dd if="$img_path" of="/dev/r${target}" bs=4m ${dd_opts[@]+"${dd_opts[@]}"}
  sync
  diskutil eject "/dev/$target" >/dev/null 2>&1 || true
  printf '%s /dev/%s\n' "$(T "已写入并安全弹出 U 盘：" "Flashed and safely ejected USB drive:")" "$target"
}

ask_yn() {
  local prompt="$1" default="${2:-Y}" ans
  if [[ "$default" == "Y" ]]; then
    read -r -p "$prompt [Y/n]: " ans || return 1
    [[ -z "$ans" || "$ans" =~ ^[Yy] ]]
  else
    read -r -p "$prompt [y/N]: " ans || return 1
    [[ "$ans" =~ ^[Yy] ]]
  fi
}

prompt_start_vm() {
  local plat="$1" vm_dir="$2" mode="${3:-install}" vmrun_bin prompt_msg
  VM_STARTED=0
  [[ -t 0 && -d "$vm_dir" ]] || return 0
  if [[ "$mode" == "use" ]]; then
    prompt_msg="$(T "是否立即启动 $(basename "$vm_dir")？" "Start $(basename "$vm_dir") now?")"
  else
    prompt_msg="$(T "是否立即启动 $(basename "$vm_dir") 开始安装？" "Start $(basename "$vm_dir") now to begin installation?")"
  fi
  if ask_yn "$prompt_msg" Y; then
    VM_STARTED=1
    if [[ "$plat" == "vmware" ]]; then
      vmrun_bin=$(vmware_lib -x vmrun)
      if [[ -n "$vmrun_bin" && -f "$vm_dir/Lin.vmx" ]]; then
        "$vmrun_bin" start "$vm_dir/Lin.vmx" gui >/dev/null 2>&1 || open "$vm_dir"
      else
        open "$vm_dir"
      fi
    else
      open "$vm_dir"
      printf '%s\n' "$(T "已在 Thufur 打开 $(basename "$vm_dir")，请在窗口中点击启动按钮。" "Opened $(basename "$vm_dir") in Thufur; click Start in the window.")"
    fi
  fi
}

probe_ssh_banner() {
  local port="$1"
  python3 - "$port" << 'PY' 2>/dev/null
import socket, sys
try:
    s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), 3)
    s.settimeout(3)
    d = s.recv(32)
    s.close()
    sys.exit(0 if d.startswith(b"SSH-") else 1)
except Exception:
    sys.exit(1)
PY
}

verify_thufur_setup_reboot() {
  local ssh_port="$1" did_reboot=0 w=0 check_rc=0
  sleep 3
  if thufur_is_running && ! probe_ssh_banner "$ssh_port"; then
    did_reboot=1
    printf '%s\n' "$(T "检测到连接断开，等待虚拟机重启完成..." "Connection dropped; waiting for VM reboot to settle...")"
    while (( w < 60 )) && thufur_is_running && ! probe_ssh_banner "$ssh_port"; do
      sleep 3
      w=$((w + 3))
    done
  fi
  if probe_ssh_banner "$ssh_port"; then
    ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -p "$ssh_port" "${LIN_USER:-admin}@127.0.0.1" 'test -f /opt/oponlin/.done' >/dev/null 2>&1 || check_rc=$?
    (( check_rc == 0 )) && return 0
    (( check_rc == 1 )) && return 1
    (( did_reboot == 1 )) && return 0
  fi
  return 1
}

wait_thufur_install_and_setup() {
  local ssh_port elapsed=0 max_wait=900 seen_running=0
  [[ -t 0 ]] || return 0
  ssh_port=$(thufur_ssh_port)
  [[ -n "$ssh_port" ]] || return 0
  ask_yn "$(T "是否等待无人值守装机完成（约 3 分钟）并自动通过 SSH 运行 /opt/oponlin/setup.sh？" "Wait for unattended install (~3 min) and auto-run /opt/oponlin/setup.sh via SSH?")" Y || return 0
  printf '%s\n' "$(T "正在等待 Debian 装机完成并开启 SSH（按 Ctrl+C 可随时退出）..." "Waiting for Debian install & SSH (press Ctrl+C anytime)...")"
  while (( elapsed < max_wait )); do
    thufur_is_running && seen_running=1
    if probe_ssh_banner "$ssh_port"; then
      sleep 2
      printf '\n%s\n' "$(T "SSH 已就绪，正在连接并运行 /opt/oponlin/setup.sh..." "SSH ready. Connecting to run /opt/oponlin/setup.sh...")"
      local lang_flag="--en" ssh_rc=0
      (( IS_ZH == 1 )) && lang_flag="--zh"
      ssh -t -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p "$ssh_port" "${LIN_USER:-admin}@127.0.0.1" "sudo -E /opt/oponlin/setup.sh ${lang_flag}" || ssh_rc=$?
      if (( ssh_rc == 255 )); then
        if verify_thufur_setup_reboot "$ssh_port"; then
          printf '[INFO] %s\n' "$(T "已确认 setup.sh 完成并重启就绪，继续后续收尾流程。" "Confirmed setup.sh completed and VM rebooted; continuing to finalize.")"
        else
          printf '[WARN] %s\n' "$(T "SSH 连接中断且未检测到 /opt/oponlin/.done，已跳过自动收尾。修复或重试后可运行 $0 finish。" "SSH disconnected without /opt/oponlin/.done; skipping finalize. Re-run $0 finish after fixing.")" >&2
          return 1
        fi
      elif (( ssh_rc != 0 )); then
        printf '[WARN] %s\n' "$(T "/opt/oponlin/setup.sh 执行未成功退出（代码 ${ssh_rc}），已跳过自动收尾。修复或重试后可运行 $0 finish。" "/opt/oponlin/setup.sh exited with code ${ssh_rc}; skipping finalize. Re-run $0 finish after fixing.")" >&2
        return 1
      fi
      if ask_yn "$(T "是否立即执行收尾（关机、弹出安装介质并创建基线快照）？" "Finalize now (shut down, eject media & create Baseline snapshot)?")" Y; then
        finish_thufur
      fi
      return 0
    fi
    if (( seen_running == 1 )) && ! thufur_is_running; then
      printf '\n%s\n' "$(T "检测到虚拟机已关闭，停止等待。后续可随时运行 $0 finish 收尾。" "VM stopped; exiting wait. Run '$0 finish' anytime later.")"
      return 0
    fi
    sleep 5
    elapsed=$((elapsed + 5))
    if (( elapsed % 15 == 0 )); then
      if (( seen_running == 0 )); then
        printf '\r%s (%dm%02ds)' "$(T "等待在 Thufur 窗口点击启动..." "Waiting for VM start in Thufur...")" "$((elapsed / 60))" "$((elapsed % 60))"
      else
        printf '\r%s (%dm%02ds)' "$(T "等待装机完成并开启 SSH..." "Waiting for install & SSH...")" "$((elapsed / 60))" "$((elapsed % 60))"
      fi
    fi
  done
  printf '\n%s\n' "$(T "等待超时（15 分钟），请检查虚拟机窗口；装完后可随时运行 $0 finish。" "Wait timed out (15m). Check VM window and run '$0 finish' when ready.")"
}

thufur_ssh_port() {
  awk -F'=' '/^[[:space:]]*host_port[[:space:]]*=/{gsub(/[^0-9]/,"",$2); print $2; exit}' "$THUFUR_VM_DIR/config.toml" 2>/dev/null || true
}

ssh_thufur() {
  local ssh_port
  if [[ -z "${THUFUR_VM_DIR:-}" || ! -f "$THUFUR_VM_DIR/config.toml" ]]; then
    echo "Thufur VM not found: ${THUFUR_VM_DIR:-<unset>}" >&2
    return 1
  fi
  ssh_port=$(thufur_ssh_port)
  if [[ -z "$ssh_port" ]]; then
    printf '%s\n' "$(T "未在 config.toml 中检测到 SSH 端口映射。" "No SSH port mapping found in config.toml.")" >&2
    return 1
  fi
  if ! thufur_is_running; then
    printf '%s\n' "$(T "Thufur 虚拟机未运行。" "Thufur VM is not running.")" >&2
    if [[ -t 0 ]]; then
      prompt_start_vm thufur "$THUFUR_VM_DIR" use
      return 0
    fi
    return 1
  fi
  exec ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -p "$ssh_port" "${LIN_USER:-admin}@127.0.0.1" "$@"
}

vmware_is_running() {
  [[ -n "${VMWARE_VM_DIR:-}" ]] && ls -d "$VMWARE_VM_DIR"/*.lck >/dev/null 2>&1
}

thufur_is_running() {
  [[ -n "${THUFUR_VM_DIR:-}" && -f "$THUFUR_VM_DIR/Disks/Disk.qcow2" ]] && lsof "$THUFUR_VM_DIR/Disks/Disk.qcow2" >/dev/null 2>&1
}

vmware_has_media() {
  [[ -n "${VMWARE_VM_DIR:-}" && -f "$VMWARE_VM_DIR/Lin.vmx" ]] && grep -qE '^sata0:[12]\.present[[:space:]]*=[[:space:]]*"TRUE"' "$VMWARE_VM_DIR/Lin.vmx"
}

thufur_has_media() {
  [[ -n "${THUFUR_VM_DIR:-}" && -f "$THUFUR_VM_DIR/config.toml" ]] || return 1
  grep -qE '^removable[[:space:]]*=|^media[[:space:]]*=.*(Images/|Disks/Setup\.qcow2|Removable/)' "$THUFUR_VM_DIR/config.toml" && return 0
  ls "$THUFUR_VM_DIR/Images"/*.iso "$THUFUR_VM_DIR/Disks/Setup.qcow2" "$THUFUR_VM_DIR/Removable/Setup.img" >/dev/null 2>&1
}

snapshot_vmware() {
  local custom_name="${1:-}" vmrun_bin snap_name
  if [[ -z "${VMWARE_VM_DIR:-}" || ! -f "$VMWARE_VM_DIR/Lin.vmx" ]]; then
    echo "VMware VM not found: ${VMWARE_VM_DIR:-<unset>}" >&2; return 1
  fi
  if vmware_is_running; then
    printf '%s\n' "$(T "VMware 虚拟机正在运行，请先关机后再创建快照。" "VMware VM is running; shut it down before taking a snapshot.")" >&2
    return 1
  fi
  vmrun_bin=$(vmware_lib -x vmrun)
  if [[ -z "$vmrun_bin" ]]; then
    printf '%s\n' "$(T "未检测到 vmrun，请在 VMware Fusion 中手动创建快照。" "vmrun not found; please create a snapshot in VMware Fusion.")"
    return 0
  fi
  snap_name="${custom_name:-Baseline}"
  if [[ -z "$custom_name" ]] && "$vmrun_bin" listSnapshots "$VMWARE_VM_DIR/Lin.vmx" 2>/dev/null | grep -qx "Baseline"; then
    snap_name="Snap-$(date +%Y%m%d-%H%M%S)"
  fi
  if ask_yn "$(T "是否为 $(basename "$VMWARE_VM_DIR") 创建快照（${snap_name}）？" "Create snapshot (${snap_name}) for $(basename "$VMWARE_VM_DIR")?")" Y; then
    "$vmrun_bin" snapshot "$VMWARE_VM_DIR/Lin.vmx" "$snap_name"
    printf '%s %s\n' "$(T "已创建快照：" "Created snapshot:")" "$snap_name"
    if [[ "${FUNCNAME[1]:-}" != finish_* ]]; then
      printf '%s\n' "$(T "下一步：可直接启动 $(basename "$VMWARE_VM_DIR") 使用；需要回滚时先关机再运行 $0 restore。" "Next: start $(basename "$VMWARE_VM_DIR") as usual; to roll back later, shut down and run $0 restore.")"
    fi
  fi
}

snapshot_thufur() {
  local custom_name="${1:-}" thufur_bin
  if [[ -z "${THUFUR_VM_DIR:-}" || ! -f "$THUFUR_VM_DIR/config.toml" ]]; then
    echo "Thufur VM not found: ${THUFUR_VM_DIR:-<unset>}" >&2; return 1
  fi
  if thufur_is_running; then
    printf '%s\n' "$(T "Thufur 虚拟机正在运行，请先关机后再创建快照。" "Thufur VM is running; shut it down before taking a snapshot.")" >&2
    return 1
  fi
  thufur_bin=$(thufur_cli)
  if [[ -n "$thufur_bin" ]]; then
    local snap_name="${custom_name:-Baseline}"
    if [[ -z "$custom_name" ]] && "$thufur_bin" snapshot list "$THUFUR_VM_DIR" 2>/dev/null | awk -F'	' '$NF == "Baseline" { found=1 } END { exit !found }'; then
      snap_name="Snap-$(date +%Y%m%d-%H%M%S)"
    fi
    if ask_yn "$(T "是否为 $(basename "$THUFUR_VM_DIR") 创建快照（${snap_name}）？" "Create snapshot (${snap_name}) for $(basename "$THUFUR_VM_DIR")?")" Y; then
      if "$thufur_bin" snapshot create "$THUFUR_VM_DIR" "$snap_name"; then
        printf '%s %s\n' "$(T "已创建快照：" "Created snapshot:")" "$snap_name"
        if [[ "${FUNCNAME[1]:-}" != finish_* ]]; then
          printf '%s\n' "$(T "下一步：可直接启动 $(basename "$THUFUR_VM_DIR") 使用；需要回滚时先关机再运行 $0 restore。" "Next: start $(basename "$THUFUR_VM_DIR") as usual; to roll back later, shut down and run $0 restore.")"
        fi
      else
        printf '[WARN] %s\n' "$(T "自动创建快照失败，请稍后重试或手动备份虚拟机目录。" "Snapshot failed; retry later or back up the VM bundle manually.")" >&2
      fi
    fi
    return 0
  fi
  local snap_base="${THUFUR_VM_DIR%/}" snap_dir snap_name snap_hint
  snap_base="${snap_base%.thufur}"
  if [[ -n "$custom_name" ]]; then
    if [[ "$custom_name" == */* || "$custom_name" == *..* ]]; then
      printf '%s %s\n' "$(T "无效快照名（不能包含 / 或 ..）：" "Invalid snapshot name (cannot contain / or ..):")" "$custom_name" >&2
      return 1
    fi
    snap_dir="${snap_base}-${custom_name}.thufur"
  else
    snap_dir="${snap_base}-Baseline.thufur"
    [[ -e "$snap_dir" ]] && snap_dir="${snap_base}-$(date +%Y%m%d-%H%M%S).thufur"
  fi
  if [[ -e "$snap_dir" ]]; then
    printf '%s %s\n' "$(T "快照目录已存在：" "Snapshot already exists:")" "$snap_dir" >&2
    return 1
  fi
  snap_name=$(basename "$snap_dir")
  if df -T apfs "$THUFUR_VM_DIR" >/dev/null 2>&1; then
    snap_hint=$(T "APFS 零拷贝" "APFS zero-copy clone")
  else
    snap_hint=$(T "整包复制，非 APFS 卷" "full bundle copy, non-APFS")
  fi
  if ask_yn "$(T "是否为 $(basename "$THUFUR_VM_DIR") 创建快照备份（${snap_name}，${snap_hint}）？" "Create snapshot backup for $(basename "$THUFUR_VM_DIR") (${snap_name}, ${snap_hint})?")" Y; then
    if (cp -c -R "$THUFUR_VM_DIR" "$snap_dir" 2>/dev/null || { rm -rf "$snap_dir" && cp -R "$THUFUR_VM_DIR" "$snap_dir"; }); then
      rm -f "$snap_dir/.lock"
      printf '%s %s\n' "$(T "已创建快照备份：" "Created snapshot backup:")" "$snap_dir"
      if [[ "${FUNCNAME[1]:-}" != finish_* ]]; then
        printf '%s\n' "$(T "下一步：可直接启动 $(basename "$THUFUR_VM_DIR") 使用；需要回滚时先关机再运行 $0 restore。" "Next: start $(basename "$THUFUR_VM_DIR") as usual; to roll back later, shut down and run $0 restore.")"
      fi
    else
      rm -rf "$snap_dir"
      printf '[WARN] %s\n' "$(T "快照备份失败。" "Snapshot backup failed.")" >&2
      return 1
    fi
  fi
}

restore_vmware() {
  local target_name="${1:-}" vmrun_bin snaps=() line i pick
  if [[ -z "${VMWARE_VM_DIR:-}" || ! -f "$VMWARE_VM_DIR/Lin.vmx" ]]; then
    echo "VMware VM not found: ${VMWARE_VM_DIR:-<unset>}" >&2; return 1
  fi
  if vmware_is_running; then
    printf '%s\n' "$(T "VMware 虚拟机正在运行，请先关机后再还原快照。" "VMware VM is running; shut it down before restoring.")" >&2
    return 1
  fi
  vmrun_bin=$(vmware_lib -x vmrun)
  if [[ -z "$vmrun_bin" ]]; then
    printf '%s\n' "$(T "未检测到 vmrun，请在 VMware Fusion 中手动还原快照。" "vmrun not found; please restore in VMware Fusion.")" >&2
    return 1
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] && snaps+=("$line")
  done < <("$vmrun_bin" listSnapshots "$VMWARE_VM_DIR/Lin.vmx" 2>/dev/null | tail -n +2)
  if (( ${#snaps[@]} == 0 )); then
    printf '%s\n' "$(T "未找到可还原的 VMware 快照。" "No VMware snapshots found.")" >&2
    return 1
  fi
  if [[ -z "$target_name" ]]; then
    if (( ${#snaps[@]} == 1 )); then
      target_name="${snaps[0]}"
    elif [[ ! -t 0 ]]; then
      printf '%s\n' "$(T "存在多个快照，非交互模式请指定快照名：$0 restore vmware <快照名>" "Multiple snapshots found; specify name: $0 restore vmware <name>")" >&2
      return 1
    else
      printf '%s\n' "$(T "检测到 $(basename "$VMWARE_VM_DIR") 的可用快照：" "Available snapshots for $(basename "$VMWARE_VM_DIR"):")"
      for (( i=0; i<${#snaps[@]}; i++ )); do printf '  [%d] %s\n' "$((i+1))" "${snaps[i]}"; done
      read -r -p "$(T "请选择要还原的快照 [默认 1]: " "Select snapshot to restore [default 1]: ")" pick || return 1
      pick="${pick:-1}"
      if ! [[ "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > ${#snaps[@]} )); then
        printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2; return 1
      fi
      target_name="${snaps[pick-1]}"
    fi
  fi
  if ask_yn "$(T "确认将 $(basename "$VMWARE_VM_DIR") 还原到快照「${target_name}」？当前未保存更改将丢失" "Restore $(basename "$VMWARE_VM_DIR") to snapshot '${target_name}'? Current changes will be lost")" N; then
    "$vmrun_bin" revertToSnapshot "$VMWARE_VM_DIR/Lin.vmx" "$target_name"
    printf '%s %s\n' "$(T "已还原到快照：" "Restored to snapshot:")" "$target_name"
    printf '%s\n' "$(T "下一步：原快照已保留，可直接启动 $(basename "$VMWARE_VM_DIR") 继续使用。" "Next: snapshot kept intact; start $(basename "$VMWARE_VM_DIR") to continue.")"
    prompt_start_vm vmware "$VMWARE_VM_DIR" use
  fi
}

restore_thufur() {
  local target_name="${1:-}" thufur_bin
  if [[ -z "${THUFUR_VM_DIR:-}" || ! -f "$THUFUR_VM_DIR/config.toml" ]]; then
    echo "Thufur VM not found: ${THUFUR_VM_DIR:-<unset>}" >&2; return 1
  fi
  if thufur_is_running; then
    printf '%s\n' "$(T "Thufur 虚拟机正在运行，请先关机后再还原快照。" "Thufur VM is running; shut it down before restoring.")" >&2
    return 1
  fi
  thufur_bin=$(thufur_cli)
  if [[ -n "$thufur_bin" ]]; then
    local snap_ids=() snap_labels=() sid sts sname target_id="" target_label="" i pick
    while IFS=$'\t' read -r sid sts sname; do
      [[ -z "$sid" && -z "$sname" ]] && continue
      if [[ -z "$sname" ]]; then
        sname="$sid"; sts="-"
      fi
      if [[ "$sid" != "-" && -n "$sid" ]]; then
        snap_ids+=("$sid")
      else
        snap_ids+=("$sname")
      fi
      if [[ "$sts" != "-" && -n "$sts" ]]; then
        snap_labels+=("${sname} (${sts})")
      else
        snap_labels+=("$sname")
      fi
    done < <("$thufur_bin" snapshot list "$THUFUR_VM_DIR" 2>/dev/null || true)
    if (( ${#snap_ids[@]} == 0 )); then
      printf '%s\n' "$(T "未找到可还原的 Thufur 快照。" "No Thufur snapshots found.")" >&2
      return 1
    fi
    if [[ -z "$target_name" ]]; then
      if (( ${#snap_ids[@]} == 1 )); then
        target_id="${snap_ids[0]}"
        target_label="${snap_labels[0]}"
      elif [[ ! -t 0 ]]; then
        printf '%s\n' "$(T "存在多个快照，非交互模式请指定快照名：$0 restore thufur <快照名>" "Multiple snapshots found; specify name: $0 restore thufur <name>")" >&2
        return 1
      else
        printf '%s\n' "$(T "检测到 $(basename "$THUFUR_VM_DIR") 的可用快照：" "Available snapshots for $(basename "$THUFUR_VM_DIR"):")"
        for (( i=0; i<${#snap_labels[@]}; i++ )); do printf '  [%d] %s\n' "$((i+1))" "${snap_labels[i]}"; done
        read -r -p "$(T "请选择要还原的快照 [默认 1]: " "Select snapshot to restore [default 1]: ")" pick || return 1
        pick="${pick:-1}"
        if ! [[ "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > ${#snap_ids[@]} )); then
          printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2; return 1
        fi
        target_id="${snap_ids[pick-1]}"
        target_label="${snap_labels[pick-1]}"
      fi
    else
      target_id="$target_name"
      target_label="$target_name"
    fi
    if ask_yn "$(T "确认将 $(basename "$THUFUR_VM_DIR") 还原到快照「${target_label}」？当前未保存更改将丢失" "Restore $(basename "$THUFUR_VM_DIR") to snapshot '${target_label}'? Current changes will be lost")" N; then
      "$thufur_bin" snapshot restore "$THUFUR_VM_DIR" "$target_id"
      printf '%s %s\n' "$(T "已还原到快照：" "Restored to snapshot:")" "$target_label"
      printf '%s\n' "$(T "下一步：原快照已保留，可直接启动 $(basename "$THUFUR_VM_DIR") 继续使用。" "Next: snapshot kept intact; start $(basename "$THUFUR_VM_DIR") to continue.")"
      prompt_start_vm thufur "$THUFUR_VM_DIR" use
    fi
    return 0
  fi

  local snap_base="${THUFUR_VM_DIR%/}" snap_dir="" snaps=() d i pick snap_hint tmp_restore
  snap_base="${snap_base%.thufur}"
  if [[ -n "$target_name" ]]; then
    if [[ -d "$target_name" && -f "$target_name/config.toml" ]]; then
      snap_dir="$target_name"
    elif [[ -d "${snap_base}-${target_name}.thufur" ]]; then
      snap_dir="${snap_base}-${target_name}.thufur"
    else
      printf '%s %s\n' "$(T "未找到指定快照备份：" "Snapshot backup not found:")" "$target_name" >&2
      return 1
    fi
  else
    shopt -s nullglob
    for d in "${snap_base}"-*.thufur; do
      [[ -f "$d/config.toml" ]] && snaps+=("$d")
    done
    shopt -u nullglob
    if (( ${#snaps[@]} == 0 )); then
      printf '%s\n' "$(T "未找到快照备份目录（如 $(basename "${snap_base}-Baseline.thufur")）。" "No snapshot backups found (e.g. $(basename "${snap_base}-Baseline.thufur")).")" >&2
      return 1
    elif (( ${#snaps[@]} == 1 )); then
      snap_dir="${snaps[0]}"
    elif [[ ! -t 0 ]]; then
      printf '%s\n' "$(T "存在多个快照备份，非交互模式请指定名称：$0 restore thufur <名称>" "Multiple snapshot backups found; specify name: $0 restore thufur <name>")" >&2
      return 1
    else
      printf '%s\n' "$(T "检测到 $(basename "$THUFUR_VM_DIR") 的可用快照备份：" "Available snapshot backups for $(basename "$THUFUR_VM_DIR"):")"
      for (( i=0; i<${#snaps[@]}; i++ )); do printf '  [%d] %s\n' "$((i+1))" "$(basename "${snaps[i]}")"; done
      read -r -p "$(T "请选择要还原的快照 [默认 1]: " "Select snapshot to restore [default 1]: ")" pick || return 1
      pick="${pick:-1}"
      if ! [[ "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > ${#snaps[@]} )); then
        printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2; return 1
      fi
      snap_dir="${snaps[pick-1]}"
    fi
  fi
  if df -T apfs "$THUFUR_VM_DIR" >/dev/null 2>&1; then
    snap_hint=$(T "APFS 零拷贝，原快照保留" "APFS zero-copy, snapshot kept")
  else
    snap_hint=$(T "整包复制，原快照保留" "full copy, snapshot kept")
  fi
  if ask_yn "$(T "确认用 $(basename "$snap_dir") 覆盖还原 $(basename "$THUFUR_VM_DIR")（${snap_hint}）？当前更改将丢失" "Overwrite $(basename "$THUFUR_VM_DIR") from $(basename "$snap_dir") (${snap_hint})? Current changes will be lost")" N; then
    tmp_restore="${THUFUR_VM_DIR%/}.restoring.$$"
    local old_bak="${THUFUR_VM_DIR%/}.old.$$"
    rm -rf "$tmp_restore" "$old_bak"
    if (cp -c -R "$snap_dir" "$tmp_restore" 2>/dev/null || { rm -rf "$tmp_restore" && cp -R "$snap_dir" "$tmp_restore"; }); then
      rm -f "$tmp_restore/.lock"
      if mv "$THUFUR_VM_DIR" "$old_bak" && mv "$tmp_restore" "$THUFUR_VM_DIR"; then
        rm -rf "$old_bak"
        printf '%s %s <- %s\n' "$(T "已还原虚拟机：" "Restored VM:")" "$THUFUR_VM_DIR" "$(basename "$snap_dir")"
        printf '%s\n' "$(T "下一步：原快照已保留，可直接启动 $(basename "$THUFUR_VM_DIR") 继续使用。" "Next: snapshot kept intact; start $(basename "$THUFUR_VM_DIR") to continue.")"
        prompt_start_vm thufur "$THUFUR_VM_DIR" use
      else
        [[ -d "$old_bak" && ! -e "$THUFUR_VM_DIR" ]] && mv "$old_bak" "$THUFUR_VM_DIR"
        rm -rf "$tmp_restore"
        printf '[WARN] %s\n' "$(T "还原切换失败，原虚拟机已保留。" "Restore swap failed; original VM preserved.")" >&2
        return 1
      fi
    else
      rm -rf "$tmp_restore"
      printf '[WARN] %s\n' "$(T "还原失败，原虚拟机未改动。" "Restore failed; original VM untouched.")" >&2
      return 1
    fi
  fi
}

finish_vmware() {
  if [[ -z "${VMWARE_VM_DIR:-}" || ! -f "$VMWARE_VM_DIR/Lin.vmx" ]]; then
    echo "VMware VM not found: ${VMWARE_VM_DIR:-<unset>}" >&2
    return 1
  fi
  local vm_name
  vm_name=$(basename "${VMWARE_VM_DIR%/}" .vmwarevm)
  printf '==> %s %s (VMware: %s)\n' "$(T "收口" "Finalizing")" "$vm_name" "$VMWARE_VM_DIR"
  local vmrun_bin is_running=0
  vmrun_bin=$(vmware_lib -x vmrun)
  vmware_is_running && is_running=1
  if (( is_running == 1 )); then
    if [[ -n "$vmrun_bin" ]] && ask_yn "$(T "VMware 虚拟机正在运行，是否通过 vmrun 正常关机以继续？" "VM is running. Gracefully shut down via vmrun?")" Y; then
      "$vmrun_bin" stop "$VMWARE_VM_DIR/Lin.vmx" soft >/dev/null 2>&1 || true
      printf '%s\n' "$(T "正在等待关机完成..." "Waiting for shutdown...")"
      local i
      for i in $(seq 1 30); do
        if ! vmware_is_running; then is_running=0; break; fi
        sleep 2
      done
    fi
    if (( is_running == 1 )); then
      printf '%s %s finish\n' "$(T "虚拟机仍在运行，请先在 Linux 内正常关机后再执行：" "VM still running. Shut down Linux first, then re-run:")" "$0" >&2
      return 1
    fi
  fi
  if vmware_has_media; then
    if ask_yn "$(T "是否弹出两张安装光盘（原版 ISO 与引导盘）？" "Eject both install CD/DVD images?")" Y; then
      python3 - "$VMWARE_VM_DIR/Lin.vmx" << 'PY'
import re, sys
p = sys.argv[1]
with open(p, 'r', encoding='utf-8') as f:
    s = f.read()
for dev in ('sata0:1', 'sata0:2'):
    s = re.sub(rf'(?m)^{re.escape(dev)}\.present\s*=\s*".*"$', f'{dev}.present = "FALSE"', s)
with open(p, 'w', encoding='utf-8') as f:
    f.write(s)
PY
      printf '%s %s\n' "$(T "已弹出安装光盘：" "Ejected install CDs:")" "$VMWARE_VM_DIR/Lin.vmx"
    fi
  else
    printf '%s\n' "$(T "安装光盘已处于弹出状态，跳过。" "Install CDs already ejected; skipping.")"
  fi
  if ! vmware_has_media && [[ -f "$WORK_DIR/vmware-setup.iso" ]]; then
    if ask_yn "$(T "是否删除中间引导盘 vmware-setup.iso？（原版 ISO 将保留）" "Delete intermediate boot ISO vmware-setup.iso? (original ISO is kept)")" Y; then
      rm -f "$WORK_DIR/vmware-setup.iso"
      printf '%s %s\n' "$(T "已删除中间引导盘：" "Deleted intermediate boot ISO:")" "$WORK_DIR/vmware-setup.iso"
    fi
  fi
  local vdisk_mgr vmdk_path="$VMWARE_VM_DIR/Lin.vmdk"
  vdisk_mgr=$(vmware_lib -x vmware-vdiskmanager)
  if [[ -n "$vdisk_mgr" && -f "$vmdk_path" ]]; then
    local sz_before sz_after
    sz_before=$(du -sh "$VMWARE_VM_DIR" 2>/dev/null | awk '{print $1}')
    if ask_yn "$(T "是否回收系统盘空洞以缩容（当前虚拟机占 ${sz_before:-未知}，会重写磁盘产生较大读写）？" "Shrink virtual disk to reclaim free space (VM currently ${sz_before:-unknown}; heavy disk I/O)?")" Y; then
      printf '%s\n' "$(T "正在回收系统盘空洞（vmware-vdiskmanager -k）..." "Shrinking virtual disk (vmware-vdiskmanager -k)...")"
      if "$vdisk_mgr" -k "$vmdk_path"; then
        sz_after=$(du -sh "$VMWARE_VM_DIR" 2>/dev/null | awk '{print $1}')
        printf '%s %s -> %s\n' "$(T "系统盘缩容完成：" "Virtual disk shrunk:")" "${sz_before:-?}" "${sz_after:-?}"
      else
        printf '[WARN] %s\n' "$(T "系统盘缩容失败，已保留原磁盘镜像。" "Disk shrink failed; original disk preserved.")" >&2
      fi
    fi
  fi
  snapshot_vmware
  printf '%s\n' "$(T "下一步：收尾完成，可直接启动 $(basename "$VMWARE_VM_DIR") 正常使用；后续可随时运行 $0 管理快照与还原。" "Next: finalized. Start $(basename "$VMWARE_VM_DIR") to use; run $0 anytime to snapshot or restore.")"
}

finish_thufur() {
  if [[ -z "${THUFUR_VM_DIR:-}" || ! -f "$THUFUR_VM_DIR/config.toml" ]]; then
    echo "Thufur VM not found: ${THUFUR_VM_DIR:-<unset>}" >&2
    return 1
  fi
  local vm_name ssh_port
  vm_name=$(basename "${THUFUR_VM_DIR%/}" .thufur)
  printf '==> %s %s (Thufur: %s)\n' "$(T "收口" "Finalizing")" "$vm_name" "$THUFUR_VM_DIR"
  local is_running=0
  thufur_is_running && is_running=1
  if (( is_running == 1 )); then
    ssh_port=$(thufur_ssh_port)
    if [[ -n "$ssh_port" ]]; then
      local ssh_opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 -p "$ssh_port")
      local ran_setup=0
      if ssh "${ssh_opts[@]}" "${LIN_USER:-admin}@127.0.0.1" 'test -x /opt/oponlin/setup.sh && test ! -f /opt/oponlin/.done' 2>/dev/null; then
        if ask_yn "$(T "检测到尚未运行装后优化 /opt/oponlin/setup.sh，是否现在通过 SSH 远程执行？" "Post-install /opt/oponlin/setup.sh has not been run yet. Run it now via SSH?")" Y; then
          local lang_flag="--en" ssh_rc=0
          (( IS_ZH == 1 )) && lang_flag="--zh"
          ssh -t "${ssh_opts[@]}" "${LIN_USER:-admin}@127.0.0.1" "sudo -E /opt/oponlin/setup.sh ${lang_flag}" || ssh_rc=$?
          if (( ssh_rc == 0 )); then
            ran_setup=1
          elif (( ssh_rc == 255 )) && verify_thufur_setup_reboot "$ssh_port"; then
            printf '[INFO] %s\n' "$(T "已确认 setup.sh 完成并重启就绪，继续后续收尾流程。" "Confirmed setup.sh completed and VM rebooted; continuing to finalize.")"
            ran_setup=1
          else
            printf '[WARN] %s\n' "$(T "/opt/oponlin/setup.sh 执行未完成或连接中断（代码 ${ssh_rc}），暂不自动关机收尾。" "/opt/oponlin/setup.sh did not complete (code ${ssh_rc}); aborting finalize.")" >&2
            return 1
          fi
        fi
      fi
      if (( ran_setup == 0 )) && ask_yn "$(T "是否先通过 SSH 清理旧内核、无用依赖、APT 缓存与临时文件并执行 fstrim？" "Clean old kernels, unused packages, APT cache/temp files, and run fstrim via SSH first?")" Y; then
        ssh "${ssh_opts[@]}" "${LIN_USER:-admin}@127.0.0.1" \
          'sudo DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y -qq && sudo apt-get clean -qq && sudo rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* && (command -v fstrim >/dev/null && sudo fstrim -av >/dev/null 2>&1 || true)' \
          && printf '%s\n' "$(T "已清理旧内核、缓存与临时文件并完成 fstrim。" "Cleaned old kernels/cache/temp files and ran fstrim.")" \
          || printf '%s\n' "$(T "SSH 清理失败，继续后续步骤。" "SSH cleanup failed; continuing.")" >&2
      fi
      if ask_yn "$(T "虚拟机正在运行，是否通过 SSH 正常关机以继续弹出介质？" "VM is running. Shut down via SSH to eject media?")" Y; then
        ssh "${ssh_opts[@]}" "${LIN_USER:-admin}@127.0.0.1" 'sudo poweroff' >/dev/null 2>&1 || true
        printf '%s\n' "$(T "正在等待关机完成..." "Waiting for shutdown...")"
        local i
        for i in $(seq 1 30); do
          if ! thufur_is_running; then is_running=0; break; fi
          sleep 2
        done
      fi
    fi
    if (( is_running == 1 )); then
      printf '%s %s finish\n' "$(T "虚拟机仍在运行，请先在 Linux 内正常关机后再执行：" "VM still running. Shut down Linux first, then re-run:")" "$0" >&2
      return 1
    fi
  fi
  if thufur_has_media; then
    if ask_yn "$(T "是否弹出安装 ISO 与引导盘并清理包内镜像副本？" "Eject install ISO & setup disk and delete bundle copies?")" Y; then
      python3 - "$THUFUR_VM_DIR/config.toml" << 'PY'
import re, sys
p = sys.argv[1]
with open(p, 'r', encoding='utf-8') as f:
    s = f.read()
s = re.sub(r'(?m)^media\s*=\s*\[[^\]]*\]$', 'media = ["Disks/Disk.qcow2"]', s, count=1)
s = re.sub(r'(?m)^removable\s*=\s*".*"\n?', '', s)
with open(p, 'w', encoding='utf-8') as f:
    f.write(s)
PY
      rm -f "$THUFUR_VM_DIR/Images"/*.iso "$THUFUR_VM_DIR/Disks/Setup.qcow2" "$THUFUR_VM_DIR/Removable/Setup.img"
      printf '%s %s\n' "$(T "已弹出安装介质：" "Ejected install media:")" "$THUFUR_VM_DIR"
    fi
  else
    printf '%s\n' "$(T "安装介质已处于弹出状态，跳过。" "Install media already ejected; skipping.")"
  fi
  if [[ -f "$WORK_DIR/thufur-setup.img" ]]; then
    if ask_yn "$(T "是否删除外部中间引导盘 thufur-setup.img？（原版 ISO 将保留）" "Delete external intermediate boot disk thufur-setup.img? (original ISO is kept)")" Y; then
      rm -f "$WORK_DIR/thufur-setup.img"
      printf '%s %s\n' "$(T "已删除中间引导盘：" "Deleted intermediate boot disk:")" "$WORK_DIR/thufur-setup.img"
    fi
  fi
  local disk_qcow2="$THUFUR_VM_DIR/Disks/Disk.qcow2" qemu_img_bin=""
  qemu_img_bin=$(command -v qemu-img 2>/dev/null || true)
  if [[ -f "$disk_qcow2" && -n "$qemu_img_bin" ]]; then
    local sz_before sz_after tmp_qcow2="$THUFUR_VM_DIR/Disks/Disk.compact.qcow2"
    sz_before=$(du -h "$disk_qcow2" 2>/dev/null | awk '{print $1}')
    if ask_yn "$(T "是否回收系统盘空洞以缩容（当前 Disk.qcow2 占 ${sz_before:-未知}，需重写镜像产生较大读写，不启用耗时压缩）？" "Reclaim free space in Disk.qcow2 (currently ${sz_before:-unknown}; rewrites image with heavy I/O, no slow compression)?")" Y; then
      rm -f "$tmp_qcow2"
      printf '%s\n' "$(T "正在回收系统盘空洞（qemu-img convert，无压缩）..." "Compacting system disk (qemu-img convert, uncompressed)...")"
      if "$qemu_img_bin" convert -O qcow2 "$disk_qcow2" "$tmp_qcow2" && [[ -s "$tmp_qcow2" ]]; then
        mv -f "$tmp_qcow2" "$disk_qcow2"
        sz_after=$(du -h "$disk_qcow2" 2>/dev/null | awk '{print $1}')
        printf '%s %s -> %s\n' "$(T "系统盘缩容完成：" "System disk compacted:")" "${sz_before:-?}" "${sz_after:-?}"
      else
        rm -f "$tmp_qcow2"
        printf '[WARN] %s\n' "$(T "系统盘缩容失败，已保留原磁盘镜像。" "Disk compaction failed; original image preserved.")" >&2
      fi
    fi
  elif [[ -f "$disk_qcow2" ]]; then
    printf '[INFO] %s\n' "$(T "未安装 qemu-img，跳过 Disk.qcow2 缩容（如需回收空洞可先执行 brew install qemu 后重跑 $0 finish）。" "qemu-img not installed; skipping Disk.qcow2 compaction (install via 'brew install qemu' to enable).")"
  fi
  snapshot_thufur
  printf '%s\n' "$(T "下一步：收尾完成，可直接启动 $(basename "$THUFUR_VM_DIR") 正常使用；后续可随时运行 $0 管理快照与还原。" "Next: finalized. Start $(basename "$THUFUR_VM_DIR") to use; run $0 anytime to snapshot or restore.")"
}

pick_target() {
  local has_t=0 has_w=0 opts=() labels=() pick def=1 i
  find_first -d "/Applications/Thufur.app" "$HOME/Applications/Thufur.app" >/dev/null 2>&1 && has_t=1
  find_first -d "/Applications/VMware Fusion.app" "$HOME/Applications/VMware Fusion.app" "$HOME/Applications/VMWare.app" >/dev/null 2>&1 && has_w=1
  if (( has_t == 1 )); then
    opts+=(thufur)
    labels+=("Thufur ($(basename "$THUFUR_VM_DIR"))")
  fi
  if (( has_w == 1 )); then
    opts+=(vmware)
    labels+=("VMware Fusion ($(basename "$VMWARE_VM_DIR"))")
  fi
  opts+=(disk)
  labels+=("$(T "物理机完整无人值守安装盘 (oponlin-auto.img)" "Physical full unattended image (oponlin-auto.img)")")

  if [[ ! -t 0 ]]; then
    if (( ${#opts[@]} == 1 )); then echo "${opts[0]}"; return 0; fi
    if (( has_t == 1 && has_w == 0 )); then echo "thufur"; return 0; fi
    if (( has_w == 1 && has_t == 0 )); then echo "vmware"; return 0; fi
    printf '%s\n' "$(T "非交互模式下请显式指定：$0 thufur、$0 vmware 或 $0 disk。" "In non-interactive mode pass: $0 thufur, $0 vmware, or $0 disk.")" >&2
    return 1
  fi

  if (( has_t == 1 && has_w == 1 )) && [[ -n "${VMWARE_VM_DIR:-}" && -f "$VMWARE_VM_DIR/Lin.vmx" ]] && [[ ! -f "${THUFUR_VM_DIR:-}/config.toml" ]]; then
    def=2
  fi
  local prompt
  prompt="$(T "请选择构建目标：" "Select build target: ")"
  for (( i=0; i<${#opts[@]}; i++ )); do
    (( i > 0 )) && prompt+="  "
    prompt+="[$((i+1))] ${labels[i]}"
  done
  prompt+=" $(T "[默认 ${def}]: " "[default ${def}]: ")"
  read -r -p "$prompt" pick || return 1
  pick="${pick:-$def}"
  if ! [[ "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > ${#opts[@]} )); then
    printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2
    return 1
  fi
  echo "${opts[pick-1]}"
}

pick_existing_vm() {
  local action="$1" has_w=0 has_t=0 pick
  [[ -n "${VMWARE_VM_DIR:-}" && -f "$VMWARE_VM_DIR/Lin.vmx" ]] && has_w=1
  [[ -n "${THUFUR_VM_DIR:-}" && -f "$THUFUR_VM_DIR/config.toml" ]] && has_t=1
  if (( has_w == 0 && has_t == 0 )); then
    printf '%s\n' "$(T "当前目录未找到已有虚拟机。" "No existing VM found in current directory.")" >&2
    return 1
  elif (( has_w == 1 && has_t == 1 )); then
    if [[ ! -t 0 ]]; then
      printf '%s\n' "$(T "检测到多个虚拟机，非交互模式下请显式指定：$0 ${action} thufur 或 $0 ${action} vmware。" "Multiple VMs found; in non-interactive mode pass: $0 ${action} thufur or $0 ${action} vmware.")" >&2
      return 1
    fi
    read -r -p "$(T "检测到多个虚拟机，本次操作哪个？ [1] Thufur ($(basename "$THUFUR_VM_DIR"))  [2] VMware Fusion ($(basename "$VMWARE_VM_DIR")) [默认 1]: " "Multiple VMs found. Target which? [1] Thufur ($(basename "$THUFUR_VM_DIR"))  [2] VMware Fusion ($(basename "$VMWARE_VM_DIR")) [default 1]: ")" pick || return 1
    case "${pick:-1}" in
      1) echo "thufur" ;;
      2) echo "vmware" ;;
      *) printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2; return 1 ;;
    esac
  elif (( has_t == 1 )); then
    echo "thufur"
  else
    echo "vmware"
  fi
}

run_vm_action() {
  local action="$1" arg2="${2:-}" arg3="${3:-}" plat="" extra=""
  case "$arg2" in
    ""|auto) plat=$(pick_existing_vm "$action") || return 1; extra="$arg3" ;;
    thufur) plat="thufur"; extra="$arg3" ;;
    vmware) plat="vmware"; extra="$arg3" ;;
    *)
      if [[ "$action" == "finish" ]]; then
        echo "Usage: $0 finish [thufur|vmware]" >&2; return 1
      fi
      plat=$(pick_existing_vm "$action") || return 1
      extra="$arg2"
      ;;
  esac
  "${action}_${plat}" "$extra"
}

pick_action() {
  local vm_names="" pick
  [[ -n "${THUFUR_VM_DIR:-}" && -f "$THUFUR_VM_DIR/config.toml" ]] && vm_names="$(basename "$THUFUR_VM_DIR")"
  if [[ -n "${VMWARE_VM_DIR:-}" && -f "$VMWARE_VM_DIR/Lin.vmx" ]]; then
    vm_names="${vm_names:+${vm_names} / }$(basename "$VMWARE_VM_DIR")"
  fi
  if [[ -z "$vm_names" ]] || [[ ! -t 0 ]]; then pick_target; return; fi
  if thufur_has_media || vmware_has_media; then
    read -r -p "$(T "检测到虚拟机 ${vm_names}（仍挂载安装介质）：[1] 收尾（清理/关机/弹出/快照）  [2] 构建 / 刷新引导盘 [默认 1]: " "Detected VM ${vm_names} (install media attached): [1] Finish (clean/eject/snapshot)  [2] Build / refresh setup media [default 1]: ")" pick || return 1
    case "${pick:-1}" in
      1) echo "finish" ;;
      2) pick_target ;;
      *) printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2; return 1 ;;
    esac
  else
    read -r -p "$(T "检测到虚拟机 ${vm_names}（已弹出安装介质）：[1] 创建快照  [2] 还原快照  [3] 构建 / 刷新引导盘 [默认 1]: " "Detected VM ${vm_names} (already finalized): [1] Snapshot  [2] Restore snapshot  [3] Build / refresh setup media [default 1]: ")" pick || return 1
    case "${pick:-1}" in
      1) echo "snapshot" ;;
      2) echo "restore" ;;
      3) pick_target ;;
      *) printf '%s %s\n' "$(T "无效选择：" "Invalid choice:")" "$pick" >&2; return 1 ;;
    esac
  fi
}

print_usage() {
  cat <<EOF
$(T "用法: $0 [thufur|vmware|disk|finish|snapshot|restore|ssh] [选项]（macOS 无人值守装机与虚拟机管理；已有 Linux 直接运行 ./setup.sh）" "Usage: $0 [thufur|vmware|disk|finish|snapshot|restore|ssh] [options] (macOS unattended builder & VM manager; existing Linux runs ./setup.sh directly)")
  $(T "(无参数)                         自动检测平台与状态（构建 / 收尾 / 快照 / 还原）" "(no args)                        Auto-detect platform and VM state (build / finish / snapshot / restore)")
  thufur | vmware                  $(T "构建或刷新对应平台的无人值守虚拟机与引导盘" "Build or refresh unattended VM bundle and boot disk")
  disk                             $(T "生成物理机单张完整无人值守安装盘 oponlin-auto.img" "Build single-file unattended image oponlin-auto.img for physical machines")
  finish [thufur|vmware]           $(T "装完收尾：清理、关机、弹出安装介质并创建基线快照" "Finalize after install: clean, shut down, eject media and snapshot")
  $(T "snapshot [thufur|vmware] [名称]  为已关机虚拟机创建快照（Thufur 无 CLI 时自动 APFS 零拷贝或整包备份）" "snapshot [thufur|vmware] [name]  Snapshot a stopped VM (APFS zero-copy clone or full copy without Thufur CLI)")
  $(T "restore [thufur|vmware] [名称]   将已关机虚拟机还原到指定快照（保留原快照，可反复回滚）" "restore [thufur|vmware] [name]   Restore a stopped VM from a snapshot (keeps snapshot intact)")
  ssh [命令...]                    $(T "免记端口直接 SSH 连接 Thufur 虚拟机" "SSH directly into Thufur VM using its configured port")
  -h | --help                      $(T "显示本帮助信息" "Show this help message")

$(T "构建选项：" "Build options:")
  --fetch                          $(T "自动下载最新官方 Debian netinst ISO 并校验 SHA256" "Download latest official Debian netinst ISO + verify SHA256")
  --cn                             $(T "使用清华源加速下载与 APT/preseed（仍校验官方 SHA256SUMS）" "Use TUNA China mirror for --fetch and APT/preseed (still verifies official SHA256SUMS)")
EOF
}

if [[ "$SHOW_HELP" == "1" ]]; then
  print_usage
  exit 0
fi

TARGET="${POSITIONAL[0]:-}"
[[ -z "$TARGET" ]] && TARGET=$(pick_action)
case "$TARGET" in
  vmware) build_vmware ;;
  thufur) build_thufur ;;
  disk) build_disk ;;
  finish) run_vm_action finish "${POSITIONAL[1]:-}" "${POSITIONAL[2]:-}" ;;
  snapshot) run_vm_action snapshot "${POSITIONAL[1]:-}" "${POSITIONAL[2]:-}" ;;
  restore) run_vm_action restore "${POSITIONAL[1]:-}" "${POSITIONAL[2]:-}" ;;
  ssh) ssh_thufur "${POSITIONAL[@]:1}" ;;
  *) print_usage >&2; exit 1 ;;
esac
