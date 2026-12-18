# OponLin

极简、可插拔的 Debian（兼顾 apt 系如 Ubuntu / Armbian）通用无人值守安装与装后优化套件（与 `OponWrt`、`OponWin` 对应），直接复用官方原版 `netinst` ISO，零大镜像重打包。

## 命名约定（LinO / LinW / LinS）

- **`LinO`**：Optane / 小盘低功耗版（默认启用易失性 `journald`、关闭 swap，适合小盘/闪存设备）
- **`LinW`**：VMware VM（Apple Silicon VMware Fusion ARM64 虚拟机版，默认安装 `open-vm-tools`）
- **`LinS`**：Standard（通用物理机 / VPS 版，保留安全自动更新默认开关）

## 文件清单

| 文件 | 作用 |
|---|---|
| `setup.sh` | 通用 Debian / Ubuntu 装后优化脚本（利弊交互 `[Y/n/a]` 开关、`-y` 全默认免交互、`--mode LinO\|LinW\|LinS`；覆盖免密 sudo、SSH 公钥、时区、APT 镜像、基础 CLI 工具、sysctl/BBR、journald 限额、精简服务、`open-vm-tools`、Docker、UFW 与升级清理） |
| `preseed.cfg` | Debian 12/13 通用无人值守安装应答模板（自动分区、SSH/sudo 基座、挂载 `OPONLIN` 配置盘自动拷入 `setup.sh` 与 `authorized_keys`） |
| `config.example.env` | 配置模板（复制为 `config.env` 后生效，`config.env` 已加入 `.gitignore`） |
| `build.sh` | 一键渲染配置、生成轻量 `linw-setup.iso`（卷标 `OPONLIN`），并在 `LINW_VM_DIR` 不存在时按宿主机硬件自适应创建 `LinW.vmwarevm` |

## 快速开始

### 1. 准备本地配置

```bash
cp config.example.env config.env
# 按需编辑 LIN_USER / LIN_PASS / LIN_MIRROR / SSH_KEYS / LINW_SRC_ISO / LINW_VM_DIR
./build.sh
```

### 2. LinW（VMware Fusion ARM64 虚拟机）

1. `./build.sh` 会生成轻量 `linw-setup.iso`，并在 `LINW_VM_DIR` 不存在时创建 `LinW.vmwarevm`。
2. 挂载官方 Debian `arm64-netinst` ISO（光驱 1）与 `linw-setup.iso`（光驱 2）完成安装（或在启动菜单传入 `preseed/file=/cdrom/preseed.cfg`）。
3. 首次进入系统后运行：`sudo /opt/oponlin/setup.sh -y --mode LinW`。

### 3. LinO / LinS（物理机 / VPS / 既有 Ubuntu）

直接在目标机器拉取或拷贝 `setup.sh` 后执行：

```bash
sudo ./setup.sh --mode LinS   # 或 LinO；加 -y 直接采纳模式默认预设
```
