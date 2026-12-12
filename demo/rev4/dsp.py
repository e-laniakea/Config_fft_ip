"""Keep legacy DSP results separate. Stress all 40-bit coefficient ROM sizes."""
from pathlib import Path
from tempfile import TemporaryDirectory
import sys
HERE=Path(__file__).resolve().parent
sys.path.insert(0,str(HERE.parents[1]/'scripts'))
import run_dsp_equiv as dsp

if __name__=='__main__':
    dsp.REPORT=HERE/'evidence/dsp_legacy.txt'
    dsp.main()
    count=0
    lines=['W NB TWW cycles checked_outputs held_valid_cycles reset_cycles']
    with TemporaryDirectory(prefix='fft40-') as work:
        for nb in range(2,12):
            cfg=(43,nb,40)
            stats=dsp.simulate(Path(work),cfg)
            count+=stats[1]
            lines.append(' '.join(map(str,(*cfg,*stats))))
    lines.append(f'PASS 10 configurations, {count} enabled outputs')
    (HERE/'evidence/dsp_wide.txt').write_text('\n'.join(lines)+'\n')
    print(lines[-1])
