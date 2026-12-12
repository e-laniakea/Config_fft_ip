"""Verify available images and summarize resource limits; no hardware access."""
import csv,json,re
from pathlib import Path
from build import HERE, IP, VARIANTS, sha, sources

def util(job):
    for f in ('utilization.rpt','optimized.rpt','synth.rpt'):
        if (job/f).exists():
            text=(job/f).read_text()
            def number(name):
                m=re.search(r'\|\s*'+name+r'\*?\s+\|\s*([\d.]+)',text)
                return m[1] if m else ''
            return dict(stage=f,luts=number('Slice LUTs'),ffs=number('Slice Registers'),
                        bram=number('Block RAM Tile'),dsps=number('DSPs'))
    return {}

def verify(key):
    folder=HERE/'images'/key
    manifest=folder/'latest.json'
    if not manifest.exists():
        failed=sorted(folder.glob('*/failed.json'))
        if not failed:return dict(status='pending')
        job=failed[-1].parent
        return dict(status='failed',evidence=str(failed[-1].relative_to(HERE).as_posix()),**util(job))
    row=json.loads(manifest.read_text())
    if row['sources']!=sources() or row['profile']!=key or row['index']!=VARIANTS[key]['index']:
        raise ValueError('source or profile drift '+key)
    # Normalize earlier builds produced before the common path convention.
    if row['bit'].startswith('images/'):row['bit']='extra/'+row['bit']
    bit=HERE.parent/row['bit']
    job=bit.parent
    if (sha(bit)!=row['bit_sha256'] or min(row['wns'],row['whs'])<0 or
        any(sha(job/name)!=v for name,v in row['reports'].items())):
        raise ValueError('artifact drift '+key)
    if not re.search(r'nets with routing errors\.*\s*:\s*0\s*:',(job/'routing.rpt').read_text()):
        raise ValueError('routing '+key)
    if 'REQP-1840' in (job/'drc.rpt').read_text():raise ValueError('asynchronous memory input '+key)
    for file in (manifest,job/'latest.json'):
        if json.loads(file.read_text())!=row:file.write_text(json.dumps(row,indent=2))
    return dict(status='built',wns=row['wns'],whs=row['whs'],evidence='images/'+key+'/latest.json',**util(job))

if __name__=='__main__':
    rows=[]
    for key in VARIANTS:
        sim=json.loads((HERE/'evidence'/(key+'.json')).read_text())
        if not sim['pass'] or sim['matched_bins']!=1536:raise RuntimeError('simulation '+key)
        row=dict(key=key,sim_bins=sim['matched_bins'],strict=sim['strict'],**verify(key))
        rows.append(row)
        print(key,row['status'],row.get('luts',''),row.get('wns',''))
    with (HERE/'resources.csv').open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames='key sim_bins strict status stage luts ffs bram dsps wns whs evidence'.split())
        writer.writeheader()
        writer.writerows(rows)
