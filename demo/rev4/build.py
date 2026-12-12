"""Build one board image at a time. Keep full evidence and source digests."""
import argparse, datetime, hashlib, json, re, subprocess
from pathlib import Path

HERE=Path(__file__).resolve().parent
IP=HERE.parents[1]
VIVADO=Path('C:/Xilinx/Vivado/2022.2/bin/vivado.bat')

def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

def sources():
    paths=[*sorted((IP/'rtl').glob('*.v')),*sorted((IP/'rtl/include').glob('*.vh')),
           HERE/'fft_probe.v',HERE/'unit_tone.vh',HERE/'build.tcl',
           IP/'demo/common/demo_bridge.v',IP/'demo/common/board.xdc']
    return {p.relative_to(IP).as_posix():sha(p) for p in paths}

def build(width):
    dst=HERE/'images'/f'w{width}'
    stamp=datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
    job=dst/stamp
    job.mkdir(parents=True)
    src=sources()
    with (job/'console.txt').open('wb') as log:
        code=subprocess.call([str(VIVADO),'-mode','batch','-notrace','-nojournal',
                              '-source',str(HERE/'build.tcl'),'-tclargs',str(width)],
                             cwd=job,stdout=log,stderr=subprocess.STDOUT)
    log=(job/'console.txt').read_text(encoding='utf8',errors='replace')
    if code or f'FFT_OK width={width}' not in log:
        print(log[-2200:],flush=True)
        raise RuntimeError(str(job/'console.txt'))
    wns,whs=map(float,re.search(r'FFT_TIMING width=\d+ WNS=([-\d.]+) WHS=([-\d.]+)',log).groups())
    if min(wns,whs)<0 or sources()!=src: raise RuntimeError('timing or source change')
    bit=job/f'fft_w{width}.bit'
    report=dict(width=width,bit=bit.relative_to(HERE).as_posix(),bit_sha256=sha(bit),
                bridge='46465438',wns=wns,whs=whs,sources=src,
                reports={p.name:sha(p) for p in job.glob('*.rpt')})
    for folder in (job,dst):
        (folder/'latest.json').write_text(json.dumps(report,indent=2))
    print('BUILT',bit,wns,whs,flush=True)

if __name__=='__main__':
    a=argparse.ArgumentParser()
    a.add_argument('width',nargs='+',type=int,choices=(14,24))
    for width in a.parse_args().width: build(width)
