# HC620、D4800X 冷库与 RAIDZ1

| 设备 | 物理位置 | 用途 |
|---|---|---|
| SATA0–3 | 机箱原生 3.5 英寸位 | 四个 dm-zoned mapper，分成 32 个裸冷 CAS 分片，约 50.86 TiB |
| SATA4–6 | 双光驱位的三盘笼 | 三个 dm-zoned mapper 组成 `z8data` RAIDZ1，约 25 TiB，挂载 `/data/other` |
| SATA7 | 薄光驱位 | 原光驱 |
| 槽 4 D4800X | PCIe | 两组写缓存、冷库裸索引和 ZFS special。整卡故障会同时影响两组 |
| 槽 1 P4618 | PCIe | 系统 XFS、活跃工作树、`buck-out`、Buildbarn 热层及冷分片 checkpoint |
| 两路 PMem100 | DIMM | `/srv/pmem-model`（模型与 Buildbarn 热 CS 索引）和 kmem，按 [PMem 手册](../host/PMEM.md#i4-在正式系统复用-pmem)上线 |

冷 CAS 可重建。RAIDZ1 用于归档工作树、会话日志、数据集和源码快照。D4800X 的单 special vdev 包含池元数据，独立备份 `/data/other`。虚拟机镜像、数据库与容器层留 P4618。

## 1. 一步建好

首装跑一条命令，从 `z8-kit` 执行：

```bash
bash host/run-step.sh i4-disks
```

它装好工具，自己找出 D4800X 和七块 HC620，按 SATA 口配对，然后列出将要清空的八块盘。对照 T4 记录的序列号，无误再输入 `ERASE`；输别的就退出，什么都不改。确认后它依次做第 2–4 节的事：D4800X 九分区、七组 dm-zoned、三盘 RAIDZ1、32 个空冷分片、开机自动挂载和每月 scrub。`exit 0` 后重启，再跑 `bash host/run-step.sh i4-status` 确认都自己起来了。

**本机 2026-12-29 完成，重启后 `i4-status` 为 `exit 0`。** 开机第 22 秒开始组装，盘已全部就绪；第 31 秒七组映射齐，第 32 秒 `/data/other` 挂上，第 34 秒 32 个空冷分片建好。池为 ONLINE，读写和校验错误都是 0。

中途失败可以直接重跑，它会从头再格式化。整套建完后（有了 `/etc/z8-storage/cold-layout.json`）它拒绝再跑，不会误删。重装系统而盘上布局还在时不要跑它，恢复三份清单后走[安装启动单元](#安装启动单元)。

**已知内核问题。** 7.0.0-60 之前的内核，每组 dm-zoned 空闲时有一个回收线程 `dmz_rwq_hc620-N` 找不到可回收的区又立刻重试，占满一个 CPU 线程，七组就是七个。它不读写盘，不影响数据。`uname -r` 低于 `7.0.0-60` 时在 `top` 里看到它属正常，Ubuntu 推送新内核后按[常规步骤](../host/INSTALL.md#固定-ga-轨道并试启新内核)升级即可。另一个问题是写入停下后回收可能不再继续，缓存里剩下的数据不会自己排空，Ubuntu 7.0.0-61 还没有带上这一处修复。需要排空时用 `sudo dmsetup message hc620-N 0 reclaim` 催一次，`i4-cold-interleaved` 会自己催。 [Ubuntu CVE-2026-143018](https://ubuntu.com/security/CVE-2026-143018) · [上游说明](https://patchew.org/linux/20261011175450.952-1-illofspeed@gmail.com/) · [7.0 回收循环](https://github.com/torvalds/linux/blob/v7.0/drivers/md/dm-zoned-reclaim.c#L498-L548)

Xubuntu 26.04.1 使用 Linux 7.0 GA。保留内核选定的磁盘调度器，zone write plugging 在块层负责顺序区写入顺序。Ubuntu 的 `dm-zoned-tools` 是 2.2.2 系列，OpenZFS 是 2.4.1 系列。记录当前 ABI。七块 HC620 是 SATA 512e、`host-managed`，一个区 256 MiB。`blkzone` 在 `util-linux-extra` 包里。[官方镜像清单](https://cdimage.ubuntu.com/xubuntu/releases/26.04/release/xubuntu-26.04.1-desktop-amd64.manifest) · [Linux 顺序区写入](https://zonedstorage.io/docs/linux/sched)

ARC 下限 1 GiB、上限 4 GiB，留约 188 GiB 标称 DDR4 给其他服务。池只承载归档，元数据和小块在 Optane special 上，未命中的代价低。内核使用默认 dirty data 上限、5 秒 TXG 和 `zfs_arc_shrinker_limit=0`。I7 记录每路 DDR4 Normal 水位、ARC 和 I/O。 [OpenZFS 2.4 参数](https://openzfs.github.io/openzfs-docs/man/v2.4/4/zfs.4.html)

## 2. 建 GPT 与初始化 dm-zoned

| D4800X | GPT 标签 | 字节数 | 用途 |
|---|---|---:|---|
| p1–p4 | `dmz-sata0`–`dmz-sata3` | 每个 25,769,803,776（24 GiB） | SATA0–3 缓存，`--seq=96` |
| p5 | `z8-cold-index` | 910,533,066,752（848 GiB） | 32 个裸索引 |
| p6–p8 | `dmz-sata4`–`dmz-sata6` | 每个 85,899,345,920（80 GiB） | SATA4–6 缓存，`--seq=320` |
| p9 | `z8-special` | 228,991,573,504（512 B LBA）或 228,991,569,920（4Kn），约 213.27 GiB | RAIDZ1 的 special 和内嵌 ZIL |

### 新建 GPT 九分区

脚本核对身份和 1,500,302,958,592 B 容量，拒绝已挂载、带 holder 或属于已导入池的设备。它沿用实测 512 B 或 4 KiB LBA，按 1 MiB 对齐，p9 取 GPT 尾部前的全部可用空间，核对实际字节数。

由 `storage/partition-optane.sh` 完成。

### 首次初始化每组 dm-zoned

`/etc/z8-storage/hybrid.tsv` 每行是一个 SATA 口：名称、ATA 整盘 by-id、GPT 标签。`storage.env` 记 D4800X 的整盘 by-id 和池 GUID。每个标签都必须解析到这张卡上的正确大小分区。`dmzadm --format` 重置顺序区并写映射元数据，两块后端设备的旧数据都视为清除。单独重做一组用 `sudo z8-storage format N --replace`，提示时输入 `hc620-N`。

两组都以缓存区数作为 `--seq`。dmzadm 2.2.2 计算导出长度时扣除两套元数据、预留顺序区与探测到的坏区，内核另保留 HC620 第 0 区的成员超级块。健康盘预计导出约 52,152 个 256 MiB chunk。守卫接受 52,080–52,156 个整区，并核对实际底层设备；每个冷盘只切 52,080 区，给初始化时的尺寸波动留出余量。已经运行的 mapper 仍按原超级块几何启动，运行后坏区增加可能导致已有映射无法读取或启动。预留顺序区供后台搬迁，HC620 盘头 conventional 区属于普通随机区。D4800X 承接前台写缓冲，逻辑 chunk 与物理区的映射随回收改变。 [dmzadm 2.2.2 元数据算法](https://github.com/westerndigitalcorporation/dm-zoned-tools/blob/v2.2.2/src/dmz_lib.c#L215-L340) · [Linux 回收路径](https://github.com/torvalds/linux/blob/v7.0/drivers/md/dm-zoned-reclaim.c#L159-L307)

冷库每盘 92 个可用缓存区，三盘 ZFS 组每盘 316 个。忙时约 70% 占用启动回收，空闲约 10 秒也可启动。冷库四盘在空缓存起点约 64 GiB 的区容量会到该阈值，扣除按 24 写头/盘计算的 24 GiB 后，新增窗口量级约 40 GiB。I4、I5 记实测初次达到阈值的字节量，与交接的约 52 GiB 估算校对。ZFS 组每盘约 55 GiB 区容量到阈值，理想顺序大块约对应 110 GiB 用户数据。ZFS 默认四个分配器，主 vdev 预计每 metaslab 16 GiB；`4×16/3≈21 GiB` 只给每盘的量级，CoW 碎片和并行队列会改变区占用。 [回收水位](https://github.com/torvalds/linux/blob/v7.0/drivers/md/dm-zoned-reclaim.c#L418-L454) · [OpenZFS 分配器](https://github.com/openzfs/zfs/blob/zfs-2.4.1/module/zfs/spa_misc.c#L396-L404)

### HC620 盘头随机写区在混合方案里的用途

HC620 的前 524 个 conventional 区共 131 GiB，支持随机写。第 0 区存该成员的超级块。D4800X 接管前台随机写，健康的盘头区仍由 dm-zoned 管理；回收找不到顺序目的区时可以尝试用普通区。这里和 `--seq` 预留给回收的顺序区是两类区。 [Linux 7.0 回收目的区选择](https://github.com/torvalds/linux/blob/v7.0/drivers/md/dm-zoned-reclaim.c#L262-L279)

## 3. 建 ZFS 池与 legacy mount 数据集

由 `storage/create-pool.sh` 完成，成员只有 `hc620-4/5/6` 与 `z8-special`。建池脚本校验几何和现有签名。它取刚建好的 `available` 的 10% 设为 `z8data/reserve` 的 `refreservation`，输出 `Z8_POOL_GUID=…` 后导出，`i4-disks` 把该值写进 `/etc/z8-storage/storage.env`。special 约 213 GiB，按 2.4.1 默认算法预计 `metaslab_shift=31`、106 个 2 GiB metaslab，其中一个 2 GiB 内嵌日志区。注入同步写的实测见下节。 [metaslab sizing](https://github.com/openzfs/zfs/blob/zfs-2.4.1/module/zfs/vdev.c#L2950-L3018) · [内嵌日志](https://github.com/openzfs/zfs/blob/zfs-2.4.1/module/zfs/vdev.c#L1686-L1718)

`z8data/other` 用 `recordsize=1M`、`special_small_blocks=16K`，继承 `compression=zstd-3,atime=off,sync=standard,logbias=latency`。三盘 RAIDZ1 在 `ashift=12` 时，4/8/12/16/32/128/1024 KiB 依次分配 8/16/24/24/48/192/1536 KiB。默认 special 达到约 75% 后新小块回普通 vdev。`autotrim=on` 异步汇集 ZFS 释放范围，让三个 mapper 的底层映射失效；每月继续 scrub。大文件的原始两份数据列约 25.46 TiB，建池的实际可用量以 `zfs list` 为准。 [RAIDZ 空间公式](https://github.com/openzfs/zfs/blob/zfs-2.4.1/module/zfs/vdev_raidz.c#L2186-L2206) · [special 分配](https://github.com/openzfs/zfs/blob/zfs-2.4.1/module/zfs/spa_misc.c#L2146-L2182) · [TRIM](https://github.com/openzfs/zfs/blob/zfs-2.4.1/module/zfs/vdev_trim.c#L65)

## 4. I4 安装存储依赖链

### 安装启动单元

首装由 `i4-disks` 完成。重装系统、盘上布局不动时手动做这一段：恢复 `/etc/z8-storage/{hybrid.tsv,storage.env,cold-layout.json}`，清单须与原数据及索引几何一致。

```bash
sudo install -m 0755 storage/{z8-storage,z8-cold,z8-cold-scan,z8-cold-health} /usr/local/sbin/
sudo systemctl mask zfs-import-cache.service zfs-import-scan.service
sudo install -m 0644 storage/systemd/{z8-dmzoned.service,z8-zpool.service,z8-cold.service,data-other.mount,z8-cold-scan.service,z8-cold-scan@.service,z8-cold-health.service,z8-cold-health.timer,z8-cold-selftest.service,z8-cold-selftest.timer} /etc/systemd/system/
sudo install -d -m 0755 /data/other /srv/buildbarn/tiered
sudo systemctl daemon-reload
```

两条链共享 `z8-dmzoned.service`。ZFS 链用 `z8-zpool → data-other.mount`，至少要 SATA4–6 中两个健康 mapper 和 p9。冷库链用 `z8-cold → z8-buildbarn`，仅需 p5 和已经初始化且可用的冷盘。开机各自启动，停机逆序。重装复用时，清单恢复好后执行：

```bash
sudo systemctl enable --now data-other.mount z8-cold.service
bash host/run-step.sh i4-status
```

首装的 `z8-cold init` 写 `/etc/z8-storage/cold-layout.json`，启用清单为空。此前若已按 6,519 区初始化，停 cache、worker 和 `z8-cold.service`，把旧清单另存再 `init`，按本节重建冷分片索引和 checkpoint，并退役 CMS。GPT 和一般数据池可沿用。`z8-cold.service` 建出最多 32 个 `/dev/mapper/z8-cold-sataN-S` 及 32 个 `z8-index-sataN-S`。数据每分片 6,510 区、1,747,514,818,560 B，索引每段 28,454,158,336 B。`dm-linear` 以 512 B 扇区计数，边界按 256 MiB 对齐，索引设预读为 0。`/run/z8-cold/cold-layout.json` 记录本次有效分片，`/run/z8-cold/compose.json` 只授权相应裸设备。`/etc` 那份是持久清单，`/run` 每次启动重建。

已有 v2.20 池的迁移须先备份 `/data/other`、验证外部恢复源、停止 Buildbarn，禁用并卸载旧冷库的两个挂载单元，再导出旧池、停 mapper。此版本重建 D4800X 分区与三盘池，从外部恢复普通数据。旧冷 CAS 和所有 CMS 是可丢缓存。保留 AC。热 CS 的容量和索引同时更改，旧热 CS 块、索引、checkpoint 应整套退役后再启动。全新安装跳过迁移。

### 冷库连续覆写

**只在冷库首次初始化索引前跑这两项覆写。** `z8-cold init` 只给新建的持久清单写入 `i4Eligible=true`。两条命令都先持有扫描锁，由 `z8-cold i4-list` 核对四路设备、持久空清单、停服及裸设备无人打开，并检查 P4618 上全部 32 片的 checkpoint 目录。第一次 `reset` 在清零任何一个索引前就把资格持久关掉，`disable` 也会关闭资格。旧清单缺此字段、执行过 `disable all`、或恢复了首装清单但旧 checkpoint 目录仍在时，守卫都会拒绝覆写。复用、升级与故障恢复跳到相应恢复步骤。保留旧清单，避免手改资格字段。

从 `z8-kit` 目录运行，日志放 P4618。提示时输入 `EMPTY-COLD`。四盘各预写 `sataN-0` 开头 72 GiB，再原址覆盖三遍，每 5 秒采样缓存水位。最后两遍各要求合计至少 150 MB/s，计时含最终 flush。完成后释放这 72 GiB 的测试范围。查看 NVMe 温度、节流和 I/O 错误。

```bash
mkdir -p ~/z8-burnin
bash host/run-step.sh i4-cold-aging "$HOME/z8-burnin"
```

**本机 2026-12-29 通过，`exit 0`。** 预写 519 秒，三遍覆盖为 350、354、353 秒，四盘合计约 875 MB/s，每盘约 219 MB/s；WD 给 14 TB 型号的最大持续速度是 [233 MB/s](https://gzhls.at/blob/ldb/c/2/a/2/4d09fe55fb3e0a0305c861986678cdab2d80.pdf)。缓存到 70% 占用前，SATA0–3 各写了 38.58、39.10、27.60、36.33 GiB。测完读内核计数，SATA0–3 的盘各写入 322、323、319、334 GiB，忙 1549–1564 秒，即 219–232 MB/s，一直在线速。比测试的 288 GiB 多出的部分与预写那遍多用的时间相符，说明空盘首次写入时有数据搬了两次。

**编译缓存固定放硬盘。** 这两项测试只用来看速度是否正常，不达标时按盘查原因，不改放 P4618。下面的交错覆盖因此可以跳过，本机没有跑；真实负载的水位在 I5 用 `i5-cold-watermark` 记录。

下一条命令模拟冷 CAS 轮转复用旧块。每片在块 8、9、10 的开头各选 16、8、4 GiB，即每盘 24 个窗口、224 GiB。第一遍逐窗口预写，第二遍在相同偏移逐窗口顺序覆盖，第三遍在原处按 4∶2∶1 做 24 路交错覆盖。四盘并行，每遍的窗口和字节数相同，每盘从数据缓存区全部空闲开始。三遍之间保留已写映射，三遍完成且缓存回落后只 discard 写过的窗口。两项合计每盘写入 `4 × 72 + 3 × 224 = 960 GiB`。 [Buildbarn 复用块的实现](https://github.com/buildbarn/bb-storage/blob/ca3d8b49a5/pkg/blobstore/local/block_device_backed_block_allocator.go#L177-L189)

```bash
bash host/run-step.sh i4-cold-interleaved "$HOME/z8-burnin"
```

每盘在终端分别打印 `foreground_s`（fio 返回，含最终 fsync）、`reclaim_s`（随后等到 dm-zoned 报告全部可用缓存区空闲）和 `total_s`（两者之和）。`watermark-*.tsv` 每 5 秒采样。`interleaved-summary.tsv` 按盘列出两遍覆盖的三个时间、含回收吞吐、比值和最低空闲区数。等量写入时，`total_ratio = baseline_total_s / interleaved_total_s`；四盘分别达到 0.70 才通过。这个门槛是工程目标。单盘回收超过 900 秒会标失败，终端留下最后的空闲区数，日志保留已取得的前台时间。先查该盘水位、介质和温控。 [缓存增长策略](../buildbarn/README.md#冷库只写三个-new-块)

测完清零索引、建立空 checkpoint、启用已初始化分片。`reset all` 只用于首次或全量重建，整张索引分区约 848 GiB 会被清零，终端逐个报告。未达到门槛时按盘看 `watermark.tsv` 与 NVMe 温控。四块冷盘都不可用时才用[全 XFS 回退](../buildbarn/README.md#全-xfs-回退)，它和 `/data/other` 可以同时运行。

```bash
sudo z8-cold reset all
sudo systemctl restart z8-cold.service
sudo z8-cold check
```

### ZFS 同步写与 scrub

先确认 `/data/other` 的源，再写一份 8 GiB 临时文件；另开终端观察 `zpool iostat -vlyP z8data 1`、`/proc/spl/kstat/zfs/zil` 的 commit 计数、p9 写 I/O 和 fio 的同步 p95/p99。同步写先看日志，最终数据仍由 RAIDZ1 落盘。scrub 验毕后移除文件。

```bash
test "$(findmnt -n -M /data/other -o SOURCE)" = z8data/other &&
    sudo fio --name=zil-burnin --filename=/data/other/zil-burnin.bin --size=8G \
        --rw=write --bs=128k --ioengine=psync --direct=0 --fdatasync=1 --end_fsync=1 &&
    sudo zpool scrub -w z8data &&
    sudo zpool status -v z8data &&
    sudo rm -- /data/other/zil-burnin.bin
```

每月 scrub 的定时器和池的自动 TRIM 已由 `i4-disks` 打开。

**本机 2026-12-29 通过。** 128 KiB 同步写 293 MB/s，每次 `fdatasync` 平均 0.36 ms、p99 0.69 ms。scrub 修复 0 B、0 错误，池 `ONLINE`。冷库 `32 active`。I4 完成。

### 缺盘停机恢复

盘坏了才用到这一节，首装不做拔盘演练。停机换设备前从服务链停到 mapper，关机后动线：

```bash
sudo systemctl stop z8-buildbarn-worker.service z8-buildbarn.service z8-cold-scan.service 'z8-cold-scan@*.service' z8-cold.service
sudo systemctl stop data-other.mount z8-zpool.service z8-dmzoned.service
```

SATA0–3 缺一块时按 24 个分片运行，ZFS 不受影响。SATA4–6 缺一块时池为 DEGRADED，32 个冷分片仍可用。整张 D4800X 缺席时两者都由设备守卫拦下，系统仍可 SSH。短时缺席的原盘按原端口接回，冷盘带着原索引和 checkpoint 直接回归，ZFS 等 resilver 完成。

冷盘永久换盘以 SATA0 为例。关机换盘、重启，更新 `/etc/z8-storage/hybrid.tsv` 中该槽的 ATA by-id，再执行下面的命令。开机时启用的服务会自动拉起；重启后先停冷库应用、扫描及冷分片，显式运行 `map` 补装新 mapper。`reset sata0` 清空该盘八份索引和 checkpoint。只重建一片时可传完整分片名。

```bash
sudo systemctl stop z8-buildbarn-worker.service z8-buildbarn.service z8-cold-scan.service 'z8-cold-scan@*.service' z8-cold.service
sudo z8-cold disable sata0
sudo z8-storage format 0 --replace
sudo z8-storage map
sudo systemctl start z8-cold.service
sudo z8-cold reset sata0
sudo systemctl restart z8-cold.service
sudo z8-cold check
```

当天无法重建时保留禁用状态，按剩余分片启动。加回时降级阶段落到替代分片的部分对象可能再次 miss。恢复 cache 和 worker 前按 [Buildbarn 恢复](../buildbarn/README.md#冷分片恢复与-cms)处理 CMS。

ZFS 盘永久损坏时先在 `zpool status -gP z8data` 里记失效 vdev GUID。关机换盘、重启并更新 `/etc/z8-storage/hybrid.tsv`，以 SATA4 为例显式补装 mapper 后替换。池已降级导入时可继续挂载，未导入则先启动 `data-other.mount`。替换设备仍须达到 ZFS 要求的大小。

```bash
sudo z8-storage format 4 --replace
sudo z8-storage map
sudo z8-storage check-map 4
sudo systemctl start data-other.mount
sudo zpool replace z8data OLD_GUID /dev/mapper/hc620-4
sudo zpool status -gP z8data
```

等待 resilver 完成。临时掉线的原盘保持原配对，按需用 `zpool online` 恢复。只丢 p5 内容或 P4618 的 checkpoint 时，停 cache 和 worker，用 `z8-cold disable all` 后重新初始化索引及状态。若冷盘不足四块，就对已接盘逐个运行 `reset sataN`。几何记录的备份只能恢复清单。

若整张 D4800X 永久损坏，原冷库和池需重建。停 cache 和 worker，先用 `sudo z8-cold disable all` 清空持久有效清单，`init` 不会替换既有清单。按 I4 重建 GPT，更新 `/etc/z8-storage/storage.env` 的整卡 by-id，**七个 mapper 均以 `z8-storage format N --replace` 重新格式化**。重建三盘池后回填新 `Z8_POOL_GUID`，从外部备份恢复 `/data/other`。保留已关闭首装资格的持久清单，跳过两项 I4 冷库覆写，直接运行 `reset all` 装回冷分片。保留 P4618 的有效热 CS 与 AC，退役 CMS。恢复后留一份 [FIT 与机器外记录](../host/FIT-RECOVERY.md#每个阶段留一份到另一台机器)。

### 冷库介质扫描

冷 CAS 没有冗余，逻辑扫描找到坏块只能写零；读一遍 50.86 TiB 要按四盘线速占用一昼夜以上，并计入硬盘的年负载额度。因此定时任务只做两件事，全量逻辑读取留给有证据的盘。

- **每月自检。** `z8-cold-selftest.timer` 每月 8 日让 SATA0–3 各自启动 SMART 扩展自检。表面扫描由盘在后台完成，主机 I/O 优先，断电或重启会中止当次自检。
- **每日取证。** `z8-cold-health.timer` 每天读四盘的 SMART 和上次检查以来各次启动留存的内核日志。组装冷盘时保存本次 boot ID、`sdX` 和含序列号的 ATA by-id，巡检按报错那次启动的映射认盘。这一步登记失败不影响冷库组装，当天的巡检会补记。遇到旧版未记录的映射、同次启动盘符被复用或其他设备，只报告 boot ID 和盘符供人工核查。某盘出现 `critical medium error`、新的自检读失败或待处理扇区增加时，只对该盘启动 `z8-cold-scan@sataN.service`。首次运行把二手盘已有的失败自检记为历史，当前待处理扇区大于 0 仍会触发；换盘后序列号变了，该槽按首次运行重新记。状态存 `/var/lib/z8-cold-health`。
- **扫描跑完才销账。** 检查发现证据时在状态目录写 `scan-owed-sataN`，该盘的扫描跑完（退出 0 或 1）才删除它，扫描期间又有新证据时保留。扫描没能启动，或被重启、停 `z8-cold.service` 打断时，之后每天的检查会再启动一次，直到跑完。先持久写入扫描请求和 SMART 基线，最后才更新 `journal.cursor`。写盘失败会从原游标重读；内核日志里的介质错误不依赖当天能否读到 SMART。跨重启读取要求 journal 持久保存，已轮转删除的记录无法补读。`z8-cold.service` 没运行时当天的检查不执行，证据留到下一次。

逻辑扫描每盘串行八片，以 4 MiB 直接读；遇 `EIO` 或 `ENODATA` 才下探到 4 KiB，同一块连续两次读取失败才写零，flush 后直接读回。每片会打印字节数和逻辑偏移，退出 1 表示修过，2 表示缺盘或未完成。多块盘同时触发时按锁排队。扫描会同构建读流量竞争，按日志看进度。出现 SATA 介质错误先用 `lsblk -S`、`journalctl -k -b` 对照实际 ATA by-id。物理 LBA 经过 dm-zoned 映射，不能直接当逻辑偏移。修复后的 4 KiB 逻辑读取成功也不能证明固件重映射了原 LBA。持续报介质错误时按坏盘处理。`z8-cold-scan.service` 保留给手动四盘全量扫描。

```bash
sudo journalctl -u z8-cold-health.service -u z8-cold-selftest.service -u 'z8-cold-scan@*' -n 100 --no-pager
sudo smartctl -l selftest /dev/disk/by-id/ata-REPLACE_SATA0
sudo flock -n /run/lock/z8-cold-scan.lock /usr/local/sbin/z8-cold-scan sata0
```

同一冷盘反复报同一介质错误且 `dmsetup status` 的空闲 cache 区数迟迟不回升时，立即对该盘运行上面的单盘扫描。合并被坏块中断后会重新排队，候选未变时可能继续读同一坏块。写零落入缓存后旧位置不再有效，回收可以跳过它。回收仍停滞就保留日志并按坏盘处理。 [回收失败与重排](https://github.com/torvalds/linux/blob/v7.0/drivers/md/dm-zoned-reclaim.c#L393-L514) · [缓存写入的位图更新](https://github.com/torvalds/linux/blob/v7.0/drivers/md/dm-zoned-target.c#L281-L291)

直接读出 I/O 错误时 Buildbarn 会回报错误；逻辑位置恢复可读但内容校验失败后，Buildbarn 才淘汰该块及同分片更旧的块。I5 用隔离的裸设备演练。

## 5. I5 交给 Buildbarn

**一步装好。** 从 `z8-kit` 目录依次运行：

```bash
bash host/run-step.sh i5-setup
bash host/run-step.sh i5-buck2
```

`i5-setup` 完成 I5.1、I5.2 和 I5.3 的定时器，镜像的构建和下载最花时间。中断后可以直接重跑。`i5-buck2` 安装 Buck2 2026-11-15，把 [`buildbarn/example`](../buildbarn/example) 复制成两棵工作树：第一棵必须在 worker 上编译，第二棵必须命中缓存，最后打印 `PASS`。下面的分步命令用于升级、排错和全 XFS 回退。

### I5.1 软件、目录与单元准备

主方案和全 XFS 回退从 `z8-kit` 根执行：

```bash
sudo apt install docker.io docker-buildx docker-compose-v2 curl jsonnet jq sysstat
sudo systemctl enable --now docker.service
sudo install -d -m 0755 /opt/z8-kit /srv/buildbarn/tiered
sudo install -m 0755 buildbarn/z8-buildbarn-check /usr/local/sbin/
sudo cp -a --no-preserve=ownership buildbarn /opt/z8-kit/
sudo install -m 0644 storage/systemd/{z8-buildbarn.service,z8-buildbarn-worker.service} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemd-analyze verify /etc/systemd/system/z8-buildbarn{,-worker}.service
cd /opt/z8-kit/buildbarn
sudo docker compose -f compose.tiered.yaml -f compose.worker.yaml build cache scheduler
sudo docker compose -f compose.tiered.yaml -f compose.worker.yaml pull runner-installer runner worker
sudo docker compose -f compose.yaml pull cache
```

`build cache` 在本机构建[带顺序填库补丁的 bb-storage](../buildbarn/README.md#冷库只写三个-new-块)，构建中先跑补丁的验收测试，需要几分钟。最后一行取上游镜像，留给全 XFS 回退。worker 单元依赖 I1 装的 `z8-cpu-power-limit.service`，`verify` 报找不到它时先按[安装手册](../host/INSTALL.md#首启后先装-cpu-功耗上限)装好。

主方案在 P4618 上创建热存储目录，在 PMem 模型卷上创建热 CS 索引目录并设 2 MiB extent 提示。固定镜像默认 UID 0，使用 rootful Docker 默认用户映射。Compose 由 `z8-cold.service` 生成 `devices` 列表及容器可见的固定路径，启动前守卫核对所有可用切片的表和大小、活动分片的 checkpoint、热层 XFS 路径、热索引目录的 DAX 挂载与 extent 提示，以及既有文件几何。模型卷暂不可用时按 [热 CS 索引的位置](../buildbarn/README.md#热-cs-索引的位置)把索引放回 P4618。

```bash
(
    set -eu
    findmnt -rn -M /srv/pmem-model -t xfs -O dax=always
    sudo install -d -m 0755 /srv/buildbarn/tiered/{cs-hot,cms,ac}/persistent_state /srv/pmem-model/bb-hot-index
    sudo xfs_io -c 'extsize 2m' /srv/pmem-model/bb-hot-index
    sudo z8-buildbarn-check
    sudo docker compose -p z8-tiered -f compose.tiered.yaml -f /run/z8-cold/compose.json config --quiet
)
```

### I5.2 分核与启动

按 [CPU 分核与 runner 归属](../host/CPU-PLACEMENT.md#生成并安装) 安装 slice 及 runner drop-in。全 XFS 回退按 [专用命令](../buildbarn/README.md#全-xfs-回退) 启动。主方案先起 cache，再起 worker：

```bash
sudo systemctl enable --now z8-buildbarn.service
sudo cat /run/z8-cold/cold-layout.json
sudo systemctl enable --now z8-buildbarn-worker.service
ss -ltn 'sport = :8980'
```

### I5.3 损坏对象和定时扫描

先从仓库根运行隔离演练。脚本用 I5.1 构建的 bb-storage 镜像和两个临时 loop 设备。它先核空分片的前七个对象按 4:2:1 落在三个块里，确认运行的是带补丁的镜像；上游镜像会把七个都写进同一个块。再写坏单个测试对象，核 `NotFound`、重传读回与淘汰日志。全 XFS 回退跳过本节。

```bash
sudo python3 -B tests/cold-cas-smoke.py
```

从 `z8-kit` 根执行下面命令。Xubuntu 默认的 `Storage=auto` 在 `/var/log/journal` 存在后可持久记录；若手工设过 `Storage=volatile`，先改回 `persistent` 并重启 `systemd-journald`。升级已启用旧版全盘月扫的机器时，先按 I4 安装新版脚本和单元，再运行同一命令。脚本停用并移除旧 `z8-cold-scan.timer`，保留手动全扫服务，重载 systemd、登记当前盘符后启用两个新 timer。第一次全量构建期间从 `z8-kit` 根另开终端采样，完毕按 Ctrl+C，日志末尾有四盘各自的最小空闲 cache 区数。I7 同样采一次。多次达到 70% 且写入确实受阻时，再评估前 944 GiB 配比。

```bash
sudo mkdir -p /var/log/journal
sudo systemd-tmpfiles --create --prefix /var/log/journal
sudo journalctl --flush
sudo bash storage/enable-cold-maintenance.sh
systemctl list-timers 'z8-cold-*.timer'
bash host/run-step.sh i5-cold-watermark
```
