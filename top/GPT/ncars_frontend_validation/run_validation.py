"""当前前端联合验证：独立稠密黄金参考、双仿真器、保留全部证据。"""
import hashlib
import importlib.util
import json
import re
import subprocess
import sys
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parent
TOP = ROOT.parent
OLD = TOP.parent / "verification"
REF = TOP / "event_conv_modular/verification/reference"
IV = Path(r"D:\Me\study\CPU\my_risc-v\iverilog\iverilog\iverilog\bin")
MS = Path(r"D:\Me\software\quartusll\altera\modelsim_ase\win32aloem")
RTL = [TOP / name for name in ["shared_event_controller.sv","conv_channel_pe.sv","event_driven_conv_top.sv","event_driven_conv_pe_onoff_4ch_9cycle.sv","ncars_conv_maxpool_current.sv","sparse_signed_maxpool2x2_4ch.sv","conv_current_pingpong_buffer_4ch.sv","simple_dual_port_ram.v","spike_event_scanner.v","bitmap_to_addr_stream.v"]]
RESULTS = []


def imported(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def hexfile(path, values, digits):
    path.write_text("".join(("%0*x\n" % (digits, int(v))) for v in values), encoding="ascii")


def generate():
    original = imported("case_source", OLD / "ncars_onoff/ncars_onoff_generate.py")
    cases = original.make_cases()
    inputs = np.stack([image for _, image in cases])
    # 只复用输入用例，不复用RTL的事件展开、退休或缓存计算。
    for mode in ["synthetic", "limits", "cancel", "defaults"]:
        if mode == "defaults":
            text = (TOP / "ncars_conv_maxpool_current.sv").read_text(encoding="utf-8")
            kernels = []
            for pol in ["ON", "OFF"]:
                block = re.search(r"P_KERNEL_%s_WEIGHTS_PACKED\s*=\s*\{(.*?)\}" % pol, text, re.S)[1]
                words = [int(x, 16) for x in re.findall(r"16'h([0-9A-Fa-f]{4})", block)]
                kernels.append(np.array([x if x < 32768 else x-65536 for x in words]).reshape(4,3,3))
            weights = torch.from_numpy(np.stack(kernels, axis=1)).long()
        else:
            weights = original.weights_for(mode)[0]
        directory = ROOT / "vectors" / mode
        directory.mkdir(parents=True, exist_ok=True)
        # PyTorch执行正常cross-correlation；权重为[输出通道,ON/OFF,行,列]。
        conv = F.conv2d(torch.from_numpy(inputs).double(), weights.double(), padding=1)
        assert torch.equal(conv, conv.round())
        # 18个16位有符号权重的最坏界仅589824，不会溢出26位累加器。
        assert conv.min() >= -(1 << 25) and conv.max() < (1 << 25)
        pooled = F.max_pool2d(conv, 2, 2).long()
        active = F.conv2d(torch.from_numpy(inputs.any(axis=1, keepdims=True)).double(),
                          torch.ones((1,1,3,3), dtype=torch.double), padding=1) != 0
        for pol, name in enumerate(["on", "off"]):
            hexfile(directory / ("input_%s.mem" % name),
                    [int("".join(str(int(v)) for v in image[pol].flat),2) for _,image in cases],256)
        hexfile(directory / "golden_conv.mem", conv.long().flatten().numpy() & ((1 << 26)-1),7)
        hexfile(directory / "golden.mem", conv.long().flatten().numpy() & ((1 << 26)-1),7)
        hexfile(directory / "golden_pool.mem", pooled.flatten().numpy() & ((1 << 26)-1),7)
        hexfile(directory / "active.mem", active.flatten().numpy(),1)
        packed = ["".join("%04x" % (int(v)&65535) for v in weights[:,pol].flatten()) for pol in range(2)]
        header = "localparam integer CASE_COUNT = %d;\n" % len(cases)
        header += "localparam [575:0] WEIGHTS_ON = 576'h%s;\n" % packed[0]
        header += "localparam [575:0] WEIGHTS_OFF = 576'h%s;\n" % packed[1]
        (directory / "cases.vh").write_text(header, encoding="ascii")
        (directory / "ncars_onoff_vectors.vh").write_text(header, encoding="ascii")
        (directory / "weights_and_cases.json").write_text(json.dumps(dict(
            weights=weights.tolist(), cases=[name for name,_ in cases],
            conv_min=int(conv.min()), conv_max=int(conv.max()),
            expected_writes_per_channel=(pooled != 0).sum((0,2,3)).tolist(),
            expected_reads_per_channel=len(cases)*256,
            golden="torch.nn.functional.conv2d + max_pool2d; float64 exact integer range",
            quantization_performed=False), indent=2), encoding="utf-8")
    pool = imported("pool_reference", OLD / "ncars_stage2/generate_vectors.py")
    pool.ROOT = ROOT
    pool.pool_vectors()
    (ROOT / "source_manifest.json").write_text(json.dumps({str(p):sha(p) for p in RTL},indent=2))


def command(args, log, cwd=ROOT, timeout=600):
    result = subprocess.run([str(x) for x in args], cwd=cwd, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, text=True, errors="replace", timeout=timeout)
    log.write_text(result.stdout, encoding="utf-8")
    if result.returncode or re.search(r"\*\* (Error|Fatal):", result.stdout):
        raise RuntimeError(str(log)+"\n"+result.stdout[-4000:])
    return result.stdout


def simulate(name, tb, directory, params=(), extra=(), modelsim=False, wave=False):
    sources = [tb] + RTL + list(extra)
    stem = name + ("_modelsim" if modelsim else "_iverilog")
    if modelsim:
        work = directory / (stem + "_work")
        command([MS/"vlib.exe", work], directory/(stem+"_library.log"))
        command([MS/"vlog.exe", "-sv", "-work", work, "+incdir+"+str(ROOT),
                 "+incdir+"+str(directory)] + sources, directory/(stem+"_compile.log"))
        generic = ["-g%s=%s" % item for item in params]
        output = command([MS/"vsim.exe", "-c", "-onfinish", "stop", "-wlf", directory/(stem+".wlf"),
                          "-voptargs=+acc", "-lib",work,tb.stem] + generic +
                         ["+DATA_DIR="+directory.as_posix(), "-do",
                          "log -r /*; run -all; quit -f"], directory/(stem+".log"))
    else:
        binary = directory/(stem+".out")
        command([IV/"iverilog.exe","-g2012","-I",ROOT,"-I",directory,"-s",tb.stem]+
                ["-P%s.%s=%s" % (tb.stem,k,v) for k,v in params]+["-o",binary]+sources,
                directory/(stem+"_compile.log"))
        plus = ["+DATA_DIR="+directory.as_posix()]
        if wave: plus += ["+VCD="+(directory/(stem+".vcd")).as_posix()]
        output = command([IV/"vvp.exe","-i",binary]+plus,directory/(stem+".log"))
    passes = re.findall(r"^(?:# )?PASS .*",output,re.M)
    if len(passes)!=1 or "FATAL:" in output:
        raise RuntimeError("Simulation did not pass: "+str(directory/(stem+".log")))
    counts = {k:int(v) for k,v in re.findall(r"(\w+)=(\d+)",passes[0])}
    frames = [{k:int(v) for k,v in re.findall(r"(\w+)=(\d+)",line)}
              for line in re.findall(r"(?:FRAME_PASS|CASE_PASS) (.*)",output)]
    channels = [{k:int(v) for k,v in re.findall(r"(\w+)=(\d+)",line)}
                for line in re.findall(r"CHANNEL (.*)",output)]
    report = dict(name=name, simulator="ModelSim 10.1d" if modelsim else "Icarus Verilog",
                  summary=counts,frames=frames,channels=channels,
                  source_sha256={str(p):sha(p) for p in sources},log=str(directory/(stem+".log")))
    if "chain_frames" in counts:
        assert len(frames)==counts["chain_frames"]
        assert len(re.findall(r"READ_PASS ",output))==counts["chain_frames"]
        expected=json.loads((directory/"weights_and_cases.json").read_text())
        assert [c["writes"] for c in channels]==expected["expected_writes_per_channel"]
        assert all(c["reads"]==expected["expected_reads_per_channel"] for c in channels)
    (directory/(stem+"_result.json")).write_text(json.dumps(report,indent=2),encoding="utf-8")
    RESULTS.append(report)
    print(stem+": "+passes[0],flush=True)


def main():
    torch.set_num_threads(2)
    if "--generate" in sys.argv:
        generate()
        return
    bram_dir=ROOT/"bram";bram_dir.mkdir(exist_ok=True)
    if "--modelsim-regression" in sys.argv:
        for mode in ["synthetic","limits","cancel","defaults"]:
            directory=ROOT/"vectors"/mode
            for profile in [0,1]:
                simulate("equivalence_%d"%profile,ROOT/"conv_modular_equivalence_tb.sv",directory,
                         [("READY_PROFILE",profile)],extra=[REF/"event_driven_conv_pe_onoff_4ch.sv"],modelsim=True)
            simulate("original_regression",OLD/"ncars_onoff/GPT_event_driven_conv_pe_onoff_tb.sv",directory,
                     extra=[REF/"event_driven_conv_pe_onoff.v",REF/"event_driven_conv_pe_onoff_9cycle.v",
                            OLD/"ncars_onoff/ncars_onoff_verification/event_driven_conv_pe_reference32.v"],modelsim=True)
    elif "--modelsim" in sys.argv:
        simulate("bram",ROOT/"current_bram_tb.sv",bram_dir,modelsim=True)
        simulate("pool",ROOT/"sparse_maxpool_current_tb.sv",ROOT/"pool_vectors",modelsim=True)
        for mode in ["synthetic","limits","cancel","defaults"]:
            simulate("fast_free",ROOT/"ncars_stage2_chain_tb.sv",ROOT/"vectors"/mode,
                     [("STALL_OUTPUT",0)],modelsim=True)
            simulate("fast_stall",ROOT/"ncars_stage2_chain_tb.sv",ROOT/"vectors"/mode,
                     [("STALL_OUTPUT",1)],modelsim=True)
    else:
        simulate("bram",ROOT/"current_bram_tb.sv",bram_dir,wave=True)
        simulate("pool",ROOT/"sparse_maxpool_current_tb.sv",ROOT/"pool_vectors",wave=True)
        for mode in ["synthetic","limits","cancel","defaults"]:
            directory=ROOT/"vectors"/mode
            for stalls in [0,1]:
                simulate("fast_"+("stall" if stalls else "free"),ROOT/"ncars_stage2_chain_tb.sv",
                         directory,[("STALL_OUTPUT",stalls)],wave=(mode=="synthetic"))
            for profile in [0,1]:
                simulate("equivalence_%d"%profile,ROOT/"conv_modular_equivalence_tb.sv",directory,
                         [("READY_PROFILE",profile)],extra=[REF/"event_driven_conv_pe_onoff_4ch.sv"])
            simulate("original_regression",OLD/"ncars_onoff/GPT_event_driven_conv_pe_onoff_tb.sv",directory,
                     extra=[REF/"event_driven_conv_pe_onoff.v",REF/"event_driven_conv_pe_onoff_9cycle.v",
                            OLD/"ncars_onoff/ncars_onoff_verification/event_driven_conv_pe_reference32.v"])
    initial=json.loads((ROOT/"source_manifest.json").read_text())
    assert initial=={str(p):sha(p) for p in RTL},"RTL changed during validation"
    filename=("modelsim_regression_results.json" if "--modelsim-regression" in sys.argv else
              "modelsim_results.json" if "--modelsim" in sys.argv else "iverilog_results.json")
    (ROOT/filename).write_text(json.dumps(RESULTS,indent=2),encoding="utf-8")


if __name__=="__main__":main()
