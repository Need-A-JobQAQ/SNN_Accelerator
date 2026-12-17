# 原 snn_top 输入及前端接入验证

## 2026-12-15：ON/OFF专用顶层清理

用户要求当前版本不再兼容MNIST输入。已删除主线snn_top中的P_USE_ONOFF_INPUT、关联三目判断、Poisson分支、旧双通道卷积/Current分支及旧LIF/FC选择分支；ON/OFF默认配置直接作为当前配置。原control_unit、四通道计算模块、输入pending和Current/AER/Block/FC握手未改算法。

主线不再保留MNIST专用核权重和PRNG参数，发射信号由frontend_poisson_en_r改为frontend_step_issue_r。后文11月25日的兼容参数描述仅是历史记录，不代表当前接口。

用户建立的top/MNIST_old保存15个旧专用模块和本轮修改前的snn_top.sv快照：poisson_encoder.v、prng_lfsr.sv、conv_layer_parallel.v、conv_layer.v、conv_pe.v、event_driven_conv_pe.v、conv_current_buffer.v、conv_current_pingpong_buffer.v、conv_lif_layer.v、conv_lif_layer_sparse.v、linear_layer.v、neuron_processing_unit.v、aer_linear_layer.v、spike_vector_to_aer.v、current_bank_2way_arbiter.v。共享扫描器、LIF单元、四核LIF、FIFO和Block FC留在top。

MNIST_old/snn_top.sv是兼容模式快照，使用旧MNIST路径需显式设置其中P_USE_ONOFF_INPUT=0；它不是当前生产顶层。不要将MNIST_old连同top递归加入当前Vivado编译，否则会出现同名snn_top。归档模块按旧测试需要单独加入，不复制共享模块。

验证仍使用第80轮权重和独立定点参考：ModelSim下12样本x10步的正常输入与延迟2000拍输入均通过，分别为135899拍和136913拍，与清理前相同。每轮122880个隐藏膜电位、FC电流、输出膜电位/脉冲和预测均一致。旧Loader、独立LIF、独立FC、旧多核LIF及旧Block FC五项回归通过；回归脚本已修正迁入GPT后的工程根路径，并从MNIST_old取旧模块。此次未进行厂商IP验证、综合或上板。

复现命令从top执行：

```powershell
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' GPT/ncars_backend_validation/run_original_top.py --modelsim
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' GPT/ncars_backend_validation/run_original_top.py --modelsim --delay --regression
```

以下为原始接入记录，保留当时的版本说明与测试结果。

> 本文已归还现有GPT/ncars_backend_validation目录。历史源码路径../应按原目录位置解释，当前生产RTL在top；报告中的脚本位置现为top/GPT/ncars_backend_validation。历史测试结论未改变。

日期：2026-11-25。

## 实际修改

生产计算RTL只修改 `../image_loader.sv`、`../snn_top.sv`。新增输入初始化 `../photo_input.coe` 和现有IP配置脚本 `../configure_photo_input.tcl`。测试源、复现脚本和本报告保存在已有验证目录，没有新增生产顶层或生产模块目录。

- Loader保留原四状态和两拍读流水，新增单次读取字数及锁存起始地址；物理深度320，每次32字。步内地址用于解包。
- 原snn_top默认选择ON/OFF模式：10步、32x32、4通道、池化后每通道256、1024个隐藏神经元、2个分类输出。通过P_USE_ONOFF_INPUT=0可选择保留的MNIST连接与旧默认参数；旧测试平台需显式设此参数。
- 直接实例化已有event_driven_conv_top、sparse_signed_maxpool2x2_4ch及conv_current_pingpong_buffer_4ch，不实例化ncars_snn_top、ncars_backend或ncars_conv_maxpool_current。
- 原control_unit不改动。只有第0步加载完成才启动运行；输入有效位保持到卷积接收。原前端发射许可通过pending位保留，输入晚到不会丢许可。
- ON/OFF接收后，控制器内部锁存本步输入，Loader可读取下一步；无额外2048-bit输入双缓冲。Step9接收后不再预取。
- Current先锁定读Bank，再启动隐藏LIF，确保bitmap已有效。保持原AER FIFO、Block FIFO、FC结束pending及输出层完成握手。
- 新样本请求仅一次复位隐藏LIF、输出LIF、FC和分类状态；时间步间不复位。隐藏LIF保留1/32近似、current_bitmap OR active_bitmap，阈值设置0.25。
- 四通道LIF复用原接口，core FIFO配置256，以覆盖高密度测试；FC继续使用原Block-AER算法及两份COE权重IP，1024→2。

## 首轮发现与修复

1. ModelSim 10.1d要求声明后引用：将发射条件表达式移到相关寄存器声明之后。
2. 高密度输入触发全局AER FIFO overflow：新四通道多核输出遵循valid/ready，而原FIFO输入是写请求。顶层只在valid且FIFO未满时入队，并向上游反压。Block FIFO入口同样进行握手转换。FIFO、仲裁器、packer和FC内部未修改。
3. 沙箱内仿真器启动存在Windows DLL重定位/异常退出问题；沙箱外运行后Icarus与ModelSim正常完成。未将失败运行记作通过。

## 实际通过的测试

| 测试 | 结果 |
|---|---|
| 原snn_top端到端，Icarus正常输入 | 12样本x10步通过；135899拍 |
| 原snn_top端到端，ModelSim正常输入 | 相同120步通过；135899拍 |
| 原snn_top端到端，ModelSim延迟输入 | 人为延迟一次下一步Loader启动2000拍，pending保持并恢复；136913拍 |
| 旧Loader兼容性，ModelSim | 两次98字加载，196字/1568像素逐字一致；新增base端口不连接仍兼容整幅加载 |
| 独立四核LIF，ModelSim | 20步、20480状态检查通过 |
| 独立FC，ModelSim | 137个用例通过 |
| 原两通道多核LIF回归，ModelSim | SIM_PASS，与原单核稀疏行为一致 |
| 原十输出Block-AER FC回归，ModelSim | SIM_PASS，group4累加一致 |

每次端到端运行均验证：120次Loader完成、120次卷积输入接收、仅12次样本运行启动；每样本严格读取地址0～319。检查内部输入锁存不被Loader预取覆盖；正常输入有3361拍Loader与前端忙同时成立，延迟测试为3325拍。

每轮逐点核对122880个隐藏膜电位，46697次更新，45101次非零Current读取；并比较更新bitmap、active bitmap、隐藏脉冲、FC电流、输出膜电位/脉冲、分类和最大脉冲计数。参考仍为第80轮checkpoint独立PyTorch卷积/池化及整数LIF/矩阵运算，未更改数学模型来适配RTL。

12样本包括6个人工/固定随机样本、4个内部验证样本和2个官方测试样本。周期是整个测试平台运行总拍数，包含加载、样本复位与驱动间隔，不是单样本延迟或完整数据集准确率测量。延迟2000拍部分与原有计算重叠，故总拍数并非简单增加2000。

原前端10个源码与历史source_manifest的SHA256全部一致；control_unit与MNIST备份SHA256相同。原AER/Block FIFO及FC、LIF计算模块本轮均未修改。

## IP及复现边界

photo_input.coe为本轮参考集合中的validation_0样本：完整10步，顺序为每步16字ON、16字OFF，高位像素在前。共320个64-bit字。不是全零占位输入，也不是完整数据集。

外部历史Vivado工程的photo_input.xci仍为98深度，本轮未擅自修改该工程。需在目标工程打开后执行：

```tcl
source {完整路径/top/configure_photo_input.tcl}
```

FC还需工程中已有ncars_fc_weights_0/1真实IP（对应ncars_fc_ch0/1.coe）。本地仿真使用两拍同名接口模型；photo_input使用两拍ROM功能模型。未运行真实厂商IP联合仿真、Vivado综合、布局布线或上板，不提供LUT/FF/Fmax结论。

ModelSim存在既有零次拼接警告、旧测试中有意未连接的新端口警告，不宣称零警告。旧完整MNIST顶层未做图像分类回归；已验证旧Loader、旧LIF和旧FC测试。

复现：

```powershell
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' ncars_backend_validation/run_original_top.py
& 'D:\Me\software\anaconda\exe\envs\pytorch\python.exe' ncars_backend_validation/run_original_top.py --modelsim --delay --regression
```

临时MEM、编译输出、ModelSim工作库及IP功能模型在系统临时目录生成并自动清理，不写入生产top。保留测试源、日志、CSV和VCD。original_top_tb.sv包含本地ROM模型，仅用于独立测试，不应与真实photo_input IP一同加入Vivado工程。
