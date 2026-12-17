"""生成独立稀疏池化及卷积-池化-缓存链路的PyTorch黄金向量。"""
import importlib.util
import json
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parent
PROJECT = Path(r"D:\Me\study\Accelerator\B shoucuo\snn_verilog\snn")


def write_hex(path, values, digits):
    path.write_text("\n".join(("%0*x" % (digits, int(v))) for v in values) + "\n", encoding="ascii")


def packed_lanes(values):
    result = 0
    for value in values:
        result = (result << 26) | (int(value) & ((1 << 26) - 1))
    return result


def pool_vectors():
    cases = []
    def add(name, image=None, present=None):
        image = np.zeros((4,32,32), dtype=np.int64) if image is None else image
        present = np.any(image != 0, axis=0) if present is None else present
        assert not np.any(image[:,~present])
        cases.append((name,image,present))
    add("empty")
    image = np.zeros((4,32,32), dtype=np.int64)
    for ch in range(4):
        image[ch,:2,:2] = np.array([[-3,-5],[-2,-7]]) - ch*11
    add("four_negative_positions",image)
    image = image.copy(); image[:,1,0] = 0
    add("missing_position_is_zero",image)
    present = np.zeros((32,32),bool); present[:2,:2] = 1
    add("explicit_zero_position",image,present)
    image = np.zeros((4,32,32), dtype=np.int64)
    image[:,0,0] = [8,-3,0,17]; image[:,0,31] = [5,-8,9,-2]
    image[:,1,7] = [3,-9,0,4]; image[:,2,20] = [7,-4,6,0]
    add("same_row_jumps_and_skip_one_row",image)
    image = np.zeros_like(image)
    image[:,0,4] = [2,-5,9,-1]; image[:,17,29] = [6,-7,0,5]
    image[:,31,31] = [1,-8,3,0]
    add("multirow_jump_and_tail",image)
    image = np.zeros_like(image)
    image[0,:2,:2] = [[-3,-5],[-2,-7]]
    image[1,:2,:2] = [[11,2],[7,5]]
    image[3,:2,:2] = [[-1,-8],[0,-2]]
    add("distinct_channels",image,present)
    image = np.zeros_like(image)
    for ch in range(4): image[ch,:2,:2] = [[-(1<<25),-7],[-3,(1<<25)-1-ch]]
    add("26bit_limits",image)
    rng = np.random.default_rng(20261110)
    for index in range(32):
        mask = rng.random((32,32)) < [0.0,0.005,0.03,0.15,0.6,1.0,0.3,0.9][index%8]
        image = rng.integers(-50000,50001,(4,32,32),dtype=np.int64)
        image[:,~mask] = 0
        add("random_%02d"%index,image,mask)
    images = torch.from_numpy(np.stack([x[1] for x in cases])).double()
    golden = F.max_pool2d(images,2,2).long()
    directory = ROOT/"pool_vectors"; directory.mkdir(parents=True,exist_ok=True)
    addrs=[]; words=[]; counts=[]
    for _,image,present in cases:
        addresses=np.flatnonzero(present.reshape(-1)).tolist()
        counts.append(len(addresses)); addrs.extend(addresses+[0]*(1024-len(addresses)))
        flat=image.reshape(4,1024)
        words.extend([packed_lanes(flat[:,addr]) for addr in addresses]+[0]*(1024-len(addresses)))
    write_hex(directory/"count.mem",counts,3)
    write_hex(directory/"addr.mem",addrs,3)
    write_hex(directory/"data.mem",words,26)
    write_hex(directory/"golden_pool.mem",(golden.flatten().numpy() & ((1<<26)-1)),7)
    (directory/"cases.vh").write_text("localparam integer CASE_COUNT = %d;\n"%len(cases),encoding="ascii")
    (directory/"cases.json").write_text(json.dumps([x[0] for x in cases],indent=2),encoding="utf-8")
    print("pool cases=%d"%len(cases),flush=True)


def chain_vectors():
    path=PROJECT/"verification/ncars_onoff/ncars_onoff_generate.py"
    spec=importlib.util.spec_from_file_location("previous_vectors",path)
    previous=importlib.util.module_from_spec(spec); spec.loader.exec_module(previous)
    cases=previous.make_cases()
    inputs=torch.from_numpy(np.stack([image for _,image in cases])).double()
    for mode in ["synthetic","limits","cancel","trained"]:
        weights,source=previous.weights_for(mode)
        conv=F.conv2d(inputs,weights.double(),padding=1).long()
        pooled=F.max_pool2d(conv.double(),2,2).long()
        directory=ROOT/"chain_vectors"/mode; directory.mkdir(parents=True,exist_ok=True)
        for polarity,name in [(0,"on"),(1,"off")]:
            values=[int("".join(str(int(v)) for v in image[polarity].flat),2) for _,image in cases]
            write_hex(directory/("input_"+name+".mem"),values,256)
        write_hex(directory/"golden_conv.mem",conv.flatten().numpy() & ((1<<26)-1),7)
        write_hex(directory/"golden_pool.mem",pooled.flatten().numpy() & ((1<<26)-1),7)
        packed=["".join("%04x"%(int(v)&0xffff) for v in weights[:,pol].flatten().tolist()) for pol in range(2)]
        header="localparam integer CASE_COUNT = %d;\n"%len(cases)
        header+="localparam [575:0] WEIGHTS_ON = 576'h%s;\n"%packed[0]
        header+="localparam [575:0] WEIGHTS_OFF = 576'h%s;\n"%packed[1]
        (directory/"cases.vh").write_text(header,encoding="ascii")
        (directory/"cases.json").write_text(json.dumps(dict(source=source,cases=[x[0] for x in cases]),indent=2),encoding="utf-8")
        print("chain %s cases=%d"%(mode,len(cases)),flush=True)


if __name__=="__main__":
    torch.set_num_threads(2)
    pool_vectors()
    chain_vectors()
