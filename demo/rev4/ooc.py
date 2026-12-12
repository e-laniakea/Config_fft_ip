"""Run OOC synthesis without opening a board connection."""
from pathlib import Path
import argparse,json,subprocess,re,time
from build import HERE,IP,VIVADO,sha

def ooc(w):
    tmp=IP/'build/rev4'/f'ooc{w}'
    out=HERE/'evidence'/f'ooc{w}'
    for p in (tmp,out):p.mkdir(exist_ok=True,parents=True)
    files=sorted((IP/'rtl').glob('*.v'))+sorted((IP/'rtl/include').glob('*.vh'))+[HERE/'ooc.tcl']
    src={f.relative_to(IP).as_posix():sha(f) for f in files}
    for attempt in range(4):
        with (out/'console.txt').open('wb') as log:
            code=subprocess.call([str(VIVADO),'-mode','batch','-notrace','-nojournal','-source',
                                 str(HERE/'ooc.tcl'),'-tclargs',str(w)],
                                 cwd=tmp,stdout=log,stderr=subprocess.STDOUT)
        text=(out/'console.txt').read_text(encoding='utf8',errors='replace')
        # Retry only an intermittent startup failure on an existing bundled
        # Xilinx Tcl library. Never retry an RTL, licensing or timing failure.
        missing=re.search(r'couldn.t read file "(C:/Xilinx/Vivado/2022.2/scripts/rt/data/[^"]+\.tcl)"',text)
        if not code or not missing or not Path(missing[1]).is_file(): break
        (tmp/f'startup{attempt}.txt').write_text(text,encoding='utf8')
        print('Retry available library',missing[1],flush=True)
        time.sleep(2)
    if code or f'FFT_OOC_OK width={w}' not in (out/'console.txt').read_text(encoding='utf8',errors='replace'):
        raise RuntimeError(str(out))
    if src!={f.relative_to(IP).as_posix():sha(f) for f in files}:raise RuntimeError('source drift')
    for p in ('check.rpt','util.rpt','timing.rpt'):
        (out/p).write_bytes((tmp/p).read_bytes())
    (out/'sources.json').write_text(json.dumps(src,indent=2))
    print('OOC',w,'done',flush=True)

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('width',type=int,nargs='+',choices=(14,24))
    for w in p.parse_args().width:ooc(w)
