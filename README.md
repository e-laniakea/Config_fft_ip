# Config_fft_ip

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

## Vivado 2022.2 board demo

[Open fft_demo.xpr](demo/prj/fft_demo.xpr) · [Build and pinout](demo/README.md) · [Measured groups](demo/measurements/groups.csv) · [Case data](demo/measurements/comparison.csv)

Clone the full repository and open `demo/prj/fft_demo.xpr` for the DaVinci Pro A7-A 35T (`xc7a35tfgg484-2`, 50 MHz). To rebuild in batch mode, run `vivado -mode batch -source build.tcl` inside `demo`. Run `python -B demo/sim/check.py` from the repository root for the local backend test.

Eight images matched UVM across 96 frames and 12,288 complex bins. Four profiles met both 4 LSB and 95 dB. Four reduced-precision profiles missed the combined limit. Nine other configurations have simulation results only. [Regression setup](demo/STANDALONE.md)

Synthesizable, unscaled, fixed-point FFT / IFFT for 128 to 2048 points and 1, 2, 4 or 8 complex samples per cycle. The native `fft_ssr_top` and AXI4-Stream `fft_ssr_axis_top` keep their ports and existing parameter order. RTL defaults to 2048 points, eight lanes, 14-bit inputs, CORDIC and natural order. The quick regression defaults to 128 points and one lane.

## Configuration choices

- `TW_ARCH=0` uses shifts and additions with a 28-bit phase. For inputs above 14 bits and `ITER>=22`, it uses a 44-bit phase, a gain with 40 fractional bits and two micro-rotations per register in the last 14 stages. The angle port and pipeline latency remain unchanged.
- For inputs above 14 bits, the radix-8 constant has 40 fractional bits. DSP architectures at `TW_W=25` use 40-bit coefficients internally. Smaller selections retain the requested width. This changes low bits and resource use on wider data. See [precision and board checks](demo/rev4/README.md).
- `TW_ARCH=1` selects the original four-product rotator. `2` uses three real products and pre-adders. Both have eight pipeline stages and share convergent rounding. At 128 points the three-product option saves 10 DSP slices and adds 148 FFs.
- `FRAME_BUFFER_EN=0` retains one-beat input staging. An upstream gap inside a frame can freeze earlier work. Use `1` if the source might wait for an earlier result. Two frame banks let the core finish previous frames while it waits for a complete new frame. From idle with continuous input and no backpressure, the first input-to-output handshake interval changes from native `LATENCY + 3` to `LATENCY + N/P + 2`.

## Interfaces and parameters

Each frame spans `N/P` input handshakes. Lane `l` starts at bit `2*W*l`, real in the lower W bits and imaginary in the upper W bits. W is `W_IN` on input and `W_IN+1+N_LOG2` on output. The first beat carries `s_axis_tuser` (0 FFT, 1 IFFT). An early or missing TLAST pulses `frame_error`. Beat count defines the frame boundary. Reset `rst` is synchronous and active high. Stalled output retains data, valid, direction and TLAST. See the [architecture guide](docs/ARCHITECTURE.md).

| Parameter | Default | Range and meaning |
|---|---:|---|
| `N_LOG2` | 11 | 7–11, log2 of length |
| `P_LOG2` | 3 | 0–3, log2 of lane count |
| `W_IN` | 14 | 8–24 bits, signed |
| `ITER` | 22 | 8–24 CORDIC stages, 14 extra micro-rotations in wide precision mode |
| `W_FRAC` | 5 | 0–8 fractional guard bits |
| `CORD_G` | 4 | CORDIC internal guard bits |
| `TW_ARCH` | 0 | 0 / 1 / 2 as above |
| `TW_W` | 25 | 8–25, with 40 internal coefficient bits at the top setting on wide inputs |
| `BAW` | 7 | Block RAM at depths of at least 2^BAW |
| `OUT_REORDER` | 1 | 0 native order, 1 natural order |
| `FRAME_BUFFER_EN` | 0 | AXIS only, 0 single beat, 1 two frame banks |

## Verification and synthesis measurements

The [35T board readback](demo/rev4/BOARD.md) covers eight 128-point, single-lane images and 96 frames, with reset before each frame. All 12,288 complex bins matched UVM. Four images also met the original accuracy limits and four reduced-resolution images missed them. The [2048-point, eight-lane tone comparisons](demo/rev4/README.md) use simulation. The 24-bit CORDIC at this geometry used 127,719 LUTs in OOC synthesis on the 200T, or 94.89%. Routing on that part remains unverified.

- The [original UVM matrix](demo/rev4/evidence/legacy/summary.json) passed all 20 cases and 255 frames, including the full-scale 36-bit DC result `−17179869184`. Across 14 default frames minimum finite SQNR was 111.12 dB and peak complex error was 1.618 LSB.
- In [additional comparisons](demo/rev4/evidence/comparison.csv), 13 cases and 156 frames met the original 4 LSB and 95 dB limits. For 12 forward and inverse full-scale tone frames at 2048 points, 8 lanes and 24 bits, peak error fell from 1657.448 to 1.857 LSB with CORDIC and from 844.303 to 1.763 LSB for each DSP architecture. Four low-resolution profiles failed the original limits and are characterized separately.
- [Native sweeps](results/sweep_summary.txt) cover 63 mixed FFT/IFFT cases. [AXIS tests](results/axis_buffer.txt) cover 10 cases with long gaps, reset, backpressure and malformed TLAST. Functional coverage uses observed transfers.
- [Multiplier equivalence](results/dsp_equiv.txt) checked 180,589 outputs across 21 cases and detected four mutations. [Yosys temporal induction](results/formal_summary.txt) covers control in both input modes with arbitrary responses from the abstracted FFT datapath.
- [Current default OOC synthesis](demo/measurements/ooc14_util.txt) on `xc7a200tsbg484-1` used 62,077 LUTs, 50,710 FFs, 20 BRAM tiles and zero DSPs, up 1,006 LUTs and 2 FFs from the [previous run](results/default_ooc.csv). [Estimated timing at 100 MHz](demo/measurements/ooc14_timing.txt) gave WNS +3.234 ns and WHS +0.253 ns. Board I/O timing is outside that estimate.

### 128-point comparison

Vivado 2022.2, `xc7a35tcpg236-1`, 100 MHz. Each design ran the same five 14-bit complex frames, one sample per clock, forward unscaled FFT and natural order. The reference is the double-precision NumPy FFT of the quantized inputs. MATLAB R2025a HDL Coder returns 21-bit words, the other cores 22 bits. Results are out-of-context estimates. Check routed timing and board I/O separately.

| Design | LUT | FF | RAMB18 eq. | DSP | WNS / WHS (ns) | Est. MHz | Latency (cycles) |
|---|---:|---:|---:|---:|---:|---:|---:|
| SSR-CORDIC (Ours) | 13440 | 11699 | 4 | 0 | 3.861 / 0.258 | 162.9 | 850 |
| SSR-DSP (Ours) | 4687 | 4106 | 6 | 44 | 4.23 / 0.253 | 173.3 | 646 |
| SSR-DSP3 (Ours) | 4666 | 4254 | 6 | 34 | 4.229 / 0.253 | 173.3 | 646 |
| Xilinx XFFT v9.1 | 1914 | 3395 | 2 | 16 | 6.436 / 0.204 | 280.6 | 363 |
| MATLAB HDL Coder | 2286 | 4225 | 2 | 12 | 5.582 / 0.166 | 226.3 | 306 |
| SSR-DSP3 buffered | 4679 | 4229 | 7 | 34 | 4.262 / 0.213 | 174.3 | 773 |

[Hardware](results/hardware_metrics.csv) · [Accuracy](results/accuracy_metrics.csv). Buffered DSP3 matched unbuffered DSP3 sample for sample.

| Design | Tone dB | Multitone dB | Chirp dB | Noise dB | Noise RMS / peak LSB |
|---|---:|---:|---:|---:|---:|
| SSR-CORDIC (Ours) | 112.46 | 101.00 | 104.54 | 105.19 | 0.412 / 0.781 |
| SSR-DSP (Ours) | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| SSR-DSP3 (Ours) | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| Xilinx XFFT v9.1 | 94.57 | 86.46 | 88.56 | 90.59 | 2.213 / 6.807 |
| MATLAB HDL Coder | 77.62 | 77.11 | 76.83 | 77.02 | 10.558 / 29.326 |

![Artix-7](docs/images/hardware_comparison.png)

![SQNR](docs/images/accuracy_comparison.png)

## Reproduction

Run from the repository root. Compile `rtl/*.v` with `rtl/include`. Simulation uses ModelSim SE-64 10.5, UVM 1.2, 64-bit GCC and Icarus. Use Python 3.10 with NumPy, Matplotlib and Yosys or yowasp-yosys. The full benchmark also needs Vivado 2022.2 and MATLAB R2025a with Simulink, DSP HDL Toolbox, Fixed-Point Designer and HDL Coder.

```powershell
./scripts/run_uvm.ps1 -NLog2 11 -PLog2 3 -TwArch 0
./scripts/run_uvm.ps1 -NLog2 7 -PLog2 0 -TwArch 2 -OutReorder 0 -FrameBufferEn 1
./scripts/run_sweep.ps1 -Simulator modelsim
python scripts/run_axis_buffer.py
python scripts/run_dsp_equiv.py
python scripts/run_formal.py
./scripts/run_benchmark.ps1
vivado -mode batch -source bench/vivado/synth_default.tcl
python bench/compare.py --default-only
```
