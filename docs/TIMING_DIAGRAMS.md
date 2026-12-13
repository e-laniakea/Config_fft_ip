# Config_fft_ip · Interface timing

[Home](../README.md) · [中文](TIMING_DIAGRAMS_CN.md) · [Architecture](ARCHITECTURE.md) · [Regression](../results/axis_buffer.txt)

`s_axis_tuser` is captured on the first transfer of each frame: 0 selects FFT, 1 selects IFFT. Frame A is an FFT and B an IFFT; Y and Z name their output **beats**, not numerical results. The example packs four complex samples into each of 32 transfers. `core_ce` and `core_sop` are internal probes. FB abbreviates `FRAME_BUFFER_EN`.

**Reading the figures.** In cycle traces, Cn is the value sampled at rising edge n, before register updates. The first cell starts at the leftmost tick. A change caused by Cn appears at Cn+1. Illustrations compress time; do not infer electrical limits. X means ignored or unspecified, Z means high impedance. Payloads and addresses are hexadecimal; counters are decimal.

## Index

- [FFT-01 · Reset and first accept](#fft-01)
- [FFT-02 · Native frame and latency](#fft-02)
- [FFT-03 · AXI4-Stream frame](#fft-03)
- [FFT-04 · Input bubbles](#fft-04)
- [FFT-05 · Stall on the final beat](#fft-05)
- [FFT-06 · FFT to IFFT](#fft-06)
- [FFT-07 · Four lanes per transfer](#fft-07)
- [FFT-08 · Early and missing TLAST](#fft-08)
- [FFT-09 · Partial next frame](#fft-09)

## FFT-01

**Reset and first accept** · Cycle trace · [WaveJSON](timing/src/fft-01.json) · [SVG](timing/svg/fft-01.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-01 · Reset and first accept](timing/svg/fft-01.svg)

At C3 the first word enters the input register. C4 announces SOP internally; A1 waits until C5.

## FFT-02

**Native frame and latency** · Illustration / selected events · [WaveJSON](timing/src/fft-02.json) · [SVG](timing/svg/fft-02.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · ce=1`

![FFT-02 · Native frame and latency](timing/svg/fft-02.svg)

C3 accepts SOP; present A0 on the next enabled edge C4. Y0 is sampled at C199: 195 enabled intervals. With ce low, do not count held levels twice.

## FFT-03

**AXI4-Stream frame** · Illustration / selected events · [WaveJSON](timing/src/fft-03.json) · [SVG](timing/svg/fft-03.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-03 · AXI4-Stream frame](timing/svg/fft-03.svg)

A0 enters at C3. The first output transfers at C201 (198 clocks). A31 closes the input frame; Y31 closes the output at C232. Edge numbers jump over omitted beats.

## FFT-04

**Input bubbles** · Cycle trace · [WaveJSON](timing/src/fft-04.json) · [SVG](timing/svg/fft-04.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-04 · Input bubbles](timing/svg/fft-04.svg)

C7 still consumes the staged word. C8–C10 pause the core; the C10 handshake refills staging. Only accepted words advance the frame index.

## FFT-05

**Stall on the final beat** · Cycle trace · [WaveJSON](timing/src/fft-05.json) · [SVG](timing/svg/fft-05.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-05 · Stall on the final beat](timing/svg/fft-05.svg)

READY drops at C232. Y31, TLAST and TUSER stay stable through C235, when the sink finally accepts Y31. Z0 follows at C236.

## FFT-06

**FFT to IFFT** · Illustration / selected events · [WaveJSON](timing/src/fft-06.json) · [SVG](timing/svg/fft-06.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-06 · FFT to IFFT](timing/svg/fft-06.svg)

Two different time windows. B0 selects IFFT on C36, directly after A31. The corresponding output tag changes on Z0, not on the last FFT beat.

## FFT-07

**Four lanes per transfer** · Illustration / selected events · [WaveJSON](timing/src/fft-07.json) · [SVG](timing/svg/fft-07.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1`

![FFT-07 · Four lanes per transfer](timing/svg/fft-07.svg)

Logical beat indices, not simultaneous I/O. Lane 0 occupies the least significant bits. Each lane packs {imag,real}: 28 bits in, 44 out. Output bins assume natural order.

## FFT-08

**Early and missing TLAST** · Cycle trace · [WaveJSON](timing/src/fft-08.json) · [SVG](timing/svg/fft-08.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-08 · Early and missing TLAST](timing/svg/fft-08.svg)

A29 asserts TLAST early (flag C34); A31 omits it (flag C36). Neither event changes the 32-transfer frame boundary.

## FFT-09

**Partial next frame** · Illustration / selected events · [WaveJSON](timing/src/fft-09.json) · [SVG](timing/svg/fft-09.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1`

![FFT-09 · Partial next frame](timing/svg/fft-09.svg)

Both sources stop after B0. Streaming freezes the pipeline. With two banks, complete A drains despite partial B: first output at C232, 229 clocks after C3.

## Editing and rendering

Open any [source](timing/src/) in WaveDrom Editor. Save strict JSON (no comments). For consistent white backgrounds and standalone SVG files, run the following from the repository root. Requires Python 3.9+, a trusted Windows WaveDrom Editor 3.5.0 executable with bundled JavaScript, and Chrome or Edge. Set `WAVEDROM_BROWSER` for a custom browser path. No npm install required.

```powershell
.\scripts\render_timing.ps1 -Editor 'C:\Tools\WaveDrom\wavedrom-editor.exe'
```

Replace the example path with your local executable. Commit both JSON and SVG. Rendering updates the drawings only; it does not run RTL simulations or update the prose.
