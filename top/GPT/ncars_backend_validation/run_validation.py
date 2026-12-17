"""当前后端独立、联合、全网络仿真；不修改黄金结果或生产前端。"""
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path
from make_ip_sim import generate as generate_ip_sim

ROOT=Path(__file__).resolve().parent
TOP=ROOT.parent
IV=Path(r"D:\Me\study\CPU\my_risc-v\iverilog\iverilog\iverilog\bin")
MS=Path(r"D:\Me\software\quartusll\altera\modelsim_ase\win32aloem")
FRONT=[TOP/name for name in ["shared_event_controller.sv","conv_channel_pe.sv","event_driven_conv_top.sv","event_driven_conv_pe_onoff_4ch_9cycle.sv","ncars_conv_maxpool_current.sv","sparse_signed_maxpool2x2_4ch.sv","conv_current_pingpong_buffer_4ch.sv","simple_dual_port_ram.v","spike_event_scanner.v","bitmap_to_addr_stream.v"]]
BACK=[TOP/n for n in ["ncars_backend.sv","ncars_snn_top.sv","conv_lif_sparse_core.v","conv_lif_sparse_multicore.v",
      "aer_event_fifo.v","aer_event_arbiter.v","aer_to_block_mask_packer.v","block_aer_linear_layer.v",
      "lif_neuron_layer.v","lif_neuron_cell.v","output_logic.sv"]]

def digest(p):return hashlib.sha256(p.read_bytes()).hexdigest()

def run(args,log,timeout=600):
    p=subprocess.run([str(v) for v in args],cwd=ROOT,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                     text=True,errors="replace",timeout=timeout)
    log.write_text(p.stdout,encoding="utf-8")
    if p.returncode or re.search(r"\*\* (?:Error|Fatal):|FATAL:",p.stdout):raise RuntimeError(str(log)+"\n"+p.stdout[-3000:])
    return p.stdout

def main():
    engine="modelsim" if "--modelsim" in sys.argv else "iverilog"
    reference=json.loads((TOP/"ncars_frontend_validation/source_manifest.json").read_text())
    assert all(digest(Path(p))==h for p,h in reference.items()),"Frontend changed"
    ip_model=generate_ip_sim()
    reports=[]
    if "--legacy" in sys.argv:
        jobs=[("legacy_lif","GPT_conv_lif_sparse_multicore_tb",["conv_lif_layer_sparse.v","conv_lif_sparse_multicore.v","conv_lif_sparse_core.v",
               "simple_dual_port_ram.v","bitmap_to_addr_stream.v","current_bank_2way_arbiter.v","aer_event_fifo.v","aer_event_arbiter.v"]),
              ("legacy_fc","GPT_block_aer_linear_layer_tb",["block_aer_linear_layer.v"])]
        for name,tb,files in jobs:
            sources=[TOP.parent/"tb/GPT"/(tb+".v")]+[TOP/n for n in files]
            stem=name+"_"+engine
            if engine=="iverilog":
                binary=ROOT/(stem+".out")
                run([IV/"iverilog.exe","-g2012","-s",tb,"-o",binary]+sources,ROOT/(stem+"_compile.log"))
                output=run([IV/"vvp.exe",binary],ROOT/(stem+".log"))
            else:
                work=ROOT/(stem+"_work")
                run([MS/"vlib.exe",work],ROOT/(stem+"_library.log"))
                run([MS/"vlog.exe","-sv","-work",work]+sources,ROOT/(stem+"_compile.log"))
                output=run([MS/"vsim.exe","-c","-onfinish","stop","-lib",work,tb,"-do","run -all; quit -f"],ROOT/(stem+".log"))
            assert "SIM_PASS" in output and "SIM_FAIL" not in output,output
            (ROOT/(stem+"_result.json")).write_text(json.dumps(dict(test=name,engine=engine,passed=True,
                source_sha256={str(p):digest(p) for p in sources}),indent=2),encoding="utf-8")
            print(stem+": PASS",flush=True)
        return
    for name,tb in [("lif","lif_tb"),("fc","fc_tb"),("backend","ncars_network_tb"),("network","ncars_network_tb")]:
        stem=name+"_"+engine
        sources=FRONT+BACK+[ROOT/(tb+".sv"),ROOT/"ncars_backend_fixture.sv",ip_model]
        defines=["NCARS_BACKEND_ONLY"] if name=="backend" else []
        if engine=="iverilog":
            binary=ROOT/(stem+".out")
            run([IV/"iverilog.exe","-g2012","-I",ROOT,"-s",tb,"-o",binary]+
                ["-D"+v for v in defines]+sources,ROOT/(stem+"_compile.log"))
            output=run([IV/"vvp.exe","-i",binary],ROOT/(stem+".log"))
        else:
            work=ROOT/(stem+"_work")
            run([MS/"vlib.exe",work],ROOT/(stem+"_library.log"))
            run([MS/"vlog.exe","-sv","-work",work,"+incdir+"+str(ROOT)]+
                ["+define+"+v for v in defines]+sources,ROOT/(stem+"_compile.log"))
            output=run([MS/"vsim.exe","-c","-onfinish","stop","-voptargs=+acc","-wlf",ROOT/(stem+".wlf"),
                        "-lib",work,tb,"-do","log -r /*; run -all; quit -f"],ROOT/(stem+".log"))
        passed=re.findall(r"^(?:# )?PASS .*",output,re.M)
        assert len(passed)==1,str(ROOT/(stem+".log"))
        counts={k:int(v) for k,v in re.findall(r"(\w+)=(\d+)",passed[0])}
        if name in ["backend","network"]:
            assert counts["samples"]==12 and counts["steps"]==120
            assert len(re.findall(r"STEP_PASS ",output))==120 and len(re.findall(r"SAMPLE_PASS ",output))==12
        report=dict(test=name,engine=engine,summary=counts,
                    source_sha256={str(p):digest(p) for p in sources},
                    vector_sha256={p.name:digest(p) for p in ROOT.glob("*.mem")},
                    log=str(ROOT/(stem+".log")))
        (ROOT/(stem+"_result.json")).write_text(json.dumps(report,indent=2),encoding="utf-8")
        reports.append(report)
        print(stem+": "+passed[0],flush=True)
    assert all(digest(Path(p))==h for p,h in reference.items()),"Frontend changed"
    (ROOT/(engine+"_results.json")).write_text(json.dumps(reports,indent=2),encoding="utf-8")

if __name__=="__main__":main()
