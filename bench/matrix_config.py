"""Shared 8-case orthogonal benchmark matrix definition and stimulus generator.

Compares Config_fft_ip v2 against Vivado XFFT v9.1 (P=1) and MATLAB R2025a
HDL Coder dsphdlxfrm2/FFT (P=1,2,4,8) across transform sizes, lane widths,
input widths, scaling modes, and output orderings.
"""
from __future__ import annotations

import csv
import json
from pathlib import Path
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
MATRIX_DIR = ROOT / "build" / "matrix"

# 8 orthogonal benchmark scenarios covering every major axis of Config_fft_ip v2.
# Notes on tool capabilities:
#   - Vivado XFFT v9.1 natively supports P=1 only (pipelined_streaming_io).
#   - MATLAB R2025a dsphdlxfrm2/FFT supports P=1,2,4,8, but for P>1 vector inputs
#     its output is fixed to bit-reversed order (BitReversedOutputV is read-only true).
#     For P>1 we evaluate our IP with BOTH OUT_REORDER=1 (natural order) and
#     OUT_REORDER=0 (native order, apples-to-apples hardware match to MATLAB).
MATRIX_CASES = [
    {
        "id": "c01_n128_p1_w14_u_r1",
        "label": "N=128 P=1 14b Unscaled Natural",
        "nl": 7, "pl": 0, "win": 14, "wfrac": 4, "scaling": 0, "reorder": 1,
        "part": "xc7a35tcpg236-1",
        "ours": [
            {"tag": "ours_tw18", "label": "Ours v2 (TW=18)", "tww": 18, "scaling": 0, "reorder": 1},
            {"tag": "ours_tw25", "label": "Ours v2 (TW=25)", "tww": 25, "scaling": 0, "reorder": 1},
        ],
        "xfft": {
            "tag": "xfft", "label": "Vivado XFFT v9.1 (TW=24)",
            "tww": 24, "scaling": 0, "reorder": 1,
            "cfg_w": 8, "cfg_val": 0x01, "m_w": 48, "out_w": 22,
        },
        "matlab": [
            {"tag": "matlab", "label": "MATLAB HDL Coder", "scaling": 0, "reorder": 1},
        ],
    },
    {
        "id": "c02_n128_p1_w14_s_r1",
        "label": "N=128 P=1 14b Scaled 1/N Natural",
        "nl": 7, "pl": 0, "win": 14, "wfrac": 4, "scaling": 1, "reorder": 1,
        "part": "xc7a35tcpg236-1",
        "ours": [
            {"tag": "ours_tw18", "label": "Ours v2 Scaled (TW=18)", "tww": 18, "scaling": 1, "reorder": 1},
        ],
        "xfft": {
            "tag": "xfft", "label": "Vivado XFFT v9.1 Scaled (TW=24)",
            "tww": 24, "scaling": 1, "reorder": 1,
            "cfg_w": 16, "cfg_val": 0x00D5, "m_w": 32, "out_w": 14,
        },
        "matlab": [
            {"tag": "matlab", "label": "MATLAB HDL Coder Scaled", "scaling": 1, "reorder": 1},
        ],
    },
    {
        "id": "c03_n128_p1_w14_u_r0",
        "label": "N=128 P=1 14b Unscaled BitRev",
        "nl": 7, "pl": 0, "win": 14, "wfrac": 4, "scaling": 0, "reorder": 0,
        "part": "xc7a35tcpg236-1",
        "ours": [
            {"tag": "ours_tw18", "label": "Ours v2 BitRev (TW=18)", "tww": 18, "scaling": 0, "reorder": 0},
        ],
        "xfft": {
            "tag": "xfft", "label": "Vivado XFFT v9.1 BitRev (TW=24)",
            "tww": 24, "scaling": 0, "reorder": 0,
            "cfg_w": 8, "cfg_val": 0x01, "m_w": 48, "out_w": 22,
        },
        "matlab": [
            {"tag": "matlab", "label": "MATLAB HDL Coder BitRev", "scaling": 0, "reorder": 0},
        ],
    },
    {
        "id": "c04_n1024_p1_w16_u_r1",
        "label": "N=1024 P=1 16b Unscaled Natural",
        "nl": 10, "pl": 0, "win": 16, "wfrac": 4, "scaling": 0, "reorder": 1,
        "part": "xc7a35tcpg236-1",
        "ours": [
            {"tag": "ours_tw25", "label": "Ours v2 (TW=25)", "tww": 25, "scaling": 0, "reorder": 1},
        ],
        "xfft": {
            "tag": "xfft", "label": "Vivado XFFT v9.1 (TW=24)",
            "tww": 24, "scaling": 0, "reorder": 1,
            "cfg_w": 8, "cfg_val": 0x01, "m_w": 64, "out_w": 27,
        },
        "matlab": [
            {"tag": "matlab", "label": "MATLAB HDL Coder", "scaling": 0, "reorder": 1},
        ],
    },
    {
        "id": "c05_n2048_p1_w14_s_r1",
        "label": "N=2048 P=1 14b Scaled 1/N Natural",
        "nl": 11, "pl": 0, "win": 14, "wfrac": 4, "scaling": 1, "reorder": 1,
        "part": "xc7a35tcpg236-1",
        "ours": [
            {"tag": "ours_tw18", "label": "Ours v2 Scaled (TW=18)", "tww": 18, "scaling": 1, "reorder": 1},
        ],
        "xfft": {
            "tag": "xfft", "label": "Vivado XFFT v9.1 Scaled (TW=24)",
            "tww": 24, "scaling": 1, "reorder": 1,
            "cfg_w": 16, "cfg_val": 0x0D55, "m_w": 32, "out_w": 14,
        },
        "matlab": [
            {"tag": "matlab", "label": "MATLAB HDL Coder Scaled", "scaling": 1, "reorder": 1},
        ],
    },
    {
        "id": "c06_n256_p2_w14_u",
        "label": "N=256 P=2 14b Unscaled",
        "nl": 8, "pl": 1, "win": 14, "wfrac": 4, "scaling": 0, "reorder": 1,
        "part": "xc7a35tcpg236-1",
        "ours": [
            {"tag": "ours_r1_tw18", "label": "Ours v2 Natural (TW=18)", "tww": 18, "scaling": 0, "reorder": 1},
            {"tag": "ours_r0_tw18", "label": "Ours v2 Native (TW=18)",  "tww": 18, "scaling": 0, "reorder": 0},
        ],
        "xfft": None,
        "matlab": [
            {"tag": "matlab", "label": "MATLAB HDL Coder (P=2 BitRev)", "scaling": 0, "reorder": 0},
        ],
    },
    {
        "id": "c07_n512_p4_w16_s",
        "label": "N=512 P=4 16b Scaled 1/N",
        "nl": 9, "pl": 2, "win": 16, "wfrac": 4, "scaling": 1, "reorder": 1,
        "part": "xc7a200tsbg484-1",
        "ours": [
            {"tag": "ours_r1_tw18", "label": "Ours v2 Scaled Natural (TW=18)", "tww": 18, "scaling": 1, "reorder": 1},
            {"tag": "ours_r0_tw18", "label": "Ours v2 Scaled Native (TW=18)",  "tww": 18, "scaling": 1, "reorder": 0},
        ],
        "xfft": None,
        "matlab": [
            {"tag": "matlab", "label": "MATLAB HDL Coder Scaled (P=4 BitRev)", "scaling": 1, "reorder": 0},
        ],
    },
    {
        "id": "c08_n2048_p8_w14",
        "label": "N=2048 P=8 14b Unscaled & Scaled",
        "nl": 11, "pl": 3, "win": 14, "wfrac": 4, "scaling": 0, "reorder": 1,
        "part": "xc7a200tsbg484-1",
        "ours": [
            {"tag": "ours_u_r1_tw18", "label": "Ours v2 Unscaled Natural (TW=18)", "tww": 18, "scaling": 0, "reorder": 1},
            {"tag": "ours_u_r1_tw25", "label": "Ours v2 Unscaled Natural (TW=25)", "tww": 25, "scaling": 0, "reorder": 1},
            {"tag": "ours_u_r0_tw18", "label": "Ours v2 Unscaled Native (TW=18)",  "tww": 18, "scaling": 0, "reorder": 0},
            {"tag": "ours_s_r1_tw18", "label": "Ours v2 Scaled Natural (TW=18)",   "tww": 18, "scaling": 1, "reorder": 1},
            {"tag": "ours_s_r0_tw18", "label": "Ours v2 Scaled Native (TW=18)",    "tww": 18, "scaling": 1, "reorder": 0},
        ],
        "xfft": None,
        "matlab": [
            {"tag": "matlab_u", "label": "MATLAB HDL Coder Unscaled (P=8 BitRev)", "scaling": 0, "reorder": 0},
            {"tag": "matlab_s", "label": "MATLAB HDL Coder Scaled (P=8 BitRev)",   "scaling": 1, "reorder": 0},
        ],
    },
]

FRAME_NAMES = ["impulse", "single_tone", "multi_tone", "chirp", "noise"]


def generate_vectors(nl: int, win: int, out_dir: Path) -> None:
    """Generate identical 5-frame signed integer stimulus and double-precision FFT gold."""
    out_dir.mkdir(parents=True, exist_ok=True)
    n_pts = 1 << nl
    max_pos = (1 << (win - 1)) - 1
    min_neg = -(1 << (win - 1))
    rng = np.random.default_rng(2025)
    x = np.zeros((5, n_pts, 2), dtype=np.int64)

    # Match bench/vectors.py amplitudes bit-for-bit when win == 14
    if win == 14:
        a_tone, a_multi, a_chirp = 6000.0, 1600.0, 5500.0
    else:
        a_tone = round(0.7324 * max_pos)
        a_multi = round(0.1953 * max_pos)
        a_chirp = round(0.6714 * max_pos)

    # Frame 0: full-scale complex impulse at n = 0
    x[0, 0] = [max_pos, min_neg]

    # Frame 1: single complex sinusoid at bin 11
    n = np.arange(n_pts)
    t1 = 2.0 * np.pi * 11.0 * n / n_pts
    x[1] = np.rint(a_tone * np.column_stack((np.cos(t1), np.sin(t1)))).astype(np.int64)

    # Frame 2: 4-tone sum
    bins = [7, 23, 51, 97]
    phases = [0.0, 0.5, 1.1, 2.0]
    re2 = sum(np.cos(2.0 * np.pi * b * n / n_pts + ph) for b, ph in zip(bins, phases))
    im2 = sum(np.sin(2.0 * np.pi * b * n / n_pts + ph) for b, ph in zip(bins, phases))
    x[2] = np.rint(a_multi * np.column_stack((re2, im2))).astype(np.int64)

    # Frame 3: linear FM chirp (normalized frequency 0.05 -> 0.45)
    f0, f1 = 0.05, 0.45
    ph = 2.0 * np.pi * (f0 * n + 0.5 * (f1 - f0) * n * n / n_pts)
    x[3] = np.rint(a_chirp * np.column_stack((np.cos(ph), np.sin(ph)))).astype(np.int64)

    # Frame 4: uniform signed complex noise (seed 2025)
    x[4] = rng.integers(min_neg, max_pos + 1, size=(n_pts, 2), dtype=np.int64)

    assert np.all((x >= min_neg) & (x <= max_pos)), f"Input out of {win}-bit signed range"

    np.savetxt(out_dir / "input.txt", x.reshape(-1, 2), fmt="%d")
    y = np.fft.fft(x[:, :, 0] + 1j * x[:, :, 1], axis=1).ravel()
    np.savetxt(out_dir / "gold.txt", np.column_stack((y.real, y.imag)), fmt="%.12f")


def prepare_all() -> None:
    MATRIX_DIR.mkdir(parents=True, exist_ok=True)
    matlab_jobs = []
    for c in MATRIX_CASES:
        cdir = MATRIX_DIR / c["id"]
        generate_vectors(c["nl"], c["win"], cdir)
        for m in c["matlab"]:
            matlab_jobs.append({
                "case_id": c["id"],
                "tag": m["tag"],
                "n_pts": 1 << c["nl"],
                "p_lanes": 1 << c["pl"],
                "win": c["win"],
                "scaling": m["scaling"],
                "reorder": m["reorder"],
                "out_dir": str((cdir / m["tag"]).resolve()).replace("\\", "/"),
            })

    with (MATRIX_DIR / "matlab_jobs.csv").open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(
            f,
            fieldnames=["case_id", "tag", "n_pts", "p_lanes", "win", "scaling", "reorder", "out_dir"],
        )
        w.writeheader()
        w.writerows(matlab_jobs)

    (MATRIX_DIR / "manifest.json").write_text(
        json.dumps(MATRIX_CASES, indent=2), encoding="utf-8"
    )
    print(f"Prepared {len(MATRIX_CASES)} matrix cases and {len(matlab_jobs)} MATLAB HDL jobs in {MATRIX_DIR}")


if __name__ == "__main__":
    prepare_all()
