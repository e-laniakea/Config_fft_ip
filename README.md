# Config_fft_ip

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

Synthesizable, unscaled fixed-point streaming FFT/IFFT in Verilog-2001/2005 for 128 to 2048 points and 1, 2, 4, or 8 complex samples per clock (`fft_ssr_top` native and `fft_ssr_axis_top` AXI4-Stream). Includes a Vivado 2022.2 Artix-7 35T board project in [`demo/`](demo/README.md) and benchmarks against Xilinx XFFT v9.1 and MATLAB R2025a HDL Coder.

## Architecture & Configuration

- Twiddle backend (`TW_ARCH`): `0` = multiplierless pipelined CORDIC (0 DSPs; wide mode widens internal phase/gain to 44/40 bits with extra micro-rotations when `W_IN > 14` and `ITER >= 22`), `1` = 4-multiplier DSP48 rotator, `2` = 3-multiplier DSP48 rotator with pre-adders (saves 10 DSPs at 128 points with bit-identical output).
- Unscaled overflow-free arithmetic (`WO = W_IN + 1 + N_LOG2`), `W_FRAC` guard bits, and unbiased convergent rounding (`W_IN > 14` enables 40-bit radix-8 and `TW_W=25` internal coefficients; see [precision notes](demo/rev4/README.md)).
- AXI4-Stream (`fft_ssr_axis_top`): fixed `N/P` accepted beats per frame, lane `l` packed at `[2*W*l +: 2*W]` = `{im, re}`, beat-0 `s_axis_tuser` selects FFT (`0`) or IFFT (`1`), `frame_error` pulses 1 cycle on mismatched `s_axis_tlast`, and synchronous active-high `rst`.
- Optional dual-bank input frame buffer (`FRAME_BUFFER_EN=1`): keeps in-flight frames draining even when upstream pauses mid-frame, shifting continuous input-to-output latency from `LATENCY + 3` to `LATENCY + N/P + 2`. See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

| Parameter | Default | Range / Meaning |
|---|---:|---|
| `N_LOG2` | 11 | `7..11`, transform length `N = 2^N_LOG2` (`128..2048`) |
| `P_LOG2` | 3 | `0..3`, parallel lanes `P = 2^P_LOG2` (`1, 2, 4, 8`) |
| `W_IN` | 14 | `8..24`, signed two's-complement input width |
| `ITER` | 22 | `8..24`, CORDIC stages (adds 14 extra micro-rotations in wide precision mode) |
| `W_FRAC` | 5 | `0..8`, fractional guard bits |
| `CORD_G` | 4 | CORDIC internal guard bits |
| `TW_ARCH` | 0 | `0` CORDIC, `1` 4-mult DSP48, `2` 3-mult DSP48 |
| `TW_W` | 25 | `8..25`, twiddle width (40-bit internal at `25` on wide inputs) |
| `BAW` | 7 | Rows `>= 2^BAW` infer Block RAM; smaller banks use LUTRAM |
| `OUT_REORDER` | 1 | `0`: native order, `1`: natural order output buffer |
| `FRAME_BUFFER_EN` | 0 | AXIS only (`0`: 1-beat staging, `1`: ping-pong frame banks) |

## Interface timing

Read the timing diagrams before connecting the ports. [All diagrams (9)](docs/TIMING_DIAGRAMS.md) · [WaveJSON](docs/timing/src/)

### [FFT-03 · AXI4-Stream frame](docs/TIMING_DIAGRAMS.md#fft-03)

![FFT-03 · AXI4-Stream frame](docs/timing/svg/fft-03.svg)

A0 enters at C3. The first output transfers at C201 (198 clocks). A31 closes the input frame; Y31 closes the output at C232. Edge numbers jump over omitted beats.

### [FFT-05 · Stall on the final beat](docs/TIMING_DIAGRAMS.md#fft-05)

![FFT-05 · Stall on the final beat](docs/timing/svg/fft-05.svg)

READY drops at C232. Y31, TLAST and TUSER stay stable through C235, when the sink finally accepts Y31. Z0 follows at C236.

## Vivado 2022.2 Board Demo

Open [`demo/prj/fft_demo.xpr`](demo/prj/fft_demo.xpr) for the DaVinci Pro A7-A 35T (`xc7a35tfgg484-2`, 50 MHz, 128-pt 1-lane 14-bit CORDIC), or rebuild from `demo/` with `vivado -mode batch -source build.tcl` and check locally via `python -B demo/sim/check.py`. Eight regression bitstreams matched UVM bit-for-bit across 96 frames (12,288 complex bins); four standard profiles passed the 4 LSB / 95 dB target and four low-precision profiles are reported separately.

See [demo/README.md](demo/README.md), [demo/STANDALONE.md](demo/STANDALONE.md), [demo/rev4/README.md](demo/rev4/README.md), and [demo/rev4/BOARD.md](demo/rev4/BOARD.md).

## 128-Point Benchmarks (vs. Xilinx XFFT v9.1 & MATLAB HDL Coder)

All designs ran identically at **128 points, 1 sample/clock, forward unscaled FFT, natural order** across five 14-bit complex frames against double-precision NumPy FFT ([`results/hardware_metrics.csv`](results/hardware_metrics.csv), [`results/accuracy_metrics.csv`](results/accuracy_metrics.csv)). Synthesis targets `xc7a35tcpg236-1` at 100 MHz (`xc7a200tsbg484-1` OOC for default `2048-pt, 8-lane, 14-bit CORDIC`: 62,077 LUTs, 50,710 FFs, 20 BRAM, 0 DSP, WNS `+3.234 ns` — [`ooc14_util.txt`](demo/measurements/ooc14_util.txt)).

| Design | LUTs | FFs | RAMB18 eq. | DSP | WNS / WHS (ns) | Est. MHz | Latency (cycles) |
|---|---:|---:|---:|---:|---:|---:|---:|
| SSR-CORDIC (Ours) | 13440 | 11699 | 4 | 0 | 3.861 / 0.258 | 162.9 | 850 |
| SSR-DSP (Ours) | 4687 | 4106 | 6 | 44 | 4.23 / 0.253 | 173.3 | 646 |
| SSR-DSP3 (Ours) | 4666 | 4254 | 6 | 34 | 4.229 / 0.253 | 173.3 | 646 |
| Xilinx XFFT v9.1 | 1914 | 3395 | 2 | 16 | 6.436 / 0.204 | 280.6 | 363 |
| MATLAB HDL Coder | 2286 | 4225 | 2 | 12 | 5.582 / 0.166 | 226.3 | 306 |
| SSR-DSP3 buffered | 4679 | 4229 | 7 | 34 | 4.262 / 0.213 | 174.3 | 773 |

| Design | Tone dB | Multitone dB | Chirp dB | Noise dB | Noise RMS / peak LSB |
|---|---:|---:|---:|---:|---:|
| SSR-CORDIC (Ours) | 112.46 | 101.00 | 104.54 | 105.19 | 0.412 / 0.781 |
| SSR-DSP (Ours) | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| SSR-DSP3 (Ours) | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| Xilinx XFFT v9.1 | 94.57 | 86.46 | 88.56 | 90.59 | 2.213 / 6.807 |
| MATLAB HDL Coder | 77.62 | 77.11 | 76.83 | 77.02 | 10.558 / 29.326 |

![Artix-7 hardware utilization comparison](docs/images/hardware_comparison.png)

![4-Core SQNR comparison](docs/images/accuracy_comparison.png)

## Verification & Quick Start

- UVM 1.2 regressions: Passed all 20 base configs / 255 frames ([`demo/rev4/evidence/legacy/summary.json`](demo/rev4/evidence/legacy/summary.json); min 111.12 dB SQNR / 1.618 LSB on default 14-frame suite) plus 13 extended profiles / 156 frames ([`demo/rev4/evidence/comparison.csv`](demo/rev4/evidence/comparison.csv), cutting 2048-pt 8-lane 24-bit full-scale tone peak error to 1.857 LSB CORDIC and 1.763 LSB DSP).
- Sweeps & AXIS control: 63 mixed FFT/IFFT native configs pass ([`results/sweep_summary.txt`](results/sweep_summary.txt)) and 10 AXIS reset/stall/backpressure/`TLAST` tests pass ([`results/axis_buffer.txt`](results/axis_buffer.txt)).
- Equivalence & formal: 180,589-output DSP3 equivalence + 4/4 mutation checks pass ([`results/dsp_equiv.txt`](results/dsp_equiv.txt)), and Yosys temporal induction passes for both AXIS buffering modes ([`results/formal_summary.txt`](results/formal_summary.txt)).

Requires ModelSim SE-64 10.5 (UVM 1.2 + MinGW GCC), Icarus Verilog, Python 3.10 (`numpy`, `matplotlib`), Yosys / `yowasp-yosys`, plus Vivado 2022.2 and MATLAB R2025a for full comparison benchmarks:

```powershell
.\scripts\run_uvm.ps1 -NLog2 11 -PLog2 3 -TwArch 0
.\scripts\run_uvm.ps1 -NLog2 7 -PLog2 0 -TwArch 2 -OutReorder 0 -FrameBufferEn 1
.\scripts\run_sweep.ps1 -Simulator modelsim
python scripts/run_axis_buffer.py
python scripts/run_dsp_equiv.py
python scripts/run_formal.py
.\scripts\run_benchmark.ps1
```

Released under the [MIT License](LICENSE).
