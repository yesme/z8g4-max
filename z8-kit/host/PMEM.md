# App Direct 与 NUMA 配置

## T3 准备工具

**验机和正式系统都用 Xubuntu 26.04.1 amd64。** 验机用装在 SanDisk U 盘上的临时系统，重启后工具和日志还在。普通 Live 也能跑下面的安装命令，重启后需重新装工具。Live 镜像有 `dmsetup` 和 `jq`，缺 `ipmctl`、`ndctl`、`daxctl`、`fio`、`rasdaemon` 和 `stressapptest`。26.04 官方源提供后五个包；`ipmctl` 从 Canonical 的官方归档取三份同版 `.deb`，其余依赖由 26.04 APT 解析。软件源继续使用 26.04（`resolute`）。 [Xubuntu 26.04.1 官方 manifest](https://cdimage.ubuntu.com/xubuntu/releases/26.04/release/xubuntu-26.04.1-desktop-amd64.manifest) · [Ubuntu ipmctl 包索引](https://packages.ubuntu.com/ipmctl) · [Canonical 官方归档](https://archive.ubuntu.com/ubuntu/pool/universe/i/ipmctl/)

```bash
bash host/run-step.sh t3-tools
```

这一步先装 26.04 源里的包，再从 Canonical 归档下载三份 `ipmctl` 03.00.00.0485-1build1 的 `.deb`，逐个核对 SHA-256，三份都对才安装；校验值写在脚本里。`apt` 安装前会列出要新增的依赖并等确认，新增依赖应来自 26.04，包括 `libndctl6` 和 `libdaxctl1`。最后打印 `ipmctl version`，并列出 fio 的 `libpmem` 和 `dev-dax` 两个引擎。下载地址和三个校验值在 2026-12-13 重新下载核对过。

已在 Ubuntu 26.04 amd64 用户空间验证 APT 模拟通过，并用 26.04 的运行库成功执行 `ipmctl version`，输出 `03.00.00.0485-1build1`。已查 Ubuntu `7.0.0-43-generic` 的构建配置，包含 `CONFIG_ACPI_NFIT=m`、`CONFIG_LIBNVDIMM=y`、`CONFIG_BLK_DEV_PMEM=m`、`CONFIG_FS_DAX=y` 和 `CONFIG_DEV_DAX_KMEM=m`。26.04 的 `fio 3.41-2` 包含两个 PMDK 引擎。上机从 Z8 原生启动，按下面步骤确认 `show -dimm` 能识别 12 条模块。 [Ubuntu 26.04 ndctl](https://packages.ubuntu.com/en/resolute/ndctl) · [Ubuntu 26.04 fio](https://packages.ubuntu.com/resolute/fio)

## T3 配置 App Direct

顺序是 **F10 确认硬件和临时解冻 → Linux 提交 goal → 重启由 BIOS 应用 → Linux 用 ndctl 切空间**。`goal` 是下一次启动要执行的 PMem 容量分配请求。这里把 PMem 全部配置成 App Direct，后面再决定哪块用于文件卷、哪块交给 kmem。

### 每路容量上限

HP 对 Z8 G4 的 App Direct 混插按每颗 CPU 下的 **DDR4 + PMem DIMM 总容量**核算。HP 列出的基础档是每路 1 TiB，M 档每路 2 TiB。BIOS 先映射 App Direct，Linux 才能将其中的 `devdax` 范围转为 `system-ram`。用作 `fsdax` 和用作 kmem 的容量都计入这次固件映射。Intel Memory Mode 的口径是只计 PMem，因为 DDR4 在该模式下做硬件缓存。 [HP Optane 白皮书，第 5–6 页](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=5) · [Ubuntu 26.04 daxctl 手册](https://manpages.ubuntu.com/manpages/resolute/man1/daxctl-reconfigure-device.1.html)

| 单路标称配置 | DDR4 | PMem | App Direct 合计 |
|---|---:|---:|---:|
| 本机首装 | 6×16 GiB | 6×128 GiB | 864 GiB |
| DDR4 扩容候选 | 6×32 GiB | 6×128 GiB | 960 GiB，距 1 TiB 还有 64 GiB |
| 512 GiB PMem 满插 | 6×32 GiB | 6×512 GiB | 3,264 GiB，超出 HP 公布的基础档和 M 档 |

8269CY 是 OEM 料号，具体 SKU 上限留待实机读取。阿里云公开了使用 8269CY、整机 384 GiB DDR4 + 1,536 GiB PMem 的实例，对称分摊相当于每路 960 GiB。HP 的 Z8 G4 清单列出了单条 128 GiB 的 App Direct 选项，未列出单条 512 GiB。32 GiB DDR4 扩容候选仍用 ECC RDIMM，沿用六个 DRAM 槽，换条后重跑 T2 和 T3。 [阿里云 ebmre6p 规格](https://www.alibabacloud.com/help/en/ecs/user-guide/elastic-bare-metal-server-overview#:~:text=Ebmre6p%3A%20Persistent%20memory) · [HP Z8 G4 QuickSpecs，第 15、21 页](https://h30434.www3.hp.com/psg/attachments/psg/Business-PC-Workstation-POS/44704/1/Z8%20G4%20Quickspecs%20v67.pdf#page=15)

### 1. 在 F10 查条并临时解冻

DDR4-only 测试通过后断电，把 12 条 PMem 插进空槽。第一次混插 POST 时按 F10。本机这批模块的料号和原配置见 [PMem 的到货状态](BIOS.md#pmem-的到货状态)。这个流程由 Xubuntu 的 `ipmctl` 提交 App Direct goal，F10 这次做以下两步。

1. 进 `Advanced → NVDIMM Management`，核两路各六条及其固件、当前状态。`NVDIMM Configuration` 保持原值，跳过 `Apply NVDIMM Configuration`。该菜单的 `Volatile Memory` 对应 Intel Memory Mode，`Persistent Memory with BTT` 对应扇区模式。本机需要后续在 Linux 划 `fsdax` 和 `devdax`。
2. 进 `Security → NVDIMM Security Freeze`，把 `Unfreeze NVDIMMs for this number of boot sequences` 暂设为 **`5`**。按 F10 保存退出。这个开关给 `ipmctl` 配置留出五次启动的窗口。二手模块若处于 `Locked`，还需原解锁方式。

[HP F10 NVDIMM 配置](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=8) · [HP Linux 配置步骤](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=11)

### 2. 在 Xubuntu 26.04.1 记录现状并提交 goal

从 F9 启动 SanDisk 上的临时 Xubuntu 26.04.1，打开终端。工具还没装时，先确认有线或 AX210 过渡联网并执行 [T3 准备工具](#t3-准备工具)。运行下面的只读盘点，输出同时显示在终端并保存到 `~/z8-burnin/pmem-before.log`。

```bash
bash host/run-step.sh t3-before
```

这一步依次执行 `ipmctl show` 的 `-socket`、`-topology`、`-dimm`、`-dimm -firmware`、`-memoryresources`、`-region`、`-a -goal` 和 `ndctl list -N`。

若 F10 识别 12 条而 `show -dimm` 识别不全，用 `sudo journalctl -k -b -g 'NFIT|nvdimm|pmem|dax'` 查固件表和内核枚举，再核 F10 解冻状态。仍不齐时先记录实际 DIMM 和 ACPI NFIT 错误，处理后在同版临时系统重新检查。

`ipmctl` 上游说明列有一个已知问题：部分面向 100 系列的平台不生成 ACPI PMTT 表，2.x 的 `show -dimm`、`show -topology`、`show -memoryresources` 和 `create -goal` 会失败，加 `-v` 可见取不到 PMTT 表的提示。本机的 03.00.00.0485 实测不受影响：2026-12-13 的 `t3-before` 里这几条命令都正常返回。别的机器遇到时按下面的次序退。一是用 HP 提供的 1.x 工具：SoftPaq SP113618 里有 `ipmctl.efi` 01.00.00.3515，放到 UEFI Shell 启动 U 盘上，F9 进 Shell 后执行 `ipmctl.efi create -goal persistentmemorytype=appdirect`，校验值和 U 盘做法见 [固件手册](FIRMWARE.md#t3-pmem-100)。二是在 F10 的 `Advanced → NVDIMM Management → NVDIMM Configuration` 选 `Persistent Memory with BTT` 并 Apply，由固件建立 region；F10 会同时建 namespace，回 Linux 用 `ndctl destroy-namespace` 删掉，再按本手册切分。三是按上游 `master_1_0` 分支自行构建 Linux 版 1.x。`ndctl` 和 `daxctl` 不依赖这张表。 UEFI Shell U 盘的做法：FAT32 U 盘上建 `\EFI\Boot\`，放入改名为 `bootx64.EFI` 的 EDK2 `Shell.efi`，再把 `ipmctl.efi` 拷到 U 盘。 [ipmctl 已知问题](https://github.com/intel/ipmctl#workarounds) · [HP 白皮书的 UEFI Shell 步骤](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=13)

在日志里找 `show -socket` 的两行 `SocketID`。`MappedMemoryLimit` 是固件报告的该 CPU SKU 可映射容量上限，`TotalMappedMemory` 是这次开机已映射的容量。按工具显示直接抄，暂未分配 App Direct 时后者可能偏小。`show -dimm` 应列两路各 6 条可管理的 PMem。`show -region` 列固件已配置的 App Direct 地址范围，空白模块可没有 region。`show -goal` 查有无上次留下的待应用请求，`ndctl list -N` 查有无 Linux 已使用的 namespace。模块原先处于 Memory Mode 时，`show -memoryresources` 的 MemoryCapacity 不为 0、没有 region，`free -h` 的总量远大于 192 GiB，下面的 goal 会把全部容量改成 App Direct。个别模块没有参与原配置时，用 `sudo ipmctl show -a -dimm` 看它的 HealthState、LockState、ManageabilityState 和 ConfigurationStatus，状态正常才纳入 goal。若 `show -socket` 未返回上限，记录实机 BIOS 版本和原输出。 [ipmctl show -socket](https://docs.pmem.io/ipmctl-user-guide/module-discovery/show-socket) · [ipmctl show -goal](https://docs.pmem.io/ipmctl-user-guide/provisioning/show-memory-allocation-goal)

**本机 2026-12-13 的盘点结果。** 两路的 `MappedMemoryLimit` 都是 1024 GiB，`TotalMappedMemory` 为 755 和 756 GiB。12 条模块都是 `Healthy`、`LockState=Disabled`，每条 126.4 GiB。当前是 Memory Mode：Volatile 1512 GiB，App Direct 0，没有 region，没有 namespace。`show -goal` 列出 `0x1111` 上一条状态为 `New` 的 Memory Mode 请求，来历不明。当时的内核是 `7.0.0-48-generic`。

**有旧 goal 要先删。** 同一路上已有 goal 时 `create -goal` 会拒绝，提示 `PMem modules on one or more sockets already have a configured goal. Delete this existing goal before creating a new one.`。`delete -goal` 只删除 BIOS 还没执行的请求，不动现有配置。本机执行 `sudo ipmctl delete -goal -dimm 0x1111`，返回 `Success`。两种料号混插没有触发 `ipmctl` 的混料拦截。 [ipmctl delete -goal](https://docs.pmem.io/ipmctl-user-guide/provisioning/delete-memory-allocation-goal)

先按 [T3 固件判定](FIRMWARE.md#t3-pmem-100) 处理该批模块；若刷过，冷启后再采一次现状。已有两路正确的 App Direct region 时直接去第 3 步核对。发现旧 namespace 时，先确认旧配置和数据处置。对可初始化的 12 条执行下面的 **`create -goal`**。在终端核预览确实列出两路各 6 条，再输入 `y`。

```bash
bash host/run-step.sh t3-goal
```

这一步执行 `sudo ipmctl create -goal MemoryMode=0 PersistentMemoryType=AppDirect`，预览和确认提示直接显示在终端，随后执行 `sudo ipmctl show -a -goal` 并记入日志。

`MemoryMode=0` 表示 PMem 的 0% 用作 Intel Memory Mode，DDR4 仍是主内存。`AppDirect` 请求让每路的六条 PMem 做硬件交错。`show -a -goal` 要看到 `Status: New`，即请求已提交、等 BIOS 执行。此时在终端运行 `sudo reboot`，从 F9 回 SanDisk 上的临时系统。启动期间 BIOS 应用 goal，无需到 F10 再点 Apply。从 Memory Mode 改过来时内存总量会降到 192 GiB，POST 按 `Prompt on Memory Size Change` 提示确认。 [ipmctl create -goal](https://docs.pmem.io/ipmctl-user-guide/provisioning/create-memory-allocation-goal) · [HP Linux 配置，第 11 页](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=11)

### 3. 重启回 Xubuntu，核对生效再切 namespace

```bash
bash host/run-step.sh t3-after
```

这一步执行 `ipmctl show` 的 `-a -goal`、`-socket`、`-memoryresources`、`-region` 和 `ipmctl start -diagnostic`，保存到 `~/z8-burnin/pmem-after.log`，随后执行 `ndctl list` 的 `-Ruv`、`-N` 和 `-RMC`。

成功时同时满足两项。`show -goal` 无待处理请求，`show -region` 有两路状态健康的 App Direct 区域。每路装入标称 768 GiB，HP 给出的模块报告容量约少 2%，region 还受对齐影响。两边容量应相近，并与 `show -memoryresources` 的整机 App Direct 总量相符。若 goal 仍为 `New` 或显示 `Failed`，或只看到一边，先保存日志、检查 F10、DIMM、锁状态和固件，待修复后再切 namespace。把 `pmem-before.log` 和 `pmem-after.log` 一并留存。接着从 F9 进 Ventoy，选 Memtest86+ 做混插后的一个完整 pass，再回到 SanDisk 上的临时系统，确认两路 region 仍在，继续切 namespace。 [HP Z8 G4 QuickSpecs，第 15 页](https://h30434.www3.hp.com/psg/attachments/psg/Business-PC-Workstation-POS/44704/1/Z8%20G4%20Quickspecs%20v67.pdf#page=15)

**本机 2026-12-13 的结果：CPU0 生效，CPU1 没有生效。T3 停在这里，等 CPU1-DIMM4 那条模块处理完。**

- **CPU0。** 一个 756 GiB 的 App Direct region，`Healthy`；`ndctl` 里是 `region0`，`numa_node` 0，`target_node` 2，还没有 namespace。
- **CPU1。** `show -a -goal` 只剩 `0x1111` 一条，`Status=New`，即 BIOS 没有处理它的请求。`ipmctl start -diagnostic` 的 Config 项 `Failed`：`0x1001`、`0x1011`、`0x1021`、`0x1101`、`0x1121` 报 `BIOS could not apply the configuration goal`，附 `COUT table status: (2 [CIN_MISSING_IN_ONE_OR_MORE_PMEM_MODULES])` 和 `Interleave change table 1 status: (9)`；`0x1111` 报 `is not configured`。Quick、Security、FW 三项都是 `Ok`。六条做一个交错集，BIOS 缺一条的配置输入就整组拒绝。
- **POST。** 先弹 `NVDimm Management Driver Returned An Error`，正文是 `NVDIMMs are present with inaccessible capacity. They may need to be reconfigured.`；HP 白皮书对这句的解释是硬件容量没有全部可用，处理办法是重新配置。随后的警告列表见 [验机手册的本机记录](BURN-IN.md#t3-pmem-100app-direct-的专用检查)。 [HP 白皮书，第 19 页](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=19)
- **清配置没有用。** 执行 `sudo ipmctl delete -dimm 0x1111 -pcd Config`，再 `t3-goal`、重启，结果和上面完全相同。
- **`0x1111` 是另一版硬件。** `ipmctl show -a -dimm` 逐项对比 `0x1111` 和同路的 `0x1101`：

  | | `0x1111`（CPU1-DIMM4） | `0x1101`（CPU1-DIMM6） |
  |---|---|---|
  | `PartNumber` | `NMA1XXD128GQS` | `NMA1XBD128GQS` |
  | `SubsystemRevisionID` | `0x0016` | `0x0018` |
  | `ManufacturingDate` | 18-20 | 18-34 |
  | `ConfigurationStatus` | `Not configured` | `Failed - Bad configuration` |

  `ControllerRevisionID`、`FWAPIVersion`、`ModesSupported`、`SecurityCapabilities` 两条相同，固件都是 5446。其余十条的 `SubsystemRevisionID` 待核：`sudo ipmctl show -d SubsystemRevisionID -dimm`。
- **判断。** 从装上那天起 BIOS 只在这一条上报警告，从不处理它的配置请求，刷固件和清配置都不改变。推断是 BIOS 不接受这一版硬件参与配置；警告码的含义没有查到，槽位故障还没有排除。
- **决定：等替换件，验机整体暂停。** 等一条 `NMA1XBD128GQS` 换回来，预计 2026-12-19 前后到。2026-12-15 定下到货前不再推进，T4 余下的 NVMe 部分和 T5 也留到之后。CPU1 的 PMem 保持未配置，期间开机仍要在警告屏按 Enter。
- **到货后从这里接着做。** 关机断电，把 CPU1-DIMM4 换成新条。开机看 `89-2` 是否消失，进 F10 把解冻次数重新设为 5。回临时系统跑 `t3-before`：新条的固件不是 `01.02.00.5446` 就先按[固件手册](FIRMWARE.md#t3-pmem-100)在 F10 刷到一致，`show -goal` 列出旧请求就先删。然后 `t3-goal`、重启、`t3-after`，两路各有一个约 756 GiB 的健康 region 再切 namespace。
- **替换前可做的验证。** 关机断电，把 CPU1 的 DIMM4 和 DIMM6 两条 PMem 对调，开机看警告报在哪个槽。跟着模块走，问题在模块；留在 DIMM4，就查槽位，换模块没有用。
- **没有采用的退路：拔掉它，CPU1 用五条。** `ipmctl` 的默认交错表只有 6、4、3、2、1 条这几种宽度，每次取能匹配的最宽一组。缺 `0x1111` 时预期得到两个 region：`0x1001`、`0x1021`、`0x1101`、`0x1121` 四条一组约 504 GiB，`0x1011` 单独约 126 GiB。这是按源码推出的预期，本机没有试；BIOS 把模块判为 population violation 时，交错的 goal 不会纳入它们。 [ipmctl 默认交错表](https://github.com/intel/ipmctl/blob/v03.00.00.0485/DcpmPkg/driver/Utils/ProcessorAndTopologyInfo.c) · [选组逻辑](https://github.com/intel/ipmctl/blob/v03.00.00.0485/DcpmPkg/driver/Utils/Interleave.c)
- **布局只有两种。** `PersistentMemoryType` 只有 `AppDirect`（一路上尽量宽地交错）和 `AppDirectNotInterleaved`（每条单独一个 region），不能指定“两条一组加四条一组”。模型卷和 kmem 都从六条交错的 region 里切，读写摊到六条、六个通道，以后改大小只动 `ndctl`。
- **不能只配五条。** `create -goal -dimm` 的模块列表必须覆盖该 socket 的全部模块，或覆盖全部未配置的模块；另两种情形只适用于 100% Memory Mode 和不交错的 App Direct。那一条留在槽里，CPU1 就配不成交错的 App Direct。 [ipmctl create -goal](https://docs.pmem.io/ipmctl-user-guide/provisioning/create-memory-allocation-goal)

region 是 BIOS 划出来的一大段空间，namespace 是 Linux 在这段空间里切出的一块。用 `ipmctl show -region` 的 `SocketID` 和 `ndctl` 的映射信息区分两个 socket，抄下各自的 region ID。新装每路取 258 GiB，能整除 12 MiB，也能整除 2 GiB。Linux 7.0 裸机通常选 2 GiB 热插拔块，但架构代码还看物理地址、固件建议或覆盖值；以 sysfs 为准。namespace 长度对齐只有在起点也对齐时才保证下一个边界对齐，devdax 自身数据偏移还可能改变实际映射。看每个 region 的对齐要求和 `available_size`，以实机返回为准。已有 namespace 时先核用途，切勿重复创建。 [ndctl 参数与对齐](https://docs.pmem.io/ndctl-user-guide/ndctl-man-pages/ndctl-create-namespace)

```bash
bash host/run-step.sh t3-namespaces region0 region1
```

两个参数换成上面实际看到的 region ID，先写 socket 0 的，再写 socket 1 的。这一步在每个 region 上先建 258 GiB 的 `fsdax`（`--align=2M --map=dev`，名称 `z8-model0`、`z8-model1`），再把剩余空间建成 `devdax`（`--align=2M`，名称 `z8-tier0`、`z8-tier1`），最后执行 `ndctl list -RNXu`。

预期两个 fsdax 块设备（`/dev/pmemX[.Y]`）给模型卷，两个 devdax 字符设备（`/dev/daxX.Y`）先跑 fio，之后才转 kmem。以输出为准记录四个 namespace UUID、容量、所属 socket。全部验证后恢复原 NVDIMM Freeze 策略。正式系统使用相同 UUID 恢复挂载和 kmem，已有 goal、namespace 和文件系统可直接复用。

两路按同样的方式划分。每路 258 GiB 给 fsdax，region 剩余约 498 GiB 给 devdax，再转 kmem。保留 devdax 的 `map=dev`，避免启动时先从 DDR4 占用每路近 8 GiB。

| 物理插槽 | 每路 DDR4 | 每路的 fsdax namespace | 每路的 devdax namespace |
|---|---:|---|---|
| CPU0 | 96 GiB | 258 GiB，模型卷条带成员 | 剩余约 500 GiB，上线为 CPU0 附近的慢内存节点 |
| CPU1 | 96 GiB | 258 GiB，模型卷条带成员 | 剩余约 500 GiB，上线为 CPU1 附近的慢内存节点 |

T3 把两个 `fsdax` 直接组成正式模型卷。两个 `devdax` 各自按固件给的目标节点上线，供 Linux 迁移可回收的页。

**用实机地址核一次容量。** 12 MiB 或 96 MiB 的 region 对齐与 2 GiB 热插拔块，最小公倍数均为 6 GiB。258 GiB 同时满足这几种长度约束，region 的接受粒度以 `ndctl list -Ruv` 的实读数据为准。用下面的命令核 devdax 真正暴露的地址。内核把每段起点向上、末端向下取整到热插拔块边界，因而整个段的损失取决于绝对地址和 namespace 内部偏移。已有 255 GiB 的分区可按同一方法量损失，确认需要额外容量后才重切。 [Linux 7.0 x86 热插拔粒度](https://github.com/torvalds/linux/blob/v7.0/arch/x86/mm/init_64.c) · [Linux 7.0 DAX kmem 取整](https://raw.githubusercontent.com/torvalds/linux/v7.0/drivers/dax/kmem.c)

```bash
python3 - 3< <(sudo daxctl list --devices --mappings) <<'PY'
import json
import os
from pathlib import Path

block = int(Path("/sys/devices/system/memory/block_size_bytes").read_text().strip(), 16)
print(f"Hotplug block: {block >> 20} MiB")
with os.fdopen(3) as inventory:
    devices = json.load(inventory)
for device in devices if isinstance(devices, list) else [devices]:
    for region in device.get("mappings", []):
        start, end = (int(str(region[field]), 0) for field in ("start", "end"))
        online = max(0, (end + 1) // block * block - (start + block - 1) // block * block)
        print(f"{device['chardev']} {start:#x}-{end:#x}: "
              f"{online >> 20} MiB in whole blocks, {end + 1 - start - online} bytes excluded")
PY
```

上线后用 `lsmem` 核对，另外记下 memmap 占去的空间。`--map=dev` 给 fsdax 的页描述符约每路预留 4 GiB。块设备实际容量用 `blockdev --getsize64` 核对，挂载后以运行账户执行 `df -h /srv/pmem-model`。按一套约 232 GiB 的 GGUF 和 Engram 规划。 [ndctl 页描述符存放方式](https://docs.pmem.io/ndctl-user-guide/ndctl-man-pages/ndctl-create-namespace)

### App Direct、fsdax 与 devdax

`App Direct` 是 `ipmctl` 给固件提交的容量用途，重启后得到每路的 region。`fsdax` 与 `devdax` 是 Linux 在 region 内按 namespace 选择的访问方式。一套 App Direct 配置可以同时用两种 namespace。 [Linux NVDIMM namespace 模式](https://nvdimm.docs.kernel.org/index.html) · [daxctl system-ram](https://docs.pmem.io/ndctl-user-guide/daxctl-man-pages/daxctl-reconfigure-device)

| 方式 | 出现在 Linux 的形式 | 在本机的用途 |
|---|---|---|
| `fsdax` | `/dev/pmemN` 块设备。XFS 提供普通文件名、权限和 DAX `mmap` | 当前部署用来存 GGUF、Engram 和 tokenizer。读取映射页直接访问 PMem，文件仍可用普通工具管理 |
| `devdax` | `/dev/daxX.Y` 字符设备。程序需要显式映射和管理偏移 | 上线前可逐路测设备。随后交给 `daxctl` 转 `system-ram`，由 `dax_kmem` 把该范围加进 Linux 的系统内存 |

转为 `system-ram` 后由 Linux 管理可移动页，按慢层测试冷页下沉。两路分别上线，不做条带。`fsdax` 文件仍固定在模型卷的物理地址上，内核慢层对可迁移页的处理与模型文件布局独立。CUDA 已长期 pin 的页留在原驻留内存中，也要从 DDR4 预算扣除。

## 模型卷

**T3 一次建成正式卷**。两路各 258 GiB fsdax，合成 2 MiB `dm-stripe`，格式为 XFS DAX。名义 516 GiB，块设备约 508 GiB，挂 `/srv/pmem-model`。使用 4 KiB 文件系统块，`su=2m,sw=2` 匹配条带，关闭模型卷的 reflink。在大文件目录设继承的 2 MiB extent 分配提示。条带以统一容量存放 GGUF、Engram 和 tokenizer，省去按引擎重排分片。同一路的 PMem 仍由固件做六通道交错。两路条带的任一成员失效都要从模型清单恢复整卷。 [dm-stripe DAX 路径](https://github.com/torvalds/linux/blob/v7.0/drivers/md/dm-stripe.c) · [Linux 2 MiB DAX 对齐](https://nvdimm.docs.kernel.org/2mib_fs_dax.html)

用 `sudo ndctl list -RNv` 核两个已记录的 fsdax namespace UUID，按 CPU0、CPU1 填变量。以下 `mkfs` 只用于 T3 的空 mapper。到了 I4 直接依 UUID 恢复挂载。

```bash
# 用 ndctl 返回的 fsdax namespace UUID，按固定 socket 顺序。
FS0_UUID=REPLACE_NAMESPACE_UUID_SOCKET0
FS1_UUID=REPLACE_NAMESPACE_UUID_SOCKET1
sudo apt install jq
sudo bash host/pmem-dax-stripe.sh show "$FS0_UUID" "$FS1_UUID"
sudo bash host/pmem-dax-stripe.sh create "$FS0_UUID" "$FS1_UUID"
# 仅对首次创建的空 mapper 建文件系统。
sudo mkfs.xfs -b size=4096 -d su=2m,sw=2 -m reflink=0 /dev/mapper/z8-pmem-model
sudo install -d /srv/pmem-model
sudo bash host/pmem-dax-stripe.sh mount "$FS0_UUID" "$FS1_UUID"
sudo xfs_info /srv/pmem-model
# 提示仅给权重目录，tokenizer 仍可放在其他目录。
sudo install -d -o "$(id -u)" -g "$(id -g)" /srv/pmem-model/ds41-llamacpp
sudo xfs_io -c 'extsize 2m' /srv/pmem-model/ds41-llamacpp
```

这里用 `noatime` 免去权重、Engram 热读触发的访问时间更新，保留 XFS 日志和正常的写入同步语义。App Direct DAX 模型卷以读为主，使用 `nodiscard`。在该路径实际创建测试文件，执行 `xfs_io -r -c 'statx -r' /srv/pmem-model/burnin.bin`。核 `stx_attributes_mask` 和 `stx_attributes` 的 `STATX_ATTR_DAX` 位 `0x200000` 都为 1。此卷保存模型权重、Engram 和 tokenizer，I5 起另放 26 GiB 的 Buildbarn 热 CS 索引，容量预算见 [分层说明](TIERING.md#pmem-的三种用途)。模型 revision、SHA-256 和下载清单在 T5 留 SanDisk，在正式系统留 P4618。 [全机挂载表](MOUNTS.md) · [Linux 文件级 DAX 状态](https://docs.kernel.org/filesystems/dax.html) · [两个引擎的 KV 配置](../inference/README.md)

`xfs_info` 应显示 `sunit=512 swidth=1024 blks` 和 `reflink=0`。2 MiB PMD 还要求物理范围、文件偏移和 mmap 地址相容，收紧分配对齐后仍可能回退。在 T5 模型下载后用 `xfs_io -r -c 'fiemap -v' "$DS41_GGUF"` 记录分片 extent；需要确认实际 PMD 命中时，用 `trace-cmd record -e fs_dax:dax_pmd_fault_done` 跟踪 `mmap` 负载。事件 `NOPAGE` 表示成功，`FALLBACK` 表示落入小页路径。Xolotl 的 Engram 走 `pread`，直接查它的 I/O 时延。 [Linux 2 MiB DAX 验证](https://nvdimm.docs.kernel.org/2mib_fs_dax.html)

### 交给启动服务

T3 完成跨重启校验并删除测试文件后，让模型服务接管挂载，供后续 T5 使用。从 `z8-kit` 根执行，按 socket 填回实际的 `FS0_UUID`、`FS1_UUID`。用 `cp -n` 在 SanDisk 的日志目录复制样例，再编辑文件里的两个 UUID。

```bash
sudo bash host/pmem-dax-stripe.sh unmount "$FS0_UUID" "$FS1_UUID"
sudo install -d -m 0755 /etc/z8-storage
mkdir -p "$HOME/z8-burnin"
cp -n host/pmem-model.env.example "$HOME/z8-burnin/pmem-model.env"
nano "$HOME/z8-burnin/pmem-model.env"
sudo install -m 0600 "$HOME/z8-burnin/pmem-model.env" /etc/z8-storage/
sudo install -m 0755 host/pmem-dax-stripe.sh host/pmem-device-wait.sh /usr/local/sbin/
sudo install -m 0644 host/systemd/z8-pmem-model.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now z8-pmem-model.service
findmnt -M /srv/pmem-model
```

依赖该卷的推理 systemd 服务加 `BindsTo=z8-pmem-model.service` 与 `After=z8-pmem-model.service`，启动脚本查 `findmnt -M /srv/pmem-model` 后再读模型。

若首次启动在 mount 步骤失败，核 kernel 日志和 `blkid /dev/mapper/z8-pmem-model`。修复挂载问题后，服务可复用底层设备、顺序和长度全部匹配的现有 mapper，以及来源和 DAX 选项均匹配的现有挂载。表结构不同或路径被其他文件系统占用时，先查清现有映射与用途。已有 ext4 模型卷时，先保存可重下的文件清单或备份权重，再停服务卸载。转为 XFS 须重建文件系统，仅在确认允许清空后按 T3 步骤执行并恢复权重。

## 剩余 PMem 转 kmem

先完成两块 devdax 的专用 fio 测试。用 `sudo daxctl list` 找到真实的两个 `daxX.Y`。把 `struct page` 等热插拔页描述符放在 PMem 内部，Linux 7.0 需要两个开关。T3 在 GRUB 临时给当前内核的 `linux` 行追加 `memhp_default_state=offline memory_hotplug.memmap_on_memory=on`，启动后确认 `auto_online_blocks` 是 `offline`，在每个 DAX 设备上写 `1`，再由 daxctl 转换并上线为 Movable。Ubuntu 默认的 `online` 会让 daxctl 拒绝转换。 [daxctl 自动上线限制](https://pmem.io/ndctl/daxctl/daxctl-reconfigure-device.html) Ubuntu `7.0.0-43-generic` 的配置包含 `CONFIG_MHP_MEMMAP_ON_MEMORY=y`。每路约 498 GiB 的 devdax 先扣约 7.8 GiB 的 namespace 页描述符；转成 kmem 后按整热插拔块上线，再从 PMem 留约 7.6 GiB 给新页描述符。估计每路可用约 480–482 GiB、两路约 960–965 GiB。约 15 GiB 的 kmem 页描述符由 memmap 开关移出 DDR4，实际容量以实机节点统计为准。 [Linux 7.0 全局热插拔参数](https://github.com/torvalds/linux/blob/v7.0/mm/memory_hotplug.c#L95) · [DAX 设备开关](https://github.com/torvalds/linux/blob/v7.0/drivers/dax/bus.c#L1244) · [kmem 绑定时应用](https://github.com/torvalds/linux/blob/v7.0/drivers/dax/kmem.c#L158)

```bash
cat /sys/devices/system/memory/auto_online_blocks
grep -E '^CONFIG_(MHP_MEMMAP_ON_MEMORY|LRU_GEN|LRU_GEN_ENABLED)=' "/boot/config-$(uname -r)"
cat /sys/module/memory_hotplug/parameters/memmap_on_memory
sudo daxctl list
# 把 DAX0、DAX1 换成两路实测的 daxX.Y 名称。全局开关应显示 Y 或 force。
DAX0=daxREPLACE_SOCKET0
DAX1=daxREPLACE_SOCKET1
(
    set -euo pipefail
    [[ $(cat /sys/devices/system/memory/auto_online_blocks) == offline ]]
    [[ $(cat /sys/module/memory_hotplug/parameters/memmap_on_memory) =~ ^(Y|force)$ ]]
    [[ "$DAX0" != "$DAX1" ]]
    for device in "$DAX0" "$DAX1"; do
        [[ "$device" =~ ^dax[0-9]+\.[0-9]+$ ]]
        printf '1\n' | sudo tee "/sys/bus/dax/devices/$device/memmap_on_memory"
    done
    time sudo daxctl reconfigure-device --mode=system-ram "$DAX0"
    time sudo daxctl reconfigure-device --mode=system-ram "$DAX1"
)
sudo daxctl list
lsmem -o RANGE,SIZE,STATE,REMOVABLE,BLOCK,NODE,ZONES
numactl -H
grep MemTotal /sys/devices/system/node/node*/meminfo
cat /sys/devices/virtual/memory_tiering/memory_tier*/nodelist
cat /sys/kernel/mm/numa/demotion_enabled
cat /sys/kernel/mm/lru_gen/enabled
sysctl kernel.numa_balancing
```

用 `lsmem` 检查两路新内存都为 `online`、`Movable`，并记录 `target_node` 和慢层列表。设备级开关返回 `Operation not supported` 时先核对启动参数、物理区间和内存块大小。若设备仍无法把页描述符放在 PMem，才用 `Z8_MEMMAP_ON_MEMORY=0`，并从 DDR4 可用空间扣掉实际元数据开销。

MGLRU 管页回收顺序。`demotion_enabled` 控制回收时能否尝试把冷的可迁移页移往慢内存。启用 kmem 时把 `kernel.numa_balancing` 设为 `2`，让热点页从慢层提升。Linux 7.0 在此模式为顶层 DDR4 页跳过本次 NUMA hinting PTE 扫描。T3 在两路 kmem 上线后运行 `sudo sysctl -w kernel.numa_balancing=2`，再做下沉验证。用 `host/pmem-numa-report.sh <PID>` 对比 `pgdemote_*`、`pgpromote_*`、NUMA 页位置、memory PSI 和 swap 计数。Pinned 页不能下沉。T3 确认去向后，正式服务采用样例的 `Z8_ENABLE_DEMOTION=1`。需要退回 devdax 时先停止负载并检查内存能否 offline。 [daxctl system-ram](https://docs.pmem.io/ndctl-user-guide/daxctl-man-pages/daxctl-reconfigure-device) · [Linux 7.0 顶层 NUMA 扫描条件](https://github.com/torvalds/linux/blob/v7.0/mm/mempolicy.c#L864)

### T3 记录 kmem 冷启动时间

手动检查通过后，在 SanDisk 临时系统从 `z8-kit` 根执行下面的命令。按 socket 填两个 **devdax namespace UUID**，沿用手动上线时验证过的 `Z8_MEMMAP_ON_MEMORY` 值。模型单元此前已在 T3 接管挂载。

```bash
mkdir -p "$HOME/z8-burnin"
cp -n host/pmem-kmem.env.example "$HOME/z8-burnin/pmem-kmem.env"
nano "$HOME/z8-burnin/pmem-kmem.env"
sudo install -d -m 0755 /etc/z8-storage
sudo install -m 0600 "$HOME/z8-burnin/pmem-kmem.env" /etc/z8-storage/
sudo install -m 0755 host/pmem-kmem.sh host/pmem-device-wait.sh /usr/local/sbin/
sudo install -m 0644 host/systemd/z8-pmem-kmem.service /etc/systemd/system/
sudo install -m 0644 host/90-z8-tiering.conf.example /etc/sysctl.d/90-z8-tiering.conf
sudo systemctl daemon-reload
sudo systemctl enable z8-pmem-kmem.service
```

按下文[设置 memmap 启动参数](#设置-memmap-启动参数)，再做三次冷启动。每次从 SanDisk 启动，记录枚举耗时、每路 online 耗时和整个服务用时。保留两路 `daxctl list --devices` 的 `online_memblocks`、`total_memblocks` 与 `movable`。

```bash
sudo journalctl -b -u z8-pmem-kmem.service -o short-monotonic --no-pager
systemctl show z8-pmem-kmem.service -p Result -p ExecMainStartTimestampMonotonic -p ExecMainExitTimestampMonotonic
sudo daxctl list --devices
```

两个服务按 UUID 各等最多 90 秒。fsdax 还等两个块设备节点出现，devdax 等两个设备都绑定 DAX 驱动。模型单元给枚举、创建 mapper 与挂载共 150 秒。kmem 单元给枚举与两路上线共 600 秒。默认使用上述超时。只有正常上线因实际耗时触及 600 秒时才延长；需要改时用 `sudo systemctl edit z8-pmem-kmem.service`，按最慢日志留出余量。调 `Z8_PMEM_DEVICE_WAIT` 时，同步确保对应单元的 `TimeoutStartSec` 还覆盖余下操作。

```ini
[Service]
TimeoutStartSec=900s
```

若 kmem 在中途超时，保留日志并先查两块设备的实际 online 状态，再用 `sudo systemctl restart z8-pmem-kmem.service` 补上线。脚本跳过已完全在线的可移动内存，补上线部分完成的设备，并在两路验过后才启用配置要求的页下沉。若遇到已上线但 zone 错误，核系统的 auto-online 策略后冷启重测。 [systemd 启动超时](https://www.freedesktop.org/software/systemd/man/latest/systemd.service.html#TimeoutStartSec=) · [daxctl v81 区段状态字段](https://github.com/pmem/ndctl/blob/v81/daxctl/json.c)

### 核实每路 DDR4 的冷页去向

Linux 7.0 根据 NUMA 距离为每个 DDR4 节点选择下一层首选目标，目标可受 cgroup 内存节点集合约束。两块 PMem 同处慢层、每个 DDR4 节点到同插槽 PMem 的距离较近时，预期各走本地。距离相同可能在两块之间选，本地慢节点分配失败也可能跨路回退。两个 devdax 分别上线。用 `ipmctl show -region` 的 `SocketID` 和 namespace UUID 对到 `daxctl` 的 `target_node`，用距离矩阵和当前启动日志核对，节点号以实机为准。 [Linux 7.0 内存分层与目标选择](https://github.com/torvalds/linux/blob/v7.0/mm/memory-tiers.c#L311) · [Linux 7.0 回收与回退](https://github.com/torvalds/linux/blob/v7.0/mm/vmscan.c#L927)

```bash
numactl -H
sudo daxctl list -RDu
sudo journalctl -k -b -g 'Demotion targets for Node'
printf '1\n' | sudo tee /sys/kernel/mm/numa/demotion_enabled
```

在临时 Xubuntu 上，每次选择一个实际 DDR4 节点，先在该节点分配约 1 GiB 普通匿名页并让进程保持空闲。以下 `fast=0` 是示例。节点号换成实际值，两次依次测，使用同一个临时 unit 名。用测试 cgroup 主动回收 256 MiB，避免压满整机。

```bash
fast=0
unit=z8-pmem-demotion-test.service
sudo systemd-run --unit="$unit" -p MemoryMax=2G -p MemorySwapMax=0 \
    /usr/bin/numactl --cpunodebind="$fast" --membind="$fast" /usr/bin/python3 -c '
import os
import time
pages = bytearray(1 << 30)
for offset in range(0, len(pages), os.sysconf("SC_PAGE_SIZE")):
    pages[offset] = 1
print("ready", flush=True)
time.sleep(300)
'
sudo journalctl -u "$unit" -n 10 --no-pager
```

看到 `ready` 后，再核 `anon` 大部分在目标 DDR4 节点并执行主动回收。

```bash
cg=$(systemctl show -p ControlGroup --value z8-pmem-demotion-test.service)
if [[ "$cg" == */z8-pmem-demotion-test.service ]]; then
    grep -E '^(anon|pgdemote_proactive) ' "/sys/fs/cgroup$cg/memory.numa_stat"
    printf '256M swappiness=max\n' | sudo tee "/sys/fs/cgroup$cg/memory.reclaim"
    grep -E '^(anon|pgdemote_proactive) ' "/sys/fs/cgroup$cg/memory.numa_stat"
    cat "/sys/fs/cgroup$cg/memory.swap.current"
fi
sudo systemctl stop z8-pmem-demotion-test.service
```

对照 `anon` 在源 DDR4 减少、在预期 PMem 节点增长，源节点的 `pgdemote_proactive` 增长，swap 保持 0。`memory.reclaim` 若返回 `EAGAIN`，表示回收量未达到请求值，先看计数和节点分布，再决定是否重试。源节点计数给出下沉量，目的节点的 `anon` 变化给出去向。两路各通过一次。 [cgroup v2 主动回收与节点统计](https://docs.kernel.org/admin-guide/cgroup-v2.html#memory-interface-files) · [Linux 7.0 回收计数](https://github.com/torvalds/linux/blob/v7.0/mm/vmscan.c#L4448)

## 核对双路 NUMA 拓扑

T3 两个 kmem 设备上线后，从 `z8-kit` 根目录保存报告。正式系统第一次启动 PMem 服务后复跑，与 T3 对照。用 `lscpu` 的 `SOCKET` 列对照 `numactl`，每颗 CPU 对应一个约 96 GiB 的 DDR4 节点。用 `ipmctl`、`ndctl` 与 `daxctl` 把每路 App Direct region、两个 namespace 的 UUID 和 kmem 目标节点对应起来。用 `lsmem` 和报告中的 `memory_tiering` 核两个 kmem 设备均已作为 `Movable` 内存进入慢层，并记录逐路冷页测试的源和目标。两个 **DDR4** 节点号用于推理启动器的 `Z8_DRAM_INTERLEAVE`。 [Linux 7.0 DAX kmem](https://github.com/torvalds/linux/blob/v7.0/drivers/dax/kmem.c) · [推理启动器](CPU-PLACEMENT.md#启停本地模型)

```bash
mkdir -p "$HOME/z8-burnin"
sudo bash host/pmem-numa-report.sh | tee "$HOME/z8-burnin/numa-topology-$(date +%F-%H%M%S).log"
lsmem -o RANGE,SIZE,STATE,NODE,ZONES
```

## I4 在正式系统复用 PMem

I4 在正式系统启动后插回 SanDisk。用 `lsblk -o NAME,PATH,MODEL,SERIAL,FSTYPE,MOUNTPOINTS` 定位 SanDisk 的 ext4 根分区，按下面命令只读挂载。从 `/mnt/z8-burnin-usb/home/<验机用户名>/z8-burnin` 取回 T3 的四个 namespace UUID 和两份 env，将 env 复制到正式系统的 `z8-kit` 根目录。复制后执行 `sudo umount /mnt/z8-burnin-usb`，再拔下 SanDisk。

```bash
sudo mkdir -p /mnt/z8-burnin-usb
sudo mount -t ext4 -o ro,noload /dev/REPLACE_SANDISK_ROOT_PARTITION /mnt/z8-burnin-usb
```

`pmem-model.env` 按 socket 填两路 fsdax UUID，`pmem-kmem.env` 按 socket 填两路 devdax UUID，并沿用 T3 验证过的 `Z8_MEMMAP_ON_MEMORY` 与 `Z8_ENABLE_DEMOTION`。正式 Xubuntu 26.04.1 启动后用 `ndctl` 对照。BIOS 已应用的 goal、namespace 和已格式化的 DAX 模型卷跨系统保留。

按保存的 UUID 启用正式条带和 kmem 服务。

```bash
sudo apt install ndctl daxctl jq dmsetup xfsprogs
sudo ndctl list -RNXu
sudo install -d -m 0755 /etc/z8-storage /srv/pmem-model
# 把 T3 保存并已核对 UUID 的两个 env 文件放在 z8-kit 根。
sudo install -m 0600 pmem-model.env pmem-kmem.env /etc/z8-storage/
sudo install -m 0755 host/pmem-dax-stripe.sh host/pmem-kmem.sh host/pmem-device-wait.sh /usr/local/sbin/
sudo install -m 0644 host/systemd/z8-pmem-{model,kmem}.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo install -m 0644 host/90-z8-tiering.conf.example /etc/sysctl.d/90-z8-tiering.conf
sudo systemctl enable z8-pmem-kmem.service z8-pmem-model.service
```

### 设置 memmap 启动参数

T3 的 SanDisk 和 I4 的正式系统分别在自己的根文件系统写入 `memhp_default_state=offline`。使用 `Z8_MEMMAP_ON_MEMORY=1` 时保留 `memory_hotplug.memmap_on_memory=on`，必要时按 T3 实测改为 `force`。`Z8_MEMMAP_ON_MEMORY=0` 时从下面的 GRUB 行删除 memmap 参数，保留 `offline`。

```bash
sudo install -d /etc/default/grub.d
sudo tee /etc/default/grub.d/60-z8-pmem.cfg >/dev/null <<'EOF'
GRUB_CMDLINE_LINUX_DEFAULT="${GRUB_CMDLINE_LINUX_DEFAULT} memhp_default_state=offline memory_hotplug.memmap_on_memory=on"
EOF
sudo update-grub
```

I4 完成上述安装后重启。回到正式系统后用 `sudo daxctl list`、`numactl -H` 和 `journalctl -b -u z8-pmem-kmem` 核对 kmem，`sysctl kernel.numa_balancing` 应为 `2`。条带按 `findmnt -M /srv/pmem-model` 和 `journalctl -b -u z8-pmem-model` 核对。仓库已有的推理服务依赖 `/srv/pmem-model`。验证正常启动后，在正式系统执行 `sudo z8-recovery-backup --refresh-boot` 保存本次手工 `update-grub` 后的基线，再做 I4 常规备份。

## 四卡 pinned DMA 验收

两条 UPI 由 Z8 G4 主板布线决定，最高 10.4 GT/s/条。两个 DDR4 节点各有标称 96 GiB，PCIe Gen3 x8 每卡理论约 7.88 GB/s。按两路 DDR4 均匀交错和四卡同时传输估算，GPU 的净 H→D payload 在每个 UPI 方向约 7.88 GB/s 上限。DAX 文件的 CPU 跨路读取是另一项流量。llama.cpp 的 `EXPERT_MEMORY=pinned` 与 Xolotl 在两路 DDR4 交错分配锁页缓冲（默认 `tiered` 用普通内存绑定两路 DDR4，不锁页）。Linux 7.0 的 GUP 会拒绝对 fsdax 映射的长时间页 pin。 [HP 白皮书，第 3 页](https://www.workstation4u.de/hp-z8-g4-technichalwhitepaper.pdf#page=3) · [Linux 7.0 GUP](https://github.com/torvalds/linux/blob/v7.0/mm/gup.c#L1200)

T5 用双路交错锁页测四卡同时 H→D 的硬件上限，也直接验证 `pinned` 和 Xolotl 的传输路径。先按[算力坞验收](INSTALL.md#算力坞验收)构建工具，再按 `numactl -H` 设置实际两个 DDR4 节点，按验机记录填四张 GPU UUID。

```bash
bash host/run-step.sh t5-pinned 0,1 GPU-REPLACE0,GPU-REPLACE1,GPU-REPLACE2,GPU-REPLACE3
```

脚本选中四张 V100，用两个 DDR4 节点交错分配 staging，按卡打印 H→D 带宽并收集内核错误。

确认四张卡的传输都完成，记录四卡合计 H→D 和 Xid/AER。传输报错或合计带宽异常时，再逐卡核链路并定位线材。只有真实推理同时出现跨路流量接近链路上限、H→D 或 TTFT 失速时，才加 Intel PCM 做归因。引擎已有独立 per-rank 缓冲时可把 staging 分配给各自的 DDR4 节点。Xolotl 单进程多 stage 要在缓冲分配处处理。 [Intel PCM](https://github.com/intel/pcm) · [Xolotl stage 初始化](https://github.com/Indras-Mirror/Xolotl/blob/db25febda3e2869333d72eca6b17296142916a9b/tools/v41/engine/ds41_pipeline.cpp#L382)
