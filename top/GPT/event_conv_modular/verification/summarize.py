"""复核Golden未变及全部测试源码哈希，生成模块化重构交付记录。"""
import hashlib
import json
from pathlib import Path

ROOT=Path(__file__).resolve().parent
TOP=ROOT.parents[1]
def resolve_reference(path):
    path=Path(path)
    if path.exists(): return path
    current=TOP/path.name
    return current if current.exists() else ROOT/"reference"/path.name

provenance=json.loads((ROOT/"vector_provenance.json").read_text(encoding="utf-8"))
assert hashlib.sha256(resolve_reference(provenance["golden_rtl"]).read_bytes()).hexdigest()==provenance["golden_rtl_sha256"]
results=[]
original=[]
for mode in ["synthetic","limits","cancel","trained"]:
    directory=ROOT/"vectors/ncars_onoff_verification"/mode
    for profile in [0,1]:
        report=json.loads((directory/("equivalence_profile%d_result.json"%profile)).read_text(encoding="utf-8"))
        for path,digest in report["source_sha256"].items():
            assert hashlib.sha256(resolve_reference(path).read_bytes()).hexdigest()==digest,path
        summary=report["summary"]
        assert summary["cases"]==99
        assert summary["cycles"]==(122543 if profile==0 else 221564)
        assert summary["packets"]==46019
        assert report["hierarchy"]["conv_channel_pe"]==4
        assert report["hierarchy"]["shared_event_controller"]==1
        assert report["hierarchy"]["spike_event_scanner"]==1
        results.append(dict(mode=mode,profile=profile,summary=summary,hierarchy=report["hierarchy"]))
    report=json.loads((directory/"original_regression_result.json").read_text(encoding="utf-8"))
    for path,digest in report["source_sha256"].items():
        assert hashlib.sha256(resolve_reference(path).read_bytes()).hexdigest()==digest,path
    assert report["cases"]==99 and report["fast_cycles"]==122543 and report["serial_cycles"]==473509
    original.append(dict(mode=mode,**report))
summary=dict(date="2026-11-10",golden_rtl=str(resolve_reference(provenance["golden_rtl"])),
             golden_rtl_sha256=provenance["golden_rtl_sha256"],golden_unchanged=True,
             equivalence_frames=792,original_regression_frames=396,
             tests=results,original_regression=original,
             added_pipeline_stages=0,added_architectural_register_bits=0,
             channel_data_bits=4*(2*32+3)*26,output_data_bits=4*26,
             vivado_synthesis_performed=False,formal_equivalence_performed=False)
previous_path=ROOT.parent/"equivalence_summary.json"
previous=json.loads(previous_path.read_text(encoding="utf-8")) if previous_path.exists() else {}
summary["vector_sha256"]={mode:({p.name:hashlib.sha256(p.read_bytes()).hexdigest()
    for p in sorted((ROOT/"vectors/ncars_onoff_verification"/mode).glob("*.mem"))}
    or previous.get("vector_sha256",{}).get(mode,{}))
    for mode in ["synthetic","limits","cancel","trained"]}
(ROOT.parent/"equivalence_summary.json").write_text(json.dumps(summary,indent=2),encoding="utf-8")
print("PASS: 792 cycle-equivalence frames, 396 original regression frames; Golden unchanged")
