"""Directed AXIS timing, data, stall and reset checks for both input modes."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
TOP = "axis_buffer_tb"
# N_LOG2, P_LOG2, twiddle architecture, reorder
CASES = [(7, 0, 1, 1), (7, 1, 2, 0), (7, 2, 0, 1), (7, 3, 1, 0), (11, 3, 2, 1)]


def run(cwd, *cmd):
    result = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                            text=True, errors="replace", timeout=300)
    if result.returncode or re.search(r"\*\* (Error|Fatal):|ERROR:|FATAL:", result.stdout):
        raise SystemExit(result.stdout)
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sim", choices=["modelsim", "iverilog"],
                        default="modelsim" if shutil.which("vsim") else "iverilog")
    sim = parser.parse_args().sim
    summary = [f"Simulator {sim}. All times in rising-edge clock intervals.",
               "Latency from accepted first input to accepted first output, no stalls.",
               "Each case checks 6 contiguous frames, 2 split by a long input gap,",
               "reset under backpressure, then 16 frames with gaps and malformed TLAST."]
    inc = (ROOT / "rtl/include").as_posix()
    files = sorted(p.as_posix() for p in (ROOT / "rtl").glob("*.v"))
    tb = (ROOT / "tb/sweep" / (TOP + ".sv")).as_posix()
    with tempfile.TemporaryDirectory(prefix="fft_axis_") as tmp:
        if sim == "modelsim":
            run(tmp, "vlib", "work")
            run(tmp, "vlog", "+incdir+" + inc, *files)
            run(tmp, "vlog", "-sv", "+incdir+" + inc, tb)
        for case in CASES:
            for mode in (0, 1):
                args = [f"{k}={v}" for k, v in zip(("NL", "PL", "ARCH", "REO", "FB"), (*case, mode))]
                if sim == "modelsim":
                    log = run(tmp, "vsim", "-c", TOP, *("-g" + v for v in args),
                              "-do", "run -all; quit -f")
                else:
                    run(tmp, "iverilog", "-g2012", "-I" + inc, "-s", TOP,
                        *("-P" + TOP + "." + v for v in args), "-o", "axis.vvp", tb, *files)
                    log = run(tmp, "vvp", "axis.vvp")
                passed = re.findall(r"^.*?(PASS AXIS .*)$", log, re.M)
                if len(passed) != 1:
                    raise SystemExit(log)
                print(passed[0], flush=True)
                summary.append(passed[0])
    (ROOT / "results").mkdir(exist_ok=True)
    (ROOT / "results/axis_buffer.txt").write_text("\n".join(summary) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
