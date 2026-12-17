"""从选定checkpoint导出权重；以独立稠密卷积和整数状态方程生成参考。"""
import hashlib
import json
import re
from pathlib import Path
import numpy as np
import torch
import torch.nn.functional as F

ROOT=Path(__file__).resolve().parent
TOP=ROOT.parent
EXP=Path(r"D:\Desktop\python\DSEC\experiments\ncars_single_conv_maxpool4")
CKPT=EXP/"runs/seed2026/checkpoint_epoch80.pth"

def wrap(a):
    return ((np.asarray(a,dtype=np.int64)+(1<<25))% (1<<26))-(1<<25)

def lif(current,membrane,threshold):
    candidate=wrap(membrane+(wrap(current-membrane)>>1))
    spikes=candidate>=threshold
    return np.where(spikes,0,candidate),spikes

def save(path,values,digits,bits):
    path.write_text("".join("%0*x\n"%(digits,int(v)&((1<<bits)-1)) for v in np.asarray(values,dtype=object).flat),encoding="ascii")

def packbits(a):
    return sum(int(v)<<i for i,v in enumerate(np.asarray(a).flat))

def main():
    torch.set_num_threads(2)
    checkpoint=torch.load(CKPT,map_location="cpu",weights_only=False)
    assert checkpoint["epoch"]==80
    cfg=checkpoint["config"]
    assert cfg["seed"]==2026 and cfg["tau"]==2 and cfg["hidden_threshold"]==.25
    assert checkpoint["class_names"]==["car","background"]
    quant=lambda x:torch.round(x.double()*4096).clamp(-32768,32767).long().numpy()
    convw=quant(checkpoint["net"]["layer.0.weight"])
    fcw=quant(checkpoint["net"]["layer.4.weight"])
    assert convw.shape==(4,2,3,3) and fcw.shape==(2,1024)
    source=(TOP/"ncars_conv_maxpool_current.sv").read_text(encoding="utf-8")
    for p,name in enumerate(["ON","OFF"]):
        block=re.search(r"P_KERNEL_%s_WEIGHTS_PACKED\s*=\s*\{(.*?)\}"%name,source,re.S)[1]
        words=np.array([int(v,16) for v in re.findall(r"16'h([0-9A-Fa-f]{4})",block)])
        words=np.where(words>=32768,words-65536,words)
        assert np.array_equal(words,convw[:,p].flatten()),"Frontend weights differ from selected checkpoint"
    # 旧AER地址是1023-神经元索引；只调整ROM导出顺序，不改变事件协议。
    for ch in range(2):
        reversed_weights=fcw[ch,::-1]
        words=[sum((int(reversed_weights[4*i+j])&65535)<<(16*(3-j)) for j in range(4)) for i in range(256)]
        coe=TOP/("ncars_fc_ch%d.coe"%ch)
        coe.write_text("memory_initialization_radix=16;\nmemory_initialization_vector=\n"+
                       ",\n".join("%016x"%word for word in words)+";\n",encoding="ascii")
        decoded=[]
        for token in re.findall(r"[0-9a-fA-F]{16}",coe.read_text().split("memory_initialization_vector=",1)[1]):
            word=int(token,16)
            for j in range(4):
                value=(word>>(16*(3-j)))&65535
                decoded.append(value-65536 if value>=32768 else value)
        assert np.array_equal(decoded,reversed_weights),"FC ROM serialization lost bits"
    np.savez(ROOT/"quantized_weights.npz",conv=convw,fc=fcw)
    rng=np.random.default_rng(20261110)
    names=[];samples=[]
    def add(name,x):names.append(name);samples.append(np.asarray(x,dtype=np.uint8))
    add("zero",np.zeros((10,2,32,32)))
    for p in [0,1]:
        a=np.zeros((10,2,32,32));a[:,p]=1;add("dense_%d"%p,a)
    add("dense_both",np.ones((10,2,32,32)))
    add("random_sparse",rng.random((10,2,32,32))<.04)
    a=np.zeros((10,2,32,32));a[0,:,16,16]=1;add("decay_only_after_t0",a)
    manifest=json.loads((EXP/"split_manifest.json").read_text(encoding="utf-8-sig"))
    with np.load(cfg["npz"],allow_pickle=False) as z:
        for i in manifest["val_indices"][:4]:add("validation_%d"%i,z["X"][i])
    with np.load(EXP/"official_test/ncars_official_test_T10_ONOFF_32x32.npz",allow_pickle=False) as z:
        for i in range(2):add("official_test_%d"%i,z["X"][i])
    x=np.stack(samples);n=len(x)
    conv=F.conv2d(torch.from_numpy(x.reshape(-1,2,32,32)).double(),torch.from_numpy(convw).double(),padding=1)
    pool=F.max_pool2d(conv,2,2).long().numpy().reshape(n,10,1024)
    hmem=np.zeros((n,10,1024),np.int64);hsp=np.zeros_like(hmem);active=np.zeros_like(hmem);updates=np.zeros_like(hmem)
    fc=np.zeros((n,10,2),np.int64);omem=np.zeros_like(fc);osp=np.zeros_like(fc)
    candidates_min=0;candidates_max=0
    for s in range(n):
        v=np.zeros(1024,np.int64);a=np.zeros(1024,bool);outv=np.zeros(2,np.int64)
        for t in range(10):
            update=(pool[s,t]!=0)|a
            nv,sp=lif(pool[s,t],v,1024)
            # 不活跃位置保留旧膜电位；这正是现有近似跳过规则，而非清零。
            sp &= update;v=np.where(update,nv,v)
            a=np.where(update,(~sp)&(np.abs(v)>=128),a)
            hmem[s,t]=v;hsp[s,t]=sp;active[s,t]=a;updates[s,t]=update
            fc[s,t]=wrap(fcw@sp.astype(np.int64))
            outv,outsp=lif(fc[s,t],outv,4096);omem[s,t]=outv;osp[s,t]=outsp
            candidates_min=min(candidates_min,int(v.min()),int(outv.min()))
            candidates_max=max(candidates_max,int(v.max()),int(outv.max()))
    save(ROOT/"on.mem",[int("".join(map(str,a[0].flatten())),2) for a in x.reshape(-1,2,32,32)],256,1024)
    save(ROOT/"off.mem",[int("".join(map(str,a[1].flatten())),2) for a in x.reshape(-1,2,32,32)],256,1024)
    for name,array in [("pool",pool),("hidden_mem",hmem),("fc",fc),("output_mem",omem)]:save(ROOT/(name+".mem"),array,7,26)
    for name,array in [("hidden_spikes",hsp),("active",active),("updates",updates)]:
        save(ROOT/(name+".mem"),[packbits(row) for row in array.reshape(-1,1024)],256,1024)
    save(ROOT/"output_spikes.mem",[packbits(row) for row in osp.reshape(-1,2)],1,2)
    predictions=osp.sum(1).argmax(1)
    # 单独度量保留1/32近似的影响，不把近似藏进“与原模型完全一致”的说法。
    no_skip_spikes=np.zeros_like(hsp);no_skip_out=np.zeros_like(osp)
    no_skip_mem=np.zeros_like(hmem)
    for s in range(n):
        v=np.zeros(1024,np.int64);ov=np.zeros(2,np.int64)
        for t in range(10):
            v,sp=lif(pool[s,t],v,1024)
            ov,outsp=lif(wrap(fcw@sp.astype(np.int64)),ov,4096)
            no_skip_spikes[s,t]=sp;no_skip_out[s,t]=outsp;no_skip_mem[s,t]=v
    skip_effect=dict(hidden_spike_differences=int(np.count_nonzero(hsp!=no_skip_spikes)),
                     hidden_membrane_differences=int(np.count_nonzero(hmem!=no_skip_mem)),
                     output_spike_differences=int(np.count_nonzero(osp!=no_skip_out)),
                     prediction_differences=int(np.count_nonzero(predictions!=no_skip_out.sum(1).argmax(1))),
                     scope="only these 12 samples; fixed-point with/without skip, not full-dataset accuracy")
    save(ROOT/"predictions.mem",predictions,1,1)
    save(ROOT/"class_counts.mem",osp.sum(1),1,4)
    (ROOT/"cases.vh").write_text("localparam NSAMPLES=%d;\n"%n,encoding="ascii")
    # 独立FC用例包括单脉冲、全部脉冲、固定随机脉冲，以及真实隐藏层脉冲。
    fsp=[np.zeros(1024,np.int64),np.ones(1024,np.int64)]
    for i in [0,1,255,256,511,512,767,768,1022,1023]:
        a=np.zeros(1024,np.int64);a[i]=1;fsp.append(a)
    fsp += [(rng.random(1024)<d).astype(np.int64) for d in [.001,.01,.1,.5,.9]]
    fsp += list(hsp.reshape(-1,1024))
    fsp=np.stack(fsp);fcur=wrap(fsp@fcw.T)
    save(ROOT/"fc_inputs.mem",[packbits(row) for row in fsp],256,1024)
    save(ROOT/"fc_golden.mem",fcur,7,26)
    (ROOT/"fc_cases.vh").write_text("localparam FC_CASES=%d;\n"%len(fsp),encoding="ascii")
    unit=np.zeros((2,10,1024),np.int64)
    for ch in range(4):
        base=ch*256
        unit[0,0,base:base+5]=[1024,100,-1024,2048,2046]
        unit[0,1,base:base+5]=[0,300,1024,0,0]
        unit[0,2:5,base+8:base+20]=rng.integers(-8000,8001,(3,12))
    um=np.zeros_like(unit);ua=np.zeros_like(unit);us=np.zeros_like(unit);uu=np.zeros_like(unit)
    for s in range(2):
        v=np.zeros(1024,np.int64);a=np.zeros(1024,bool)
        for t in range(10):
            update=(unit[s,t]!=0)|a;nv,sp=lif(unit[s,t],v,1024);sp &= update
            v=np.where(update,nv,v);a=np.where(update,(~sp)&(np.abs(v)>=128),a)
            um[s,t]=v;ua[s,t]=a;us[s,t]=sp;uu[s,t]=update
    save(ROOT/"lif_currents.mem",unit,7,26);save(ROOT/"lif_mem.mem",um,7,26)
    for name,array in [("lif_active",ua),("lif_spikes",us),("lif_updates",uu)]:
        save(ROOT/(name+".mem"),[packbits(row) for row in array.reshape(-1,1024)],256,1024)
    report=dict(checkpoint=str(CKPT),checkpoint_sha256=hashlib.sha256(CKPT.read_bytes()).hexdigest(),epoch=80,seed=2026,
        samples=names,steps=10,predictions=predictions.tolist(),counts=osp.sum(1).tolist(),fc_shape=list(fcw.shape),
        weight_format="signed16, 12 fractional bits; round-to-even then saturation",
        state_format="signed26, 12 fractional bits; two's complement wrapping ALU; arithmetic shift floors",
        active_rule="update=current_nonzero | active; next_active=!spike && abs(v)>=128; inactive v held",
        fc_rom="2 banks x 256 words x 64 bits; reversed global AER index; lane0 highest16bits",
        thresholds=dict(hidden=1024,output=4096,skip=128),state_min=candidates_min,state_max=candidates_max,
        fc_min=int(fc.min()),fc_max=int(fc.max()),fc_cases=len(fsp),skip_effect=skip_effect,
        fc_weight_min=int(fcw.min()),fc_weight_max=int(fcw.max()),
        saturated_fc_weights=int(torch.count_nonzero((torch.round(checkpoint["net"]["layer.4.weight"].double()*4096)<-32768)|
                                 (torch.round(checkpoint["net"]["layer.4.weight"].double()*4096)>32767))))
    (ROOT/"reference_manifest.json").write_text(json.dumps(report,indent=2),encoding="utf-8")
    print("Generated %d samples x10 steps, %d FC cases"%(n,len(fsp)))

if __name__=="__main__":main()
