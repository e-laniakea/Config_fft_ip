# Config_fft_ip

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

Synthesizable dual-scaling fixed-point streaming FFT/IFFT in pure Verilog-2001 for 128 to 2048 points and 1, 2, 4, or 8 complex samples per clock behind a byte-aligned AMBA AXI4-Stream interface (`fft_axis_top`). Benchmarks compare against Vivado XFFT v9.1 and MATLAB R2025a HDL Coder across Artix-7 35T/200T.

## Architecture & Configuration

- Dual compute engines behind `fft_axis_top`: continuous-flow Radix-2² SDF (`fft_r22sdf_core`) for `P = 1` (296-cycle latency at 128 points, arbitrary inter-frame gaps) and mixed-radix DIF SSR MDC (`fft_ssr_core`) for `P = 2, 4, 8` with optional natural-order ping-pong BRAM reorder (`fft_reorder`).
- Pure 3-multiplier DSP48 rotators (`fft_cmult`) reading a single symmetric 512-entry quarter-wave static ROM ([`rtl/include/fft_tw_rom.vh`](rtl/include/fft_tw_rom.vh), verified 0-ULP for `TW_W = 8..25`), with 0-DSP `W4` and balanced CSD `W8` stages.
- Selectable unscaled (`SCALING_MODE=0`, `WO = W_IN + 1 + N_LOG2`) or 1/N block-scaled (`SCALING_MODE=1`, `WO = W_IN + 1`) arithmetic with unbiased half-to-even convergent rounding throughout.
- Standard AMBA AXI4-Stream framing on `aclk` with synchronous active-low `aresetn`: `s_axis_tdata`/`m_axis_tdata` padded to 8-bit byte multiples (lane `l` at `[2*W*l +: 2*W] = {im, re}`, output pad bits driven to `0`), beat-0 `s_axis_tuser` selecting FFT (`0`) or IFFT (`1`), 1-cycle `err_tlast` pulse on `s_axis_tlast` mismatch, and a 2-entry input skid buffer + 16-deep FWFT output FIFO isolating `m_axis_tready` from `core_ce_q` and `s_axis_tready`. See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

| Parameter | Default | Range / Meaning |
|---|---:|---|
| `N_LOG2` | 11 | `7..11`, transform length `N = 2^N_LOG2` (`128..2048`) |
| `P_LOG2` | 3 | `0..3`, parallel lanes `P = 2^P_LOG2` (`1, 2, 4, 8`) |
| `W_IN` | 14 | `8..24`, signed two's-complement input width |
| `W_FRAC` | 4 | `0..6`, intermediate fractional guard bits |
| `TW_W` | 18 | `8..25`, twiddle width (`18`: single DSP48E1 B-port; `25`: high precision) |
| `BAW` | 7 | Depth `>= 2^BAW` infers Block RAM (`DO_REG`); smaller banks use LUTRAM |
| `OUT_REORDER` | 1 | `1`: natural order output, `0`: native bit/digit-reversed order |
| `SCALING_MODE` | 0 | `0`: unscaled (`WO = W_IN + 1 + N_LOG2`), `1`: `1/N` block-scaled (`WO = W_IN + 1`) |

## Interface timing

Read the timing diagrams before connecting the ports. [All diagrams (8)](docs/TIMING_DIAGRAMS.md) · [WaveJSON](docs/timing/src/)

### [FFT-03 · Multi-lane P=4 frame](docs/TIMING_DIAGRAMS.md#fft-03)

![FFT-03 · Multi-lane P=4 frame](docs/timing/svg/fft-03.svg)

`N=128`, `P=4` (32 beats per frame). `A0` enters at C3 and `A31` closes the input at C35; `Y0` emerges at C157 (154-cycle empty-pipeline latency) and `Y31` closes the output at C188.

### [FFT-05 · Output backpressure](docs/TIMING_DIAGRAMS.md#fft-05)

![FFT-05 · Output backpressure](docs/timing/svg/fft-05.svg)

When `m_axis_tready` drops, `m_axis_tvalid` and `Y1` stay stable. The 16-deep FWFT elastic FIFO absorbs beats up to `fifo_cnt = 10`, asserts registered `prog_full_q`, and stalls `core_ce_q` synchronously with zero combinational path from `m_axis_tready`.

## Benchmarks (vs. Vivado XFFT v9.1 & MATLAB HDL Coder)

An 8-case orthogonal matrix (29 core variants) runs identical 5-frame complex vectors (`impulse`, `single_tone`, `multi_tone`, `chirp`, `noise`) and Vivado 2022.2 100 MHz OOC synthesis ([`results/full_matrix_benchmark.csv`](results/full_matrix_benchmark.csv), [`results/full_matrix_accuracy.csv`](results/full_matrix_accuracy.csv)). Vivado XFFT v9.1 (`pipelined_streaming_io`) supports `P = 1` only; MATLAB R2025a `dsphdlxfrm2/FFT` outputs bit-reversed order only when `P > 1`.

Single-stream `P = 1` (`xc7a35tcpg236-1`, OOC 100 MHz):

| Case | Core | LUTs | FFs | BRAM | DSP | Est. MHz | Latency | Noise SQNR (dB) | Noise RMS / Peak (LSB) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c01 `N=128` 14b Unscaled Nat | Ours v2 (`TW=18`) | 2626 | 2389 | 1.0 | 6 | 202.3 | 296 | 100.09 | 0.742 / 1.584 |
| | Ours v2 (`TW=25`) | 2707 | 2574 | 1.0 | 12 | 198.5 | 296 | 105.17 | 0.413 / 0.740 |
| | Vivado XFFT v9.1 (`TW=24`) | 1914 | 3395 | 1.0 | 16 | 280.6 | 363 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder | 2286 | 4225 | 1.0 | 12 | 226.3 | 306 | 77.02 | 10.558 / 29.326 |
| c02 `N=128` 14b Scaled Nat | Ours v2 Scaled (`TW=18`) | 2306 | 2071 | 0.5 | 6 | 202.1 | 296 | 62.20 | 0.454 / 0.805 |
| | Vivado XFFT v9.1 Scaled | 1626 | 2626 | 0.5 | 12 | 280.6 | 356 | 59.87 | 0.595 / 1.098 |
| | MATLAB HDL Coder Scaled | 1975 | 3455 | 1.0 | 12 | 232.3 | 306 | 50.37 | 1.775 / 5.268 |
| c03 `N=128` 14b Unscaled BitRev | Ours v2 BitRev (`TW=18`) | 2611 | 2370 | 0.0 | 6 | 202.3 | 166 | 100.09 | 0.742 / 1.584 |
| | Vivado XFFT v9.1 BitRev | 1860 | 3233 | 0.0 | 16 | 280.6 | 231 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder BitRev | 2256 | 4163 | 0.0 | 12 | 226.3 | 195 | 77.02 | 10.558 / 29.326 |
| c04 `N=1024` 16b Unscaled Nat | Ours v2 (`TW=25`) | 3831 | 3580 | 6.5 | 24 | 182.8 | 2108 | 123.43 | 0.575 / 1.394 |
| | Vivado XFFT v9.1 (`TW=24`) | 3192 | 5748 | 4.5 | 22 | 271.7 | 2184 | 102.52 | 6.382 / 19.769 |
| | MATLAB HDL Coder | 4194 | 7077 | 6.0 | 16 | 175.8 | 2106 | 88.53 | 31.952 / 92.661 |
| c05 `N=2048` 14b Scaled Nat | Ours v2 Scaled (`TW=18`) | 3586 | 3131 | 8.0 | 12 | 182.7 | 4164 | 50.93 | 0.415 / 0.767 |
| | Vivado XFFT v9.1 Scaled | 2588 | 4248 | 6.5 | 20 | 251.3 | 4228 | 47.53 | 0.614 / 1.365 |
| | MATLAB HDL Coder Scaled | 3665 | 5614 | 6.0 | 20 | 214.9 | 4136 | 38.06 | 1.826 / 7.588 |

Multi-lane `P = 2, 4, 8` (OOC 100 MHz):

| Case / Device | Core | Order | LUTs | FFs | BRAM | DSP | Est. MHz | Latency | Noise SQNR (dB) | Noise RMS / Peak (LSB) |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c06 `N=256 P=2` 14b Usc (`35T`) | Ours v2 (`TW=18`) | Natural | 5063 | 4964 | 5.0 | 15 | 206.4 | 593 | 100.39 | 1.027 / 2.796 |
| | Ours v2 (`TW=18`) | Native | 4908 | 4856 | 3.0 | 15 | 198.5 | 462 | 100.39 | 1.027 / 2.796 |
| | MATLAB HDL Coder | BitRev | 4550 | 8315 | 0.0 | 24 | 215.3 | 196 | 76.30 | 16.428 / 39.820 |
| c07 `N=512 P=4` 16b Scl (`200T`) | Ours v2 Scaled (`TW=18`) | Natural | 7094 | 7072 | 9.5 | 33 | 184.0 | 500 | 69.12 | 0.411 / 0.687 |
| | Ours v2 Scaled (`TW=18`) | Native | 6804 | 6915 | 7.5 | 33 | 184.1 | 369 | 69.12 | 0.411 / 0.687 |
| | MATLAB HDL Coder Scaled | BitRev | 9125 | 15883 | 4.0 | 56 | 175.3 | 206 | 56.31 | 1.796 / 5.455 |
| c08 `N=2048 P=8` 14b Usc (`200T`) | Ours v2 (`TW=18`) | Natural | 20827 | 19255 | 23.5 | 81 | 175.3 | 876 | 99.96 | 3.003 / 9.748 |
| | Ours v2 (`TW=25`) | Natural | 21548 | 20089 | 27.0 | 120 | 175.2 | 876 | 112.45 | 0.713 / 2.460 |
| | Ours v2 (`TW=18`) | Native | 19301 | 18785 | 15.5 | 81 | 175.3 | 617 | 99.96 | 3.003 / 9.748 |
| | MATLAB HDL Coder | BitRev | 24582 | 42716 | 16.0 | 140 | 185.6 | 349 | 74.88 | 53.874 / 152.534 |
| c08 `N=2048 P=8` 14b Scl (`200T`) | Ours v2 Scaled (`TW=18`) | Natural | 17034 | 15180 | 19.5 | 60 | 180.1 | 876 | 50.99 | 0.412 / 0.758 |
| | Ours v2 Scaled (`TW=18`) | Native | 16150 | 14898 | 15.5 | 60 | 180.1 | 617 | 50.99 | 0.412 / 0.758 |
| | MATLAB HDL Coder Scaled | BitRev | 20470 | 33577 | 8.0 | 140 | 193.8 | 349 | 38.06 | 1.826 / 7.588 |

![8-case orthogonal matrix comparison](docs/images/v2_full_matrix_comparison.png)

Vivado 2022.2 routed Place & Route timing and methodology signoff ([`results/v2_routed_pr_summary.csv`](results/v2_routed_pr_summary.csv)):

| Configuration | Device | Target | LUTs | FFs | BRAM | DSP | Routed WNS / WHS (ns) | Routed MHz | Meth Crit / Warn |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| v2 `P=1 N=128` Unscaled (`TW=18`) | `xc7a35tcpg236-1` | 200 MHz | 2452 | 2390 | 1.0 | 6 | +0.131 / +0.028 | 205.4 | 0 / 0 |
| v2 `P=8 N=2048` Scaled (`TW=18`) | `xc7a200tsbg484-1` | 150 MHz | 16028 | 15186 | 19.5 | 60 | +0.116 / +0.028 | 152.6 | 0 / 0 |

![Artix-7 resource and latency comparison](docs/images/v2_hardware_comparison.png)

![Accuracy SQNR and peak error comparison](docs/images/v2_accuracy_comparison.png)

## Verification & Quick Start

- Open-source regression ([`results/oss_sim_summary.txt`](results/oss_sim_summary.txt)): 14/14 configurations (84 FFT/IFFT frames) pass in Icarus Verilog (`-g2005 -Wall`, 0 warnings) + NumPy and GitHub Actions CI, covering `P=1..8`, `N=128..2048`, `W_IN=8/14/16/24`, `TW_W=18/25`, stress backpressure/bubbles, zero-pad assertions, `TLAST` faults, and mid-frame reset recovery.
- ModelSim SE-64 10.5 UVM 1.2 ([`results/v2_uvm_summary.txt`](results/v2_uvm_summary.txt)): 18/18 configurations (370 frames) pass with bidirectional SVA, 0-LSB bit-exact fixed-point reference, active SQNR/RMS gates, and 100.0% 5D + 3-cross functional coverage on every full regression.
- Static ROM integrity (`scripts/gen_twiddle_rom.py --check`) verifies 0-ULP match for `TW_W = 8..25`; see [`CHANGELOG.md`](CHANGELOG.md) for v1-to-v2 changes.

```powershell
python scripts/gen_twiddle_rom.py --check
python scripts/run_oss_sim.py
.\scripts\run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -WIn 14 -TwW 18 -ScalingMode 0
.\scripts\run_regression.ps1
python scripts/render_timing.py
.\scripts\run_v2_benchmark.ps1
```

Released under the [MIT License](LICENSE).
