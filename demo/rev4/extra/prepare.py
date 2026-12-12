"""Specialize the frozen rev4 bridge without changing the two original images."""
from pathlib import Path
import json,math,sys
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parent))
from regress import CASES, KEYS

NAMES=['n128_w24_a1','n128_w24_a0','n128_w15_a1','n128_w15_a0','n128_w24_max',
       'edge_w8','edge_iter8','edge_tw8','edge_f0']

def make():
    variants={}
    for i,name in enumerate(NAMES,1):
        cfg=dict(zip(KEYS,CASES[name]))
        lat=646 if cfg['TW_ARCH'] else 646+12*(cfg['ITER']-5)
        variants[name]=dict(index=i,config=cfg,latency=lat)
    (HERE/'variants.json').write_text(json.dumps(variants,indent=2))
    def values(k):
        return ' '.join(f"PROFILE=={v['index']} ? {v['config'][k]} :" for v in variants.values())+' 0'
    src=(HERE.parent/'fft_probe.v').read_text()
    src=src.replace('fft_probe','fft_extra_probe')
    src=src.replace('#(parameter integer W=24)','#(parameter integer PROFILE=1)')
    src=src.replace('    ' + chr(96)+'include "unit_tone.vh"',f'''    localparam integer W={values('W_IN')};
    localparam integer A={values('TW_ARCH')};
    localparam integer IT={values('ITER')};
    localparam integer TW={values('TW_W')};
    localparam integer FRAC={values('W_FRAC')};
    {chr(96)}include "tone_extra.vh"''')
    src=src.replace('.TW_ARCH(2)', '.TW_ARCH(A),.ITER(IT),.TW_W(TW),.W_FRAC(FRAC)')
    src=src.replace('24: rdata<=command;', '24: rdata<=command;\n                    28: rdata<=PROFILE;')
    src=src.replace('46465438','46465439').replace('#(.W(W)) probe','#(.PROFILE(PROFILE)) probe')
    src=src.replace('rst_n,W==24,error','rst_n,PROFILE[0],error')
    (HERE/'fft_extra_probe.v').write_text(src)
    lines=['function [2*W-1:0] unit_tone;', '    input [6:0] idx;', '    begin', '        case (idx)']
    for k in range(128):
        a=2*math.pi*k/128
        def packed(w):
            amp=2**(w-1)-1
            return ((round(amp*math.sin(a))%2**w)<<w) | (round(amp*math.cos(a))%2**w)
        row=' '.join(f"W=={w} ? {2*w}'h{packed(w):x} :" for w in (24,15,14,8))
        lines.append(f"            7'd{k}: unit_tone = {row} 0;")
    lines.extend(['            default: unit_tone = 0;', '        endcase', '    end','endfunction',''])
    (HERE/'tone_extra.vh').write_text('\n'.join(lines))

if __name__=='__main__': make()
