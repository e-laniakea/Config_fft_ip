"""Fail on a missing UVM run, a baseline drift or a single wrong integer bin."""
import argparse, json
import numpy as np
from regress import CASES, HERE, sha, vectors
from integer_model import compute

def verify(tag, baseline):
    path=HERE/'evidence'/tag
    report=json.loads((path/'summary.json').read_text())
    if not report['complete'] or set(report['cases'])!=set(CASES):
        raise RuntimeError('UVM test matrix incomplete')
    table={}
    for key,cfg in CASES.items():
        row=report['cases'][key]
        if not row['accepted']:raise RuntimeError('UVM did not give the expected result for '+key)
        data=vectors(1<<cfg[0],cfg[2])
        inp=path/(key+'.in')
        dump=path/(key+'.out')
        if sha(inp)!=row['input_sha256'] or sha(dump)!=row['output_sha256']:
            raise RuntimeError('hash mismatch '+key)
        src=np.loadtxt(inp,dtype=np.int64).reshape(*data.shape,2)
        if not np.array_equal(src[:,:,0]+1j*src[:,:,1],data): raise RuntimeError('input mismatch '+key)
        if cfg[0]==7:
            got=np.loadtxt(dump,dtype=np.int64).reshape(12,128,2)
            expected=np.array([compute(x,i>=6,cfg,not baseline) for i,x in enumerate(data)])
            wrong=np.argwhere(got!=expected)
            if len(wrong):
                first=tuple(wrong[0])
                raise RuntimeError(f'{key} {len(wrong)} bad components, first {first} got {got[first]} expected {expected[first]}')
            table[key]=dict(frames=12,exact_complex_bins=1536,output_sha256=sha(dump))
    (path/'integer_check.json').write_text(json.dumps(table,indent=2))
    print(tag, len(table)*1536,'exact integer-model bins')
    return report['cases']

def compare(baseline, revised):
    rows=['case,old_peak,new_peak,old_min_db,new_min_db,old_4lsb_95db,new_4lsb_95db,same_output']
    def metrics(row):
        return max(f['peak'] for f in row['frames']),min(f['sqnr_db'] for f in row['frames'])
    for name,cfg in CASES.items():
        old=baseline[name]
        new=revised[name]
        a,b=metrics(old)
        c,d=metrics(new)
        same=(old['output_sha256']==new['output_sha256'])
        if old['input_sha256']!=new['input_sha256'] or (cfg[2]<=14 and not same):
            raise RuntimeError('baseline drift '+name)
        if not name.startswith('edge_') and not new['strict']: raise RuntimeError('strict gate failed '+name)
        rows.append(f"{name},{a:.6f},{c:.6f},{b:.6f},{d:.6f},{old['strict']},{new['strict']},{same}")
    (HERE/'evidence/comparison.csv').write_text('\n'.join(rows)+'\n')

if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--revised-only',action='store_true')
    args=p.parse_args()
    new=verify('revised',False)
    controls=json.loads((HERE/'evidence/strict_edges/summary.json').read_text())
    if not controls['complete'] or set(controls['cases'])!={k for k in new if k.startswith('edge_')}:
        raise RuntimeError('strict control matrix incomplete')
    for k,case in controls['cases'].items():
        if (case['test']!='fft_benchmark_test' or not case['negative_control'] or not case['accepted']
            or case['uvm_clean'] or case['strict'] or new[k]['strict']
            or case['output_sha256']!=new[k]['output_sha256']
            or case['input_sha256']!=new[k]['input_sha256']
            or sha(HERE/'evidence/strict_edges'/(k+'.out'))!=case['output_sha256']):
            raise RuntimeError('edge control drift '+k)
    print('Four low-resolution profiles explicitly fail the standard gate, outputs unchanged.')
    if not args.revised_only:
        old=verify('baseline',True)
        compare(old,new)
