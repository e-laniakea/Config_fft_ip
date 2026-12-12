"""Build selected specializations. Never open a board or access serial ports."""
import argparse, concurrent.futures, datetime, hashlib, json, re, subprocess
from pathlib import Path
HERE=Path(__file__).resolve().parent
IP=HERE.parents[2]
VIVADO=Path('C:/Xilinx/Vivado/2022.2/bin/vivado.bat')
VARIANTS=json.loads((HERE/'variants.json').read_text())

def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

def sources():
    paths=[*sorted((IP/'rtl').glob('*.v')),*sorted((IP/'rtl/include').glob('*.vh')),
           HERE/'fft_extra_probe.v',HERE/'tone_extra.vh',HERE/'build.tcl',HERE/'variants.json',
           IP/'demo/common/demo_bridge.v',IP/'demo/common/board.xdc']
    return {p.relative_to(IP).as_posix():sha(p) for p in paths}

def build(name):
    variant=VARIANTS[name]
    i=variant['index']
    dst=HERE/'images'/name
    job=dst/datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
    job.mkdir(parents=True)
    src=sources()
    print('START',name,job.name,flush=True)
    with (job/'console.txt').open('wb') as log:
        code=subprocess.call([str(VIVADO),'-mode','batch','-notrace','-nojournal',
                              '-source',str(HERE/'build.tcl'),'-tclargs',str(i)],
                             cwd=job,stdout=log,stderr=subprocess.STDOUT)
    log=(job/'console.txt').read_text(encoding='utf8',errors='replace')
    record=dict(profile=name,index=i,width=variant['config']['W_IN'],bridge='46465439',
                sources=src,reports={p.name:sha(p) for p in job.glob('*.rpt')})
    if code or f'FFT_OK profile={i}' not in log:
        record['errors']=[x for x in log.splitlines() if 'ERROR:' in x or 'CRITICAL WARNING: [DRC' in x]
        (job/'failed.json').write_text(json.dumps(record,indent=2))
        print('FAILED',name,record['errors'][:1],flush=True)
        return False
    wns,whs=map(float,re.search(r'FFT_TIMING profile=\d+ WNS=([-\d.]+) WHS=([-\d.]+)',log).groups())
    if min(wns,whs)<0 or sources()!=src: raise RuntimeError('timing or source change')
    bit=job/'fft_extra.bit'
    record.update(bit=bit.relative_to(HERE.parent).as_posix(),bit_sha256=sha(bit),wns=wns,whs=whs)
    for folder in (job,dst):
        (folder/'latest.json').write_text(json.dumps(record,indent=2))
    print('BUILT',name,wns,whs,flush=True)
    return True

if __name__=='__main__':
    a=argparse.ArgumentParser()
    a.add_argument('profiles',nargs='+',choices=list(VARIANTS))
    a.add_argument('--jobs',type=int,choices=(1,2,3),default=1)
    args=a.parse_args()
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        results=list(pool.map(build,args.profiles))
    if not all(results): raise SystemExit(2)
