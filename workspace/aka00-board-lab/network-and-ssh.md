# AKA-00 临时 Wi-Fi 与 SSH 操作指南

本指南记录 AKA-00（SG2002 / LicheeRV Nano）在 StarryOS 只读诊断模式下加入 iPhone 热点(满足2.4GHz频段即可），并从 Windows 建立 SSH 的流程。板端软件、密钥和服务配置存放在 tmpfs，每次断电后按本文恢复。以下地址和端口来自实际验证，重连时以 DHCP 和 Windows 网卡的实测地址为准。

## 1. 上电与环境检查

### 1.1 硬件与主机

保持底盘与机械臂断能。将 FTDI 接到 SG2002 的调试 UART。Windows 使用 PowerShell、OpenSSH 客户端与 FTDI 串口；本机验证的端口为 COM11，115200、8N1，无流控。用 PowerShell 或串口工具连接时保持 DTR/RTS 关闭。同一时间只打开一个串口工具，运行配网脚本前释放端口。

在 iPhone 启用「允许其他人加入」和「最大兼容性」（为满足2.4GHz频段），将 Windows 连接到同一热点。配网时可让 iPhone 停在个人热点设置页。实测拓扑为 iPhone 网关 172.20.10.1、板端 172.20.10.2/28、Windows 172.20.10.3，SSH 端口 2222。用 Windows 的 ipconfig 核对热点网卡地址。

### 1.2 StarryOS 只读启动

串口接收就绪后给主板上电，在 U-Boot 倒计时阶段截停。首次连接只能从已确认的诊断启动链开始。若倒计时显示结束，先等并检查实际提示符；历史镜像曾在找不到 boot.sd 后返回 soph#。在确认 soph# 后，参考 [AKA-00 入门文档](../../docs/docs/runtime/proj4/getting-started.md) 及本机已验证的镜像基线，先将 FIT 和设备树读入 RAM，核对文件大小及摘要。本机验证的 FIT 加载地址为 0x82200000，内核 SHA-256 为 6e12f2496fb0f5ff0d9841d6310d78204507dda66a0ab8bdf8fface4afcebb7b。设备树加载地址为 0x83000000，原始文件 SHA-256 为 fc3a2a6c6ec447c727aaaaa82286fa8170ea560ed603c9c54f1c272588c79a04。

使用 U-Boot 的 iminfo 核对 FIT 内核的 SHA-256 与校验结果。设备树可用 U-Boot 支持的摘要命令核对，或读取完整的 22623 字节到 Windows 后计算 SHA-256。将已核实的 DTB 设为当前 FDT，并在 RAM 中扩展空间、设置 /chosen/rng-seed。种子每次由主机安全随机源生成 32 字节，设入后在本地核对回读，避免写入日志。以 RAM 中的启动参数切换到诊断 Shell，不执行 saveenv。以下为本机镜像已使用的参数，bootm 之前应使用 printenv bootargs 核对。

~~~text
fdt addr 0x83000000
fdt resize 0x1000
fdt set /chosen rng-seed [<替换为以空格分隔的32个两位十六进制字节>]
fdt print /chosen rng-seed
setenv bootargs 'root=/dev/mmcblk0p2 rootwait ro starry_root_ro_test=1 console=ttyS0,115200 earlycon=sbi riscv.fwsz=0x80000 release loglevel=0 init=/bin/sh HOME=/root USER=root HOSTNAME=starry -- -c "export PS1=AKA00_RO_SHELL#; exec /bin/sh -i"'
bootm 0x82200000 - 0x83000000
~~~

进入 AKA00_RO_SHELL# 后，用以下命令核对测试标记、根挂载与 tmpfs。串口启动日志应出现 Boot entropy source: FDT /chosen/rng-seed。根挂载须显示 ext4 ro，/tmp 须显示 tmpfs rw。挂载条件不符时先排查启动环境。

~~~sh
grep -o 'starry_root_ro_test=1' /proc/cmdline
awk '$2=="/" || $2=="/tmp" {print}' /proc/mounts
ip addr show wlan0
~~~

## 2. 加入2.4GHz频段网络

### 2.1 恢复板端配网工具

[配网工具源码](aka00-wifi-station.c) 使用 StarryOS WEXT 接口，将 SSID 和结构化的 32 字节 WPA2 PMK 交给内核，然后执行 COMMIT。主机脚本通过无回显输入接收密码并派生 PMK。旧 wifi_switch 示例的参数格式与这版内核接口存在差异。 [WEXT 实现](../../os/StarryOS/kernel/src/file/wext.rs) · [差异记录 #3229](https://github.com/rcore-os/tgoskits/issues/3229)

只读重启后需重新部署一次。从本目录运行 [Restore-AKA00-WifiTool.ps1](Restore-AKA00-WifiTool.ps1) 可自动分块传送、编译和验证。该脚本使用 PowerShell 7，在新一轮只读启动后运行一次。手工部署时，沿串口分块传送源码的 Base64，逐块等待串口确认后再发送下一块。板端写入新建的 /tmp/aka-wifi.XXFNMbkc，使用 umask 077，传输文件采用追加方式并在开始前确认目录不存在。将片段合并为 upload.b64，然后在该目录解码和编译。本机在板端 Alpine riscv64 环境验证过以下命令。

~~~sh
cd /tmp/aka-wifi.XXFNMbkc || exit 1
umask 077
set -C
base64 -d upload.b64 > wifi-station.c &&
printf '%s\n' '91e934cba8baf6d600268968c69e43ef1975dc517e9e80abb8979694573a6890  wifi-station.c' | sha256sum -c &&
export TMPDIR="$PWD" &&
test ! -e wifi-station && test ! -L wifi-station &&
timeout 25 gcc -D_GNU_SOURCE \
  -B/usr/libexec/gcc/riscv64-alpine-linux-musl/15.2.0/ \
  -B/usr/lib/gcc/riscv64-alpine-linux-musl/15.2.0/ -B/usr/bin/ \
  -std=c11 -O2 -Wall -Wextra -Werror -fdiagnostics-color=never \
  wifi-station.c -o wifi-station &&
chmod 700 wifi-station && ./wifi-station --self-test && sha256sum wifi-station
~~~

预期出现 AKA_WIFI_SELF_TEST_OK，二进制 SHA-256 为 c0890d2e9478e78a687d3a7a624b4567a8c9c51837fe8a7ed45996e08cb7b71f。工具链版本变化时，独立核对新产物后再更新脚本中的摘要常量。已有同轮通过自检的二进制可沿用。

### 2.2 配网与确认地址

关闭占用 COM11 的工具，从本目录运行 [Connect-AKA00-Hotspot.ps1](Connect-AKA00-Hotspot.ps1)。按提示填写热点名（hostname :XXXX），在 PowerShell 中无回显输入密码。脚本的 SelfTest 模式可先独立检查 PMK 派生逻辑。

~~~powershell
.\Connect-AKA00-Hotspot.ps1 -SelfTest
.\Connect-AKA00-Hotspot.ps1
~~~

看到 WPA2 station configuration was accepted 后，重新打开串口检查 DHCP 地址。wlan0 的 UP/LOWER_UP 和保留的 IPv4 地址需要通过实际通信验证，尤其是在热点关过又重开的情况下。

~~~sh
ip addr show wlan0
ping -c 2 -W 2 172.20.10.1
~~~

Windows 用 ping.exe -n 2 172.20.10.2 和 arp.exe -a 172.20.10.2 (地址基于真实情况替换）核对直连及板端 MAC。

## 3. 恢复 SSH

### 3.1 获取和传送软件包

本机使用 Alpine v3.23 main 仓库的 riscv64 OpenSSH 10.2_p1-r1 软件包。可在 Windows 从官方目录下载下表文件，随后计算 Get-FileHash -Algorithm SHA256。板端副本的摘要须与可信来源和本机校验记录一致，再由板端 apk verify 校验 Alpine 签名。 [Alpine 官方软件包目录](https://dl-cdn.alpinelinux.org/alpine/v3.23/main/riscv64/)

| 官方文件名 | 板端文件名 | 已验证的 SHA-256 |
| --- | --- | --- |
| openssh-server-10.2_p1-r1.apk | server.apk | bc4caabb6064daa13f8017d29eb3cf0fb7043392320781e79dbf0b4d46b5cd57 |
| openssh-keygen-10.2_p1-r1.apk | keygen.apk | 469c6f8d8eb7e3f4881b9ae8c38c2d0ffec5f01b5f5074470cda1ce2442fed2a |
| openssh-sftp-server-10.2_p1-r1.apk | sftp.apk | 73b6cf6e2fe0ad256900f5b02dd757048f3ade7d41ac34fd449b6b7a787d879d |

在 Windows 使用临时 HTTP 文件服务，仅绑定热点网卡地址，服务目录仅放上述三个已改名的公开软件包。以 38272 为例，板端经 COM11 用 wget 拉取。可使用 Windows 现有文件服务或 Python 的 http.server --bind 172.20.10.3 --directory <软件包目录> 38272。若需要防火墙放行，仅放行板端 IP 到此端口。完成后关闭临时 HTTP 服务。板端 Shell 中创建全新目录，记录打印的绝对路径，后续用作 D。

~~~sh
umask 077
D=$(mktemp -d /tmp/aka-ssh.XXXXXXXX) && cd "$D"
printf '%s\n' "$D"
for f in server.apk keygen.apk sftp.apk; do
    wget -T 7 -O "$f" "http://172.20.10.3:38272/$f" || break
done
sha256sum server.apk keygen.apk sftp.apk
~~~

三个摘要均与表中一致后，通过签名检查并只提取所需的可执行文件。先确认 D 位于已验证的 tmpfs 中，并且 usr 路径尚不存在。

~~~sh
apk verify server.apk keygen.apk sftp.apk &&
test ! -e usr && test ! -L usr &&
tar -xzf server.apk usr/sbin/sshd usr/lib/ssh/sshd-session usr/lib/ssh/sshd-auth &&
tar -xzf keygen.apk usr/bin/ssh-keygen
~~~

### 3.2 配置并启动服务

Windows 使用 ssh-keygen -t ed25519 -f <专用客户端密钥路径> 生成专用密钥，已有专用密钥可复用。通过串口把 .pub 中的一整行写入 D/authorized_keys，设置权限为 600，目录由 root 所有且权限为 700。Windows 私钥保留在主机。在板端 D 下执行 ./usr/bin/ssh-keygen -t ed25519 -N "" -f host_ed25519 生成本轮主机密钥。

将以下内容保存到 D/sshd_config。把 <D> 替换为本次的绝对路径，按实测地址更新 ListenAddress 和 AllowUsers。使用串口粘贴时可以在 Windows 先把配置转换为 Base64，再在板端解码到新文件。

~~~text
Port 2222
AddressFamily inet
ListenAddress 172.20.10.2
PidFile <D>/sshd.pid
HostKey <D>/host_ed25519
SshdSessionPath <D>/usr/lib/ssh/sshd-session
SshdAuthPath <D>/usr/lib/ssh/sshd-auth
AuthorizedKeysFile <D>/authorized_keys
AllowUsers root@172.20.10.3
PermitRootLogin prohibit-password
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
StrictModes yes
DisableForwarding yes
PermitUserRC no
UseDNS no
Subsystem sftp internal-sftp
~~~

先运行配置检查，通过后再启动服务。通过串口取得本轮主机公钥及其指纹。配置或启动失败时，查看 D/sshd.log 及串口错误。

~~~sh
"$D/usr/sbin/sshd" -t -f "$D/sshd_config" &&
"$D/usr/sbin/sshd" -f "$D/sshd_config" -E "$D/sshd.log"
cat "$D/host_ed25519.pub"
"$D/usr/bin/ssh-keygen" -lf "$D/host_ed25519.pub"
~~~

### 3.3 从 Windows 登录和验收（真实地址替换）

在 Windows 创建本轮专用 known_hosts，写入一行 [172.20.10.2]:2222 ssh-ed25519 <串口返回的公钥数据>。用 ssh-keygen -lf <本轮 known_hosts> 核对指纹与串口一致，再连接。地址变化时同步更改 known_hosts 条目和客户端目标。下面的路径变量替换为本轮实际文件。

~~~powershell
$known = 'C:\path\to\aka00-known_hosts'
$key = 'C:\path\to\aka00-client-key'
$opts = @('-F','none','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes',
          '-o',"UserKnownHostsFile=$known",'-o','GlobalKnownHostsFile=none',
          '-o','IdentitiesOnly=yes','-o','ConnectTimeout=6','-i',$key)
ssh.exe -p 2222 -T @opts root@172.20.10.2 'uname -m; grep -E " / | /tmp " /proc/mounts'
~~~

预期命令正常退出，输出 riscv64、根 ext4 ro 和 /tmp tmpfs rw。传输验收时在板端用 mktemp -d /tmp/aka-xfer.XXXXXXXX 新建目录，用 scp.exe -P 2222 @opts 上传非敏感样例并取回。分别用 Windows Get-FileHash 和板端 sha256sum 核对原文件、板端副本与取回文件。结束时可通过串口核对 D/sshd.pid 对应的进程并停止该临时服务。

## 4. 常见问题与恢复

根据故障出现的阶段选择检查方法。串口仍可用时，先看实际挂载、网卡地址、网关连通性和 sshd 进程。

| 现象 | 排查与恢复 |
| --- | --- |
| COM11 被拒绝或没有提示符 | 核对 FTDI 实际 COM 号、波特率和接线，关闭其他串口工具，确认上电状态和 U-Boot 或诊断 Shell 提示符 |
| COMMIT 报 errno=95 | 本机曾因缺少 WPA2 所需的启动熵失败。先查启动日志，再核对 RAM DTB 的 rng-seed 注入与内核读取记录 |
| 热点重开后 COMMIT 报 errno=5 | 本机出现过接口保留旧 IP、网关 ARP 无应答的情况。此错误只能定位到应用无线配置阶段。已验证的恢复路径是只读重启、恢复配网工具，再重新关联并确认 DHCP 与网关，随后重建 SSH |
| COMMIT 成功但 SSH 超时 | 先查板端 DHCP，再从板端测试网关、从 Windows 测试板端并查 ARP。Windows 向板端 ping 成功时，即使反向 ICMP 无应答，也可用实际 HTTP 传输验证 |
| 板端 wget 下载失败 | 核对 Windows 当前热点 IP、监听绑定地址和端口，用带输出的 wget -T 7 查看失败位置。确认本地防火墙允许该连接，重新传输时使用新的板端临时目录 |
| apk verify 或摘要失败 | 核对包版本、架构、可信来源和板端 Alpine 公钥。重新获取并校验，签名及摘要均通过后再解包 |
| SSH Connection refused | 从串口检查 sshd 进程、配置和日志，核对监听 IP、端口、依赖库及 /var/empty |
| SSH 握手报告主机密钥变化 | 重启后主机密钥重新生成。经串口核对新公钥和指纹，为本轮建立新的专用 known_hosts |
| SSH Permission denied (publickey) | 核对 Windows 的源地址是否匹配 AllowUsers、私钥是否对应 authorized_keys、公钥是否为完整单行以及权限与属主。用 ssh -v 和板端 sshd.log 对照 |

本机在 2026-12-07 验证了只读启动、WPA2/DHCP、Windows 与板端连通、本地软件包传输及签名检查、临时 SSH 登录和远程只读诊断。此前还验证过 Windows 的 SCP 双向校验。Ubuntu 客户端和热点变更后的自动重连需另作验证。
