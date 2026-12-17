# N-CARS 前端联合仿真验证报告

> 本文已归还现有GPT/ncars_frontend_validation目录。历史源码路径../应按原目录位置解释，当前生产RTL在top；本目录执行路径现为top/GPT/ncars_frontend_validation。历史测试结论未改变。

## 范围与结论

当前目录上一级的10个RTL源码与验证开始时SHA256完全一致。本次没有修改生产RTL、LIF或FC。
使用ModelSim 10.1d与Icarus Verilog重新编译、elaboration并仿真，44项运行全部通过；两仿真器的汇总、逐帧周期及分通道统计完全相同。
本报告是有限测试集RTL功能验证，不是形式证明、上板验证、分类准确率或布局布线时序验证。

## 测试与比较

| 项目 | 每个仿真器的覆盖与结果 |
|---|---|
| 当前卷积与旧四通道Golden | 4组权重×99帧×2种ready模式=792帧；逐周期比较valid/address/全部104位数据、扫描、退休、pending、frontier和行缓存 |
| 原双极性卷积回归 | 4组权重×99帧=396帧；优化版、9拍版、原单极性参考联合检查 |
| 独立池化入口测试 | 40帧，包含连续地址、行内/跨行跳跃、全负、缺失补零、显式零、26位极值、各通道不同mask；另有一次flush后空帧读回 |
| 独立Current BRAM | 4帧，4224次正式读口比较；两组bank先写非零再分别复用为空帧；16种独立读使能组合 |
| 完整前端 | 792帧，每帧逐点检查4096个卷积值、池化稀疏写回和1024个正式BRAM读值，合计811008个BRAM结果/仿真器 |
| 握手与完成 | 检查暂停时数据保持、frame_written不得早于卷积/池化和bank完成、满双缓冲禁止新写帧、FIFO顺序读取、释放后复用 |

## 黄金参考和定点约定

run_validation.py使用PyTorch F.conv2d与F.max_pool2d独立稠密计算；不复用RTL事件展开、frontier或退休算法。输入用例复用已保存的固定集合：15个定向用例、64个确定随机用例、20个已固定N-CARS时间片。
四组权重：synthetic确定非零正负整数；limits包含32767/-32768；cancel包含ON/OFF相消；defaults直接解析当前顶层的72个16位字。每组完整十进制权重在vectors/<组>/weights_and_cases.json，实际打包字在cases.vh。没有重新量化权重或加载浮点checkpoint。
权重排列[输出通道,ON/OFF,核行,核列]，channel0占输出包最高26位。向量最高位对应左上角，输出地址row*32+col。软件使用不翻转的cross-correlation；RTL事件散射到周边位置时使用对应反向核索引，单事件及边界用例核对该关系。
16位有符号权重先扩展到26位，再合并双极性贡献和累加。每个输出最多18项，理论范围[-589824,589806]，不会触发26位溢出，因此float64参考在此范围精确；黄金文件保存26位补码。池化全负时保留负最大值，只有缺失位置才将零纳入比较。

## BRAM与握手

从当前编译后层次核实：1个共享controller、1个scanner、4个单通道PE、8个simple_dual_port_ram逻辑实例。两组bank各含4个256×26位RAM。8个逻辑RAM不等于已经确认8块物理BRAM。
pool_ready_w=write_busy_w；一次开始写后，writer在pool_done_w前持续busy。pool_valid && pool_ready时按独立4bit mask写四个通道。MaxPool必要时拉低conv_ready_w，卷积输出保持，消化窗口后恢复。测试中仅force池化下游ready制造周期暂停，没有修改生产接口。
pool_done_w提交bank，o_frame_written为其寄存输出；读任务等待正式read_ready并发起read_start。读地址/使能在下降沿给出，下一上升沿后检查同步返回数据与valid；四个读地址采用不同置换遍历完整256位置。
新写帧只清目标bank的1024bit有效位，不清整幅RAM；读时无效位置强制返回零。非零后空帧、连续时间步、满双bank、读写重叠与释放后复用均覆盖。

## 周期和分通道统计

以下为99帧前端start到frame_written延迟之和，不含BRAM读回耗时，不是含LIF/FC的完整推理延迟。测试时钟10ns仅是仿真激励，不代表Fmax。

| 权重组 | 无人工暂停前端周期 | 其中卷积周期 | 人工暂停前端周期 | 非零通道写次数 |
|---|---:|---:|---:|---:|
| synthetic | 126350 | 126004 | 153499 | 43454 |
| limits | 126350 | 126004 | 154935 | 46196 |
| cancel | 126350 | 126004 | 152505 | 35926 |
| defaults | 126350 | 126004 | 154935 | 47620 |

当前默认权重无人工暂停：

| 通道 | 写次数 | 正式读回比较次数 |
|---|---:|---:|
| 0 | 11793 | 25344 |
| 1 | 12255 | 25344 |
| 2 | 11804 | 25344 |
| 3 | 11768 | 25344 |

逐帧默认权重延迟（start到frame_written）：

| 帧 | 用例 | 周期 | 卷积周期 | 写次数 |
|---:|---|---:|---:|---:|
| 0 | empty | 8 | 5 | 0 |
| 1 | on_top_left | 146 | 143 | 4 |
| 2 | off_bottom_right | 53 | 50 | 4 |
| 3 | both_same_pixel | 101 | 98 | 12 |
| 6 | jump_2_15 | 146 | 139 | 23 |
| 7 | row_transition | 153 | 147 | 25 |
| 9 | empty_middle_rows | 164 | 159 | 25 |
| 10 | overlapping_neighborhoods | 132 | 128 | 21 |
| 11 | dense_on | 3163 | 3160 | 1024 |
| 12 | dense_off | 3163 | 3160 | 1024 |
| 13 | dense_both | 3163 | 3160 | 1024 |
| 15 | random_00 | 83 | 78 | 13 |
| 79 | ncars_train_sample0_t0 | 496 | 491 | 199 |

## 问题与限制

没有出现功能失败、死锁、丢数据、重复写入或完成信号提前。所有定向/随机覆盖均为有限集，不宣称覆盖所有输入。生产RTL无需修复。
ModelSim在bitmap_to_addr_stream.v:50提示vsim-8607：当前1024位整除分组宽度，补零重复次数为0。被忽略的是空补零项，后面的1024位输入完整保留；跨工具逐点/逐周期比较一致。本轮按要求不修改RTL消除此兼容性警告。重复建立BRAM工作库还会产生vlib-34提示，不影响编译仿真。
没有运行综合、布局布线、Fmax评估或上板；没有验证LIF、FC、分类精度；9拍完整前端分支此次仅参与编译，9拍卷积本体参与原回归。

## 保存内容与复现

- run_validation.py：黄金参考生成和编译仿真；summarize_validation.py：源码哈希、跨工具一致性检查及报告生成。
- 本目录4个SV testbench及check_bank_tasks.vh；历史卷积回归TB与Golden保留原路径并记录源码SHA256。
- vectors/<组>/：输入、黄金卷积/池化、权重、逐帧日志、每次结果JSON与ModelSim WLF；pool_vectors/：池化独立用例。
- bram/：独立RAM测试、VCD与WLF；synthetic目录另有前两帧端到端VCD，pool_vectors有前几帧VCD。ModelSim WLF保存完整各次运行。
- source_manifest.json与validation_summary.json：实际源版本和全部结果。

复现（需当前工程与已安装工具路径）：
```powershell
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' run_validation.py --generate
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' run_validation.py
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' run_validation.py --modelsim
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' run_validation.py --modelsim-regression
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' summarize_validation.py
```
