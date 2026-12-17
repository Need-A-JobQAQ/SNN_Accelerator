# N-CARS FC 权重 IP

生产RTL只实例化Vivado Block Memory Generator，不使用推断ROM或`$readmemh`。

| 模块名 | 初始化文件 | 数据宽度 | 深度 | 地址宽度 | 读延迟 |
|---|---|---:|---:|---:|---:|
| ncars_fc_weights_0 | ncars_fc_ch0.coe | 64 | 256 | 8 | 2拍 |
| ncars_fc_weights_1 | ncars_fc_ch1.coe | 64 | 256 | 8 | 2拍 |

打开实际Vivado工程，在Tcl Console执行：

```tcl
source {D:/Me/study/Accelerator/B shoucuo/snn_verilog/snn/top/create_ncars_fc_ips.tcl}
```

脚本在当前工程内创建并生成两个IP，不覆盖原来的weights_0～9。配置与原权重IP相同：Single Port ROM、Use ENA Pin、Primitive Output Register开启、Core Output Register关闭，不启用RSTA或REGCEA端口；只有深度和COE改为N-CARS配置。

连接接口为`clka/ena/addra[7:0]/douta[63:0]`。不要将输出寄存器关闭成1拍，否则FC流水时序不匹配。

本地Icarus/独立ModelSim回归使用验证目录中从COE生成的同端口、同两拍时序功能模型。这不等于Vivado官方IP仿真；在Vivado中只使用真实IP输出产品，**不要加入ncars_backend_validation/ncars_fc_ip_sim.sv**，避免同名模块冲突。

真实IP尚需在目标Vivado工程执行上述脚本生成。本目录不伪造XCI，不擅自修改用户已打开的工程。
# 文档位置说明

本文从top/VIVADO_FC_IP.md迁入top/.md/VIVADO_FC_IP.md。下文脚本、COE和执行路径仍以原top为基准；生产文件未移动。

