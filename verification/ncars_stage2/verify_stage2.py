"""编译并核对第二阶段池化/缓存与完整前端，保留逐帧日志和源码哈希。"""
import argparse
import hashlib
import json
import re
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parent
TOP=Path(r"D:\Me\study\Accelerator\B shoucuo\snn_verilog\snn\top")
TOOLS=Path(r"D:\Me\study\CPU\my_risc-v\iverilog\iverilog\iverilog\bin")
RTL=["ncars_conv_maxpool_current.sv","event_driven_conv_top.sv",
     "shared_event_controller.sv","conv_channel_pe.sv",
     "event_driven_conv_pe_onoff_4ch_9cycle.sv","sparse_signed_maxpool2x2_4ch.sv",
     "conv_current_pingpong_buffer_4ch.sv","simple_dual_port_ram.v",
     "spike_event_scanner.v","bitmap_to_addr_stream.v"]


def run(command,log):
    result=subprocess.run([str(v) for v in command],cwd=ROOT,text=True,errors="replace",
                          stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=300)
    log.write_text(result.stdout,encoding="utf-8")
    if result.returncode: raise RuntimeError(str(command)+"\n"+result.stdout[-4000:])
    return result.stdout


def verify(name,source,directory,parameters=()):
    binary=directory/(name+".out")
    command=[TOOLS/"iverilog.exe","-g2012","-I",ROOT,"-I",directory,"-s",source.stem]
    command+=list(parameters)+["-o",binary,source]+[TOP/v for v in RTL]
    run(command,directory/(name+"_compile.log"))
    output=run([TOOLS/"vvp.exe","-i",binary,"+DATA_DIR="+directory.as_posix()],directory/(name+".log"))
    passed=re.findall(r"^PASS .*",output,re.M)
    if len(passed)!=1 or "FATAL" in output: raise RuntimeError("Missing PASS: "+output[-4000:])
    counts={key:int(value) for key,value in re.findall(r"(\w+)=(\d+)",passed[0])}
    frames=[]
    for row in re.findall(r"^FRAME_PASS (.*)",output,re.M):
        frames.append({key:int(value) for key,value in re.findall(r"(\w+)=(\d+)",row)})
    if "chain_frames" in counts:
        if len(frames)!=counts["chain_frames"] or len(re.findall(r"^READ_PASS ",output,re.M))!=counts["chain_frames"]:
            raise RuntimeError("Incomplete chain log")
    elif len(re.findall(r"^READ_PASS ",output,re.M))!=counts["pool_frames"]+counts["flush_frames"]:
        raise RuntimeError("Incomplete pool log")
    paths=[TOP/v for v in RTL]+[source,ROOT/"check_bank_tasks.vh"]
    report=dict(summary=counts,frames=frames,
                source_sha256={str(path.relative_to(TOP) if TOP in path.parents else path.name):
                               hashlib.sha256(path.read_bytes()).hexdigest() for path in paths},
                vector_sha256={path.name:hashlib.sha256(path.read_bytes()).hexdigest()
                               for path in sorted(directory.glob("*.mem"))})
    (directory/(name+"_result.json")).write_text(json.dumps(report,indent=2),encoding="utf-8")
    print(name+": "+passed[0],flush=True)


def main():
    p=argparse.ArgumentParser()
    p.add_argument("--pool-only",action="store_true")
    p.add_argument("--skip-pool",action="store_true")
    p.add_argument("--modes",nargs="+",default=["synthetic","limits","cancel","trained"])
    p.add_argument("--variants",nargs="+",default=["fast_stall","serial_stall"])
    args=p.parse_args()
    if not args.skip_pool:
        verify("pool",ROOT/"sparse_maxpool_current_tb.sv",ROOT/"pool_vectors")
    if not args.pool_only:
        for mode in args.modes:
            for variant in args.variants:
                serial=int(variant.startswith("serial"))
                stalls=int(variant.endswith("stall"))
                verify(variant,ROOT/"ncars_stage2_chain_tb.sv",ROOT/"chain_vectors"/mode,
                       ["-Pncars_stage2_chain_tb.SERIAL="+str(serial),
                        "-Pncars_stage2_chain_tb.STALL_OUTPUT="+str(stalls)])


if __name__=="__main__": main()
