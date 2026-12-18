# OponLin

极简、可插拔的 Debian（兼顾 apt 系如 Ubuntu / Armbian）通用无人值守安装与装后优化套件（与 `OponWrt`、`OponWin` 对应），直接复用官方原版镜像，零大 ISO 重打包。

## 命名约定（LinO / LinW / LinS）

- **`LinO`**：Optane / 小盘低功耗版（默认易失性 `journald`、关闭 swap、禁休眠，多网口主机默认启用 `br0` 二层网桥，可选 `overlayroot` 只读根）
- **`LinW`**：VMware VM（Apple Silicon VMware Fusion ARM64 虚拟机版，默认 KDE Plasma + 经典纯蓝背景 `#3A6EA5` + 中文界面/Fcitx5/Chromium + 自动登录/永不熄屏 + `open-vm-tools`/`kscreen` 窗口自适应 + 150% 缩放 + 3D 加速）
- **`LinS`**：Standard（通用物理机 / VPS 版，默认保留安全自动更新）

## 文件清单

| 文件 | 作用 |
|---|---|
| `setup.sh` | 通用 Debian / Ubuntu 装后优化脚本（利弊交互 `[Y/n/a]` 开关、`-y` 免交互、`--mode LinO\|LinW\|LinS`；覆盖免密 sudo、SSH 公钥与独立加固片段、APT 镜像与安全备份、时区与 CLI 工具、sysctl/BBR、禁休眠/不熄屏、journald 限额、精简服务、`overlayroot`、可选桌面 `none/xfce/kde`（`LinW` 默认 `kde` 含 `systemsettings`/`kscreen` 与纯蓝壁纸）+ 中文界面/字体/Fcitx5/Chromium、`open-vm-tools`、UFW、可选容器 `none/docker/podman` 与升级清理） |
| `preseed.cfg` | Debian 12/13 通用无人值守安装应答模板（自动分区、SSH/sudo 基座、`late_command` 拷入 `setup.sh` 与 `authorized_keys`） |
| `config.example.env` | 配置模板（复制为 `config.env` 后生效，`config.env` 已加入 `.gitignore`） |
| `build.sh` | 渲染配置、自动拉取最新官方 Debian ARM64 镜像（`--fetch` / `--fetch-cloud`）、生成轻量配置 ISO（`OPONLIN` 或 NoCloud `cidata`），并自适应创建 `LinW.vmwarevm` |

## 快速开始

### 1. 准备本地配置

```bash
cp config.example.env config.env
# 按需编辑 LIN_USER / LIN_PASS / LIN_MIRROR / SSH_KEYS / LINW_VM_DIR
```

### 2. LinW（VMware Fusion ARM64 虚拟机）

**方式 A：官方 Cloud Image + NoCloud `cidata`（默认推荐，十几秒开机即用，零安装交互）**

```bash
./build.sh --fetch   # 自动下载官方最新版 Debian 13 ARM64 Cloud 镜像并校验 SHA512，生成 cidata 配置 ISO 与 LinW.vmwarevm
```

开机自动注入用户、SSH 公钥并拷入 `/opt/oponlin/setup.sh`，SSH 登录后直接运行：

```bash
sudo /opt/oponlin/setup.sh -y --mode LinW
```

**方式 B：原版 `netinst` ISO（传统完整安装）**

```bash
./build.sh --netinst --fetch --cn   # 拉取官方 arm64-netinst.iso（清华源加速 + 官方 SHA256 校验）并生成 OPONLIN 配置 ISO
```

如需全程无人值守，可在宿主机另开终端运行 `./build.sh --serve-preseed`，按提示在 GRUB 追加 `auto=true priority=critical url=...`。装完进入系统后运行 `sudo /opt/oponlin/setup.sh -y --mode LinW`。

### 3. LinO / LinS（物理机 / VPS / 既有 Ubuntu）

直接在目标机器拷贝 `setup.sh` 后执行：

```bash
sudo ./setup.sh --mode LinS   # 或 LinO；加 -y 直接采纳模式默认预设
```
