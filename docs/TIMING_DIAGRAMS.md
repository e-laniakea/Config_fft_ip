# Config_fft_ip (v2) · Interface Timing Diagrams

[Overview](../README.md) · [中文](TIMING_DIAGRAMS_CN.md) · [Architecture](ARCHITECTURE.md) · [OSS Sim Summary](../results/oss_sim_summary.txt)

This guide documents the cycle-accurate AMBA AXI4-Stream timing of `fft_axis_top` (v2), verified against Icarus Verilog RTL simulation. All registers update on rising `aclk` with synchronous active-low `aresetn`. `s_axis_tuser` is latched on beat 0 of every frame (`0` = FFT, `1` = IFFT). `A`/`B` denote input frame beat indices and `Y`/`Z` denote corresponding output beat indices. `core_ce_q`, `core_sop`, `b0_v`, `fifo_cnt`, and `prog_full_q` are internal observation points.

**Reading the diagrams**: Cycle-accurate plots (FFT-01, FFT-04, FFT-08) show values sampled just before rising edge `Cn`; state changes caused by `Cn` appear at `Cn+1`. Diagrams with `//` breaks omit steady-state middle beats. Re-render all standalone SVGs offline with `python scripts/render_timing.py`.

## Index

- [FFT-01 · Synchronous Active-Low Reset & First Handshake](#fft-01)
- [FFT-02 · Single-Stream P=1 Radix-2² SDF Frame & Latency](#fft-02)
- [FFT-03 · Multi-Lane P=4 SSR MDC Frame & Latency](#fft-03)
- [FFT-04 · Mid-Frame Input Bubbles & Skid Buffer Drain](#fft-04)
- [FFT-05 · Output Backpressure & 16-Deep FWFT Elastic FIFO Decoupling](#fft-05)
- [FFT-06 · Back-to-Back Alternating FFT & IFFT Frames](#fft-06)
- [FFT-07 · AMBA 8-Bit Byte-Aligned TDATA Lane Packing](#fft-07)
- [FFT-08 · Early & Missing TLAST Framing Diagnostics](#fft-08)

---

## FFT-01

**Synchronous Active-Low Reset & First Handshake** · Cycle-accurate · [WaveJSON](timing/src/fft-01.json) · [SVG](timing/svg/fft-01.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-01 · Reset and First Handshake](timing/svg/fft-01.svg)

While `aresetn = 0`, both `s_axis_tready` and `m_axis_tvalid` stay low. After reset releases at `C2`, registered `s_axis_tready` asserts at `C3` and accepts beat `A0`. `C4` accepts `A1` while asserting internal `core_sop`; at `C5`, the 2-entry skid buffer shifts `A0` into the SSR core and `A1` into `b0` with a single-cycle `s_axis_tready = 0` (`A2` held), then accepts continuously from `C6` onward.

## FFT-02

**Single-Stream P=1 Radix-2² SDF Frame & Latency** · Key events · [WaveJSON](timing/src/fft-02.json) · [SVG](timing/svg/fft-02.svg)

`N=128 · P=1 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-02 · P=1 Frame Transfer](timing/svg/fft-02.svg)

`C3` accepts `A0` and `C130` finishes beat `A127` with `s_axis_tlast = 1`. The first output beat `Y0` appears at `C299` (**exact 296-cycle latency**) and `Y127` finishes at `C426` with `m_axis_tlast = 1`.

## FFT-03

**Multi-Lane P=4 SSR MDC Frame & Latency** · Key events · [WaveJSON](timing/src/fft-03.json) · [SVG](timing/svg/fft-03.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-03 · P=4 Frame Transfer](timing/svg/fft-03.svg)

Each frame takes `M = 128 / 4 = 32` beats. `C3` accepts `A0`, `C35` finishes `A31` (`s_axis_tlast = 1`), `C157` outputs `Y0` (**exact 154-cycle latency**), and `C188` outputs `Y31`.

## FFT-04

**Mid-Frame Input Bubbles & Skid Buffer Drain** · Cycle-accurate · [WaveJSON](timing/src/fft-04.json) · [SVG](timing/svg/fft-04.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-04 · Input Bubbles](timing/svg/fft-04.svg)

When `s_axis_tvalid` drops at `C6`, skid slot `b0` still drains `A1` into the core. During `C7–C9`, `b0_v = 0` and `core_ce_q = 0` cleanly freeze the pipeline. When `s_axis_tvalid` returns at `C9` with `A2`, `core_ce_q` resumes synchronously at `C10` with zero dropped beats.

## FFT-05

**Output Backpressure & 16-Deep FWFT Elastic FIFO Decoupling** · Key events · [WaveJSON](timing/src/fft-05.json) · [SVG](timing/svg/fft-05.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-05 · Output Backpressure](timing/svg/fft-05.svg)

When downstream deasserts `m_axis_tready`, `m_axis_tvalid` and `Y1` remain strictly stable. The internal 16-deep FIFO absorbs core beats up to `fifo_cnt = 10`, asserting registered `prog_full_q` and synchronously stalling `core_ce_q` on the next edge (`fifo_cnt` settles at `11/16`, leaving 5 headroom slots) with **zero combinational path** from `m_axis_tready`. Once `m_axis_tready` returns, `Y1, Y2, ...` pop immediately and `core_ce_q` resumes automatically.

## FFT-06

**Back-to-Back Alternating FFT & IFFT Frames** · Key events · [WaveJSON](timing/src/fft-06.json) · [SVG](timing/svg/fft-06.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-06 · Alternating FFT and IFFT](timing/svg/fft-06.svg)

Frame A (`A0..A31`, `s_axis_tuser = 0` FFT) is followed immediately by Frame B (`B0..B31`, `s_axis_tuser = 1` IFFT) with zero idle cycles. Output transitions seamlessly from `Y31` (`m_axis_tuser = 0`) to `Z0..Z31` (`m_axis_tuser = 1`).

## FFT-07

**AMBA 8-Bit Byte-Aligned TDATA Lane Packing** · Bitfield · [WaveJSON](timing/src/fft-07.json) · [SVG](timing/svg/fft-07.svg)

![FFT-07 · Byte-Aligned Lane Packing](timing/svg/fft-07.svg)

Lane `l` (`0 <= l < P`) is packed at `[2*W*l +: 2*W] = {Im, Re}`, and total `TDATA` width is rounded up to a multiple of 8 bits:
- `P=4, W_IN=14`: `S_RAW_W = 112` (exact 14 bytes, shown above);
- `P=1, W_IN=14`: `S_RAW_W = 28 → s_axis_tdata[31:0]` (`[31:28]` ignored on input); unscaled `WO=22` gives `M_RAW_W = 44 → m_axis_tdata[47:0]` with `[47:44] = 4'b0000`.

## FFT-08

**Early & Missing TLAST Framing Diagnostics** · Cycle-accurate · [WaveJSON](timing/src/fft-08.json) · [SVG](timing/svg/fft-08.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-08 · Early and Missing TLAST](timing/svg/fft-08.svg)

An early `s_axis_tlast = 1` on beat `A3` triggers a 1-cycle `err_tlast` pulse on the following edge; a missing `s_axis_tlast = 0` on beat `A31` triggers a second 1-cycle `err_tlast` pulse on the next edge. Fixed 32-beat framing and `m_axis_tlast` remain completely unaffected.
