# Config_fft_ip Architecture Review & Design Guide

[English](ARCHITECTURE.md) | [中文架构说明](ARCHITECTURE_CN.md)

## 1. Core Datapath Architecture

`Config_fft_ip` implements a configurable **Decimation-in-Frequency (DIF) Mixed-Radix Multi-Bank Super-Sample Rate (SSR)** streaming FFT/IFFT processor supporting:

- **Transform length**: `N = 2^N_LOG2`, where `N_LOG2 ∈ [7, 11]` (`128 .. 2048` points)
- **Parallel throughput**: `P = 2^P_LOG2` complex samples per clock, `P_LOG2 ∈ [0, 3]` (`1, 2, 4, 8` lanes)
- **Arithmetic**: Unscaled fixed-point datapath (`W_IN`-bit signed input → `(W_IN + 1 + N_LOG2)`-bit signed output), `W_FRAC` fractional guard bits across intermediate stages, 24-bit CSD `1/√2` inside `fft_ssr_bs8`, and convergent rounding (`fft_ssr_round`).
- **Twiddle rotation**:
  - `TW_ARCH = 0`: `ITER`-stage pipelined CORDIC (`fft_ssr_cordic`) with 24-bit CSD gain compensation and exact quadrant/trivial-angle bypass (0 DSPs, 0 BRAM ROMs).
  - `TW_ARCH = 1`: Quarter-wave ROM + DSP48 complex multiplier (`fft_ssr_cmult`) with quadrant pre-rotation and convergent rounding.

### Compile-Time Mixed-Radix Plan (`rtl/include/fft_ssr_plan.vh`)
Every module includes `fft_ssr_plan.vh` to derive the identical stage decomposition, bank addressing, and pipeline schedule from `(NL, PL)`:
- Stage `0` and stage `S - 1` use radix `2^PL`; intermediate stages use radix `2^PL` with the remainder `(NL - 2*PL) mod PL` placed at stage 1 (for example, `N = 2048, P = 8` → radices `8, 4, 8, 8`).
- Each `fft_ssr_stage` performs **in-place bank alternation** (`fft_ssr_aagu` + `fft_ssr_cshift` + `P × fft_ssr_mem`) so read of block `B` and write of block `B + 1` share the same conflict-free bank row address in the same cycle via `READ_FIRST` dual-port memory.
- Window-history control in `fft_ssr_mcl` tracks frame occupancy and transform direction across `M = N/P`-beat windows using a compact shift register of length `H = floor(MC_EOP / M) + 2` instead of a cycle-deep shift register.

---

## 2. Architectural Review & Fixes Applied in This Release

A thorough RTL and system-integration audit identified several architectural limitations in the initial release. All of the following have been fixed and verified:

1. **Missing AXI4-Stream Standard Interface (`rtl/fft_ssr_axis_top.v`)**
   - Each frame is `N/P` accepted transfers. An early or missing TLAST pulses `frame_error` on the following cycle; it neither discards data nor changes frame boundaries.
   - *Before*: `fft_ssr_top` only offered a raw pulse-driven `sop` interface with no `tready` backpressure, no mid-frame bubble tolerance, and no `tuser` tagging.
   - *After*: Added `fft_ssr_axis_top` with full `s_axis_*` and `m_axis_*` handshakes (`tdata`, `tvalid`, `tready`, `tlast`, `tuser`), a 1-beat input staging buffer, a 1-beat output holding register, and clock-enable (`ce`) stall propagation—achieving zero combinational loops on `tready` and full tolerance to arbitrary upstream gaps/bubbles and downstream backpressure.

2. **Live `fft_ifft` Race Hazard for Overlapped Frames (`rtl/fft_ssr_mcl.v`, `rtl/fft_ssr_core.v`)**
   - *Before*: `fft_ifft` was wired live to both `CONJ_IN` and `CONJ_OUT`, forcing users to keep `fft_ifft` constant until all in-flight frames drained.
   - *After*: `fft_ssr_mcl` captures `fft_ifft` at `sop` into parallel `dir_now`/`dir_hist` window histories and drives `fft_ifft_in` and `fft_ifft_out` cycle-aligned to each frame's input and output windows, supporting zero-bubble back-to-back mixed FFT/IFFT frames.

3. **Silent `sop` Drop on `pipe_empty` (`rtl/fft_ssr_mcl.v`)**
   - *Before*: If `sop` pulsed while `busy && pipe_empty` at any phase other than `window_last`, the FSM incremented `ph` and silently dropped the new frame.
   - *After*: Added an explicit `else if (pipe_empty)` branch in `fft_ssr_mcl` that immediately accepts `sop`, resets `ph`, initializes stage counters (`INIT_CNT`), and sets `occ_now`/`dir_now`.

4. **Confusing `eop` Naming & Missing Handshake Visibility (`rtl/fft_ssr_top.v`)**
   - *Before*: `eop` marked the *first* output beat rather than the last, and `sop_ready`, `busy`, `ce`, and `fft_ifft_out` were not exposed at the top level.
   - *After*: Renamed `eop` to `first_out` alongside `last_out`, and exposed `ce`, `sop_ready`, `busy`, and `fft_ifft_out` on `fft_ssr_top`.

5. **Mandatory Output Reorder Buffer Overhead (`OUT_REORDER` Parameter)**
   - *Before*: The `2N`-word ping-pong natural-order output reorder memory (`fft_ssr_out_reorder`) was always instantiated.
   - *After*: Added `OUT_REORDER = 1` (default natural order) / `0` (native bit-permuted output bypass), saving output BRAMs and `M + RD_LAT + 1` cycles of latency in spectral/convolution pipelines that can consume native order.

6. **BRAM Template, Twiddle Rounding & Static Checks**
   - Unified `G_BRAM` in `fft_ssr_mem.v` into a single `always @(posedge clk)` `READ_FIRST` template for clean Vivado `RAMB18E1` inference.
   - Upgraded `fft_ssr_cmult.v` from biased round-half-up to unbiased convergent rounding (round-half-to-even).
   - Added elaboration-time parameter range checks (`$fatal`) and upgraded schedule checks to `$error` in `fft_ssr_core.v`, plus width-cleanups across `fft_ssr_stage.v`, `fft_ssr_aagu.v`, and `fft_ssr_out_reorder.v`.

---

## 3. Honest Trade-Off Analysis: Scalar (`P = 1`) vs Multi-Lane (`P >= 2`)

- **Why `P = 1` (`P_LOG2 = 0`) uses more LUTs/FFs than Xilinx XFFT / MATLAB HDL Coder**:
  `fft_ssr_top` implements `P = 1` using a `1 -> 2` input gearbox and `2 -> 1` output gearbox wrapped around a **2-lane core (`PL = 1`)** running at 50% clock-enable rate (`core_ce`). While this guarantees one unified codebase across all lane counts and delivers **105.16 dB Noise SQNR** (vs 90.59 dB for XFFT and 77.02 dB for HDL Coder), a dedicated single-lane Radix-2² SDF core only needs half the butterfly and rotator datapath width.
- **Architectural sweet spot**:
  For **multi-lane high-throughput streaming (`P = 2, 4, 8` samples/clock)** and **zero-DSP (`TW_ARCH = 0`) or ultra-high-SQNR (`>105 dB`)** FPGA DSP pipelines, `Config_fft_ip` scales directly up to 8 samples/clock with linear throughput `P × f_clk`—a regime that scalar R2²SDF cores cannot reach without instantiating multiple parallel cores.
