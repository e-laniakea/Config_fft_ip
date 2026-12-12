"""Use a checked Link from the caller. This module never opens a device."""
import hashlib
import json
from pathlib import Path
import numpy as np

HERE = Path(__file__).resolve().parent
IDENT = 0x46465438
TONES = (7, 13, 127, 85, 1, 39)

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def signed32(word):
    return word - (1 << 32) if word & (1 << 31) else word

def run(io):
    io.check(IDENT)
    width = io.r(4)
    if width not in (14,24):
        raise ValueError(f'unexpected FFT width {width}')
    folder=HERE/'evidence/revised'
    key=f'n128_w{width}_a2'
    summary=json.loads((folder/'summary.json').read_text())
    case=summary['cases'][key]
    if not (summary['complete'] and case['accepted'] and case['strict'] and case['uvm_clean']):
        raise ValueError('UVM evidence missing or failed')
    for p in [*(HERE.parents[1]/'rtl').glob('*.v'),*(HERE.parents[1]/'rtl/include').glob('*.vh'),
              *(HERE.parents[1]/'tb/uvm').glob('*.sv')]:
        if sha(p)!=summary['sources'][p.name]: raise ValueError(f'stale UVM evidence for {p}')
    inp=folder/(key+'.in')
    out=folder/(key+'.out')
    if sha(inp)!=case['input_sha256'] or sha(out)!=case['output_sha256']:
        raise ValueError('reference vectors changed')
    data=np.loadtxt(inp,dtype=np.int64).reshape(12,128,2)
    expected=np.loadtxt(out,dtype=np.int64).reshape(12,128,2)
    report={'pass':False,'width':width,'bridge':'46465438','config':case['config'],
            'input_sha256':sha(inp),'uvm_output_sha256':sha(out),'frames':[]}
    for frame,tone in enumerate(TONES*2):
        inv=frame>=len(TONES)
        command=(int(inv)<<8)|tone
        io.w(0,command)
        for _ in range(16):
            status=io.r(0)
            if status&1==0: break
        if status&3!=2: raise RuntimeError(f'FFT timeout frame {frame} status {status:x}')
        values=[io.r(a) for a in (8,12,16,20,24)]
        # Each command resets the datapath, so every frame has the same
        # first-input to first-output latency as the first UVM frame.
        protocol=(status==2 and values==[128,128,646,790,command])
        actual=[[signed32(io.r(0x1000+8*k)),signed32(io.r(0x1004+8*k))] for k in range(128)]
        delta=np.array(actual,dtype=np.int64)-expected[frame]
        wrong=np.where(np.any(delta!=0,axis=1))[0].tolist()
        x=data[frame,:,0]+1j*data[frame,:,1]
        ref=np.fft.ifft(x)*128 if inv else np.fft.fft(x)
        z=np.array(actual,dtype=np.int64)
        error=np.abs(z[:,0]+1j*z[:,1]-ref)
        peak=float(error.max())
        sqnr=float(10*np.log10(np.sum(abs(ref)**2)/np.sum(error**2))) if np.any(error) else 999.
        checked=protocol and not wrong and peak<=4 and sqnr>=95
        row={'frame':frame,'tone':tone,'ifft':inv,'pass':checked,'protocol':protocol,
             'status':status,'issued':values[0],'received':values[1],'latency':values[2],
             'cycles':values[3],'command':values[4],'mismatch_bins':wrong,
             'peak_lsb':peak,'sqnr_db':sqnr,'bins':actual}
        report['frames'].append(row)
    io.check(IDENT)
    report['pass']=all(f['pass'] for f in report['frames'])
    report['compared_bins']=len(report['frames'])*128
    report['matched_bins']=report['compared_bins']-sum(len(f['mismatch_bins']) for f in report['frames'])
    return report
