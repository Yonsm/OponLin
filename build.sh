#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

DO_FETCH=0
USE_CN=0
USE_CLOUD=1
SERVE_PRESEED=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --fetch) DO_FETCH=1; shift ;;
    --fetch-cloud) DO_FETCH=1; USE_CLOUD=1; shift ;;
    --cn) USE_CN=1; shift ;;
    --cloud) USE_CLOUD=1; shift ;;
    --netinst) USE_CLOUD=0; shift ;;
    --serve-preseed) SERVE_PRESEED=1; shift ;;
    -h|--help)
      cat << 'EOF'
Usage: ./build.sh [options]
  --fetch          Download latest official Debian 13 arm64 image (Cloud by default; netinst with --netinst) + verify checksum
  --netinst        Use traditional netinst ISO + OPONLIN config ISO instead of default Cloud Image + cidata
  --cn             Use TUNA China mirror for --netinst --fetch (still verifies official SHA256SUMS)
  --cloud          (Default) Build LinW.vmwarevm from Debian 13 Cloud Image + NoCloud cidata ISO (fast boot)
  --fetch-cloud    Alias for --fetch --cloud
  --serve-preseed  Serve rendered preseed.cfg over local HTTP (port 8765) for netinst unattended install
EOF
      exit 0
      ;;
    *) echo "Unknown argument: $1" >&2; exit 1 ;;
  esac
done

set -a
# shellcheck disable=SC1091
source config.example.env
# shellcheck disable=SC1091
[[ -f config.env ]] && source config.env
set +a

STAGE="$(mktemp -d /tmp/oponlin_stage.XXXXXX)"
export STAGE
LINW_ISO_DIR="${LINW_ISO_DIR:-/Volumes/USR/Downloads/Linux}"
[[ "$USE_CN" == "1" && -z "${LIN_CD_MIRROR:-}" ]] && LIN_CD_MIRROR="https://mirrors.tuna.tsinghua.edu.cn/debian-cd"
mkdir -p "$LINW_ISO_DIR"

# Optional: download latest official Debian arm64 netinst ISO + official SHA256 verify
if [[ "$DO_FETCH" == "1" && "$USE_CLOUD" == "0" ]]; then
  OFFICIAL_BASE="https://cdimage.debian.org/debian-cd/current/arm64/iso-cd"
  DL_BASE="${LIN_CD_MIRROR:+${LIN_CD_MIRROR%/}/current/arm64/iso-cd}"
  DL_BASE="${DL_BASE:-$OFFICIAL_BASE}"
  SUMS=$(curl -fsSL "$OFFICIAL_BASE/SHA256SUMS")
  LINE=$(printf '%s\n' "$SUMS" | awk '/arm64-netinst\.iso$/{print; exit}')
  EXPECTED=$(printf '%s' "$LINE" | awk '{print $1}')
  ISO_NAME=$(printf '%s' "$LINE" | awk '{print $2}')
  [[ -n "$ISO_NAME" && -n "$EXPECTED" ]] || { echo "Failed to resolve latest Debian arm64 netinst ISO." >&2; exit 1; }
  echo "Fetching $ISO_NAME from $DL_BASE ..."
  curl -fL -C - --retry 5 --retry-delay 2 --progress-bar -o "$LINW_ISO_DIR/$ISO_NAME" "$DL_BASE/$ISO_NAME"
  (cd "$LINW_ISO_DIR" && printf '%s  %s\n' "$EXPECTED" "$ISO_NAME" | shasum -a 256 -c -)
  ls -lh "$LINW_ISO_DIR/$ISO_NAME"
fi

# Optional: download latest official Debian 13 trixie generic arm64 cloud image (tar.xz ~250MB -> raw) + SHA512 verify
if [[ "$DO_FETCH" == "1" && "$USE_CLOUD" == "1" ]]; then
  BASE="https://cloud.debian.org/images/cloud/trixie/latest"
  TAR_NAME="debian-13-generic-arm64.tar.xz"
  IMG_NAME="debian-13-generic-arm64.raw"
  EXPECTED=$(curl -fsSL "$BASE/SHA512SUMS" | awk -v f="$TAR_NAME" '$2==f{print $1; exit}')
  if [[ -n "$EXPECTED" ]]; then
    echo "Fetching $TAR_NAME ..."
    curl -fL -C - --retry 5 --retry-delay 2 --progress-bar -o "$LINW_ISO_DIR/$TAR_NAME" "$BASE/$TAR_NAME"
    (cd "$LINW_ISO_DIR" && printf '%s  %s\n' "$EXPECTED" "$TAR_NAME" | shasum -a 512 -c -)
    echo "Extracting $TAR_NAME -> $IMG_NAME ..."
    tar -xJf "$LINW_ISO_DIR/$TAR_NAME" -O disk.raw > "$LINW_ISO_DIR/${IMG_NAME}.tmp"
    mv -f "$LINW_ISO_DIR/${IMG_NAME}.tmp" "$LINW_ISO_DIR/$IMG_NAME"
    rm -f "$LINW_ISO_DIR/$TAR_NAME"
  else
    EXPECTED=$(curl -fsSL "$BASE/SHA512SUMS" | awk -v f="$IMG_NAME" '$2==f{print $1; exit}')
    [[ -n "$EXPECTED" ]] || { echo "Failed to resolve $IMG_NAME checksum." >&2; exit 1; }
    echo "Fetching $IMG_NAME ..."
    curl -fL -C - --retry 5 --retry-delay 2 --progress-bar -o "$LINW_ISO_DIR/$IMG_NAME" "$BASE/$IMG_NAME"
    (cd "$LINW_ISO_DIR" && printf '%s  %s\n' "$EXPECTED" "$IMG_NAME" | shasum -a 512 -c -)
  fi
  ls -lh "$LINW_ISO_DIR/$IMG_NAME"
fi

# Resolve LINW_SRC_ISO=auto -> latest debian-*-arm64-netinst.iso in LINW_ISO_DIR
if [[ -z "${LINW_SRC_ISO:-}" || "${LINW_SRC_ISO}" == "auto" ]]; then
  LINW_SRC_ISO=$(find "$LINW_ISO_DIR" -maxdepth 1 -name 'debian-*-arm64-netinst.iso' 2>/dev/null | sort -V | tail -n 1 || true)
fi

ISO_TMP="$STAGE.iso"
cleanup() { rm -rf "$STAGE" "$ISO_TMP"; }
trap cleanup EXIT

# 1. 汇总可插拔 SSH_KEYS -> authorized_keys
if [[ -n "${SSH_KEYS:-}" ]]; then
  : > "$STAGE/authorized_keys"
  for kp in $SSH_KEYS; do
    kp="${kp/#\~/$HOME}"
    [[ -f "$kp" ]] && awk 'NF' "$kp" >> "$STAGE/authorized_keys"
  done
  [[ ! -s "$STAGE/authorized_keys" ]] && rm -f "$STAGE/authorized_keys"
fi

# 2. 渲染 setup.sh、preseed.cfg 与 NoCloud cloud-init (user-data / meta-data)
python3 - << 'PY'
import base64, os
from urllib.parse import urlparse

stage = os.environ['STAGE']
mirror = os.environ.get('LIN_MIRROR', '').strip()
mirror_host = urlparse(mirror).netloc if mirror else 'deb.debian.org'
if not mirror_host:
    mirror_host = mirror.split('/')[0] if mirror else 'deb.debian.org'

user = os.environ.get('LIN_USER', 'admin')
fullname = os.environ.get('LIN_FULLNAME', 'Yonsm')
password = os.environ.get('LIN_PASS', '12345678')
host = os.environ.get('LIN_HOSTNAME', 'LinW')
tz = os.environ.get('LIN_TZ', 'Asia/Shanghai')

reps = {
    '__USER__': user,
    '__FULLNAME__': fullname,
    '__PASS__': password,
    '__PASS_B64__': base64.b64encode(f'{user}:{password}\n'.encode('utf-8')).decode('ascii'),
    '__HOST__': host,
    '__TZ__': tz,
    '__MIRROR__': mirror,
    '__MIRROR_HOST__': mirror_host,
}

for name in ('setup.sh', 'preseed.cfg'):
    with open(name, 'r', encoding='utf-8') as f:
        s = f.read().replace('\r\n', '\n')
    for k, v in reps.items():
        s = s.replace(k, v)
    out = f'{stage}/{name}'
    with open(out, 'wb') as f:
        f.write(s.encode('utf-8'))
    if name.endswith('.sh'):
        os.chmod(out, 0o755)

# Generate NoCloud cloud-init files (user-data / meta-data) for --cloud fast-boot mode
keys = []
ak_path = os.path.join(stage, 'authorized_keys')
if os.path.isfile(ak_path):
    with open(ak_path, 'r', encoding='utf-8') as f:
        keys = [line.strip() for line in f if line.strip() and not line.strip().startswith('#')]

def yaml_q(val: str) -> str:
    return "'" + val.replace("'", "''") + "'"

lines = [
    '#cloud-config',
    f'hostname: {yaml_q(host)}',
    'manage_etc_hosts: true',
    f'timezone: {yaml_q(tz)}',
    'users:',
    f'  - name: {yaml_q(user)}',
    f'    gecos: {yaml_q(fullname)}',
    '    groups: [sudo]',
    '    shell: /bin/bash',
    '    sudo: ALL=(ALL) NOPASSWD:ALL',
    '    lock_passwd: false',
    f'    plain_text_passwd: {yaml_q(password)}',
]
if keys:
    lines.append('    ssh_authorized_keys:')
    for k in keys:
        lines.append(f'      - {yaml_q(k)}')
lines += [
    'ssh_pwauth: true',
    'runcmd:',
    '  - mkdir -p /opt/oponlin /mnt/oponlin',
    '  - mount -L cidata /mnt/oponlin 2>/dev/null || mount -L OPONLIN /mnt/oponlin 2>/dev/null || true',
    '  - "[ -f /mnt/oponlin/setup.sh ] && cp /mnt/oponlin/setup.sh /opt/oponlin/ && chmod +x /opt/oponlin/setup.sh"',
    '  - "[ -f /mnt/oponlin/authorized_keys ] && cp /mnt/oponlin/authorized_keys /opt/oponlin/"',
    '  - umount /mnt/oponlin 2>/dev/null || true',
]
with open(os.path.join(stage, 'user-data'), 'wb') as f:
    f.write(('\n'.join(lines) + '\n').encode('utf-8'))
with open(os.path.join(stage, 'meta-data'), 'wb') as f:
    f.write(f'instance-id: {host}-oponlin\nlocal-hostname: {host}\n'.encode('utf-8'))
PY

# Optional: serve rendered preseed.cfg over local HTTP for unattended netinst
if [[ "$SERVE_PRESEED" == "1" ]]; then
  LAN_IP=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo "<HOST_IP>")
  echo "Serving preseed.cfg on http://${LAN_IP}:8765/preseed.cfg (Ctrl+C to stop)"
  echo "GRUB kernel args: auto=true priority=critical url=http://${LAN_IP}:8765/preseed.cfg"
  python3 -m http.server 8765 --directory "$STAGE"
  exit 0
fi

# 3. 生成轻量 LinW 配置 ISO（cloud 模式用 cidata 卷标，标准模式用 OPONLIN 卷标）
VMWARE_LIB=""
for app in "/Volumes/USR/Applications/VMWare.app" "/Applications/VMware Fusion.app"; do
  [[ -d "$app/Contents/Library" ]] && { VMWARE_LIB="$app/Contents/Library"; break; }
done

VOL_LABEL="OPONLIN"
[[ "$USE_CLOUD" == "1" ]] && VOL_LABEL="cidata"
MKISOFS="${VMWARE_LIB:+$VMWARE_LIB/mkisofs}"
if [[ -n "$MKISOFS" && -x "$MKISOFS" ]]; then
  "$MKISOFS" -J -joliet-long -r -V "$VOL_LABEL" -o "$ISO_TMP" "$STAGE" >/dev/null 2>&1
else
  hdiutil makehybrid -iso -joliet -default-volume-name "$VOL_LABEL" -o "$ISO_TMP" "$STAGE" >/dev/null 2>&1
fi
mkdir -p "$(dirname "$ISO_OUT")"
cp "$ISO_TMP" "$ISO_OUT"
ls -lh "$ISO_OUT"

# 4. 若指定了 LINW_VM_DIR 且尚不存在，自动创建 LinW.vmwarevm（已存在则跳过，保护已有系统）
VDISK_MGR="${VMWARE_LIB:+$VMWARE_LIB/vmware-vdiskmanager}"
if [[ -n "${LINW_VM_DIR:-}" && ! -d "$LINW_VM_DIR" && -n "$VDISK_MGR" && -x "$VDISK_MGR" ]]; then
  HOST_CPUS=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)
  HOST_MEM_MB=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1048576 ))
  VM_CPUS="${LINW_CPUS:-$(( ((HOST_CPUS / 2 + 1) / 2) * 2 ))}"
  (( VM_CPUS < 2 )) && VM_CPUS=2
  (( VM_CPUS > 8 )) && VM_CPUS=8
  VM_MEM_MB="${LINW_MEM_MB:-$(( ((HOST_MEM_MB / 3 + 1024) / 2048) * 2048 ))}"
  (( VM_MEM_MB < 4096 )) && VM_MEM_MB=4096
  (( VM_MEM_MB > 16384 )) && VM_MEM_MB=16384
  VM_VRAM_KB=4194304
  (( VM_MEM_MB >= 12288 )) && VM_VRAM_KB=8388608
  VM_DISK_GB="${LINW_DISK_GB:-60}"
  VM_UUID=$(python3 -c 'import uuid; b=uuid.uuid4().bytes; print("52 "+" ".join(f"{x:02x}" for x in b[1:8])+"-"+" ".join(f"{x:02x}" for x in b[8:16]))')

  mkdir -p "$LINW_VM_DIR"
  if [[ "$USE_CLOUD" == "1" ]]; then
    RAW_IMG="$LINW_ISO_DIR/debian-13-generic-arm64.raw"
    [[ -f "$RAW_IMG" ]] || { echo "Missing $RAW_IMG (run ./build.sh --fetch-cloud first)" >&2; rm -rf "$LINW_VM_DIR"; exit 1; }
    SECTORS=$(( $(stat -f%z "$RAW_IMG") / 512 ))
    DESC="$STAGE/cloud-raw.vmdk"
    cat << DESCEOF > "$DESC"
# Disk DescriptorFile
version=1
CID=fffffffe
parentCID=ffffffff
createType="monolithicFlat"
RW ${SECTORS} FLAT "${RAW_IMG}" 0
ddb.virtualHWVersion = "22"
ddb.adapterType = "lsilogic"
DESCEOF
    "$VDISK_MGR" -r "$DESC" -t 0 "$LINW_VM_DIR/LinW.vmdk" >/dev/null
    "$VDISK_MGR" -x "${VM_DISK_GB}GB" "$LINW_VM_DIR/LinW.vmdk" >/dev/null
    CD1_PRESENT="FALSE"
    CD1_FILE=""
  else
    "$VDISK_MGR" -c -s "${VM_DISK_GB}GB" -a lsilogic -t 0 "$LINW_VM_DIR/LinW.vmdk" >/dev/null
    CD1_PRESENT="TRUE"
    CD1_FILE="${LINW_SRC_ISO:-}"
  fi

  cat << VMXEOF > "$LINW_VM_DIR/LinW.vmx"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "22"
mks.enable3d = "TRUE"
svga.graphicsMemoryKB = "$VM_VRAM_KB"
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
nvram = "LinW.nvram"
virtualHW.productCompatibility = "hosted"
powerType.powerOff = "soft"
powerType.powerOn = "soft"
powerType.suspend = "soft"
powerType.reset = "soft"
displayName = "LinW"
firmware = "efi"
guestOS = "arm-debian12-64"
tools.syncTime = "TRUE"
tools.remindInstall = "FALSE"
tools.upgrade.policy = "upgradeAtPowerCycle"
numvcpus = "$VM_CPUS"
cpuid.coresPerSocket = "$VM_CPUS"
memsize = "$VM_MEM_MB"
sata0.present = "TRUE"
nvme0.present = "TRUE"
nvme0:0.fileName = "LinW.vmdk"
nvme0:0.present = "TRUE"
sata0:1.deviceType = "cdrom-image"
sata0:1.fileName = "$CD1_FILE"
sata0:1.present = "$CD1_PRESENT"
sata0:2.deviceType = "cdrom-image"
sata0:2.fileName = "$ISO_OUT"
sata0:2.present = "TRUE"
usb.present = "TRUE"
usb_xhci.present = "TRUE"
ethernet0.connectionType = "nat"
ethernet0.addressType = "generated"
ethernet0.linkStatePropagation.enable = "TRUE"
ethernet0.virtualDev = "vmxnet3"
ethernet0.present = "TRUE"
floppy0.present = "FALSE"
extendedConfigFile = "LinW.vmxf"
cleanShutdown = "TRUE"
uuid.action = "keep"
VMXEOF
  cat << VMXFEOF > "$LINW_VM_DIR/LinW.vmxf"
<?xml version="1.0"?>
<Foundry>
<VM>
<VMId type="string">$VM_UUID</VMId>
<ClientMetaData>
<clientMetaDataAttributes/>
<HistoryEventList/></ClientMetaData>
<vmxPathName type="string">LinW.vmx</vmxPathName></VM></Foundry>
VMXFEOF
  echo "Created VM: $LINW_VM_DIR (${VM_CPUS} vCPU, ${VM_MEM_MB} MB RAM, ${VM_DISK_GB} GB disk, cloud=${USE_CLOUD})"
fi
