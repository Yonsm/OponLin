#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

set -a
source config.example.env
[[ -f config.env ]] && source config.env
export STAGE="/tmp/oponlin_stage"
set +a

cleanup() {
  rm -rf "$STAGE" /tmp/oponlin_linw.iso
}
trap cleanup EXIT
cleanup
mkdir -p "$STAGE"

# 1. 渲染 setup.sh 与 preseed.cfg
python3 - << 'PY'
import os
from urllib.parse import urlparse

stage = os.environ['STAGE']
mirror = os.environ.get('LIN_MIRROR', '').strip()
mirror_host = urlparse(mirror).netloc if mirror else 'deb.debian.org'
if not mirror_host:
    mirror_host = mirror.split('/')[0] if mirror else 'deb.debian.org'

reps = {
    '__USER__': os.environ.get('LIN_USER', 'admin'),
    '__FULLNAME__': os.environ.get('LIN_FULLNAME', 'Yonsm'),
    '__PASS__': os.environ.get('LIN_PASS', '12345678'),
    '__HOST__': os.environ.get('LIN_HOSTNAME', 'LinW'),
    '__TZ__': os.environ.get('LIN_TZ', 'Asia/Shanghai'),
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
PY

# 2. 汇总可插拔 SSH_KEYS -> authorized_keys
if [[ -n "${SSH_KEYS:-}" ]]; then
  : > "$STAGE/authorized_keys"
  for kp in $SSH_KEYS; do
    kp="${kp/#\~/$HOME}"
    [[ -f "$kp" ]] && awk 'NF' "$kp" >> "$STAGE/authorized_keys"
  done
  [[ ! -s "$STAGE/authorized_keys" ]] && rm -f "$STAGE/authorized_keys"
fi

# 3. 生成轻量 LinW 配置 ISO（卷标 OPONLIN）
MKISOFS="/Volumes/USR/Applications/VMWare.app/Contents/Library/mkisofs"
if [[ -x "$MKISOFS" ]]; then
  "$MKISOFS" -J -joliet-long -r -V OPONLIN -o /tmp/oponlin_linw.iso "$STAGE" >/dev/null 2>&1
else
  hdiutil makehybrid -iso -joliet -default-volume-name OPONLIN -o /tmp/oponlin_linw.iso "$STAGE" >/dev/null 2>&1
fi
mkdir -p "$(dirname "$ISO_OUT")"
cp /tmp/oponlin_linw.iso "$ISO_OUT"
ls -lh "$ISO_OUT"

# 4. 若指定了 LINW_VM_DIR 且尚不存在，自动创建 LinW.vmwarevm（已存在则跳过，保护已有系统）
VDISK_MGR="/Volumes/USR/Applications/VMWare.app/Contents/Library/vmware-vdiskmanager"
if [[ -n "${LINW_VM_DIR:-}" && ! -d "$LINW_VM_DIR" && -x "$VDISK_MGR" ]]; then
  HOST_CPUS=$(sysctl -n hw.ncpu 2>/dev/null || echo 8)
  HOST_MEM_MB=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1048576 ))
  VM_CPUS="${LINW_CPUS:-$(( ((HOST_CPUS / 2 + 1) / 2) * 2 ))}"
  (( VM_CPUS < 2 )) && VM_CPUS=2
  (( VM_CPUS > 8 )) && VM_CPUS=8
  VM_MEM_MB="${LINW_MEM_MB:-$(( ((HOST_MEM_MB / 3 + 1024) / 2048) * 2048 ))}"
  (( VM_MEM_MB < 4096 )) && VM_MEM_MB=4096
  (( VM_MEM_MB > 16384 )) && VM_MEM_MB=16384
  VM_DISK_GB="${LINW_DISK_GB:-60}"
  VM_UUID=$(python3 -c 'import uuid; b=uuid.uuid4().bytes; print("52 "+" ".join(f"{x:02x}" for x in b[1:8])+"-"+" ".join(f"{x:02x}" for x in b[8:16]))')

  mkdir -p "$LINW_VM_DIR"
  "$VDISK_MGR" -c -s "${VM_DISK_GB}GB" -a lsilogic -t 0 "$LINW_VM_DIR/LinW.vmdk" >/dev/null
  cat << VMXEOF > "$LINW_VM_DIR/LinW.vmx"
.encoding = "UTF-8"
config.version = "8"
virtualHW.version = "22"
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
sata0:1.fileName = "${LINW_SRC_ISO:-}"
sata0:1.present = "TRUE"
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
  echo "Created VM: $LINW_VM_DIR (${VM_CPUS} vCPU, ${VM_MEM_MB} MB RAM, ${VM_DISK_GB} GB disk)"
fi
