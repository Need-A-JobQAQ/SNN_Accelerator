# 历史对照源码

> 本文已归还现有GPT/event_conv_modular/verification/reference目录，与参考源码放在一起。

这里的三个PE仅供回归和Golden对照，不加入生产综合文件列表：

- event_driven_conv_pe_onoff_4ch.sv：模块化重构前的四通道Golden。
- event_driven_conv_pe_onoff.v：第一阶段单输出通道双极性优化版。
- event_driven_conv_pe_onoff_9cycle.v：第一阶段单输出通道双极性9拍版。

生产前端的优化路径现在使用top/event_driven_conv_top.sv；四通道9拍理解路径仍使用top/event_driven_conv_pe_onoff_4ch_9cycle.sv。

本目录的.txt文件是路径调整前测试依赖的历史文本快照，仅用于核对旧验证记录的源码哈希，不是编译源。
