"""Replay simulated register transactions through exactly the board checker."""
from pathlib import Path
import json,subprocess
import host
from make_rom import render

HERE=Path(__file__).resolve().parent
IP=HERE.parents[1]

class Replay:
    def __init__(self,trace):
        self.rows=iter(trace)
    def check(self,ident):
        # The testbench starts at the bridge's register interface.
        if ident!=host.IDENT: raise ValueError('ID')
    def read(self,wr,a,v):
        x,y,z,r=next(self.rows)
        if (x,y,z)!=(wr,a,v):raise ValueError((x,y,z,wr,a,v))
        return r
    def w(self,a,v): self.read(1,a,v)
    def r(self,a): return self.read(0,a,0)

def simulate(w):
    if render()!=(HERE/'unit_tone.vh').read_text():raise RuntimeError('stale ROM')
    tmp=IP/'build/rev4'/f'probe{w}'
    tmp.mkdir(exist_ok=True,parents=True)
    out=HERE/'evidence'/f'probe{w}'
    out.mkdir(exist_ok=True,parents=True)
    with (out/'sim.log').open('w') as f:
        def run(args):
            subprocess.run(args,stdout=f,stderr=subprocess.STDOUT,cwd=tmp,timeout=240,check=True)
        if not (tmp/'work').exists():run(['vlib','work'])
        run(['vlog','+incdir+'+str(IP/'rtl/include'),'+incdir+'+str(HERE),
             *sorted((IP/'rtl').glob('*.v')),IP/'demo/common/demo_bridge.v',HERE/'fft_probe.v',HERE/'probe_tb.sv'])
        run(['vsim','-c','-quiet',f'-gW={w}','probe_tb','-do','run -all; quit -f'])
    if 'PROBE_DONE' not in (out/'sim.log').read_text(): raise RuntimeError('simulation did not finish')
    raw=(tmp/'probe.txt').read_text()
    (out/'probe.txt').write_text(raw)
    rows=[list(map(int,s.split())) for s in raw.splitlines()]
    replay=Replay(rows)
    report=host.run(replay)
    report['source']='simulated register interface, no UART or hardware'
    (out/'result.json').write_text(json.dumps(report,indent=2))
    print(w,'bins',report['matched_bins'],'pass',report['pass'],'latency',report['frames'][0]['latency'],
          'cycles',report['frames'][0]['cycles'],flush=True)
    if not report['pass'] or next(replay.rows,None) is not None: raise RuntimeError('probe mismatch')
    # A real checker must reject a single changed output component.
    rows[8][3] ^= 1
    bad=host.run(Replay(rows))
    if bad['pass'] or bad['matched_bins'] != 1535: raise RuntimeError('mutation escaped')
    (out/'mutation.txt').write_text('Detected one-bit mutation at frame 0, bin 0. 1535/1536 exact matches.\n')

if __name__=='__main__':
    for w in (24,14):simulate(w)
