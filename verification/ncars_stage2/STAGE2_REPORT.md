# N-CARS 第二阶段：稀疏 MaxPool 与四通道 Current 缓存

日期：2026-11-09。起点为提交63d7f6f中的已验证双极性PE。原优化PE、原9拍PE、原current缓存、snn_top、LIF、FC均保留。本阶段交付独立的四通道前端，不把它直接接到仍按旧尺寸工作的LIF/FC。

## RTL 文件与接口

工程top目录新增：

- event_driven_conv_pe_onoff_4ch.sv：四通道共享一套扫描器、极性快照、坐标/退休状态机和active标记，数据按通道并行；保留9位置一拍更新、2buf+3reg和dirty priority。
- event_driven_conv_pe_onoff_4ch_9cycle.sv：对应的9拍理解版，共享控制且每拍只处理一个核位置。
- sparse_signed_maxpool2x2_4ch.sv：单套地址调度的四通道稀疏signed池化。
- conv_current_pingpong_buffer_4ch.sv：2×4个实际simple_dual_port_ram实例和双份有效位图。
- ncars_conv_maxpool_current.sv：将上述模块接成可独立使用的前端。

前端开始接口为i_start/o_start_ready，只有二者同时为1时接收同一时间步的两幅ON/OFF图。两幅图在开始时锁存，之后允许外部输入改变。权重参数各576位，对应4×9个16位权重，通道0在最高144位。

卷积到池化的实际接口：

| 信号 | 含义 |
|---|---|
| conv_valid_w / conv_ready_w | 完整卷积值的valid/ready |
| conv_addr_w[9:0] | 正常空间地址y×32+x，唯一且递增 |
| conv_data_w[103:0] | 四个26位带符号值，通道0在[103:78] |
| conv_done_w | 本帧卷积输出已被接收完 |

与原单通道PE的反向current地址不同，新四通道接口在原释放处直接输出正常地址。核权重的事件卷积映射不改变。

池化到缓存：

| 信号 | 含义 |
|---|---|
| pool_valid_w / pool_ready_w | 非零池化写请求的valid/ready |
| pool_addr_w[7:0] | pool_y×16+pool_x |
| pool_data_w[103:0] | 四通道池化结果，通道0在高位 |
| pool_write_mask_w[3:0] | bit0对应通道0，各通道独立判断非零 |
| pool_done_w | 已排空本帧所有已出现窗口 |

o_frame_written在缓存将bank标为有效的同一拍拉高。后续读侧通过i_read_start/o_read_ready取得读bank，四通道独立同步读口，读完后i_release_read_buffer释放。未修改LIF或FC。

## 池化完成判定

仅缓存当前两条卷积输出行所覆盖的一条池化行：16个窗口，每个窗口存四个通道的最大值；四个位置的出现标记由通道共享。

输入地址分解为pair_row=addr[9:6]、pool_x=addr[4:1]、位置标记={addr[5],addr[0]}。

- 第一条行的地址不能完成该行对内的窗口，因为下一行还可能更新它们。
- 第二条行到达列x时，pool_x左侧窗口已完成。
- 接收到第二条行的奇数列后，对应窗口也完成。
- 新地址进入更后的行对时，旧行对全部完成；用16位touched bitmap的最低位优先选择逐个排空，只处理出现过的窗口。
- 旧行对排空后直接跳到新地址的行对，不遍历缺失的行。
- frame_done锁存后处理尾部窗口。全零帧不创建窗口、不写RAM。

不需要把空行逐行补出来，也不需要额外的逐行结束通知；这里依赖的是完整卷积值按严格空间顺序释放，以及最后的frame_done。没有先存32×32整图，也没有对1024个空间地址进行稠密池化扫描。

每个窗口第一次出现时，以该位置的值初始化最大值，不能用零初始化。结束时，若四位置出现标记不是1111，才让缺失位置的零参与比较。四位置齐全时保留负最大值。四通道分别比较，从不跨通道取max。

仅结果非零的通道置write_mask，包括负数。全通道结果为零时，在本地释放窗口，不发BRAM写请求。

## 暂停与缓存安全

MaxPool排空旧窗口时拉低conv_ready。PE利用现有输出寄存器作为一个104位数据加地址的保持槽，并冻结扫描接受、状态、指针和数据更新。寄存器空或下游接收时才能推进，因此不需要额外大FIFO。

scanner_done可能恰在暂停期间出现，所以独立锁存该脉冲，不随数据通路冻结。frame_done在池化内同样锁存，等待未完成窗口真正排空。

当前实现优先保证控制简单：有完成窗口待退休时暂停接收输入，不重叠该窗口的退休和下一输入的更新。因此可能增加卷积反压周期，不能把9路一拍更新等同于端到端始终1事件/拍。

## 八个逻辑RAM Bank

g_pingpong[0/1].g_channel[0/1/2/3].u_current_ram，共8个实例。已从Icarus展开后的层级核对，扫描器实例只有1个。

每个RAM为256×26位，独立同步写/读。四通道同拍可写相同池化地址，读侧四通道可使用不同地址。读仲裁不再沿用旧的“两通道、每通道两个core”连接；本阶段提供四个独立bank读口，后续LIF映射另做。

每bank组有1024位有效图，bit[ch×256+addr]对应正常Flatten地址。开始写新时间步只清目标组的位图，RAM不整图清零。写使能才置对应位。读请求若位图为0，一拍后仍返回rd_valid=1和data=0，不使用旧RAM内容。

两个满bank按先写先读的顺序领取和释放。两个bank都满时o_start_ready为0，避免覆盖未消费时间步。读写可落在不同组并行进行。i_flush用于取消前端并清空两组元数据，不是每个时间步清整幅RAM。

## RTL 声明级存储

| 对象 | 位数/数量 |
|---|---:|
| Pool partial max | 4×16×26 = 1664位 |
| Pool位置出现标记 | 16×4 = 64位，共享 |
| Pool touched bitmap | 16位，共享 |
| Pool其余时序控制 | 12位 |
| Pool signed输入最大值比较 | 4路26位比较 |
| Current RAM数据 | 8×256×26 = 53248位 |
| Current有效位图 | 2×1024 = 2048位 |
| 四通道PE partial sum | 4×(2×32+3)×26 = 6968位 |
| 共享ON/OFF输入快照 | 2×1024 = 2048位，非四份 |

这些是RTL声明量，不是Vivado LUT/FF/物理BRAM利用率。没有恢复第三条卷积output line buffer。

## 仿真结果

Icarus Verilog执行RTL，PyTorch稠密conv2d和max_pool2d作独立参考。卷积使用量化后的整数权重；float64在测试范围内精确表示这些整数结果。没有重新评估量化分类准确率。

- 独立Pool+Current：40帧定向/随机测试通过，另1次中途flush后空帧通过。
- 覆盖连续地址、行内跳跃、跳过一行/多行、空行/空帧、全负四位置、缺位置补零、显式零、四通道不同结果、26位极限、帧尾、四通道稀疏写。
- 独立测试观察到14510次通道写、13083拍输出暂停、16873拍输入反压、27474次零读、453次负数读，包含双bank满、轮转和读写并行。
- 完整新链路：普通整数、16位极限、ON/OFF抵消、真实训练权重各99帧，优化版和9拍版各396帧全部通过。
- 每帧检查完整四通道卷积图、稀疏池化写流、1024位有效图和四读口全部地址数据。强制暂停时检查PE输出保持稳定，frame_done不能提前，所有期望非零写均必须出现且不得重复。
- 原双极性卷积全部4×99帧回归再次通过，结果另存original_regression，旧提交中的验证记录保留。
- 新链路另对真实训练权重各跑99帧无额外写暂停测试，优化版与9拍版通过。

## 周期对照

同一组99帧的累计周期，按并行四输出通道的一次处理计，不乘4。旧PE是单独卷积，新前端包含MaxPool排空和bank完成通知，范围不同，不可当作整网total_cycles。

| 配置 | 旧PE完成卷积 | 新链路卷积done | 新链路frame_written |
|---|---:|---:|---:|
| 优化版，无强制写暂停 | 122543 | 126004 | 126350 |
| 9拍版，无强制写暂停 | 473509 | 485507 | 485804 |

优化版新链路比旧PE单独卷积增加约3.11%累计周期，其中包含池化对卷积的反压和额外收尾。核心的9位置一拍更新仍保留。该值只代表这套99帧回归，不代表实际数据集平均延迟或整网性能。

强制写暂停测试每197拍只允许前110拍写回，用于数据完整性压力测试：

| 权重 | 优化版frame_written累计 | 9拍版frame_written累计 | 通道写次数 |
|---|---:|---:|---:|
| synthetic | 153499 | 578936 | 43454 |
| limits | 154935 | 581697 | 46196 |
| cancel | 152505 | 558057 | 35926 |
| trained | 154935 | 581697 | 47620 |

## 复现与边界

本目录保存测试、脚本、黄金向量生成规则、逐帧JSON、源码哈希及日志。生成文件可删除再重建：

```powershell
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' generate_vectors.py
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' verify_stage2.py
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' verify_stage2.py --skip-pool --modes trained --variants fast_free serial_free
```

输入地址契约为每帧严格递增且无重复，valid=1/ready=0时保持地址和四通道数据稳定。下一帧须等待o_start_ready，不允许在未排空当前帧时注入新帧。固定32×32、2×2/stride2，本阶段没有支持其他池化几何。

未运行Vivado综合/布局布线，没有LUT、FF、物理BRAM或Fmax改善结论。新共享使能和池化的动态读/比较会影响组合路径，须后续实际测时序。没有修改或继续开发LIF、FC，也没有把内部验证准确率当作RTL准确率。

## 2026-11-10 模块路径清理与接入复核

正式前端ncars_conv_maxpool_current的优化分支已由集成四通道PE切换到event_driven_conv_top。原集成Golden及两个第一阶段单输出PE移到top/event_conv_modular/verification/reference，仅用于对照。当前四通道9拍分支仍在用，未删除。

验证编译列表和testbench控制层级引用已更新。历史结果文件保留原源码哈希；路径调整前的前端及testbench文本快照仅用于旧结果哈希核验，不作为编译源。

接入后重新运行trained的优化版和9拍版各99帧完整前端：fast_modular_free、serial_modular_free均PASS。累计周期分别126350和485804，四通道池化写次数均47620，与调整前对应free测试完全相同。新记录单独保存，没有覆盖原fast_free/serial_free记录。

完整生产前端源码列表为top/ncars_frontend_files.f。reference目录不得加入Vivado生产综合源。


## 正式RTL位置调整

卷积、池化、BRAM通路的全部正式RTL现统一在top根目录；三个模块化卷积文件已由event_conv_modular/rtl移出，模块逻辑和源码哈希不变。生产编译清单位于top/ncars_frontend_files.f。event_conv_modular只保留验证、历史参考和说明。
