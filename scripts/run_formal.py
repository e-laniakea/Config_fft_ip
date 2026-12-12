"""Yosys induction over the actual AXIS control with unconstrained core outputs."""
import importlib.util
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
RTL = ROOT/'rtl'
TB = ROOT/'tb/formal'


def check(pl, buffered):
    source = (RTL/'fft_ssr_axis_top.v').read_text()
    # Remove only the FFT datapath instance. Any core response, including
    # adversarial responses during stalls, is allowed by the harness.
    start = source.index('    fft_ssr_top #(')
    end = source.index('    );', start) + len('    );')
    source = source[:start] + '''
    (* anyseq *) reg [2*WO*P+3:0] response;
    assign {core_sop_ready, core_valid_out, core_last_out, core_dir_out,
            core_y_re, core_y_im} = response;
''' + source[end:]
    checks = (TB/'axis_checks.svh').read_text()
    banks = (TB/'bank_checks.svh').read_text()
    source = source.replace('    genvar li;',checks+'\n    genvar li;',1)
    source = source.replace('            wire retire = prefetch && (&rd_index);',
                            '            wire retire = prefetch && (&rd_index);\n'+banks)
    count = checks.count('assert (') + buffered*banks.count('assert (')
    script = f'''read_verilog -formal -sv wrapper.v
chparam -set N_LOG2 7 -set P_LOG2 {pl} -set FRAME_BUFFER_EN {buffered} fft_ssr_axis_top
prep -top fft_ssr_axis_top -flatten
async2sync
memory_map
opt
chformal -lower
select -assert-count {count} t:$assert
select -assert-count 1 t:$assume
sat -set-assumes -prove-asserts -tempinduct -maxsteps 8 -verify
'''
    native = shutil.which('yosys') or shutil.which('yowasp-yosys')
    if native:
        cmd = [native]
    elif importlib.util.find_spec('yowasp_yosys'):
        cmd = [sys.executable,'-c','from yowasp_yosys import run_yosys; import sys; sys.exit(run_yosys(sys.argv[1:]))']
    else:
        raise SystemExit('Install yosys or yowasp-yosys')
    with TemporaryDirectory() as td:
        root = Path(td)
        (root/'wrapper.v').write_text(source)
        shutil.copy2(RTL/'include/fft_ssr_plan.vh', root)
        (root/'run.ys').write_text(script)
        run = subprocess.run(cmd+['-Q','-T','-s','run.ys'], cwd=td, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True, errors='replace', timeout=120)
        log = run.stdout
        depths = re.findall(r'Base case for induction length (\d+) proven', log)
        if run.returncode or not depths or 'Induction step proven: SUCCESS!' not in log:
            raise SystemExit(log[-1800:])
        return f'PASS N=128 P={1<<pl} FRAME_BUFFER_EN={buffered} assertions={count} induction k={depths[-1]}'


if __name__ == '__main__':
    lines=['Yosys SAT temporal induction. First edge reset. Arbitrary AXIS traffic and core responses.',
           'AXIS handshakes, TLAST diagnostic, stalls, bank occupancy and port exclusion. FFT datapath abstracted.']
    for pl in (0,3):
        for mode in (0,1):
            lines.append(check(pl,mode))
            print(lines[-1])
    (ROOT/'results/formal_summary.txt').write_text('\n'.join(lines)+'\n')
