"""Compare numerical accuracy and Artix-7 hardware metrics across FFT configurations."""
import csv
import sys
import re
from pathlib import Path
import numpy as np
import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"
RESULTS = ROOT / "results"
IMAGES = ROOT / "docs" / "images"
RPT_DIR = BUILD / "synth_reports"

RESULTS.mkdir(parents=True, exist_ok=True)
IMAGES.mkdir(parents=True, exist_ok=True)

FRAMES = ["impulse", "single_tone", "multi_tone", "chirp", "noise"]
CORES = [
    ("ssr_cordic", "SSR-CORDIC (Ours)", "#1f77b4", 22),
    ("ssr_dsp",    "SSR-DSP (Ours)",    "#9467bd", 22),
    ("ssr_dsp3",    "SSR-DSP3 (Ours)",    "#008c91", 22),
    ("xfft",       "Xilinx XFFT v9.1",  "#ff7f0e", 22),
    ("hdl",        "MATLAB HDL Coder",  "#2ca02c", 21),
]
SYNTH_NAMES = {
    "ssr_cordic": "ssr_cordic",
    "ssr_dsp":    "ssr_dsp",
    "ssr_dsp3":    "ssr_dsp3",
    "xfft":       "xilinx_xfft",
    "hdl":        "hdl_coder",
}
LAT_FILES = {
    "ssr_cordic": "ssr_cordic_lat.txt",
    "ssr_dsp":    "ssr_dsp_lat.txt",
    "ssr_dsp3":    "ssr_dsp3_lat.txt",
    "xfft":       "xfft_lat.txt",
    "hdl":        "hdl_lat.txt",
}


def load_frames(name: str) -> np.ndarray:
    arr = np.loadtxt(BUILD / f"{name}.txt")
    assert arr.shape == (640, 2) and np.isfinite(arr).all(), f"Invalid shape in {name}.txt: {arr.shape}"
    return (arr[:, 0] + 1j * arr[:, 1]).reshape(5, 128)


def parse_util_rpt(path: Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="ignore")

    def grab(pattern: str, default: float = 0.0) -> float:
        m = re.search(pattern, txt)
        if not m:
            raise ValueError(f"Missing resource field {pattern} in {path}")
        return float(m.group(1))

    luts = int(round(grab(r"\|\s*Slice LUTs\*?\s*\|\s*([0-9.]+)\s*\|")))
    ffs = int(round(grab(r"\|\s*Slice Registers\s*\|\s*([0-9.]+)\s*\|")))
    bram_tiles = grab(r"\|\s*Block RAM Tile\s*\|\s*([0-9.]+)\s*\|")
    dsps = int(round(grab(r"\|\s*DSPs\s*\|\s*([0-9.]+)\s*\|")))
    return {
        "luts": luts,
        "ffs": ffs,
        "bram_tiles": bram_tiles,
        "ramb18_eq": int(round(bram_tiles * 2.0)),
        "dsps": dsps,
    }


def parse_timing_rpt(path: Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="ignore")
    m = re.search(
        r"WNS\(ns\)\s+TNS\(ns\).*?\n\s*-+\s+-+.*?\n\s*(-?[0-9]+\.[0-9]+)(?:\s+\S+){3}\s+(-?[0-9]+\.[0-9]+)",
        txt,
        re.DOTALL,
    )
    if not m:
        raise ValueError(f"Could not parse WNS from {path}")
    wns = float(m.group(1))
    est_fmax = 1000.0 / (10.0 - wns) if (10.0 - wns) > 0 else float("inf")
    return {"wns_ns": wns, "whs_ns": float(m.group(2)), "est_fmax_mhz": est_fmax}


def main() -> None:
    if "--default-only" in sys.argv:
        base = BUILD / "default_fft"
        metrics = {"part":"xc7a200tsbg484-1", "N":2048, "P":8, "TW_ARCH":0, "clock_ns":10,
                   **parse_util_rpt(base / "util.rpt"), **parse_timing_rpt(base / "timing.rpt")}
        with (RESULTS / "default_ooc.csv").open("w", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=list(metrics))
            writer.writeheader()
            writer.writerow(metrics)
        print(metrics)
        return
    gold = load_frames("gold")
    acc_rows = []
    core_data = {}

    for key, label, color, out_w in CORES:
        y = load_frames(key)
        err = y - gold
        core_data[key] = {"label": label, "color": color, "y": y, "err": err, "out_w": out_w, "metrics": {}}
        for idx, frame in enumerate(FRAMES):
            mse = float(np.mean(np.abs(err[idx]) ** 2))
            sig = float(np.mean(np.abs(gold[idx]) ** 2))
            sqnr = 10.0 * np.log10(sig / mse) if mse > 0 else np.inf
            rms = float(np.sqrt(mse))
            peak = float(np.max(np.abs(err[idx])))
            core_data[key]["metrics"][frame] = (sqnr, rms, peak)
            acc_rows.append((label, frame, sqnr, rms, peak))

    with (RESULTS / "accuracy_metrics.csv").open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["core", "frame", "sqnr_dB", "complex_rms_LSB", "max_complex_error_LSB"])
        w.writerows(acc_rows)

    # -------------------------------------------------------------------------
    # Figure 1: FFT Numerical Accuracy Comparison
    # -------------------------------------------------------------------------
    plt.rcParams.update({"font.size": 9.5, "axes.grid": True, "grid.alpha": 0.28})
    fig, axes = plt.subplots(2, 2, figsize=(13.5, 9.2), layout="constrained")

    # (0,0) Per-bin noise error
    ax = axes[0, 0]
    bins = np.arange(128)
    for key, label, color, _ in CORES:
        ax.plot(bins, np.abs(core_data[key]["err"][4]), label=label, color=color, linewidth=1.35, alpha=0.9)
    ax.set(
        xlabel="Natural-order FFT Bin",
        ylabel="Complex Error Magnitude (LSB)",
        title="Noise Frame (Seed 2025): Per-Bin Complex Error",
        xlim=(0, 127),
    )
    ax.legend(loc="upper right", fontsize=8.5, framealpha=0.9)

    # (0,1) Grouped SQNR across dynamic frames
    ax = axes[0, 1]
    eval_frames = ["single_tone", "multi_tone", "chirp", "noise"]
    frame_labels = ["Single Tone", "Multi-Tone", "Chirp", "White Noise"]
    x_pos = np.arange(len(eval_frames))
    width = 0.165
    for i, (key, label, color, _) in enumerate(CORES):
        vals = [core_data[key]["metrics"][fr][0] for fr in eval_frames]
        bars = ax.bar(x_pos + (i - 2) * width, vals, width, label=label, color=color, alpha=0.92)
        for b, v in zip(bars, vals):
            ax.text(b.get_x() + b.get_width() / 2, v + 1.0, f"{v:.1f}", ha="center", va="bottom", fontsize=7.2, rotation=90)
    ax.set(
        xticks=x_pos,
        xticklabels=frame_labels,
        ylabel="SQNR (dB)",
        title="SQNR vs Double-Precision FFT (128-pt Unscaled)",
        ylim=(0, 148),
    )
    ax.legend(loc="upper right", ncol=3, fontsize=7.6, framealpha=0.95)

    # (1,0) Multi-tone signal & error floor spectrum (dB)
    ax = axes[1, 0]
    ref_mag = np.maximum(np.abs(gold[2]), 1e-6)
    ref_db = 20.0 * np.log10(ref_mag / np.max(ref_mag))
    ax.plot(bins, ref_db, color="#444444", linestyle="--", linewidth=1.0, label="Ideal Signal (dB)", zorder=1)
    for z_ord, (key, label, color, _) in zip(range(2, 2+len(CORES)), reversed(CORES)):
        err_mag = np.maximum(np.abs(core_data[key]["err"][2]), 1e-4)
        err_db = 20.0 * np.log10(err_mag / np.max(ref_mag))
        ax.plot(bins, err_db, color=color, linewidth=1.15, alpha=0.9, label=f"{label} Err", zorder=z_ord)
    ax.set(
        xlabel="FFT Bin",
        ylabel="Magnitude Relative to Peak (dB)",
        title="Multi-Tone (Bins 7, 23, 51, 97): Signal vs Error Floor",
        xlim=(0, 127),
        ylim=(-130, 18),
    )
    ax.legend(loc="upper center", fontsize=7.6, ncol=3, framealpha=0.95)

    # (1,1) Noise error CDF
    ax = axes[1, 1]
    for key, label, color, _ in CORES:
        e_sorted = np.sort(np.abs(core_data[key]["err"][4]))
        cdf = np.arange(1, len(e_sorted) + 1) / len(e_sorted)
        ax.plot(e_sorted, cdf, label=label, color=color, linewidth=1.6)
    ax.set(
        xlabel="Complex Error Magnitude (LSB)",
        ylabel="Cumulative Probability",
        title="Noise Frame Error Magnitude CDF",
        ylim=(0, 1.04),
    )
    ax.legend(loc="lower right", fontsize=8.5, framealpha=0.9)

    fig.suptitle("Config_fft_ip vs Xilinx XFFT v9.1 vs MATLAB R2025a HDL Coder (N=128, 14-bit Signed In)", fontsize=12, fontweight="bold")
    fig.savefig(IMAGES / "accuracy_comparison.png", dpi=180)
    plt.close(fig)

    # -------------------------------------------------------------------------
    for extra in ("ssr_dsp3", "ssr_buffered"):
        if not np.array_equal(load_frames("ssr_dsp"), load_frames(extra)):
            raise ValueError(f"{extra}: output mismatch with four-product reference")
    # Parse Hardware Synthesis Reports & Latency
    # -------------------------------------------------------------------------
    hw_rows = []
    hw_map = {}
    for key, label, color, out_w in CORES:
        sname = SYNTH_NAMES[key]
        util = parse_util_rpt(RPT_DIR / f"{sname}_util.rpt")
        tim = parse_timing_rpt(RPT_DIR / f"{sname}_timing.rpt")
        lat = int((BUILD / LAT_FILES[key]).read_text().strip())
        hw_map[key] = {**util, **tim, "latency": lat, "out_w": out_w, "label": label, "color": color}
        hw_rows.append((
            label, util["luts"], util["ffs"], util["bram_tiles"], util["ramb18_eq"],
            util["dsps"], round(tim["wns_ns"], 3), round(tim["est_fmax_mhz"], 1), lat, out_w, tim["whs_ns"]
        ))

    buf_hw = parse_util_rpt(RPT_DIR / "ssr_buffered_util.rpt")
    buf_tm = parse_timing_rpt(RPT_DIR / "ssr_buffered_timing.rpt")
    buf_lat = int((BUILD / "ssr_buffered_lat.txt").read_text().strip())
    if buf_lat != hw_map["ssr_dsp"]["latency"] + 127:
        raise ValueError("Unexpected frame-buffer latency")
    hw_rows.append(("SSR-DSP3 buffered", buf_hw["luts"], buf_hw["ffs"], buf_hw["bram_tiles"],
                    buf_hw["ramb18_eq"], buf_hw["dsps"], round(buf_tm["wns_ns"],3),
                    round(buf_tm["est_fmax_mhz"],1), buf_lat,22, buf_tm["whs_ns"]))
    with (RESULTS / "hardware_metrics.csv").open("w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["core", "luts", "ffs", "bram_tiles", "ramb18_eq", "dsps", "wns_ns", "est_fmax_mhz", "latency_cycles", "out_width_bits", "whs_ns"])
        w.writerows(hw_rows)

    # Figure 2: Artix-7 Hardware Utilization & Precision-Latency Tradeoff
    # -------------------------------------------------------------------------
    fig2, ax2 = plt.subplots(1, 3, figsize=(14.5, 4.8), layout="constrained")
    short_labels = ["SSR-CORDIC\n(Ours)", "SSR-DSP\n(Ours)", "SSR-DSP3\n(Ours)", "Xilinx\nXFFT v9.1", "MATLAB\nHDL Coder"]
    x_hw = np.arange(len(CORES))

    # (0) LUTs & FFs
    luts = [hw_map[k]["luts"] for k, *_ in CORES]
    ffs = [hw_map[k]["ffs"] for k, *_ in CORES]
    w2 = 0.36
    b1 = ax2[0].bar(x_hw - w2 / 2, luts, w2, label="Slice LUTs", color="#3b75af")
    b2 = ax2[0].bar(x_hw + w2 / 2, ffs, w2, label="Slice Registers (FFs)", color="#8ebad9")
    for b in list(b1) + list(b2):
        h = b.get_height()
        ax2[0].text(b.get_x() + b.get_width() / 2, h + 150, f"{int(h)}", ha="center", va="bottom", fontsize=7.8)
    ax2[0].set(xticks=x_hw, xticklabels=short_labels, ylabel="Count", title="Logic Resources (Artix-7 OOC)")
    ax2[0].margins(y=0.16)
    ax2[0].legend(loc="upper right", fontsize=8.2)

    # (1) DSPs & RAMB18
    dsps = [hw_map[k]["dsps"] for k, *_ in CORES]
    brams = [hw_map[k]["ramb18_eq"] for k, *_ in CORES]
    b3 = ax2[1].bar(x_hw - w2 / 2, dsps, w2, label="DSP48E1 Slices", color="#e07a5f")
    b4 = ax2[1].bar(x_hw + w2 / 2, brams, w2, label="RAMB18 Equivalents", color="#81b29a")
    for b in list(b3) + list(b4):
        h = b.get_height()
        ax2[1].text(b.get_x() + b.get_width() / 2, h + 0.6, f"{int(h)}", ha="center", va="bottom", fontsize=8.2)
    ax2[1].set(xticks=x_hw, xticklabels=short_labels, ylabel="Hard Blocks", title="DSP48E1 & Block RAM (Artix-7 OOC)")
    ax2[1].margins(y=0.18)
    ax2[1].legend(loc="upper right", fontsize=8.2)

    # (2) Noise SQNR vs Latency trade-off
    offsets = {
        "ssr_cordic": (0, -12, "center"),
        "ssr_dsp":    (-35,  4.2, "right"),
        "ssr_dsp3":    (-46, -7, "right"),
        "xfft":       ( 25,  2.5, "left"),
        "hdl":        ( 25,  2.5, "left"),
    }
    for key, label, color, _ in CORES:
        lat = hw_map[key]["latency"]
        sqnr = core_data[key]["metrics"]["noise"][0]
        fmax = hw_map[key]["est_fmax_mhz"]
        ax2[2].scatter(lat, sqnr, s=160, color=color, edgecolors="black", linewidths=0.8, zorder=4)
        dx, dy, ha = offsets[key]
        ax2[2].annotate(
            f"{label}\n{hw_map[key]['dsps']} DSP, ~{fmax:.0f} MHz",
            xy=(lat, sqnr),
            xytext=(lat + dx, sqnr + dy),
            ha=ha,
            fontsize=7.6,
            arrowprops=dict(arrowstyle="->", color="#666666", lw=0.8),
        )
    ax2[2].set(
        xlabel="First-In to First-Out Latency (Cycles)",
        ylabel="Noise Frame SQNR (dB)",
        title="Precision vs Latency Trade-Off (N=128, 1 Sample/Clk)",
        xlim=(0, 1020),
        ylim=(70, 118),
    )

    fig2.suptitle("Vivado 2022.2 Artix-7 (xc7a35tcpg236-1) OOC Synthesis & Architecture Comparison", fontsize=11.5, fontweight="bold")
    fig2.savefig(IMAGES / "hardware_comparison.png", dpi=180)
    plt.close(fig2)

    print("=== ACCURACY METRICS ===")
    for r in acc_rows:
        print(f"{r[0]:20s} | {r[1]:12s} | SQNR={r[2]:7.2f} dB | RMS={r[3]:7.3f} | Peak={r[4]:7.3f}")
    print("\n=== HARDWARE METRICS (xc7a35tcpg236-1) ===")
    for r in hw_rows:
        print(f"{r[0]:20s} | LUT={r[1]:5d} | FF={r[2]:5d} | BRAM18={r[4]:2d} | DSP={r[5]:2d} | WNS={r[6]:6.3f} ns | Fmax={r[7]:5.1f} MHz | Lat={r[8]:4d} cyc")


if __name__ == "__main__":
    main()
