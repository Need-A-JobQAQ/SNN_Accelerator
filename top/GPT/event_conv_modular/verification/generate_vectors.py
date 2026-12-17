"""复用原双极性回归的输入与黄金模型，但所有新产物写入独立目录。"""
import hashlib
import importlib.util
import json
import sys
from pathlib import Path

sys.dont_write_bytecode=True

ROOT=Path(__file__).resolve().parent
TOP=ROOT.parents[1]
SOURCE=TOP.parent/"verification/ncars_onoff/ncars_onoff_generate.py"
spec=importlib.util.spec_from_file_location("original_onoff_vectors",SOURCE)
original=importlib.util.module_from_spec(spec)
spec.loader.exec_module(original)
original.ROOT=ROOT/"vectors"
for mode in ["synthetic","limits","cancel","trained"]:
    sys.argv=[str(SOURCE),"--mode",mode]
    original.main()
golden=ROOT/"reference/event_driven_conv_pe_onoff_4ch.sv"
manifest={"source":str(SOURCE),"source_sha256":hashlib.sha256(SOURCE.read_bytes()).hexdigest(),
          "golden_rtl":str(golden),
          "golden_rtl_sha256":hashlib.sha256(golden.read_bytes()).hexdigest()}
(ROOT/"vector_provenance.json").write_text(json.dumps(manifest,indent=2),encoding="utf-8")
