# 首装固件更新

先用到货版本确认硬件能稳定枚举，记录板卡标签、料号、序列号和当前版本。确认某项需要升级时，选覆盖该料号与平台的厂商包，保存链接和校验值，一次处理一个部件，再冷启核实。把正式拷机放在计划使用的固件上。以下是截至 2026 年 11 月核对到的公开版本，实际是否适用以到货标签与工具输出为准。

## T1. HP BIOS、ME 与 CPU 微码

1. 只装 T1 清单的硬件。首次稳定 POST 后，在 `F10 → Main → System Information → Advanced System Information` 记录 System Board ID、产品 SKU、BIOS、ME Firmware Version 和 MicroCode revision。用 `Main → Replicated Setup → Backup current settings to USB device` 导出原设置。两颗 8269CY 若在现有 BIOS 下无法 POST，先用准系统原来可启动的 HP 支持 CPU 进入 F10 更新，再装回这对 CPU。
2. 本机到货 BIOS 为 **P60 v03.00（2026-04-15）**，高于下面的 2.96，也高于 PMem 要求的 2.35，保留现版本，只补记 ME 版本。HP 2026 年 3 月公告为 Z8 G4 列出 **BIOS 2.96**，Linux 包 **SP161781**，Windows 包 **SP161769**。如果版本更旧且包确认对应板号，在 T1 更新。用另一台电脑下载。按包内说明准备单独 FAT32 U 盘，或用 HP 的 `HpBiosUpdRec64.exe` 创建 Recovery USB。F10 选择 `Main → Update System BIOS → Update BIOS Using Local Media`，核对目标版本后更新。等待完成重启，进 F10 核实版本并重新逐项应用本机配置。已有同版或更高的 HP 正式版本就保留。 [HP BIOS 公告](https://support.hp.com/ee-en/document/ish_14446333-14446355-16/hpsbhf04100) · [Z8 G4 服务手册](https://kaas.hpcloud.hp.com/pdf-public/pdf_6792418_en-US-1.pdf) · [HP 本地刷写和恢复](https://h30434.www3.hp.com/psg/attachments/psg/Business-PC-Workstation-POS/34410/1/BIOS%20Flash%20Update.pdf)
3. ME 单独看 F10 的版本，或在临时 Xubuntu 查 `cat /sys/class/mei/mei*/fw_ver`。本机到货 ME 为 **11.22.94.2495**，模式 AMT Disabled，与 HP 早先的 Linux **SP148857**、Windows **SP148855** 同版。HP 之后为 Z6 G4 和 Z8 G4 发布了 [sp156395](https://ftp.hp.com/pub/softpaq/sp156001-156500/sp156395.html)，版本 **11.22.97.2675**（2024-12-17，标为 Critical 的安全更新），SHA-256 为 `dede6cf7bd3bec9eb60829216d9cadeaf3bd5e40fb7230bb8816be255a211d6b`。它不影响功能，AMT 已关且主机在内网，属可选项；要做就放在 T1。包里有 EFI 方式，用 `FWUpdLcl.efi` 写入 `11.22.97.2675.bin`，重启后在 F10 核对版本。本机实测：在 EDK2 UDK2018 的 UEFI Shell 里按原文件名执行会报 `Error 8714`（打不开文件，更新未开始）；把固件拷到 U 盘根目录并改成短文件名后可以正常开始，即 `cp 11.22.97.2675.bin fs0:\me.bin`，回到根目录执行 `ME\FWUpdLcl.efi -f me.bin`。更新后 F10 显示 ME Firmware Version 为 `11.22.97.2675`，本机 T1 已完成这一步。前提是 F10 的 Intel Management Engine (ME) 为 Enable，AMT 可保持 Disable。ME 保持 Enabled，AMT 按现有方案关闭。 [HP ME 公告](https://support.hp.com/us-en/document/ish_9022560-9022595-16) · [Linux ME 版本接口](https://www.kernel.org/doc/Documentation/ABI/testing/sysfs-class-mei)
4. 8269CY 的 Linux 微码随 Ubuntu `intel-microcode` 包早期加载。临时和正式 Xubuntu 都安装，重启后用 `awk '/^microcode/ {print $3}' /proc/cpuinfo | sort -u` 记录。三星 DDR4 ECC RDIMM 直接验条和拷机，保留原厂 SPD。AX210 的 Wi-Fi 和蓝牙固件来自 `linux-firmware-intel-wireless`，由驱动加载。 [Ubuntu 微码](https://packages.ubuntu.com/resolute/intel-microcode) · [Ubuntu Intel 无线固件](https://packages.ubuntu.com/resolute/linux-firmware-intel-wireless)

## T3. PMem 100

先读 12 条的 Active 和 Staged 版本、模块标签及健康状态。HP 对 Z8 G4 给出 **BIOS 2.35 与 PMem 01.02.00.5417 或更新**的最低组合。若 12 条同版、达到最低版本、可管理且诊断正常，直接进入 App Direct 测试。若低于最低版、同批混版，或厂商公告明确修复当前故障，再按标签上的 OEM 和料号找适用包。Intel 建议同机版本一致。查到 Dell PowerEdge、HPE Gen10、Lenovo ThinkSystem 均发布过 `01.02.00.5446`，这些公告各自限定支持系统或模块，手头 Z8 与 DIMM 标签仍需核对。未找到匹配包时，低于 HP 最低版的模块优先换成达到基线的同批料号，已达到基线的混版模块先跑 FW 诊断并记录结果。 [HP Optane 白皮书，第 6 页](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=6) · [Intel PMem 启动指南](https://cdrdv2-public.intel.com/841964/Intel_Optane_Persistent_Memory_Start_Up_Guide.pdf) · [Intel 固件获取与更新](https://www.intel.com/content/www/us/en/support/articles/000032996/technologies/memory-and-storage.html) · [HPE 固件适用范围](https://support.hpe.com/connect/s/softwaredetails?collectionId=MTX-5618354fdcd14e80&language=en_CA)

**本机到货实拍。** 11 条 `NMA1XBD128GQS`，后补一条 `NMA1XXD128GQS`。固件为 9 条 `01.02.00.5310`、2 条 `5355`、1 条 `5386`，都低于 5417 且混版。Intel 的说明是：`GQS` 为量产前样品，`GPS` 为量产品，两者兼容，建议同机所有模块用同一固件版本；整机厂商一般不为 `GQS` 提供保修。 [Intel 社区的答复](https://community.intel.com/t5/Intel-Optane-Persistent-Memory/Mixing-part-number/m-p/1313545)

**固件包。** HP 为 Z6 G4 和 Z8 G4 发布了两个 SoftPaq，都在 HP 的公开下载站，下载后用 HP 公布的校验值核对。二进制不放进本仓库。

| SoftPaq | 内容 | SHA-256 |
|---|---|---|
| [SP113620](https://ftp.hp.com/pub/softpaq/sp113501-114000/sp113620.html) | 模块固件 `1.2.0.5446` Rev.A，2021-05-04。解出 `fw_ekvb0_1.2.0.5446_rel.bin`（266,240 字节，SHA-256 `bdf8a5c09d00202667873e6a6e7da8463f9b014348ba54ef330c5b9a8a0fcbbd`）和 `Readme.txt` | `4ceb08b58866c6d59e4c7c31885335d339ae7fe5ecc55622e95634877b92083d` |
| [SP113618](https://ftp.hp.com/pub/softpaq/sp113501-114000/sp113618.html) | 管理工具 `01.00.00.3515`，含 UEFI Shell 用的 `ipmctl.efi` 和 Windows 安装包 | `83239232ed855589b24f3a05f77c562c1a3358b7a42a5db759485575756b9f9b` |

SP113620 的说明没有列 BIOS 前置条件；白皮书的最低组合是 BIOS 2.35。SP113620 是内含 CAB 的自解压程序，Linux 下用 `cabextract` 或 `7z` 可直接解开，2026-12-13 实际解出并核对了上面两个校验值。F10 方式只要固件文件；Linux 用本机已装的 `ipmctl` 3.x；只有走 Windows 或 UEFI Shell 时才需要 SP113618。 [HP 安全公告 HPSBHF03738](https://support.hp.com/us-en/document/ish_4396586-4396613-16/hpsbhf03738)

**本机结果（2026-12-13）。** 十二条现在都是 `01.02.00.5446`。经过如下。

- `t3-fw-check`：十二条都回答 `Valid`。
- Linux 下 `t3-fw-load` 写全部模块：原固件 5355 的 `0x0111` 和 `0x1001` 暂存成功；九条 5310 和一条 5386 都报 `Error 270 - One or more PMem modules are busy`，没有写入任何内容。当时 `sudo ipmctl show -d ARSStatus -dimm` 十二条都是 `Completed`，单独对两条重试结果相同，加 `-lpmb` 也失败（提示原文没有记下）。按源码，这个错误是模块对更新命令连续十次回答忙；这两种固件为什么这样回答，没有查到依据。
- 改在 F10 的 `Update Firmware on NVDIMMs` 里刷，断电重启后十二条都换成了 5446。
- 2026-12-22 CPU1-DIMM4 换上的新条到货是 `01.01.00.5276`，同样在 F10 刷到 5446。

所以对到货固件不是公开版本的模块，直接走下面的 F10 方式；Linux 的两步留作只读校验和对公开版本固件的写入。

**做法。** 时机是 T3 插回模块之后、提交 goal 之前，此时模块里没有数据。12 条都插着，不必拔条。

1. **不为固件卡住 T3。** 这批模块在到货版本下已能启动并映射。量产固件能否写进样品条没有任何一方背书，被拒就保留到货版本，把 FW 诊断结果和 T3 的写读校验记入基线。
2. **只读校验。** 下载 SP113620，核对包和镜像两个校验值，再让每条模块回答是否接受这份镜像。这一步不写模块。

    ```bash
    bash host/run-step.sh t3-fw-check
    ```

3. **两种料号各先写一条。** 12 条都通过校验后，先暂存到一条 `NMA1XBD128GQS`（任选一条 5310 的，下面以 `0x0001` 为例，ID 以 `show -dimm` 列出的为准）和那条 `NMA1XXD128GQS`（本机是 `0x1111`）。命令结束时会列出各条的 `StagedFwVersion`。随后 `sudo poweroff`，等机器完全断电再按电源键开机，回临时系统用 `sudo ipmctl show -dimm -firmware` 核这两条的 `ActiveFwVersion` 变为 `01.02.00.5446`。

    ```bash
    bash host/run-step.sh t3-fw-load 0x0001,0x1111
    ```

4. **再写其余模块。** 不带参数是全部模块，已是 5446 的两条会被再暂存一次同版镜像。同样断电再开机后核版本，并跑 `sudo ipmctl start -diagnostic FW`。

    ```bash
    bash host/run-step.sh t3-fw-load
    ```

`ipmctl` 的手册不建议只更新部分模块，理由是会让系统处于混版状态。本机到货就是三个版本混用，先写两条只是把样品条的风险限制在两条以内。

以下几点读自本机所用 `ipmctl` 03.00.00.0485 的手册页和源码（`DcpmPkg/cli/LoadCommand.c`、`DcpmPkg/driver/Protocol/Driver/NvmDimmConfig.c` 的 `ValidateImageVersion`、`DcpmPkg/common/NvmStatus.uni`）：

- `-examine` 比对产品号、版本号、安全版本号、构建号、固件接口版本和控制器修订号，返回镜像版本，不向模块写入。镜像签名由模块在暂存时自己校验，所以校验通过后暂存仍可能被拒，提示 `FW Update authentication failure` 或 `Failed to validate and stage firmware image`。
- 升级不询问；只有降级才逐条要求确认。镜像与模块同版时不拒绝。
- 一条模块已暂存过镜像时再次写入会被拒，提示断电重启后才能再暂存。
- 新固件在断电重启后生效。结果在 `show -dimm -firmware` 里是 `Update loaded successfully`，或 `Update failed to load, fell back to previous firmware`，后者表示模块退回了原版本。
- 上游说明里“加 `-lpmb` 加快 100 系列更新”那一条写的是 02.00.00.x；3.x 的默认传输方式没有说明。本机先用默认方式，耗时记入日志。

**F10 方式。** 固件文件要放在 BIOS 读得到的 FAT32 文件系统上：SanDisk 验机盘的 EFI 分区即可，`sudo cp ~/z8-pmem-firmware/fw*.bin /boot/efi/`，也可以用单独的 FAT32 U 盘。`sudo poweroff`，完全断电后开机进 F10 的 `Advanced → NVDIMM Management → Update Firmware on NVDIMMs`，选文件系统和固件文件，界面列出各条暂存的版本后选 `Yes` 断电重启。回到系统用 `sudo ipmctl show -dimm -firmware` 核版本。它对当前插着的全部模块一起暂存，要逐条控制就得先拔条。Linux 的 `ipmctl` 在本机不可用时，也可用 SP113618 的 `ipmctl.efi` 从 UEFI Shell 执行同样的 `load` 命令；走 Shell 时先把固件拷到 U 盘根目录并改成短文件名，如 `cp fw_ekvb0_1.2.0.5446_rel.bin fs0:\pmem5446.bin`：T1 刷 ME 时，同一个 Shell 打不开带多个点的长文件名，原因没有查实，短文件名可用。

镜像文件名里的 `ekvb0` 是它面向的控制器版本。某条模块拒收时记下提示原文，HP 的包里没有别的镜像可换。

能查到的 100 系列版本都在 `01.02.00` 分支，末四位越大越新：5355、5360、5367、5375（2019-07）、5395（2019-12）、5417、5435（2020-04）、5444、5446（最后一版）。本机的 5310 和 5386 没有查到公开发布记录。

[HP Optane 白皮书的 F10、UEFI Shell 和 Linux 步骤](https://h10032.www1.hp.com/ctg/Manual/c06527302.pdf#page=8) · [Intel 固件获取与更新](https://www.intel.com/content/www/us/en/support/articles/000032996/memory-and-storage/intel-optane-persistent-memory.html) · [ipmctl 固件命令](https://docs.pmem.io/ipmctl-user-guide/support-and-maintenance/version-and-firmware) · [ipmctl 上游说明](https://github.com/intel/ipmctl#workarounds) · [Ubuntu 的 ipmctl 源码包](https://archive.ubuntu.com/ubuntu/pool/universe/i/ipmctl/ipmctl_03.00.00.0485.orig.tar.gz)

## T4. P4618、D4800X 与 HC620

先从 SanDisk 上的验机系统启动，用 `sudo nvme list -v`、`sudo nvme id-ctrl /dev/nvmeX`、`sudo nvme fw-log /dev/nvmeX` 及 `smartctl -x` 核型号、固件、序列号和健康。P4618 两个控制器各记录一行。使用实际序列号定位，重启后重新枚举。更新在 I1/I4 创建 RAID、GPT、dm-zoned 和 ZFS 前完成。

- **P4618 6.4 TB**。Solidigm 11 月 2 日列表的通用版是 **VDV10194**。在临时 Xubuntu 装官方 SST 3.2 Linux `.deb`，其指南列明支持 Ubuntu 26.04。运行 `sudo sst show --ssd`，确认两个控制器和 `FirmwareUpdateAvailable`。对于工具明确接受的通用端点，逐个用 `sudo sst load --ssd "$ref"`，`ref` 填已核序列号或工具返回的索引。完成后按工具要求冷启，再确认两个端点和版本。若是 OEM 版，沿该 OEM 的版本分支核公告和包。本机 F10 启动项列表里两个端点的型号是 `7361454_ICRPC5ED2ORA6.4T`，带 Oracle 料号前缀和 `ORA` 标记，按 OEM 版处理：`sst show` 只用于盘点，保留到货固件，T4 记录 `nvme id-ctrl` 的 `fr`。 [Solidigm 固件列表](https://www.solidigm.com/support-page/drivers-downloads/ka-00099.html) · [SST 3.2 下载](https://www.solidigm.com/support-page/drivers-downloads/ka-00085.html) · [SST 更新操作](https://www.solidigm.com/support-page/maintenance-tools/ka-00052.html)
- **D4800X 1.5 TB U.2**。实物是双口盘，通过 PCIe 转接卡并加风扇，卖家已改为单口 Gen3 x4，固件 `E201PR02`。T4 读取 `nvme id-ctrl` 的完整型号、序列号、固件、`cmic`，以及 `nvme list-subsys` 的路径。F10 启动项列表里的型号以 `INTEL SSDPD21K015TA` 开头，槽 5 当前为 Gen3。对应的固件分支与更新工具支持尚未核实，保留到货固件。该盘不能套用 P4800X AIC 的 E2010650 升级步骤。 [D4800X 规格](https://www.intel.com/content/www/us/en/products/sku/129970/intel-optane-ssd-dc-d4800x-series-1-5tb-2-5in-pcie-2x2-3d-xpoint/specifications.html)
- **七块 HC620 SATA 512e HM-SMR**（`HSH721414ALE6M0`）。用 `smartctl -i` 逐盘记录完整型号、固件和序列号，同时抄标签 OEM P/N。按原固件验 ZAC 与慢扫。只有对应 OEM 明确覆盖完整料号和当前版本、且公告涉及实际故障或兼容性时才更新；更新后先验一块，重查扇区格式、zone 类型和完整长自检。不同 OEM 的版本字符串可以不同。 [WD HC620 SATA OEM 规范](https://documents.westerndigital.com/content/dam/doc-library/en_us/assets/public/western-digital/product/data-center-drives/ultrastar-dc-hc600-series/product-manual-ultrastar-dc-hc620-sata-spec.pdf)
- **Samsung FIT 和 SATA7 光驱**。T4 确认光驱枚举，临时插入 FIT 记录型号和 `ID_SERIAL` 后拔下。FIT 的 UEFI 引导及冷启在 [I1.4 装完系统后](INSTALL.md#i14-核验-fit-引导并做救援验证)检查。若厂商工具对实物完整型号列出相关更新，再单独处理。 [Samsung FIT 支持](https://semiconductor.samsung.com/consumer-storage/magician/)

## T5. P1000 与四块 V100

用 `nvidia-smi --query-gpu=uuid,name,pci.bus_id,vbios_version --format=csv` 和 `nvidia-smi -q` 记录 VBIOS、板卡标识和可读的 InfoROM。P1000 先核 UEFI 显示和 NVENC，V100 逐卡核板型、PCIe、NVLink、ECC 和负载。保留到货 VBIOS，只有板卡或算力坞供应商的公告明确覆盖实际板号、PCI 子系统 ID、卡型及相应故障时再考虑刷写。四卡版本不同先核板号和实际拓扑。被动 x8/x8 直通板、线缆和纯水冷部件通过链路及温控测试。若算力坞有独立可编程控制器，按供应商的具体型号查。 [NVIDIA SMI 字段说明](https://docs.nvidia.com/deploy/nvidia-smi/index.html)
