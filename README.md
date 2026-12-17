# Config_fft_ip (v2)

[![RTL CI (Icarus Verilog)](https://github.com/e-laniakea/Config_fft_ip/actions/workflows/ci.yml/badge.svg)](https://github.com/e-laniakea/Config_fft_ip/actions/workflows/ci.yml)

[English](README.md) · [中文](README_CN.md) · [Architecture](docs/ARCHITECTURE.md) · [Timing Diagrams (8×WaveDrom)](docs/TIMING_DIAGRAMS.md) · [Changelog](CHANGELOG.md) · [Contributing](CONTRIBUTING.md) · [MIT](LICENSE)

Synthesizable, dual-scaling fixed-point streaming FFT/IFFT IP in pure Verilog-2001 for `N = 128..2048` points and `P = 1, 2, 4, 8` complex samples/clock behind a standard byte-aligned AMBA AXI4-Stream interface (`fft_axis_top`).

Rebuilt in `v2` with a lean dual-engine architecture: dedicated continuous-flow **Radix-$2^2$ SDF** for `P = 1` and **Mixed-Radix SSR MDC** for `P = 2, 4, 8`, pure **3-multiplier DSP48** + 0-DSP $W_4$/$W_8$ twiddle units (CORDIC, 4-multiplier, and internal frame-buffer bloat removed), single symmetric static quarter-wave ROM (`scripts/gen_twiddle_rom.py`), and selectable **Unscaled** (`SCALING_MODE=0`) or **Block-Scaled $1/N$** (`SCALING_MODE=1`) datapaths.

## Architecture & Highlights

- **Dual Compute Engines behind One Lean AXI4-Stream Top (`fft_axis_top.v`)**:
  - `P = 1` (`fft_r22sdf_core.v`): Single-stream Radix-$2^2$ SDF core with 1-cycle registered LUTRAM / 2-cycle BRAM `DO_REG` delay lines, arbitrary inter-frame gaps with zero $N$-cycle stalls, and a 296-cycle end-to-end transform latency at 128 points.
  - `P = 2, 4, 8` (`fft_ssr_core.v`): Mixed-radix DIF SSR MDC with inlined AAGU/circular-shift stage (`fft_stage.v`), 1-adder-per-stage pipelined radix-2/4/8 butterflies (`fft_bf.v`), lookahead stage control (`fft_ctrl.v`), and optional natural-order ping-pong BRAM reorder (`fft_reorder.v`).
- **Pure 3-Multiplier DSP48 & Single Symmetric Static Quarter-Wave ROM**:
  - All `NB >= 4` twiddles use 8-cycle 3-multiplier DSP48 rotators (`fft_cmult.v`, `P1=(x-y)C, P2=y(C-S), P3=x(C+S)`) reading static integer tables from [`rtl/include/fft_tw_rom.vh`](rtl/include/fft_tw_rom.vh) (single 512-entry 38-frac-bit master cosine table with exact sine symmetry; `TW_W=18` default fits single 18-bit DSP48E1 B-port, `TW_W=25` for wide/long high-precision configs).
  - All `NB <= 2` ($W_4$) and `NB == 3` ($W_8$) stages are DSP-free (`fft_csd_w8` uses balanced CSD shift-add with convergent rounding).
- **Zero Combinational AXI4-Stream Paths & Fixed Byte Alignment**:
  - `s_axis_tdata` and `m_axis_tdata` are strictly padded to 8-bit byte multiples (zero-padded MSBs on output) for direct Vivado IP Integrator / AXI DMA / AXI-Stream Interconnect plug-in.
  - 2-entry input skid buffer + 16-deep FWFT output elastic FIFO (`prog_full_q >= 10` driving registered `core_ce_q`) isolate `m_axis_tready`, `core_ce_q`, and `s_axis_tready`. Complete-frame buffering, when needed, belongs in an external standard AXI4-Stream Packet FIFO.
- **Unbiased Fixed-Point Arithmetic**:
  - Half-to-even convergent rounding everywhere, no `W_IN > 14` accuracy cliff, selectable full-precision `Unscaled` (`WO = W_IN + 1 + N_LOG2`) or `1/N Block-Scaled` (`WO = W_IN + 1`).

## Parameters (`fft_axis_top`)

| Parameter | Default | Range / Meaning |
|---|---:|---|
| `N_LOG2` | 11 | `7..11`, transform length `N = 2^N_LOG2` (`128..2048`) |
| `P_LOG2` | 3 | `0..3`, parallel lanes `P = 2^P_LOG2` (`1, 2, 4, 8`) |
| `W_IN` | 14 | `8..24`, signed two's-complement input width |
| `W_FRAC` | 4 | `0..6`, intermediate fractional guard bits |
| `TW_W` | 18 | `8..25`, twiddle width (`18` = 18-bit DSP48E1 B-port, `25` = high-precision) |
| `BAW` | 7 | Depth `>= 2^BAW` infers Block RAM (`DO_REG`); smaller memories use LUTRAM |
| `OUT_REORDER` | 1 | `1`: natural-order output, `0`: native bit/digit-reversed order |
| `SCALING_MODE` | 0 | `0`: unscaled (`WO = W_IN + 1 + N_LOG2`), `1`: `1/N` block-scaled (`WO = W_IN + 1`) |

> Ports: synchronous active-low `aresetn` on `aclk`; byte-aligned `s_axis_tdata`/`m_axis_tdata` with lane `l` packed at `[2*W*l +: 2*W] = {im, re}`; beat-0 `s_axis_tuser` selects FFT (`0`) or IFFT (`1`) and propagates to `m_axis_tuser`; `err_tlast` pulses for 1 cycle on `s_axis_tlast` framing errors.

## Repository Layout

```text
Config_fft_ip/
├── rtl/
│   ├── include/          # fft_plan.vh, fft_tw_rom.vh (single symmetric 512-entry ROM)
│   ├── fft_axis_top.v    # Lean standard AXI4-Stream wrapper (2-entry skid + 16-deep FWFT FIFO)
│   ├── fft_r22sdf_core.v # Dedicated P=1 Radix-2^2 SDF core
│   ├── fft_ssr_core.v    # Mixed-radix P=2,4,8 SSR MDC core
│   ├── fft_stage.v       # Inlined AAGU + RCS/LCS + READ_FIRST SP banks
│   ├── fft_bf.v          # Pipelined R=1/2/3 butterflies + balanced CSD W8 + convergent rounding
│   ├── fft_cmult.v       # 8-cycle 3-multiplier DSP48 complex rotator
│   ├── fft_twiddle.v     # Shared dual-port ROM pool & 0-DSP W4/W8 twiddle unit
│   ├── fft_reorder.v     # Natural-order ping-pong BRAM output buffer
│   ├── fft_ctrl.v        # Lookahead SSR stage & counter controller
│   └── fft_mem.v         # Parameterized SP / SDP BRAM (DO_REG) & LUTRAM primitives
├── tb/
│   ├── oss/              # Zero-license pure Verilog-2001 Icarus Verilog self-checking TB
│   └── ...               # Modular UVM 1.2 suite + SVA + dual-track reference + cross coverage
├── bench/                # Vivado 2022.2 OOC/P&R, MATLAB R2025a & 8-case orthogonal matrix runner
├── scripts/              # ROM gen/check, OSS Icarus runner, WaveDrom renderer, UVM & bench scripts
├── results/              # Icarus & UVM summaries, full-matrix CSV reports, routed P&R signoff
├── docs/
│   ├── ARCHITECTURE*.md  # Bilingual architecture, arithmetic, latency & integration guides
│   ├── TIMING_DIAGRAMS*.md # Bilingual interface timing guide (8 cycle-accurate WaveDrom SVGs)
│   ├── timing/           # WaveJSON sources and offline-rendered standalone SVGs
│   └── images/           # Benchmark plots
├── .github/workflows/    # GitHub Actions CI (Icarus Verilog 14-config regression + ROM check)
├── CHANGELOG.md          # v1 -> v2 evolution and breaking changes
└── CONTRIBUTING.md       # Contributor guidelines & verification checklist
```

## Full 8-Case Orthogonal Benchmark Matrix (v2 vs. Vivado XFFT v9.1 vs. MATLAB R2025a HDL Coder)

To compare across every major configuration axis (`N = 128..2048`, `P = 1, 2, 4, 8`, `W_IN = 14/16`, Unscaled vs. $1/N$ Scaled, Natural vs. Bit-Reversed output), an **8-case orthogonal matrix (29 core variants)** is evaluated under identical 5-frame signed complex vectors (`impulse`, `single_tone`, `multi_tone`, `chirp`, `noise`) and Vivado 2022.2 100 MHz OOC synthesis ([`results/full_matrix_benchmark.csv`](results/full_matrix_benchmark.csv), per-frame accuracy in [`results/full_matrix_accuracy.csv`](results/full_matrix_accuracy.csv)).

> Tool capability notes: Vivado XFFT v9.1 (`pipelined_streaming_io`) natively supports **`P = 1` only**; MATLAB R2025a `dsphdlxfrm2/FFT` supports `P = 1, 2, 4, 8`, but in `P > 1` vector mode `BitReversedOutputV` is read-only `true` (**bit-reversed output only**). For `P > 1`, we report our IP with both **Natural order (`OUT_REORDER=1`)** and **Native order (`OUT_REORDER=0`, apples-to-apples hardware match to MATLAB BitRev)**.

### 1. Single-Stream `P = 1` Matrix (`xc7a35tcpg236-1`, OOC 100 MHz)

| Case | Core | LUTs | FFs | BRAM | DSP48E1 | Est. Fmax (MHz) | Latency (cycles) | Out W | Noise SQNR (dB) | Noise RMS / Peak (LSB) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **c01** `N=128` 14b Unscaled Natural | **Ours v2 (`TW=18`)** | 2626 | **2389** | 1.0 | **6** | 202.3 | **296** | 22 | **100.09** | 0.742 / 1.584 |
| | **Ours v2 (`TW=25`)** | 2707 | 2574 | 1.0 | 12 | 198.5 | **296** | 22 | **105.17** | **0.413 / 0.740** |
| | Vivado XFFT v9.1 (`TW=24`) | **1914** | 3395 | 1.0 | 16 | **280.6** | 363 | 22 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder | 2286 | 4225 | 1.0 | 12 | 226.3 | 306 | 21 | 77.02 | 10.558 / 29.326 |
| **c02** `N=128` 14b Scaled $1/N$ Natural | **Ours v2 Scaled (`TW=18`)** | 2306 | **2071** | **0.5** | **6** | 202.1 | **296** | 15 | **62.20** | **0.454 / 0.805** |
| | Vivado XFFT v9.1 Scaled (`TW=24`) | **1626** | 2626 | **0.5** | 12 | **280.6** | 356 | 14 | 59.87 | 0.595 / 1.098 |
| | MATLAB HDL Coder Scaled | 1975 | 3455 | 1.0 | 12 | 232.3 | 306 | 14 | 50.37 | 1.775 / 5.268 |
| **c03** `N=128` 14b Unscaled BitRev | **Ours v2 BitRev (`TW=18`)** | 2611 | **2370** | **0.0** | **6** | 202.3 | **166** | 22 | **100.09** | **0.742 / 1.584** |
| | Vivado XFFT v9.1 BitRev (`TW=24`) | **1860** | 3233 | **0.0** | 16 | **280.6** | 231 | 22 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder BitRev | 2256 | 4163 | **0.0** | 12 | 226.3 | 195 | 21 | 77.02 | 10.558 / 29.326 |
| **c04** `N=1024` 16b Unscaled Natural | **Ours v2 (`TW=25`)** | 3831 | **3580** | 6.5 | 24 | 182.8 | 2108 | 27 | **123.43** | **0.575 / 1.394** |
| | Vivado XFFT v9.1 (`TW=24`) | **3192** | 5748 | **4.5** | 22 | **271.7** | 2184 | 27 | 102.52 | 6.382 / 19.769 |
| | MATLAB HDL Coder | 4194 | 7077 | 6.0 | **16** | 175.8 | **2106** | 26 | 88.53 | 31.952 / 92.661 |
| **c05** `N=2048` 14b Scaled $1/N$ Natural | **Ours v2 Scaled (`TW=18`)** | 3586 | **3131** | 8.0 | **12** | 182.7 | 4164 | 15 | **50.93** | **0.415 / 0.767** |
| | Vivado XFFT v9.1 Scaled (`TW=24`) | **2588** | 4248 | 6.5 | 20 | **251.3** | 4228 | 14 | 47.53 | 0.614 / 1.365 |
| | MATLAB HDL Coder Scaled | 3665 | 5614 | **6.0** | 20 | 214.9 | **4136** | 14 | 38.06 | 1.826 / 7.588 |

### 2. Multi-Lane High-Throughput `P = 2, 4, 8` Matrix (OOC 100 MHz; Vivado XFFT is `P = 1` only)

| Case / Device | Core | Order | LUTs | FFs | BRAM | DSP48E1 | Est. Fmax (MHz) | Latency (cycles) | Noise SQNR (dB) | Noise RMS / Peak (LSB) |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **c06** `N=256 P=2` 14b Unscaled (`35T`) | **Ours v2 (`TW=18`)** | **Natural** | 5063 | 4964 | 5.0 | **15** | 206.4 | 593 | **100.39** | **1.027 / 2.796** |
| | **Ours v2 (`TW=18`)** | Native | 4908 | **4856** | 3.0 | **15** | 198.5 | 462 | **100.39** | **1.027 / 2.796** |
| | MATLAB HDL Coder (`P=2`) | BitRev only | **4550** | 8315 | **0.0** | 24 | **215.3** | **196** | 76.30 | 16.428 / 39.820 |
| **c07** `N=512 P=4` 16b Scaled $1/N$ (`200T`) | **Ours v2 Scaled (`TW=18`)** | **Natural** | 7094 | 7072 | 9.5 | **33** | 184.0 | 500 | **69.12** | **0.411 / 0.687** |
| | **Ours v2 Scaled (`TW=18`)** | Native | **6804** | **6915** | 7.5 | **33** | **184.1** | 369 | **69.12** | **0.411 / 0.687** |
| | MATLAB HDL Coder Scaled (`P=4`) | BitRev only | 9125 | 15883 | **4.0** | 56 | 175.3 | **206** | 56.31 | 1.796 / 5.455 |
| **c08-U** `N=2048 P=8` 14b Unscaled (`200T`) | **Ours v2 (`TW=18`)** | **Natural** | 20827 | 19255 | 23.5 | **81** | 175.3 | 876 | **99.96** | 3.003 / 9.748 |
| | **Ours v2 (`TW=25`)** | **Natural** | 21548 | 20089 | 27.0 | 120 | 175.2 | 876 | **112.45** | **0.713 / 2.460** |
| | **Ours v2 (`TW=18`)** | Native | **19301** | **18785** | **15.5** | **81** | 175.3 | 617 | **99.96** | 3.003 / 9.748 |
| | MATLAB HDL Coder (`P=8`) | BitRev only | 24582 | 42716 | 16.0 | 140 | **185.6** | **349** | 74.88 | 53.874 / 152.534 |
| **c08-S** `N=2048 P=8` 14b Scaled $1/N$ (`200T`) | **Ours v2 Scaled (`TW=18`)** | **Natural** | 17034 | 15180 | 19.5 | **60** | 180.1 | 876 | **50.99** | **0.412 / 0.758** |
| | **Ours v2 Scaled (`TW=18`)** | Native | **16150** | **14898** | 15.5 | **60** | 180.1 | 617 | **50.99** | **0.412 / 0.758** |
| | MATLAB HDL Coder Scaled (`P=8`) | BitRev only | 20470 | 33577 | **8.0** | 140 | **193.8** | **349** | 38.06 | 1.826 / 7.588 |

![8-Case Orthogonal Matrix Comparison](docs/images/v2_full_matrix_comparison.png)

### 3. v2 vs. v1 Architecture Evolution (OOC 100 MHz)

| Version | Device / Case | LUTs | FFs | BRAM | DSP48E1 | Est. Fmax (MHz) | Latency (cycles) |
|---|---|---:|---:|---:|---:|---:|---:|
| v1 SSR-CORDIC / DSP4 / DSP3 | `35T` 128pt `P=1` | 13440 / 4687 / 4666 | 11699 / 4106 / 4254 | 2.0 / 3.0 / 3.0 | 0 / 44 / 34 | 162.9 / 173.3 / 173.3 | 850 / 646 / 646 |
| **v2 R22SDF (`TW=18`, Unscaled / Scaled)** | `35T` 128pt `P=1` | **2626 / 2306** | **2389 / 2071** | **1.0 / 0.5** | **6 / 6** | **202.3 / 202.1** | **296 / 296** |
| v1 default (SSR-CORDIC, `P=8`) | `200T` 2048pt `P=8` | 61071 | 50708 | 20.0 | 0 | 147.8 | 964 |
| **v2 SSR (`TW=18`, Unscaled / Scaled)** | `200T` 2048pt `P=8` | **20827 (-65.9%) / 17034 (-72.1%)** | **19255 (-62.0%) / 15180 (-70.1%)** | 23.5 / **19.5** | 81 / 60 | **175.3 / 180.1** | **876 / 876** |

### 4. Vivado 2022.2 Full Place & Route Timing & Methodology Signoff ([`results/v2_routed_pr_summary.csv`](results/v2_routed_pr_summary.csv))

| Target Config | Device | Target Clock | LUTs | FFs | BRAM | DSP | Routed WNS (ns) | Routed WHS (ns) | Routed Fmax (MHz) | Meth Crit / Warn |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **v2 P=1 N=128 Unscaled (TW=18)** | `xc7a35tcpg236-1` | 200.0 MHz | 2452 | 2390 | 1.0 | 6 | **+0.131** | **+0.028** | **205.4** | **0 / 0** |
| **v2 P=8 N=2048 Scaled 1/N (TW=18)** | `xc7a200tsbg484-1` | 150.0 MHz | 16028 | 15186 | 19.5 | 60 | **+0.116** | **+0.028** | **152.6** | **0 / 0** |

![v2 Hardware Comparison](docs/images/v2_hardware_comparison.png)

![v2 Accuracy Comparison](docs/images/v2_accuracy_comparison.png)

## Verification & Quick Start

- **Zero-License Open-Source Regression: 14/14 PASS (84 FFT/IFFT frames)** ([`results/oss_sim_summary.txt`](results/oss_sim_summary.txt)): Runs out-of-the-box with free **Icarus Verilog (`-g2005 -Wall`, 0 warnings) + Python/NumPy** and GitHub Actions CI — covering `P=1,2,4,8`, `N=128..2048`, `W_IN=8/14/16/24`, `TW_W=18/25`, Unscaled & Scaled, Natural & Native order, backpressure/bubbles/gaps, zero-pad checks, `TLAST` fault injection, and mid-frame reset recovery.
- **UVM 1.2 Full Matrix: 18/18 PASS (372 frames)** ([`results/v2_uvm_summary.txt`](results/v2_uvm_summary.txt)): Verified on ModelSim SE-64 10.5 with bidirectional SVA, 0-LSB bit-exact fixed-point reference, active SQNR/RMS gates, and **100.0% 5D + 3-cross functional coverage** on every full regression.
- See the [Architecture & Integration Guide](docs/ARCHITECTURE.md) and [8 Interface Timing Diagrams](docs/TIMING_DIAGRAMS.md) for latency tables and cycle-accurate waveforms.

```powershell
# 1. Zero-license open-source regression (Icarus Verilog + Python NumPy, ~30-45s)
python scripts/gen_twiddle_rom.py --check
python scripts/run_oss_sim.py               # full 14-config matrix (--quick for 4-config smoke)

# 2. UVM 1.2 single & full 18-configuration matrix (ModelSim SE-64 + UVM 1.2)
.\scripts\run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -WIn 14 -TwW 18 -ScalingMode 0
.\scripts\run_regression.ps1

# 3. Re-render all 8 WaveDrom interface timing SVGs offline (optional)
python scripts/render_timing.py

# 4. Re-run Vivado OOC/P&R & full 8-case 3-way matrix (Vivado 2022.2 + MATLAB R2025a)
.\scripts\run_v2_benchmark.ps1
python bench/run_matrix_benchmark.py
```

Released under the [MIT License](LICENSE).
