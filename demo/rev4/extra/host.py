"""Read back signed I/Q and separate bit accuracy from the strict DFT limits."""
from pathlib import Path
import hashlib,json
import numpy as np

HERE=Path(__file__).resolve().parent
IP=HERE.parents[2]
IDENT=0x46465439
TONES=(7,13,127,85,1,39)
VARIANTS=json.loads((HERE/'variants.json').read_text())

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def signed32(v):
    return v-(1<<32) if v & (1<<31) else v

def run(io,key=None):
    io.check(IDENT)
    width=io.r(4)
    index=io.r(28)
    name,variant=next((k,v) for k,v in VARIANTS.items() if v['index']==index)
    if key is not None and name!=key:raise ValueError(f'expected {key} but hardware reports {name}')
    if width!=variant['config']['W_IN']:raise RuntimeError('word length does not match profile')
    edge=name.startswith('edge_')
    folder=HERE.parent/'evidence/revised'
    summary=json.loads((folder/'summary.json').read_text())
    case=summary['cases'][name]
    if not (summary['complete'] and case['uvm_clean'] and case['accepted'] and
            case['strict']!=edge and case['config']==variant['config']):
        raise RuntimeError('UVM evidence unavailable')
    if edge:
        ctrl=json.loads((folder.parent/'strict_edges/summary.json').read_text())
        strict_case=ctrl['cases'][name]
        if (not ctrl['complete'] or not strict_case['accepted'] or strict_case['strict']
            or strict_case['output_sha256']!=case['output_sha256']):
            raise RuntimeError('strict characterization missing')
    for p in [*(IP/'rtl').glob('*.v'),*(IP/'rtl/include').glob('*.vh'),*(IP/'tb/uvm').glob('*.sv')]:
        if sha(p)!=summary['sources'][p.name]: raise ValueError(f'stale UVM evidence for {p}')
    inp=folder/(name+'.in')
    dump=folder/(name+'.out')
    if sha(inp)!=case['input_sha256'] or sha(dump)!=case['output_sha256']:
        raise RuntimeError('reference file changed')
    data=np.loadtxt(inp,dtype=np.int64).reshape(12,128,2)
    expected=np.loadtxt(dump,dtype=np.int64).reshape(12,128,2)
    latency=variant['latency']
    result={'pass':False,'profile':name,'index':index,'bridge':'46465439','width':width,
            'config':variant['config'],'input_sha256':sha(inp),'uvm_output_sha256':sha(dump),
            'characterization':edge,'frames':[]}
    for i,tone in enumerate(TONES*2):
        inv=i>=6
        cmd=(int(inv)<<8)|tone
        io.w(0,cmd)
        for _ in range(16):
            status=io.r(0)
            if not status&1:break
        if status&3!=2:raise RuntimeError(f'FFT timeout {name} {i} {status:x}')
        sent,received,lat,cycles,echo=[io.r(a) for a in (8,12,16,20,24)]
        protocol=status==2 and sent==128 and received==128 and lat==latency and cycles==latency+144 and echo==cmd
        actual=[[signed32(io.r(4096+8*k)),signed32(io.r(4100+8*k))] for k in range(128)]
        rows=np.array(actual,dtype=np.int64)
        wrong=np.where(np.any(rows!=expected[i],axis=1))[0].tolist()
        x=data[i,:,0]+1j*data[i,:,1]
        ref=np.fft.ifft(x)*128 if inv else np.fft.fft(x)
        err=abs(rows[:,0]+1j*rows[:,1]-ref)
        peak=float(max(err))
        sqnr=float(10*np.log10(np.sum(abs(ref)**2)/np.sum(err**2))) if np.any(err) else 999.
        strict=peak<=4. and sqnr>=95.
        match=protocol and not wrong and strict==case['frames'][i]['standard']
        result['frames'].append(dict(frame=i,tone=tone,ifft=inv,strict=strict,protocol=protocol,
            status=status,issued=sent,received=received,latency=lat,cycles=cycles,command=echo,
            mismatch_bins=wrong,peak_lsb=peak,sqnr_db=sqnr,bins=actual,**{'pass':match}))
    io.check(IDENT)
    result['strict']=all(row['strict'] for row in result['frames'])
    result['pass']=all(row['pass'] for row in result['frames']) and result['strict']!=edge
    result['compared_bins']=1536
    result['matched_bins']=1536-sum(len(row['mismatch_bins']) for row in result['frames'])
    return result
