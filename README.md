# Configurable streaming FFT/IFFT (Verilog RTL IP)

Top: `fft_ssr_top`; compile all root `.v` files with the repository root on the include path. `N_LOG2=7..11`, `P_LOG2=0..3`. Natural-order signed complex input and output; no normalization in either direction. Lane zero is in the least significant bits. This is a source RTL release, not an AXI peripheral or a timing-qualified netlist.

## Architecture review

Keep the mixed-radix DIF datapath and shared compile-time schedule. Factoring butterfly, bank routing, rotation, rounding and natural-order reorder into separate modules makes latency and numerical behavior independently testable. Fractional guard bits preserve precision through intermediate stages. The single-lane adapter reuses a two-lane core at half enable rate: it reduces design variation, not necessarily area or latency.

* Interface: SOP precedes the first input, there is no ready or per-beat input valid, and `eop` means **first** output, not last. For a stallable upstream, buffer complete input frames before issuing SOP; reserve output capacity for all in-flight frames. Do not just gate `valid_out`.
* Direction: `fft_ifft` drives both conjugators live. Keep it constant until all outputs drain. For mixed-direction overlap, capture direction at frame acceptance and pipeline a per-frame direction tag to the output.
* Schedule: the controller predicts write windows rather than waiting for data. When changing a RAM or butterfly pipeline, update the latency functions and check their alignment against the data-valid path. Verify read-before-write on the inferred target RAM after synthesis. Simulation warnings alone are not a sign-off gate.
* Latency convention: capture-to-capture latency includes the final consumer edge; post-NBA observation sees the first output one edge earlier. At 128 points / one lane CORDIC these are 847 / 846 clocks, at 2048 / eight lanes 910 / 909. Steady-state input interval is N/P clocks per frame. This is not Fmax.
* Resource tradeoff: natural-order ping-pong buffering and LUT CORDIC vs ROM/multiply are intentional choices. For an area-constrained target, benchmark an optional native-order output and a dedicated scalar architecture before replacing the core. No placed-and-routed LUT/DSP/BRAM or timing claims are made here.

## Measured comparison

![FFT noise-frame error per bin and SQNR](results/comparison.png)

Same 128-point forward, unscaled, natural-order FFT; one sample/clock interface; complex signed 14-bit integer inputs. Three consecutive frames: full-scale complex impulse at index zero, rounded bin-11 complex sinusoid, uniform complex integer noise (NumPy seed 2025). Compare against double-precision FFT of the **quantized inputs**. SQNR = 10 log10(sum |reference|^2 / sum |RTL-reference|^2). Noise-frame errors below use complex magnitude in input LSBs.

| Implementation | Tone SQNR dB | Noise SQNR dB | Noise RMS | Noise peak |
|---|---:|---:|---:|---:|
| SSR, CORDIC 22 iterations, 5 fractional guard bits | 110.55 | 105.16 | 0.414 | 0.693 |
| Vivado 2022.2 XFFT 9.1, pipelined streaming, 24-bit phase factor | 94.57 | 90.59 | 2.213 | 6.807 |
| R2025a HDL Coder, DSP HDL Toolbox streaming radix 2^2 | 77.62 | 77.02 | 10.558 | 29.326 |

All three matched the impulse exactly. Internal precision is **not matched**: SSR and XFFT have 22-bit component outputs, HDL Coder generated 21-bit components. Vendor cores were configured for convergent rounding and no normalization; intermediate arithmetic differs. These are measurements of these configurations, not rankings at equal area, power, or arbitrary inputs. See `results/metrics.csv` for all frames.

## Reproduce (PowerShell, repository root)

Use Python with numpy and matplotlib, ModelSim SE 10.5 with UVM 1.2, Vivado 2022.2 with Artix-7 device support, MATLAB R2025a with Simulink, Fixed-Point Designer, DSP HDL Toolbox and HDL Coder, and Icarus Verilog. Put executable directories on PATH. For 64-bit ModelSim with a 32-bit default GCC, set `FFT_GCC_BIN` to the bin directory of a 64-bit MinGW installation.

```powershell
python verification/vectors.py
./verification/run_uvm.ps1
vivado -mode batch -source verification/xfft.tcl
matlab -batch "run('verification/generate_hdl.m')"
./verification/run_hdl.ps1
python verification/compare.py
./verification/sweep.ps1
```

The UVM smoke test checks 384 bins, control, contiguous output, X data, duplicates and timeout. XFFT is simulated with XSim; HDL Coder Verilog is simulated with Icarus (not a MATLAB behavioral estimate). HDL Coder reported one nonfunctional warning about scalarization of Verilog ports. The extra Icarus sweep uses a shifted complex impulse and analytical DFT, both directions and both twiddle architectures at the minimum and maximum lengths. It is separate from the three-way comparison. Reset-in-flight, arbitrary inter-frame gaps, all intermediate lengths and every legal precision setting are not qualified by this release. Vendor-generated sources, tool projects, simulator libraries and credentials are not distributed.
