#!/usr/bin/env python3
"""
4-Way FFT IP Benchmark Comparison Script:
  v2-clean (Unscaled TW18, Unscaled TW25, Scaled 1/N TW18, plus P=8 N=2048)
  vs v1 (SSR-CORDIC, SSR-DSP, SSR-DSP3, default_ooc)
  vs Xilinx XFFT v9.1
  vs MATLAB R2025a HDL Coder
"""

import csv
import math
import pathlib
import re
import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt


ROOT = pathlib.Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
RPTS = BUILD / "synth_reports"
RESULTS = ROOT / "results"
IMG_DIR = ROOT / "docs" / "images"

FRAME_NAMES = ["impulse", "single_tone", "multi_tone", "chirp", "noise"]
N_PTS = 128
N_FRAMES = 5


def load_complex_txt(path: pathlib.Path) -> np.ndarray:
    vals = []
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if not s:
                continue
            parts = s.split()
            vals.append(complex(float(parts[0]), float(parts[1])))
    arr = np.array(vals, dtype=np.complex128)
    expected = N_PTS * N_FRAMES
    if len(arr) != expected:
        raise ValueError(f"{path}: expected {expected} complex lines, got {len(arr)}")
    return arr.reshape((N_FRAMES, N_PTS))


def load_lat_txt(path: pathlib.Path) -> int:
    return int(path.read_text(encoding="utf-8").strip().splitlines()[0].strip())


def parse_vivado_util(path: pathlib.Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="ignore")

    def grab_int(label: str) -> int:
        m = re.search(rf"\|\s*{re.escape(label)}\s*\|\s*(\d+)\s*\|", txt)
        return int(m.group(1)) if m else 0

    def grab_float(label: str) -> float:
        m = re.search(rf"\|\s*{re.escape(label)}\s*\|\s*([\d.]+)\s*\|", txt)
        return float(m.group(1)) if m else 0.0

    luts = grab_int("Slice LUTs*")
    if luts == 0:
        luts = grab_int("Slice LUTs")
    ffs = grab_int("Register as Flip Flop")
    if ffs == 0:
        ffs = grab_int("Slice Registers")
    bram_tiles = grab_float("Block RAM Tile")
    dsps = grab_int("DSPs")
    return {
        "luts": luts,
        "ffs": ffs,
        "bram_tiles": bram_tiles,
        "ramb18_eq": int(round(bram_tiles * 2.0)),
        "dsps": dsps,
    }


def parse_vivado_timing(path: pathlib.Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="ignore")
    m_clk = re.search(r"aclk\s+\{[^}]+\}\s+([\d.]+)\s+([\d.]+)", txt)
    clk_ns = float(m_clk.group(1)) if m_clk else 10.0

    m_sum = re.search(
        r"WNS\(ns\).*?\n\s*-+.*?\n\s*([-\d.]+)\s+[-\d.]+\s+\d+\s+\d+\s+([-\d.]+)",
        txt,
        re.MULTILINE,
    )
    wns = float(m_sum.group(1)) if m_sum else 0.0
    whs = float(m_sum.group(2)) if m_sum else 0.0
    eff_period = clk_ns - wns
    est_fmax = 1000.0 / eff_period if eff_period > 0.0 else 0.0
    return {
        "clk_ns": clk_ns,
        "wns_ns": wns,
        "whs_ns": whs,
        "est_fmax_mhz": est_fmax,
    }


def parse_vivado_methodology(path: pathlib.Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="ignore")
    # Count rows in rule summary table like "| TIMING-18 | Warning | ... | 12 |"
    crit = 0
    warn = 0
    for m in re.finditer(r"^\|\s*[A-Z0-9-]+\s*\|\s*(Critical Warning|Warning)\s*\|[^|]+\|\s*(\d+)\s*\|", txt, re.M):
        sev, cnt = m.group(1), int(m.group(2))
        if sev == "Critical Warning":
            crit += cnt
        else:
            warn += cnt
    return {"meth_critical": crit, "meth_warnings": warn}


def compute_accuracy():
    gold = load_complex_txt(BUILD / "gold.txt")
    cores = [
        ("v2 Unscaled (TW=18)", BUILD / "v2_unscaled_tw18.txt", 1.0),
        ("v2 Unscaled (TW=25)", BUILD / "v2_unscaled_tw25.txt", 1.0),
        ("v2 Scaled 1/N (TW=18)", BUILD / "v2_scaled_tw18.txt", 1.0 / N_PTS),
        ("v1 SSR-CORDIC", BUILD / "ssr_cordic.txt", 1.0),
        ("v1 SSR-DSP (4-mult)", BUILD / "ssr_dsp.txt", 1.0),
        ("v1 SSR-DSP3 (3-mult)", BUILD / "ssr_dsp3.txt", 1.0),
        ("Xilinx XFFT v9.1", BUILD / "xfft.txt", 1.0),
        ("MATLAB HDL Coder", BUILD / "hdl.txt", 1.0),
    ]

    rows = []
    for name, path, scale in cores:
        dut = load_complex_txt(path)
        ref = gold * scale
        for f_idx, fname in enumerate(FRAME_NAMES):
            err = dut[f_idx] - ref[f_idx]
            sig_pow = float(np.sum(np.abs(ref[f_idx]) ** 2))
            err_pow = float(np.sum(np.abs(err) ** 2))
            rms = float(np.sqrt(np.mean(np.abs(err) ** 2)))
            peak = float(np.max(np.abs(err)))
            sqnr = math.inf if err_pow == 0.0 else 10.0 * math.log10(sig_pow / err_pow)
            rows.append({
                "core": name,
                "frame": fname,
                "scale_factor": f"{scale:.6g}",
                "sqnr_dB": "inf" if math.isinf(sqnr) else f"{sqnr:.4f}",
                "complex_rms_LSB": f"{rms:.6f}",
                "max_complex_error_LSB": f"{peak:.6f}",
                "_sqnr_val": sqnr,
                "_rms_val": rms,
                "_peak_val": peak,
            })

    out_csv = RESULTS / "v2_accuracy_comparison.csv"
    with out_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(
            f,
            fieldnames=["core", "frame", "scale_factor", "sqnr_dB", "complex_rms_LSB", "max_complex_error_LSB"],
        )
        w.writeheader()
        for r in rows:
            w.writerow({k: r[k] for k in w.fieldnames})
    return rows


def compute_hardware_128():
    v2_specs = [
        ("v2 Unscaled (TW=18, P=1)", "v2_unscaled_tw18", 22),
        ("v2 Unscaled (TW=25, P=1)", "v2_unscaled_tw25", 22),
        ("v2 Scaled 1/N (TW=18, P=1)", "v2_scaled_tw18", 15),
    ]
    rows = []
    for label, tag, out_w in v2_specs:
        u = parse_vivado_util(RPTS / f"{tag}_util.rpt")
        t = parse_vivado_timing(RPTS / f"{tag}_timing.rpt")
        lat = load_lat_txt(BUILD / f"{tag}_lat.txt")
        rows.append({
            "core": label,
            "luts": u["luts"],
            "ffs": u["ffs"],
            "bram_tiles": u["bram_tiles"],
            "ramb18_eq": u["ramb18_eq"],
            "dsps": u["dsps"],
            "wns_ns": round(t["wns_ns"], 3),
            "est_fmax_mhz": round(t["est_fmax_mhz"], 1),
            "latency_cycles": lat,
            "out_width_bits": out_w,
            "whs_ns": round(t["whs_ns"], 3),
        })

    with (RESULTS / "v1_baseline_hardware.csv").open("r", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            name_map = {
                "SSR-CORDIC (Ours)": "v1 SSR-CORDIC",
                "SSR-DSP (Ours)": "v1 SSR-DSP (4-mult)",
                "SSR-DSP3 (Ours)": "v1 SSR-DSP3 (3-mult)",
                "SSR-DSP3 buffered": "v1 SSR-DSP3 buffered",
            }
            rows.append({
                "core": name_map.get(r["core"], r["core"]),
                "luts": int(r["luts"]),
                "ffs": int(r["ffs"]),
                "bram_tiles": float(r["bram_tiles"]),
                "ramb18_eq": int(r["ramb18_eq"]),
                "dsps": int(r["dsps"]),
                "wns_ns": float(r["wns_ns"]),
                "est_fmax_mhz": float(r["est_fmax_mhz"]),
                "latency_cycles": int(r["latency_cycles"]),
                "out_width_bits": int(r["out_width_bits"]),
                "whs_ns": float(r["whs_ns"]),
            })

    out_csv = RESULTS / "v2_hardware_comparison.csv"
    with out_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(
            f,
            fieldnames=[
                "core", "luts", "ffs", "bram_tiles", "ramb18_eq", "dsps",
                "wns_ns", "est_fmax_mhz", "latency_cycles", "out_width_bits", "whs_ns",
            ],
        )
        w.writeheader()
        w.writerows(rows)
    return rows


def compute_hardware_2048():
    rows = []
    with (RESULTS / "v1_baseline_default_ooc.csv").open("r", encoding="utf-8") as f:
        for r in csv.DictReader(f):
            rows.append({
                "core": "v1 default (SSR-CORDIC, P=8)",
                "part": r["part"],
                "N": int(r["N"]),
                "P": int(r["P"]),
                "clock_ns": float(r["clock_ns"]),
                "luts": int(r["luts"]),
                "ffs": int(r["ffs"]),
                "bram_tiles": float(r["bram_tiles"]),
                "ramb18_eq": int(r["ramb18_eq"]),
                "dsps": int(r["dsps"]),
                "wns_ns": float(r["wns_ns"]),
                "whs_ns": float(r["whs_ns"]),
                "est_fmax_mhz": round(float(r["est_fmax_mhz"]), 1),
            })

    for label, tag in [
        ("v2 Unscaled (TW=18, P=8)", "v2_p8_2048_unscaled"),
        ("v2 Scaled 1/N (TW=18, P=8)", "v2_p8_2048_scaled"),
    ]:
        u = parse_vivado_util(RPTS / f"{tag}_util.rpt")
        t = parse_vivado_timing(RPTS / f"{tag}_timing.rpt")
        rows.append({
            "core": label,
            "part": "xc7a200tsbg484-1",
            "N": 2048,
            "P": 8,
            "clock_ns": t["clk_ns"],
            "luts": u["luts"],
            "ffs": u["ffs"],
            "bram_tiles": u["bram_tiles"],
            "ramb18_eq": u["ramb18_eq"],
            "dsps": u["dsps"],
            "wns_ns": round(t["wns_ns"], 3),
            "whs_ns": round(t["whs_ns"], 3),
            "est_fmax_mhz": round(t["est_fmax_mhz"], 1),
        })

    out_csv = RESULTS / "v2_p8_2048_comparison.csv"
    with out_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(
            f,
            fieldnames=[
                "core", "part", "N", "P", "clock_ns", "luts", "ffs",
                "bram_tiles", "ramb18_eq", "dsps", "wns_ns", "whs_ns", "est_fmax_mhz",
            ],
        )
        w.writeheader()
        w.writerows(rows)
    return rows


def compute_routed_pr():
    rows = []
    for label, tag, part, n_pts, p_par in [
        ("v2 P=1 N=128 Unscaled (TW=18)", "v2_pr_p1_128", "xc7a35tcpg236-1", 128, 1),
        ("v2 P=8 N=2048 Scaled 1/N (TW=18)", "v2_pr_p8_2048", "xc7a200tsbg484-1", 2048, 8),
    ]:
        u = parse_vivado_util(RPTS / f"{tag}_util.rpt")
        t = parse_vivado_timing(RPTS / f"{tag}_timing.rpt")
        m = parse_vivado_methodology(RPTS / f"{tag}_meth.rpt")
        rows.append({
            "core": label,
            "part": part,
            "N": n_pts,
            "P": p_par,
            "target_clk_ns": round(t["clk_ns"], 3),
            "target_mhz": round(1000.0 / t["clk_ns"], 1),
            "luts": u["luts"],
            "ffs": u["ffs"],
            "bram_tiles": u["bram_tiles"],
            "dsps": u["dsps"],
            "routed_wns_ns": round(t["wns_ns"], 3),
            "routed_whs_ns": round(t["whs_ns"], 3),
            "routed_fmax_mhz": round(t["est_fmax_mhz"], 1),
            "meth_critical": m["meth_critical"],
            "meth_warnings": m["meth_warnings"],
        })

    out_csv = RESULTS / "v2_routed_pr_summary.csv"
    with out_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(
            f,
            fieldnames=[
                "core", "part", "N", "P", "target_clk_ns", "target_mhz", "luts", "ffs",
                "bram_tiles", "dsps", "routed_wns_ns", "routed_whs_ns", "routed_fmax_mhz",
                "meth_critical", "meth_warnings",
            ],
        )
        w.writeheader()
        w.writerows(rows)
    return rows


def plot_accuracy(acc_rows):
    IMG_DIR.mkdir(parents=True, exist_ok=True)
    cores_to_plot = [
        "v2 Unscaled (TW=18)",
        "v2 Unscaled (TW=25)",
        "v2 Scaled 1/N (TW=18)",
        "v1 SSR-DSP3 (3-mult)",
        "Xilinx XFFT v9.1",
        "MATLAB HDL Coder",
    ]
    non_imp = ["single_tone", "multi_tone", "chirp", "noise"]
    colors = ["#1f77b4", "#0d4f8b", "#17becf", "#9467bd", "#ff7f0e", "#2ca02c"]

    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(13.5, 5.2), dpi=150)
    x = np.arange(len(non_imp))
    width = 0.13

    for i, c in enumerate(cores_to_plot):
        sqnrs = [next(r["_sqnr_val"] for r in acc_rows if r["core"] == c and r["frame"] == fn) for fn in non_imp]
        peaks = [next(r["_peak_val"] for r in acc_rows if r["core"] == c and r["frame"] == fn) for fn in non_imp]
        offset = (i - (len(cores_to_plot) - 1) / 2.0) * width
        ax1.bar(x + offset, sqnrs, width, label=c, color=colors[i])
        ax2.bar(x + offset, peaks, width, label=c, color=colors[i])

    ax1.set_title("SQNR Comparison (128-pt, 14-bit Input)")
    ax1.set_ylabel("SQNR (dB)")
    ax1.set_xticks(x)
    ax1.set_xticklabels(["Single Tone", "Multi Tone", "Chirp", "Noise"])
    ax1.set_ylim(0, 125)
    ax1.grid(axis="y", linestyle="--", alpha=0.4)

    ax2.set_title("Max Complex Error (LSB in Output Format)")
    ax2.set_ylabel("Peak Error (LSB, log scale)")
    ax2.set_yscale("log")
    ax2.set_ylim(0.1, 450)
    ax2.set_xticks(x)
    ax2.set_xticklabels(["Single Tone", "Multi Tone", "Chirp", "Noise"])
    ax2.grid(axis="y", linestyle="--", alpha=0.4)
    ax2.legend(fontsize=8, loc="upper left", ncol=2)

    fig.tight_layout()
    fig.savefig(IMG_DIR / "v2_accuracy_comparison.png")
    plt.close(fig)


def plot_hardware(hw_rows):
    IMG_DIR.mkdir(parents=True, exist_ok=True)
    order = [
        "v2 Unscaled (TW=18, P=1)",
        "v2 Scaled 1/N (TW=18, P=1)",
        "v2 Unscaled (TW=25, P=1)",
        "v1 SSR-CORDIC",
        "v1 SSR-DSP3 (3-mult)",
        "Xilinx XFFT v9.1",
        "MATLAB HDL Coder",
    ]
    rows = [next(r for r in hw_rows if r["core"] == name) for name in order]
    labels = [r["core"].replace(" (TW=18, P=1)", "\nTW18").replace(" (TW=25, P=1)", "\nTW25").replace(" (3-mult)", "\n3-mult") for r in rows]

    fig, axes = plt.subplots(1, 3, figsize=(15, 5.0), dpi=150)
    x = np.arange(len(rows))
    bar_colors = ["#1f77b4", "#17becf", "#0d4f8b", "#8c564b", "#9467bd", "#ff7f0e", "#2ca02c"]

    axes[0].bar(x, [r["luts"] for r in rows], color=bar_colors)
    axes[0].set_title("Slice LUTs (Lower is Better)")
    axes[0].set_ylabel("LUTs")
    axes[0].set_xticks(x)
    axes[0].set_xticklabels(labels, rotation=28, ha="right", fontsize=8)
    axes[0].grid(axis="y", linestyle="--", alpha=0.4)

    axes[1].bar(x, [r["dsps"] for r in rows], color=bar_colors)
    axes[1].set_title("DSP48E1 Slices (Lower is Better)")
    axes[1].set_ylabel("DSP48E1")
    axes[1].set_xticks(x)
    axes[1].set_xticklabels(labels, rotation=28, ha="right", fontsize=8)
    axes[1].grid(axis="y", linestyle="--", alpha=0.4)

    axes[2].bar(x, [r["latency_cycles"] for r in rows], color=bar_colors)
    axes[2].set_title("Transform Latency (Cycles, Lower is Better)")
    axes[2].set_ylabel("Clock Cycles")
    axes[2].set_xticks(x)
    axes[2].set_xticklabels(labels, rotation=28, ha="right", fontsize=8)
    axes[2].grid(axis="y", linestyle="--", alpha=0.4)

    fig.tight_layout()
    fig.savefig(IMG_DIR / "v2_hardware_comparison.png")
    plt.close(fig)


def main():
    RESULTS.mkdir(parents=True, exist_ok=True)
    acc = compute_accuracy()
    hw128 = compute_hardware_128()
    hw2048 = compute_hardware_2048()
    pr = compute_routed_pr()
    plot_accuracy(acc)
    plot_hardware(hw128)

    print("=== 128-pt Hardware Comparison ===")
    for r in hw128:
        print(f"{r['core']:28s} | LUT={r['luts']:5d} FF={r['ffs']:5d} BRAM={r['bram_tiles']:4.1f} DSP={r['dsps']:2d} | Fmax={r['est_fmax_mhz']:5.1f} MHz | Lat={r['latency_cycles']:3d} cyc | W={r['out_width_bits']}")
    print("\n=== 2048-pt P=8 Hardware Comparison ===")
    for r in hw2048:
        print(f"{r['core']:32s} | LUT={r['luts']:5d} FF={r['ffs']:5d} BRAM={r['bram_tiles']:4.1f} DSP={r['dsps']:3d} | Fmax={r['est_fmax_mhz']:5.1f} MHz")
    print("\n=== Full P&R Routed Timing ===")
    for r in pr:
        print(f"{r['core']:38s} | Target={r['target_mhz']:5.1f} MHz | WNS={r['routed_wns_ns']:6.3f} ns | WHS={r['routed_whs_ns']:5.3f} ns | Fmax={r['routed_fmax_mhz']:5.1f} MHz | Crit={r['meth_critical']} Warn={r['meth_warnings']}")


if __name__ == "__main__":
    main()
