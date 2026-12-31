# Z8 G4 上机操作顺序

适用 v2.22，主机 `jackywang-xubuntu-max`，登录 `jackywang`。按 **T1–T4 验主机 → T5 验算力坞 → I1–I7 安装与上线** 执行。每一步链接到实际操作命令。

## 0. 上电前

- **三星 Portable SSD T3 250 GB（Ventoy）**。现有多系统安装与救援盘。Ventoy 至少为 1.1.18，保留原分区和镜像。用原装的 USB 3.1 Gen2 线直接接主板背面的 USB 口；本机实测换用其他线时出现过 `Boot Device Not Found` 和 Live 启动卡在动画的情况，换回原装线后正常。F9 启动它后，T1 选 Xubuntu 26.04.1 Desktop ISO，T2/T3 选里面的 Memtest86+。I1 复用同一份 ISO，从 Ventoy 大数据分区读取 `z8/autoinstall.yaml`，之后还用它做救援。提前把仓库副本也存到该分区。 [准备安装配置](INSTALL.md#i12-生成安装配置并核身份)
- **SanDisk Ultra Fit CZ430 128 GB，可清空**。T1 把原来的安装介质改为可启动的临时 Xubuntu 系统，T1–T5 从它启动并保留工具、驱动和日志。I1 前拔下，保留验机系统和记录。
- **128 GB Samsung FIT**。I1 才接入和分区。FIT 存 EFI、`/boot`、救援工具和元信息备份，根 `/` 在 P4618 RAID0。 [FIT 分区及救援](FIT-RECOVERY.md)
- **BC711**。留作备用。
- **现场准备**。键盘接主机，显示器接 P1000，优先备好网线；用 AX210 过渡时接两根天线并备好 Wi-Fi 凭据。给容量相同的两只 U 盘贴上「SanDisk 验机」和「Samsung 引导」，给 HC620 数据线标 SATA0–6，给四根算力坞链路标槽号和分支。换盘、DIMM 或 PCIe 线前，先结束当前测试并正常关机，再切断相关设备的交流电。
- **记录位置**。采集到 SanDisk 临时系统的 `~/z8-burnin`，包括 PMem UUID、两份 PMem env、磁盘序列号和测试日志。T5 结束后将 SanDisk 拔下留存。命令中的 `host/…`、`storage/…` 都相对于仓库的 `z8-kit`。记下每轮实际的启动介质、`uname -r` 和 BIOS 版本。

## 在终端运行与取日志

从仓库的 `z8-kit` 目录运行 `bash host/run-step.sh --help` 查看可执行步骤。Live、SanDisk 和正式系统都用同一个入口。`GPU-REPLACE…`、磁盘 by-id 和节点号用上一步实测值填。脚本把执行过程、退出码和日志绝对路径同时显示在终端。

步骤脚本用 bash 运行，登录 shell 是 zsh 也一样。直接粘贴手册里带 `#` 注释的命令时，zsh 要先打开注释：在 `~/.zshrc` 里加一行 `setopt interactivecomments`。

默认写到 `~/z8-burnin/steps/`，每次运行生成新文件。Live 退出前按[挂载 Ventoy 与保存日志](INSTALL.md#挂载-ventoy-与保存-live-日志)把文件复制到三星 T3。后续排查时直接附上 `Log:` 后那份日志。压测或温度采样可在对应终端按 Ctrl+C 停止。

## 1. T1–T4 验主机

### T1 · CPU、F10 和联网

1. 每路装一颗 8269CY、散热器和内存风道。CPU0、CPU1 各在 **DIMM 1/3/5/8/10/12** 装六条 16 GiB DDR4。插槽 6 装 P1000 并接显示器，它要第二颗 CPU 在位才可用。板载网口优先接网线；需无线过渡时在槽 7 装 AX210 并接天线。槽 1–5 留空，SATA 盘和算力坞等到后续阶段。本机到货时 PMem、P4618、D4800X 和 AX210 已装好：PMem、P4618 和 D4800X 现已拆下，分别在 T3、T4 装回；槽 2/3 的两块直通板留在机内，不接坞。 [到货状态](BIOS.md#到货状态与首次-f10-实拍)
2. 首次 POST 后进 **F10**，记录 BIOS 与 ME，按手册判断是否需要更新。应用首装值：纯 UEFI、Secure Boot 关闭、AHCI、NUMA 开、SNC 关、HT/Turbo/VT-x/VT-d 开、槽 6 主显示。`1TB Memory Cap = Auto`，PCI Express 和 SATA 电源管理均设为 `Disable`，沿用到正式系统。到货值里要改四项：关 Fast Boot、关 PXE、关 SATA 的 RAID Mode、停用整个 sSATA Controller。保存后重新确认 POST 和 DDR4 容量。装系统前可先按 F2 用 HP 自带诊断跑 Processor、System Board 和 Memory Quick Check。 [HP 自带诊断](BURN-IN.md#hp-自带诊断) [F10 首装值](BIOS.md#f10-首装值) · [T1 固件](FIRMWARE.md#t1-hp-biosme-与-cpu-微码)
3. 按 **F9 → Ventoy UEFI → Xubuntu 26.04.1 Desktop → Try Xubuntu**。用板载有线或 AX210 过渡联网，核 DHCP、DNS 和 APT，按[挂载步骤](INSTALL.md#挂载-ventoy-与保存-live-日志)试读同一块 Ventoy 数据分区，再把 **SanDisk CZ430** 选作整盘安装目标。此时 FIT 先不接。按安装器提示拔下 Ventoy，从 SanDisk 冷启临时 Xubuntu，再确认能联网。 [Live 联网与 SanDisk 安装](BURN-IN.md#首次-live-联网与临时验机系统)
4. 在临时系统安装微码和诊断工具，并装好 R580 显卡驱动，重启后确认两颗 CPU、两个 DDR4 NUMA 节点。加全核负载前先把风扇最低转速设到 30、把两路功耗上限设到 165 W，再跑 60 秒看两路温度。先跑 30 分钟通用 CPU 压测，再跑 30 分钟 AVX-512 VNNI，保存 RAS、温度和满载频率。 [CPU 拷机命令](BURN-IN.md#cpu-拷机)

### T2 · 只测 DDR4

1. 保持 T1 的硬件。进 Memtest86+ 之前在 F10 关掉 Turbo，跑完再打开。Ventoy 盘上没有 Memtest86+ 时先按[拷机手册](BURN-IN.md#t2-只测-ddr4)从 Ubuntu 的包里拷一份 ISO 过去。F9 进 Ventoy，选 Memtest86+，完整地址范围、默认测试集、Rowhammer 关闭。第 1 pass 是快筛，累计 **4 个完整 pass**，保存零错误结果。
2. F9 换回 SanDisk 上的临时系统，先看 DDR4 容量、ECC/EDAC 计数，再做 **144 GiB、2 小时**交错压测。比较前后 CE/UE 和 MCE。发现新增错误或掉条，留在 T2 定位。两轮通过后才加 PMem。 [容量、温度监控及停测](BURN-IN.md#t2-只测-ddr4)

### T3 · 加 PMem，建并验证正式模型卷

1. 仍从 SanDisk 上的临时系统启动时，先装好 `ipmctl`、`ndctl`、`daxctl` 和 PMem 版 fio 所需工具。关机断电，DDR4 留在原位，每路在 **DIMM 2/4/6/7/9/11** 插六条 PMem 100。首次混插进 F10，看 12 条是否识别，并按手册临时解冻。这批模块带着原来的 Memory Mode 配置，首次开机时内存总量可能是 PMem 容量，属预期，先提交 goal 再做内存测试。 [PMem 的到货状态](BIOS.md#pmem-的到货状态) [T3 工具](PMEM.md#t3-准备工具) · [App Direct 第 1 步](PMEM.md#1-在-f10-查条并临时解冻)
2. 回 SanDisk，保存 `ipmctl` 盘点和固件状态。需要初始化时在 **Linux** 提交 App Direct goal，再重启回 SanDisk，确认两路健康 region 和无待应用 goal。随后从 Ventoy 选 Memtest86+ 跑满 **2 个 pass** 检查混插后的 DDR4，再回 SanDisk 做 PMem 测试。 [App Direct 第 2、3 步](PMEM.md#2-在-xubuntu-26041-记录现状并提交-goal) · [混插与专用压测](BURN-IN.md#t3-pmem-100app-direct-的专用检查)
3. 按 socket 划两个 **258 GiB fsdax** 和两个剩余 **devdax**。两个 fsdax 条带化，首次格式化为正式 XFS DAX 模型卷。先做 fsdax 文件与两个裸 devdax 的专用写读校验，再将 fsdax 测试文件的 SHA-256 存到 SanDisk 上的日志目录，正常关机、切 AC、回 SanDisk 挂载复核。删掉测试文件，再按 [T3 模型挂载服务](PMEM.md#交给启动服务)交给 systemd，供 I6 放模型。 [模型卷命令](PMEM.md#模型卷) · [PMem 测试命令](BURN-IN.md#t3-pmem-100app-direct-的专用检查)
4. 两个 devdax 的裸设备测试结束后才转 kmem。确认两路均为 online/Movable，逐路施压并核冷页下沉，按手册记录服务冷启动用时。保存两个按 socket 填好的 `pmem-model.env`、`pmem-kmem.env`，另记原始四个 namespace UUID、DDR4 节点编号和两路慢节点。I4 会复用这四个 namespace 以及模型卷。 [kmem 上线](PMEM.md#剩余-pmem-转-kmem) · [冷启计时](PMEM.md#t3-记录-kmem-冷启动时间) · [逐路下沉](PMEM.md#核实每路-ddr4-的冷页去向)

### T4 · 加存储，先验裸设备

1. 断电装槽 1 的 P4618 和槽 4 的 D4800X，槽 5 留空，从 SanDisk 上的临时系统启动。执行 `t4-nvme`，验 P4618 的 Gen3 x8 上行、两个 Gen3 x4 下行，且两个独立的约 3.2 TB NVMe 端点都在，D4800X 为 Gen3 x4。逐端点做固件盘点、SMART 和只读负载。 [P4618 链路](BURN-IN.md#p4618-链路与双控制器) · [NVMe 与 SATA 检查](BURN-IN.md#nvme-健康与-sata-枚举)
2. 按 **1 → 4 → 7** 块 HC620 分批冷启。SATA0–3（冷库）接原生位，SATA4–6（ZFS）接双光驱位三盘笼，SATA7 接薄光驱。每种配置按 BIOS 手册冷启，核盘和链路。保存 SATA0–6 对应的序列号及 ATA 整盘 by-id，逐盘确认 SATA、512e、`host-managed` 和 zone 类型。 [SATA 接线与起转](BIOS.md#先确认系统认盘)
3. 七盘全部稳定后，各发一次 SMART Extended。七块盘各自扫描，保持供电、通风和禁止自动休眠，等最后完成的盘。核每盘最新自检均为 `Completed without error`。此时仍在验裸盘。D4800X 分区、dm-zoned 初始化、建池和 scrub 全在 I4。 [七盘慢扫命令](BURN-IN.md#七块-hc620-并行慢扫)
4. 保存无坞主机清单和日志。抄 D4800X 的整盘 NVMe by-id。主机和七盘完成验收后才接坞。 [主机基线](BURN-IN.md#主机基线)

## 2. T5 验算力坞

1. 保持坞断开，复核 T1 已在临时 Xubuntu 装好的 R580 和 P1000 枚举，并在 SanDisk 上[准备 CUDA 验机工具](INSTALL.md#算力坞验收)。按 [R580 包与安装模拟](INSTALL.md#安装并锁定-nvidia-显卡驱动) 操作。关机断电，按 [槽位表](BIOS.md#板上槽位) 接槽 2/3 的 x8/x8 直通板。按底板供电方式确认坞的端点、电源和冷却能在主机 POST 时就绪，核四套水路和泵。若坞为独立手动供电，第一轮上机前核供应商启停顺序并记录。
2. 四卡一次接齐，先核四张都在、各为 x8、两两为 NVLink，再拷机。有问题时按 **单卡 → 每槽两卡** 拆开查，单卡、同槽双卡各跑 15 分钟 GPU Burn。每轮保存 GPU UUID、BDF、NUMA 归属和负载下 PCIe 速率/宽度。四卡再测六对 NVLink P2P、NCCL、四卡 1 小时 GPU Burn 和交错 DDR4 的 pinned H→D。检查新增 Xid、AER、ECC，并与 T4 比对存储枚举。 [T5 拷机](BURN-IN.md#t5-算力坞-v100-与-pcie-拷机) · [CUDA/NCCL](INSTALL.md#算力坞验收) · [pinned DMA](PMEM.md#四卡-pinned-dma-验收)
3. 插上 FIT 和 Ventoy 盘，执行 `bash host/run-step.sh i1-prepare`，把填好的安装配置和 `z8-kit` 存进 Ventoy 盘。 [I1.2](INSTALL.md#i12-生成安装配置并核身份)
4. 把保存在其他目录的验机记录一起收进 SanDisk 的 `~/z8-burnin`，确认日志、磁盘清单及两份 PMem env 都可读。正常关机，拔下并留存 SanDisk，I1 安装期间用不到它。

## 3. I1–I7 正式安装与上线

### I1 · 正式系统

1. T5 已关机并拔下 SanDisk，其余部件照接，V100、HC620 和 D4800X 都不用拆。USB 只接三星 T3（Ventoy）和三星 FIT。
2. **F9 → Ventoy UEFI → Xubuntu Desktop → Try Xubuntu**。接板载有线，或用 AX210 过渡联网，从 Ventoy 盘上的 `z8/z8-kit` 执行 `i1-install`，打开桌面安装器导入 `autoinstall.yaml`。核对列出的三块盘后输入 `ERASE` 放行，再在 GUI 确认写盘。安装器在 FIT 上创建 EFI 和 `/boot`，并在 P4618 上建 RAID0/XFS 根。
3. 安装器完成并关机后拔掉 **Ventoy**，从 FIT 启动正式 Xubuntu Desktop。T1 装在 SanDisk 上的功耗上限不会带过来，加任何全核负载之前先在正式系统[重装一次](INSTALL.md#首启后先装-cpu-功耗上限)。再跑 `i1-setup` 装基础包、定稿 fstab 和 Dracut，重启后跑 `i1-boot` 核对。插上 Ventoy 跑 `i1-recovery`，备好 [FIT 救援入口](FIT-RECOVERY.md#i1-备好本机救援入口)和首份备份，再做 FIT 冷启和只读救援演练，并[取一份机器外备份](FIT-RECOVERY.md#每个阶段留一份到另一台机器)。 [I1 详细命令](INSTALL.md#i1-安装-xubuntu-26041)

### I2 · 远程登录

优先设板载有线开机联网，用对应 MAC 做 DHCP 保留；没有网线时暂用 AX210，并先加 [`iommu=pt`](INSTALL.md#关机或重启卡住)，验 SSH 公钥与 tmux，再装 Tailscale 供外出时连接。重启停在本机登录画面，从另一台机器确认可以 SSH。跑 `i2-xrdp`，再从另一台机器用 RDP 客户端登录独立的 Xfce 会话。完成后记录实际主机地址与客户端 Host 项。 [SSH、Tailscale 与 xrdp](../remote/README.md)

### I3 · 驱动、串流与 V100 复测

四张 V100 保持接好。装正式系统的 R580，重启核 ABI、驱动与 SSH。跑 `i3-sunshine`，用 P1000 的本机 X11 桌面验 Sunshine/Moonlight 和编码会话。用 T5 的 UUID 对照四卡，从 SanDisk 复制 [T5 的 CUDA 验机工具](INSTALL.md#算力坞验收)，快速复测 CUDA/NCCL 和 NVLink。 [R580 安装](INSTALL.md#安装并锁定-nvidia-显卡驱动) · [Sunshine](../remote/README.md#sunshine)

### I4 · PMem 复用与建数据池

1. 跑 `i4-pmem`，重启后跑 `t3-kmem`，确认 `/srv/pmem-model` 挂为 XFS DAX、两个 kmem 节点上线。PMem 已有的 goal、namespace 和 XFS 直接沿用。 [正式系统恢复 PMem](PMEM.md#i4-在正式系统复用-pmem)
2. 跑 `bash host/run-step.sh i4-disks`，对照八块盘的表，输入 `ERASE`。它清空 D4800X 和七块 HC620 并建好全部分区、映射、ZFS 池和冷分片。`exit 0` 后重启，跑 `i4-status`。 [I4 磁盘](../storage/README.md#1-一步建好)
3. 仅在全新冷库首次初始化索引前跑 `bash host/run-step.sh i4-cold-aging "$HOME/z8-burnin"`，看四盘的持续写速是否正常，再清零 32 个索引并启用分片。交错覆盖 `i4-cold-interleaved` 可选。旧库复用或换盘走恢复流程。另对三盘 ZFS 做同步写和 scrub。编译缓存固定放硬盘，四块冷盘都不可用时才用全 XFS 回退。I4 配好并重启正常后运行 `sudo z8-recovery-backup --refresh-boot`（`i4-pmem` 改过启动参数，FIT 上的校验值要跟着更新），并[取一份机器外备份](FIT-RECOVERY.md#每个阶段留一份到另一台机器)。 [I4 覆写和 scrub](../storage/README.md#冷库连续覆写) · [全 XFS 回退](../buildbarn/README.md#全-xfs-回退)

### I5 · Buildbarn 与 Buck2

先跑 `bash host/run-step.sh i5-setup`，它装 Docker、构建并下载镜像、分 CPU，启动缓存、调度器和 Linux worker，并启用冷盘自检与取证定时器。再跑 `bash host/run-step.sh i5-buck2`，它装 Buck2，在 worker 上编译一个小程序，再从另一棵工作树命中缓存。两步在 2026-12-29 的正式系统上都以 exit 0 结束，第二棵工作树命中缓存。首次全量构建时按 [I5.3](../storage/README.md#i53-损坏对象和定时扫描) 记录四盘水位。然后接 mini、Mac，验证 Linux 与 Darwin 各有一个实际构建。使用全 XFS 回退时，从其独立目录和 Compose 项目启动。I5 验完运行 `sudo z8-recovery-backup` 并[取一份机器外备份](FIT-RECOVERY.md#每个阶段留一份到另一台机器)。 [I5 部署顺序](../storage/README.md#5-i5-交给-buildbarn) · [CPU 分核](CPU-PLACEMENT.md#生成并安装) · [Buck2 客户端](../buildbarn/README.md#buck2-客户端) · [mini 与 Mac](../buildbarn/EDGE.md)

### I6 · 正式推理和 CLI

**目标模型改为 DeepSeek-V4.1-Flash-1214，先实测 Maya 引擎。** 跑 `bash host/run-step.sh i6-maya-all`，它把下面几步连同多人压测一次跑完，中间不需要人，SSH 断了也接着跑。分开跑时，先跑 `bash host/run-step.sh i6-maya-setup`，它装 Ubuntu 自带的 CUDA 12.4 工具包，取 Maya v1.2.45，编译 V100 版引擎，把 Maya-M 量化（338 GB）下载到 PMem 模型卷并校验。中断后重跑同一条命令即可续传。再跑 `bash host/run-step.sh i6-maya-bench` 测速，它同时记下模型内存落在 DDR4 还是 PMem。然后跑 `bash host/run-step.sh i6-maya-calibrate` 让 Maya 自己调分卡方式和 CPU 线程数，再测一次。2026-12-31 跑过一遍：前四步通过，单路约 45 tok/s，模型内存全在 DDR4；4 个 Agent 压 2 个槽过载。之后单独跑 `bash host/run-step.sh i6-maya-load` 对比 4 个槽与会话保留：会话保留把吞吐提到 7 倍，但 4 个 Agent 仍过载，瓶颈是读提示词。`bash host/run-step.sh i6-maya-read` 试过 Maya 的两个读入设置，带两个变量的 `i6-maya-calibrate` 试过层内拆，都没有收益。服务按 4 个槽加会话保留、其余默认来定，下面一段是 1017 与 llama.cpp 的旧流程，留作备用。 [1214 实测](../inference/README.md#1214-实测maya)

先验证模型卷来源与 DAX，把权重目录的属主设为 `jackywang`，再下载权重。在正式系统工作目录准备 llama.cpp 与 CUDA 用户态库，手动起服务跑探针和真实 harness 的 20 回合工具闭环。默认单槽 128K，显存不足按手册降档。只有明确需要并发才另验双槽。通过后写正式服务环境，使用 `z8-infer.service`，检查 API 真正就绪。各 harness 分别开工作树和 tmux；OMP/Pi/DSH 的官网 API 配置可独立验证。 [推理放行](../inference/README.md#i6-推理放行) · [启动服务](CPU-PLACEMENT.md#启停本地模型) · [CLI 与 DeepSeek API](../harness/README.md)

### I7 · 冷启、混合负载与交付

冷启后从另一台机器确认 SSH、存储和远程显示恢复。采用全 XFS 回退时，按 [I5 回退命令](../buildbarn/README.md#全-xfs-回退)启动相应 Compose 项目。手动启动 `z8-infer.service`，检查 API 就绪，再验证推理启停时普通任务的 CPU 集合变化，再用 I5 的 Buck2 与 I6 的推理档跑 **8 小时**混合负载。留存构建时间、首字延迟、decode、各盘和硬件错误增量、NUMA/PMem 计数及 `i5-cold-watermark` 记录的四盘最低空闲 cache 区数。完成后运行 `sudo z8-recovery-backup`，并[取一份机器外备份](FIT-RECOVERY.md#每个阶段留一份到另一台机器)，解除正式安装时的临时包 hold。 [I7 命令](BURN-IN.md#i7-正式安装后的整机混合负载) · [内核与驱动维护](INSTALL.md#固定-ga-轨道并试启新内核)
