"""新旧逐周期等价验证、原双极性完整回归，以及模块层次核查。"""
import argparse
import hashlib
import json
import re
import subprocess
from pathlib import Path

ROOT=Path(__file__).resolve().parent
TOP=ROOT.parents[1]
RTL=TOP
REFERENCE=ROOT/"reference"
TOOLS=Path(r"D:\Me\study\CPU\my_risc-v\iverilog\iverilog\iverilog\bin")
ORIGINAL=TOP.parent/"verification/ncars_onoff"
VECTOR_ROOT=ROOT/"vectors/ncars_onoff_verification"


def run(command,log):
    result=subprocess.run([str(v) for v in command],cwd=ROOT,text=True,errors="replace",
                          stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=600)
    log.write_text(result.stdout,encoding="utf-8")
    if result.returncode: raise RuntimeError(str(command)+"\n"+result.stdout[-4000:])
    return result.stdout


def topology(path):
    scopes={}
    for line in path.read_text(errors="replace").splitlines():
        match=re.match(r'(S_\w+) \.scope (\w+), "([^"]+)"(?: "([^"]+)")?',line)
        if match:
            parent=re.search(r', (S_\w+);$',line)
            scopes[match[1]]=(match[2],match[3],match[4],parent[1] if parent else None)
    dut=[key for key,v in scopes.items() if v[0]=="module" and v[1]=="dut" and v[2]=="event_driven_conv_top"]
    assert len(dut)==1
    def belongs(key):
        while key in scopes:
            if key==dut[0]: return True
            key=scopes[key][3]
        return False
    counts={}
    for key,value in scopes.items():
        if value[0]=="module" and belongs(key): counts[value[2]]=counts.get(value[2],0)+1
    assert counts.get("shared_event_controller")==1,counts
    assert counts.get("conv_channel_pe")==4,counts
    assert counts.get("spike_event_scanner")==1,counts
    assert counts.get("bitmap_to_addr_stream")==1,counts
    return counts


def save_report(path,output,sources,modules=None):
    passed=re.findall(r"^PASS .*",output,re.M)
    if len(passed)!=1 or "FATAL" in output: raise RuntimeError("Missing PASS: "+output[-4000:])
    summary={key:int(value) for key,value in re.findall(r"(\w+)=(\d+)",passed[0])}
    frames=[{key:int(value) for key,value in re.findall(r"(\w+)=(\d+)",line)}
            for line in re.findall(r"^CASE_PASS (.*)",output,re.M)]
    if len(frames)!=summary["cases"]: raise RuntimeError("Incomplete frame log")
    report=dict(summary=summary,frames=frames,
                source_sha256={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},
                hierarchy=modules)
    path.write_text(json.dumps(report,indent=2),encoding="utf-8")
    print(path.name+": "+passed[0],flush=True)


def equivalence(mode,profile):
    directory=VECTOR_ROOT/mode
    name="equivalence_profile%d"%profile
    sources=[ROOT/"conv_modular_equivalence_tb.sv",RTL/"event_driven_conv_top.sv",
             RTL/"shared_event_controller.sv",RTL/"conv_channel_pe.sv",
             REFERENCE/"event_driven_conv_pe_onoff_4ch.sv",TOP/"spike_event_scanner.v",TOP/"bitmap_to_addr_stream.v"]
    binary=directory/(name+".out")
    run([TOOLS/"iverilog.exe","-g2012","-I",directory,"-s","conv_modular_equivalence_tb",
         "-Pconv_modular_equivalence_tb.READY_PROFILE="+str(profile),"-o",binary]+sources,directory/(name+"_compile.log"))
    modules=topology(binary)
    output=run([TOOLS/"vvp.exe","-i",binary,"+DATA_DIR="+directory.as_posix()],directory/(name+".log"))
    save_report(directory/(name+"_result.json"),output,sources,modules)


def original(mode):
    directory=VECTOR_ROOT/mode
    binary=directory/"original_regression.out"
    sources=[ORIGINAL/"GPT_event_driven_conv_pe_onoff_tb.sv",REFERENCE/"event_driven_conv_pe_onoff.v",
             REFERENCE/"event_driven_conv_pe_onoff_9cycle.v",ORIGINAL/"ncars_onoff_verification/event_driven_conv_pe_reference32.v",
             TOP/"spike_event_scanner.v",TOP/"bitmap_to_addr_stream.v"]
    run([TOOLS/"iverilog.exe","-g2012","-I",directory,"-s","GPT_event_driven_conv_pe_onoff_tb",
         "-o",binary]+sources,directory/"original_regression_compile.log")
    output=run([TOOLS/"vvp.exe","-i",binary,"+DATA_DIR="+directory.as_posix()],directory/"original_regression.log")
    passed=re.search(r"^PASS cases=(\d+) channels=4 fast_cycles=(\d+) serial_cycles=(\d+) baseline_cycles=(\d+)$",output,re.M)
    if not passed: raise RuntimeError(output[-4000:])
    count,fast,serial,baseline=map(int,passed.groups())
    assert count==99 and fast==baseline
    report=dict(cases=count,channels=4,fast_cycles=fast,serial_cycles=serial,baseline_cycles=baseline,
                source_sha256={str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources})
    (directory/"original_regression_result.json").write_text(json.dumps(report,indent=2),encoding="utf-8")
    print(mode+": original "+passed[0],flush=True)


if __name__=="__main__":
    p=argparse.ArgumentParser()
    p.add_argument("--original",action="store_true")
    p.add_argument("--modes",nargs="+",default=["synthetic","limits","cancel","trained"])
    p.add_argument("--profiles",nargs="+",type=int,default=[0,1])
    args=p.parse_args()
    for mode in args.modes:
        if args.original: original(mode)
        else:
            for profile in args.profiles: equivalence(mode,profile)
