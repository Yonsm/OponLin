# OponLin

极简、全程无人值守的 Debian（兼顾 Ubuntu / Armbian 等 apt 系）安装与装后优化套件（与 [OponWrt](https://github.com/Yonsm/OponWrt)、[OponWin](https://github.com/Yonsm/OponWin) 对应），零配置文件开箱即用。

- **一等完整支持**：Debian 12 / 13（`build.sh` 无人值守装机 + `setup.sh` 装后优化）。
- **装后优化支持**：Ubuntu 22.04 / 24.04 LTS、Armbian、Raspberry Pi OS、DietPi、Linux Mint、Pop!_OS、Kali Linux 等 apt 系发行版（直接运行 `setup.sh`）。
- **默认凭据**：主机名 `Lin`、管理员 `admin`、密码 `12345678`（构建时可按 `e` 交互修改，或用环境变量覆盖）。

## 一、虚拟机怎么装（macOS：首选 [Thufur](https://github.com/zhs852/thufur)，兼容 VMware Fusion）

> **强烈推荐 [Thufur](https://github.com/zhs852/thufur)**：轻量开源的 macOS 原生虚拟机，采用纯文本 `config.toml` 与单目录包结构，配合本脚本支持 SSH 直连、自动等装完一条龙优化及 APFS 秒级零拷贝快照。

### 一）一键建机并开机

在空目录或放有 Debian ISO 的目录运行 `build.sh`（没有 ISO 时会自动提示下载最新官方 Debian 13 并校验 SHA256），选择 **Thufur** 或 **VMware Fusion**，建机后默认回车即可自动开机（未自动打开时直接双击 `Lin.thufur` 或 `Lin.vmwarevm`）；Thufur 还会询问是否自动等待装完并直接通过 SSH 跑完 `setup.sh` 与收尾，全程可不切窗口：

```bash
./build.sh
```

### 二）自动装完并运行装后优化

开机后**全程无需点任何安装向导**，约 3 分钟自动装完 Debian 并重启。首次登录系统终端（或运行 `./build.sh ssh`）会自动弹出 `/opt/oponlin/setup.sh`（如未自动弹出或需重跑，手动执行即可）：

```bash
/opt/oponlin/setup.sh      # 逐项回车确认；全默认免交互加 -y
```

### 三）收尾与快照管理

`setup.sh` 跑完重启验收无误后，回到 macOS 同一目录执行收尾（清理、关机、弹出安装介质并创建 `Baseline` 基线快照；原版 ISO 会保留）：

```bash
./build.sh finish     # 收尾（直接运行 ./build.sh 回车也能自动识别；Thufur 尚未优化时可顺手 SSH 远程跑完）
./build.sh snapshot   # 后续随时新建快照
./build.sh restore    # 从快照回滚并可选立即开机（保留原快照，可反复回滚）
./build.sh ssh        # Thufur 免记端口一键 SSH 直连
```

## 二、物理机怎么装（N5105 / 工控机 / 笔记本 / VPS）

### 一）全新无人值守装机

1. 在 macOS 运行 `./build.sh`（无 ISO 时自动提示下载官方 Debian 13），选择 **物理机无人值守镜像**（或直接 `./build.sh disk`），生成单张 `oponlin-auto.img`（约 750MB）。
2. 插上 U 盘时脚本会自动检测外置 U 盘并询问一键写入（输入 `WIPE` 二次确认）；也可手动用 BalenaEtcher / Rufus / `dd` 写入，或双击挂载把全部文件拷到目标机现有的 **FAT32 分区**根目录，从 UEFI 启动。
3. **开机全自动完成安装并重启**（单块空盘自动静默分区，512e/512n 盘默认 64MB EFI、4Kn 盘自动 300MB EFI；多盘或已有旧数据时会自动停在分区页等你手动选盘，不会误删原有数据）。
4. 重启登录后执行装后优化：
   ```bash
   /opt/oponlin/setup.sh
   ```

### 二）已有 Debian / Ubuntu / Armbian 系统

无需 `build.sh`，直接把 `setup.sh` 拷到目标机器执行（脚本会自动 `sudo -E` 提权）：

```bash
./setup.sh      # 逐项回车确认；全默认免交互加 -y
```

## 三、详细说明（以下内容一般不用看）

> 正常装机看上面几步就够了；以下仅在需要自定义参数、了解备选装法或排查问题时查阅。

### 一）默认装后优化内容与环境变量覆盖

配置优先级：**命令行环境变量 > 脚本内置默认**。

- **默认装后改动**：免密 `sudo` 与 SSH 公钥、常用 CLI 工具、BBR/fq 内核调优、限制 journald 日志、禁用蓝牙/打印等后台服务；虚拟机额外默认安装 **KDE Plasma + 150% 缩放 + 纯蓝壁纸 `#3A6EA5` + 中文/Fcitx5 + Chromium + 自动登录 + 虚拟机工具**并禁用自动更新，物理机默认无桌面。所有开关均支持交互调整或用 `OPT_*` 环境变量预设。
- **核心变量**：`LIN_HOST`（默认 `Lin`）、`LIN_USER`（默认 `admin`）、`LIN_PASS`（默认 `12345678`）、`LIN_NAME`（用户全名，默认同 `LIN_USER`）、`LIN_TZ`（默认 `Asia/Shanghai`）、`LIN_MIRROR`（APT 镜像）、`LIN_CD_MIRROR`（ISO 下载镜像）。
- **构建变量**：`SRC_ISO`、`LIN_ISO_DIR`、`SSH_KEYS`（默认 `~/.ssh/authorized_keys`）、`VM_DIR`、`VM_CPUS`、`VM_MEM_MB`、`VM_DISK_GB`（默认 `60`）、`SSH_PORT`（Thufur 默认 `2223`）、`VM_ARCH`。
- **示例**：
  ```bash
  LIN_PASS=yourpass OPT_DESKTOP=gnome ./build.sh
  OPT_DESKTOP=xfce OPT_CONTAINER=docker ./setup.sh -y
  ```

### 二）全部命令与 `OPT_*` 开关

**`./build.sh`**：
```bash
./build.sh                                # 交互菜单：自动识别已有虚拟机（收尾/快照/还原）或新建目标
./build.sh thufur                         # 构建或刷新 Thufur 虚拟机
./build.sh vmware                         # 构建或刷新 VMware Fusion 虚拟机
./build.sh disk                           # 生成物理机单张无人值守镜像 oponlin-auto.img
./build.sh finish [thufur|vmware]         # 装完收尾：清理、关机、弹出介质并建基线快照
./build.sh snapshot [thufur|vmware] [名称] # 为已关机虚拟机创建快照
./build.sh restore [thufur|vmware] [名称]  # 还原到指定快照（保留原快照，可反复回滚）
./build.sh ssh [命令...]                   # 免记端口直连 Thufur 虚拟机 SSH
./build.sh --fetch --cn                   # 清华源下载最新官方 Debian netinst ISO + 官方 SHA256 校验
```

> **Thufur 快照机制**：有 `thufur` CLI 时走 QCOW2 内部快照；使用 Thufur App 时在 APFS 卷上走 `cp -c -R` 秒级零拷贝克隆（如 `Lin-Baseline.thufur`），非 APFS 卷自动回退整包复制，还原采用两段式原子切换且保留原快照。

**`./setup.sh`**（支持 `-y`/`--yes`、`--zh`/`--en`）：
`OPT_SUDO`、`OPT_SSH_KEYONLY`、`OPT_BASE`、`OPT_MIRROR`、`OPT_SYSCTL`、`OPT_NOSLEEP`、`OPT_JOURNAL`、`OPT_BLOAT`、`OPT_FLASH`、`OPT_OVERLAY`、`OPT_BRIDGE`、`OPT_DESKTOP`（`none/kde/gnome/xfce/lxqt/cinnamon/mate/budgie`）、`OPT_AUTOLOGIN`、`OPT_GUI_ZH`、`OPT_BROWSER`、`OPT_VMTOOLS`、`OPT_NO_UU`、`OPT_UFW`、`OPT_CONTAINER`（`none/docker/podman`）、`OPT_UPGRADE`。

### 三）物理机备选方案：不构建完整镜像时的两种玩法

不想构建 ~750MB 的 `oponlin-auto.img` 时，物理机还有两种备选：

#### A. 直接用原盘 ISO 手动装，装完跑 `./setup.sh`（对齐默认无人值守配置）
直接把官方 Debian netinst ISO 写进 U 盘启动，安装向导按下面清单选，装出来的底子与无人值守版完全一致：
1. **语言 / 地区 / 键盘**：`English` → `United States` → `American English`（系统保持 `en_US.UTF-8` 避免终端乱码；需要中文桌面后续由 `setup.sh` 的 `OPT_GUI_ZH` 装中文与 Fcitx5）。
2. **主机名 / 域名**：主机名填 `Lin`（或自定义），域名填 `local` 或留空。
3. **Root 密码**：**留空直接回车**（自动禁用 root 密码登录，并把下一步创建的普通用户加入 `sudo` 组）。
4. **普通用户**：全名/用户名填 `admin`（或自定义，注意部分旧版向导若提示 `admin` 保留则先填其他名或装完再改），密码设 `12345678`。
5. **时区**：选 `Asia/Shanghai`（或所需时区）。
6. **磁盘分区**：单块空盘选「Guided - use entire disk（向导 - 使用整个磁盘）」→「All files in one partition（将所有文件放在同一个分区中）」；多盘或有旧数据时按需手动选盘。
7. **APT 镜像源**：选中国 → `mirrors.tuna.tsinghua.edu.cn`（海外留默认 `deb.debian.org`）；不参与软件使用统计（`No`）。
8. **软件选择（Software selection）**：**取消勾选** `Debian desktop environment` 和 `GNOME`，**只保留** `SSH server` 和 `standard system utilities`（桌面与工具统一由 `setup.sh` 安装）。
9. **装完重启登录**：把 `setup.sh` 拷进去运行 `./setup.sh`（或 `./setup.sh -y`）。

#### B. 双盘 / 双分区不重打包原盘（进阶）
目标机器上有两个分区（或两张 U 盘）时，也可以复用虚拟机那个约 120MB 的引导盘而不重打包原盘：
- **分区 / U 盘 1（FAT32，卷标 `OPONLIN`）**：放入 `vmware-setup.iso`（或 `build.sh disk` 生成镜像）里的 `EFI/`、`boot/`、`install.*`、`setup.sh`、`setup.env`。
- **分区 / U 盘 2（原始写入原盘 ISO）**：将官方 Debian netinst ISO 用 `dd` 原样写入另一个分区或第二张 U 盘（注意：不是把 `.iso` 文件直接拷进文件系统，Debian 标准 `netinst` 的 `cdrom-detect` 只扫描裸 ISO9660 / 解包后的 `.disk/info` + `dists/`）。
- UEFI 从 `OPONLIN` 启动，自动加载 `preseed.cfg` 并识别第二张盘里的原版安装源，全程无人值守装完。

### 四）`overlayroot` 内存只读根与常见问题

- **overlayroot 内存只读根（`OPT_OVERLAY=1`）**：将根分区挂载为只读，运行期写入落入内存 `tmpfs`（上限物理内存 50%，按需占用），重启恢复干净状态；适合 16GB 傲腾/eMMC/SD 卡或工控设备。日常持久化维护可执行 `sudo overlayroot-chroot`，或运行 `setup.sh` 交互关闭。
- **Thufur 画面发糊**：在 Thufur 设置中开启「使用物理分辨率」，虚拟机内 KDE 已预设 150% 缩放。
- **Thufur Tools**：`build.sh` 自动将本机 `Thufur Tools.iso` 解包进 `Setup.img`，`setup.sh` 优先安装并在不可用时自动回退 `open-vm-tools`。
- **手动挂载**：若未使用自动引导盘，可手动 `sudo mount -L OPONLIN /mnt && bash /mnt/setup.sh`。

### 五）文件清单

| 文件 | 作用 |
|---|---|
| `build.sh` | macOS 虚拟机无人值守建机/收尾/快照脚本，以及物理机单盘无人值守镜像生成脚本 |
| `setup.sh` | 通用 Debian / Ubuntu 装后优化脚本（自动提权、自动探测环境，支持 `-y` 与全量 `OPT_*`） |
| `preseed.cfg` | Debian 12/13 无人值守安装模板（单空盘自动静默分区，多盘或已有分区时停下手动选盘） |
