"""Validate archived run identities, counts, hardware build hashes and reports."""
from pathlib import Path
import json, re
from build import HERE,IP,sha,sources

def check(ok,message):
    if not ok: raise RuntimeError(str(message))

def main():
    ev=HERE/'evidence'
    rtl=[*(IP/'rtl').glob('*.v'),*(IP/'rtl/include').glob('*.vh')]
    tb=[*(IP/'tb/uvm').glob('*.sv')]
    for tag in ('revised','strict_edges','legacy'):
        report=json.loads((ev/tag/'summary.json').read_text())
        check(report['complete'],tag)
        check(report['sources']=={f.name:sha(f) for f in rtl+tb},tag+' stale RTL or UVM TB')
    check(len(report['rows'])==20 and sum(row['frames'] for row in report['rows'])==255,'legacy coverage')
    native=(ev/'native/summary.txt').read_text().splitlines()
    check(len(set(native))==63 and all(s.startswith('PASS') for s in native),'native coverage')
    for i in (0,1):
        check('PASS TLAST accepted-beat diagnostic' in (ev/f'native/tlast{i}.log').read_text(),'TLAST')
    check((ev/'axis_buffer.txt').read_text().count('PASS AXIS')==10,'AXIS coverage')
    check('PASS 21 configurations, 180589 outputs, 4 mutations detected' in (ev/'dsp_legacy.txt').read_text(),'legacy DSP')
    check('PASS 10 configurations, 42069 enabled outputs' in (ev/'dsp_wide.txt').read_text(),'wide DSP')
    for width in (14,24):
        for file,digest in json.loads((ev/f'ooc{width}/sources.json').read_text()).items():
            check(sha(IP/file)==digest,file)
        rec=json.loads((HERE/f'images/w{width}/latest.json').read_text())
        check(rec['width']==width and rec['sources']==sources(),f'w{width} sources')
        bit=HERE/rec['bit']
        check(sha(bit)==rec['bit_sha256'] and min(rec['wns'],rec['whs'])>=0,bit)
        for name,digest in rec['reports'].items():check(sha(bit.parent/name)==digest,name)
        check(re.search(r'nets with routing errors\.*\s*:\s*0\s*:',(bit.parent/'routing.rpt').read_text()),'routing')
        check('REQP-1840' not in (bit.parent/'drc.rpt').read_text(),'asynchronous memory input')
        sim=json.loads((ev/f'probe{width}/result.json').read_text())
        check(sim['width']==width and sim['pass'] and sim['matched_bins']==1536,'probe')
        check('1535/1536' in (ev/f'probe{width}/mutation.txt').read_text(),'checker mutation')
    print('Validated simulation manifests, original matrix counts, OOC sources and both routed images.')

if __name__=='__main__':main()
