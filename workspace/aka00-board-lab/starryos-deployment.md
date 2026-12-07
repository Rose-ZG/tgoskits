# AKA-00 网球机器人 StarryOS 部署与串口验收

本文面向 AKA-00 的 SG2002 RISC-V 车板。用 FT32 串口依次验证厂商 Linux、U-Boot、StarryOS Shell 和摄像头连续取样。厂家底包和 StarryOS 可以共用一张兼容的卡，也可以分别使用原厂卡和试验卡。拿到新板或未知 SD 镜像时，优先保留原卡，用备用卡复现。 [TGOSKits 网球机器人上手指南](../../docs/docs/runtime/proj4/getting-started.md)

## 1. 认识小车硬件

以下七张照片来自这台小车。装拆前关断车载供电，固定车身并支撑机械臂。本文的部署验收全程保持底盘驱动和机械臂断能。

### 1.1 主控、SD 卡与无线模块

现场有时称这块板为「SG8008 主板」。TGOSKits 的构建预设、设备树和已观察到的 LicheeRV Nano 启动链使用 SG2002 命名。取卡时找到带 USER、RESET 按钮的主控 Type-C 接口，**本车 4 GB microSD 卡插槽在该接口下方**。断电后再插拔，避免把车上其他 Type-C 接口当成主控口。

![主控板、Type-C 与 M8800DS1-A 模块](images/mainboard.jpg)

M8800DS1-A 是无线模块标识。现板 StarryOS 驱动日志识别到 Aic8800D80。红色 Airgain N2425D 是经同轴线连接的天线，附近可辨认 RX0、TX0、GND 丝印。核对调试针脚时以实板标注和实际线束为准。

![Airgain N2425D 天线及串口丝印](images/wifi-antenna.jpg)

### 1.2 供电与底盘

车载电源经降压模块和分线端子送往各部分。照片中带线圈和蓝色端子的板是 XL4015 降压模块。另一张图可见电源分线端子及附近的接口板，接口用途以实际线束及丝印核对。部署期间使用已确认的主控供电方式，不旋动降压板电位器。

![XL4015 降压模块](images/buck-converter.jpg)

底盘由 ESP32-C3 控制器和 DRV8833 驱动模块控制左右侧电机，轮组负责移动和转向。ESP32 的串口与主控调试口分开，接错将看不到 U-Boot 启动信息。

![ESP32-C3 和 DRV8833 底盘控制组件](images/chassis-driver.jpg)

电源分线端子与轮组的位置可用于区分底盘供电和信号接头。现场断能状态应按实际供电路径确认。

![车载供电分线端子、接口板与轮组](images/power-distribution.jpg)

### 1.3 机械臂与摄像头

机械臂由舵机、关节和末端夹爪组成，负责夹取网球。图中一颗舵机标签可见 ZP15D，实际装机型号按各舵机铭牌核对。主控调试口为 ttyS0，akars 上游默认底盘为 /dev/ttyS3、机械臂为 /dev/ttyS2，实际接线可能不同。

![机械臂舵机、关节和夹爪](images/arm.jpg)

前置 USB UVC 摄像头负责取得画面。StarryOS 现场设备节点为 /dev/cvi-usb-camera0，板载 TPU 节点为 /dev/cvi-tpu0。验收时可以移动镜头前的网球，保持机器人静止。

![前置摄像头外壳与镜头开孔](images/camera.jpg)

## 2. 准备 4 GB 系统卡

### 2.1 分区与文件用途

厂商 v0.5 历史备份的 MBR 有两个分区。按 512 字节扇区计算，第一分区约 16 MiB，第二分区约 1600 MiB，镜像写入后的剩余空间由实际分区表决定。板端 U-Boot 此前把这张标称 4 GB 卡显示为约 3.8 GiB。下表中的大小来自备份，现卡以实际读取结果为准。

| 位置 | 内容 | 启动中的作用 |
| --- | --- | --- |
| MBR 与镜像中的板级引导布局 | 分区索引和整卡镜像保留的引导数据 | 使固件和 U-Boot 找到启动分区，制作卡时按 raw 镜像整体写入 |
| 第 1 分区，FAT，U-Boot 中的 mmc 0:1 | fip.bin、厂商内核 boot.sd、可选 uEnv.txt、StarryOS 的 starryos.uimg 与 aka-00-sg2002.dtb | fip.bin 属于板级启动链，型号须与原板匹配。boot.sd 供厂商默认启动。uEnv.txt 可由厂商脚本导入。FIT 装载 StarryOS 内核，DTB 描述 CPU、内存、UART、SDIO 和外设 |
| 第 2 分区，ext4，板端 /dev/mmcblk0p2 | 根文件系统，包含 /bin、/lib、/etc、/usr 及已部署的用户程序、运行库和模型 | StarryOS 启动后从这里获取 Shell、程序解释器与运行环境。程序、模型及运行库的实际路径按镜像目录核对 |
| 运行时 /tmp | 采集结果、临时工具与日志 | tmpfs 位于内存，断电或重启即清空 |

Windows 可能只显示 FAT 卷。系统提示格式化其他分区时选择取消。日常换内核只从主机写 FAT；ext4 的用户态文件优先由板端写入，先验收只读启动时可暂存到 /tmp。

### 2.2 整卡备份和底包恢复

已有可用卡时可从 2.3 节开始。需要制作试验卡时，从已核对板型的原卡备份、厂商镜像或 [AKA-00 Releases](https://github.com/chenlongos/AKA-00/releases) 取得整卡镜像。若用 .img.xz，先解压成 .img，再对照发布方的 .img.md5 校验解压结果。备份和烧录在主控断电、取出卡后进行。4 GB 卡实际容量有差异，目标卡字节数必须不小于 raw 镜像。

Linux 下先对比插卡前后的 lsblk，确认读卡器对应的整盘。以下 /dev/sdX 是占位符，需替换为确认过的整盘，写入会覆盖目标卡。先卸载该卡所有已挂载分区。备份文件放在电脑磁盘，且应为新文件。

~~~sh
lsblk -b -o NAME,SIZE,MODEL,TRAN,FSTYPE,MOUNTPOINTS
sudo blockdev --getsize64 /dev/sdX
sudo dd if=/dev/sdX of=aka00-original.img bs=4M status=progress conv=fsync
sha256sum aka00-original.img
# 仅在确认目标为备用卡并完成原卡备份后执行
sudo dd if=/path/to/verified-aka00.img of=/dev/sdX bs=4M status=progress conv=fsync
sync
~~~

Windows 可使用支持整盘读取和写入的镜像工具完成同一流程，操作前核对设备容量和读卡器，完成后重新插入看分区表和 FAT 文件。保留原板对应的 fip.bin。厂商 Linux 对照需要有 boot.sd 及与其匹配的 rootfs。只有厂商底包且用户态依赖不齐时，应选项目对应的预配置 rootfs，或在 StarryOS 运行后按项目指南部署用户态依赖。

### 2.3 构建并复制 StarryOS

从 TGOSKits 根目录构建，记录提交号。按上游指南准备 Rust 工具链、mkimage 和 RISC-V 交叉工具链。aka-00-sg2002 配方用于车板，设备树从运行配置的 dtb_file 对应位置获取。已有团队验收镜像也可直接使用，先核对其版本、板型和摘要。

~~~sh
git rev-parse HEAD
cargo starry build --preset aka-00-sg2002
mkimage -l target/riscv64gc-unknown-none-elf/release/starryos.uimg
sha256sum target/riscv64gc-unknown-none-elf/release/starryos.uimg \
  os/StarryOS/configs/board/aka-00-sg2002.dtb
~~~

FIT 的 Load Address 和 Entry Point 应为 0x80200000。确认 FAT 可用空间，先把原内核和 DTB 备份到电脑，再复制新文件至 FAT 根目录。Linux 挂载 FAT 后可用以下命令，Windows 可复制到对应盘符并用 Get-FileHash 核对。保留厂商的 boot.sd 与 fip.bin。最后同步、卸载并安全弹出读卡器。

~~~sh
FAT=/path/to/mounted-fat
df -h "$FAT"
cp target/riscv64gc-unknown-none-elf/release/starryos.uimg \
   os/StarryOS/configs/board/aka-00-sg2002.dtb "$FAT/"
sha256sum "$FAT/starryos.uimg" "$FAT/aka-00-sg2002.dtb"
sync
sudo umount "$FAT"
~~~

## 3. 通过 FT32 验收启动

### 3.1 接线与终端

FT32 指现场使用的 FTDI USB 转 TTL 串口。断电接线，先核对主控 UART 的逻辑电平及丝印。GND 接 GND，主板 TX0 接转接器 RX，主板 RX0 接转接器 TX，主控使用独立供电时转接器 VCC 留空。Windows 设备管理器确认 COM 号，本车现场曾用 COM11。串口设为 115200 8N1、无流控，关闭 DTR/RTS。开启日志保存后只给主控供电。

### 3.2 检查点一：厂商 Linux

使用保留 boot.sd 的原厂卡或兼容双启动卡，放过 U-Boot 倒计时，不敲键，等待 Linux 启动提示和登录提示。用镜像提供的本地账号登录，执行 uname -a 和 cat /etc/os-release，记录厂商内核与系统信息。看到 OpenSBI 或 U-Boot 日志只表示引导阶段可见。当前现场用过的 StarryOS 卡曾缺少 boot.sd，默认启动失败时用原厂备份卡补做此项。

### 3.3 检查点二：U-Boot

再次仅重启主控。看到 Hit any key to stop autoboot 时立即按一次键，确认提示符为 soph#。输入下面的只读检查命令，确认 SD 卡及预期文件。本文实际提示符为小写 soph#。

~~~text
mmc dev 0
mmc info
fatls mmc 0:1 /
~~~

### 3.4 检查点三：StarryOS Shell

从 FAT 把 FIT 和 DTB 装到独立的 RAM 地址。执行 iminfo 并检查完整性，核对实际读取字节数和镜像摘要。0x82200000 是 FIT 暂存地址，0x80200000 是内核运行地址，0x83000000 是 DTB 暂存地址。

~~~text
load mmc 0:1 0x82200000 starryos.uimg
iminfo 0x82200000
load mmc 0:1 0x83000000 aka-00-sg2002.dtb
~~~

若沿用本文工作区的只读诊断镜像，按 [配网指南的只读启动步骤](network-and-ssh.md#12-starryos-只读启动) 核对该镜像支持测试标记，在 RAM 设置启动参数及新随机种子，再执行下列命令。换用普通构建的镜像时，先确认该构建的 rootfs 参数和只读支持。普通启动验收可以按上游配置启动，挂载模式以实际输出为准。

~~~text
bootm 0x82200000 - 0x83000000
~~~

等待 Starting kernel、StarryOS 日志和 Shell 提示符 #。只读诊断的提示符为 AKA00_RO_SHELL#。在提示符下运行命令并能看到返回内容，才算完成 Shell 交互验收。

~~~sh
uname -m
cat /proc/cmdline
awk '$2=="/" || $2=="/tmp" {print}' /proc/mounts
ls -l /dev/cvi-usb-camera0 /dev/cvi-tpu0
~~~

当前只读基线预期为 riscv64、根分区 ext4 ro、/tmp 为 tmpfs rw。此时可以通过同工作区的配网指南恢复临时 SSH，但本指南的启动和采集结果仍从 FT32 判定。

## 4. 在 Shell 验证滚动采集

### 4.1 准备相机程序

使用已核对源码、目标架构和相机 ABI 的 akars RISC-V musl 产物。构建工具链和标准动态加载器配置见上游指南第 3.2 节。检查 readelf -l 的解释器在板上存在，运行库可从程序目录的 lib/ 或板端既有路径找到。通过已验证的 SSH 或串口文件传输把程序和库放入 /tmp，校验 SHA-256。已有已核对的板端程序也可通过绝对路径调用。

历史源码中的 capture 命令只采一张 JPEG，支持 --camera、--out 和 --warmup。现场运行前应检查所部署版本的帮助、并确认内核相机写入上界与用户态缓冲区匹配。本文用此命令做有限次数的重复取样，在 FT32 上看到逐帧滚动的文字记录。

### 4.2 连续取样与退出

将程序和库放到下面示例路径，或修改 AKARS 及 LD_LIBRARY_PATH。开始时确认没有另一个进程占用摄像头。每轮重新开流并等待自动曝光，计划取五次样本。

~~~sh
AKARS=/tmp/aka-app/akars
export LD_LIBRARY_PATH=/tmp/aka-app/lib
OUT=$(mktemp -d /tmp/aka-camera.XXXXXXXX) || exit 1
printf 'output=%s\n' "$OUT"
i=1
while [ "$i" -le 5 ]; do
    frame="$OUT/frame-$i.jpg"
    timeout 12 "$AKARS" capture --camera /dev/cvi-usb-camera0 --warmup 30 --out "$frame" || break
    test -s "$frame" || break
    printf '[capture] sample=%s bytes=%s\n' "$i" "$(wc -c < "$frame")"
    i=$((i + 1))
    sleep 1
done
test "$i" -eq 6 && printf '[capture] all samples saved\n'
~~~

观察串口中连续出现 capture 记录、递增样本号和非零字节数。串口上滚动的是采样状态；取回 JPEG 实际解码，并在两个样本之间改变镜头前画面以核对图像内容。该检查验证分次采集和串口反馈。连续单次开流的帧率以及 TPU 推理需单独测量。命令无进展时先按 Ctrl+C 一次，内核 ioctl 卡住时 timeout 可能无法中断，停止重复操作并保留日志。

## 5. 故障定位与恢复

从最后一个通过的检查点开始定位。记录 SD 镜像版本、FT32 日志和首条错误，再选相应的恢复方式。

| 现象 | 怎么检查和恢复 |
| --- | --- |
| 无串口输出或乱码 | 在主板上电前打开终端，核对 COM 号、115200 8N1、电平和公共地。只收不发时重点检查转接器 TX 到主板 RX。关闭其他占用串口的程序 |
| 上电停在 soph#，日志说缺少 boot.sd | 检查 FAT 根目录和 SD 卡选择。若目标为厂商 Linux，切换到已备份的厂商卡。若目标为 StarryOS，在 soph# 手动加载 FIT 和 DTB |
| 没截停 U-Boot | 确认按键可传到板端。一次完整启动后再重启，提前打开终端，在倒计时结束前按键 |
| 找不到文件或 iminfo 校验失败 | 用 fatls 确认分区和文件名，比较板端读取字节数与电脑副本。安全弹出后重新写入并复算摘要，必要时切回旧 FIT 和 DTB |
| bootm 崩溃、EPC=0 或设备树报错 | 核对三个地址、FIT load/entry、DTB 板型及 fip.bin 来源。现场曾在 FDT 保留内存告警后进入 Shell，遇到告警仍需保存日志并继续确认实际挂载和设备枚举 |
| 卡住在根文件系统、ext4 I/O 错误 | 通过命令行核对 root=/dev/mmcblk0p2，检查目标分区和块大小、特性位。先备份，再用匹配的整卡镜像或已验收的 rootfs 恢复。完成后重跑厂商与 StarryOS 启动检查 |
| Shell 中没有相机或 TPU 节点 | 查内核启动日志、USB 线和摄像头供电，再核对 aka-00-sg2002 配方和 DTB。只有节点也需实际采集验证 |
| 程序存在却报 not found | 用 readelf -l 核对解释器，用 readelf -d 检查所需动态库。SG2002 的 RISC-V musl 产物和 RK3588 的 ARM64 产物须按平台使用 |
| 有日志但没有可解码图像 | 检查每轮退出状态、文件大小、实际 JPEG 解码和分辨率，再排查 UVC 格式、曝光、相机占用、缓冲区与工具 ABI |

建议随验收保留厂商 Linux 系统身份、soph# 与 FAT 列表、StarryOS 挂载输出、滚动采样日志及一张取回后能解码的 JPEG。本次文档整理复用了既有启动记录、历史备份和源码，新增的连续取样命令待实板复跑。
