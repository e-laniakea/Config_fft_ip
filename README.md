[English](README.md) | [中文文档](README_CN.md)

# Config_fft_ip — Configurable Streaming Fixed-Point FFT/IFFT IP

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL](https://img.shields.io/badge/HDL-Verilog%20%7C%20SystemVerilog-orange.svg)](#repository-structure)
[![Verification](https://img.shields.io/badge/Verification-UVM%201.2%20(100%25%20Cov)-brightgreen.svg)](#uvm-12-verification--parameter-sweep)
[![FPGA](https://img.shields.io/badge/FPGA-Artix--7%20Synthesized-purple.svg)](#hardware-utilization--timing-artix-7-ooc)

**Config_fft_ip** is a parameterizable, continuous-flow, unscaled fixed-point **FFT/IFFT RTL IP** in synthesizable Verilog-2001/2005 with a standard **AXI4-Stream** wrapper (`fft_ssr_axis_top`), a native streaming core (`fft_ssr_top`), a layered **UVM 1.2** verification suite, and reproducible **Vivado XFFT v9.1** & **MATLAB R2025a HDL Coder** benchmarks.

## Key Features

- **Flexible Geometry**: `N = 2^N_LOG2` (`128, 256, 512, 1024, 2048` points) and `P = 2^P_LOG2` (`1, 2, 4, 8` parallel lanes/clock).
- **Dual Twiddle Backends**:
  - `TW_ARCH = 0`: Pipelined CORDIC (`fft_ssr_cordic`, **0 DSPs**, 0 BRAM twiddle ROMs) with 24-bit CSD gain compensation and exact trivial-angle bypass.
  - `TW_ARCH = 1`: Quarter-wave ROM + DSP48 complex multiplier (`fft_ssr_cmult`) with quadrant pre-rotation and convergent rounding.
- **High Arithmetic Fidelity**: Unscaled overflow-free growth (`W_IN` → `W_IN + 1 + N_LOG2`), `W_FRAC` fractional guard bits, 24-bit CSD `1/√2` in `fft_ssr_bs8`, and unbiased convergent rounding (`fft_ssr_round`), achieving **>101 dB SQNR** across multi-tone, chirp, and noise stimuli (**~15 dB** above Xilinx XFFT v9.1 and **~28 dB** above MATLAB HDL Coder at `N = 128`).
- **Standard AXI4-Stream & Native Interfaces**:
  - `fft_ssr_axis_top`: Full `s_axis_*` / `m_axis_*` handshakes (`tvalid`, `tready`, `tlast`, `tuser` per-frame FFT/IFFT), supporting upstream bubbles, arbitrary inter-frame gaps, downstream backpressure, and zero-bubble back-to-back mixed FFT/IFFT frames.
    Frames always contain `N/P` accepted transfers. The trailing output port `frame_error` flags each accepted early or missing input TLAST on the following cycle; it never drops data or resynchronizes. Leave it unconnected if unused (prefer named ports). Output TLAST is generated from the fixed frame length. A mid-frame input gap freezes the shared core and can delay older frames; an independent drain deadline requires system-level buffering. `P=1` uses a two-lane gearbox, not an area-minimal serial FFT.
  - `fft_ssr_top`: Low-overhead native interface with `ce`, `sop`/`sop_ready`, `busy`, `first_out`, `last_out`, `valid_out`, `fft_ifft_out`, and optional `OUT_REORDER = 0` bypass.

---

## Repository Structure

```text
Config_fft_ip/
├── LICENSE                         # MIT License
├── README.md                       # English documentation
├── README_CN.md                    # Chinese documentation (中文文档)
├── rtl/
│   ├── include/fft_ssr_plan.vh     # Compile-time mixed-radix plan & latency functions
│   ├── fft_ssr_axis_top.v          # Standard AXI4-Stream top-level wrapper
│   ├── fft_ssr_top.v               # Native top-level (direct multi-lane or P=1 gearbox)
│   ├── fft_ssr_core.v              # Multi-lane mixed-radix DIF streaming FFT/IFFT core
│   ├── fft_ssr_mcl.v               # Window-history master controller & per-frame dir tag
│   ├── fft_ssr_stage.v             # Stage memory + butterfly pipeline
│   ├── fft_ssr_aagu.v              # Alternating address generator (conflict-free banks)
│   ├── fft_ssr_cshift.v            # Circular lane shifter (RCS / LCS)
│   ├── fft_ssr_mem.v               # Dual-port READ_FIRST BRAM / LUT-RAM bank
│   ├── fft_ssr_bs.v                # Parameterized radix-2/4/8 processing element
│   ├── fft_ssr_bs8.v               # 8-point butterfly with CSD W8^1 / W8^3 multipliers
│   ├── fft_ssr_bf4.v               # Combinational 4-point butterfly
│   ├── fft_ssr_csd_w8.v            # Multiplierless 24-bit CSD 1/sqrt(2) rotator
│   ├── fft_ssr_twiddle.v           # Inter-stage twiddle dispatcher
│   ├── fft_ssr_cordic.v            # Pipelined CORDIC rotator (0 DSP)
│   ├── fft_ssr_cmult.v             # Quarter-wave ROM + DSP48 rotator (convergent rnd)
│   ├── fft_ssr_delay.v             # Matched delay line for trivial k=0 lanes
│   ├── fft_ssr_round.v             # Convergent rounding (round-half-to-even)
│   └── fft_ssr_out_reorder.v       # Ping-pong natural-order output reorder buffer
├── tb/
│   ├── uvm/                        # Layered UVM 1.2 verification environment
│   │   ├── fft_axis_if.sv          # AXI4-Stream interface + protocol/stability assertions
│   │   ├── fft_uvm_pkg.sv          # Driver, responder, monitors, golden DFT scoreboard, cov
│   │   └── uvm_tb_top.sv           # Parameterizable UVM top module
│   └── sweep/sweep_tb.sv           # Multi-configuration mixed FFT/IFFT parameter sweep
├── bench/
│   ├── vectors.py                  # 5-frame 14-bit complex stimulus & double-precision gold
│   ├── compare.py                  # Accuracy + Vivado OOC synthesis parser & chart generator
│   ├── vivado/                     # Xilinx XFFT v9.1 sim & Artix-7 OOC synthesis Tcl
│   └── matlab/                     # MATLAB R2025a DSP HDL Toolbox / HDL Coder generator
├── scripts/                        # PowerShell automation scripts
├── docs/
│   ├── ARCHITECTURE.md             # English architecture review & design guide
│   ├── ARCHITECTURE_CN.md          # Chinese architecture review & design guide
│   └── images/                     # Generated benchmark plots
└── results/                        # Measured CSVs and 47-config sweep summary
```

---

## Parameters & Interfaces

| Parameter | Default | Range | Description |
|---|---:|---|---|
| `N_LOG2` | `11` | `7..11` | Transform length `N = 2^N_LOG2` (`128 .. 2048`) |
| `P_LOG2` | `3` | `0..3` | Parallel lanes `P = 2^P_LOG2` (`1, 2, 4, 8` samples/clock) |
| `W_IN` | `14` | `8..24` | Signed input I/Q width; output width is `WO = W_IN + 1 + N_LOG2` |
| `ITER` | `22` | `8..24` | CORDIC micro-rotation stages (`TW_ARCH = 0`) |
| `W_FRAC` | `5` | `0..8` | Intermediate fractional guard bits |
| `TW_ARCH` | `0` | `0, 1` | `0` = CORDIC (LUT-only, 0 DSP), `1` = quarter-wave ROM + DSP48 |
| `TW_W` | `25` | `8..25` | Twiddle coefficient width when `TW_ARCH = 1` |
| `BAW` | `7` | integer | Memories with ≥ `2^BAW` rows infer Block RAM (`BRAM`), else LUT-RAM |
| `OUT_REORDER` | `1` | `0, 1` | `1` = natural-order output buffer, `0` = bypass reorder (native order) |

### AXI4-Stream Lane Packing (`fft_ssr_axis_top`)
- **Input (`s_axis_tdata`)**: `[2*W_IN*P-1:0]`, lane `l` at `[2*W_IN*l +: 2*W_IN]` = `{x_im[l], x_re[l]}`. `s_axis_tuser` (`0` = FFT, `1` = IFFT) is sampled per frame on beat 0 and propagated to `m_axis_tuser`.
- **Output (`m_axis_tdata`)**: `[2*WO*P-1:0]`, lane `l` at `[2*WO*l +: 2*WO]` = `{y_im[l], y_re[l]}`.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full architecture review, bug fixes, and `P = 1` vs `P >= 2` trade-off analysis.

---

## Benchmark: Config_fft_ip vs Xilinx XFFT v9.1 vs MATLAB R2025a HDL Coder

All four cores were evaluated under identical **128-point, 1 sample/clock, forward, unscaled, natural-order** settings using identical 14-bit signed complex integer inputs across 5 frames (`impulse`, `single_tone`, `multi_tone`, `chirp`, `noise`). References are double-precision `numpy.fft.fft` of the quantized inputs.

![4-Core Numerical Accuracy Comparison](docs/images/accuracy_comparison.png)

### Numerical Accuracy (`results/accuracy_metrics.csv`)

| Core | Single-Tone SQNR (dB) | Multi-Tone SQNR (dB) | Chirp SQNR (dB) | Noise SQNR (dB) | Noise RMS (LSB) | Noise Peak (LSB) |
|---|---:|---:|---:|---:|---:|---:|
| **SSR-CORDIC (Ours)** | 110.55 | **101.29** | 104.39 | **105.16** | **0.414** | **0.693** |
| **SSR-DSP (Ours)** | **112.36** | **101.29** | **104.89** | 105.11 | 0.416 | 0.761 |
| Vivado 2022.2 XFFT v9.1 | 94.57 | 86.46 | 88.56 | 90.59 | 2.213 | 6.807 |
| MATLAB R2025a HDL Coder | 77.62 | 77.11 | 76.83 | 77.02 | 10.558 | 29.326 |

*(All four cores matched the full-scale complex impulse exactly with `0.000` LSB error.)*

### Hardware Utilization & Timing (Artix-7 OOC, `results/hardware_metrics.csv`)

Synthesized out-of-context in **Vivado 2022.2** targeting `xc7a35tcpg236-1` with a 100 MHz (`10.0 ns`) clock constraint (`Fmax_est = 1000 / (10.0 - WNS)`).

![Artix-7 Hardware Utilization and Precision-Latency Tradeoff](docs/images/hardware_comparison.png)

| Core | Slice LUTs | Slice Registers (FFs) | RAMB18 Eq. | DSP48E1 | WNS (ns) | Est. Fmax (MHz) | Latency (cycles) | Output Width |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **SSR-CORDIC (Ours, `P=1`)** | 12,962 | 11,296 | 4 | **0** | 3.854 | 162.7 | 850 | 22-bit |
| **SSR-DSP (Ours, `P=1`)** | 4,669 | 4,098 | 6 | 44 | 4.223 | 173.1 | 646 | 22-bit |
| Vivado 2022.2 XFFT v9.1 | 1,914 | 3,395 | 2 | 16 | 6.436 | 280.6 | 363 | 22-bit |
| MATLAB R2025a HDL Coder | 2,286 | 4,225 | 2 | 12 | 5.582 | 226.3 | 306 | 21-bit |

---

## UVM 1.2 Verification & Parameter Sweep

- **Layered UVM 1.2 Suite (`tb/uvm/`)**: Built-in AXI4-Stream protocol/stability assertions (`fft_axis_if.sv`), active bubble-injecting driver, configurable backpressure responder, dual monitors, double-precision DFT/IDFT scoreboard, and cross-coverage subscriber.
- **Verified UVM Regressions (`fft_full_regression_test`, ModelSim SE-64 10.5)**:
  - `N=128, P=1, TW_ARCH=0`: 14 frames passed, `UVM_ERROR : 0`, **100.00%** functional coverage, worst finite SQNR `101.29 dB`, worst peak error `1.140 LSB` (includes back-to-back mixed FFT/IFFT, upstream bubbles, downstream backpressure, and mid-flight synchronous reset recovery).
  - `N=128, P=1, TW_ARCH=1`: 14 frames passed, `UVM_ERROR : 0`, **100.00%** functional coverage.
  - `N=256, P=4, TW_ARCH=0`: 14 frames passed, `UVM_ERROR : 0`, **100.00%** functional coverage, worst finite SQNR `104.40 dB`, worst peak error `2.000 LSB`.
- **47-Configuration Parameter Sweep (`results/sweep_summary.txt`)**: All 47 parameter combinations across `N` ∈ {128, 256, 512, 1024, 2048}, `P` ∈ {1, 2, 4, 8}, `TW_ARCH` ∈ {0, 1}, and `OUT_REORDER` ∈ {0, 1} passed back-to-back mixed FFT/IFFT checks with exact declared `LATENCY`.

---

## Reproduce (PowerShell, Repository Root)

Requirements: Python 3.10+ (`numpy`, `matplotlib`), ModelSim SE-64 10.5 (with UVM 1.2 and 64-bit MinGW GCC), Vivado 2022.2 (`xc7a35tcpg236-1`), MATLAB R2025a (Simulink, Fixed-Point Designer, DSP HDL Toolbox, HDL Coder), and Icarus Verilog.

```powershell
# 1. Run UVM 1.2 full regressions (CORDIC, DSP, multi-lane)
./scripts/run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -TwArch 0
./scripts/run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -TwArch 1
./scripts/run_uvm.ps1 -TestName fft_full_regression_test -NLog2 8 -PLog2 2 -TwArch 0

# 2. Run 47-configuration mixed FFT/IFFT sweep
./scripts/run_sweep.ps1 -Simulator modelsim

# 3. Run full 4-core simulation + Vivado Artix-7 OOC synthesis + chart generation
./scripts/run_benchmark.ps1
```

## License

Released under the [MIT License](LICENSE).
