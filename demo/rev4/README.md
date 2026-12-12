# Wide FFT accuracy and hardware comparison

See the [case data](../measurements/comparison.csv) and [image digests](../measurements/images.csv). Use the [standalone runner](../STANDALONE.md) to generate fresh images and capture your own packet logs before replay.

[中文](README_CN.md) · [Accuracy table](evidence/comparison.csv) · [Legacy UVM](evidence/legacy/summary.json) · [New UVM](evidence/revised/summary.json)

See the [hardware readback report](BOARD.md) for COM8 results, protocol checks, loaded images and accuracy decisions. Run `python -B demo/rev4/board_results.py` to replay the captured packets offline and regenerate the charts.

## Measured accuracy

![Comparison of seven 24-bit forward and inverse transform cases](evidence/precision.png)

ModelSim SE-64 10.5 with UVM 1.2 ran 12 full-scale complex tones per configuration. Bins 7, 13, 127, 85, 1 and 39 were sent first as FFT frames and then again as unscaled IFFT frames. Real and imaginary samples were rounded independently after scaling by `2^(W_IN-1)-1`. The UVM scoreboard computed a double-precision DFT of the observed input. Python independently compared the output files against NumPy. Peak is the largest complex error magnitude in output LSBs. SQNR uses the ratio of frame signal power to frame error power. The table shows worst values over all 12 frames.

| N / lanes / input bits | Architecture | Previous peak | New peak | New minimum SQNR, dB |
|---|---|---:|---:|---:|
| 2048 / 8 / 24 | CORDIC | 1657.448 | 1.857 | 182.34 |
| 2048 / 8 / 24 | DSP, three and four products | 844.303 | 1.763 | 182.40 |
| 2048 / 8 / 14 | CORDIC | 1.934 | 1.934 | 121.65 |
| 2048 / 8 / 14 | DSP, three and four products | 1.656 | 1.656 | 122.06 |
| 128 / 1 / 24 | CORDIC | 259.676 | 0.691 | 174.85 |
| 128 / 1 / 24 | DSP, three and four products | 51.624 | 0.755 | 174.60 |
| 128 / 1 / 14 | DSP, three products | 0.764 | 0.764 | 114.64 |

Thirteen additional cases and 156 frames met the original 4 LSB and 95 dB criteria. These include 15-bit inputs and `ITER=24, W_FRAC=8` with 24-bit CORDIC. All seven 24-bit cases reproduced the issue with the [old RTL](evidence/baseline/summary.json). The 8-bit and 14-bit comparisons produced byte-identical output files before and after the change. Four reduced-resolution experiments and 48 frames are listed separately. Results apply to the tested inputs and configurations.

## Design choices

A full-scale coherent tone can reach roughly `N × 2^(W_IN-1)`, or about `2^34` for 24-bit, 2048-point input. Quantizing a rotation coefficient to the previous 23 fractional bits can introduce hundreds of output LSBs at that magnitude. DC exercises trivial rotations. The high-precision DSP setting now carries four fractional bits beyond the coherent amplitude exponent. The multi-stage result is checked against the same inputs.

- Inputs of 14 bits or less retain their coefficient and micro-rotation paths. Above 14 bits, the radix-8 butterfly uses 40 fractional bits for its shift-add approximation to `1/sqrt(2)`.
- For these wider inputs, `TW_W=25` selects 40-bit DSP coefficients with 38 fractional bits. Each rounded value is split into high and low parts before conversion to avoid the signed 32-bit limit of `$rtoi`. Explicit widths below 25 retain their specified coefficient precision.
- At `ITER>=22`, wide CORDIC uses a 44-bit internal phase, a gain constant with 40 fractional bits, and two shift-add rotations in each of the last 14 stages. Top-level ports, parameter order, latency, clock enables and scaling are unchanged. Wider multipliers and combinational paths can increase resource use and timing pressure. Rebuild the target application. Low bits may change at widths above 14.

## Reduced-resolution experiments

All four 128-point, single-lane cases below **failed the original accuracy limits**. A separate `fft_resolution_test` runs only on these four configurations. The original `fft_benchmark_test` and `fft_full_regression_test` retain 4 LSB and 95 dB. The [strict controls](evidence/strict_edges/summary.json) replay the same inputs. Outputs from both tests must match byte for byte. Every component must also match a separate [integer model](integer_model.py) using iterative radix-2 DIF, independent coefficients, shifts and rounding. Each RTL revision matched 16,896 complex bins in 11 single-lane cases.

| All other parameters at defaults | Peak, LSB | Minimum SQNR, dB | Original criterion missed |
|---|---:|---:|---|
| CORDIC, 8-bit input | 0.949 | 77.34 | SQNR |
| CORDIC, 14 bits, ITER=8 | 7268.445 | 41.31 | Peak and SQNR |
| Four-product DSP, 14 bits, TW_W=8 | 11323.431 | 33.06 | Peak and SQNR |
| CORDIC, 14 bits, W_FRAC=0 | 15.071 | 89.50 | Peak and SQNR |

Characterization budgets apply to these full-scale tones only. For 8-bit samples use one LSB RMS error and `20 log10(A sqrt(128))` dB with `A=2^(W_IN-1)-1`. Peak stays at 4 LSB. Without fractional guards, six propagation weights sum to `64+32+16+8+4+2=126`. The peak and RMS budgets are 126 and `sqrt(126)` LSB. For eight CORDIC steps the residual estimate is `1/128+0.000011`, including finite gain. For 8-bit coefficients use `sqrt(0.5)/64`. The latter two estimates use `(1+e)^5−1` over five nontrivial rotation stages plus 5 LSB for rounding. All four experiments still require exact component agreement with the integer model.

## Regression coverage

| Test | Result |
|---|---|
| [Original UVM](evidence/legacy/summary.json) | 20 configurations and 255 frames, including output reordering, reset, backpressure and full-scale DC |
| [Native ports](evidence/native/summary.txt) | 63 mixed-direction and latency checks, plus two TLAST diagnostics |
| [AXIS](evidence/axis_buffer.txt) | 10 cases including both input buffers, long pauses and malformed TLAST |
| [Original DSP equivalence](evidence/dsp_legacy.txt) | 21 configurations, 180,589 outputs and four detected mutations |
| [40-bit coefficients](evidence/dsp_wide.txt) | 10 ROM periods, 42,069 outputs, both DSP paths matched the integer reference |

## 2048-point, eight-lane CORDIC OOC synthesis

Vivado 2022.2, `xc7a200tsbg484-1`, 100 MHz, top level `fft_ssr_axis_top`. Only the clock is constrained. Neither design has unconstrained internal endpoints. Board I/O delays are outside this test. The 24-bit design used 94.89% of the LUTs. Placement and routing on the 200T remain unverified.

| Width | LUTs | FFs | BRAM | DSPs | Estimated WNS / WHS (ns) |
|---|---:|---:|---:|---:|---:|
| [14](../measurements/ooc14_util.txt) | 62,077 | 50,710 | 20 | 0 | [+3.234 / +0.253](../measurements/ooc14_timing.txt) |
| [24](../measurements/ooc24_util.txt) | 127,719 | 72,596 | 28 | 0 | [+2.766 / +0.253](../measurements/ooc24_timing.txt) |

## XC7A35T measurement images

| Width | Routed LUTs | FFs | BRAM | DSPs | WNS / WHS (ns) |
|---|---:|---:|---:|---:|---:|
| [24](../measurements/images.csv) | 6,229 | 6,938 | 4.5 | 72 | +6.830 / +0.051 |
| [14](../measurements/images.csv) | 4,568 | 4,561 | 3.5 | 34 | +4.696 / +0.043 |

Totals include the bridge, source and readback logic. Both images completed routing and met timing. The 24-bit build has 36 DSP pipelining advisories. The 14-bit build has 12 pre-adder sign warnings. The nonnegative quarter-wave coefficient sum is bounded by `sqrt(2) × 2^23 + 1`, below the signed 25-bit limit. The board XDC treats reset and asynchronous UART input as false paths. The [additional image table](../measurements/resources.csv) also lists builds that exceeded device capacity.

Vivado 2022.2, `xc7a35tfgg484-2`, 50 MHz. Both base images use 128 points, one lane, three DSP products and natural order. Register 4 reports input width. The common ID is `0x46465438`. Write the tone bin and IFFT flag in bit 8 to address 0. A 128-entry unit-circle ROM supplies continuous samples. Read each signed 32-bit component from `0x1000+8k` for real and `0x1004+8k` for imaginary. Each command resets the pipeline, then checks 128 inputs and outputs, latency of 646 cycles, a 790-cycle window, direction, TLAST, uninterrupted output and 16 quiet cycles at the end. A two-register synchronizer isolates the measurement logic from asynchronous reset edges.

The [24-bit](evidence/probe24/result.json) and [14-bit](evidence/probe14/result.json) register simulations each matched all 1,536 UVM bins. Flipping one LSB of the first result was detected in both runs. These files contain simulation data. Hardware runs must retain the separate packet trace and `host.run(io)` result. The probes restart each frame while UVM drives successive frames. The data and directions match. The 2048-point, eight-lane accuracy results are simulation measurements.

### Nine additional profiles

The [extra register simulations](extra/evidence) used the same 12 frames and independently rounded ROM values. All 13,824 simulated bins matched UVM across nine profiles. The host caught a one-bit mutation in every case. The [build table](../measurements/resources.csv) distinguishes generated bitstreams from failed builds and links to each manifest or error record. Actual hardware measurements require a separate run.

Extra images use ID `0x46465439`. Address 28 identifies the [configuration](extra/variants.json). The `run(io,key)` function in `extra/host.py` verifies that configuration, every bin and the latency. Its `pass` flag requires protocol, data and expected accuracy classification to match simulation. A separate `strict` flag records the 4 LSB and 95 dB criteria. All four low-resolution profiles expect `strict=false`. In the 24-bit CORDIC build the logic alone consumes 27,339 LUTs against 20,800 available. The 15-bit CORDIC also exceeds logic capacity. Each `failed.json` includes the original DRC text.

## Reproduction

Run at the IP root using Python 3.10+, NumPy, ModelSim SE-64 10.5 with UVM 1.2, 64-bit GCC, Icarus and Vivado 2022.2. Use a separate copy to retain this run. The baseline script checks the archived RTL hashes before use. Negative controls expect numerical UVM errors. Missing frames, protocol errors or tool failures do not qualify.

```powershell
python -B demo/rev4/baseline.py --rerun
python -B demo/rev4/regress.py
python -B demo/rev4/regress.py --strict-edges --tag strict_edges
python -B demo/rev4/verify.py
python -B demo/rev4/legacy.py
python -B demo/rev4/native.py
python -B scripts/run_axis_buffer.py --sim modelsim
python -B demo/rev4/dsp.py
python -B demo/rev4/make_rom.py
python -B demo/rev4/probe_sim.py
python -B demo/rev4/build.py 24 14
python -B demo/rev4/ooc.py 14 24
python -B demo/rev4/check_evidence.py
python -B demo/rev4/plot.py
python -B demo/rev4/extra/prepare.py
python -B demo/rev4/extra/probe_sim.py
python -B demo/rev4/extra/build.py --jobs 2 n128_w24_a1 n128_w24_a0 n128_w15_a1 n128_w15_a0 n128_w24_max edge_w8 edge_iter8 edge_tw8 edge_f0
python -B demo/rev4/extra/report.py
```

Plotting requires matplotlib. The extra build script accepts any subset of profile names. Its exit code is 2 when a profile fails. Run `report.py` to verify the remaining images and document those failures. In all image manifests the `bit` path is relative to `demo/rev4`, while `sources` paths are relative to the IP root.

`build.py` runs each two-thread Vivado job in turn without accessing hardware. Check source and bitstream hashes in `images/w24/latest.json` or `images/w14/latest.json` before loading a device. Pass the open bridge connection to `host.run(io)` after programming. The return value contains overall pass status, per-frame observations, all complex outputs, mismatched UVM bins, peak error and SQNR.
