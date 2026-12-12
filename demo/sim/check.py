"""Run Icarus on the production IP and virtual board. Use --refresh to write the fixture."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np

HERE = Path(__file__).resolve().parent
GOLDEN = HERE / "fft_golden.json"
N = 128


def complex_frame(samples):
    a = np.asarray(samples, dtype=np.float64)
    if a.shape != (N, 2):
        raise ValueError(f"Expected {N} complex samples, got shape {a.shape}")
    return a[:, 0] + 1j * a[:, 1]


def check(frame):
    name = frame["name"]
    timing = frame["timing"]
    latency, cycles, gaps, stalls = timing
    if frame["stress"]:
        if gaps != 31 or stalls <= 0 or latency <= 850 or cycles <= 978:
            raise AssertionError(f"{name} stress conditions missing: {timing}")
    elif timing != [850, 978, 0, 0]:
        raise AssertionError(f"{name} no-stall timing: {timing}")
    x = complex_frame(frame["input"])
    reference = np.fft.ifft(x) * N if frame["inverse"] else np.fft.fft(x)
    error = np.abs(complex_frame(frame["output"]) - reference)
    peak = float(error.max())
    noise = float(error @ error)
    sqnr = np.inf if noise == 0 else 10 * np.log10(np.vdot(reference, reference).real / noise)
    if peak > 4 or sqnr < 95:
        raise AssertionError(f"{name} NumPy peak {peak} LSB, SQNR {sqnr} dB")
    print(f"{name} peak={peak:.6f} LSB SQNR={sqnr:.3f} dB timing={timing}")


def vectors():
    n = np.arange(N)
    tone = 7000 * np.exp(2j * np.pi * 9 * n / N)
    chirp = 7100 * np.exp(1j * np.pi * n**2 / N)
    rng = np.random.default_rng(20261212)
    spread = rng.integers(-8192, 8192, (2, N, 2))
    spread[0, :2] = [[-8192, 8191], [8191, -8192]]
    for i, (name, data) in enumerate([
        ("fft_tone", np.rint(np.column_stack([tone.real, tone.imag]))),
        ("ifft_chirp", np.rint(np.column_stack([chirp.real, chirp.imag]))),
        ("fft_noise_stalls", spread[0]),
        ("ifft_noise_stalls", spread[1]),
    ]):
        yield {"name": name, "inverse": bool(i & 1), "stress": bool(i & 2),
               "input": data.astype(int).tolist(), "output": []}


def simulate(rtl):
    sources = sorted(rtl.glob("*.v"))
    if not sources or not (rtl / "include/fft_ssr_plan.vh").exists():
        raise ValueError(f"Missing IP sources or plan header in {rtl}")
    backend = HERE.parent / "fft_backend.v"
    h = hashlib.sha256()
    for p in sources + sorted((rtl / "include").glob("*.vh")) + [backend]:
        h.update(p.name.encode() + b"\x00" + p.read_bytes().replace(b"\r\n", b"\n"))
    frames = list(vectors())
    with tempfile.TemporaryDirectory(prefix="fft_demo_") as tmp:
        packed = [((im & 16383) << 14) | (re & 16383)
                  for f in frames for re, im in f["input"]]
        Path(tmp, "samples.hex").write_text("".join(f"{v:07x}\n" for v in packed), encoding="ascii")
        subprocess.run(["iverilog", "-g2005", "-s", "tb_fft_demo", "-I", rtl / "include",
                        "-o", "sim.vvp", *sources, backend, HERE / "tb_fft_demo.v"],
                       cwd=tmp, check=True, timeout=120)
        r = subprocess.run(["vvp", "sim.vvp"], cwd=tmp, stdout=subprocess.PIPE,
                           text=True, timeout=300)
        if r.returncode or "PASS FFT demo and direct AXIS" not in r.stdout:
            raise RuntimeError(r.stdout[-1500:])
    index = -1
    for line in r.stdout.splitlines():
        if line.startswith("FRAME "):
            k, *timing = map(int, line.split()[1:])
            if k != index + 1:
                raise ValueError(line)
            index = k
            frames[k]["timing"] = timing
        elif line.startswith("BIN "):
            k, re, im = map(int, line.split()[1:])
            out = frames[index]["output"]
            if index < 0 or k != len(out):
                raise ValueError(line)
            out.append([re, im])
    for frame in frames:
        check(frame)
    return {"rtl_sha256": h.hexdigest(), "frames": frames}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--rtl", type=Path, default=HERE.parents[1] / "rtl")
    parser.add_argument("--refresh", action="store_true")
    args = parser.parse_args()
    result = simulate(args.rtl.resolve())
    if args.refresh:
        GOLDEN.write_text(json.dumps(result, separators=(",", ":")) + "\n", encoding="utf-8")
    elif json.loads(GOLDEN.read_text(encoding="utf-8")) != result:
        raise SystemExit("Golden or source mismatch. Review changes before refreshing.")
    print("PASS 4 frames, 512 complex outputs", result["rtl_sha256"])
