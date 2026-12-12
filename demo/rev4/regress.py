"""Run the UVM scoreboard against one RTL tree. No board access."""
from pathlib import Path
import argparse, datetime, hashlib, json, os, re, shutil, subprocess
import numpy as np
from integer_model import compute

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
TONES = (7, 13, 127, 85, 1, 39)
CASES = {
    **{f'n128_w{w}_a2': (7, 0, w, 2, 22, 25, 5) for w in (24, 14)},
    **{f'n2048_w{w}_a{a}': (11, 3, w, a, 22, 25, 5)
       for w in (24, 14) for a in (0, 1, 2)},
    'edge_w8': (7, 0, 8, 0, 22, 25, 5),
    'edge_iter8': (7, 0, 14, 0, 8, 25, 5),
    'edge_tw8': (7, 0, 14, 1, 22, 8, 5),
    'edge_f0': (7, 0, 14, 0, 22, 25, 0),
    'n128_w24_a0': (7, 0, 24, 0, 22, 25, 5),
    'n128_w24_a1': (7, 0, 24, 1, 22, 25, 5),
    'n128_w15_a0': (7, 0, 15, 0, 22, 25, 5),
    'n128_w15_a1': (7, 0, 15, 1, 22, 25, 5),
    'n128_w24_max': (7, 0, 24, 0, 24, 25, 8),
}
KEYS = ('N_LOG2','P_LOG2','W_IN','TW_ARCH','ITER','TW_W','W_FRAC')

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def vectors(n, width):
    phase = (2*np.pi*np.arange(n)[None,:]*np.array(TONES)[:,None])/n
    amp = (1 << (width-1))-1
    tones = np.rint(amp*np.cos(phase)) + 1j*np.rint(amp*np.sin(phase))
    return np.concatenate((tones,tones))

def metrics(got,ref):
    err = np.abs(got-ref)
    sq = float(10*np.log10(np.sum(abs(ref)**2)/np.sum(err**2))) if np.any(err) else 999.
    return dict(peak=float(np.max(err)), worst_bin=int(np.argmax(err)), sqnr_db=sq,
                above4=int(np.sum(err>4)), standard=bool(np.max(err)<=4 and sq>=95))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--rtl', type=Path, default=ROOT/'rtl')
    ap.add_argument('--tag', default='revised')
    ap.add_argument('--baseline',action='store_true', help='expect numerical failures on the wide-word negative control')
    ap.add_argument('--strict-edges',action='store_true', help='also run the four reduced precision cases under the original strict test as negative controls')
    ap.add_argument('--cases',nargs='+',choices=list(CASES),default=list(CASES))
    a=ap.parse_args()
    if a.strict_edges:
        if a.baseline or a.tag in ('baseline','revised'): ap.error('use a separate --tag for strict edge controls')
        a.cases=[k for k in CASES if k.startswith('edge_')]
    rtl=a.rtl.resolve()
    out=HERE/'evidence'/a.tag
    temp=ROOT/'build'/'rev4'/a.tag
    out.mkdir(parents=True,exist_ok=True)
    temp.mkdir(parents=True,exist_ok=True)
    os.environ['PATH']=r'C:\Qt\Tools\mingw730_64\bin;'+os.environ['PATH']
    uvm=Path(shutil.which('vlog')).parents[1]/'verilog_src/uvm-1.2/src'
    files=sorted(rtl.glob('*.v'))
    tb=[ROOT/'tb/uvm'/name for name in ('fft_axis_if.sv','fft_uvm_pkg.sv','uvm_tb_top.sv')]
    def run(cmd,log):
        with (out/log).open('w',encoding='utf8') as f:
            print(subprocess.list2cmdline(list(map(str,cmd))),file=f,flush=True)
            p=subprocess.run(cmd,cwd=temp,stdout=f,stderr=subprocess.STDOUT,timeout=600)
        if p.returncode: raise RuntimeError(str(out/log))
        return (out/log).read_text(encoding='utf8',errors='replace')
    src={p.name:sha(p) for p in files+tb+sorted((rtl/'include').glob('*.vh'))}
    if not (temp/'work').is_dir():run(['vlib','work'],'vlib.log')
    run(['vlog','+incdir+'+str(rtl/'include'),*files],'rtl.log')
    run(['vlog','-sv','+define+UVM_NO_DPI','+incdir+'+str(uvm),uvm/'uvm_pkg.sv',*tb],'uvm.log')
    report=dict(start=datetime.datetime.now().isoformat(),sources=src,cases={},complete=False)
    for key in a.cases:
        cfg=CASES[key]
        n=1<<cfg[0]
        data=vectors(n,cfg[2])
        inp=out/(key+'.in')
        dump=out/(key+'.out')
        np.savetxt(inp,np.column_stack((data.real.ravel(),data.imag.ravel())),fmt='%d')
        edge=key.startswith('edge_')
        test='fft_resolution_test' if edge and not a.strict_edges else 'fft_benchmark_test'
        args=[f'-g{k}={v}' for k,v in zip(KEYS,cfg)]
        log=run(['vsim','-c','-quiet','uvm_tb_top',*args,'+UVM_TESTNAME='+test,
                 '+IN_FILE='+inp.as_posix(),'+OUT_FILE='+dump.as_posix(),
                 f'+N_FRAMES={len(data)}',f'+IFFT_AT={len(TONES)}',
                 '-do','run -all; quit -f'],key+'.log')
        got=np.loadtxt(dump,dtype=np.int64).reshape(len(data),n,2)
        results=[]
        for i,(x,y) in enumerate(zip(data,got)):
            inv=i>=len(TONES)
            ref=np.fft.ifft(x)*n if inv else np.fft.fft(x)
            z=y[:,0]+1j*y[:,1]
            results.append(dict(frame=i,ifft=inv,tone=TONES[i%len(TONES)],**metrics(z,ref)))
        severity=re.findall(r'UVM_(ERROR|FATAL)\s*:\s*(\d+)',log)
        standard=all(x['standard'] for x in results)
        expected_fail=(a.baseline and cfg[2]==24) or a.strict_edges
        clean='[PASS] UVM '+test+' PASSED' in log and dict(severity)=={'ERROR':'0','FATAL':'0'}
        errors=[s for s in log.splitlines() if 'UVM_ERROR ' in s and not re.search(r'UVM_ERROR\s*:',s)]
        negative=bool(errors) and all('[SB]' in s and ('peak error' in s or
                                     (a.strict_edges and 'SQNR' in s)) for s in errors)
        valid=bool(('Checked 12 frames' in log) and not re.search(r'AXIS_ASSERT|\*\* (Error|Fatal)', log)
                   and ((negative and not standard and dict(severity).get('FATAL')=='0') if expected_fail
                        else (clean and (standard or edge))))
        if n==128:
            exact=np.array([compute(x,i>=len(TONES),cfg,not a.baseline) for i,x in enumerate(data)])
            if not np.array_equal(got,exact): raise RuntimeError('integer mismatch '+key)
        row=dict(config=dict(zip(KEYS,cfg)),input_sha256=sha(inp),output_sha256=sha(dump),
                 uvm_clean=clean,strict=standard,negative_control=expected_fail,
                 test=test,accepted=valid,frames=results)
        report['cases'][key]=row
        (out/'summary.json').write_text(json.dumps(report,indent=2))
        print(key, 'clean',clean,'peak',round(max(x['peak'] for x in results),4),
              'min_dB',round(min(x['sqnr_db'] for x in results),4),'check',valid,flush=True)
    report['complete']=True
    (out/'summary.json').write_text(json.dumps(report,indent=2))
    if not all(row['accepted'] for row in report['cases'].values()): raise SystemExit(2)

if __name__=='__main__':
    main()
