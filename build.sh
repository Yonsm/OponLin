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


print_usage() { printf "%s\n" "Usage: $0 [--fetch] [options]"; }
if (( DO_FETCH == 1 )); then fetch_debian_netinst "${ARCH:-arm64}"; exit 0; fi
print_usage
