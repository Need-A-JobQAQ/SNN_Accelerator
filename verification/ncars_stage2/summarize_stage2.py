"""核查仿真记录对应的源码哈希并汇总第二阶段结果。"""
import hashlib
import json
import re
from pathlib import Path

ROOT=Path(__file__).resolve().parent
TOP=Path(r"D:\Me\study\Accelerator\B shoucuo\snn_verilog\snn\top")
REFERENCE=TOP/"event_conv_modular/verification/reference"
def resolve_source(name,digest):
    source=TOP/name if (TOP/name).exists() else ROOT/name
    candidates=[source,TOP/Path(name).name]+list(REFERENCE.glob("*"))
    for candidate in candidates:
        if candidate.is_file() and hashlib.sha256(candidate.read_bytes()).hexdigest()==digest:
            return candidate
    raise AssertionError(("Missing historical source",name,digest))
results=[]
for path in sorted(ROOT.glob("**/*_result.json")):
    record=json.loads(path.read_text(encoding="utf-8"))
    archived_sources=[]
    for name,digest in record["source_sha256"].items():
        source=resolve_source(name,digest)
        if REFERENCE in source.parents: archived_sources.append(str(source))
    results.append(dict(test=str(path.relative_to(ROOT)),summary=record["summary"],archived_sources=archived_sources))
original=[]
for path in sorted((ROOT/"original_regression").glob("*/result.json")):
    record=json.loads(path.read_text(encoding="utf-8"))
    assert record["cases"]==99 and record["fast_cycles"]==record["baseline_cycles"]
    original.append(dict(mode=record["mode"],cases=record["cases"],channels=record["channels"],
                         fast_cycles=record["fast_cycles"],serial_cycles=record["serial_cycles"]))
netlist=ROOT/"chain_vectors/synthetic/fast_stall.out"
if not netlist.exists(): netlist=ROOT/"chain_vectors/trained/fast_modular_free.out"
if netlist.exists():
    text=netlist.read_text(errors="replace")
    banks=len(re.findall(r'\.scope module, "u_current_ram"',text))
    scanners=len(re.findall(r'\.scope module, "u_spike_event_scanner"',text))
    topology_source="elaborated_netlist"
else:
    previous=json.loads((ROOT/"stage2_summary.json").read_text(encoding="utf-8"))
    banks=previous["logical_ram_banks"]
    scanners=previous["shared_scanners"]
    topology_source="archived_elaboration"
assert banks==8 and scanners==1
assert len(results)>=11 and len(original)==4
report=dict(date="2026-11-10",logical_ram_banks=banks,shared_scanners=scanners,topology_source=topology_source,
            pool_data_bits=4*16*26,pool_presence_bits=16*4,pool_touched_bits=16,
            current_data_bits=8*256*26,current_valid_bits=2*1024,
            tests=results,original_regression=original,
            vivado_synthesis_performed=False,lif_fc_modified=False)
(ROOT/"stage2_summary.json").write_text(json.dumps(report,indent=2),encoding="utf-8")
print("PASS: %d recorded test runs, 4 original regressions, 8 logical RAM banks, 1 shared scanner" % len(results))
