"""Check every extra specialization, including those that may exceed 35T resources."""
import json,subprocess
from pathlib import Path
import host
from host import HERE,IP,VARIANTS

class Link:
    def __init__(self,rows):
        self.rows=iter(rows)
    def check(self,ident):
        if ident!=host.IDENT:raise ValueError('wrong ID')
    def access(self,wr,a,v):
        wr0,a0,v0,r=next(self.rows)
        if (wr,a,v)!=(wr0,a0,v0):raise RuntimeError('replay out of step')
        return r
    def w(self,a,v):self.access(1,a,v)
    def r(self,a):return self.access(0,a,0)

def main():
    tmp=IP/'build/rev4/extra_sim'
    out=HERE/'evidence'
    tmp.mkdir(parents=True,exist_ok=True)
    out.mkdir(parents=True,exist_ok=True)
    code=(HERE.parent/'probe_tb.sv').read_text()
    code=code.replace('integer W=24','integer PROFILE=1')
    code=code.replace('fft_probe #(.W(W))','fft_extra_probe #(.PROFILE(PROFILE))')
    code=code.replace('access(0,4,0);','access(0,4,0); access(0,28,0);')
    code=code.replace('repeat(900)','repeat(1200)')
    (tmp/'probe_tb.sv').write_text(code)
    def run(log,args):
        with (out/log).open('w') as f:
            subprocess.run(args,cwd=tmp,stdout=f,stderr=subprocess.STDOUT,timeout=240,check=True)
    if not (tmp/'work').is_dir():run('vlib.log',['vlib','work'])
    run('compile.log',['vlog','+incdir+'+str(IP/'rtl/include'),'+incdir+'+str(HERE),
        *sorted((IP/'rtl').glob('*.v')),IP/'demo/common/demo_bridge.v',HERE/'fft_extra_probe.v','probe_tb.sv'])
    for name,variant in VARIANTS.items():
        log=name+'.log'
        run(log,['vsim','-c','-quiet','probe_tb','-gPROFILE='+str(variant['index']),'-do','run -all; quit -f'])
        if 'PROBE_DONE' not in (out/log).read_text():raise RuntimeError(log)
        raw=(tmp/'probe.txt').read_text()
        (out/(name+'.txt')).write_text(raw)
        rows=[list(map(int,line.split())) for line in raw.splitlines()]
        io=Link(rows)
        result=host.run(io)
        result['source']='RTL simulation of register transactions'
        (out/(name+'.json')).write_text(json.dumps(result))
        print(name,result['matched_bins'],'strict',result['strict'],'check',result['pass'],flush=True)
        if not result['pass'] or next(io.rows,None) is not None: raise RuntimeError('checker failed')
        rows[9][3]^=1
        bad=host.run(Link(rows))
        if bad['pass'] or bad['matched_bins']!=1535:raise RuntimeError('mutation undetected')

if __name__=='__main__':main()
