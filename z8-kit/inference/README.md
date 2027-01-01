# DeepSeek-V4.1-Flash 推理部署

**2026-12-29：目标模型改为 1214，引擎改测 Maya。** 本页“1214 实测”一节是当前要做的两步。其后各节是 1017 与 llama.cpp v1.0.0 的旧方案，实测有结果前留作备用，不要照着下载 1017。

## 1214 实测（Maya）

DeepSeek-V4.1-Flash-1214 在 2026-12-14 发布，Artificial Analysis 智能指数 40，在能本地部署的 Flash 模型里与 Ling 3.3 Flash（41）并列最高。 [1214 模型卡](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1214) · [智能指数](https://artificialanalysis.ai/models/deepseek-v4-1-flash)

**引擎用 Project Maya v1.2.45。** 它原生支持 V100（CUDA 12），把最常用的专家放显存，其余由 CPU 从内存计算，Engram 表留在盘上按行读。它按显存加内存合计算容量，本机是 64 GB 加 192 GiB。 [Maya](https://github.com/mw00/project-maya) · [内存说明](https://github.com/mw00/project-maya/blob/v1.2.45/docs/MEMORY.md)

**量化用 Maya-M。** 专家约 2.5 位（IQ3_XXS 与 IQ2_XXS），其余权重 Q8_0，需 172 GB 显存加内存。作者在 4,655 道题上测得保住原模型 99.0% 的分数，KL 散度 0.086。下载共 338 GB，其中 Engram 表 161 GB。 [Maya-M 模型卡](https://huggingface.co/peasantsmith/DeepSeek-V4.1-Flash-1214-Maya-GGUF)

**一条命令跑完，SSH 断了也不停。** 下载加测试要几个小时，中间不需要人。终端关闭时 Maya 本来会像收到 Ctrl+C 一样停下，SSH 掉线就是这种情况；这一步让自己和它启动的所有程序忽略挂断信号，照常写日志。在 Ubuntu 26.04 的环境里试过：终端中途关闭，不加这层保护运行立刻结束，加了以后跑完全程。 [Maya 对终端关闭的处理](https://github.com/mw00/project-maya/blob/v1.2.45/maya.py#L9213-L9225)

```bash
bash host/run-step.sh i6-maya-all
```

开头打印日志路径，断线后用 `tail -f` 那个文件接着看。它先确认 CPU 限功率服务在运行，然后依次跑下面五步，哪一步失败就停在那一步。各步也可以单独重跑：

```bash
bash host/run-step.sh i6-maya-setup
bash host/run-step.sh i6-maya-bench
bash host/run-step.sh i6-maya-calibrate
bash host/run-step.sh i6-maya-bench
bash host/run-step.sh i6-maya-load
```

第一步做这些事，都可重跑：

1. 装 Ubuntu 26.04 自带的 `nvidia-cuda-toolkit`（CUDA 12.4，连带 g++ 13）。CUDA 13 不能给 V100 编译。安装前先模拟一遍，若会带入 580 以外的 NVIDIA 驱动分支就停下，什么都不装。
2. 把 Maya 的 v1.2.45 提交取到 `~/project-maya`。
3. 在模型卷建 `/srv/pmem-model/maya`，设 2 MiB 分配提示。
4. 运行 Maya 自己的安装流程：只用四张 V100（P1000 留给桌面），编译 `maya-ds4`，用 curl 续传下载各文件并逐个核对大小与 SHA-256，生成配置但不启动服务。纯文本模式，不带视觉，上下文每路 128K。

第二步运行 Maya 自带的测速：三个问题的生成速度，以及 2K、8K 提示词的读入速度，结果写到 `~/project-maya/maya-bench.txt`。测速时 `z8-infer.service` 未启动，Maya 能用全部 CPU；编译农场应空闲。每次测速只启动一次引擎，先答一题热身，但显存里的热专家集合还没跟上对话，所以这个数偏保守。 [测速标准](https://github.com/mw00/project-maya/blob/v1.2.45/tools/maya_bench.py#L1-L13)

第三步让 Maya 自己调两项只能在启动时定的设置：几张卡合算一层（`--tp`），以及 CPU 专家用多少线程。每种组合启动一次引擎，留下最快的，然后再测一次速作对比。 [校准做什么](https://github.com/mw00/project-maya/blob/v1.2.45/tools/calibrate_ds4_tp.py#L1-L20)

最后一步是多人压测：让 Maya 自带的 4 个脚本化编程 Agent 跑 15 分钟，前 3 分钟算预热，先后对两种服务各跑一遍：4 个并发槽，以及 4 个并发槽加会话保留（参数写作 `4k`）。它报告每路生成速度、首字等待和总吞吐，结果在 `~/project-maya/runs/`。有请求失败时照样跑完其余设置，打印各类错误的条数，最后才报失败；结束后两分钟仍没答完的请求记为 `drain timeout`。 [压测说明](https://github.com/mw00/project-maya/blob/v1.2.45/docs/AGENT_BENCH.md)

### 本机实测（2026-12-31）

下载 338 GB 经 Wi-Fi 用了 14 小时，编译 6 分 20 秒，装载模型 45 秒。

| 项目 | 结果 |
| --- | --- |
| 单路生成，带 DSpark 草稿 | 合计 45.2 tok/s：聊天 34.1，代码 49.6，工具调用 59.5 |
| 单路生成，不带草稿 | 合计 30.1 tok/s |
| `--bench` 的生成速度 | 两次的中位数是 54.2 和 41.6 tok/s，单次在 37.0 到 59.3 之间 |
| 冷读提示词 | 2K 约 130 tok/s，8K 约 340 tok/s，16K 463 tok/s |
| 校准 | 没有可改的：三种 `--tp` 实际都是每卡一组，39 线程与 52 线程一样快 |
| 引擎内存 | 127 GB，全在 DDR4：节点 0 是 55.7 GB，节点 1 是 71.6 GB，PMem 节点为 0 |
| 显存 | 四张 V100 各用 15.7 到 15.9 GB |
| 4 个 Agent 压 2 个槽 | 过载：合计 3.2 tok/s，首字等待中位数 244 秒，每路生成中位数 5.7 tok/s，16 个请求里 4 个失败 |
| 4 个 Agent 压 4 个槽 | 过载：合计 1.0 tok/s，首字等待中位数 131 秒，每路生成中位数 0.6 tok/s，12 分钟完成 15 个请求 |
| 4 个 Agent 压 4 个槽，加会话保留 | 仍过载：合计 7.0 tok/s，首字等待中位数 47 秒，每路生成中位数 4.0 tok/s，12 分钟完成 35 个请求 |

`--bench` 每次只答三题、每题 256 个 token，两次之间差两成多，所以单路速度以安装时那次三类各 384 个 token 的测量为准。

**2 个槽带不动 4 个 Agent，原因是换入换出。** 槽不够时，新请求占用最久没用的那个槽，原来的对话下次回来要从头重读。Agent 的系统提示词有 30K，按本机的读入速度重读一次要一分钟以上；而有提示词在读时，正在生成的请求每读一段才写一个 token。 [槽的分配与分段读入](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-v41-flash-several-requests-at-once)

只加槽不够：Agent 定期的检查请求也要占槽，4 个槽照样互相挤。`MAYA_DS4_SLOT_KEEP=1` 把被挤出去的对话整份留下，回来时只读新增部分，吞吐是不开时的 7 倍，正式服务要开。 [会话保留](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-conversations-kept-an-agents-parent-and-workers-on-one-model)

**开了会话保留仍带不动 4 个 Agent，瓶颈是读提示词。** 压测全程平均有 5 个请求在排队，新增内容的读入速度只有 40 到 250 tok/s，生成被夹在一段段读入之间。四张卡各管一段层，提示词按接力读：短于一块（本机 16K）的提示词全程只有一张卡在算，显存放不下的专家每块都要从内存经 PCIe 3.0 x8 送一遍。 [接力读入](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-long-prompts-on-a-layer-split-ds4_split-several-gpus)

Maya 对这种布局有两个默认不开的设置，`i6-maya-read` 把它们各测一遍：

```bash
bash host/run-step.sh i6-maya-read
```

- `DS4_FLOW_COPY_DMA=1`：专家从内存里的拷贝直接送进显卡，不再先经一道中转缓冲。Maya 文档称中转在 PCIe 3.0 上每卡约 2.7 GB/s，四张卡都在等它。
- `DS4_CHUNK_AUTO=1`：把提示词切成小块，四张卡同时有活干。块的边界变了，回答会有细微差别。

这一步先后用不改、各开一项、两项都开跑四次测速，再用读 8K 提示词最快的那组重跑带会话保留的压测，共约 35 分钟。和 `i6-maya-load` 一样，SSH 断了不停。每次测速后打印引擎对最后一个 8K 提示词的统计：每张卡收到多少专家、从哪里来、计算等了多久。

也可以自己指定要比的几组设置，每组一个参数：

```bash
bash host/run-step.sh i6-maya-read 'DS4_CHUNK_AUTO=1' 'DS4_CHUNK_AUTO=1 DS4_YOCO_FLOW=1'
```

**实测（2027-01-01）：这两个设置都不开。**

| 设置 | 读 2K | 读 8K | 生成 |
| --- | --- | --- | --- |
| 不改 | 129 tok/s | 340 tok/s | 49.4 tok/s |
| `DS4_FLOW_COPY_DMA=1` | 128 | 340 | 46.7 |
| `DS4_CHUNK_AUTO=1` | 127 | 240 | 46.6 |
| 两项都开 | 127 | 238 | 46.7 |

DMA 没有变化，切小块让 8K 读入慢了 29%。随后用不改的设置重跑带会话保留的压测，结果与前一次一致：36 个请求，合计 6.2 tok/s，首字等待中位数 42 秒。

各次冷读的耗时能用同一个算式对上：每张卡处理一块约 3.3 秒固定时间加每 token 0.34 毫秒，四张卡接力是四倍。2K、8K、16K 各一块，算出 16、24、35 秒，实测 15.9、24.1、35.2 秒；8K 切成 8 块是 11 段各约 3.1 秒，实测 34.1 秒。所以每次读入约 13 秒的固定开销，块切得越多付得越多。这 13 秒里是什么，还没有实测。

**层内拆（tensor parallel）也不值得。** 用 `MAYA_DS4_TP_GGUF_UNEVEN=1 DS4_FLOW_TP=1` 跑 `i6-maya-calibrate`，三种分法都成了组：

| 分法 | 生成 | 读 16K |
| --- | --- | --- |
| `--tp 1`，每卡一段层 | 44.8 tok/s | 464 tok/s |
| `--tp 2`，两组各两张卡 | 41.2 | 493 |
| `--tp 4`，四张卡合算每一层 | 45.3 | 464 |

`--tp 2` 读入快 6%、生成慢 8%，`--tp 4` 与现在没有差别，配置保持 `--tp 1`。这也说明固定开销不能简单归因于四条 PCIe 链路轮流传输：若是那样，合算时四条链路同时传，读入应明显变快。 [层内拆的说明](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-tensor-parallel-2-on-mayas-own-quants)

**那次层内拆没有用上 NVLink。** 合算的几张卡每层要把各自的部分结果加起来，Maya 默认让这些数经主机内存往返；`DS4_AR_P2P=1` 才把它们放在组里第一张卡的显存里，其余的卡经卡间直连去取。本机四张 V100 两两之间各有两条 NVLink。`i6-maya-layout` 把两种情况各测一次速：按层流水（`pipeline`）、四张卡合算经主机（`together`），共约 8 分钟，不含压测。也可以点名要测的分法，每种约 4 分钟：`pipeline-direct` 是流水加 `DS4_FLOW=0`；`together-direct` 是合算但提示词不走流式传输，这是 Maya 对合算的默认；`mesh-push`、`mesh-pull` 和带 `-flow` 的两种要先打下面的补丁。

**不要开 `DS4_AR_P2P=1`。** 2027-01-01 用它测四张卡合算经 NVLink 时，读完 2K 提示词（166 tok/s，流水是 129）后，在第一个 8K 提示词中途整机失去响应，SSH 断开，只能断电重启。原因还没有从日志确认，这一组已从步骤里拿掉。

```bash
bash host/run-step.sh i6-maya-layout
```

每次测速都开引擎的两项统计，结束后打印：模型怎么放、卡怎么成组、汇总走哪条路；每个提示词的时间花在注意力、路由、专家还是层间交接；每张卡收到多少专家、计算等了多久。完整的引擎日志存在 `~/project-maya/runs/layout-*.log`。每种分法用一份改了 `--tp` 的配置副本，Maya 自己的配置不动。 [汇总走哪条路](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-tensor-parallel-2-on-mayas-own-quants)

**死机之后先跑 `i6-crash-report`。** 它打印上一次启动的内核日志末尾，以及其中有关显卡、卡间链路、硬件错误和死锁的行；再打印本次启动的硬件事件、显卡清单和卡间拓扑、被打断的那次 `i6-maya-layout` 的完整日志、引擎最后一次测速的关键行，并删掉那次留下的配置副本。

```bash
bash host/run-step.sh i6-crash-report
```

**`i6-nvlink` 单独测卡间直访。** 它编译 `host/peer-sum.cu` 并在全部 V100 上运行，每一对卡之间同时有流量，结果逐字核对，卡数 2 到 16 都行。这是对称汇总的数据通路，有两种走法，各测一遍：拉，每张卡把自己的一份数据和直接从其他各卡显存里读来的数据相加；推，每张卡把自己的数据写进其他各卡显存里的收件区，各卡再把收到的加起来。远程读要等回应，远程写不用，两者速度可能差很多，补丁用哪种由这个结果定。每种走法跑三轮：显卡空着；同时有主机锁页内存经 PCIe 往卡里拷；再加上每张卡先占掉 11 GiB 显存。每轮数据量逐级加大，到每卡 512 MiB。拉在前，推在后：死机那次各卡做的正是往别的卡里写。每个结果先落盘再跑下一个，死机后 `~/z8-burnin/nvlink/progress.txt` 里能看到跑到了哪。

```bash
bash host/run-step.sh i6-nvlink
```

测试期间它让内核在检测到死锁时 30 秒后自动重启，结束后恢复原设置；内核察觉不到的卡死仍然要按电源键。

**先试 `DS4_FLOW=0`。** 这个开关在 v1.2.45 源码里有，文档没写：设为 0 后，提示词里的专家不走流式传输，改由锁页内存直接送。跳层被禁用的条件只对流式传输成立，所以关掉以后按层流水也能跳层，而且切点可以落在块的中间，不必切小块。有人在三张 32 GB 的 V100 上用同一个模型实测：读 8K 从 661 提到 838 tok/s，读 16K 从 660 提到 976。本机用现成的步骤对比：

```bash
bash host/run-step.sh i6-maya-read '' 'DS4_FLOW=0'
```

[三张 V100 的报告](https://github.com/mw00/MayaEngine/issues/1972) · [开关的位置](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_model.cu#L7576)

### 卡间对称汇总（补丁）

四张卡合算时，每层要把各卡的部分结果加起来。v1.2.45 有三条路：经主机内存；`DS4_AR_P2P=1` 把缓冲区放在组里第一张卡上，其余的卡都去找它；两张卡一组时另有一条卡间直连。三张以上、每一对卡之间直接交换的做法，Maya 里没有：最接近的是一个未合并的提交，把卡按 NVLink 配对，对内直连，对间仍经主机。 [未合并的配对方案](https://github.com/mw00/MayaEngine/pull/1162) · [两卡直连的约定](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_kernels.cuh#L728-L746)

vLLM、SGLang 和 TensorRT-LLM 都有这种汇总：每张卡直接读其他卡的缓冲区，支持 2、4、6、8 张卡，两张以上要求全互联；小数据每张卡把别人的整份读来相加，大数据先分片求和再互相收集；卡之间用显存里的标志位互相等待。 [vLLM 的内核](https://github.com/vllm-project/vllm/blob/main/csrc/custom_all_reduce.cuh) · [TensorRT-LLM 的内核](https://github.com/NVIDIA/TensorRT-LLM/blob/main/cpp/tensorrt_llm/kernels/customAllReduceKernels.cu)

`inference/maya-mesh-allreduce.patch` 给 Maya v1.2.45 加上这条路，用 `MAYA_DS4_AR_MESH=push` 或 `pull` 打开，不设就和原来完全一样：

- **任意张卡。** 2 到 16 张走同一个内核，没有哪张卡是特殊的。每张卡有一块自己的缓冲区，只授权给同组的其他卡，不开放整张卡的显存。
- **两种走法。** `push`：每张卡把自己的部分结果写进其他各卡的缓冲区，各卡把收到的相加；`pull`：每张卡写进自己的缓冲区，其他卡来读。标志位一律写到等待方的显存里，所以等待只读本地。
- **两种形态，按数据大小选。** 解码时一个窗口的数据小，走一段：每张卡拿到其他卡的整行，自己相加。读提示词时一块数据大（512 KB 以上，三张卡起），走两段：一行切成每卡一份，每张卡只收别人在自己那一份上的部分结果，求和后把和发给其他卡。四张卡时每张卡要搬的数据从 3 行降到 1.5 行。这是照 Maya 2 的做法分的，分界取 vLLM 对四张卡以内用的值；`MAYA_DS4_AR_MESH_TWO_FROM=0` 关掉两段。 [Maya 2 的内核](https://github.com/mw00/MayaEngine/blob/v2.0.3/maya-core/gpu/q4k_tp_allreduce.h#L5-L13)
- **每张卡结果逐位相同。** 各卡按成员顺序相加，自己那份取自本地。数据按原样传，不像 Maya 2 那样压成 16 位，所以和不经舍入。
- **不会无限等，出错说得清。** 每次等待有上限（`DS4_PEER_AR_TIMEOUT_S`，60 秒）。失败时记下是哪张卡在等哪张卡的哪一步、是等到超时还是发现对方的步调和自己不一致，引擎在每轮结束时检查并打印 `MESH_AR_FAILURE`。内核在任何一张卡开始等待之前就在每张卡上加载好；Maya 只给两卡的内核做了这一步。 [加载时死等的说明](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_kernels.cu#L9144-L9147)
- **自己给调用编号。** 每次汇总轮流用两块缓冲区中的一块，靠调用的编号来选。补丁自己计数，标志位读到就清零。
- **启用前自检。** 引擎启动时让每张卡对一行小整数做四次汇总，两种形态都做，每张卡的结果都要和主机算的一致，否则这一组保持原来的走法，日志写明原因。
- **一行数据分段汇总。** 每段 8 MiB（`DS4_AR_MESH_PIECE_MIB`）。四张卡时每张卡多占的显存，`push` 约 84 MiB，`pull` 约 34 MiB；显存不够时这一组保持原来的走法，可以把段调小。

打补丁并编译，约十几分钟；`off` 撤掉补丁并编译回原样。补丁更新后再跑一次 `i6-maya-mesh`，它会先把旧版本换掉：

```bash
bash host/run-step.sh i6-maya-mesh
bash host/run-step.sh i6-maya-layout together-direct mesh-push mesh-pull
```

分法的名字后面加 `-one` 是全部走一段（如 `mesh-push-one`），用来量两段到底省了多少。

补丁验证到哪一步：

- **算法在主机上实际运行过。** 每个显卡线程做的事单独放在一个头文件里，`tests/mesh-allreduce.sh` 用主机线程代替显卡线程运行同一份代码：2、3、4、5、8、16 张卡，`push` 和 `pull`，一段和两段，各卡快慢不一，编号回绕，有一张卡不来，卡之间步调不一致。每张卡每次的结果都要和按成员顺序相加逐位相同，失败的几种都要报错且不改数据。
- **用 ThreadSanitizer 检查过读写顺序**：没有一个值在被写的同时被读。反过来故意改错四处（固定用一块缓冲区、改相加顺序、标志不清零、不等对方就读），测试或检查工具每次都能发现。
- **补丁版引擎为 `sm_70` 编译、链接通过**（Ubuntu 26.04 的目录树，CUDA 12.4），补丁能打上也能撤回。
- **没有在显卡上运行过。** 显存之间的读写、NVLink、内核加载，只有本机能验证。测 mesh 分法时，步骤让内核在检测到死锁时 30 秒后自动重启；引擎日志里没有 `mesh all-reduce` 这一行就判这一项失败，免得把别的走法的数当成它的。
- **没有验证的情形：** 请求在读提示词中途被取消时，各卡是否都做了同样多次汇总。不一致时引擎会报错停下，不会算错；但这意味着正式服务用它之前要专门测一次取消。和 `MAYA_DS4_GRAPHS=1` 不能同用，补丁会自己让开。

2027-01-01 合进来的第一版补丁有一个错，已在这一版改掉：它用引擎的调用编号来选缓冲区，而引擎在一次读入失败或被取消之后会把这个编号清零，补丁的标志位却留着旧值，之后的汇总可能不等对方写完就读，结果错而不报。第一版没有在显卡上运行过。 [引擎清零的地方](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_model.cu#L32778-L32797)

**第三个设置 `DS4_YOCO_FLOW=1`：长提示词跳过后半段的层。** 这个模型有 40 层，第 20 到 39 层只通过第 20 层留下的压缩 KV 看更早的 token，所以它们只需要在提示词最后约 2,700 个 token 上完整计算，更早的 token 上第 21 到 39 层可以不算，这些层的专家也不用送。回答除专家求和顺序外不变。Maya 默认只在所有层、或第 20 层以后的层都在同一张卡上时才这样做；本机四张卡各管一段，第 20 层以后跨两张卡，所以默认每个 token 都走完 40 层。`DS4_YOCO_FLOW=1` 把它扩到这种分法，但切点只能落在块的开头，本机一块 16K，所以要和 `DS4_CHUNK_AUTO=1` 一起开才有效，且只对约 3,700 token 以上的新内容起作用。切块本身要多付固定开销，按上面的算式估计长提示词只能快 5% 到 20%，没有测。 [跳层的原理](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-long-prompts-read-without-the-second-halfs-work) · [判断条件](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_model.cu#L32183-L32187)

**对照 Strata 0.2.48：没有可以拿来的东西。** 它的 DeepSeek 引擎移植自 Maya，代码量不到一半。0.2.44 之后它在多卡读提示词上加了两样：自动把提示词切成两三块让各卡同时工作，相当于 Maya 的 `DS4_CHUNK_AUTO`；提示词缓冲区借用专家槽位，Maya 已有 `DS4_BORROW`。跳层在 Strata 里仍限于单卡或后半段在同一张卡，没有 `DS4_YOCO_FLOW` 这样的开关。0.2.47 的 DeepSeek 提速来自收回闲置的中转槽位，发布说明给的是两张 3090 上读入快 12%。0.2.48 的发布说明没有 DeepSeek 的条目。 [Strata 的切块规则](https://github.com/Niko1221/Strata/blob/v0.2.48/engine/src/dsv41/ds4_model.cu#L15006-L15044) · [Strata 的跳层条件](https://github.com/Niko1221/Strata/blob/v0.2.48/engine/src/dsv41/ds4_model.cu#L14946-L14961) · [Strata 0.2.47 发布说明](https://github.com/Niko1221/Strata/releases/tag/v0.2.47)

第一次测速打印的内存只有 56 GB，是取样落在引擎退出的那几秒；现在保留各次取样里最满的一次。

### 内存落在哪里

显存放不下的专家，Maya 在装载时拷进内存，分成两份各放一路 CPU 的节点，再锁页供显卡直接取。本机有两点要留意：

- **Maya 把 kmem 的 PMem 也算作可用内存。** 它读的是全机 `MemAvailable`，本机约 1.2 TB，所以总会判定“放得下”并全部拷贝。这正是想要的结果，模型文件在 DAX 上，原地读就是 PMem 的速度。 [可用内存的算法](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_model.cu#L407-L419)
- **两路 DDR4 只是“优先”，不是“必须”。** 某一路的 DDR4 不够时，内核会把剩下的页放到别的节点，可能是 PMem，锁页后也不会再迁回。Maya 这样做是为了避免进程被内核杀掉。给进程加 `numactl --membind` 管不住这些拷贝，它们有自己的节点策略；要硬性限制得用 cgroup 的 `AllowedMemoryNodes`。 [分配方式](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_os.hpp#L590-L608)

Maya-M 拷进内存的专家实测是 116 GB，分给两路，空闲的机器每路 96 GiB 放得下，实测没有一页落到 PMem。`i6-maya-bench` 结束时会打印三样证据：引擎自己报告的拷贝数量和分卡方式，引擎进程在各 NUMA 节点上的内存（`numastat`，节点 0、1 是 DDR4，其余是 PMem），以及各卡显存占用。节点 2、3 上若有几十 GB，说明专家落到了 PMem，定正式服务时就给 `z8-infer.service` 加 `AllowedMemoryNodes`。

### CPU 现在做什么，还能做什么

两路共 52 个核，在 v1.2.45 里的分工（读源码和文档得到，本机各项占多少时间还没有量）：

- **生成时，CPU 算显存放不下的那些专家。** 每个 token 每层选 6 个专家，在显存里的由显卡算，在内存里的由 CPU 算，每个物理核一个线程，内存里的专家拷贝分成两份各放一路 CPU，各有一组线程。本机 116 GB 专家在内存里，所以生成速度有一部分是 CPU 决定的。引擎还会按本机测到的时间，把其中一些改成经 PCIe 送到显卡上算，两边同时完成。 [CPU 线程](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-the-cpu-lanes-threads) · [PCIe 分流](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-the-pcie-lane)
- **读提示词时，CPU 不算专家，只负责搬。** 内存里的专家每一块都要经 PCIe 送到显卡上算。让 CPU 分担一部分专家的开关（`DS4_PREFILL_CPU_EXPERTS`）只对 EXL3 格式有效，Maya-M 是 GGUF，用不上。 [开关的条件](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_model.cu#L8674-L8684)
- **指令集。** 这颗 CPU 有 AVX-512 但没有 VBMI，Maya 把它报成 AVX2，Maya-M 的低位专家走 AVX2 的内核。

还能做的，按代价排：

1. **不改代码，试两个生成侧的开关。** `MAYA_DS4_LANE_PAR_QUANT=1` 把低位专家的输入量化摊到各线程上，`MAYA_DS4_LANE_JOBS` 把小任务切细让更多线程分到活。两个默认都关，作者标注“未测前不开”，结果逐位不变。用 `bash host/run-step.sh i6-maya-read '' MAYA_DS4_LANE_PAR_QUANT=1` 对比，约 10 分钟。 [任务切分](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-cpu-lane-jobs)
2. **要改代码：读提示词时让 CPU 算那些很少被选中的专家。** 一个专家几十 MB，哪怕一块里只有两三个 token 选中它，也要整个送上显卡；CPU 算这两三行不需要送。Maya 对 GLM 默认就这么做，对 DeepSeek 只做了 EXL3。这可能是本机读提示词最大的余量，因为 NVLink 帮不上送专家这件事。做之前要先看两组数：`i6-maya-layout` 打印的每张卡收了多少 GB 专家、计算等了读取多少毫秒，以及它最后打印的 `lane-times.txt`（本机 CPU 算一个专家和经 PCIe 送一个专家各要多久）。 [GLM 的做法](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md)

### 测完基线后可调的项

按预期收益和把握排序，一次只动一项：

1. **`i6-maya-calibrate`**，上面第三步。已测，没有可改的。
2. **多人并发。** 槽数不少于同时在线的 Agent 数，开会话保留，保留目录放模型卷；读提示词的两个设置实测无益，不开。 [并发与会话保留](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md#deepseek-v41-flash-several-requests-at-once)
3. **让同一层跨卡合算。** 已测，没有收益，见上面的实测。Maya 自家的 GGUF 默认分不成组，四张卡各管一段层；`MAYA_DS4_TP_GGUF_UNEVEN=1` 允许按整块不均分来成组。 [设置说明](https://github.com/mw00/project-maya/blob/v1.2.45/docs/SETTINGS.md)
4. **给专家拷贝预留 2 MiB 大页。** 在两个 DDR4 节点上预留后，拷贝一定落在 DDR4，锁页的地址翻译也少 512 倍。代价是这部分内存在预留期间别的程序用不了。 [大页池](https://github.com/mw00/project-maya/blob/v1.2.45/src/ds4/ds4_model.cu#L13143-L13149)
5. **换 Maya-S 对比。** 太慢时再试。S 与 M 的两个 Engram 分片是同一份文件，只需多下 S 的四个模型分片，约 149 GB。

不升到 v1.2.48：v1.2.46 到 v1.2.48 只改了 Mistral 5 Nano 的引擎。v1.2.45 已含 v1.2.42 对多卡长提示词丢前文的修复。 [1.x 更新记录](https://github.com/mw00/MayaEngine/blob/v1.2.48/CHANGELOG.md) · [长提示词修复](https://github.com/mw00/project-maya/issues/2217)

### Maya 2（2027-01-01 评估，看到 v2.0.3）：暂不升级

Maya 在 2026-12-31 发布 v2.0.0，次日一天之内发布 v2.0.1、v2.0.2 和 v2.0.3，仓库改名 MayaEngine。这是重写：每个模型一个引擎的做法取消，旧的 DeepSeek 引擎（`src/ds4`，9.2 万行）整体删除，换成通用引擎 `maya-core` 加一个 761 行的 DeepSeek 模块。1.x 不再更新。 [v2 更新记录](https://github.com/mw00/MayaEngine/blob/v2.0.3/CHANGELOG.md)

它有本机想要的东西：

- **卡间对称汇总是自带的，而且是默认。** 卡与卡全互联时，各卡一跳直接读其他卡的数据；否则退到经主机汇总。这就是上面那份补丁在 1.2.45 上做的事。 [汇总方式](https://github.com/mw00/MayaEngine/blob/v2.0.1/maya-core/gpu/q4g_tp_allreduce.h#L5-L24)
- **长提示词跳过后半段的层是模块自带的策略**，不再取决于层怎么分。
- **启动快。** 作者在 9 张卡上测，就绪 4.5 秒，旧引擎 40 秒以上。V100 是作者的验证机型之一（3 张 32 GB）。 [切换记录](https://github.com/mw00/MayaEngine/blob/v2.0.1/docs/maya-core/CUTOVER_PARITY_RECORDS.md)

v2.0.2 和 v2.0.3 补上了一部分，按更新记录（都没有本机或 V100 上的数字）：

- **DeepSeek 的草稿模型能在显卡上跑了**（v2.0.2）。v2.0.1 把它列为已知限制。本机草稿模型让生成从 30 提到 45 tok/s。 [草稿被关掉的报告](https://github.com/mw00/MayaEngine/issues/2466)
- **DeepSeek 多卡合算时每张卡只装自己那一份专家**（v2.0.3），不再各卡重复装热门专家；常驻显存的专家成批执行。这是针对“专家在内存里时大幅变慢”的报告做的：一张 A40 上同一个模型从 27 到 35 tok/s 掉到 6.5 到 7.6。本机 116 GB 专家在内存里，走的正是这条路。 [变慢的报告](https://github.com/mw00/MayaEngine/issues/2465)

对这台机器和这个模型，v2.0.3 仍然不是现在就该换的：

- **安装目录里还是没有 Maya-M。** v2 的 DeepSeek 只列了 Maya-XS 和 Maya-S。引擎内核认得 Maya-M 用的张量类型，v2 也能导入本地的 GGUF 并把不认识的量化当作自定义，但 Maya-M 的文件这样能不能跑没有人试过。 [v2 的量化清单](https://github.com/mw00/MayaEngine/blob/v2.0.3/maya_app/install/_hf_catalog.py#L149-L166) · [本地文件的识别](https://github.com/mw00/MayaEngine/blob/v2.0.3/maya_app/install/local_gguf.py#L54-L66)
- **v2 还没有任何 V100 跑 DeepSeek 的数字。**
- **作者自己的切换记录里 DeepSeek 还是“部分通过”：** 正式对比里生成速度是旧引擎的 92.6%，质量对比（KLD）待做。
- **v2.0.1 才修掉 V100 上 IQ2_XXS 模型的一个崩溃**，Maya-M 有这种张量。
- **调优要重来。** 旧引擎的 DeepSeek 设置有 709 个，v2 剩 91 个，本文用过的 `DS4_FLOW`、`MAYA_DS4_SLOT_KEEP` 等都没有了；命令也换了（`./setup.sh --model ds4 --quant …`、`./maya.sh launch`），本套件的 i6 步骤都要改写。

做法：1.2.45 继续用。等 v2 同时满足三条再并排试装，不动现有目录，模型文件可以直接复用：

| 条件 | v2.0.3 |
| --- | --- |
| DeepSeek 的草稿模型在显卡上能用 | 按更新记录已有（v2.0.2） |
| Maya-M 进了安装清单，或者确认本地的 Maya-M 文件能导入 | 没有 |
| 有人报告了 V100 上 DeepSeek 的速度 | 没有 |

什么时候能满足没有依据给日期：作者两天发了四版，但后两条不取决于发版节奏。每三天查一次新版本和这几个 issue。在那之前，先用 `i6-nvlink` 弄清本机卡间直访稳不稳：v2 在全互联的卡上默认就会用它。

**没有人报告过四张 16 GB V100 跑 1214 的速度。** 最接近的几组：8 张 V100 共 176 GB 显存、专家基本全在显卡上，普通文本 45.5 tok/s；一张 32 GB 的 4080 加 64 核 EPYC 和 256 GB DDR4，Maya-M 54.3 tok/s；两张 R9700 加双路老 Xeon，Maya-M 30.7 tok/s。本机的数见上面的实测。 [8×V100 报告](https://github.com/gngglobetech/video-10-benchmarks) · [Maya 实测表](https://github.com/mw00/project-maya/blob/v1.2.45/README.md#how-fast-is-it)

这条路在 Ubuntu 26.04 的目录树里预演过：Maya 的检查认出四张 V100、CUDA 12.4 和 g++，`maya-ds4` 为 `sm_70` 编译通过。预演环境没有显卡，下载、装载和测速只能在本机验证。

备选引擎：llama.cpp v1.2.0 能读任何 1214 GGUF，但在 V100 上最慢；VoltaXceed 自报六张 16 GB V100 约 100 tok/s，尚无独立验证。 [llama.cpp v1.2.0](https://github.com/ggml-org/llama.cpp/releases/tag/v1.2.0) · [VoltaXceed](https://github.com/wjsghk7664/VoltaXceed)

## 1017 与 llama.cpp 的旧方案

I6 先启 **llama.cpp v1.0.0**。它用一套 ISTA 1017 权重提供 OpenAI 兼容 API，默认单槽 128K，双槽可选。Xolotl Buster 是同一套权重的单用户回退。1Cat 保留为有需求时的专项，原版 Strata 与 upstream vLLM 只保留支持范围的结论。 [llama.cpp v1.0.0](https://github.com/ggml-org/llama.cpp/releases/tag/v1.0.0) · [Xolotl Volta 路径](https://github.com/Indras-Mirror/Xolotl/blob/main/BUSTER.md)

主机 Xubuntu 26.04.1 用 [R580 专有驱动](../host/INSTALL.md#安装并锁定-nvidia-显卡驱动)。llama.cpp 和 Xolotl 的 CUDA 编译用 NVIDIA 的 CUDA 12.9.1／Ubuntu 24.04 容器，编译目标为 Volta `sm_70`。宿主运行 llama-server，由 systemd 直接继承分核。显卡可见列表只填 T5 确认的四张 V100 UUID，按实测 PCIe 顺序排列。

## 先挂 PMem，再准备文件

先启 [PMem 模型卷](../host/PMEM.md#i4-在正式系统复用-pmem)。确认 XFS 的 DAX 挂载和 T3 建立的权重目录。目录是 T3 用临时系统的用户建的，若数字 UID/GID 与正式系统的 `jackywang` 不同，先对它执行一次 `chown -R`。所有权重和 tokenizer 写到该卷。先下载约 232 GiB 的 ISTA IQ2_XXS + IQ4_NL Engram，一份供 llama.cpp 和 Xolotl 共用。 [ISTA 模型文件](https://huggingface.co/ISTA-DASLab/DeepSeek-V4.1-Flash-1017-GSQ-RCO-GGUF)

```bash
(
    set -e
    PMEM=/srv/pmem-model
    findmnt -rn -M "$PMEM" -t xfs -O dax=always
    xfs_io -r -c extsize "$PMEM/ds41-llamacpp"
    df -h "$PMEM"
)
```

## llama.cpp v1.0.0 主服务

在 `z8-kit` 根目录设置 `kit=$(pwd -P)`。以下编译和下载命令在 `/srv/work/jackywang` 运行。CUDA 容器用于编译，不需要访问 GPU。先取 CUDA runtime 库，两种引擎共享，R580 的设备驱动库由宿主提供。 [llama.cpp CUDA 构建配置](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/ggml/src/ggml-cuda/CMakeLists.txt)

```bash
sudo apt install docker.io git libgomp1 libssl3t64 numactl
sudo systemctl enable --now docker.service
export Z8_CUDA_RUNTIME="$PWD/cuda-12.9-runtime"
mkdir -p "$Z8_CUDA_RUNTIME"
sudo docker run --rm --user "$(id -u):$(id -g)" \
    -v "$PWD/cuda-12.9-runtime:/runtime" nvidia/cuda:12.9.1-devel-ubuntu24.04 bash -euc '
        for library in libcudart.so.12 libcublas.so.12 libcublasLt.so.12 libnvJitLink.so.12; do
            cp -L "/usr/local/cuda/targets/x86_64-linux/lib/$library" /runtime/
        done
        cp -L /usr/lib/x86_64-linux-gnu/libnccl.so.2 /runtime/
    '
(
    set -e
    if [[ ! -e llama.cpp ]]; then
        git clone --branch v1.0.0 --depth 1 https://github.com/ggml-org/llama.cpp.git
    fi
    [[ $(git -C llama.cpp rev-parse HEAD) == b1b770d90d94cad9e9ea5b993bdbc383a522fb28 ]] || {
        echo 'Expected llama.cpp v1.0.0 in this working directory' >&2
        exit 1
    }
    patch="$kit/inference/tiered-expert-read.patch"
    git -C llama.cpp apply --reverse --check "$patch" 2>/dev/null || git -C llama.cpp apply "$patch"
    install -m 0644 "$kit/inference/tiered-expert-read.h" llama.cpp/src/tiered-expert-read.h
    sudo docker run --rm -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -v "$PWD/llama.cpp:/src" -w /src nvidia/cuda:12.9.1-devel-ubuntu24.04 bash -euc '
            apt-get update
            apt-get install -y build-essential cmake ninja-build git libssl-dev ca-certificates
            nvcc --version
            git config --global --add safe.directory /src
            cmake -S . -B build -G Ninja -DGGML_CUDA=ON -DCMAKE_BUILD_TYPE=Release \
                -DGGML_NATIVE=ON -DCMAKE_CUDA_ARCHITECTURES=70-real \
                -DCMAKE_INSTALL_RPATH="\$ORIGIN" -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON
            cmake --build build --target llama-server llama-fit-params -j 8
            chown -R "$HOST_UID:$HOST_GID" build
        '
)
export LLAMA_BUILD="$(realpath llama.cpp/build)"
LD_LIBRARY_PATH="$Z8_CUDA_RUNTIME" ldd "$LLAMA_BUILD/bin/llama-server"
LD_LIBRARY_PATH="$Z8_CUDA_RUNTIME" ldd "$LLAMA_BUILD/bin/libggml-cuda.so"
```

内部 llama/ggml 共享库按 `$ORIGIN` 在可执行文件旁查找，NCCL 与 CUDA 库一起从同版容器拷贝。两个 `ldd` 输出均应无 `not found`。 [llama.cpp 发布构建的 RPATH](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/.github/workflows/release.yml#L225-L226)

若尚无 `hf`，装 `pipx`，执行 `pipx install huggingface_hub`，再将 `$HOME/.local/bin` 加入 PATH。先给下载命令加 `--dry-run`，应列出五个主体文件和一个 Engram 文件。以下变量供两种引擎共用。链接在首次下载后创建一次。 [ISTA 分片链接约定](https://huggingface.co/ISTA-DASLab/DeepSeek-V4.1-Flash-1017-GSQ-RCO-GGUF#llamacpp)

```bash
PMEM=/srv/pmem-model
DS41_MODEL_DIR="$PMEM/ds41-llamacpp"
DS41_STEM=DeepSeek-V4.1-Flash-1017-GSQ-RCO-IQ2_XXS
DS41_GGUF="$DS41_MODEL_DIR/$DS41_STEM-00001-of-00006.gguf"
DS41_ENGRAM="$DS41_MODEL_DIR/DeepSeek-V4.1-Flash-Engram-IQ4_NL.gguf"
(
    set -e
    findmnt -rn -M "$PMEM" -t xfs -O dax=always
    # T3 创建目录并设置了 extent 提示。I6 核对当前用户可写，必要时交给 jackywang。
    test -w "$DS41_MODEL_DIR"
    hf download ISTA-DASLab/DeepSeek-V4.1-Flash-1017-GSQ-RCO-GGUF \
        --revision 65d53bc8be65123e255ff02f3ded958b6dbf54fd \
        --include "$DS41_STEM-*-of-00006.gguf" "${DS41_ENGRAM##*/}" \
        --local-dir "$DS41_MODEL_DIR"
    test -s "$DS41_GGUF" && test -s "$DS41_ENGRAM"
    ln -sfn -- "${DS41_ENGRAM##*/}" "$DS41_MODEL_DIR/$DS41_STEM-00006-of-00006.gguf"
)
```

**首装目标为单槽 128K。** 四卡 layer split、f16 GPU KV（`SLOTS=1 SLOT_CTX=131072 KV_TYPE=f16 KV_OFFLOAD=1`）。启动器始终显式给 `--ctx-size`，总和计入每槽的 256-token 对齐并设上限 1,048,576。热点专家用 36864 MiB 合计 GPU 缓存，只在 T5/I3 用正式内核默认参数确认六对都走 NVLink且通过数据校验后，才 `export Z8_NVLINK_P2P=1`。未通过时沿用启动器默认关闭。CPU miss share 默认 0.9，推理线程默认 12 个，batch/microbatch 默认 512/512，batch 线程沿用推理线程数。默认开启槽内前缀复用，标准 OpenAI 请求即可使用。 [专家缓存参数](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/docs/moe-cache.md)

**专家放主机内存，Engram 留在 PMem。** 1017 有 40 层，每层 384 个 routed expert，每个 token 每层选 6 个。IQ2_XXS 这套的专家平均 8.2 MiB、共约 123 GiB，其余权重约 5.7 GiB，Engram 约 103 GiB。每生成一个 token 要用到约 2 GiB 专家权重，显存缓存之外的专家从哪里取决定了速度。Engram 是按行按需读的张量，任何加载模式下都走文件映射，留在 PMem。显存缓存里的专家是副本，被换出的专家要能从主机重新上传，所以主机这边始终要有全部 123 GiB；`EXPERT_MEMORY` 决定这 123 GiB 放在哪。

| `EXPERT_MEMORY` | 专家在主机的位置 | 占用 DDR4 | 未命中的上传 |
|---|---|---|---|
| `tiered`，默认 | 普通内存，`--load-mode dio --no-host` | 空闲时最多 123 GiB；内存紧张时内核把没在读的副本下沉到 PMem | 不锁页，估计约为链路速度的一半；已下沉的更慢 |
| `pinned` | CUDA 锁页内存，`--load-mode dio` | 运行期间固定 123 GiB，不回收也不下沉 | 链路速度，Gen3 x8 约 6 GiB/s |
| `pmem` | DAX 文件映射，`--load-mode mmap` | 0 | 单线程从 PMem 拷贝，估计约 2 GiB/s |

默认用 `tiered`。192 GiB DDR4 由推理和编译共用。运行时 `numactl --balancing --membind` 绑定两路 DDR4，编译带来的内存压力可以把闲置专家页下沉到 PMem，推理再次访问时可以提升热页。运行线程的新分配受绑定约束，两路 DDR4 都紧张时可能等待回收。 [Linux 内存策略](https://docs.kernel.org/admin-guide/mm/numa_memory_policy.html)

上游用一个线程首次读入约 123 GiB 的主机专家，容易先填满一路 96 GiB DDR4。首装补丁加了 `--z8-interleave-expert-reads`。每次读取一个路由专家张量，读线程取得父线程绑定的两个 DDR4 节点，临时设 `MPOL_INTERLEAVE`，同步读完后退出。内核在这两路间交错分配新页，在首选节点缺页且空间不足时可以回退。计算线程保留原有绑核和内存策略，DAX 上的 Engram 沿用文件映射。装载完成时日志打印 `cgroup anonymous bytes by node`、cgroup 路径和 `anon N0=…` 等字节数。正式服务的专用 cgroup 便于归因；从终端直接运行时，这个值也包含同组其他进程。I6 就绪后用[分节点报告](../host/CPU-PLACEMENT.md)看 `memory.numa_stat` 中的 `anon` 与两个 DDR4 节点的水位。调参启动也使用同一补丁；旧的服务二进制会报未知参数，须按上面的命令编译。`INTERLEAVE_EXPERT_READS=0` 可关闭，已有环境里的 `LOAD_ROTATE=0` 仍有效。 [上游读入位置](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/llama-model-loader.cpp#L1838) · [实现与复核](../../discussion/llama-cpp-tiered-socket-skew-review.md)

另外两种模式的主机专家不会迁移，仍用交错。推理服务的 `MemoryLow` 设为 90G，[依据见分核手册](../host/CPU-PLACEMENT.md)。上传不走锁页内存。三种模式的速度都是估计，I6 用调参脚本打印的 `uploads` 和 `numastat -p` 看到的各节点页数对照后再定；只跑模型、不在乎编译时用 `pinned`。`pmem` 模式下 Linux 不允许显卡长期锁定 DAX 文件的页，所以没有“放在 PMem 又锁页”的选项。读 123 GiB 进内存要几分钟，`tiered` 和 `pinned` 的启动都是分钟级。 [1017 官方配置](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1017/blob/main/config.json) · [ISTA 张量分配表](https://huggingface.co/ISTA-DASLab/DeepSeek-V4.1-Flash-1017-GSQ-RCO-GGUF/blob/65d53bc8be65123e255ff02f3ded958b6dbf54fd/tensor-allocation/DeepSeek-V4.1-Flash-1017-GSQ-RCO-IQ2_XXS.rco-allocation.txt) · [按需张量始终走映射](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/llama-model.cpp#L2049-L2052) · [fsdax 页不可长期锁定](https://github.com/torvalds/linux/blob/v7.0/mm/gup.c#L1213-L1214) · [访问时迁移要求的策略标志](https://github.com/torvalds/linux/blob/v7.0/mm/mempolicy.c#L1721-L1737) · [下沉不看内存策略](https://github.com/torvalds/linux/blob/v7.0/mm/vmscan.c#L1021-L1058) · [不锁页的主机缓冲](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/llama-model.cpp#L1257-L1271) · [上游实测的锁页与不锁页差别](https://github.com/ggml-org/llama.cpp/pull/31122)

**提示词按 512 一批处理。** 超过 32 个 token 的微批只读专家缓存，把没缓存到的专家上传一次后整批计算，不会把生成阶段的热专家挤出缓存。微批越大，每个 token 分摊的上传越少。512 微批每次只把一个专家张量的副本放上显卡，算完就复用这块显存；最大的一个张量是 1.25 GiB，计入启动日志的 compute buffer。2048 微批的计算缓冲按模拟分配从约 1.6 GiB 涨到约 5.2 GiB，会挤掉专家缓存，默认不用。 [大批量的缓存行为](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/llama-moe-cache.cpp#L693-L696) · [逐个张量复用显存](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/ggml/src/ggml-backend.cpp#L1749-L1756)

```bash
export LLAMA_BUILD Z8_CUDA_RUNTIME DS41_GGUF
export CUDA_VISIBLE_DEVICES=GPU-REPLACE0,GPU-REPLACE1,GPU-REPLACE2,GPU-REPLACE3
# 改成 T3 记录的两个 DDR4 节点。
export Z8_DRAM_INTERLEAVE=0,1
bash "$kit/inference/serve-llama.sh"
```

### 上下文降档与验收

从表中第一档开始。只在显存不足、每卡余量不足或该 KV 档不能正确运行时进入下一档。KV 只有几百 MiB，量化 KV 或缩到 64K 各只能给每张卡省出不到 1 GiB，显存差得多时直接减专家缓存。

**每张卡的显存账。** 128K 单槽、512 微批时每张卡的固定占用如下，单位 MiB。权重来自 GGUF 文件头。KV 和计算缓冲来自 llama.cpp 的模拟分配，是把整个模型放在一个设备上的数，对每张卡是上限。CUDA 自身的开销是估计。

| | 卡 1，层 0–9 | 卡 2，层 10–19 | 卡 3，层 20–29 | 卡 4，层 30–39 |
|---|---:|---:|---:|---:|
| 常驻的非专家权重 | 1,315 | 1,294 | 1,207 | 1,625 |
| KV 和状态，上限 | 430 | 430 | 430 | 430 |
| 计算缓冲，上限 | 1,571 | 1,571 | 1,571 | 1,571 |
| 一个专家张量的临时副本，上限 | 1,249 | 1,249 | 1,249 | 1,249 |
| CUDA 自身，估计 | 500 | 500 | 500 | 500 |
| 固定占用合计 | 5,065 | 5,044 | 4,957 | 5,375 |
| 16,160 里剩下的 | 11,095 | 11,116 | 11,203 | 10,785 |

专家缓存在四张卡之间平分，由最紧的卡 4 决定：留 1 GiB 余量后每卡能给缓存约 9.5 GiB，首装取 36864 MiB，即每卡 9,216 MiB。在正式机器上，加载前先用下面第一条命令看按四卡实际分配的模拟结果，每行是设备名和 model、context、compute 三项；专家缓存计在 context 里。

**起得来之后把剩下的显存都给缓存。** 用探针跑一次接近满窗口的长提示，服务保持运行，在同一组环境变量下执行第二条。它读四张卡的空闲显存，按最紧的一张卡算出新的 `MOE_CACHE_MIB`，每卡保留 1 GiB。用新值重启后再跑一次确认。24576 MiB 仍放不下时再降到 16384 MiB。 [模拟分配工具](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/tools/fit-params/README.md)

```bash
bash "$kit/inference/serve-llama.sh" --plan
```

```bash
bash "$kit/inference/serve-llama.sh" --fit-cache
```
前五档保持 KV 在 GPU，需要更长且 64K 已能运行时，可试最后一档恢复 128K。

| 顺序 | 每槽上下文 | KV 类型和位置 | 四卡合计 GPU 专家缓存 |
|---|---:|---|---:|
| 首装 | 128K | `KV_TYPE=f16 KV_OFFLOAD=1` | 36864 MiB |
| 量化 KV | 128K | `KV_TYPE=q8_0 KV_OFFLOAD=1` | 36864 MiB |
| 减专家缓存 | 128K | `KV_TYPE=q8_0 KV_OFFLOAD=1` | 24576 MiB |
| 进一步量化 | 128K | `KV_TYPE=q4_0 KV_OFFLOAD=1` | 24576 MiB |
| 缩上下文 | 64K | `KV_TYPE=q4_0 KV_OFFLOAD=1` | 24576 MiB |
| 主机 KV | 128K | `KV_TYPE=f16 KV_OFFLOAD=0` | 24576 MiB |

用 `SLOT_CTX=65536` 切到 64K，用 `MOE_CACHE_MIB=24576` 减缓存。量化档启动器为 K/V 传同一类型，并显式开启 Flash Attention。v1.0.0 的 DeepSeek 4.1 路径使用同一份 K 张量保存 MLA 数据，量化 V 参数仍受 Flash Attention 校验约束。量化 CUDA 内核和长文本正确性用本机 SM70 构建验收。主机档通过 `--no-kv-offload` 把活跃 KV 放到 CPU 内存并改变注意力调度，单独记录速度，只在可用时采用。 [v1.0.0 上下文与量化校验](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/llama-context.cpp#L4150-L4179) · [DeepSeek 4.1 量化缓存路径](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/models/deepseek41.cpp#L472-L484) · [后端分配](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/llama-kv-cache.cpp#L193-L216)

按 1017 官方配置，长程 K 每行含 512 个 latent 和 128 个 index 值。f16 行大小为 1280 B。按 v1.0.0 的四卡等比分层，三个半速源加一个跨卡副本，以及一个全速源加两个跨卡副本，共约 `(4/2 + 3) × 1280 = 6400 B/token`，128K 单槽约 800 MiB 长程 KV（源码估算）。raw 滑窗、compressor state、对齐以及推理图临时缓冲另计，实际按启动日志逐缓冲区核对。1Cat 的 54 KB/token、128K 首次填充 110 秒、前缀命中 0.9–1.7 秒来自其四张 32 GiB V100 配方。 [1017 官方配置](https://huggingface.co/deepseek-ai/DeepSeek-V4.1-Flash-1017/blob/main/config.json) · [llama.cpp 跨设备 KV 副本](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/src/llama-kv-cache-dsv4.cpp#L1199-L1277) · [1Cat 上游记录](https://github.com/1CatAI/1Cat-vLLM/blob/main/benchmarks/deepseek_v41/HANDOFF.md#results)

每个实际尝试的档位都记录每卡峰值显存/余量、近满窗口的首次填充时间、解码速度、同前缀第二请求的首字延迟和 20 轮工具循环结果。先保留能稳定达到 128K 的最低代价档。64K 可用时记录实际限制，业务仍需要 128K 时按 [1Cat 专项](#1cat-长上下文专项)验证。双槽是可选项，使用 `SLOTS=2 SLOT_CTX=65536` 保持 128K 合计预算，并另做同时请求验收。

**前缀复用只做一次正确性验收。** 直接用 I6 探针的标准请求重复 A，再插入 B 后续 A。核 `cached_tokens`、固定答案与实际工具往返。仅双槽验两路项目标记。同槽匹配才有复用机会，若发生缓存相关的输出错误，用 `CACHE_PROMPT=0` 暂停这个路径再复现。活跃 KV 留在引擎，额外的 RAM 缓存、空闲槽迁移和文件快照关闭。 [llama-server 前缀参数](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/tools/server/README.md) · [DeepSeek 4.1 前缀修复](https://github.com/ggml-org/llama.cpp/pull/31292)

## 1Cat 长上下文专项

llama.cpp 按上述阶梯仍达不到项目所需的 128K 时才验证。#1277 报告使用四张 **32 GiB** V100，稳态仍约 26.9 GiB/卡。本机四张各 16 GiB，不能照搬其 512K 结果。先核源码包含 SM70 实现，再用随附 phase2 profile 的 4K、0.75 offload、单活动序列、eager 和无 draft 设置。模型占用按此任务单独安排，首装只下载前面的一套。 [1Cat 完整手册](https://github.com/1CatAI/1Cat-vLLM/blob/main/benchmarks/deepseek_v41/HANDOFF.md)

1. 用 `git clone --branch v1.5.2 --depth 1 https://github.com/1CatAI/1Cat-vLLM.git`，固定到包含 #1277 phase2 配方的发布版。按该 tag 的源码安装流程，使用 CUDA 12.8、Python 3.12 和 SM70。 [v1.5.2 phase2 配方](https://github.com/1CatAI/1Cat-vLLM/blob/v1.5.2/benchmarks/deepseek_v41/serve-ds41-phase2.yaml)
2. 在 checkout 创建 `.venv`，设置 `TORCH_CUDA_ARCH_LIST=7.0` 与 `CMAKE_CUDA_ARCHITECTURES=70`，按同版源构建文档执行可编辑 CUDA build。核验 `torch.version.cuda`、`torch.cuda.get_arch_list()` 与 SM70 扩展。运行 `.venv/bin/python benchmarks/deepseek_v41/v41k/build.py`。从同版本 docs 确认 `v41k.so` 默认位置或显式设置 `VLLM_V41K_LIB`。
3. `$GGUF_FIRST` 和 `$ENGRAM_GGUF` 指向本节下载目录里的四分片及独立 Engram。`$TOKENIZER_DIR` 指向 `/srv/pmem-model/ds41-1cat/base`，放固定 revision 的 1017 官方 tokenizer/config 文件。配置生成需 PyYAML。先给下载命令加 `--dry-run` 确认文件清单与容量。 [ISTA 四分片 revision](https://huggingface.co/ISTA-DASLab/DeepSeek-V4.1-Flash-1017-GSQ-RCO-GGUF/tree/0d8f49fb15df73789a9c237a1b8b7b088423dbc0)

```bash
(
    set -e
    PMEM=/srv/pmem-model
    findmnt -rn -M "$PMEM" -t xfs -O dax=always
    sudo install -d -m 0750 -o jackywang -g "$(id -gn jackywang)" "$PMEM/ds41-1cat"
    hf download ISTA-DASLab/DeepSeek-V4.1-Flash-1017-GSQ-RCO-GGUF \
        --revision 0d8f49fb15df73789a9c237a1b8b7b088423dbc0 \
        --include '*IQ2_XXS*of-00004.gguf' '*Engram-IQ4_NL.gguf' \
        --local-dir "$PMEM/ds41-1cat"
)
```

```bash
(
    set -e
    kit=$(realpath /path/to/z8-kit)
    repo=$(realpath /path/to/1Cat-vLLM)
    findmnt -rn -M /srv/pmem-model -t xfs -O dax=always
    "$repo/.venv/bin/python" "$kit/inference/configure.py" 1cat \
        --upstream "$repo/benchmarks/deepseek_v41/serve-ds41-phase2.yaml" \
        --model "$GGUF_FIRST" --engram "$ENGRAM_GGUF" --tokenizer "$TOKENIZER_DIR" \
        --output "$PWD/1cat-4x16.yaml"
    export CUDA_VISIBLE_DEVICES=GPU-REPLACE0,GPU-REPLACE1,GPU-REPLACE2,GPU-REPLACE3
    printf 'Local API key: '
    read -rs VLLM_API_KEY
    echo
    export VLLM_API_KEY
    numactl --interleave=0,1 bash "$kit/inference/serve-1cat.sh" "$repo" "$PWD/1cat-4x16.yaml"
)
```

1Cat 要对实际 CUDA worker 核 `numastat -p`，并用 `VmLck`/`VmPin` 和引擎日志查 pinned 分配。GGUF 与 Engram 留在 fsdax 上，cold expert staging 按实际 DDR4 缓冲和 PCIe 流量计算，另查 PMem 读取。 [运行时内存策略](../host/CPU-PLACEMENT.md#运行时的-numa-内存策略) · [PMem、pinned memory 与 H→D 测试](../host/PMEM.md#四卡-pinned-dma-验收)

1Cat 的活跃 packed KV 使用 host memfd 与 GPU 热区。这个版本没有文件型 KV backing。生产采用长上下文前要先过短请求、目标上下文和工具调用，并查各 rank 实际显存。 [1Cat KV 布局](https://github.com/1CatAI/1Cat-vLLM/blob/main/benchmarks/deepseek_v41/HANDOFF.md#G4-kv)

## Strata 和 upstream vLLM

Niko1221/Strata 的 1017 官方包未列 V100 的 SM70 运行支持。本机用 Xolotl Buster 作为有 SM70 构建路径的 Strata 系引擎。upstream vLLM 的 1017 公版配方需要至少 8×80 GB NVIDIA GPU；本机如需 vLLM 路线用上面的 1Cat SM70 fork。 [Strata 1017 文档](https://github.com/Niko1221/Strata/blob/main/docs/DEEPSEEK41.md) · [vLLM 1017 配方](https://github.com/vllm-project/vllm/blob/main/recipes/models/deepseek-ai/DeepSeek-V4.1-Flash.yaml)

## Xolotl Buster 单用户回退

使用主服务已经下载的 GGUF 和 Engram。直接四卡切层 `10,20,30`，每 stage 24 GiB pinned arena 上限、8K 上下文和一个活动请求。按 [CPU 分核服务](../host/CPU-PLACEMENT.md#启停本地模型) 沿用默认的每路 6 核，保存回退启动器。此档供短上下文任务使用。

在 CUDA 12.9.1 / GCC 兼容用户空间执行。固定到下面的 commit。把 `--model` 指向主服务的第一个分片，把 `--engram` 显式指向真实的 IQ4_NL Engram GGUF。该版本的 dense loader 识别 upstream 命名，独立 Engram loader 识别相应张量，读取时走 `pread`。`$XOL_TOKENIZER_DIR` 指向 PMem 上 1017 对应的 tokenizer 文件目录，实测时核两个引擎的 token 与模板。使用配方默认 expert 排序。 [Xolotl upstream GGUF 支持](https://github.com/Indras-Mirror/Xolotl/blob/db25febda3e2869333d72eca6b17296142916a9b/docs/xolotl/CHANGELOG.md#upstream-llamacpp-and-unsloth-deepseek-v41-ggufs-82-84-85) · [Engram loader](https://github.com/Indras-Mirror/Xolotl/blob/db25febda3e2869333d72eca6b17296142916a9b/tools/v41/engine/ds41_engram.cpp#L263)

Buster 脚本使用 user systemd bus、`flock` 和 `MemoryMax=140G`，遇到内存上限先查实际工作集与 cgroup。生成的 profile 带 `STRATA_ENGRAM_RAWDEV=0`，使用普通用户的文件读取路径。DAX 上的 `pread` 可绕开普通页缓存，排查 PMD fault 时看采用 `mmap` 的引擎。 [Buster 启动脚本](https://github.com/Indras-Mirror/Xolotl/blob/db25febda3e2869333d72eca6b17296142916a9b/tools/buster/buster-engine.sh)

```bash
(
    set -e
    sudo apt install cmake python3-venv
    findmnt -rn -M /srv/pmem-model -t xfs -O dax=always
    XOL_DIR=/srv/pmem-model/ds41-xolotl
    XOL_TOKENIZER_DIR="$XOL_DIR/tokenizer"
    sudo install -d -m 0750 -o "$(id -u)" -g "$(id -g)" "$XOL_DIR"
    hf download IndrasMirror/DeepSeek-V4.1-Flash-GSQ-Uncensored \
        --revision 0ae18f838e103fb03d952fa8ed73c7aa9c34002f \
        --include 'tokenizer/*' --local-dir "$XOL_DIR"
    test -s "$XOL_TOKENIZER_DIR/vocab.json"
    cd "$(dirname -- "$Z8_CUDA_RUNTIME")"
    git clone https://github.com/Indras-Mirror/Xolotl.git
    cd Xolotl
    git switch --detach db25febda3e2869333d72eca6b17296142916a9b
    git rev-parse HEAD
    sudo docker run --rm -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
        -v "$PWD:$PWD" -w "$PWD" nvidia/cuda:12.9.1-devel-ubuntu24.04 bash -euc '
            apt-get update
            apt-get install -y build-essential cmake ninja-build git python3 libssl-dev ca-certificates
            git config --global --add safe.directory "$PWD"
            bash tools/xolotl/fetch-llama.sh
            bash tools/buster/cmake-buster.sh "$PWD/build-buster"
            ninja -C build-buster -j 8 ds41_generate test_cuda_cc_policy test_ds41_pipeline test_ds41_geometry
            chown -R "$HOST_UID:$HOST_GID" build-buster
        '
    export LD_LIBRARY_PATH="$Z8_CUDA_RUNTIME${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    ldd build-buster/ds41_generate > build-buster/ldd-ds41_generate.log
    cat build-buster/ldd-ds41_generate.log
    if grep -Fq 'not found' build-buster/ldd-ds41_generate.log; then
        printf 'Copy missing runtime libraries from the matching CUDA container first.\n' >&2
        exit 1
    fi
    DS41_TEST_GGUF="$DS41_GGUF" ctest --test-dir build-buster \
        -R 'test_cuda_cc_policy|test_ds41_pipeline|test_ds41_geometry' --output-on-failure

    python3 "$kit/inference/configure.py" xolotl --repo "$PWD" \
        --model "$DS41_GGUF" --engram "$DS41_ENGRAM" \
        --tokenizer "$XOL_TOKENIZER_DIR" --gpu "$BUSTER_PCI_INDICES" \
        --context 8192 --output "$PWD/local-1017.json"
    python3 -m venv .venv-serve
    .venv-serve/bin/pip install jinja2 regex
    export STRATA_BUILD_DIR="$PWD/build-buster"
    .venv-serve/bin/python tools/v41/serve/serve_ds41.py --help
    numactl --interleave="$Z8_DRAM_INTERLEAVE" .venv-serve/bin/python tools/v41/serve/serve_ds41.py \
        --engine strata --config local-1017.json --port 8150
)
```

`BUSTER_PCI_INDICES` 按 checkout 实际识别顺序填写四张 V100 的索引，通过日志和 GPU UUID 复核。四卡 layer split 只处理一个活动请求，可以再利用内存会话缓存。Buster 的持久前缀实现限单 stage，四卡回退保持内存缓存和单槽。 [Xolotl 批处理条件](https://github.com/Indras-Mirror/Xolotl/blob/db25febda3e2869333d72eca6b17296142916a9b/tools/v41/engine/ds41_generate.cpp#L615)

## I6 推理放行

从 `z8-kit` 根对 [上下文档位](#上下文降档与验收)执行下面的探针。默认单槽。先给 `long-prompt.txt` 放代表项目的长文本，把模板开销与输出空间也算进每槽预算。用服务器返回的 `usage.prompt_tokens` 确认请求确实接近该槽上限并留约 1K 给模板差异和输出，不能用文件字节数代替 token 数。从刚启动的服务执行一次，另一个终端同时采四卡显存。

```bash
nvidia-smi --query-gpu=uuid,memory.total,memory.used,memory.free --format=csv --loop-ms=200
```

```bash
bash host/run-step.sh i6-probe --base http://127.0.0.1:18000/v1 --usage \
    --model deepseek-v4.1-flash-1017 --prompt-file ./long-prompt.txt \
    --repeats 1 --timeout 1800 --tools
```

用 `A` 的 `prompt_ms` 和首字延迟记录首次填充，`A-repeat` 记录前缀命中 token 和第二轮首字延迟，再看 B 后续 A 的正确性和生成速度。首次填充可为分钟级，记录实测时间即可。近满窗口要求每张卡至少余 **1 GiB**，SSE 完整、无 OOM/Xid，且真实 harness 连续 **20 轮工具往返**通过。只在实际使用双槽时加 `--parallel-pairs` 验两路项目标记。Xolotl 8K 回退用短文本及 8150 端口，加 `--reasoning-effort none`，删去 `--usage`，按回退档记录。

**选定上下文档后，用上游调参脚本定专家缓存和 CPU 份额。** 先停掉正在跑的服务，确认没有构建在跑，在同一组环境变量下执行下面两条；测试时不必先改分核。脚本用启动器的同一条 `llama-server` 命令起六次服务，各生成几千 token，按空闲显存给出缓存上限，打印拟合出的上传速度、CPU 速度和推荐的 `--moe-cache-mib`、`--moe-cache-cpu-share`。

```bash
bash "$kit/inference/serve-llama.sh" --tune --out "$PWD/moe-tune-12"
Z8_INFER_THREADS=4 bash "$kit/inference/serve-llama.sh" --tune --out "$PWD/moe-tune-4"
```

输出里的 `uploads` 是按运行耗时拟合出的有效上传速度，不是链路的直接测量，也不说明专家页在哪一层内存；`pinned` 应接近单卡链路速度，Gen3 x8 约 6 GiB/s，`tiered` 和 `pmem` 会低。想比较三种模式，各加上 `EXPERT_MEMORY=…` 和不同的 `--out` 再跑一次。把推荐值写成 `MOE_CACHE_MIB` 和 `MOE_CACHE_CPU_SHARE`。脚本自己会试 0、0.5 和 0.95 三种份额，启动器默认的 0.9 只是起点。默认是每路 6 核、12 线程；4 线程的推荐速度不低于 12 线程的 95% 时，按[每路 2 核](../host/CPU-PLACEMENT.md)重新生成分核，把核还给编译。脚本只测生成，提示词处理另用上面探针的长提示记录 `prompt_ms`。允许覆写 `UBATCH_SIZE`、`BATCH_SIZE` 和 `Z8_INFER_THREADS_BATCH`，改后同样核长提示 TTFT、显存和工具往返。 [上游调优说明](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/docs/moe-cache.md#picking-the-arguments)

选定档位后把 OMP 的 `contextWindow` 与实际每槽一致，按[正式服务启停](../host/CPU-PLACEMENT.md#启停本地模型)保存参数。核启动日志的 `n_ctx_seq` / `n_ctx_slot` 和 API 就绪，再进入 [I7](../host/BURN-IN.md#i7-正式安装后的整机混合负载)。 [llama-server timings / usage](https://github.com/ggml-org/llama.cpp/blob/v1.0.0/tools/server/README.md#timings-and-context-usage)
