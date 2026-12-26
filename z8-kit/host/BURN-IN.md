# Z8 G4 拷机与故障演练

按 [上机操作顺序](FIRST-BOOT.md) 确认每轮接线和启动介质，再回本页执行 T1–T5 命令。T1 把 Xubuntu 26.04.1 装到可清空的 SanDisk U 盘，以便重启后继续使用显卡驱动与诊断工具。测试日志保存在 SanDisk，I1 前拔下留存。T3 配 PMem 专用测试卷，T4 查裸盘，HC620 与 D4800X 的数据池在 I4 创建。

T1–T4 在主机独立运行时完成，槽 2/3 的直通卡未装、算力坞断电。T4 完成后关机接坞，T5 通过后关机断开 V100，再做正式安装。

## T1. CPU、BIOS 与联网

装两颗 8269CY、散热器、内存风道、12 条 DDR4 和槽 6 的 P1000。有网线就接板载 RJ-45。无线过渡时，断电装槽 7 的 AX210 和两根天线；用到蓝牙再接内部 USB。P4618、D4800X、HC620 和算力坞留到对应阶段。本机到货已装的 PMem、P4618 和 D4800X 都已拆下，见 [到货状态](BIOS.md#到货状态与首次-f10-实拍)。按 [BIOS 手册](BIOS.md) 设 F10，并按 [固件手册](FIRMWARE.md) 处理主板固件。

### HP 自带诊断

开机按 Esc 再按 F2，或在 F10 的 `Main → System Diagnostics` 进入 HP PC Hardware Diagnostics UEFI。它不依赖任何系统盘，BIOS 按 U 盘、硬盘、BIOS 内置的顺序找这个工具；本机没有另装时运行的是内置的 `2.3.8.0 - BIOS`，菜单为 Processor、Memory Test、Storage Tests、System Board Test 和 Keyboard Test。它用来做装系统前的快筛和日后开不了机时的排查，不替代下面的拷机。

| 阶段 | 用哪项 | 说明 |
|---|---|---|
| T1 | Processor、System Board Test | 各几分钟。通过时记下 PASS ID，失败时记下 24 位 Failure ID |
| T2 | Memory Test 的 Quick Check | 192 GiB 约一小时，放在 Memtest86+ 之前先筛一遍。四个完整 pass 的 Memtest86+ 和 144 GiB 的 Linux 压测照做 |
| T4 | Storage Tests 的快速项 | 先看它列出了哪些盘，只做 SMART 类的快速检查。七块 14 TB 盘的全盘读由并行的 SMART 长自检完成，不用它的完整测试 |

它不显示温度、频率和 ECC 可纠正错误计数，也没有 GPU 计算、PMem 和 dm-zoned 的测试，这些仍看 Linux 下的日志。需要完整版时，在 Windows 电脑上运行 HP 的 SoftPaq sp167305（版本 10.8.4.0），选择装到 U 盘；安装程序会把 U 盘分区改名为 `HP_TOOLS`，所以用一只单独的 U 盘，不要用 Ventoy、SanDisk 或 FIT。 [HP 维修手册的诊断章节](https://kaas.hpcloud.hp.com/pdf-public/pdf_6792418_en-US-1.pdf) · [sp167305 说明](https://ftp.hp.com/pub/softpaq/sp167001-167500/sp167305.html)

进了 Linux 以后，可以试 `sudo modprobe hp-wmi-sensors` 再运行 `sensors`。HP 商用机经 WMI 报告的风扇转速和板上温度由这个驱动接入 hwmon，本机是否有数据以实测为准。 [Linux 7.0 hp-wmi-sensors](https://docs.kernel.org/7.0/hwmon/hp-wmi-sensors.html)

### 首次 Live 联网与临时验机系统

用 **F9 → Ventoy UEFI → Xubuntu 26.04.1 Desktop → Try Xubuntu** 进入 Live。有线默认由 NetworkManager 通过 DHCP 联网，先用 `nmcli device status` 确认插线的接口。HP 规格列板载 I219-LM 与 X722 1GbE，Linux 分别识别为 `e1000e` 和 `i40e`。若配置了选配网络模块，按实际型号和协商速率记录。 [HP 板载网络规格](https://h30434.www3.hp.com/psg/attachments/psg/Business-PC-Workstation-POS/44704/1/Z8%20G4%20Quickspecs%20v67.pdf#page=77)

没有网线时用 AX210。已核 Live 的 `linux-modules-7.0.0-30-generic` 含 `iwlwifi`、`iwlmvm`、`btusb` 和 `btintel`，镜像也带 `linux-firmware-intel-wireless` 与 NetworkManager。AX210 插好后即可尝试联网。用 Xfce 面板的网络图标连接实际 LAN 的 Wi-Fi，或用终端 `nmcli --ask` 提示输入密码。无线过渡时确认 AX210、`iwlwifi`、接口、地址与路由，再验证 APT。普通 Live 的网络配置和临时安装的软件随重启清空。 [官方 Live 包清单](https://cdimage.ubuntu.com/xubuntu/releases/26.04/release/xubuntu-26.04.1-desktop-amd64.manifest) · [Linux AX210 驱动](https://wireless.docs.kernel.org/en/latest/en/users/drivers/iwlwifi.html) · [nmcli 手册](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/nmcli.html)

`nmcli device wifi list` 可查看附近网络。连上有线或过渡 Wi-Fi 后，从 `z8-kit` 根运行。脚本打印实际网卡、驱动、已协商的有线速率、地址、默认路由和 DNS，最后更新 APT 索引。Live 退出前保存 `Log:` 路径显示的文件。

```bash
bash host/run-step.sh t1-network
```

如果扫不到 SSID，先核两根天线、F10 槽 7 和 `rfkill list`。软阻断时运行 `sudo rfkill unblock wifi`。PCIe 已识别但接口缺失时，看 `sudo journalctl -k -b --no-pager -g 'iwlwifi|firmware'`。如果日志确实报缺固件，用另一台联网机器从 26.04 官方源下载 `linux-firmware-intel-wireless` 的 `.deb`，经 USB 拷入，`sudo dpkg -i ./linux-firmware-intel-wireless_*.deb` 后在本机控制台运行 `sudo modprobe -r iwlmvm iwlwifi`，再运行 `sudo modprobe iwlwifi`。安装好的临时系统也可重启。能够连上 AP 但没有默认路由或 DNS 时，先处理 DHCP/DNS。`apt update` 若报告仓库访问失败，先解决该错误再安装工具。

Live 联网验证通过后，把临时系统装到 **可清空的 SanDisk Ultra Fit CZ430 128 GB**。此时 P4618 等存储还未安装，FIT 也先不接。先只插三星 Portable SSD T3 250 GB，从其 Ventoy 菜单启动，等进入 Live 再插 SanDisk。CZ430 的标称容量约为 119 GiB，供临时桌面系统、CUDA 构建工具和日志使用。 [SanDisk 型号规格](https://www.sandisk.com/products/usb-flash-drives/sandisk-ultra-fit-usb-3-1?sku=SDCZ430-128G-G46) · [Xubuntu 容量要求](https://xubuntu.org/download/#system-requirements)

1. 在 Live 中，插入 SanDisk 前后各运行一次 `lsblk -d -o NAME,PATH,MODEL,SERIAL,SIZE,TRAN`，用新增设备的型号和序列号认出 SanDisk，容量约 119 GiB。此时 Samsung FIT 留在机外，T4 才接入读序列号。再打开 **Install Xubuntu → Interactive installation → Erase disk and install Xubuntu**。只选 SanDisk，使用默认 ext4，保持加密和第三方驱动选项关闭。在最后确认页核对目标后继续。 [桌面安装流程](https://ubuntu.com/desktop/docs/en/latest/tutorial/install-ubuntu-desktop/#erase-disk-and-install-ubuntu)
2. 安装后按提示拔 Ventoy，SanDisk 留在原 USB 口。从 F9 启动指向 SanDisk 的 UEFI 引导项。运行 `findmnt /`、`findmnt /boot/efi`，用 `lsblk` 验证两者都在 SanDisk。保持网线连接，或在无线过渡时用 AX210 重连。再执行 `sudo apt update`。
3. 用 `mkdir -p "$HOME/z8-burnin"` 建日志目录。后续保存验机输出的命令从这个目录运行，或显式给出目录路径。T2/T3 内存测试时才从 Ventoy 选 Memtest86+，其余各轮从 SanDisk 上的临时 Xubuntu 启动。

### CPU 拷机

从 SanDisk 上的临时系统启动并确认联网后，准备 CPU 微码和压测工具。微码安装后先重启，再记录两个物理 socket、每路一个 DDR4 节点和当前微码版本。若 `numactl --hardware` 显示的拓扑不符，先回 F10 核对 NUMA 开、SNC 关，再确认两路 DDR4 枚举。

```bash
bash host/run-step.sh t1-cpu-prepare
```

**先装 R580 再压测。** 临时系统默认用开源的 nouveau 驱动 P1000。本机实测它在关闭图形界面的瞬间让整机锁死，键盘灯都不再响应。装完临时系统后就按 [NVIDIA 显卡驱动安装步骤](INSTALL.md#安装并锁定-nvidia-显卡驱动) 装 `nvidia-driver-580`，重启后 `lsmod | grep -E 'nvidia|nouveau'` 应只有 `nvidia` 一组；T5 只需复核。

**先抬风扇、压功耗，再加任何全核负载。** 2026-11-30 在本机实测，两个散热器都重涂过硅脂之后：

- **固件默认让 CPU 超过散热器的额定功耗。** 每路长时上限 205 W，但按 32 秒窗口取平均，短时上限 266.5 W。从空闲起步的全核负载实际约 240 W，估算要近一分钟才落回 205 W。散热器按 205 W 配。
- **CPU1 在 CPU0 的下风处。** 同样的功耗下它高约 10 °C。风扇全速、约 240 W 时 CPU0 是 83 °C，CPU1 是 93 °C。
- **到温度上限会直接死机，不是降频。**
- **默认的风扇策略跟不上。** 约 200 W 时 CPU0 是 79 °C，CPU1 是 92 °C。
- **`--cpu-load 50` 不是半功耗。** 所有核都醒着，睿频把空出的预算用掉，实测每路 192–202 W。

所以先做两处设置。F10 里把 `Advanced → Built-In Device Options → Increase Idle Fan Speed (%)` 设为 30。进系统后从 `z8-kit` 根运行下面的命令，把两路的长时和短时上限都设为 165 W，两项相等就不再有突发。这一组是 2026-12-11 按噪音定下的，此前用的是 100 和 190 W，两次的实测都在下面。

```bash
bash host/run-step.sh t1-power-limit
```

固件每次开机都恢复默认上限，所以这条命令同时装好开机单元，并把档位存进 `/etc/z8-cpu-power.env`，重启后自动生效。换档位时带上瓦数（100 到 205）再跑一次，例如 `bash host/run-step.sh t1-power-limit 165`。不带瓦数时沿用已存的档位，没存过才用套件默认值。只想临时试一个档位、不存下来，用 `sudo bash host/cpu-power-limit.sh 165`。

**2026-11-30 的实测，风扇最低转速 100、室温约 22 °C。** 功耗和频率取自 `turbostat` 的 `PkgWatt` 和 `Bzy_MHz`。

| 两项上限的设置 | CPU0 | CPU1 | 负载和时长 |
|---|---|---|---|
| 固件默认，205 W 和 266.5 W | 242 W，83 °C | 236 W，93 °C | `matrixprod` 满载，60 秒内到上限 |
| 205 W | 186 W，72 °C，2,877 MHz | 194 W，86 °C，3,014 MHz | `matrixprod` 满载，短测 |
| 205 W | — | 最高 88 °C | `t1-cpu` 30 分钟，跑完 |
| 195 W | — | 约 180 W，81 °C | `matrixprod` 满载，短测 |
| 190 W | — | 最高 79 °C | `t1-avx`，20 多分钟 |

- **T1 的两轮 30 分钟都通过。** `t1-cpu` 在 205 W 档、`t1-avx` 在 190 W 档，退出码都是 0，压测前后的硬件错误记录没有新增。这是现场回报的结果，日志留在 SanDisk。
- **当时定为 190 W。** 风扇已经全速，没有别的余量。205 W 这一档长跑到 88 °C，离死机只差 5 °C。
- **实际功耗比设置低十几瓦**，两路还不一样。原因没有查清。判断看温度，不看功耗读数。
- **热透之后比短测高约 2 °C**，设置每降 5 W，CPU1 约低 2 °C。

**2026-12-11 改为风扇最低转速 30、165 W。** 风扇全速的噪音无法长期接受，按噪音重新选了一组。

| 风扇最低转速 | 两项上限的设置 | 结果 |
|---|---|---|
| 20 | 190 W | `t1-cpu` 约 5 分钟被自动停止，现场读到 CPU0 91 °C、CPU1 92 °C |
| 50 | — | 噪音仍不能接受，没有采用 |
| 30 | 165 W | `t1-cpu` 运行中读数平稳，CPU0 79 °C、CPU1 81 °C |

- **定为风扇 30、165 W。** 这是现场回报的结果；这一轮的退出码和峰值没有记下来。CPU1 离死机约 12 °C。170 W 估计会到 83–84 °C。
- **固件的风扇调速不跟 CPU 温度。** 风扇全速时 CPU0 只有 72 °C 上下，最低转速 20 时 5 分钟就到 91 °C；最低转速 30、CPU1 到 81 °C 时风扇也没有明显变响。最低转速这一项决定了实际的散热能力。`Performance Control` 已经是最高的 `High Performance Mode`，BIOS 是最新的 v03.00，没有别的选项可调。
- **Linux 控制不了风扇。** `hp-wmi` 驱动只给出 `pwm1_enable` 一个开关，写 `0` 请求全速时 BIOS 拒绝，返回 Invalid argument。另一个驱动 `hp-wmi-sensors` 只读。 [Linux 7.0 `hp-wmi.c`](https://github.com/torvalds/linux/blob/v7.0/drivers/platform/x86/hp/hp-wmi.c#L2351-L2383) · [`hp-wmi-sensors`](https://docs.kernel.org/hwmon/hp-wmi-sensors.html)
- **CPU 温度跟着进风温度走。** 室温每高 1 °C，CPU1 大约也高 1 °C。按此推算，室温 30 °C 时这一档会到 89 °C 上下，离死机只剩 4 °C。
- **T3 装完 PMem 之后、入夏之前各重新量一次**，届时可能要再降。

`t1-cpu`、`t1-avx` 和 `t2-ddr4` 开跑前会检查这个上限，没设就拒绝运行。这个单元只对装了它的那个系统生效。T1–T5 用的 SanDisk 临时系统已在 2026-11-30 装好；正式系统在 Samsung FIT 引导的另一块盘上，I1 首启后要[重装一次](INSTALL.md#首启后先装-cpu-功耗上限)。 [Linux 功耗上限接口](https://docs.kernel.org/power/powercap/powercap.html)

**先跑 60 秒看两路温度。** 首次上机和每次重装散热器后都做。开两个终端，一个看温度，一个跑满载。本机 8269CY 的 `sensors` 上限是 high 87 °C、crit 93 °C。

```bash
watch -n 2 "sensors | grep Package"
stress-ng --cpu "$(nproc)" --cpu-method matrixprod --timeout 60s --metrics-brief
```

任何一路到 87 °C 就按 Ctrl+C。一分钟内顶到上限，或者两路相差超过 10 °C，都先停下来处理散热：查该路散热器的风扇和风扇线，再拆下散热器看硅脂是否涂匀、保护膜是否撕掉，按标签顺序重新拧紧四颗螺丝。本机首次满载时一路在一分钟内到 93 °C、另一路 75 °C，此前的 30 分钟压测也在几分钟内卡死。当时归因于硅脂，两个散热器重涂后问题仍在，实际原因是上面的功耗突发和风扇策略。CPU1 比 CPU0 高约 10 °C 属于正常。60 秒正常后把时间加到 5 分钟、15 分钟，再跑下面的完整一轮。

重启进 SanDisk 临时系统后运行下列检查。

```bash
bash host/run-step.sh t1-cpu
```

这一步记录双路 CPU、微码和 DDR4 NUMA 节点，跑 30 分钟 `matrixprod`，比较前后的 RAS。负载期间脚本每秒读一次两路的 Package 温度，任何一路到停止线就结束负载，步骤记为失败，并照常留下 RAS 记录。停止线是 crit 减 6 °C，本机是 87 °C，和传感器的 high 相同。发出停止后脚本继续采样到负载退出。结束后日志里有两路各自的峰值和最后 60 秒的逐秒读数，峰值还会在屏幕最后的 `Finished` 一行上方再打一遍。风扇最低转速 20 的那一次，脚本按 87 °C 的线、每 2 秒采样，现场读到 91–92 °C 才停下，原因没有查清。此后采样改为每秒，并一度把线收紧到 84 °C；2026-12-11 现场决定改回 87 °C，因为风扇 30、165 W 时 CPU1 平时就在 81 °C 上下，84 °C 容易误停。任一在线的 socket 读不到 Package 温度时不开始加载。`t1-avx` 和 2 小时的 `t2-ddr4` 有同样的保护。这台机器到 crit 会直接死机，所以只在明确要绕开时才用 `Z8_THERMAL_GATE=off` 关掉它。原先的“半载预热加阈值”已经去掉：50% 占空在本机接近满功耗，CPU1 又在下风处，那两个阈值总是误拦。

保留 `matrixprod` 作为通用负载，再单独跑 30 分钟 **AVX-512 VNNI**。Xubuntu 26.04 的 stress-ng 0.20.01 提供 `vpdpbusd512` intrinsic。8269CY 启动后应枚举 Linux 标志 `avx512f` 和 `avx512_vnni`。先跑 5 秒确认确有 bogo ops 且压力项通过，再跑双路全核。 [Ubuntu stress-ng VNNI 参数](https://manpages.ubuntu.com/manpages/resolute/man1/stress-ng.1.html) · [Cascade Lake AVX 频率实测](https://www.nas.nasa.gov/hecc/support/kb/cascade-lake-processors_579.html)

先安装当前内核匹配的 `turbostat`。

```bash
sudo apt install linux-tools-common "linux-tools-$(uname -r)"
```

温度终端先开始每 5 秒采样，留 30 秒空闲基线。

```bash
bash host/run-step.sh t1-avx-temperature
```

负载终端先确认 AVX-512 VNNI 标志和 5 秒预检，再跑 30 分钟双路负载，完成后继续采硬件事件。

```bash
bash host/run-step.sh t1-avx
```

负载结束，留 30 秒恢复记录后用 Ctrl+C 停 turbostat。两路分别比较满载 `Bzy_MHz`、`PkgTmp` 和 `PkgWatt`。AVX 的正常频率档可以低于常规负载。温度持续上升、`CoreThr` 增加、两路温差异常或出现新增硬件错误时，排查风道、散热器和 BIOS 电源配置。`PKG_%` 结合温度及功耗看。运行时可用 `watch -n 5 sensors` 对照风扇与温度。两轮通过再进 T2。 [Ubuntu turbostat 指标](https://manpages.ubuntu.com/manpages/resolute/man8/turbostat.8.html)

### 怎么读硬件错误

| 日志里的词 | 含义与这次怎么看 |
|---|---|
| Linux EDAC | Linux 用来收集和报告硬件纠错信息的内核子系统。这台机器主要看内存控制器报告的 ECC 事件。`rasdaemon` 在 Linux 运行时记录事件，`ras-mc-ctl` 查询。 |
| CE，Correctable Error | 硬件检测到且已纠正的错误。应用可能依然显示通过，所以要对比拷机前后的计数。若同一通道或 DIMM 计数新增，保留位置和时间，重插或交换后复测。 |
| UE，Uncorrectable Error | 硬件检测到但无法纠正的错误。新增 UE 先停这轮，保存日志并排查内存条、通道与 CPU 插座，再跑压力。 |
| MCE，Machine Check Exception | CPU 的硬件错误报告路径，可能涉及缓存、内存控制器、UPI 等。Linux 日志也会记录已纠正的 machine-check 事件。看到 `mce` 字样先区分驱动启动提示和实际事件，再看错误 bank、严重性和时间。 |
| Rowhammer | 专测反复激活 DDR4 行是否让相邻行翻位。Memtest86+ 默认关闭这项，专项耗时随容量增长。常规拷机跳过，只有专门评估 DDR4 的行扰动时才单独打开。 |

用 `sudo ras-mc-ctl --status` 看驱动状态，`sudo ras-mc-ctl --errors` 和 `sudo ras-mc-ctl --error-count` 分别看事件和系统导出的 CE/UE 计数。若计数未导出，把 EDAC 覆盖记为待确认，同时看 `journalctl -k -b` 和 F10 的 `Main → BIOS Event Log`。Memtest86+ 从 Ventoy 菜单启动，现场拍照保存那一轮的结果。 [Ubuntu ras-mc-ctl 手册](https://manpages.ubuntu.com/manpages/resolute/man8/ras-mc-ctl.8.html) · [Linux EDAC](https://docs.kernel.org/driver-api/edac.html) · [Linux machine check](https://docs.kernel.org/arch/x86/x86_64/machinecheck.html) · [Memtest86+ 测试说明](https://www.memtest.org/readme)

## T2. 只测 DDR4

1. 沿用 T1 的硬件。DDR4 仍用 CPU0、CPU1 各自 DIMM 1/3/5/8/10/12。F10 确认 192 GiB、每路六条，NUMA 开、Fast Boot 和 SNC 关。P1000 留在槽 6，无线过渡时 AX210 留在槽 7。
2. 先把 Memtest86+ 放到 Ventoy 盘上，做法见本节末尾；本机的 Ventoy 盘原先没有这份镜像。F9 选 Ventoy UEFI，在菜单选 `memtest86+x64.iso`，问启动方式时选 `Boot in normal mode`。选完整地址范围和默认测试集，Rowhammer 保持关闭。进 Memtest86+ 之前先按本节末尾的说明在 F10 关掉 Turbo。先做 1 pass 快筛，再持续至至少 **4 个完整 pass**。I1 装好正式 FIT 后，日后复测可从 [FIT 的 GRUB 菜单](FIT-RECOVERY.md#i1-备好本机救援入口)选 Memtest86+。可用时开 ECC 轮询并拍下结果，另查 BIOS 事件和 Linux EDAC。要求 0 错。
3. 回 SanDisk 上的临时 Xubuntu，按下面顺序核容量、开温度采样、跑 Linux 压测。日志都留在 `~/z8-burnin`。

**Memtest86+ 期间关掉 Turbo。** 2026-12-01 定下，依据是 Memtest86+ 的文档、源码和维护者的实测。

**本机 2026-12-11 这一轮通过。** 4 个完整 pass，0 错误，Rowhammer 关闭。界面显示 2494 MHz，温度 56/79 °C。这是现场回报的结果。风扇最低转速是 30，没有按下面的建议调到 100；总用时 4 小时 17 分钟。

- **界面上的温度是“当前/最高”，读的只是一个核。** 源码读的是运行界面那个核的 `IA32_THERM_STATUS`，在 CPU0 上；CPU1 不显示。这一轮最高 79 °C，超过了下面的 75 °C 观察线，没有死机。风扇同为 30 时，165 W 的 `t1-cpu` 是 CPU0 79 °C、CPU1 81 °C，所以关掉 Turbo 的 Memtest86+ 发热与 165 W 那一档相当或略高。CPU1 估计在 81 °C 上下，没有读数。 [显示当前和最高](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/app/display.c#L488-L507) · [读取的寄存器](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/system/x86/temperature.c#L97-L104)
- **测试选择菜单里的 `Add all tests` 会把 Rowhammer 一起打开。** 它启用全部测试项，包括默认关闭的第 11 项。这一轮先误开了，随后在 `Test Selection` 里用 F2 去掉 11，测试从头重跑。Rowhammer 报的错不代表内存有缺陷，耗时又随容量增长，常规拷机不开。 [菜单](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/app/config.c#L570-L579) · [第 11 项的说明](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/README.md#test-11--rowhammer)

下面是定下这个做法时的依据和操作。

- **它是全核负载。** 默认开多核、并行模式，每个物理核各测一段内存；HT 伙伴线程默认不用。本机就是 52 个核同时在跑。只有个别测试项用单核，那时等待的核默认会被挂起。 [默认行为](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/README.md) · [等待的核默认挂起](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/app/config.c#L115)
- **功耗不低。** 维护者在双路 Xeon E5-2667 v4 的 DL380 Gen9 上量到全部 16 核时整机平均约 260 W、峰值 280 W；四路的 R820 空闲约 120 W，长跑时 600 W 以上。没有 8269CY 或 Z8 G4 的数据。 [维护者的测量](https://github.com/memtest86plus/memtest86plus/discussions/12)
- **本机的保护在这里都没有。** 165 W 的功耗上限和到 87 °C 自动停止都是 Linux 里的；界面上只显示一个 CPU 温度，未必是下风处的 CPU1。
- **做法**：进 Memtest86+ 之前在 F10 的 `Advanced → Performance Options` 关掉 Turbo，CPU 只跑 2.5 GHz 的基础频率。同一趟把 `Increase Idle Fan Speed (%)` 临时调到 100，这几个小时无人值守，噪音不要紧；T3 混插 PMem 之后的那 2 个 pass 机箱里更热，尤其要调高。四个 pass 跑完后把 Turbo 改回 Enable、风扇改回 30，再回 Linux。内存测试主要受内存速度限制，关掉 Turbo 后不会慢多少。
- **头 10–15 分钟看界面上的温度。** 超过 75 °C 或一直在涨就按 Esc 退出，把风扇最低转速调高再跑。门槛比 87 °C 低，是给“显示的可能是 CPU0”留出余量。
- **不想进 BIOS 时的替代办法**：启动时按 F1，少选一些参与测试的核，或把模式改成顺序。顺序模式每次只有一个核在跑，功耗最低，192 GiB 会慢很多。

**把 Memtest86+ 放到 Ventoy 盘上。** Ubuntu 的 `memtest86+` 包自带一份可启动的 ISO，不用另外下载。在 SanDisk 上的临时系统里装包，Ventoy 盘保持插着：

```bash
sudo apt install memtest86+
```

然后用文件管理器打开 `/usr/lib/memtest86+/`，把 `memtest86+x64.iso` 拷到 Ventoy 盘的根目录，再在侧栏右键这块盘选“弹出”，让数据写完。2026-12-11 核对过 Ubuntu 26.04 的包里有这个文件，当天从 Ventoy 启动成功并跑完上面那一轮。 [Ubuntu 26.04 `memtest86+` 的文件列表](https://packages.ubuntu.com/resolute/amd64/memtest86+/filelist) · [Ventoy 支持的镜像](https://github.com/ventoy/Ventoy)

### 开跑前核容量和 NUMA

192 GiB DDR4 的 75% 是 **144 GiB**。两路交错时预计每路用约 **72 GiB**，各路标称余下约 **24 GiB** 给固件保留、内核、桌面和测试额外开销。`stressapptest -M` 用 MiB，`144 × 1024 = 147456`。前面的 Memtest86+ 负责扫完整可测试地址范围，这一轮看 Linux 下持续读写时是否出现数据校验或硬件错误。 [stressapptest 源码](https://github.com/stressapptest/stressapptest/blob/master/src/sat.cc#L740-L754) · [MiB 单位定义](https://github.com/stressapptest/stressapptest/blob/master/src/sattypes.h) · [Memtest86+ 手册](https://www.memtest.org/readme)

先装好本轮工具，再在系统安静时看可用量。

```bash
sudo apt install stressapptest fio ndctl daxctl hdparm smartmontools sysstat
```

```bash
bash host/run-step.sh t2-memory
```

- `free -h` 看 `Mem:` 行的 `total` 和 `available`。`total` 应接近 192 GiB，`available` 应明显高于 144 GiB，好让测试缓冲和程序开销都落在 DDR4 里。若可用量已接近 144 GiB，先退出占内存的程序，必要时重启验机系统后复查。 [Ubuntu free 手册](https://manpages.ubuntu.com/manpages/resolute/man1/free.1.html)
- `numactl --hardware` 应列出两个带 CPU 的 DDR4 节点。每路的 `node N size` 应接近 96 GiB，实际值会扣掉固件保留。再看 `node N free`，空闲的两路应各有接纳约 72 GiB 的空间。若只有一路 `free` 偏低，先排查该路已有的内存占用。`node free` 是空闲页，整机可回收缓存后的估算看 `free -h` 的 `available`。容量或节点数异常时先查 F10、插条和 NUMA。压测命令中的 `0,1` 用实测节点编号。 [Ubuntu numactl 手册](https://manpages.ubuntu.com/manpages/resolute/man8/numactl.8.html)

### 散热、监控与停测

- **风道。** Memtest86+ 和 Linux 压测都装好原厂内存风扇、内部风罩和侧板。确认内存风扇线已接好、风扇运转、进出风口通畅，HP 要求各通风面留约 10 cm。机箱风扇由 HP 固件按传感器自动调速。若确认风道正常后仍需要提高最低风量，F10 的 `Advanced → Built-In Device Options → Increase Idle Fan Speed (%)` 调的是最低转速，实际温控仍由固件负责。Memtest86+ 有温度显示时一并观察。发现风扇故障或固件热告警时，在 Memtest86+ 按 Esc 退出。 [HP Z8 G4 服务手册，第 3、4、6 章](https://kaas.hpcloud.hp.com/pdf-public/pdf_6792418_en-US-1.pdf)
- **CPU。** 先用 `sensors` 记两颗 8269CY 各自 `coretemp` 的 `Package id`、当前温度和 `crit`（TjMax）。开跑后在监控终端看各路 `PkgTmp` 和总览行的 `CoreThr`，后者是本采样间隔新发生的热节流次数。 [Linux coretemp](https://docs.kernel.org/hwmon/coretemp.html) · [Ubuntu turbostat 手册](https://manpages.ubuntu.com/manpages/resolute/man8/turbostat.8.html)
- **内存。** `sensors` 若列出 `jc42`，另开终端用 `watch -n 5 'sensors "jc42-*"'` 看可读到的 DIMM 温度及 `high`、`crit` 告警。若没有相关读数，记录实际可见的传感器，现场主要核内存风扇、风道和固件热告警。此时 DIMM 实温未知。 [Linux jc42](https://docs.kernel.org/hwmon/jc42.html)

监控终端先采几轮空闲数据，再开负载。`turbostat` 沿用 T1 已装的内核工具。

```bash
bash host/run-step.sh t2-temperature
```

从开跑开始盯温度，读数趋稳后定时查看。**任一路 `PkgTmp` 到 `crit − 5°C`、总览行出现 `CoreThr > 0`、DIMM 出现高温告警、风扇停转或系统报过热，立即到压测终端按 Ctrl+C。** `t2-ddr4` 自己会在任一路到 87 °C 时结束负载；节流计数、DIMM 告警和风扇仍要靠人看。停负载后保留采样到温度回落，保存日志和 BIOS Event Log。检查散热器安装、风扇和风道，复测前先归档这一轮日志，再用相同 144 GiB 配置重跑。 [Intel 硬件热保护与 Linux 计数](https://docs.kernel.org/admin-guide/thermal/intel_thermal_throttle.html)

### 跑满 144 GiB、2 小时

在另一个终端执行。压测退出后照常收集日志。

```bash
bash host/run-step.sh t2-ddr4 0,1
```

把 `0,1` 换成上一步看到的两个 DDR4 节点号。脚本核两路有 CPU 且各有超过 72 GiB 空闲，交错分配 144 GiB，保存压测前后两次 ECC/RAS 和内核事件。

放行要求是完成 2 小时、`Status: PASS`，且无新增 CE/UE、MCE 或掉条。原定 4 小时，2026-12-11 现场决定缩短为 2 小时；这个时长本来没有硬性依据，跑得越久抓到偶发错误的机会越大。跑完再停止温度采样。若中途停测，记录停测原因及当时的温度和日志。

**本机 2026-12-11 这一轮。** 15:51 开跑，两路交错 144 GiB、2 小时，风扇最低转速 30、功耗上限 165 W。`stressapptest` 报 `Status: PASS`、0 错误，CPU 峰值 79 / 78 °C，当时的停止线是 84 °C。这些是现场回报的结果。

- **脚本整体返回了 1，是误报。** 压测结束时 sudo 缓存的凭据早已过期，压测后的三条 `ras-mc-ctl` 查询都在等密码，没人输入而超时，日志里是 `sudo: timed out`。查询没有执行，脚本把它记成了失败。
- **已修。** 脚本现在在负载期间每分钟续一次 sudo 凭据，压测后的查询不再需要密码。
- **压测后的硬件错误记录是事后补查的。** rasdaemon 的记录存在磁盘上，重启后仍在。当晚装盘重启后执行 `sudo ras-mc-ctl --errors`，各类都是 `No … errors.`，这是现场回报的结果。T2 放行。

### 70 GiB 只用于单路定位

双路出现读写校验错误或新增内存相关的 CE、UE、MCE，要判断故障在哪一路时，再逐路跑 **70 GiB**（`-M 71680`）。掉条先恢复正常枚举，触发热告警先处理散热。单路定位沿用上面的监控，按实机把命令最后的 `0` 改为待查节点，每次只跑一路。`-s 7200` 是最长运行时间，复现就可停。故障排除后，以双路 144 GiB 完整跑通作为 T2 放行依据。 [numactl 的绑核与绑内存](https://manpages.ubuntu.com/manpages/resolute/man8/numactl.8.html)

```bash
bash host/run-step.sh t2-ddr4 0
```

## T3. PMem 100，App Direct 的专用检查

1. T2 通过后关机断电。DDR4 留在原位，往 CPU0 和 CPU1 各自的 DIMM 2/4/6/7/9/11 加 PMem。这批模块带着原来的 Memory Mode 配置，首次混插开机时内存总量可能是 PMem 容量；goal 生效后再跑 Memtest86+。打开 [T3 的 App Direct 操作](PMEM.md#t3-配置-app-direct)，依次做 F10 查条与临时解冻、Linux 盘点和提交 App Direct goal、重启核对两路 region。再用 Memtest86+ 复测混插 DDR4，跑满 2 个 pass。回 SanDisk 上的临时系统切 namespace，使用下面的诊断和写读校验验 PMem。

**混插后的 Memtest86+ 跑满 2 个 pass。** 第 1 个 pass 是快筛，它把每个测试项的迭代次数减到三分之一，第 2 个才是完整的一遍。UEFI 启动时 Memtest86+ 只取普通内存和 ACPI 可回收内存，不测也不写 App Direct 的地址范围，界面上的容量应是约 192 GiB。T2 那一轮 4 个 pass 用了 4 小时 17 分钟，按这个比例，2 个 pass 不到两小时。进去之前同样在 F10 关 Turbo、把风扇最低转速调到 100，跑完改回。 [第一个 pass 的迭代次数](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/app/main.c#L756-L759) · [UEFI 内存类型](https://github.com/memtest86plus/memtest86plus/blob/23a5992cae/boot/efisetup.c#L724-L738)

**本机改用 Linux 压测复查（2026-12-22 决定）。** 现场没有 Ventoy 盘，混插后的 Memtest86+ 先不跑。T2 的 4 个 pass 是在插 PMem 之前做的，插上之后每个通道多了一条 PMem，所以 DDR4 仍要复查一次：kmem 上线后执行 `t2-ddr4 0,1`，两小时，覆盖 192 GiB 里的 144 GiB，同时看 ECC 计数。这一轮有纠错或报错时，再补 Memtest86+。

**本机 2026-12-23 复查通过。** 03:22 开跑，两小时，`exit 0`，照片里能看到的内存条 ECC 计数都是 0。风扇最低转速 30，CPU 峰值 79 / 74 °C。2026-12-11 同一负载是 79 / 78 °C，那时还没有装硬盘和 PMem，所以加装之后 CPU 散热没有变差。不补 Memtest86+。

不带 Ventoy 也能启动 Memtest86+：Ubuntu 的 `memtest86+` 8.00-3 包自带 `/boot/mt86+x64` 和 GRUB 菜单项，菜单项的 ID 是 `memtest86+`。装过这个包的系统执行 `sudo grub-reboot memtest86+` 后重启，只有下一次开机进 Memtest86+。本机还没有这样启动过。 [Ubuntu 26.04 `memtest86+` 的文件列表](https://packages.ubuntu.com/resolute/amd64/memtest86+/filelist)

**本机记录：POST 的内存警告已经消除（2026-12-22）。** 装上 PMem 后每次开机 POST 都报 `Memory Initialization Warning. Warning 89-2 occurred on CPU1-DIMM4 during memory initialization`；2026-12-13 下过 App Direct goal 后又多出四条 `Warning 17-A occurred on CPU1` 和两条 `Warning 17-10 occurred on CPU255`。按 Enter 都能继续进系统。把 CPU1-DIMM4 那条 `NMA1XXD128GQS` 换掉后 `89-2` 消失，重下 goal、CPU1 配通后 `17-A` 和 `17-10` 也消失。HP 的手册和 Intel 公开的头文件里都没有查到这三个码的含义。经过见 [App Direct 操作的本机结果](PMEM.md#3-重启回-xubuntu核对生效再切-namespace)。

```bash
bash host/run-step.sh t3-pmem
```

脚本收集拓扑、固件、区域、传感器和热/介质日志，再触发 `ipmctl` 内置诊断。

这次运行覆盖 Quick、Config、Security、FW。Security 结果对照实际冻结/锁定策略；未预期的告警、region 缺失、介质错误增量或训练失败先处理。需要按模块复查时用 `sudo ipmctl start -diagnostic Quick -dimm 0xNNNN`，DIMM ID 用工具实际返回值。验收前后保存传感器的 Media/Controller 温度和模块报告的阈值，并记录有无节流，使用该批模块/固件阈值。 [Intel ipmctl 命令](https://www.intel.com/content/www/us/en/support/articles/000032861/technologies/memory-and-storage.html) · [诊断参数](https://docs.pmem.io/ipmctl-user-guide/debug/run-diagnostic)

2. 用 **fsdax 文件与 devdax 设备分别做持久写入和 CRC32C 回读**。装 Ubuntu 26.04 amd64 的 fio 3.41-2，按 [PMem 工具清单](PMEM.md) 核 `libpmem` / `dev-dax`。先按 [正式模型卷](PMEM.md#模型卷) 执行 `t3-volume` 建好双路条带，再执行：

```bash
bash host/run-step.sh t3-verify
```

这一步在模型卷写入并校验一份 400 GiB 的测试文件，连同 fio 的铺底共写两遍，两个成员各承受约 400 GiB 的写入；再对两个 devdax 各跑 8 GiB 和 448 GiB。fio 先打印 `Prepopulating IO file` 并把 400 GiB 铺满一遍，这段不显示进度；末尾的 `sha256sum` 也不显示进度，两段都要等。**devdax 上的内容会被全部覆盖**，只在全新、未转 kmem 的 namespace 上执行，已转成系统内存的设备它会拒绝。2 MiB 的块大小与 devdax 对齐一致。最后打印介质温度、剩余寿命和热/介质错误记录，并把测试文件的 SHA-256 存到 `~/z8-burnin/pmem/`。

放行要求是五次 fio 都是 `err= 0`，没有本次新增的介质或热错误，`statx` 一段里 `stat.attributes` 含 DAX 位 `0x200000`。

接着做跨断电的持久性检查：正常关机后切 AC，重新启动临时系统，执行 `t3-persist`。它核对 SHA-256，一致后删除测试文件并完成[挂载交接](PMEM.md#交给启动服务)。**本机 2026-12-23 通过**：五次 fio 都是 `err= 0`，断电后 `t3-persist` 返回 0。这是现场回报的结果。 [fio PMDK 文件引擎](https://github.com/axboe/fio/blob/master/engines/libpmem.c) · [fio devdax 引擎](https://github.com/axboe/fio/blob/master/engines/dev-dax.c)

3. 断电之前先执行 `t3-kmem-setup`，让 [PMem 转 kmem](PMEM.md#剩余-pmem-转-kmem) 和上面的断电复核共用一次断电。开机后先做 `t3-persist`，再执行 `t3-kmem`，两路冷页下沉都要是 `PASS`。然后对两个慢节点一起压测两小时：

   ```bash
   bash host/run-step.sh t3-kmem-stress
   ```

   它在两个慢节点上交错分配共 256 GiB，结束后打印 PMem 温度、剩余寿命和错误记录。开头填内存的几分钟没有输出，之后每 10 秒打一行倒计时。

   **本机 2026-12-23 的读数。** 开跑约 10 分钟时，两个慢节点各占 131085 MB，DDR4 节点几乎没有。十二条 PMem 的介质温度是 44–54 °C，模块报告的降速线是 83 °C、关断线是 85 °C，风扇 30 够用。CPU0 71 °C、106 W，CPU1 60 °C、95 W。CPU0 更热是这个负载的表现，紧接着的 `t2-ddr4` 没有这个差别。整轮 `exit 0`，测试期间没有新增介质错误记录。

4. 做满三次[冷启动计时](PMEM.md#t3-记录-kmem-冷启动时间)。四个 UUID 都已在 `~/z8-burnin/` 的两份 env 里，保留到 I4，然后进入 T4。

## T4. 存储、网络硬件和无坞基线

### P4618 链路与双控制器

关机断电，槽 1 装 P4618，槽 4 装 D4800X，槽 5 留空，从 SanDisk 启动。D4800X 的转接卡要压平，**重点看金手指远离挡板的那一端**，固定挡板后再看一眼。散热片很重，机箱里又装不了支架，所以机箱立好以后要再测一次；认不全或宽度不对时先断电重插。

```bash
bash host/run-step.sh t4-nvme
```

结尾是每个 NVMe 控制器一段：型号、固件、所属 NUMA 节点，从盘到 CPU 逐级端口的 PCIe 速率、当前宽度、该端口声明的最大宽度和硬件自己记下的链路错误标志，以及健康读数。P4618 应有两段，各自先是两级 `8.0 GT/s PCIe x4`，再往上是 `x8`；D4800X 一段，盘是 `8.0 GT/s PCIe x4 (max x4)`，槽 4 的端口是 `x4 (max x16)`。标志都应是 `no error flags`；开机协商链路时也可能留下 `RxErr`，有标志时跑完读测再比一次。

**本机 2026-12-24 的结果。** P4618 两半都符合预期，Media Errors 为 0，Percentage Used 为 1% 和 0%，约 23,000 小时。D4800X 健康读数正常。

**D4800X 起初只有 Gen3 x2，按接触不良处理。** 在槽 5 时，盘声明的最大宽度是 x4，实际只协商到 `x2`，读测 1797 MB/s；总线复位、重新协商后仍是 `x2`。挪到槽 7 后先是完全认不到，端口也没有感应到卡；在同一个槽重插一次，就成了 `x4 (max x4)`，说明盘和转接卡都能跑 x4。x4 卡的后两条通道和在位触点都在金手指远离挡板的那一端，转接卡又重，那一端没插到底或被坠歪就会这样，这一点是推测。2026-12-26 改到槽 4，是 `x4`，连续读五分钟后仍是。卖家给的判断标准是：没改成单口的盘，当前和最大宽度都是 x2；改好的都是 x4；当前 x2、最大 x4 是通道没接通。

预期一条 Gen3 x8 的主机上行、两条 Gen3 x4 的板内下行，以及两个各约 3.2 TB 的 Intel NVMe namespace，各自有控制器和序列号。上行低于 Gen3 x8 时，先回 F10 查两颗 CPU 已识别、Slot 1 保持 `Bifurcation = Auto`、`Limit PCIe Speed = Auto`，同时确认没有 Thunderbolt 3 卡。然后关机断电检查卡的金手指、插槽和挡板是否让卡完全插到位，重插后复测。上行已是 Gen3 x8 但只见一组 3.2 TB 时，从缺失的下行分支查对应 NVMe 枚举和内核 AER／NVMe 错误。两个端点与链路均通过再进入 SMART 检查。 [Intel P4618 产品简报](https://www.mouser.com/datasheet/2/612/dc-p4610-p4618-series-brief-1660967.pdf) · [HP 槽位白皮书，第 7 页](https://www.workstation4u.de/hp-z8-g4-technichalwhitepaper.pdf#page=7)

### NVMe 健康与 SATA 枚举

按 [SATA 接线与认盘](BIOS.md) 做 1 → 4 → 7 盘冷启动和 SATA7 光驱枚举。七块 HC620 全部在线后，按序列号保存 SATA0–6 对应的整盘 by-id，逐盘查 `ZONED` 和普通区、顺序写区。到此只操作裸设备的识别和测试。D4800X 分区、dm-zoned 格式化、RAIDZ1 建池和 scrub 都在正式安装 I4。

记录 NVMe 的 Critical Warning、Available Spare、Percentage Used、Media and Data Integrity Errors。先按 [固件手册](FIRMWARE.md#t4-p4618d4800x-与-hc620) 判定两个 P4618 端点和 D4800X 是否需要更新。若更新，冷启后重新按序列号核两个 P4618 端点及 D4800X，再做以下测试，逐个只读五分钟，共 15 分钟。压前后比较 SMART 和温度。若内核报 I/O 错误、重置或介质错误增加，处理后重测。SSD 测完再开始 HDD 长自检。

```bash
bash host/run-step.sh t4-nvme-read
```

临时系统在 USB 盘上，机器里的 NVMe 盘只有 P4618 的两半和 D4800X。脚本自己找这三块，数目不对就停下；逐个采集 SMART、只读五分钟、再采 SMART，不写盘。末尾重新列一遍链路、错误数和健康读数，再列三块盘的读取速度。SMART 的非零位掩码会留在日志，三个端点仍都会尝试读测，整步最终报非零。

**本机 2026-12-24 通过，`exit 0`。** 每块盘顺序读五分钟，风扇最低转速 30：D4800X 当时在槽 5、只有 x2，1797 MB/s，21 → 27 °C；P4618 两半都是 3353 MB/s，分别为 28 → 37 °C 和 34 → 40 °C。

**2026-12-26 换槽后重测通过，`exit 0`。** 机箱立着，没有支架。D4800X 在槽 4、x4，2655 MB/s，高于 Intel 标称的 2400 MB/s。P4618 两半是 3350 和 3351 MB/s。

**当时显示的 PCIe `0 errors` 不能当证据。** 本机固件不把 AER 交给 Linux，内核日志是 `_OSC: platform does not support [… AER …]`，这时内核不启用 AER 服务，它的错误计数没有来源。`t4-nvme` 已改为用 `lspci` 读设备里的错误标志，内核日志里没有 AER 也同样不能证明链路没有错误。换用新读法后还没有在本机跑过。 [Linux 7.0 `portdrv.c`](https://github.com/torvalds/linux/blob/v7.0/drivers/pci/pcie/portdrv.c#L238-L244)

记录 D4800X 的 T4 整盘型号、序列号、字节数、LBAF、`cmic` 与唯一 NVMe 路径。用设备对应的 `lspci -Dvv -s 实测BDF` 对照负载前后的 Gen3 x4 和 AER，核 `/dev/disk/by-id/nvme-*`。这块盘的 GPT 在 I4 创建，届时再核同根 by-id 下的 `-part1` 到 `-part9`。

### 七块 HC620 并行慢扫

等七盘冷启和风道确认后，给每块盘发一次 **SMART Extended Self-test**。命令很快返回，扫描由各盘固件独立运行。按七盘中最晚完成的一块安排时间。每盘先看 `smartctl -c` 的 Extended self-test polling time，实际启动后以工具回报的预计完成时间为准。先预留一晚到一天以上。作为量级参考，14 TB 若由主机以 150–200 MB/s 顺序读完，约需 19–26 小时；WD 给这款 14 TB 的最大持续速率为 233 MB/s。主机全盘读的估时和固件自检的 ETA 用各自的口径。 [smartctl 手册](https://manpages.ubuntu.com/manpages/resolute/man8/smartctl.8.html) · [WD HC620 规格表](https://documents.westerndigital.com/content/dam/doc-library/en_us/assets/public/western-digital/product/data-center-drives/ultrastar-dc-hc600-series/data-sheet-ultrastar-dc-hc620.pdf)

**慢扫可以排到 T3 之前。** 它只要求七块盘装好并认齐，用不到 PMem、P4618 和 D4800X。想占用一段无人值守的时间时，T2 的 Memtest86+ 通过后就可以装盘、发起自检，扫描期间在同一个系统里跑 `t2-ddr4`。代价是扫描期间不能关机、重启或休眠，T3 和 NVMe 的步骤都要重启，等七盘全部扫完再做。

两条命令都不用带参数。脚本自己找出全部 14 TB、`host-managed` 的 SATA 整盘，正好七块才继续；数目不对时列出已找到的盘并停下。先留存一份启动前 SMART。

```bash
bash host/run-step.sh t4-hdd-status
```

输出末尾的 `[Self-test summary]` 每盘几行：普通区和顺序区的个数、总体健康、自检状态和剩余百分比、5/9/197/198/199 五项属性、最新一条自检记录、当前温度。五项依次是重映射扇区、通电小时数、待处理扇区、不可校正扇区和 SATA CRC 错误，行尾是原始值。完整的 `smartctl -x` 报告在它上面，也在日志里。

确认各盘没有正在运行的自检后发起七盘自检。

```bash
bash host/run-step.sh t4-hdd-start
```

脚本逐盘发 `smartctl -t long`，每盘回报预计完成时间，磁盘在后台并行扫描。任何一块盘已有自检在跑时，脚本拒绝再次发起，免得误敲这条命令把跑了一半的进度作废。要指定盘时，仍可在两条命令后面给七个整盘 by-id。

等待期间和最后一次分别重跑 `bash host/run-step.sh t4-hdd-status`。SMART 的非零状态也可能来自历史错误，需要读报告。

**判断扫完要看两处。** 状态行从 `Self-test routine in progress` 变成 `completed without error`，并且 `# 1` 这一行是 `Extended offline Completed without error`，它的小时数与同一块盘的 `9 Power_On_Hours` 相近。本机的盘在扫描期间不把正在跑的这一轮写进记录表，`# 1` 显示的仍是以前的记录，没有记录的盘则没有这一行。剩余百分比每 10% 变一次。

**本机 2026-12-11 18:41 发起。** 七块盘型号均为 `HSH721414ALE6M0`，`lsblk` 报 `512 / 4096`，是 512e 版本，[对后续的影响见 BIOS 手册](BIOS.md#认盘以后检查能否用于-dm-zoned)。七块盘都受理了命令，各自报的预计耗时是 1669–1774 分钟，最晚一块预计 12-13 00:15 完成。发起三分钟后的摘要里，看得到的六块盘健康均为 `PASSED`，重映射、待处理、不可校正和 CRC 四项都是 0，温度 26–27 °C，都在扫描中、剩余 90%；第一块盘的摘要没有拍到。这些数字读自现场照片。

**本机 2026-12-13 15:42 核对，七块全部通过。** 七块盘的状态行都是 `completed without error`，`# 1` 都是 `Extended offline Completed without error`，记录里的小时数是 27–30。健康均为 `PASSED`，重映射、待处理、不可校正和 CRC 四项都是 0，温度 21–25 °C。这些数字读自现场照片。

**本机 2026-12-26 装上 P4618 和 D4800X 后复查通过，`exit 0`。** 七块盘都在，每块都是 524 个普通区、51632 个顺序区，和 WD 手册的 524 个普通区一致。健康均为 `PASSED`，重映射、待处理、不可校正和 CRC 四项仍是 0，温度 24–27 °C。

**这批盘的通电计数被清零过，实际是用了四年多的盘。** 依据都来自当天的 `smartctl -x` 报告。

- **属性 9 和设备统计里的 `Power-on Hours` 都是 45–47 小时。** 这等于装进本机以来的时间，自检记录里的 27–30 小时也对得上。
- **旧的自检记录露了底。** 扫描前有四块盘留着以前的短自检记录，小时数是 9535、42373、48882 和 48883，远大于现在的计数。
- **主轴运转时间没有被清掉。** 设备统计里的 `Spindle Motor Power-on Hours` 七块盘是 38751–42475 小时，合 4.4–4.9 年。
- **写入量也在。** `Logical Sectors Written` 换算后每块 432–662 TB，是整盘容量的 31–47 倍，摊到每年不到 150 TB。WD 给这款盘标称的工作负载是每年 550 TB；读取量没有看。 [WD HC620 规格表第 1 页，经销商转存](https://cdn.blueally.com/hdstorageworks/datasheets/data-sheet-ultrastar-dc-hc620.pdf)

慢扫的结论不受影响，它是当下把整个盘面读了一遍。受影响的是历史：重映射等四项的 0 只代表清零之后。这批盘按老盘对待，每月一次扩展自检照常做；三盘 RAIDZ1 上不可再得的数据要另有一份。

要看这几项时，在最近一份状态日志里查：

```bash
cd ~/z8-burnin/steps
grep -Ei 'power.on.hours|sectors written' "$(ls -t t4-hdd-status* | head -1)"
```

测试期间保持供电、通风，关闭自动休眠，避免同时跑 HDD 压测。每盘验最新一条 Extended 为 `Completed without error`，用启动前后日志的通电小时、序号和状态确认是这次结果。关注新增重映射、待处理扇区、不可校正扇区，以及内核 I/O 错误。若新增 SATA CRC 错误或链路 reset，先复核线材、供电与端口；若自检因关机或 reset 中断，处理原因后补跑该盘。smartctl 对这种结局的说明是“被主机的硬复位或软复位打断”。 [smartmontools 源码 `ataprint.cpp`](https://github.com/smartmontools/smartmontools/blob/master/smartmontools/ataprint.cpp)无须在原始 HC620 上跑 `badblocks -w`，这类随机位置写入会遇到主机管理 SMR 的顺序写限制。正式安装的 scrub 校验池内已有数据的 checksum，裸盘慢扫查各盘自身的介质与自检结果。 [OpenZFS scrub](https://openzfs.github.io/openzfs-docs/man/master/8/zpool-scrub.8.html)

### 主机基线

七盘运行时复查当前网络。走有线时记录板载网口驱动和协商速率；仍用 AX210 过渡时复查 Wi-Fi，使用蓝牙时也查蓝牙控制器，并保存 `iwlwifi` 日志。确认重启可联网。主机保持独立，保存硬件、内核、RAS、SMART 与 SATA 对应表。P1000 为唯一显卡。

```bash
bash host/run-step.sh t4-inventory
```

七盘自检和主机基线通过后进 T5。**本机 2026-12-26 通过，`exit 0`。**

## T5. 算力坞 V100 与 PCIe 拷机

- T4 通过后，先在临时系统复核 T1 已装的 R580 和 P1000；T1 没装的按 [NVIDIA 显卡驱动安装步骤](INSTALL.md#安装并锁定-nvidia-显卡驱动) 补装。关机断电接坞。四卡可以一次接齐，先查连接再拷机；有卡认不出或报错时，再按单卡、每槽两卡逐级拆开查。脚本自己找出已接的 V100，保存压测前后的 ECC、温度、功耗、退休页和 PCIe 查询结果。提前在临时系统按 [CUDA 工具构建步骤](INSTALL.md#算力坞验收)准备 GPU Burn、P2P、NCCL 和 pinned DMA。每一轮都执行同一条 `bash host/run-step.sh t5-gpu-burn`，它压测当时接着的全部 V100：一张或两张各 15 分钟，四张 60 分钟。只压其中几张时，在后面加逗号分隔的 UUID。脚本记录前后的 ECC、温度、功耗和链路，结尾每张 V100 一行：所属 NUMA 节点、链路、GPU 和 HBM 的峰值温度、峰值功耗、不可纠正 ECC 错误数，链路应为 `Gen3 x8`；下面是这张卡到 CPU 各级端口的错误标志。GPU Burn 自己发现坏卡时仍以 0 退出，脚本改看它结尾的清单，有一张不是 `OK` 就报失败。**负载另有强制时限**：GPU Burn 靠自己的主进程计时，主进程死掉或终端卡住时，各卡会一直满载；脚本另起一个进程看着，主进程一死就结束负载，最迟在规定时长后 120 秒强制结束，并报失败。它运行中显示的 `temps` 混有 P1000 的读数，温度以 `nvidia-smi` 为准。机旁继续看泵、VRM/HBM 与接头热浸。GPU Burn 开跑就是满载，`-m` 只调显存占用，没有降载档，所以先跑负载较轻的 [`i3-cuda`](INSTALL.md#算力坞验收)，再拷机。开跑的头两分钟另开终端运行 `watch nvidia-smi`，温度一直上升不收敛就按 Ctrl+C，先查泵、水路里的气和冷头贴合。 [GPU Burn](https://github.com/wilicc/gpu-burn)
- 正常关机再换线。每次检查新增 Xid、AER、GPU ECC、PCIe 降宽，对照无坞基线核存储设备枚举。四卡通过后执行 [P2P/NCCL](INSTALL.md#算力坞验收)，再按 [pinned DMA 命令](PMEM.md#四卡-pinned-dma-验收) 验证双路 DDR4 交错下四卡能同时传输。然后做 1017 冒烟。

**本机 2026-12-26 四卡一次接齐，连接检查通过。** R580 是 580.196.07。四张 V100-SXM2-16GB 都是 PCIe x8，槽 2、槽 3 各两张，两两之间都是 `NV2`。`i3-cuda` 为 `exit 0`；照片里拍到的是最后一对，16 MiB all-reduce 为 35.7 GB/s，错误数 0。待机 23–26 °C、38–40 W。

### T5 末的 1017 推理冒烟

在 T5 开始时即可准备权重，约 232 GiB，下载时间单独安排。用临时 Xubuntu 的用户运行。编译和日志放 SanDisk 上的临时 Xubuntu，先用 `df -h / /var/lib` 核对剩余空间，再装 Docker 和下载 CUDA 构建镜像。模型权重直接写 T3 的正式模型卷。以下从 `z8-kit` 根目录执行；T3 已启用模型单元时用 `findmnt` 核验。若临时系统还未挂好模型卷，先执行 `sudo systemctl start z8-pmem-model.service`。

```bash
kit=$(realpath .)
sudo apt install docker.io git libgomp1 libssl3t64 numactl pipx
sudo systemctl enable --now docker.service
export PATH="$HOME/.local/bin:$PATH"
pipx install huggingface_hub
if findmnt -rn -M /srv/pmem-model -t xfs -O dax=always; then
    mkdir -p "$HOME/z8-smoke" && cd "$HOME/z8-smoke"
else
    printf 'Mount the PMem model volume before continuing.\n' >&2
fi
```

复制 [llama.cpp 主服务](../inference/README.md#llamacpp-v100-主服务) 中的编译、下载和启动命令，先完成下载，四卡硬件测试通过后再启动模型。`CUDA_VISIBLE_DEVICES` 和 `Z8_DRAM_INTERLEAVE` 用 T5、T3 记录的实值。用 `xfs_io -r -c 'fiemap -v' "$DS41_GGUF"` 记录首分片的 extent。另开终端执行下列命令，从仓库 `z8-kit` 根运行。若已切到 Xolotl，用 `--base http://127.0.0.1:8150/v1 --reasoning-effort none` 替换 `--usage`，以 Xolotl 服务日志记录生成速度。`--prompt-file` 可省略，冒烟用探针自带的短提示即可。

```bash
bash host/run-step.sh i6-probe --usage --repeats 1 --tools
```

先用 128K 单槽、f16 GPU KV 和 36 GiB GPU 专家缓存起服务，专家读进主机内存，加载为分钟级。显存不足时按[上下文降档](../inference/README.md#上下文降档与验收)操作并记录生效档。记录各卡显存、DDR4 页位置、首次填充、生成速度和工具往返；20 轮真实工具闭环在 I6 完成。工具往返成功且生成达到 5 tok/s 时通过推理冒烟。2–5 tok/s 可继续，I6 给一天处理该差距。两种引擎均无法加载或降档后仍低于 2 tok/s 时，在验机窗口内决定算力坞的去留。

## I7. 正式安装后的整机混合负载

按 [CPU 分核手册](CPU-PLACEMENT.md) 从每路 6 核起步，核启停时普通任务 CPU 集合的变化。随后以这套正式配置跑一次 8 小时混合负载，涵盖 Buck2 上传与回读、1017 的实际工具请求、SSH/RDP。主方案覆盖冷读和热读，全 XFS 回退覆盖其本地 CAS 写入与回读。默认单槽串行使用 harness。明确选用双槽且已通过 I6 时，才用两个并发 harness。全程要求无新增 Xid、AER、MCE、不可解释的 CE、SMART/NVMe 介质错误、ZFS 校验错误或 OOM。出现错误回到相关硬件阶段复现。

```bash
# 分开终端运行，日志落 P4618。先确认 log 与测试进程都能在当前用户运行。
nvidia-smi --query-gpu=timestamp,index,temperature.gpu,power.draw,pcie.link.gen.current,pcie.link.width.current --format=csv -l 5 > gpu.csv
iostat -xz 5 > iostat.log
# 主方案采四块裸冷盘的缓存水位。完成时 Ctrl+C，保留日志末尾的四盘最小值。
bash host/run-step.sh i5-cold-watermark
# 另在 z8data 已导入时监视归档池。
sudo zpool iostat -v z8data 5 > zpool-iostat.log
sudo journalctl -kf -o short-monotonic > kernel-follow.log
```

用 I5 确认的远程执行配置轮流执行 clean checkout 的 Buck2 目标和短增量构建，并保持指向本地 1017 的 OMP 工单或 `inference/probe.py` 回放。在开始与结束各执行一次 `bash host/run-step.sh i7-snapshot PID`，用实际推理 PID 替换 `PID`。脚本收集 slice、两路内存、PMem 页迁移和内核错误。如果主系统安装了 ipmctl，同时保存 `sudo ipmctl show -sensor`。记录四盘最低空闲缓存区数、构建完成时间、推理 p95 首字延迟和 decode 速度作为上线基线。
