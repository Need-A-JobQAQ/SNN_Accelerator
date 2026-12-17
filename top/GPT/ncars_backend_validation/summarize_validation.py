"""检查所有运行证据、前端哈希、ROM、跨工具一致性后生成报告。"""
import hashlib
import json
import re
from pathlib import Path

ROOT=Path(__file__).resolve().parent;TOP=ROOT.parent
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
manifest=json.loads((ROOT/"reference_manifest.json").read_text())
front=json.loads((TOP/"ncars_frontend_validation/source_manifest.json").read_text())
assert all(sha(Path(p))==h for p,h in front.items()),"Frontend changed"
results=[]
for name in ["lif","fc","backend","network","legacy_lif","legacy_fc"]:
    pair=[]
    for engine in ["iverilog","modelsim"]:
        result=json.loads((ROOT/(name+"_"+engine+"_result.json")).read_text())
        for p,h in result["source_sha256"].items():assert sha(Path(p))==h,p
        for p,h in result.get("vector_sha256",{}).items():assert sha(ROOT/p)==h,p
        text=(ROOT/(name+"_"+engine+".log")).read_text()
        assert "PASS" in text and "SIM_FAIL" not in text and "FATAL:" not in text
        pair.append(result);results.append(result)
    if "summary" in pair[0]:assert pair[0]["summary"]==pair[1]["summary"],name
    if name in ["backend","network"]:
        assert re.findall(r"STEP_PASS (.*)",Path(pair[0]["log"]).read_text())==re.findall(r"STEP_PASS (.*)",Path(pair[1]["log"]).read_text())
for ch in range(2):
    coe=TOP/("ncars_fc_ch%d.coe"%ch)
    assert len(re.findall(r"[0-9a-fA-F]{16}",coe.read_text().split("memory_initialization_vector=",1)[1]))==256
vvp=(ROOT/"network_iverilog.out").read_text(errors="replace")
hierarchy={n:len(re.findall(r'\.scope module, "[^"]+" "'+n+r'"',vvp)) for n in
           ["shared_event_controller","conv_channel_pe","conv_lif_sparse_core","simple_dual_port_ram","block_aer_linear_layer","lif_neuron_cell"]}
assert hierarchy==dict(shared_event_controller=1,conv_channel_pe=4,conv_lif_sparse_core=4,simple_dual_port_ram=12,block_aer_linear_layer=1,lif_neuron_cell=2),hierarchy
summary=dict(passed=True,runs=12,frontend_unchanged=True,hierarchy=hierarchy,reference=manifest,results=results,
             file_sha256={str(p.relative_to(ROOT)):sha(p) for pattern in ["*.py","*.sv","*.vh","*.mem"] for p in ROOT.glob(pattern)})
summary["fc_implementation"]="Vivado BMG IP instances; local verification uses COE-derived interface models, not vendor IP simulation"
(ROOT/"validation_summary.json").write_text(json.dumps(summary,indent=2),encoding="utf-8")
text="""# N-CARS 后端与全网络适配验证报告

## 结论

ModelSim 10.1d、Icarus各完成6项运行，共12项全部通过。两工具的数值、步骤数、更新/读取统计和逐步周期一致。原前端10个源码的SHA256与上一阶段完全一致，未修改卷积、MaxPool或Current BRAM。

本阶段复用原稀疏LIF、Block-AER FC、输出LIF和计数判决算法。不是重新设计计算架构，没有增加网络层、重训、修改软件配置或上板。

## 模块与参数

| 项目 | 旧工程 | N-CARS |
|---|---|---|
| 隐藏层规模 | 1568；2×784 | 1024；4×256 |
| 每核神经元/膜电位RAM | 392×26bit | 256×26bit，四核共26624bit |
| Current连接 | 四核共享两个通道、两套仲裁 | 四核各直连一个通道，四个8位读地址 |
| 发放阈值 | 原工程1.0 | 隐藏层0.25=1024；输出层1.0=4096 |
| 稀疏跳过 | 1/32=128 | 保留；current bitmap OR active bitmap |
| 衰减/复位 | tau=2、hard reset=0 | 保留 |
| FC输入/输出 | 1568→10 | 1024→2 |
| 每类FC存储 | 392个64bit字，9位地址 | 256个64bit字，8位地址 |
| FC计算 | block32→group4，mask选择权重累加 | 不变；两类并行累加，不增加乘法器 |
| FC读取延迟 | 2拍 | 2拍 |
| 输出LIF | 10个 | 原layer参数设为2，各自保留膜电位 |
| 分类 | 旧100步配置/可提前停止 | 固定10步，脉冲计数argmax；平票类别0；不使用early_stop |

生产RTL修改：
- conv_lif_sparse_core.v：仅将发放阈值参数化；默认0.25，1/32判定和状态方程不变。
- conv_lif_sparse_multicore.v：新增可选四通道Current直连及事件流反压，传播发放阈值。默认两通道模式和1.0阈值保留旧多核行为，已运行旧回归。
- block_aer_linear_layer.v：新增可选N-CARS权重ROM，保留group4扫描、流水与累加；默认仍是旧权重IP路径，已运行旧回归。
- 新增ncars_backend.sv：四核LIF→原packer→原FC→原输出LIF→原分类器，负责时间步读缓冲生命周期。
- 新增ncars_snn_top.sv：连接已验证前端与后端，限制每样本接受10步；新样本清理两端状态。
- 新增ncars_backend_files.f和ncars_fc_ch0/1.mem。全部生产RTL与权重均直接位于top，不建重复PE版本。

新增控制寄存器仅服务连接：后端FSM、4bit时间步计数、FC帧结束pending位；网络顶层4bit已接受步数和样本完成位。FC的两段64bit读流水匹配原权重IP延迟。四个core的膜电位/active/FIFO等存储仍为原结构；本配置每核事件FIFO深度256，覆盖每核单步至多256个脉冲，不能将其资源当作新增优化收益。

## 数据布局、握手与样本复位

Flatten采用PyTorch NCHW：global=channel*256+row*16+col。四个core分别负责0～255、256～511、512～767、768～1023；bitmap位号也按这个顺序，数据包CH0占最高26位。

原LIF的AER地址是1023-global，并未更改。因此ROM导出按这个反向事件地址排列；event=0读取FC[:,1023]，event=1023读取FC[:,0]。独立FC测试覆盖首末地址和全部通道边界。

后端等待Current read_ready、发起read_start，待read_busy后启动LIF和FC。bitmap在读缓冲锁定后采样；同步读数据与原core一拍读取流水配合。LIF全部完成且事件FIFO排空后释放Current Bank，FC/输出LIF继续处理，前端可以复用被释放的Bank。所有step之间保留膜电位。

packer输出结束脉冲可能在FC忙于group扫描时到达，wrapper用一个pending位保留到FC ready再交付。事件仲裁器增加来自packer的反压；不能固定ready=1，否则packer/FC暂停时可能丢事件。core本地FIFO保留原缓存职责。

外部在新样本开始给i_sample_start一个周期脉冲，复位膜电位与计数；隐藏层依照原S_CLEAR逐地址清理256深度RAM后ready。时间步输入遵循i_step_valid/o_step_ready，未接受时保持ON/OFF数据稳定。o_prediction_valid在10次输出LIF完成后产生，0=Car、1=Background。样本中途强制sample_start会丢弃当前样本并清理，不应当作正常输入流操作。

## 权重、定点和参考

选定checkpoint为seed2026的第80轮，路径与SHA256见reference_manifest.json。已确认epoch、seed、类别顺序、tau、隐藏阈值和卷积权重。卷积量化结果与当前前端72个字逐个相同，因此没有修改前端。

FC真实矩阵是[2,1024]，共2048权重；对应完整网络72+2048=2120个无偏置权重。量化为16位有符号、12位小数（含符号共4位整数），最近偶数舍入后饱和到[-32768,32767]。FC权重无饱和项。两份ROM各256×64位，共32768bit；mask[0]对应字的最高16bit。导出后反向解码全部权重并核对，防止序列化丢失低位。

电流和膜电位使用26位有符号、12位小数。沿用现有ALU的26位补码回绕；算术右移1位对负数向负无穷取整，不加入新的舍入或饱和单元。FC累加器同样26位。参考程序逐操作模拟回绕和右移，不用浮点近似LIF。

隐藏层严格保留旧近似：update=(current!=0)|active；只有update的地址执行积分；放电则v=0、active=0；否则按abs(v)>=128更新active。inactive位置保留旧膜电位，并非把它清零。输出层两个神经元每步都积分，阈值4096。

generate_reference.py使用PyTorch稠密conv2d/max_pool2d计算前端、NumPy独立整数状态方程计算LIF、矩阵向量计算FC，不复用RTL退休或group扫描算法。权重和golden数组、逐步状态均保存。

## 验证覆盖

| 测试 | 每个仿真器结果 |
|---|---|
| 独立四核LIF | 两个样本×10步；20480个膜电位、脉冲、active逐点比较；98次仅新电流、163次仅历史active、74次两者都有、20145次两者都无 |
| 独立FC | 137例；全零、全一、首末地址、通道边界、固定随机输入及全部联合测试隐藏脉冲，逐类电流一致 |
| 独立后端联合 | Python池化结果直接写入真实四通道Current BRAM，再接LIF/FC/输出LIF；12样本×10步 |
| 全网络 | 正式ncars_snn_top，ON/OFF→原卷积→原池化→原Current BRAM→后端；12样本×10步 |
| 原多核LIF回归 | 默认两通道模式与旧单核稀疏层行为一致 |
| 原Block-AER FC回归 | 旧十输出、1568输入及stub权重路径通过 |

12个样本包括6个人工/固定随机样本、4个训练集内部验证划分样本（索引0、13、28、36）、2个官方测试集样本（索引0、1）。每个真实样本读取完整10个ON/OFF时间片。没有把120步说成120个真实样本，也没有进行完整数据集分类评测。

后端联合与全网络分别比较：每步输入Current、更新bitmap、所有1024个隐藏膜电位与active、隐藏脉冲、两类FC电流、两个输出膜电位与脉冲、最终计数/类别。每项共122880个隐藏膜电位检查，46697次实际更新，45101次非零电流读取。历史active触发的1596次额外更新未被跳过。未出现FIFO overflow、丢事件、重复步骤、跨样本残留或超时死锁。

当前编译层次确认：1个卷积共享controller、4个conv_channel_pe、4个LIF core、1个FC和2个输出LIF单元。simple_dual_port_ram共12个逻辑实例，其中8个Current、4个膜电位；FC是两组可推断ROM，不是额外复制卷积。

## 周期

后端联合测试总计57468拍；正式全网络测试总计134959拍，均包含12个样本的120步、测试驱动间隔和样本复位等待，不是单样本延迟或纯计算周期。按10ns测试时钟分别为574.68us和1.34959ms，但仿真时钟不代表已实现Fmax。

backend_cycles.csv和network_cycles.csv保存每步从输入被接受到对应输出LIF完成的延迟，其中包含可能的排队等待。启用前端/后端跨步重叠后，不能简单相加每步延迟作为样本墙钟耗时。

## 风险与未完成事项

- 没有进行Vivado综合、布局布线或上板；不能提供实测LUT/FF/BRAM/Fmax变化。逻辑存储规模不是器件物理资源报告。
- 没有测量量化后完整验证集/官方测试集准确率，不沿用90.18%作为RTL准确率。
- 与Python逐位一致指包含1/32跳过与定点算术的参考，不指浮点训练模型。独立比较有/无跳过的同一定点模型：当前12样本膜电位有1026处差异，隐藏/输出脉冲和预测无差异；不能推广到整个数据集。
- 初次权重文件序列化问题已修复，定位与修复记录见FAILURE_AND_FIX.md。没有改golden计算掩盖失败。
- ModelSim提示部分未使用调试端口/旧模式端口未连接，以及现有bitmap helper的零次补零拼接兼容性警告；四通道分支不读取旧输入，双工具运行一致。这些不是“零警告编译”的结果。
- Vivado工程需加入两个FC .mem初始化文件及ncars_backend_files.f列出的源码，设置新顶层ncars_snn_top；旧snn_top和fpga_top_power_eval未替换为N-CARS板级封装。
- 原始后端快照保存在reference/；已有训练、旧RTL测试和前端报告未覆盖。没有提交或push。

## 文件与复现

生产入口：../ncars_snn_top.sv；后端：../ncars_backend.sv；完整文件表：../ncars_backend_files.f。所有新的生产RTL直接位于top。

本目录保存generate_reference.py、run_validation.py、summarize_validation.py、三个主要testbench及后端fixture、FC .mem副本、量化矩阵npz、全部golden .mem、源码/向量哈希、各次编译和仿真日志、CSV、VCD与ModelSim WLF。reference_manifest.json列出12样本名称、checkpoint来源和预测计数。

从top目录执行（使用本机PyTorch环境）：
```powershell
& 'D:\\Me\\software\\anaconda\\exe\\envs\\pytorch\\python.exe' ncars_backend_validation/generate_reference.py
& 'D:\\Me\\software\\anaconda\\exe\\envs\\pytorch\\python.exe' ncars_backend_validation/run_validation.py
& 'D:\\Me\\software\\anaconda\\exe\\envs\\pytorch\\python.exe' ncars_backend_validation/run_validation.py --modelsim
& 'D:\\Me\\software\\anaconda\\exe\\envs\\pytorch\\python.exe' ncars_backend_validation/run_validation.py --legacy
& 'D:\\Me\\software\\anaconda\\exe\\envs\\pytorch\\python.exe' ncars_backend_validation/run_validation.py --legacy --modelsim
& 'D:\\Me\\software\\anaconda\\exe\\envs\\pytorch\\python.exe' ncars_backend_validation/summarize_validation.py
```

本阶段至此停止，不继续修改其他模块。
"""
text=text.replace("新增可选N-CARS权重ROM", "新增可选N-CARS Vivado权重IP实例")
text=text.replace("FC是两组可推断ROM", "FC是两组Vivado Block Memory Generator IP")
text=text.replace("新增ncars_backend_files.f和ncars_fc_ch0/1.mem。", "新增ncars_fc_ch0/1.coe及create_ncars_fc_ips.tcl；临时文件清单已清理。")
text=text.replace("Vivado工程需加入两个FC .mem初始化文件及ncars_backend_files.f列出的源码", "Vivado工程需运行create_ncars_fc_ips.tcl生成两个COE初始化的权重IP，并加入所需RTL")
text=text.replace("完整文件表：../ncars_backend_files.f。", "Vivado权重IP设置见../VIVADO_FC_IP.md。")
text=text.replace("FC .mem副本", "COE来源的本地IP接口模型")
text += "\n## FC IP接口修正\n\n生产FC已移除推断ROM与readmemh，实例化ncars_fc_weights_0/1。当前回归使用COE导出的同名接口功能模型，未冒充Vivado厂商IP仿真；目标工程还需执行create_ncars_fc_ips.tcl生成真实IP。\n"
(ROOT/"BACKEND_VALIDATION_REPORT.md").write_text(text,encoding="utf-8")
print("PASS: 12 runs verified, both simulators identical, frontend unchanged, FC COE IP interfaces checked")
print(hierarchy)
