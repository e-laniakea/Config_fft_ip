# Config_fft_ip (v2) Architecture & Integration Guide

[中文](ARCHITECTURE_CN.md) · [Overview](../README.md) · [Timing Diagrams](TIMING_DIAGRAMS.md) · [Changelog](../CHANGELOG.md)

Each transform frame consists of `N = 2^N_LOG2` complex samples (`128..2048`), transferred across `P = 2^P_LOG2` parallel complex lanes (`1, 2, 4, 8`) in `M = N / P` valid beats. In steady state with continuous input and ready sink, throughput is strictly `P × f_clk` complex samples/second.

---

## 1. Dual-Engine Architecture

`fft_axis_top.v` selects one of two dedicated pure Verilog-2001 compute engines at elaboration time behind a single AMBA AXI4-Stream wrapper:

| Parallelism | Core Module | Architecture | Key Characteristics |
|---|---|---|---|
| `P = 1` (`P_LOG2=0`) | [`fft_r22sdf_core.v`](../rtl/fft_r22sdf_core.v) | Continuous-flow **Radix-$2^2$ SDF** | 1-cycle registered LUTRAM / 2-cycle BRAM `DO_REG` delay lines; arbitrary inter-frame gaps with zero drain stalls; **296-cycle** 128-pt latency and **6 DSP48E1** |
| `P = 2, 4, 8` (`P_LOG2=1..3`) | [`fft_ssr_core.v`](../rtl/fft_ssr_core.v) | Mixed-radix DIF **SSR MDC** | Inlined AAGU + circular shift + single-port `READ_FIRST` banks ([`fft_stage.v`](../rtl/fft_stage.v)); pipelined R=1/2/3 butterflies ([`fft_bf.v`](../rtl/fft_bf.v)); lookahead control ([`fft_ctrl.v`](../rtl/fft_ctrl.v)); optional natural-order ping-pong BRAM reorder ([`fft_reorder.v`](../rtl/fft_reorder.v)) |

### Module Hierarchy

```text
fft_axis_top (Byte-aligned AMBA AXI4-Stream + 2-entry skid + 16-deep FWFT elastic FIFO)
 ├── [P_LOG2 == 0] fft_r22sdf_core
 │    ├── fft_mem     (SDP BRAM w/ DO_REG & registered LUTRAM)
 │    ├── fft_bf      (BF2I / BF2II / balanced CSD W8 / convergent rounding)
 │    └── fft_cmult   (8-cycle 3-mult DSP48 rotator + static fft_tw_rom.vh)
 └── [P_LOG2 >= 1] fft_ssr_core
      ├── fft_ctrl    (Lookahead stage counters & frame direction queue)
      ├── fft_stage   (AAGU + RCS/LCS + SP READ_FIRST banks + fft_bf + fft_twiddle)
      │    ├── fft_mem
      │    ├── fft_bf
      │    └── fft_twiddle (Shared dual-port ROM pool + 0-DSP W4/W8 + 8-cycle fft_cmult)
      └── fft_reorder (Optional natural-order ping-pong BRAM output buffer)
```

---

## 2. AMBA AXI4-Stream Interface & Flow Control

### 2.1 Fixed 8-Bit Byte-Aligned `TDATA`

Per AMBA IHI 0051A, both `s_axis_tdata` and `m_axis_tdata` are rounded up to 8-bit byte boundaries:

- Payload widths: `S_RAW_W = 2 × W_IN × P`, `M_RAW_W = 2 × WO × P`;
- Port widths: `TDATA_W = ((RAW_W + 7) / 8) × 8`;
- Lane `l` (`0 <= l < P`) layout: `[2*W*l +: W]` is signed `Re`, `[2*W*l + W +: W]` is signed `Im`;
- Upper padding bits `[M_TDATA_W-1 : M_RAW_W]` on `m_axis_tdata` are strictly driven to `0` (verified by both SVA and open-source testbench assertions); upper pad bits on `s_axis_tdata` are ignored.

Examples:
- `P=1, W_IN=14`: `S_RAW_W=28 → s_axis_tdata[31:0]` (`[31:28]` ignored); unscaled `WO=22`: `M_RAW_W=44 → m_axis_tdata[47:0]` (`[47:44] = 4'b0`);
- `P=4, W_IN=14`: `S_RAW_W=112 → s_axis_tdata[111:0]` (exact 14-byte width, zero padding).

### 2.2 Zero Combinational Paths (Skid Buffer + FWFT Elastic FIFO)

To close timing cleanly at 200 MHz (`P=1`) and 150+ MHz (`P=8`) on Artix-7 -1:

1. **2-Entry Input Skid Buffer**: `s_axis_tready` is driven directly by registered `s_ready_q`, breaking all combinational loops from `s_axis_tvalid` and `m_axis_tready`;
2. **16-Deep Output FWFT Elastic FIFO**: Under backpressure (`m_axis_tready = 0`), output registers hold `m_axis_tvalid`/`tdata`/`tlast`/`tuser` strictly stable while buffering core beats into the 16-entry FIFO. Once `fifo_cnt_next >= 10`, registered `prog_full_q` asserts and synchronously deasserts `core_ce_q` (`max_fanout = 128`) on the next clock edge, leaving 6 entries of headroom against overflow;
3. **External Packet Buffering**: v2 intentionally omits an internal full-frame ping-pong buffer to save BRAM and latency. If an upstream producer can stall mid-frame while waiting for a prior frame's output, insert a standard **AXI4-Stream Data FIFO in Packet Mode** ahead of `fft_axis_top`.

### 2.3 Direction Control & Framing Diagnostics

- **FFT / IFFT Selection**: `s_axis_tuser` is latched on beat 0 of every accepted frame (`0` = FFT, `1` = IFFT) and propagated through the pipeline to `m_axis_tuser`, supporting zero-bubble alternating FFT/IFFT streams;
- **Fixed Framing & `err_tlast`**: Input beats are counted modulo `M = N / P`. If `s_axis_tlast != (accepted_index == M - 1)` on any input handshake, `err_tlast` pulses high for 1 clock cycle without disturbing the fixed `M`-beat frame cadence.

---

## 3. Fixed-Point Arithmetic, Dual Scaling & Twiddles

### 3.1 Transform Definitions & Dual Scaling

- **Forward FFT**: `Y[k] = sum_{n=0}^{N-1} x[n] · exp(-j 2πnk/N)`;
- **Inverse FFT**: Computed via input/output complex conjugation on the forward core: `conj(FFT(conj(x))) = N · IFFT(x)`;
- **Unscaled (`SCALING_MODE = 0`)**: Full bit growth across every stage (`WO = W_IN + 1 + N_LOG2`), overflow-free for all inputs;
- **Block-Scaled $1/N$ (`SCALING_MODE = 1`)**: Stage-by-stage `>> R` scaling (total $1/N$), fixed output width `WO = W_IN + 1`; IFFT output equals normalized `IFFT(x)`.

All intermediate stages retain `W_FRAC` (default 4) fractional guard bits, and all width reductions use unbiased **half-to-even convergent rounding**.

### 3.2 Pure 3-Multiplier DSP48 & Single Symmetric Quarter-Wave ROM

- Non-trivial twiddles with period $2^{NB} \ge 16$ use an 8-cycle 3-multiplier DSP48 complex rotator ([`fft_cmult.v`](../rtl/fft_cmult.v)): quadrant pre-rotation to $[0, \pi/2)$ followed by `P1 = (x - y)·C`, `P2 = y·(C - S)`, `P3 = x·(C + S)`, reconstructing `Re = P1 + P2`, `Im = P3 - P1`;
- Twiddle coefficients come from pure Verilog-2001 static functions in [`rtl/include/fft_tw_rom.vh`](../rtl/include/fft_tw_rom.vh) (generated and 0-ULP self-verified by [`scripts/gen_twiddle_rom.py`](../scripts/gen_twiddle_rom.py)): a single 512-entry 38-frac-bit master cosine table with exact sine symmetry `sin(idx) = (idx == 0) ? 0 : cos(512 - idx)`;
- Default `TW_W = 18` fits a single 18-bit DSP48E1 B-port; select `TW_W = 25` for wide-input or long unscaled high-SQNR designs;
- $W_4$ (1-cycle swap/negate) and $W_8$ (5-cycle balanced ternary CSD `fft_csd_w8` in [`fft_bf.v`](../rtl/fft_bf.v)) consume **0 DSPs**.

---

## 4. Measured Empty-Pipeline Latencies

Measured clock cycles from first input handshake (`s_axis_tvalid && s_axis_tready`) to first output handshake (`m_axis_tvalid && m_axis_tready`) on an empty pipeline under continuous streaming (`W_FRAC=4, TW_W=18, BAW=7`, verified identically in Icarus Verilog and ModelSim):

| Transform `N` | Lanes `P` | Beats/Frame `M` | Core | `OUT_REORDER=1` (Natural) | `OUT_REORDER=0` (Native) |
|---:|---:|---:|---|---:|---:|
| 128 | 1 | 128 | R2^2 SDF | **296 cyc** | **166 cyc** |
| 128 | 2 | 64 | SSR MDC | **322 cyc** | **255 cyc** |
| 128 | 4 | 32 | SSR MDC | **154 cyc** | **121 cyc** |
| 128 | 8 | 16 | SSR MDC | **94 cyc** | **77 cyc** |
| 256 | 1 | 256 | R2^2 SDF | **558 cyc** | **300 cyc** |
| 256 | 2 | 128 | SSR MDC | **593 cyc** | **462 cyc** |
| 512 | 4 | 128 | SSR MDC | **500 cyc** | **369 cyc** |
| 1024 | 1 | 1024 | R2^2 SDF | **2108 cyc** | **1082 cyc** |
| 2048 | 1 | 2048 | R2^2 SDF | **4164 cyc** | **2114 cyc** |
| 2048 | 8 | 256 | SSR MDC | **876 cyc** | **617 cyc** |

> Analytical core latency for `P >= 2` is defined in [`rtl/include/fft_plan.vh`](../rtl/include/fft_plan.vh) (`fp_mc_eop_cfg`); the AXI4-Stream wrapper adds ~3–4 cycles for input skid and output registering.

---

## 5. Verification & Signoff Closure

| Layer | Toolchain | Scope | Evidence |
|---|---|---|---|
| **Zero-License OSS Regression** | Icarus Verilog (`-g2005 -Wall`) + NumPy | 14 orthogonal configs (84 FFT/IFFT frames), `P=1,2,4,8`, `W_IN=8..24`, backpressure/bubbles/gaps, zero-pad checks, `TLAST` fault injection, mid-frame reset recovery | [`results/oss_sim_summary.txt`](../results/oss_sim_summary.txt) (14/14 PASS) |
| **UVM 1.2 Full Matrix** | ModelSim SE-64 10.5 | 18 configs (370 frames), bidirectional SVA, 0-LSB bit-exact fixed-point ref + active SQNR/RMS gates, two-phase TLAST/reset fault recovery, 5D + 3 cross functional coverage | [`results/v2_uvm_summary.txt`](../results/v2_uvm_summary.txt) (18/18 PASS, 100% cov) |
| **3-Way Full Matrix** | Vivado 2022.2 + MATLAB R2025a + ModelSim | 8 orthogonal cases (29 variants), identical 5-frame vectors + 100 MHz OOC utilization/timing | [`results/full_matrix_benchmark.csv`](../results/full_matrix_benchmark.csv) |
| **Routed P&R Signoff** | Vivado 2022.2 Place & Route | `xc7a35t` 200 MHz (`P=1 N=128`) & `xc7a200t` 150 MHz (`P=8 N=2048`), positive WNS/WHS & 0/0 Methodology warnings | [`results/v2_routed_pr_summary.csv`](../results/v2_routed_pr_summary.csv) |
