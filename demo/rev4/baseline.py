"""Preserve the prior RTL separately from the updated testbench."""
from pathlib import Path
from zipfile import ZipFile,ZIP_DEFLATED
import hashlib, json, argparse, subprocess, sys

HERE=Path(__file__).resolve().parent
ROOT=HERE.parents[1]
SOURCE=HERE/'evidence/baseline'
ARCHIVE=SOURCE/'original_rtl.zip'

def original(source=None):
    src=json.loads((SOURCE/'summary.json').read_text())['sources']
    paths={('include/'+k if k.endswith('.vh') else k):v for k,v in src.items() if k.endswith(('.v','.vh'))}
    if source:
        with ZipFile(ARCHIVE,'x',ZIP_DEFLATED) as z:
            for path,digest in paths.items():
                body=(source/path).read_bytes()
                if hashlib.sha256(body).hexdigest()!=digest:raise ValueError(path)
                z.writestr(path,body)
    dst=ROOT/'build/rev4/original_rtl'
    with ZipFile(ARCHIVE) as z:
        if set(z.namelist())!=set(paths):raise ValueError('Unexpected RTL archive contents')
        for path,digest in paths.items():
            p=(dst/path).resolve()
            if not p.is_relative_to(dst):raise ValueError(path)
            body=z.read(path)
            if hashlib.sha256(body).hexdigest()!=digest:raise ValueError(path)
            p.parent.mkdir(exist_ok=True,parents=True)
            p.write_bytes(body)
    return dst

if __name__=='__main__':
    ap=argparse.ArgumentParser()
    ap.add_argument('--capture',type=Path)
    ap.add_argument('--rerun',action='store_true')
    args=ap.parse_args()
    rtl=original(args.capture)
    print('Verified baseline RTL',rtl)
    if args.rerun:
        subprocess.run([sys.executable,'-B',str(HERE/'regress.py'),'--baseline',
                        '--rtl',str(rtl),'--tag','baseline_repeat'],check=True)
