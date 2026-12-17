# 双极性四通道卷积模块化重构

> 本文已归还现有GPT/event_conv_modular目录。历史记录中的top/event_conv_modular现位于top/GPT/event_conv_modular；生产RTL仍在top。

本目录重构卷积。原event_driven_conv_pe_onoff_4ch.sv作为Golden保存在verification/reference。2026-11-10清理旧生产模块后，ncars_conv_maxpool_current的优化分支已切换到此模块化顶层；MaxPool、Current BRAM、LIF、FC算法未修改。

## 模块层次

```text
event_driven_conv_top
├── u_shared_event_controller : shared_event_controller
│   └── u_spike_event_scanner
│       └── u_spike_bitmap_compactor
├── g_channel_pe[0].u_pe : conv_channel_pe
├── g_channel_pe[1].u_pe : conv_channel_pe
├── g_channel_pe[2].u_pe : conv_channel_pe
└── g_channel_pe[3].u_pe : conv_channel_pe
```

正式RTL现统一位于top根目录：shared_event_controller.sv、conv_channel_pe.sv、event_driven_conv_top.sv。顶层仅实例化一个共享控制器，并以generate实例化四个同类型单通道PE。本目录只保留说明、验证与参考源码。

## 职责边界

共享控制器保留原模块的ON/OFF快照、联合扫描、事件坐标/极性、FSM、Pending/预取、Dirty、Frontier有效/active标记、两buffer身份、退休指针与priority skip。它不接收任何通道电流，也没有通道权重参数。

单通道PE独立保存ON/OFF各9个16位核权重、两行电流数组、3个Frontier数值寄存器以及26位输出保持寄存器。它没有扫描器、FSM、Dirty Bitmap或Pending状态。

不能把Frontier的数值和标记混为一谈：共享控制器决定更新哪个位置、是初始化还是累加、何时移位和清空；PE实际读写的是本通道数值。

## 控制接口

所有控制命令均为原状态/信号的组合别名，不打拍、不增加新状态。

| 信号 | 用途 |
|---|---|
| advance | 与原advance_w一致，全局时钟使能 |
| clear_frame | IDLE接收到start，清本通道partial sums |
| process_event | 原PROCESS_EVENT的9路更新 |
| retire | 原retire_fire且finish_needed，释放位置复用及Frontier移位 |
| finish_row | 原FINISH_ROW结束，清Frontier数据 |
| release | 原稀疏输出条件，捕获退休前的旧电流 |
| mixed_buf0 / middle_buf0 | 两个逻辑身份对应的物理buffer |
| retire_col | 原retire_service_col_comb，不是未经priority选择的原始指针 |
| event_polarity[1:0] | 同位置ON/OFF有效位 |
| update_col | 三个列地址，从低位起第0/1/2段对应x+1/x/x-1 |
| update_old/mid/new_valid | 三行各自的三路边界屏蔽 |
| new_to_buffer | 新输出贡献是否已可直接写入复用位置 |
| frontier_update_valid / idx | 原Frontier更新允许和直接索引 |
| frontier_valid | 原3个标记，决定本通道数值初始化或继续累加 |

32列时上述接口共54位组合控制线。没有传递重复的event_addr/row，因为数据PE只需要已经解析的列、掩码和极性。

## 保持时序的关键点

- 原FSM、Pending、预取、RETIRE_BEFORE/AFTER和priority搜索逻辑保留在控制器中。
- 两套权重先分别符号扩展为26位，再按极性相加。
- 一个PROCESS时钟沿同时完成3行×3列更新，没有串行化为9拍。
- 所有PE使用同一个advance；暂停时控制、缓存和输出一起保持。
- 输出valid/addr仍由原控制逻辑在同一沿寄存；各PE在该沿捕获退休前旧值，没有额外一拍延迟。
- Frontier数据移位及位置复用使用原退休命令，不重新设计2buf+3reg算法。
- scanner_done仍独立锁存，不能因数据通路暂停而丢脉冲。
- 不增加四路独立反压、分发确认或FIFO，MaxPool接口维持原共享握手。

## 外部接口与编译

event_driven_conv_top保持原四通道模块的端口命名和数据打包：o_current_valid、o_current_addr、o_current_data、o_done、active及四个统计计数。通道0位于打包数据最高26位，地址仍为正常行优先地址。

默认配置为32×32、3×3/padding1、四输出通道、16位权重和26位电流。本次验证针对该配置，不声称支持其他kernel几何。

从top根目录编译独立顶层：

```powershell
iverilog -g2012 -s event_driven_conv_top -o simulation.out -f event_conv_files.f
```

不应把verification中的testbench或reference对照源码加入Vivado综合源文件。完整新前端从top目录使用ncars_frontend_files.f编译，顶层选择ncars_conv_maxpool_current。

实际使用的卷积权重现直接列在top/ncars_conv_maxpool_current.sv开头，按输出通道0到3分别列出ON/OFF的3×3核，默认不再为零。内部通用PE仍由该顶层传入权重，生产通路不需要读取验证用vh文件。72个常量已与seed2026第80轮checkpoint的Q4.12量化结果核对一致，并验证无权重参数覆盖时四个PE及9拍分支均收到正确数值。

## 验证方法

verification/generate_vectors.py复用原双极性输入生成和PyTorch黄金模型，但生成文件只写到本目录。

verification/verify_modular.py同时驱动原四通道Golden和新顶层，比较：

1. 每周期valid、addr、四通道全部104位data、active、done及四个统计计数，连valid为0时保持的地址/数据也比较。
2. 每周期scanner valid/ready/addr/done、FSM及next state、Pending、极性、行/列、Dirty、Frontier标记、退休边界及选中地址。
3. 每个执行更新/退休/清空的时钟沿后，四个新PE全部两行缓存及Frontier数据与Golden对应通道逐位比较。
4. 每帧重建完整四通道current map，与PyTorch整数卷积逐点比较，并检查输出地址无重复、active覆盖一致。
5. ready恒为1及固定种子随机暂停两种情况。随机暂停包含长达106拍的连续关闭区间，并检查暂停期间输出稳定和scanner_done在暂停时出现的情况。
6. Icarus展开后的DUT层次：1个shared_event_controller、4个conv_channel_pe、1个spike_event_scanner、1个bitmap_to_addr_stream。

四组权重为普通有符号整数、16位极限、ON/OFF相反权重、seed2026第80轮真实卷积权重；每组99帧，覆盖连续、跳跃、跨行、空帧、边界、极性重叠及真实N-CARS输入。该验证是有限测试集上的严格逐周期RTL仿真等价，不是形式化全状态等价证明，也不是分类准确率评估。

原双极性完整回归使用原testbench和原RTL，在本目录保存新结果，不覆盖历史记录。

复现：

```powershell
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' verification/generate_vectors.py
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' verification/verify_modular.py
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' verification/verify_modular.py --original
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' verification/summarize.py
```

## 寄存器与综合范围

本次不增加算法寄存器或流水级。新模块端口是原组合信号的边界，各数值寄存器只是移到各通道PE。

| 时序数据 | 重构前 | 重构后 |
|---|---:|---:|
| 两行partial sums | 4×2×32×26=6656位 | 四PE各1664位，合计6656位 |
| Frontier数值 | 4×3×26=312位 | 四PE各78位，合计312位 |
| 输出数据保持 | 一个104位寄存器 | 四PE各26位，合计104位 |
| ON/OFF输入快照 | 一份2048位 | 一份2048位 |
| 两行Dirty/active状态 | 一份64位 | 一份64位 |
| Frontier valid/active | 一份6位 | 一份6位 |
| FSM/指针/Pending/统计计数 | 一套 | 原样一套 |

未运行Vivado综合/布局布线，LUT、FF、物理BRAM和Fmax均无实测对比。逻辑状态量不增加不能替代实际综合结论；层次边界可能影响优化和布线。

## 2026-11-10 验证结论

| 权重配置 | ready恒为1 | 随机长暂停 | 原双极性完整回归 |
|---|---|---|---|
| synthetic | 99帧PASS | 99帧PASS | 99帧PASS |
| limits | 99帧PASS | 99帧PASS | 99帧PASS |
| cancel | 99帧PASS | 99帧PASS | 99帧PASS |
| trained | 99帧PASS | 99帧PASS | 99帧PASS |

重构等价测试共792帧，原回归共396帧。每一组99帧中，新旧模块的无反压累计周期均为122543，长暂停累计周期均为221564，均输出46019个四通道打包结果。周期差为0，未增加输出气泡。

每组长暂停测试观察到99051拍输出等待，并覆盖4次scanner_done出现在advance=0期间；全部恢复正常。四组权重共比较1377220个时钟周期的输出及控制状态。数据检查包括每通道完整current map和执行更新后的缓存/Frontier逐位一致，不仅比较最终分类标签。

Icarus展开后的新DUT层次逐组检查通过：1个共享控制器、4个单通道PE、1个scanner、1个bitmap压缩器。原Golden源码哈希在测试前后相同。

equivalence_summary.json保存总体结果、Golden哈希和输入向量哈希。verification/vectors/ncars_onoff_verification下各权重目录保存逐帧结果、源码哈希及日志。可再生成的mem/out文件在交付时清理，历史测试和原RTL不删除。

## 生产源码清理

top根目录中的集成四通道Golden、第一阶段单通道双极性优化版及其9拍版，已移至verification/reference，仅保留用于回归。正式前端不再编译这些旧实现。

ncars_conv_maxpool_current的优化分支使用top根目录中的event_driven_conv_top；四通道9拍分支仍使用top/event_driven_conv_pe_onoff_4ch_9cycle.sv。原MNIST网络仍使用top/event_driven_conv_pe.v，因此它不属于可删除的重复模块。

清理后两条前端分支均通过编译，并分别通过99帧完整前端复核，数值和累计周期与调整前相同。原等价验证报告中的旧绝对路径由汇总脚本映射到reference，原始结果文件不改写。
