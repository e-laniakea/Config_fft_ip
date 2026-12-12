# Config_fft_ip architecture and integration

[中文](ARCHITECTURE_CN.md) · [Project overview](../README.md)

The core processes `N = 2^N_LOG2` complex samples in `M = N/P` transfers, with `P = 2^P_LOG2` samples per transfer. It supports 128 through 2048 points in powers of two and 1, 2, 4 or 8 lanes. With continuous input, a ready receiver and a filled pipeline, throughput is `P × f_clk` complex samples per second.

## Choosing the input interface

| Interface | When to use it | Effect of gaps |
|---|---|---|
| [Native stream](../rtl/fft_ssr_top.v) | The source can supply one full frame on successive enabled edges. | Deasserting `ce` freezes all in-flight frames. |
| [AXIS](../rtl/fft_ssr_axis_top.v), `FRAME_BUFFER_EN=0` (default) | A one-beat input register is sufficient and the source will finish any frame it starts. | An empty input register during an active frame stalls the entire core. |
| AXIS, `FRAME_BUFFER_EN=1` | The source might pause partway through a frame while it waits for an earlier result. | Only complete frames enter the core. Earlier results can drain while a later frame remains incomplete. |

On the native interface, assert `sop` when `ce && sop_ready` is true. The next enabled edge accepts sample group zero. A new `sop` on the last enabled input beat starts the next frame without a gap. Sample `first_out`, `last_out` and `valid_out` on enabled edges. The controller captures `fft_ifft` per frame and maintains separate direction and occupancy histories, so overlapping FFT and IFFT frames can alternate.

On AXIS, each `tvalid && tready` rising edge transfers one beat. Lane zero occupies the least significant bits. Each lane packs `{imaginary, real}` in two signed fields of equal width. The bus widths are exactly `2 × P × W_IN` and `2 × P × WO` bits. Add padding in an adapter if the connected interconnect requires whole bytes. The first accepted `s_axis_tuser` selects FFT (`0`) or IFFT (`1`) for the entire frame. The output returns this tag throughout the frame.

The wrapper counts accepted transfers modulo `M`. Early or missing `s_axis_tlast` asserts the registered `frame_error` for the cycle after the offending transfer. The wrapper preserves the data and the fixed frame boundary. A stalled output holds `tvalid`, `tdata`, `tlast` and `tuser` until accepted. Synchronous active-high `rst` blocks input acceptance and clears pending transfers, frame counters and tags. Restart at the beginning of a frame.

**Partial-frame example.** If the source sends all of A and one beat of B, then waits for A, the default mode can leave both sides waiting. Buffered mode lets A drain when the receiver is ready. Two logical banks store `2 × N` complex samples, or `4 × N × W_IN` data bits, plus control and tags. The final accepted input commits a bank. A synchronous read at `sop` prefetches beat zero. The last prefetch releases the bank once its data is in the read register. If both banks are committed, the wrapper deasserts input ready until a bank becomes free. Downstream backpressure can still stop the core.

## Frame order and arithmetic

The [mixed-radix plan](../rtl/include/fft_ssr_plan.vh) uses `pc = max(1, P_LOG2)`, `Pc = 2^pc` internal lanes and `Mc = N/Pc` internal beats. For `P=1`, a gearbox joins successive input pairs and serializes output pairs. The two-lane core then advances on alternate enabled clocks while busy.

The first and last decimation-in-frequency stages use radix `Pc`. The middle stages consume `N_LOG2 - 2 × pc` bits, placing any shorter digit first. The default 2048-point, eight-lane plan is `8 × 4 × 8 × 8`. Each [stage](../rtl/fft_ssr_stage.v) permutes lanes into memory banks, reads the prior block and applies a butterfly. A bank can read and write the same row on one edge. [Memory](../rtl/fft_ssr_mem.v) must return the old value in this case. The RTL selects a registered block RAM read when the row address width is at least `BAW` and an asynchronous distributed RAM read otherwise.

`OUT_REORDER=1` uses a separate two-frame [output memory](../rtl/fft_ssr_out_reorder.v) to emit bins in natural order. With `OUT_REORDER=0`, raw sample index `i` maps to a bin as follows.

1. Place the low `pc` bits of `i` in the high `pc` bits of the bin.
2. For each remaining index bit `i[pc+q]`, copy it to bin bit `fp_cyclab(N_LOG2, pc, q)`.

For `N=128, P=1`, natural bin 11 appears at raw index 52. This mapping also applies to the serialized pair. Bypassing reorder saves `Mc + fp_rdlat(N_LOG2 - pc + 1, BAW) + 1` internal enabled cycles. Double that saving for the scalar interface.

The [core](../rtl/fft_ssr_core.v) computes an unscaled forward transform or `conj(FFT(conj(x)))`. Divide the inverse result by `N` externally for a normalized IFFT. Each output component is `WO = W_IN + 1 + N_LOG2` bits. The input sign extension permits conjugating the most negative value. Intermediate stages keep `W_FRAC` fractional bits, then [round ties to even](../rtl/fft_ssr_round.v).

### Twiddle options

| `TW_ARCH` | Arithmetic | Enabled cycles per inter-stage rotation |
|---|---|---|
| `0` | [Shift-and-add CORDIC](../rtl/fft_ssr_cordic.v), exact quadrant bypass | `ITER + 3` |
| `1` | [Quarter-wave ROM](../rtl/fft_ssr_cmult.v), four real products | 8 |
| `2` | Same coefficients, three real products and pre-adders | 8 |

CORDIC retains the 24-bit input angle and appends four fractional bits internally. Its 28-bit arctangent constants reduce accumulated phase error. For `ITER >= 16` the last stage selects zero, one or two times the nominal small-angle shift according to the remaining phase. This keeps the pipeline length unchanged. Gain compensation uses the shift-and-add coefficient `10188014 / 2^24`. The radix-8 butterfly separately approximates `1/√2` with `11863283 / 2^24`.

Both DSP modes use the quadrant-rotated pair `(x,y)` and quarter-wave coefficients `C,S` scaled by `2^(TW_W-2)`. Four products give `Re = xC - yS` and `Im = xS + yC`. Three products give the same expressions via `T = (x+y)C`, `Re = T - y(C+S)` and `Im = T - x(C-S)`. The sum `x+y` has an extra sign bit. Both paths round once, ties to even, after combining their products. The number of physical DSP blocks depends on operand widths and synthesis mapping.

For the 128-point, single-lane, 14-bit [Artix-7 synthesis run](../results/hardware_metrics.csv), the three-product implementation used 34 DSP blocks versus 44 for the four-product implementation. Both unbuffered paths took 646 clocks and produced the same [five-frame accuracy metrics](../results/accuracy_metrics.csv). Recheck resource mapping for other widths and targets.

## Latency from an empty pipeline

Count rising-edge intervals, assuming the source keeps valid asserted, the sink stays ready and the native clock enable stays high. Let `Lcore = fp_mc_eop_cfg(N_LOG2, pc, fp_twlat(TW_ARCH, ITER), BAW, OUT_REORDER)`. The [controller](../rtl/fft_ssr_mcl.v) tracks `floor(Lcore / Mc) + 2` prior windows.

| Measurement | Clock intervals |
|---|---|
| Native beat zero to first downstream sample, `P >= 2` | `Lnative = Lcore` |
| Same measurement, `P = 1` | `Lnative = 2 × Lcore + 1` |
| First AXIS input handshake to first output handshake, streaming | `Lnative + 3` |
| Same AXIS measurement, buffered | `Lnative + M + 2` |

The native count starts with data, one enabled edge after `sop`. The AXIS count includes input staging, frame announcement and the registered output. Buffering adds `M - 1` clocks to the streaming count. For `N=2048, P=8, TW_ARCH=2, OUT_REORDER=1` the [measured latencies](../results/axis_buffer.txt) are 859 native, 862 streaming and 1117 buffered clocks. Stalls and waiting for a new input window can add latency.

## Verification and limits

| Check | Evidence and scope |
|---|---|
| [Native sweep](../results/sweep_summary.txt) | 63 configurations with adjacent FFT and IFFT impulses. It samples all lane counts, rotation modes and reorder choices at 128 and 2048 points, plus selected intermediate lengths. |
| [AXIS tests](../results/axis_buffer.txt) | Five configurations in both input modes cover contiguous frames, a partial next frame, malformed TLAST, backpressure and reset. |
| [UVM regression](../results/uvm_summary.txt) | 20 configurations and 255 checked frames, including 24-bit DC inputs with 36-bit outputs. These DC cases establish monitor width and sign handling. Full-scale accuracy on other spectra needs separate tests. |
| [DSP equivalence](../results/dsp_equiv.txt) | [Python and Icarus](../scripts/run_dsp_equiv.py) compared 180,589 outputs in 21 configurations with an independent full-circle integer reference. Four deliberate faults in temporary copies were detected. |
| [Formal checks](../results/formal_summary.txt) | [Yosys induction](../scripts/run_formal.py) proves the listed wrapper safety properties for `N=128`, `P=1,8` and both input modes, assuming reset on the first edge. Core responses are unconstrained. Numerical correctness and eventual output require separate checks. |

The [UVM scoreboard](../tb/uvm/fft_uvm_pkg.sv) retains signed samples through 36 bits, decodes native order independently and compares each bin with a double-precision DFT. It measures actual gaps, bubbles and output stalls on checked frames. The [runner](../scripts/run_uvm.ps1) requires a pass message and zero error and fatal counts. To reproduce the RTL default configuration, run the following command from the project root.

```powershell
./scripts/run_uvm.ps1 -NLog2 11 -PLog2 3 -WIn 14 -TwArch 0 -OutReorder 1 -FrameBufferEn 0
```

The 14-frame run measured a maximum complex error of **1.618 LSB** and a minimum finite SQNR of **111.12 dB** at the existing 4 LSB and 95 dB limits. These values describe this test set. Recheck the error budget for each input range and precision setting. The [Vivado comparison](../bench/vivado/synth_compare.tcl) measures out-of-context synthesis. Validate the integrated design with actual I/O constraints and post-route setup and hold checks.
