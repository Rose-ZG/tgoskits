---
sidebar_position: 2
sidebar_label: "SG2002 部署与捡球验收"
title: "AKA-00 SG2002 网球机器人 StarryOS 部署指南"
---

# AKA-00 SG2002 网球机器人 StarryOS 部署指南

本文只讲 SG2002 主控的 AKA-00：从一张有备份的 SD 卡开始，部署 StarryOS，通过串口和 SSH 登录，依次确认摄像头、TPU、底盘、机械臂，最后运行“发现网球 → 对准并靠近 → 停车 → 夹取并抬起”的自主流程。Windows 用于串口和桌面控制，Ubuntu 或容器用于交叉编译。每一步均说明执行位置、成功条件和下一步。

本文是[网球机器人上手指南](getting-started.md)的 SG2002 细化版本。命令基线和已验证范围截至 **2026-12-10**。当前实车已验证 StarryOS 启动、ROSE 联网、SSH、连续视频、TPU 检测和底盘短时动作；机械臂存在“能读取位置但部分关节不到位”的未解决问题，**尚未完成 StarryOS 整车自主捡球验收**。后文给出完整部署和验收步骤，未把待执行步骤写成成功记录。

## 1. 部署目标

复现时应把“系统可运行”和“机器人已捡到球”分别判断。`akars` 的 `run_tennis_hunter()` 负责自主流程，AKA Studio 负责连接、预览和人工调试；打开桌面预览不会自动启动自主捡球。

### 1.1 完成标准

本指南的交付目标是追球、夹取、抬起及恢复下一轮观察。SG2002 基线的 `RobotStatus` 只有追球与抓取两类状态，没有 RK3588 路线中的找桶、靠桶和投桶状态。它也没有夹持力或球体在爪检测，物理抓取结果需要现场观察或录像确认。

| 层次 | 必须观察到的结果 | 不能替代它的现象 |
| --- | --- | --- |
| 系统 | `osrelease` 含 `starry`，进入真实 Shell | 只看到 U-Boot、OpenSBI 或窗口里的系统下拉选项 |
| 网络 | Windows 使用指定密钥实际登录 SSH | Wi-Fi 关联成功、保留着一个旧 IP |
| 视觉 | 连续至少 6 帧新图像，球位置变化与画面一致 | 一张存图或反复显示旧画面 |
| 检测 | 实拍网球得到有效类别、置信度和位置 | 程序只打印模型加载成功 |
| 底盘 | 左右方向正确，前进、转向、停止均有实际响应 | 串口写入成功或只有 ACK |
| 机械臂 | 三关节实际运动并回读到位，夹爪能夹住球 | ID 查询成功、指示灯亮或发出动作命令 |
| 整车 | 同一次 StarryOS 运行内自主靠近、停稳、夹住并抬起球 | 手动遥控完成、仅触发了抓取函数 |

建议至少做 3 轮完整试验，保留每轮结果，失败轮次也记录。成功率必须用成功轮数除以总轮数，不能只保存成功片段。

### 1.2 命令执行位置

后文代码块之前标明执行位置。Ubuntu 的 Bash、Windows 的 PowerShell、U-Boot 和板端 Shell 是四个不同环境，提示符不需要复制。`add_network` 是 `wpa_cli` 的子命令，不能直接在板端 Shell 输入。

| 环境 | 识别方式 | 主要任务 |
| --- | --- | --- |
| Windows PowerShell | `PS ...>` | 串口工具、SSH、文件传输、AKA Studio |
| Ubuntu / 容器 Bash | `$` | 编译、检查 ELF、准备部署归档 |
| U-Boot | 本车为 `soph#` | 装载 FIT、DTB，执行 `bootm` |
| 厂商 Linux Shell | 本车内核 `5.10.4-tag-` | 准备持久文件、保存热点和公钥 |
| StarryOS Shell | 普通镜像或诊断镜像的交互提示符 | 验收设备、运行用户程序 |

本文示例约定热点名为 `ROSE`，板端地址暂用 `172.20.10.2`，Windows 地址暂用 `172.20.10.3`。**地址均须现场查询**。全文统一将应用目录记为 `/mnt/data/aka00`；已有部署可沿用其他目录，但模型、库、命令和桌面配置必须一起调整。

## 2. 硬件确认

主控板负责视觉与决策，ESP32-C3 负责底盘电机，机械臂通过另一条 UART 接收总线舵机命令。分清调试 UART 与设备控制 UART，可以避免把“能登录主板”误认为“底盘已连通”。

### 2.1 器材与供电

准备 AKA-00 SG2002 主控、原配 ESP32-C3/DRV8833 底盘、三关节总线舵机机械臂、USB UVC 摄像头、SD 卡和读卡器、USB 转 TTL 串口转接器，以及可互通的 2.4 GHz WPA2 网络。摄像头数据线接主控 USB Host，ESP32 的 USB 接口用于其自身通信或烧录，不能替代主控摄像头接口。

串口转接器与主板共地，主板 TX 接转接器 RX、主板 RX 接转接器 TX。先按载板说明确认 TTL 电平；主板有车载供电时，转接器 VCC 留空，避免反向供电。改接线在断电后进行，首次动作测试给轮子和机械臂留出行程。

### 2.2 本车接口映射

本车底盘接 UART1，因此运行时显式传入 `--motor /dev/ttyS1`。上游 `MotorConfig` 的默认值 `/dev/ttyS3` 仅是默认路径，不表示所有 AKA-00 都这样接线。内核能列出节点也不代表对应引脚已切换到 UART 功能。

| 用途 | 板端接口 | 本车连接 | StarryOS 引脚设置 |
| --- | --- | --- | --- |
| 主控调试 | UART0 | USB 转 TTL，Windows COM 号按设备管理器确认 | 不改调试复用 |
| 底盘 | `/dev/ttyS1` | A19 TX、A18 RX，与 ESP32 交叉连接并共地 | 偏移 `0x64/0x68`，功能 6 |
| 机械臂 | `/dev/ttyS2` | A28 TX、A29 RX，接对应舵机控制板 | 偏移 `0x70/0x74`，功能 2 |
| 摄像头 | `/dev/cvi-usb-camera0` | 主控 USB Host | 原生摄像头接口 |
| TPU | `/dev/cvi-tpu0` | SG2002 内置 | 原生 TPU 接口 |

两路控制串口均为 115200、8N1。上述偏移相对本载板 FMUX 基址，适用于本车验证过的设备树和接线；其他载板先查原理图。StarryOS 使用 `/dev/pinmux`，不照搬 Linux 的 `devmem`。

### 2.3 底盘固件配套

本文按 [AKA-00 底盘协议](https://github.com/chenlongos/AKA-00/blob/main/PROTOCOL.md)和 `akars/src/motor.rs` 核对命令。部署前记录 ESP32 固件来源、提交号以及是否存在断联停车看门狗，不因主控换系统就盲目重刷 ESP32。

| 命令 | 含义 | 本基线的载荷 |
| --- | --- | --- |
| `0x01` | 初始化 | 空 |
| `0x02` | 配置编码器与 PWM | PPR、PWM 频率，各 16 位大端 |
| `0x10` | 设置一个电机 | 电机 ID + 16 位有符号大端 PWM |
| `0x11` | 停止一个电机 | 电机 ID |
| `0x13` | 同时设置两个电机 | 左右各 16 位有符号大端 PWM，须固件支持 |

帧为 `AA 55 CMD LEN PAYLOAD XOR`，异或从 `CMD` 计算到载荷末尾。这里的 PWM 值与桌面百分比不同，不能把 `0x10/0x13` 的整数直接理解成真实轮速百分比。`akars` 的 `speed_scale`、`min_speed` 会再次映射速度；桌面 60% 上限不会限制独立运行的 `akars`。部分上游固件已经移除静默看门狗，本车曾验证的看门狗也不是所有固件都具备的通用保证。

## 3. 开发环境与构建

建议把编译放在 Ubuntu 或官方容器中，把 Windows 留作交互端。StarryOS 内核目标是裸机 RISC-V，`akars` 是带 musl 用户态的 RISC-V ELF，两者不能互换；RK3588 的 AArch64 程序和 RKNN 模型也不适用。

### 3.1 获取源码

在 Ubuntu Bash 执行。首次获取 TGOSKits 后记录准确提交，再初始化其子模块；复现已有记录时应切到记录中的提交。本文所在文档分支的提交不等于实车曾运行的内核版本，内核版本要另外记录。

```bash
git clone --branch dev https://github.com/rcore-os/tgoskits.git
cd tgoskits
git submodule update --init --recursive
git rev-parse HEAD
git submodule status > submodule-versions.txt
docker pull ghcr.io/rcore-os/tgoskits-container:latest
docker image inspect ghcr.io/rcore-os/tgoskits-container:latest \
  --format '{{index .RepoDigests 0}}'
docker run --rm -it -v "$PWD":/workspace -w /workspace \
  ghcr.io/rcore-os/tgoskits-container:latest
```

保存镜像 digest，后续可用该 digest 替代 `latest` 复现环境。容器内确认 `cargo --version`、`rustc --version`、`mkimage -V` 可运行；本机安装路线和各平台差异见[上手指南](getting-started.md)。

### 3.2 构建 StarryOS

在 TGOSKits 根目录的 Ubuntu / 容器 Bash 执行，使用统一任务入口。`aka-00-sg2002` 预设选择车板配置，避免把荔枝派 Nano 或其他平台的设备树混进部署包。

```bash
cargo xtask starry build --preset aka-00-sg2002
mkimage -l target/riscv64gc-unknown-none-elf/release/starryos.uimg
sha256sum target/riscv64gc-unknown-none-elf/release/starryos.uimg \
  os/StarryOS/configs/board/aka-00-sg2002.dtb
```

应得到 `starryos.uimg` 和 `aka-00-sg2002.dtb`。检查 FIT 中内核运行地址与入口为 `0x80200000`，记录 FIT 全文件和 DTB 的 SHA-256。`iminfo` 显示的内核载荷摘要与 FIT 整文件摘要是不同对象，不能直接比较。改配置后显式重新选择预设，或按任务工具支持的配置参数构建，避免继续使用旧的默认配置副本。

### 3.3 构建模型校验包

在同一个 TGOSKits 工作区执行仓库提供的脚本。它们准备固定版本工具链和 CVI SDK，再生成包含 validator、模型、测试图片及库的同一份归档。这里只编译用户态校验包，不替代内核构建。

```bash
benchmarks/starry/aka00-tennis-yolo/scripts/setup.sh
benchmarks/starry/aka00-tennis-yolo/build-validator.sh
sha256sum benchmarks/starry/aka00-tennis-yolo/install/sg2002_riscv64_musl/akars_tennis-deploy.tar
```

模型基线来自 `BattiestStone4/akars` 提交 `fc15c583849a84126a24660e97e983fbf327ff69`，SDK 固定提交为 `6fa0d80a635db13b6b9dc061d68b8da0593b79f3`。离线压缩包参数、库清单与校验标记见[固定图片推理测试说明](https://github.com/rcore-os/tgoskits/blob/dev/benchmarks/starry/aka00-tennis-yolo/README.md)。

### 3.4 构建自主程序

在 Ubuntu 的另一个目录获取独立 `akars` 项目，不在 TGOSKits 内核目录直接执行原生 Cargo 构建。这里固定源代码提交，且显式启用 TPU 链接；仅构建 Web 或桩函数版本不足以运行真实检测。

```bash
git clone https://github.com/BattiestStone4/akars.git
cd akars
git checkout fc15c583849a84126a24660e97e983fbf327ff69
scripts/setup.sh
AKARS_LINK_SG2002=1 \
RUSTFLAGS='-C target-feature=-crt-static -C link-arg=-Wl,--dynamic-linker=/lib/ld-musl-riscv64.so.1' \
  scripts/build.sh --locked
readelf -h target/riscv64gc-unknown-linux-musl/release/akars
readelf -l target/riscv64gc-unknown-linux-musl/release/akars
sha256sum target/riscv64gc-unknown-linux-musl/release/akars
```

该命令选择本车已有的 `/lib/ld-musl-riscv64.so.1` 加载器，并保留动态 CRT 设置。运行前必须确认板端确有这一加载器；其他 rootfs 按实际加载器重新构建。不要直接替换板端 `/lib`。ELF 应为 64 位 RISC-V，`PT_INTERP` 应与上述加载器一致。

现场另有未提交到该上游的 `--chase-only/--observe`、Linux 相机和 ACK 检查改动。**本文通用命令不依赖这些补丁**，不能假设从上述固定提交构建就具备这些参数。若用现场改版，另存补丁、提交号与二进制摘要，先检查 `./akars --help`。

### 3.5 组装部署目录

把用户态程序、模型和库一起交付，避免运行时混用旧文件。在 Ubuntu Bash 设置两个绝对路径，分别指向刚才的 TGOSKits 和 akars 工作区；示例路径按自己的目录替换。

```bash
TGOS="$HOME/tgoskits"
AKARS="$HOME/akars"
PKG="$HOME/aka00-package"
test ! -e "$PKG" || { echo '请换一个尚不存在的打包目录'; exit 1; }
mkdir -p "$PKG/aka00"
cp -a "$TGOS/benchmarks/starry/aka00-tennis-yolo/install/sg2002_riscv64_musl/akars_tennis/." "$PKG/aka00/"
cp "$AKARS/target/riscv64gc-unknown-linux-musl/release/akars" "$PKG/aka00/akars"
cd "$PKG/aka00"
find . -type f ! -name SHA256SUMS -exec sha256sum {} + > SHA256SUMS
cd "$PKG"
tar -cf aka00-app.tar aka00
sha256sum aka00-app.tar
```

归档中应有 `aka00/akars`、`aka00/akars-tennis-validator`、`aka00/model/`、`aka00/lib/` 和 `aka00/validation/`。随包生成的 `run.sh` 默认使用 `/akars_tennis`，本文不直接运行它，而是在实际目录显式调用 validator。

## 4. SD 卡与持久文件

AKA-00 通常以 FAT 第一分区存放引导文件，以 ext4 第二分区提供 rootfs。保留载板匹配的 `fip.bin` 和厂商 Linux `boot.sd`，可以在 StarryOS 调试失败时回到厂商系统检查。不要把只有内核的文件当整卡镜像烧录。

### 4.1 备份与底包

已经有可用卡时先做整卡备份，再改内核或文件。Windows 可使用支持读取整盘的镜像工具；Ubuntu 用 `lsblk` 核对读卡器，替换下面的 `/dev/sdX`。备份目标是电脑上的新文件，大小应等于整盘容量，完成后记录摘要。

```bash
lsblk -b -o NAME,SIZE,MODEL,TRAN,FSTYPE,MOUNTPOINTS
sudo blockdev --getsize64 /dev/sdX
sudo dd if=/dev/sdX of=aka00-original.img bs=4M status=progress conv=fsync
sha256sum aka00-original.img
```

没有备用卡也必须保留电脑端完整备份及校验信息。确需恢复底包时，使用与 AKA-00 SG2002 载板匹配的[厂商发布资源](https://github.com/chenlongos/AKA-00/releases)，先核对发布摘要、镜像大小和目标卡容量，再按镜像工具流程恢复；不要用未经确认的 `PhysicalDrive` 或磁盘号照抄写入命令。

### 4.2 写入内核

内核与 DTB 优先复制到已挂载的 FAT 分区。Ubuntu Bash 中将 `FAT` 设为实际挂载点，先把原文件复制到电脑备份目录。若 FAT 空间不足，不删除 `fip.bin/boot.sd` 腾空间，改走下一小节的板端持久部署路径。

```bash
FAT=/path/to/mounted-fat
df -h "$FAT"
cp target/riscv64gc-unknown-none-elf/release/starryos.uimg "$FAT/"
cp os/StarryOS/configs/board/aka-00-sg2002.dtb "$FAT/"
sha256sum "$FAT/starryos.uimg" "$FAT/aka-00-sg2002.dtb"
sync
```

摘要与构建产物一致后卸载分区并安全弹出读卡器。不要在 Windows 弹出“需要格式化”时格式化 ext4。对于 rsext4 兼容性未知的卡，避免在宿主机挂载后修改 ext4；持久文件交由板端厂商 Linux 写入并同步，再在 StarryOS 中验收。

### 4.3 部署应用与启动资源

持久部署在**厂商 Linux**下完成，准备完才切换 StarryOS。先从串口取得 Linux 实际 IP，核对 SSH 主机指纹后，用镜像提供的账户或已有密钥传文件。下面在 Ubuntu Bash 传送第 3.5 节生成的归档；替换板端实际 IP，使用二进制管道，不要求板端提供 SFTP。

```bash
cat "$HOME/aka00-package/aka00-app.tar" | \
  ssh root@172.20.10.2 'cat > /tmp/aka00-app.tar'
ssh root@172.20.10.2 'sha256sum /tmp/aka00-app.tar'
```

板端归档摘要应与第 3.5 节一致。再在板端 Linux Shell 解包到新的目录，已有同名目录时停止并备份，不覆盖正在使用的部署。

```sh
test ! -e /mnt/data/aka00 || { echo '目录已存在，请先备份或改用新目录'; exit 1; }
mkdir -p /mnt/data
tar -xf /tmp/aka00-app.tar -C /mnt/data
cd /mnt/data/aka00 || exit 1
sha256sum -c SHA256SUMS
chmod 755 akars akars-tennis-validator
export LD_LIBRARY_PATH="$PWD/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
./akars --help
sync
```

此时成功只说明 Linux 能看到文件及 ELF 可启动，尚未证明 StarryOS 可用。若 FIT 放不下 FAT，可同样经板端 Linux 在新目录 `/mnt/data/aka00-boot/` 存放 FIT 与 DTB、计算摘要并 `sync`，之后用 U-Boot 的 `ext4load` 读取它们。

为了下一步只读 StarryOS 也能联网，提前在应用目录存放 [AKA Studio 的 ROSE 配网脚本](https://github.com/Rose-ZG/AKA-Studio/blob/4e53c3ca5f4f872b3ad74e500424ecbadb181952/starry_wifi.py)，文件名为 `starry_wifi.py`。只下载公开源码，密码与私钥不随部署包上传。该脚本从本卡已有的 `/etc/wpa_supplicant.conf` 读取 ROSE 配置，不包含通用交互配网功能。

## 5. ROSE 与 SSH 前置准备

这一步先在可写的厂商 Linux rootfs 完成：保存热点配置、客户端公钥和 SSH 服务端主机密钥。只读 StarryOS 会复用这些文件；重新上电后 `/tmp` 中临时启动的 SSH 服务需要再次建立。

### 5.1 保存 ROSE 配置

Windows 先连接 ROSE；手机热点开启 2.4 GHz 兼容模式。板端 Linux 通过串口登录后，先用 `wpa_cli -i wlan0 list_networks` 找现有 ROSE 条目，有则复用其 ID。没有条目时执行下面的添加流程；`add_network` 返回的数字才是本次 ID，不固定使用 1。

```sh
wpa_cli -i wlan0 add_network
```

假设实际返回 `1`，在同一板端 Linux Shell 依次执行。密码只在本地串口输入，避免把真实密码粘贴到日志或文档中；若串口工具保存全部输入，先暂停其输入记录。

```sh
wpa_cli -i wlan0 set_network 1 ssid '"ROSE"'
printf 'ROSE password: '
read -r -s WIFI_PASSWORD
printf '\n'
wpa_cli -i wlan0 set_network 1 psk "\"$WIFI_PASSWORD\""
unset WIFI_PASSWORD
wpa_cli -i wlan0 enable_network 1
wpa_cli -i wlan0 select_network 1
wpa_cli -i wlan0 save_config
wpa_cli -i wlan0 status
ip -4 addr show dev wlan0
```

`set_network/enable_network/select_network/save_config` 均应返回 `OK`，最终 `wpa_state=COMPLETED`。若 `save_config` 返回 `FAIL`，停止重启流程，检查运行中的 wpa_supplicant 使用哪份配置、文件可写性以及 `update_config=1`；“当前已连接”不表示“断电配置已保存”。详情及没有 wpa_supplicant 控制端的配网方式见[临时联网操作记录](https://github.com/Rose-ZG/tgoskits/blob/721b526aa424968f8ddde78a373f06b4df084db1/workspace/aka00-board-lab/network-and-ssh.md)。

### 5.2 配置客户端身份

Windows PowerShell 中准备专用密钥。已有可用密钥时复用实际路径；文件已存在时不覆盖。`AKA Studio` 使用批处理公钥认证，不能通过其 SSH 输入框完成登录密码问答，带口令私钥需要事先由系统 ssh-agent 解锁。

```powershell
$ConfigDir = Join-Path $env:USERPROFILE '.aka-studio'
New-Item -ItemType Directory -Force $ConfigDir | Out-Null
ssh -V
ssh-keygen -t ed25519 -f "$ConfigDir\id_ed25519"
Get-Content "$ConfigDir\id_ed25519.pub"
```

把输出的**公钥完整一行**经可信串口写入板端 Linux 的 `/root/.ssh/authorized_keys`，不传私钥。`authorized_keys` 可有多行，保留已有条目，避免重复追加。板端命令中的占位文本必须换成自己的真实公钥。

```sh
umask 077
mkdir -p /root/.ssh
chmod 700 /root/.ssh
printf '%s\n' '替换为ssh-ed25519开头的完整公钥' >> /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
ls -l /etc/ssh/ssh_host_ed25519_key
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
sync
```

若服务端主机密钥不存在，在 Linux 上按现有 OpenSSH 的初始化方式生成，例如可用时执行 `ssh-keygen -A`；已有主机密钥不重新生成。保存串口显示的主机指纹，后续首次 SSH 信任需与它核对。

### 5.3 检查运行依赖

切换前在 Linux Shell 检查只读 StarryOS 将要使用的程序和文件。这套路径对应本车 OpenSSH/Python rootfs，不能与上游最小 Dropbear rootfs 的密码和传输命令混用。

```sh
command -v python3
command -v sshd
ls -l /lib/ld-musl-riscv64.so.1 /usr/sbin/ip
ls -l /root/.ssh/authorized_keys /etc/ssh/ssh_host_ed25519_key
ls -l /mnt/data/aka00/starry_wifi.py
python3 -V
```

缺少依赖时先按该 rootfs 的包管理方式安装并验证，或按上游[登录与配网路线](getting-started.md)使用匹配的 `wifi_switch` 和 Dropbear。当前 OpenSSH 流程默认端口 2222、仅公钥认证；它没有通用默认密码。不要把 Linux 下运行 `insmod` 的脚本用于 StarryOS 原生 TPU 驱动。

## 6. U-Boot 启动 StarryOS

先打开串口，再让主板重新上电，在 U-Boot 倒计时内按键进入命令行。本车默认 `boot.sd` 启动的是厂商 Linux；仅在桌面下拉框选择 StarryOS 不会改变已经运行的系统。

### 6.1 手工装载

在 U-Boot 输入。先用 `mmc info` 和目录列表确认设备与文件，示例 `mmc 0:1` 是本车第一分区。地址 `0x82200000` 存放 FIT，`0x83000000` 存放外部 DTB，FIT 中的内核运行地址为 `0x80200000`。

```text
mmc dev 0
mmc info
fatls mmc 0:1 /
fatload mmc 0:1 0x82200000 starryos.uimg
iminfo 0x82200000
fatload mmc 0:1 0x83000000 aka-00-sg2002.dtb
fdt addr 0x83000000
fdt print /chosen
```

若第 4 节将两份文件存入 ext4 的 `/mnt/data/aka00-boot/`，将两个 `fatload` 分别替换为 `ext4load mmc 0:2 0x82200000 /mnt/data/aka00-boot/starryos.uimg` 和对应 DTB 命令。路径相对分区根目录，不是 Ubuntu 读卡器的挂载点。

### 6.2 引导与身份检查

普通构建按其匹配的 DTB 和根文件系统启动，先核对 `/chosen` 中的根分区及启动参数。沿用已验证的板级引导参数，不把现场专用诊断参数套到任意新镜像。若该基线依赖 FDT 随机种子，为每次启动提供新的 32 字节种子，不能复用固定示例。Windows PowerShell 可生成将要在 U-Boot 输入的命令，操作时不把随机种子写入公开启动日志。

```powershell
$SeedBytes = New-Object byte[] 32
$SeedGenerator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$SeedGenerator.GetBytes($SeedBytes)
$SeedGenerator.Dispose()
$SeedHex = ($SeedBytes | ForEach-Object { $_.ToString('x2') }) -join ' '
"fdt set /chosen rng-seed [$SeedHex]"
```

回到 U-Boot，先执行 `fdt resize 0x1000`，再输入刚生成的完整 `fdt set` 命令。扩展和属性修改只发生在 RAM 中已加载的 DTB，不修改 SD 卡原文件。之后执行引导，应进入真正可执行命令的 Shell。

```text
bootm 0x82200000 - 0x83000000
```

板端 Shell 中查询真实系统与挂载。StarryOS 的 Linux 兼容 `uname` 可以返回 `Linux 10.0.0`；本车实际识别标记是 `osrelease` 的 `6.6.0-starry`。提示符不同不代表失败，菜单文字也不作为系统证据。

```sh
cat /proc/sys/kernel/osrelease
cat /proc/cmdline
cat /proc/mounts
ls -l /dev/cvi-usb-camera0 /dev/cvi-tpu0 /dev/ttyS1 /dev/ttyS2 /dev/pinmux
```

只看到内核日志而没有可执行的 Shell 不算通过。启动后 rootfs 为只读时，所有日志、图像和临时 SSH 配置写到 `/tmp`；它必须实际挂载为可写 tmpfs。部署到只读根的程序和模型须在切换前准备好。

### 6.3 只读诊断基线

本车为了保留原卡曾使用专门验收过的只读镜像，根分区实际为 `ext4 ro`。AKA Studio 的 `BootWorker` 对这份 FIT 的大小、内核摘要和路径有固定约束，任意重新构建的 FIT 不能直接通过它的自动启动检查。

| 项目 | 本车诊断基线 |
| --- | --- |
| FIT 路径 | `/mnt/data/aka00-starry-baseline-20261209/starryos.uimg` |
| FIT 大小 | 9,759,848 字节 |
| FIT 整文件 SHA-256 | `146f05a639e59c3cc00c0a556cd6a6403a26eb894f72b71b49386211c019a64d` |
| 内核载荷 SHA-256 | `6e12f2496fb0f5ff0d9841d6310d78204507dda66a0ab8bdf8fface4afcebb7b` |
| DTB 大小 | 22,623 字节 |
| DTB SHA-256 | `fc3a2a6c6ec447c727aaaaa82286fa8170ea560ed603c9c54f1c272588c79a04` |

这些摘要用于识别旧的实测环境，不是公开下载地址，也不是新构建的预期摘要。手头没有该镜像时走前两小节手工启动；不要改小校验条件让未知镜像“通过”。诊断镜像的 RAM 启动参数、每次新生成的 FDT 随机种子及只读检查方法见[既有部署记录](https://github.com/Rose-ZG/tgoskits/blob/721b526aa424968f8ddde78a373f06b4df084db1/workspace/aka00-board-lab/starryos-deployment.md)；普通构建是否支持这些参数，应以对应内核实现为准。本文不修改永久 U-Boot 环境，不执行 `saveenv`。

## 7. StarryOS 联网与登录

本车 StarryOS 使用原生 Wi-Fi 驱动。能在文件系统找到 `wpa_cli` 不等于已有 wpa_supplicant 控制服务；本次实测控制套接字不存在，直接调用会失败。`starry_wifi.py` 用 WEXT 接口提交 ROSE 的 WPA2 配置，由 StarryOS 启动 DHCP。

### 7.1 恢复 ROSE

在 StarryOS 串口 Shell 执行。只读 rootfs 中已有热点条目时，脚本不需要再次输入密码；打印接受标记后仍要等待 DHCP 并验证地址。使用 `ip` 的绝对路径，避免 Python 子进程 PATH 缺少 sbin 的情况。

```sh
python3 /mnt/data/aka00/starry_wifi.py
/usr/sbin/ip -4 addr show dev wlan0
```

预期脚本输出 `SAVED_ROSE_WEXT_ACCEPTED`，随后 wlan0 出现 ROSE 分配的 IPv4。若暂无地址，隔数秒再次查询；若保留旧网段地址，不能据此认定已联网。日志中的 WPA2 keys installed 只证明认证完成，不证明 DHCP 或 SSH 成功。StarryOS 已启用原生 DHCP 时不再清空地址并并行启动 `udhcpc`。

### 7.2 启动临时 SSH

在 Windows PowerShell 用 `ipconfig` 查询 **WLAN** 的当前 IPv4，忽略 VMware 和其他网卡。接着在板端 StarryOS 串口 Shell 填入实测的两端地址，建立本轮临时配置。`AllowUsers` 将登录限制到这台电脑，地址变化后必须重新生成配置。

```sh
BOARD_IP=172.20.10.2
WIN_IP=172.20.10.3
umask 077
SSH_DIR=$(mktemp -d /tmp/aka00-ssh.XXXXXXXX) || exit 1
cat > "$SSH_DIR/sshd_config" <<EOF
Port 2222
AddressFamily inet
ListenAddress $BOARD_IP
PidFile $SSH_DIR/sshd.pid
HostKey /etc/ssh/ssh_host_ed25519_key
AuthorizedKeysFile /root/.ssh/authorized_keys
PermitRootLogin prohibit-password
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
StrictModes yes
DisableForwarding yes
PermitUserRC no
UseDNS no
AllowUsers root@$WIN_IP
Subsystem sftp internal-sftp
EOF
/sbin/sshd -t -f "$SSH_DIR/sshd_config" &&
  /sbin/sshd -f "$SSH_DIR/sshd_config" -E "$SSH_DIR/sshd.log"
printf 'SSH config: %s\n' "$SSH_DIR/sshd_config"
netstat -lnt
```

`sshd -t` 应退出成功，端口列表应包含板端地址的 2222。若同一地址已有本轮服务监听，复用它，先读其配置和日志，不重复启动。记录临时目录，断电后它会消失；不把日志里“sshd 进程存在”直接当认证通过。

### 7.3 Windows 验证

第一次先使用系统 OpenSSH 登录，核对串口记录的主机指纹后才确认信任。下面用固定的逻辑别名 `aka00-sg2002` 保存本车身份，后续 DHCP 地址变化仍复用同一主机密钥。已有可信记录使用了其他别名时，保持原别名不变。

```powershell
$BoardIp = '172.20.10.2'
$ConfigDir = Join-Path $env:USERPROFILE '.aka-studio'
Test-NetConnection $BoardIp -Port 2222
ssh -p 2222 -i "$ConfigDir\id_ed25519" -o IdentitiesOnly=yes `
  -o HostKeyAlias=aka00-sg2002 -o "UserKnownHostsFile=$ConfigDir\known_hosts" `
  root@$BoardIp
```

手工登录并确认身份后，Windows 再执行严格、无交互测试。它成功才说明桌面程序所需的公钥认证和主机校验均可用；TCP 成功但这一步失败，优先检查密钥、别名和登录限制。

```powershell
ssh -p 2222 -i "$ConfigDir\id_ed25519" -o IdentitiesOnly=yes `
  -o BatchMode=yes -o StrictHostKeyChecking=yes -o HostKeyAlias=aka00-sg2002 `
  -o "UserKnownHostsFile=$ConfigDir\known_hosts" root@$BoardIp `
  'cat /proc/sys/kernel/osrelease; echo SSH_OK'
```

成功时出现含 `starry` 的版本和 `SSH_OK`。SSH 通常允许多个会话，不是一个窗口连上就占住整个端口；但相机和控制串口不能交由多个程序同时操作。已知主机密钥不匹配时先通过串口核对，不关闭严格校验或直接删除记录掩盖原因。

## 8. 视觉链路验收

先证明程序在 StarryOS 中确实能捕获新帧并完成真实 TPU 推理，再让检测结果控制电机。下列操作均在板端 StarryOS Shell，写入 `/tmp`，不依赖根分区可写。

### 8.1 固定图片推理

进入部署目录并设置动态库路径。直接执行 validator，绕过为其他根目录编写的 `run.sh`，也避免它在 StarryOS 下尝试加载 Linux `.ko` 模块。

```sh
cd /mnt/data/aka00 || exit 1
export LD_LIBRARY_PATH="$PWD/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
./akars-tennis-validator model/yolov8n_tennis_v2.cvimodel \
  validation/images.txt validation/expected.txt \
  --classes 1 --conf 0.5 --iou 0.5
```

预期出现 `AKARS_TENNIS_VALIDATE_PASS images=3`。它只证明固定图片、模型和运行库配套，不证明摄像头或机械臂通过。初始化 TPU 失败时查 `/dev/cvi-tpu0`、库版本与加载器；不把 `/dev/cvi-tpu` 缺失误认为 `/dev/cvi-tpu0` 缺失。

### 8.2 连续实拍

将一个网球放入画面，先记录 6 帧。`capture --warmup 5` 会先丢弃预热帧再保存一张 JPEG；循环 6 次是容易复现的功能检查，不用于测量持续采集 FPS。每次使用新的输出目录，避免误读上轮图片。

```sh
RUN=$(mktemp -d /tmp/aka00-vision.XXXXXXXX) || exit 1
i=1
while [ "$i" -le 6 ]; do
  ./akars capture --camera /dev/cvi-usb-camera0 --warmup 5 \
    --out "$RUN/frame-$i.jpg" || break
  i=$((i + 1))
done
ls -l "$RUN"
```

应得到 6 个非空 JPEG。摄像头与球位置相对改变时，图像内容应相应变化。只有一张图、文件大小为零、USB 断开后还持续显示相同内容，都不能判为连续视频通过。

### 8.3 实拍网球检测

使用刚拍到的图片运行 `detect`，把运行库自检和真实场景识别衔接起来。`--classes 1` 是该网球模型的类别数，不适用于任意 YOLO 模型。

```sh
./akars detect model/yolov8n_tennis_v2.cvimodel "$RUN/frame-6.jpg" \
  --out "$RUN/detect.jpg" --classes 1 --conf 0.5 --iou 0.5
```

通过 SSH 的 SFTP/scp 下载 `detect.jpg` 检查框是否落在球上；本节使用 OpenSSH `internal-sftp`，因此可用 scp。只有 Dropbear 且没有 SFTP 时改用 Bash 的二进制 SSH 管道，Windows PowerShell 5 不用文本管道传 JPEG 或 ELF。没有检测到球时先查光照、对焦、视角和模型，不直接降阈值放行。

## 9. 执行机构验收

视觉正常后分别检查底盘和机械臂。节点存在、命令被写入、控制器有回复和关节真实到位是不同证据。运行完整自主入口会在循环前调用 `arm.grab_pos()`，不能把它当作纯相机试验命令。

### 9.1 配置引脚

在 StarryOS Shell 中按本车接线写入原生 pinmux 接口。设置在当前启动周期生效，重启后重新执行；AKA Studio 代理会在首次使用对应控制通路时设置，本节是不用桌面时的手工方式。

```sh
printf '0x64 6\n0x68 6\n' > /dev/pinmux
printf '0x70 2\n0x74 2\n' > /dev/pinmux
ls -l /dev/ttyS1 /dev/ttyS2
```

若没有 `/dev/pinmux`，检查内核、设备树与所用驱动接口，不在 StarryOS 中尝试任意物理地址写入。接线不同时更换命令前先核对原理图。

### 9.2 底盘方向

先用第 11 节 AKA Studio 在总览页启用底盘，低速短按 W、S、A、D，观察前后和转向；松键应停车，取消勾选后不能继续响应。串口初始化、配置和速度 ACK 由代理检查，实车方向仍须观察确认。

使用纯上游 `akars` 时没有独立 `test-motor` 子命令，不能照抄 RK3588 的测试命令。可使用匹配版本的 `akars serve --motor /dev/ttyS1 --arm /dev/ttyS2` 做其内置遥控，但须先阅读该版本的启动行为；它不是本文已实测的 Windows 调试界面。验收结束退出控制程序，再启动自主程序。

### 9.3 关节位置与单步

使用 AKA Studio 的机械臂查询功能读出 ID 0、1、2 的当前位置，记录下来。开启机械臂按键后，I/K 控制 ID 0、O/L 控制 ID 1、U/J 控制 ID 2；初始单步 40 脉宽单位，每次按下一步。`arm_jog()` 先读取当前位置再发送目标，但显示“已发送”不是到位证明，动作结束后必须再次读取。

| 关节 | 记录内容 | 建议本轮判据 |
| --- | --- | --- |
| ID 0 | 初始位置、目标、等待时间、最终回读、实际运动方向 | 按装配确定的正反方向运动并能回位 |
| ID 1 | 同上 | 能伸展、抬起并回位 |
| ID 2 | 同上，并记录夹爪开合及球体夹持 | 能张开、夹住球、保持并释放 |

本车单步诊断曾用目标变化 40、耗时 `T2000`、等待 2.4 秒、容差 20 脉宽单位；这只是记录方法，不是所有舵机的精度规格。判断需同时有可见位移和位置变化，抖动几单位不算到位。`PRAD` 返回位置、`PMOD` 返回模式、`PRTV` 返回状态，但本车固件的温度/电压字段单位尚未核准，保留原始回复，不直接断定过热或修改保护阈值。

### 9.4 抓取姿态标定

逐个关节通过后再标定待机、下探、闭爪和抬起。固定提交 `akars/src/arm.rs` 的 `angle_to_pulse()` 按 `500 + angle / 270 × 2000` 换算，`Arm::grab()` 使用固定姿态；装配零点不同不能直接照搬。下表用于审阅源码与核对动作，不是让三关节未经标定同时跳到这些位置。

| 阶段 | ID 0 角度 / 约脉宽 | ID 1 角度 / 约脉宽 | ID 2 角度 / 约脉宽 |
| --- | --- | --- | --- |
| 待机 | 150° / 1611 | 100° / 1241 | 打开 110° / 1315 |
| 下探 | 225° / 2167 | 60° / 944 | 打开 110° / 1315 |
| 闭爪 | 保持下探 | 保持下探 | 50° / 870 |
| 抬起 | 150° / 1611 | 100° / 1241 | 保持闭爪 |

标定后把改动保存到自己的 akars 分支，重新构建、记录提交与摘要。当前 `Arm::grab()` 以固定等待时间推进，不检查每个关节实际到位；如需自动判定“夹取成功”，还需增加位置/夹持反馈和失败处理，不能仅改文档宣布该能力存在。

## 10. 追球与捡球联调

全部单项通过后，才启动不带子命令的 `akars`。自主程序直接打开相机和两路 UART；先在 AKA Studio 停流、停用动作并断开代理，退出其他相机或串口程序。SSH Shell 可以保留作日志观察。

### 10.1 理解决策条件

固定提交中的 `handle_detections()` 按检测框面积和横向位置判断靠近程度。它选择面积最大的目标；模型只检测网球时通常可用，多目标场景仍需现场验证目标选择。以下参数来自 `akars/src/robot.rs`，修改后需要重新编译。

| 参数 | 基线值 | 对用户可见的影响 |
| --- | --- | --- |
| `GRAB_AREA` | 0.40 | 检测框面积达到画面面积 40% 后进入抓取确认 |
| `GRAB_AREA_MAX` | 0.55 | 过近时先执行短时后退 |
| `GRAB_CENTER_OFFSET` | -100 像素 | 抓取目标位于图像中线左侧，补偿夹爪与相机偏置 |
| `CENTER_MARGIN` | 640 宽下 35 像素 | 对准容差随图像宽度缩放 |
| `GRAB_CONFIRM_THRESHOLD` | 5 次连续确认 | 稳定对准后才进入机械臂序列 |
| `CHASE_SPEED / TURN_SPEED` | 7 / 4 | 应用层速度，经 `Motor` 映射成 PWM，不是桌面百分比 |

以 640×480 为例，基线目标横坐标是 `320 - 100 = 220`，不是 320；面积是 `框宽 × 框高 / 307200`，不是距离米数。相机安装、视角和夹爪偏移变化后必须重新标定。球不在画面时此自主程序会转向搜索；现场改版“无目标就停车”的追球模式不是同一种行为。

### 10.2 一次有界试运行

把球放在可见范围，记录起点。第一次使用 `--frames 30` 限制视觉循环次数，至少保留 6 帧有效观察；30 是测试预算，不保证一定来得及捡起球，机械臂的阻塞等待也不按图像帧计算。下面在板端 StarryOS Shell 执行，日志写入新的 tmpfs 目录。

```sh
cd /mnt/data/aka00 || exit 1
export LD_LIBRARY_PATH="$PWD/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
RUN=$(mktemp -d /tmp/aka00-hunt.XXXXXXXX) || exit 1
./akars model/yolov8n_tennis_v2.cvimodel \
  --camera /dev/cvi-usb-camera0 --motor /dev/ttyS1 --arm /dev/ttyS2 \
  --classes 1 --conf 0.5 --iou 0.5 --frames 30 \
  > "$RUN/hunt.log" 2>&1 &
HUNT_PID=$!
printf '%s\n' "$HUNT_PID" > "$RUN/hunt.pid"
printf 'RUN=%s PID=%s\n' "$RUN" "$HUNT_PID"
wait "$HUNT_PID"
RESULT=$?
printf 'akars exit=%s\n' "$RESULT"
```

在另一个 SSH Shell 用 `tail -f /tmp/本轮目录/hunt.log` 查看日志。`[detect]` 应给出面积、横坐标、置信度和是否对准，`[time]` 与 `[FPS]` 用于定位性能。保存程序退出码和实际动作；日志出现 `centered=true` 或退出码 0 均不是捡球成功标记。

若需提前退出，在另一个板端 Shell 对记录的 PID 执行 `kill -INT 具体PID`，等待程序的停止路径完成并现场确认停车。不要对所有 Python/SSH/akars 进程批量终止；SIGINT 在阻塞式机械臂动作中可能不能立即生效。

### 10.3 完整一轮的观察

本基线没有“物理抓球成功”的机器可读标记，需要把阶段日志与录像对应。控制流程通过视觉反馈完成接近，抓取本身仍是按姿态与时间执行，不能称为带夹持传感器的全反馈控制。

```mermaid
flowchart LR
  A[新图像和检测] --> B{目标可见且对准}
  B -->|未对准| C[转向后重新观察]
  C --> A
  B -->|距离尚远| D[前进后重新观察]
  D --> A
  B -->|达到抓取面积| E[停车并连续确认]
  E --> F[下探与闭爪]
  F --> G[抬起]
  G --> H[现场确认球离开地面]
```

源码在 `arm.grab()` 后等待约 2 秒、执行 `arm.release()`，随后回到待机并继续追球。要保存“夹住并抬起”的证据，需观察释放前的阶段；若任务要求一直持球或送入桶，应先改进对应状态机，不能把已有释放动作解释成投桶成功。

### 10.4 三轮验收与归档

第一轮确认中间目标，随后分别从球在左侧、右侧的起始条件重复。每轮都在 StarryOS 中完成，至少保留 6 帧有效观测，并明确记录人工干预。完成自动靠近后手动按机械臂键，不计自主全链路通过。

| 轮次 | 系统标识 | 有效帧数 | 自主对准靠近 | 停车 | 夹住并抬起 | 人工干预 | 结果 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 中间球 | 待填写 | 待填写 | 待填写 | 待填写 | 待填写 | 待填写 | 未执行 |
| 左侧球 | 待填写 | 待填写 | 待填写 | 待填写 | 待填写 | 待填写 | 未执行 |
| 右侧球 | 待填写 | 待填写 | 待填写 | 待填写 | 待填写 | 待填写 | 未执行 |

归档内容包括串口启动日志、osrelease、两端 IP、镜像/应用/模型/库摘要、引脚与设备映射、关节标定值、各轮日志、图像与录像。先取回 `/tmp` 数据再断电。报告只保留公钥指纹或脱敏参数，不上传私钥、热点密码或整卡个人数据。

## 11. Windows 交互平台

[AKA Studio](https://github.com/Rose-ZG/AKA-Studio)是可选的 Windows 调试入口，方便同时看图、WASD 移动和逐关节单步。纯命令行部署不依赖它；平台的“已连接”和“已发送”也不替代整车验收。

### 11.1 连接配置

从 [Release](https://github.com/Rose-ZG/AKA-Studio/releases/tag/desktop) 下载 `AKAStudio.exe` 和 `SHA256SUMS.txt`，用 `Get-FileHash -Algorithm SHA256` 核对。配置保存修复对应源码提交 `4e53c3ca5f4f872b3ad74e500424ecbadb181952`；更早 EXE 可能只保存主机和端口。

| 字段 | 新环境示例 | 说明 |
| --- | --- | --- |
| 主机地址 | `172.20.10.2` | 以串口 DHCP 查询为准 |
| SSH 端口 | `2222` | 本文 StarryOS 临时 OpenSSH；厂商 Linux 通常为 22 |
| 用户名 | `root` | 与 authorized_keys 和 sshd 策略一致 |
| 私钥路径 | `C:\Users\你的用户名\.aka-studio\id_ed25519` | 必须是真实存在的私钥 |
| 板端应用目录 | `/mnt/data/aka00` | 模型、akars 和 lib 所在目录 |
| known_hosts | `C:\Users\你的用户名\.aka-studio\known_hosts` | 与第 7 节系统 SSH 测试使用同一文件 |
| 主机密钥别名 | `aka00-sg2002` | 与首次信任记录使用同一别名 |

若沿用本车既有工作区，私钥为 `D:\QClab_AKA0\.aka00-hotspot-key`，known_hosts 为 `D:\QClab_AKA0\aka00-usb-known_hosts`，别名是 `192.168.77.1`，应用目录是 `/mnt/data/aka00-chase.HoanKf`。这些是旧环境示例，其他用户不需要创建同名盘符或目录，也不能把已存在的可信记录换成空别名。

### 11.2 使用与重开检查

填入同一套已通过系统 SSH 的参数后点击连接。新版每次字段变化后保存、退出时再次写入 Windows 当前用户配置，不要求板端在线。关闭并重新打开 EXE，确认七个字段都恢复，再开始设备操作；软件不保存登录密码，也不把私钥内容复制进配置。

先在总览页打开原图，确认连续新画面，再启用识别。WASD 可在同页联动前进和转向，松开停车，勾选状态保持；机械臂用 I/K、O/L、U/J 单步。执行自主 `akars` 前停止视频和人工控制并断开代理，避免抢占设备。键盘操作没有执行就绪弹窗，不代表它会自动判断夹爪已标定。

### 11.3 启动选择器限制

选择 StarryOS 后，启动监听器等待新的 U-Boot 日志，需要先监听再手动断电、上电；不能在主板始终通电时等它重新出现。串口 COM 号按当前设备确认，同一时间只由一个工具打开。

当前自动启动器仍对应第 6.3 节的固定只读诊断基线和 ROSE 配置。使用自行构建的镜像时先走手动 U-Boot 流程，按新的镜像与设备树完成实测后再维护 `BootWorker` 基线。菜单改变不代表当前内核改变；最终按 `/proc/sys/kernel/osrelease` 判定。

## 12. 故障定位与当前缺口

出问题时退回最近一个已通过的层次，保留原始输出。部署指南不能替代现场硬件验证：尤其是关节位置查询正常但实际不动时，重复启动整车不会帮助区分供电、机械装配与舵机状态问题。

### 12.1 常见问题

优先检查现象对应的最小证据，不同时重刷内核、SD 卡和 ESP32。一次只改一个变量，并记录改前、改后版本。

| 现象 | 最先检查 | 处理方向 |
| --- | --- | --- |
| 自动进入厂商 Linux | 是否截停 U-Boot，实际 osrelease | 按第 6 节手工引导，保留 boot.sd |
| Python 报找不到 `ip` | `/usr/sbin/ip` 是否存在 | 子进程使用绝对路径；不要只依据 Shell 的 command 查找结果 |
| WPA2 已关联但 SSH 超时 | DHCP 地址、ROSE、监听地址/端口 | 第 7 节查两端 IPv4 和 `netstat -lnt` |
| 换网络后 TCP 或认证失败 | `ListenAddress` 和 `AllowUsers` 仍是旧 IP | 经串口生成新配置；当前默认网络以 ROSE 为准 |
| `wpa_cli` 没有控制套接字 | StarryOS 是否使用原生 WEXT | 使用匹配脚本，不在 StarryOS 硬套 Linux 的 add_network |
| `Host key verification failed` | known_hosts 文件、HostKeyAlias、串口指纹 | 使用同一可信别名，核对后更新记录 |
| `Identity file ... not accessible` | Windows 私钥文件实际路径 | 修正路径，不能把 `.pub` 填为私钥 |
| `Permission denied (publickey)` | 公钥、用户、文件权限、电脑 IP 限制 | 先让无交互系统 SSH 测试通过 |
| 文件存在却执行 `not found` | ELF 架构、PT_INTERP 加载器 | 对照第 3.4 节重新链接，不盲目改 `/lib` |
| TPU 或模型初始化失败 | SDK 库、加载器、模型格式、`AKARS_LINK_SG2002` | 先通过固定图片 validator |
| 相机节点存在却取不到帧 | 主控 USB Host、UVC/MJPEG、是否被占用 | 退出另一个采集进程，重新插紧相机并单独 capture |
| 有框但追球方向反了 | 电机左右映射、接线、图像方向 | 重新验收手动方向，不能只改中心阈值掩盖 |
| 能前进但一直不触发抓取 | 面积、`cx`、夹爪偏置、连续确认计数 | 对照实际源码阈值标定，相机中线不是必然抓取点 |
| 舵机回包但不动 | 供电、关节装配、实际位置变化、固件状态 | 停在第 9 节，记录原始回复，不改保护阈值碰运气 |
| 页面显示已发送但没捡到球 | 关节回读与球体是否离地 | 单项不通过就不记整车通过 |
| SD 根目录异常或 I/O 错误 | 原始备份、分区/特性、前次写入与同步 | 停止继续写入，离线检查；不把所有错误归因于断电 |

视频性能也要区分采集、推理和窗口绘制。本车历史 StarryOS 测量约为原图传输 9.93 FPS、开异步识别 6.01 FPS，Qt 窗口绘制约 3.4–5.8 FPS；这是特定镜像和网络下的记录，不是所有部署的性能保证，设置目标 20 FPS 不等于达到 20 FPS。

### 12.2 本版验收状态

截至本版整理时，实测结论只能覆盖各自的日期和系统；Linux 上的完整动作不能替代 StarryOS 上的验收。接下来补齐机械臂问题和整车试验后，应更新本表并附脱敏证据，再把文档描述升级为已完成。

| 项目 | 已有证据 | 当前结论 |
| --- | --- | --- |
| StarryOS 启动与真实身份 | U-Boot 引导、交互 Shell、`6.6.0-starry` | 已验证 |
| ROSE 与公钥 SSH | Windows 严格主机校验、SSH 2222 | 已验证 |
| 相机与 TPU | 连续帧、检测框、独立推理与帧率记录 | 已验证 |
| 底盘短时动作 | StarryOS 控制与用户方向确认 | 已验证局部动作，非整车捡球 |
| 舵机链路 | 三个 ID 能读取位置与状态 | 通信已验证；动作到位未全部通过 |
| StarryOS 自动追球并夹取抬起 | 缺少成功的完整试验记录 | 待现场验收 |
| 找桶与投放 | SG2002 固定提交没有相应状态机 | 本文不宣称支持 |

本次指南只整理操作与验收方法，小车已离线，未补做任何实机动作，也未生成“成功录像”或新测量值。发布前还应由另一位使用者按文档从构建、制卡、联网到整车三轮验收独立复现，把依赖缺口和不一致命令反馈到本指南。
