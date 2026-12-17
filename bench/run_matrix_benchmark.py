#!/usr/bin/env python3
"""Full 8-case orthogonal FFT IP benchmark orchestrator.

Stages:
  prepare    : Generate 5-frame vectors, golden FFTs, and MATLAB job manifest.
  ours_sim   : Simulate all Config_fft_ip v2 variants in ModelSim UVM 1.2.
  matlab_gen : Generate all MATLAB R2025a HDL Coder dsphdlxfrm2/FFT cores.
  matlab_sim : Generate tailored SV testbenches and simulate all MATLAB cores in ModelSim.
  xfft       : Simulate and OOC-synthesize all 5 P=1 Vivado XFFT v9.1 cases.
  ooc_synth  : OOC-synthesize all Ours v2 & MATLAB HDL Coder variants in Vivado 2022.2.
  report     : Aggregate accuracy & hardware CSVs + render multi-case comparison chart.
"""
from __future__ import annotations

import argparse
import csv
import math
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

import numpy as np
import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

sys.path.insert(0, str(Path(__file__).resolve().parent))
import matrix_config as mc  # noqa: E402

ROOT = mc.ROOT
MAT_DIR = mc.MATRIX_DIR
RESULTS = ROOT / "results"
IMG_DIR = ROOT / "docs" / "images"

MATLAB_EXE = Path(r"F:\matlab2025a\bin\matlab.exe")
VIVADO_BAT = Path(r"C:\Xilinx\Vivado\2022.2\bin\vivado.bat")
MSIM_BIN = Path(r"C:\modeltech64_10.5\win64")


def run_cmd(cmd: list[str], cwd: Path = ROOT, env: dict | None = None, desc: str = "") -> None:
    print(f"\n>>> [{desc}] {' '.join(cmd)}", flush=True)
    res = subprocess.run(cmd, cwd=str(cwd), env=env)
    if res.returncode != 0:
        raise RuntimeError(f"Command failed ({res.returncode}) in {desc}")


def msim_env() -> dict[str, str]:
    env = os.environ.copy()
    paths = [str(MSIM_BIN)]
    gcc = Path(r"C:\Qt\Tools\mingw730_64\bin")
    if gcc.exists():
        paths.append(str(gcc))
    env["PATH"] = ";".join(paths) + ";" + env.get("PATH", "")
    return env


def stage_prepare() -> None:
    mc.prepare_all()


def stage_ours_sim() -> None:
    first = True
    for c in mc.MATRIX_CASES:
        cdir = MAT_DIR / c["id"]
        in_f = str((cdir / "input.txt").resolve()).replace("\\", "/")
        for o in c["ours"]:
            tag = o["tag"]
            out_f = str((cdir / f"{tag}.txt").resolve()).replace("\\", "/")
            lat_f = str((cdir / f"{tag}_lat.txt").resolve()).replace("\\", "/")
            log_f = str((cdir / f"{tag}_uvm.log").resolve()).replace("\\", "/")
            ps_cmd = [
                "powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                str(ROOT / "scripts" / "run_uvm.ps1"),
                "-TestName", "fft_benchmark_test",
                "-NLog2", str(c["nl"]),
                "-PLog2", str(c["pl"]),
                "-WIn", str(c["win"]),
                "-WFrac", str(c["wfrac"]),
                "-TwW", str(o["tww"]),
                "-OutReorder", str(o["reorder"]),
                "-ScalingMode", str(o["scaling"]),
                "-ExtraPlusArgs", f"+IN_FILE={in_f} +OUT_FILE={out_f} +LAT_FILE={lat_f} +N_FRAMES=5",
                "-LogFile", log_f,
            ]
            if not first:
                ps_cmd.append("-SkipCompile")
            run_cmd(ps_cmd, desc=f"Ours UVM {c['id']}/{tag}")
            first = False


def stage_matlab_gen() -> None:
    m_script = str((ROOT / "bench" / "matlab" / "gen_matrix_hdl.m").resolve()).replace("\\", "/")
    run_cmd(
        [str(MATLAB_EXE), "-batch", f"run('{m_script}')"],
        desc="MATLAB R2025a HDL Coder batch generation",
    )


def find_matlab_hdl_dir(case_dir: Path, tag: str) -> Path:
    base = case_dir / tag
    hits = sorted(base.rglob("hdlfft.v"))
    if not hits:
        raise FileNotFoundError(f"hdlfft.v not found under {base}")
    return hits[0].parent


def parse_matlab_hdl_ports(hdlfft_v: Path, p_lanes: int) -> tuple[int, int, str]:
    txt = hdlfft_v.read_text(encoding="utf-8", errors="ignore")
    if p_lanes == 1:
        m_in = re.search(r"input\s+signed\s+\[(\d+):0\]\s+din_re\b", txt)
        m_out = re.search(r"output\s+signed\s+\[(\d+):0\]\s+dout_re\b\s*;\s*(?://\s*(\S+))?", txt)
    else:
        m_in = re.search(r"input\s+signed\s+\[(\d+):0\]\s+din_re_0\b", txt)
        m_out = re.search(r"output\s+signed\s+\[(\d+):0\]\s+dout_re_0\b\s*;\s*(?://\s*(\S+))?", txt)
    if not m_in or not m_out:
        raise ValueError(f"Could not parse din_re/dout_re widths in {hdlfft_v}")
    win = int(m_in.group(1)) + 1
    wout = int(m_out.group(1)) + 1
    fixdt_note = m_out.group(2) or f"sfix{wout}"
    return win, wout, fixdt_note


def write_matlab_tb(tb_path: Path, n_pts: int, p_lanes: int, win: int, wout: int,
                    in_file: Path, out_file: Path, lat_file: Path) -> None:
    n_beats = n_pts // p_lanes
    total_beats = 5 * n_beats
    in_s = str(in_file.resolve()).replace("\\", "/")
    out_s = str(out_file.resolve()).replace("\\", "/")
    lat_s = str(lat_file.resolve()).replace("\\", "/")

    if p_lanes == 1:
        port_decls = f"""    reg  signed [{win-1}:0] xr = 0, xi = 0;
    wire signed [{wout-1}:0] yr, yi;"""
        dut_inst = """    hdlfft dut (
        .clk(clk), .reset(rst), .clk_enable(1'b1),
        .din_re(xr), .din_im(xi), .vin(vin),
        .ce_out(ce), .dout_re(yr), .dout_im(yi), .vout(v)
    );"""
        drive_body = """            if ($fscanf(f, "%d %d", r, j) != 2) $fatal(1, "EOF");
            xr = r;
            xi = j;"""
        zero_body = "        xr = 0; xi = 0;"
        cap_body = """        if ((^yr === 1'bx) || (^yi === 1'bx)) $fatal(1, "X on MATLAB output");
        $fdisplay(g, "%0d %0d", yr, yi);"""
    else:
        port_decls = f"""    reg  signed [{win-1}:0] xr [0:{p_lanes-1}];
    reg  signed [{win-1}:0] xi [0:{p_lanes-1}];
    wire signed [{wout-1}:0] yr [0:{p_lanes-1}];
    wire signed [{wout-1}:0] yi [0:{p_lanes-1}];"""
        din_re_conns = ", ".join(f".din_re_{l}(xr[{l}])" for l in range(p_lanes))
        din_im_conns = ", ".join(f".din_im_{l}(xi[{l}])" for l in range(p_lanes))
        dout_re_conns = ", ".join(f".dout_re_{l}(yr[{l}])" for l in range(p_lanes))
        dout_im_conns = ", ".join(f".dout_im_{l}(yi[{l}])" for l in range(p_lanes))
        dut_inst = f"""    hdlfft dut (
        .clk(clk), .reset(rst), .clk_enable(1'b1),
        {din_re_conns},
        {din_im_conns},
        .vin(vin), .ce_out(ce),
        {dout_re_conns},
        {dout_im_conns},
        .vout(v)
    );"""
        drive_body = f"""            for (l = 0; l < {p_lanes}; l = l + 1) begin
                if ($fscanf(f, "%d %d", r, j) != 2) $fatal(1, "EOF");
                xr[l] = r;
                xi[l] = j;
            end"""
        zero_body = f"        for (l = 0; l < {p_lanes}; l = l + 1) begin xr[l] = 0; xi[l] = 0; end"
        cap_body = f"""        for (l = 0; l < {p_lanes}; l = l + 1) begin
            if ((^yr[l] === 1'bx) || (^yi[l] === 1'bx)) $fatal(1, "X on MATLAB output lane %0d", l);
            $fdisplay(g, "%0d %0d", yr[l], yi[l]);
        end"""

    sv = f"""`timescale 1ns/1ps
module hdl_matrix_tb;
    bit clk = 0, rst = 1, vin = 0;
    always #5 clk = ~clk;

{port_decls}
    wire ce, v;

{dut_inst}

    integer f, g, lf, r, j, i, l;
    integer out_beats = 0, cyc = 0, first_in_cyc = -1, first_out_cyc = -1;

    always @(posedge clk) cyc <= cyc + 1;

    initial begin
        f = $fopen("{in_s}", "r");
        g = $fopen("{out_s}", "w");
        if (!f || !g) $fatal(1, "Cannot open MATLAB I/O files");

{zero_body}
        repeat (6) @(negedge clk);
        rst = 0;
        for (i = 0; i < {total_beats}; i = i + 1) begin
{drive_body}
            vin = 1;
            if (first_in_cyc < 0) first_in_cyc = cyc + 1;
            @(negedge clk);
        end
        vin = 0;
{zero_body}
        $fclose(f);

        while (out_beats < {total_beats}) begin
            @(negedge clk);
            if (cyc > {total_beats * 6 + 30000})
                $fatal(1, "MATLAB TB timeout: got %0d/%0d beats", out_beats, {total_beats});
        end
        $fclose(g);
        lf = $fopen("{lat_s}", "w");
        if (lf) begin
            $fdisplay(lf, "%0d", first_out_cyc - first_in_cyc);
            $fclose(lf);
        end
        $display("MATLAB_SIM_PASS N=%0d P=%0d beats=%0d lat=%0d", {n_pts}, {p_lanes}, out_beats, first_out_cyc - first_in_cyc);
        $finish;
    end

    always @(posedge clk) if (!rst && ce && v) begin
        if (first_out_cyc < 0) first_out_cyc = cyc;
{cap_body}
        out_beats = out_beats + 1;
    end
endmodule
"""
    tb_path.write_text(sv, encoding="utf-8")


def stage_matlab_sim() -> None:
    env = msim_env()
    for c in mc.MATRIX_CASES:
        cdir = MAT_DIR / c["id"]
        n_pts = 1 << c["nl"]
        p_lanes = 1 << c["pl"]
        for m in c["matlab"]:
            tag = m["tag"]
            hdl_dir = find_matlab_hdl_dir(cdir, tag)
            win, wout, fixdt_note = parse_matlab_hdl_ports(hdl_dir / "hdlfft.v", p_lanes)
            assert win == c["win"], f"MATLAB input width mismatch {win} != {c['win']}"
            (cdir / f"{tag}_meta.txt").write_text(f"{wout} {fixdt_note}\n", encoding="utf-8")

            tb_path = cdir / f"{tag}_tb.sv"
            write_matlab_tb(
                tb_path, n_pts, p_lanes, win, wout,
                cdir / "input.txt", cdir / f"{tag}.txt", cdir / f"{tag}_lat.txt",
            )

            work_name = f"{tag}_work"
            work_dir = cdir / work_name
            if work_dir.exists():
                shutil.rmtree(work_dir)
            vfiles = sorted(str(p) for p in hdl_dir.glob("*.v"))
            run_cmd([str(MSIM_BIN / "vlib.exe"), work_name], cwd=cdir, env=env, desc=f"vlib {c['id']}/{tag}")
            run_cmd(
                [str(MSIM_BIN / "vlog.exe"), "-quiet", "-work", work_name] + vfiles + [str(tb_path)],
                cwd=cdir, env=env, desc=f"vlog {c['id']}/{tag}",
            )
            run_cmd(
                [str(MSIM_BIN / "vsim.exe"), "-c", "-lib", work_name, "hdl_matrix_tb", "-do", "run -all; quit -f"],
                cwd=cdir, env=env, desc=f"vsim {c['id']}/{tag}",
            )
            print(f"    -> MATLAB {c['id']}/{tag}: out_w={wout} ({fixdt_note})", flush=True)


def stage_xfft() -> None:
    run_cmd(
        [
            str(VIVADO_BAT), "-mode", "batch", "-nojournal",
            "-log", str(MAT_DIR / "vivado_matrix_xfft.log"),
            "-source", str(ROOT / "bench" / "vivado" / "matrix_xfft_sim_synth.tcl"),
        ],
        desc="Vivado XFFT v9.1 simulation + OOC synthesis (5 P=1 cases)",
    )


def stage_ooc_synth() -> None:
    jobs = []
    for c in mc.MATRIX_CASES:
        cdir = MAT_DIR / c["id"]
        for o in c["ours"]:
            jobs.append({
                "kind": "ours", "cid": c["id"], "tag": o["tag"], "part": c["part"],
                "nl": c["nl"], "pl": c["pl"], "win": c["win"], "wfrac": c["wfrac"],
                "tww": o["tww"], "reorder": o["reorder"], "scaling": o["scaling"],
                "src_dir": "",
            })
        for m in c["matlab"]:
            hdl_dir = find_matlab_hdl_dir(cdir, m["tag"])
            jobs.append({
                "kind": "matlab", "cid": c["id"], "tag": m["tag"], "part": c["part"],
                "nl": c["nl"], "pl": c["pl"], "win": c["win"], "wfrac": 0,
                "tww": 0, "reorder": m["reorder"], "scaling": m["scaling"],
                "src_dir": str(hdl_dir.resolve()).replace("\\", "/"),
            })

    jobs_csv = MAT_DIR / "synth_jobs.csv"
    with jobs_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(
            f,
            fieldnames=["kind", "cid", "tag", "part", "nl", "pl", "win", "wfrac", "tww", "reorder", "scaling", "src_dir"],
        )
        w.writeheader()
        w.writerows(jobs)

    run_cmd(
        [
            str(VIVADO_BAT), "-mode", "batch", "-nojournal",
            "-log", str(MAT_DIR / "vivado_matrix_ooc.log"),
            "-source", str(ROOT / "bench" / "vivado" / "matrix_synth_ooc.tcl"),
        ],
        desc=f"Vivado OOC synthesis ({len(jobs)} Ours + MATLAB variants)",
    )


def bitrev(idx: int, bits: int) -> int:
    r = 0
    for b in range(bits):
        if (idx >> b) & 1:
            r |= 1 << (bits - 1 - b)
    return r


def load_complex_frames(path: Path, n_pts: int, n_frames: int = 5) -> np.ndarray:
    vals = []
    with path.open("r", encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if not s:
                continue
            p = s.split()
            vals.append(complex(float(p[0]), float(p[1])))
    arr = np.array(vals, dtype=np.complex128)
    expected = n_pts * n_frames
    if len(arr) != expected:
        raise ValueError(f"{path}: expected {expected} complex lines, got {len(arr)}")
    return arr.reshape((n_frames, n_pts))


def reorder_bitrev_to_natural(frames: np.ndarray, nl: int) -> np.ndarray:
    n_pts = 1 << nl
    out = np.zeros_like(frames)
    perm = [bitrev(i, nl) for i in range(n_pts)]
    for f_idx in range(frames.shape[0]):
        for i in range(n_pts):
            out[f_idx, perm[i]] = frames[f_idx, i]
    return out


def parse_vivado_util(path: Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="ignore")

    def grab_int(label: str) -> int:
        m = re.search(rf"\|\s*{re.escape(label)}\s*\|\s*(\d+)\s*\|", txt)
        return int(m.group(1)) if m else 0

    def grab_float(label: str) -> float:
        m = re.search(rf"\|\s*{re.escape(label)}\s*\|\s*([\d.]+)\s*\|", txt)
        return float(m.group(1)) if m else 0.0

    luts = grab_int("Slice LUTs*") or grab_int("Slice LUTs")
    ffs = grab_int("Register as Flip Flop") or grab_int("Slice Registers")
    bram_tiles = grab_float("Block RAM Tile")
    dsps = grab_int("DSPs")
    return {
        "luts": luts,
        "ffs": ffs,
        "bram_tiles": bram_tiles,
        "ramb18_eq": int(round(bram_tiles * 2.0)),
        "dsps": dsps,
    }


def parse_vivado_timing(path: Path) -> dict:
    txt = path.read_text(encoding="utf-8", errors="ignore")
    m_clk = re.search(r"(?:aclk|clk)\s+\{[^}]+\}\s+([\d.]+)\s+([\d.]+)", txt)
    clk_ns = float(m_clk.group(1)) if m_clk else 10.0
    m_sum = re.search(
        r"WNS\(ns\).*?\n\s*-+.*?\n\s*([-\d.]+)\s+[-\d.]+\s+\d+\s+\d+\s+([-\d.]+)",
        txt, re.MULTILINE,
    )
    wns = float(m_sum.group(1)) if m_sum else 0.0
    whs = float(m_sum.group(2)) if m_sum else 0.0
    eff = clk_ns - wns
    fmax = 1000.0 / eff if eff > 0.0 else 0.0
    return {"clk_ns": clk_ns, "wns_ns": wns, "whs_ns": whs, "est_fmax_mhz": fmax}


def parse_matlab_frac_scale(fixdt_note: str) -> float:
    # MATLAB sfixW_EnK represents value * 2^(-K), so integer LSB is 2^(-K).
    # For Normalize='on' on fixdt(1,W,0), check if MATLAB emits sfixW_EnK or sfixW.
    m = re.search(r"_En(\d+)$", fixdt_note)
    if m:
        return float(1 << int(m.group(1)))
    m2 = re.search(r"_E(\d+)$", fixdt_note)
    if m2:
        return 1.0 / float(1 << int(m2.group(1)))
    return 1.0


def eval_accuracy(dut_frames: np.ndarray, gold_frames: np.ndarray, scale: float) -> list[dict]:
    ref = gold_frames * scale
    out = []
    for f_idx, fname in enumerate(mc.FRAME_NAMES):
        err = dut_frames[f_idx] - ref[f_idx]
        sig_pow = float(np.sum(np.abs(ref[f_idx]) ** 2))
        err_pow = float(np.sum(np.abs(err) ** 2))
        rms = float(np.sqrt(np.mean(np.abs(err) ** 2)))
        peak = float(np.max(np.abs(err)))
        sqnr = math.inf if err_pow == 0.0 else 10.0 * math.log10(sig_pow / err_pow)
        out.append({
            "frame": fname, "sqnr_db": sqnr, "rms_lsb": rms, "peak_lsb": peak,
        })
    return out


def stage_report() -> None:
    RESULTS.mkdir(parents=True, exist_ok=True)
    IMG_DIR.mkdir(parents=True, exist_ok=True)

    summary_rows = []
    acc_detail_rows = []

    for c in mc.MATRIX_CASES:
        cdir = MAT_DIR / c["id"]
        n_pts = 1 << c["nl"]
        p_lanes = 1 << c["pl"]
        gold = load_complex_frames(cdir / "gold.txt", n_pts)

        entries = []
        for o in c["ours"]:
            wo = (c["win"] + 1) if o["scaling"] else (c["win"] + 1 + c["nl"])
            entries.append({
                "vendor": "Ours v2", "tag": o["tag"], "label": o["label"],
                "scaling": o["scaling"], "reorder": o["reorder"], "out_w": wo,
                "is_bitrev_raw": False,  # scoreboard already decodes to natural order
                "scale": (1.0 / n_pts) if o["scaling"] else 1.0,
                "fixdt": f"sfix{wo}",
            })
        if c["xfft"] is not None:
            x = c["xfft"]
            entries.append({
                "vendor": "Vivado XFFT v9.1", "tag": x["tag"], "label": x["label"],
                "scaling": x["scaling"], "reorder": x["reorder"], "out_w": x["out_w"],
                "is_bitrev_raw": (x["reorder"] == 0),
                "scale": (1.0 / n_pts) if x["scaling"] else 1.0,
                "fixdt": f"sfix{x['out_w']}",
            })
        for m in c["matlab"]:
            meta_txt = (cdir / f"{m['tag']}_meta.txt").read_text(encoding="utf-8").strip().split()
            out_w = int(meta_txt[0])
            fixdt = meta_txt[1] if len(meta_txt) > 1 else f"sfix{out_w}"
            # If MATLAB emits EnK fractional bits, integer output = real_val * 2^K
            lsb_mult = parse_matlab_frac_scale(fixdt)
            base_scale = (1.0 / n_pts) if m["scaling"] else 1.0
            entries.append({
                "vendor": "MATLAB HDL Coder", "tag": m["tag"], "label": m["label"],
                "scaling": m["scaling"], "reorder": m["reorder"], "out_w": out_w,
                "is_bitrev_raw": (m["reorder"] == 0),
                "scale": base_scale * lsb_mult,
                "fixdt": fixdt,
            })

        for e in entries:
            tag = e["tag"]
            dut = load_complex_frames(cdir / f"{tag}.txt", n_pts)
            if e["is_bitrev_raw"]:
                dut = reorder_bitrev_to_natural(dut, c["nl"])

            metrics = eval_accuracy(dut, gold, e["scale"])
            # Sanity check: ensure no bin-ordering or scale mismatch went unnoticed
            st_sqnr = metrics[1]["sqnr_db"]
            if st_sqnr < 35.0:
                raise AssertionError(
                    f"Suspiciously low single-tone SQNR ({st_sqnr:.2f} dB) on {c['id']}/{tag} "
                    f"(fixdt={e['fixdt']}, scale={e['scale']}, bitrev={e['is_bitrev_raw']})"
                )

            u = parse_vivado_util(cdir / f"{tag}_util.rpt")
            t = parse_vivado_timing(cdir / f"{tag}_timing.rpt")
            lat = int((cdir / f"{tag}_lat.txt").read_text(encoding="utf-8").strip().splitlines()[0])

            m_by = {m_r["frame"]: m_r for m_r in metrics}
            summary_rows.append({
                "case_id": c["id"],
                "case_label": c["label"],
                "N": n_pts,
                "P": p_lanes,
                "W_IN": c["win"],
                "scaling": "Scaled 1/N" if e["scaling"] else "Unscaled",
                "output_order": "Natural" if e["reorder"] else ("BitRev" if e["vendor"] != "Ours v2" else "Native"),
                "part": c["part"],
                "vendor": e["vendor"],
                "core": e["label"],
                "out_width": e["out_w"],
                "fixdt": e["fixdt"],
                "luts": u["luts"],
                "ffs": u["ffs"],
                "bram_tiles": u["bram_tiles"],
                "ramb18_eq": u["ramb18_eq"],
                "dsps": u["dsps"],
                "wns_ns": round(t["wns_ns"], 3),
                "whs_ns": round(t["whs_ns"], 3),
                "est_fmax_mhz": round(t["est_fmax_mhz"], 1),
                "latency_cycles": lat,
                "sqnr_singletone_db": round(m_by["single_tone"]["sqnr_db"], 2),
                "sqnr_multitone_db": round(m_by["multi_tone"]["sqnr_db"], 2),
                "sqnr_chirp_db": round(m_by["chirp"]["sqnr_db"], 2),
                "sqnr_noise_db": round(m_by["noise"]["sqnr_db"], 2),
                "noise_rms_lsb": round(m_by["noise"]["rms_lsb"], 3),
                "noise_peak_lsb": round(m_by["noise"]["peak_lsb"], 3),
            })

            for m_r in metrics:
                acc_detail_rows.append({
                    "case_id": c["id"],
                    "N": n_pts,
                    "P": p_lanes,
                    "W_IN": c["win"],
                    "scaling": "Scaled 1/N" if e["scaling"] else "Unscaled",
                    "core": e["label"],
                    "frame": m_r["frame"],
                    "sqnr_db": "inf" if math.isinf(m_r["sqnr_db"]) else f"{m_r['sqnr_db']:.4f}",
                    "rms_lsb": f"{m_r['rms_lsb']:.6f}",
                    "peak_lsb": f"{m_r['peak_lsb']:.6f}",
                })

    sum_csv = RESULTS / "full_matrix_benchmark.csv"
    with sum_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(summary_rows[0].keys()))
        w.writeheader()
        w.writerows(summary_rows)

    acc_csv = RESULTS / "full_matrix_accuracy.csv"
    with acc_csv.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=list(acc_detail_rows[0].keys()))
        w.writeheader()
        w.writerows(acc_detail_rows)

    # Render clean multi-case visual chart (P=1 5-case DSP/LUT/Noise SQNR + P=2/4/8 comparison)
    plot_matrix(summary_rows)

    print("\n================ FULL 8-CASE MATRIX BENCHMARK SUMMARY ================")
    cur_cid = None
    for r in summary_rows:
        if r["case_id"] != cur_cid:
            cur_cid = r["case_id"]
            print(f"\n--- {r['case_id']} ({r['case_label']}, {r['part']}) ---")
        print(
            f"  {r['core']:38s} | LUT={r['luts']:6d} FF={r['ffs']:6d} BRAM={r['bram_tiles']:4.1f} DSP={r['dsps']:3d} "
            f"| Fmax={r['est_fmax_mhz']:5.1f} MHz | Lat={r['latency_cycles']:4d} "
            f"| NoiseSQNR={r['sqnr_noise_db']:6.2f} dB (RMS={r['noise_rms_lsb']:.3f}, Peak={r['noise_peak_lsb']:.3f})"
        )
    print(f"\nWrote {sum_csv} and {acc_csv}")


def plot_matrix(rows: list[dict]) -> None:
    p1_ids = [
        ("c01_n128_p1_w14_u_r1", "128 P1\nUnsc Nat"),
        ("c02_n128_p1_w14_s_r1", "128 P1\nScl Nat"),
        ("c03_n128_p1_w14_u_r0", "128 P1\nUnsc BR"),
        ("c04_n1024_p1_w16_u_r1", "1024 P1\n16b Unsc"),
        ("c05_n2048_p1_w14_s_r1", "2048 P1\n14b Scl"),
    ]
    multi_specs = [
        ("c06_n256_p2_w14_u", "Unscaled", "256 P2\nUnsc"),
        ("c07_n512_p4_w16_s", "Scaled 1/N", "512 P4\n16b Scl"),
        ("c08_n2048_p8_w14", "Unscaled", "2048 P8\nUnsc"),
        ("c08_n2048_p8_w14", "Scaled 1/N", "2048 P8\nScl"),
    ]

    def pick(cid: str, vendor: str, scaling: str | None = None, prefer_native: bool = False) -> dict:
        cands = [r for r in rows if r["case_id"] == cid and r["vendor"] == vendor]
        if scaling is not None:
            cands = [r for r in cands if r["scaling"] == scaling]
        if prefer_native:
            nat = [r for r in cands if r["output_order"] == "Native"]
            if nat:
                return nat[0]
        return cands[0]

    fig, axes = plt.subplots(2, 3, figsize=(16, 9.2), dpi=150)

    # Top row: P=1 (5 cases) — DSPs, Latency, Noise SQNR
    x1 = np.arange(len(p1_ids))
    w = 0.25
    v_list = [("Ours v2", "#1f77b4"), ("Vivado XFFT v9.1", "#ff7f0e"), ("MATLAB HDL Coder", "#2ca02c")]
    for idx, (vend, col) in enumerate(v_list):
        off = (idx - 1) * w
        dsps = [pick(cid, vend)["dsps"] for cid, _ in p1_ids]
        lats = [pick(cid, vend)["latency_cycles"] for cid, _ in p1_ids]
        sqnr = [pick(cid, vend)["sqnr_noise_db"] for cid, _ in p1_ids]
        axes[0, 0].bar(x1 + off, dsps, w, label=vend, color=col)
        axes[0, 1].bar(x1 + off, lats, w, label=vend, color=col)
        axes[0, 2].bar(x1 + off, sqnr, w, label=vend, color=col)

    for ax, title, ylabel in [
        (axes[0, 0], "P=1 DSP48E1 Count (Lower is Better)", "DSP48E1"),
        (axes[0, 1], "P=1 Transform Latency (Lower is Better)", "Clock Cycles"),
        (axes[0, 2], "P=1 Noise SQNR (Higher is Better)", "SQNR (dB)"),
    ]:
        ax.set_title(title)
        ax.set_ylabel(ylabel)
        ax.set_xticks(x1)
        ax.set_xticklabels([lbl for _, lbl in p1_ids], fontsize=8.5)
        ax.grid(axis="y", linestyle="--", alpha=0.4)
    axes[0, 0].legend(fontsize=8.5)

    # Bottom row: P=2, 4, 8 (4 sub-scenarios) — LUTs, DSPs, Noise SQNR (Ours Natural, Ours Native, MATLAB BitRev)
    x2 = np.arange(len(multi_specs))
    m_series = [
        ("Ours v2 (Natural)", "#1f77b4", lambda cid, scl: pick(cid, "Ours v2", scl, False)),
        ("Ours v2 (Native)",  "#17becf", lambda cid, scl: pick(cid, "Ours v2", scl, True)),
        ("MATLAB (BitRev)",   "#2ca02c", lambda cid, scl: pick(cid, "MATLAB HDL Coder", scl, False)),
    ]
    for idx, (lbl, col, fn) in enumerate(m_series):
        off = (idx - 1) * w
        luts = [fn(cid, scl)["luts"] for cid, scl, _ in multi_specs]
        dsps = [fn(cid, scl)["dsps"] for cid, scl, _ in multi_specs]
        sqnr = [fn(cid, scl)["sqnr_noise_db"] for cid, scl, _ in multi_specs]
        axes[1, 0].bar(x2 + off, luts, w, label=lbl, color=col)
        axes[1, 1].bar(x2 + off, dsps, w, label=lbl, color=col)
        axes[1, 2].bar(x2 + off, sqnr, w, label=lbl, color=col)

    for ax, title, ylabel in [
        (axes[1, 0], "P=2/4/8 Slice LUTs (Lower is Better)", "LUTs"),
        (axes[1, 1], "P=2/4/8 DSP48E1 Count (Lower is Better)", "DSP48E1"),
        (axes[1, 2], "P=2/4/8 Noise SQNR (Higher is Better)", "SQNR (dB)"),
    ]:
        ax.set_title(title)
        ax.set_ylabel(ylabel)
        ax.set_xticks(x2)
        ax.set_xticklabels([lbl for _, _, lbl in multi_specs], fontsize=8.5)
        ax.grid(axis="y", linestyle="--", alpha=0.4)
    axes[1, 0].legend(fontsize=8.5)

    fig.suptitle("Config_fft_ip v2 vs Vivado XFFT v9.1 vs MATLAB R2025a HDL Coder (8-Case Orthogonal Matrix)", fontsize=12)
    fig.tight_layout()
    fig.savefig(IMG_DIR / "v2_full_matrix_comparison.png")
    plt.close(fig)


def main() -> None:
    all_stages = ["prepare", "ours_sim", "matlab_gen", "matlab_sim", "xfft", "ooc_synth", "report"]
    ap = argparse.ArgumentParser()
    ap.add_argument("--stages", default=",".join(all_stages),
                    help=f"Comma-separated subset of: {','.join(all_stages)}")
    args = ap.parse_args()
    selected = [s.strip() for s in args.stages.split(",") if s.strip()]

    dispatch = {
        "prepare": stage_prepare,
        "ours_sim": stage_ours_sim,
        "matlab_gen": stage_matlab_gen,
        "matlab_sim": stage_matlab_sim,
        "xfft": stage_xfft,
        "ooc_synth": stage_ooc_synth,
        "report": stage_report,
    }
    for s in selected:
        if s not in dispatch:
            raise ValueError(f"Unknown stage '{s}'")
        dispatch[s]()


if __name__ == "__main__":
    main()
