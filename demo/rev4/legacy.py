"""Repeat the original 20 UVM cases and verify the DC outputs exactly."""
import itertools, json, os, re, shutil, subprocess
from pathlib import Path
import numpy as np
from regress import HERE, ROOT, sha

def main():
    folder=HERE/'evidence/legacy'
    tmp=ROOT/'build/rev4/legacy'
    folder.mkdir(exist_ok=True,parents=True)
    tmp.mkdir(exist_ok=True,parents=True)
    os.environ['PATH']=r'C:\Qt\Tools\mingw730_64\bin;'+os.environ['PATH']
    def run(cmd,name):
        with (folder/name).open('w') as f:
            print(subprocess.list2cmdline(list(map(str,cmd))),file=f,flush=True)
            subprocess.run(cmd,cwd=tmp,stdout=f,stderr=subprocess.STDOUT,timeout=600,check=True)
        return (folder/name).read_text(encoding='utf8',errors='replace')
    if not (tmp/'work').is_dir():run(['vlib','work'],'vlib.log')
    uvm=Path(shutil.which('vlog')).parents[1]/'verilog_src/uvm-1.2/src'
    files=sorted((ROOT/'rtl').glob('*.v'))
    tb=[ROOT/'tb/uvm'/name for name in ('fft_axis_if.sv','fft_uvm_pkg.sv','uvm_tb_top.sv')]
    run(['vlog','+incdir+'+str(ROOT/'rtl/include'),*files],'rtl.log')
    run(['vlog','-sv','+define+UVM_NO_DPI','+incdir+'+str(uvm),uvm/'uvm_pkg.sv',*tb],'uvm.log')
    tests=[(7,0,a,r,b,14) for a,r,b in itertools.product(range(3),range(2),range(2))]
    tests.extend([(8,1,0,0,0,14),(9,2,1,0,1,14),(10,3,2,0,1,14),
                  (11,3,0,1,0,14),(11,3,1,1,1,14),(11,3,2,0,1,14),
                  (11,3,1,1,0,24),(11,3,2,0,1,24)])
    keys=['N_LOG2','P_LOG2','TW_ARCH','OUT_REORDER','FRAME_BUFFER_EN','W_IN']
    report=dict(sources={f.name:sha(f) for f in files+tb+sorted((ROOT/'rtl/include').glob('*.vh'))},
                rows=[],complete=False)
    for cfg in tests:
        name='_'.join(map(str,cfg))
        opts=[f'-g{k}={v}' for k,v in zip(keys,cfg)]
        test='fft_full_regression_test'
        nf=14
        if cfg[-1]==24:
            test='fft_benchmark_test'
            pairs=[[-8388608,0]] if cfg[2]==1 else [[8388607,-8388608],[-8388608,8388607]]
            nf=len(pairs)
            inp=folder/(name+'.in')
            dump=folder/(name+'.out')
            np.savetxt(inp,np.repeat(pairs,2048,axis=0),fmt='%d')
            opts.extend(['+IN_FILE='+inp.as_posix(),'+OUT_FILE='+dump.as_posix(),f'+N_FRAMES={nf}'])
        log=run(['vsim','-c','-quiet','uvm_tb_top',*opts,'+UVM_TESTNAME='+test,
                 '-do','run -all; quit -f'],name+'.log')
        m=re.search(r'Checked (\d+) frames \| Worst finite SQNR=([\d.]+) dB \| Worst peak error=([\d.]+)',log)
        sev=dict(re.findall(r'UVM_(ERROR|FATAL)\s*:\s*(\d+)',log))
        if not (m and int(m[1])==nf and sev=={'ERROR':'0','FATAL':'0'} and '[PASS] UVM '+test+' PASSED' in log
                and not re.search(r'AXIS_ASSERT|\*\* (Error|Fatal)',log)):
            raise RuntimeError(name)
        if cfg[-1]==24:
            got=np.loadtxt(dump,dtype=np.int64).reshape(nf,2048,2)
            if not np.array_equal(got[:,0,:],np.array(pairs,dtype=np.int64)*2048) or got[:,1:,:].any():
                raise RuntimeError('DC result '+name)
        report['rows'].append(dict(config=dict(zip(keys,cfg)),frames=nf,
                                   min_db=float(m[2]),peak=float(m[3]),test=test))
        print(name,nf,m[2],m[3],flush=True)
        (folder/'summary.json').write_text(json.dumps(report,indent=2))
    report['complete']=True
    (folder/'summary.json').write_text(json.dumps(report,indent=2))

if __name__=='__main__':
    main()
