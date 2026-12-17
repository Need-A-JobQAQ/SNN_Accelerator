"""仅供本地无Vivado库的仿真：从COE生成同名、同端口、两拍延迟的IP功能模型。"""
import re
from pathlib import Path
ROOT=Path(__file__).resolve().parent
TOP=ROOT.parent

def generate():
    parts=["// 仅供Icarus/独立ModelSim回归，Vivado工程使用真实IP，禁止加入此模型。\n"]
    for channel in range(2):
        text=(TOP/("ncars_fc_ch%d.coe"%channel)).read_text()
        words=re.findall(r"[0-9a-fA-F]{16}",text.split("memory_initialization_vector=",1)[1])
        assert len(words)==256
        parts.append("module ncars_fc_weights_%d(input wire clka,ena,input wire [7:0] addra,output reg [63:0] douta);\n"%channel)
        parts.append("localparam [16383:0] CONTENT=16384'h"+"".join(words)+";\n")
        parts.append("reg [63:0] pipe0;\nalways @(posedge clka) if(ena) begin\npipe0<=CONTENT[(255-addra)*64+:64];\ndouta<=pipe0;\nend\nendmodule\n")
    target=ROOT/"ncars_fc_ip_sim.sv"
    target.write_text("".join(parts),encoding="utf-8")
    return target

if __name__=="__main__":generate()
