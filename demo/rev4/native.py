"""Original sweep matrix for ModelSim, keeping a log for every simulation."""
from pathlib import Path
import itertools,re,subprocess

HERE=Path(__file__).resolve().parent
IP=HERE.parents[1]

def main():
    out=HERE/'evidence/native'
    tmp=IP/'build/rev4/native'
    for p in out,tmp:p.mkdir(exist_ok=True,parents=True)
    def run(name,args):
        with (out/(name+'.log')).open('w') as f:
            print(subprocess.list2cmdline(list(map(str,args))),file=f,flush=True)
            subprocess.run(args,cwd=tmp,stdout=f,stderr=subprocess.STDOUT,timeout=400,check=True)
        return (out/(name+'.log')).read_text(encoding='utf8',errors='replace')
    if not (tmp/'work').is_dir():run('vlib',['vlib','work'])
    run('rtl',['vlog','+incdir+'+str(IP/'rtl/include'),*sorted((IP/'rtl').glob('*.v'))])
    run('tb',['vlog','-sv','+incdir+'+str(IP/'rtl/include'),IP/'tb/sweep/frame_error_tb.sv',IP/'tb/sweep/sweep_tb.sv'])
    def check(name,top,opts):
        log=run(name,['vsim','-c','-quiet',top,*opts,'-do','run -all; quit -f'])
        match=re.findall(r'^#\s*(PASS .*)$',log,re.M)
        if len(match)!=1 or re.search(r'misaligned|outside valid_out|\*\* (Error|Fatal)|ERROR:',log):
            raise RuntimeError(name)
        return match[0]
    for p in (0,1):
        if 'PASS TLAST accepted-beat diagnostic' not in check(f'tlast{p}','frame_error_tb',[f'-gPL={p}']):
            raise RuntimeError('TLAST')
    cases=list(itertools.product((7,11),range(4),range(3),range(2)))
    for nl in (8,9,10):
        cases.extend((nl,p,0,1) for p in range(4))
        cases.append((nl,2,1,1))
    lines=[]
    for cfg in cases:
        name='_'.join(map(str,cfg))
        opts=[f'-g{k}={v}' for k,v in zip(('NL','PL','ARCH','REO'),cfg)]
        lines.append(check(name,'sweep_tb',opts))
        print(len(lines),lines[-1],flush=True)
    if len(lines)!=63:raise RuntimeError('wrong number of cases')
    (out/'summary.txt').write_text('\n'.join(lines)+'\n')

if __name__=='__main__':main()
