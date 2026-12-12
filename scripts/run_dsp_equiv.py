"""Check the two DSP rotators against each other and an integer oracle.

Run with Python 3.10+, iverilog and vvp. All generated stimuli, binaries and
mutated sources live in a temporary directory. No vendor libraries required.
"""
from collections import deque
from itertools import product
from math import cos, sin, tau
from pathlib import Path
from random import Random
from subprocess import run
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
RTL = ROOT / "rtl/fft_ssr_cmult.v"
TB = ROOT / "tb/sweep/cmult_equiv.sv"
REPORT = ROOT / "results/dsp_equiv.txt"
SEED = 0xD5F3
LATENCY = 8
RANDOM_CYCLES = 2048


def round_even(value, scale):
    """Round an arbitrary-width signed integer divided by scale, ties to even."""
    q, r = divmod(value, scale)
    return q + int(2 * r > scale or (2 * r == scale and q % 2))


def vectors(path, w, nb, tww):
    rng = Random(SEED + (w << 12) + (nb << 6) + tww)
    n, scale = 1 << nb, 1 << (tww - 2)
    lo, hi = -(1 << (w - 1)), (1 << (w - 1)) - 1
    mask = (1 << w) - 1
    # Compute full-circle coefficients independently of the quadrant mapper.
    # Products and sums are exact Python integers even for 44 x 25 bits.
    coeff = [(round(scale * cos(tau * k / n)), round(scale * sin(tau * k / n)))
             for k in range(n)]
    pipeline = deque([None] * LATENCY, maxlen=LATENCY)
    cycles = checked = holds = resets = 0

    with path.open("w", encoding="ascii") as out:
        def tick(k=0, x=0, y=0, *, rst=False, ce=True, valid=True):
            nonlocal cycles, checked, holds, resets
            if rst:
                resets += 1
                pipeline.clear()
                pipeline.extend([None] * LATENCY)
            elif ce:
                c, s = coeff[k]
                result = (round_even(x * c - y * s, scale), round_even(x * s + y * c, scale))
                pipeline.append(result if valid else None)
            expected = pipeline[0]
            checked += int(expected is not None and ce)
            holds += int(expected is not None and not ce)
            ctrl = (rst << 3) | (ce << 2) | (valid << 1) | int(expected is not None)
            row = (ctrl << 24) | (k << (24 - nb))
            for value in (x, y, *(expected or (0, 0))):
                row = (row << w) | (value & mask)
            out.write(f"{row:x}\n")
            cycles += 1

        tick(rst=True, ce=False)
        # Both reset priorities with occupied stages, including a held output.
        for enabled in (False, True):
            for i in range(LATENCY + 3):
                tick(i % n, lo + i, hi - i)
            for i in range(4):
                tick(i % n, i, -i, ce=False)
            tick(rst=True, ce=enabled)

        # Cartesian extrema at axes, diagonals and each adjacent angle.
        edges = (lo, lo + 1, -1, 0, 1, hi - 1, hi)
        angles = sorted({(i * n // 8 + d) % n for i in range(8) for d in (-1, 0, 1)})
        for k, x, y in product(angles, edges, edges):
            tick(k, x, y)
        # Exhaust the angle grid for the highest-risk pre-adder values, plus
        # a distinct full-width random complex sample at every grid point.
        for k in range(n):
            for x, y in ((lo, lo), (hi, hi), (lo, hi), (hi, lo)):
                tick(k, x, y)
            tick(k, rng.randint(lo, hi), rng.randint(lo, hi))
        # Force half-LSB products at odd coefficients wherever representable.
        if scale // 2 <= hi:
            for k, (c, s) in enumerate(coeff):
                if (c | s) & 1:
                    tick(k, scale // 2, 0)
                    tick(k, -scale // 2, 0)
                    break
        # No random reset may discard a directed vector still in flight.
        for _ in range(LATENCY):
            tick(valid=False)
        for _ in range(RANDOM_CYCLES):
            tick(rng.randrange(n), rng.randint(lo, hi), rng.randint(lo, hi),
                 ce=rng.randrange(4) != 0, valid=rng.randrange(5) != 0, rst=rng.randrange(251) == 0)
        for _ in range(LATENCY + 1):
            tick(valid=False)
    return cycles, checked, holds, resets


def simulate(tmp, cfg, rtl=RTL, *, negative=False):
    w, nb, tww = cfg
    stats = vectors(tmp / "vectors.hex", w, nb, tww)
    cycles, checked, _, _ = stats
    run(["iverilog", "-g2012", "-s", "cmult_equiv", "-o", "sim.vvp",
         f"-Pcmult_equiv.W={w}", f"-Pcmult_equiv.NB={nb}", f"-Pcmult_equiv.TWW={tww}",
         str(TB), str(rtl)], cwd=tmp, check=True, timeout=60)
    sim = run(["vvp", "sim.vvp", f"+cycles={cycles}"], cwd=tmp, text=True,
              capture_output=True, timeout=90)
    log = sim.stdout + sim.stderr
    if negative:
        if sim.returncode == 0 or "MISMATCH cycle=" not in log:
            raise RuntimeError(f"Mutation was not caught by the comparator: {cfg}\n{log}")
    elif sim.returncode or f"PASS cycles={cycles} checked={checked}" not in log.splitlines():
        raise RuntimeError(f"DSP equivalence check failed: {cfg}\n{log}")
    return stats


def main():
    # The widest non-final FFT stage uses 43 bits. Include the full 44-bit
    # internal slot width as a stress case, plus all supported twiddle periods.
    cases = list(product((10, 18, 23, 31, 43, 44), (11,), (8, 25)))
    cases.extend((43, nb, 18) for nb in range(2, 11))
    lines = [f"fft_ssr_cmult THREE_MULT=0/1 vs integer reference, latency={LATENCY}, seed={SEED}",
             "W NB TWW cycles checked_outputs held_valid_cycles reset_cycles"]
    checked_total = 0
    with TemporaryDirectory(prefix="fft-dsp-equiv-") as work:
        tmp = Path(work)
        for cfg in cases:
            stats = simulate(tmp, cfg)
            checked_total += stats[1]
            lines.append(" ".join(map(str, (*cfg, *stats))))

        # A mutation counts only if simulation reaches the actual mismatch
        # checker. Syntax errors, timeouts and unrelated tool failures fail.
        mutations = (
            ("narrow pre-adder", "[WX:0] sum2", "[WX-1:0] sum2"),
            ("wrong imaginary sign", "common5 - b5", "common5 + b5"),
            ("misaligned product", "common5 - a5", "common4 - a5"),
            ("shared rounding fault", "| re6[TS]", "| 1'b1"),
        )
        original = RTL.read_text(encoding="utf-8")
        mutant = tmp / "mutated.v"
        for name, old, new in mutations:
            if original.count(old) != 1:
                raise RuntimeError(f"Update mutation site: {name}")
            mutant.write_text(original.replace(old, new), encoding="utf-8")
            simulate(tmp, (43, 11, 25), mutant, negative=True)
            lines.append(f"Detected mutation: {name}")
    lines.append(f"PASS {len(cases)} configurations, {checked_total} outputs, {len(mutations)} mutations detected")
    report = "\n".join(lines) + "\n"
    REPORT.parent.mkdir(exist_ok=True)
    REPORT.write_text(report, encoding="ascii")
    print(report, end="")


if __name__ == "__main__":
    main()
