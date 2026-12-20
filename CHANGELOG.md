# Changelog

All notable changes to `Config_fft_ip` are documented in this file.

## [v2.0.1] - 2026-12-20

### Fixed
- **UVM Fault-Recovery Coverage Leak (`fft_fault_recovery_test`)**: Split [`tb/seqs/fft_sequences.sv`](tb/seqs/fft_sequences.sv) into `fft_tlast_fault_seq` and `fft_rst_recovery_seq` and updated [`tb/tests/fft_tests.sv`](tb/tests/fft_tests.sv) so all 4 TLAST-fault-phase frames (`clean_pre`, `early_tlast`, `miss_tlast`, `clean_post_tlast`) fully drain and pass 0-LSB bit-exact + SQNR verification (`checked_frames == 4`, `total_err_tlast == 2`) before Phase 2 asserts mid-frame `aresetn = 0` with an in-flight frame and verifies 2 clean post-reset frames (`checked_frames == 6`, functional coverage `49.4% -> 61.3%`; full 18-config matrix `18/18 PASS, 370 frames`).

## [v2.0.0] - 2026-12-19

Complete v2 lean architectural rebuild replacing v1 on both `main` and `v2-clean`.

### Added
- **Dual-Engine Pure Verilog-2001 Architecture** behind a single lean AMBA AXI4-Stream wrapper ([`rtl/fft_axis_top.v`](rtl/fft_axis_top.v)):
  - Dedicated continuous-flow **Radix-$2^2$ SDF** engine ([`rtl/fft_r22sdf_core.v`](rtl/fft_r22sdf_core.v)) for `P = 1` (296-cycle latency at `N=128`, 6 DSP48E1, 205.4 MHz routed Artix-7 35T).
  - Lean mixed-radix DIF **SSR MDC** engine ([`rtl/fft_ssr_core.v`](rtl/fft_ssr_core.v)) for `P = 2, 4, 8` (66–72% LUT reduction at `N=2048 P=8`, 152.6 MHz routed Artix-7 200T).
- **Dual Scaling Support (`SCALING_MODE`)**:
  - `SCALING_MODE=0`: Unscaled full-precision output (`WO = W_IN + 1 + N_LOG2`).
  - `SCALING_MODE=1`: Block-scaled $1/N$ output (`WO = W_IN + 1`) with unbiased convergent rounding.
- **Single Symmetric Static Quarter-Wave Twiddle ROM** ([`rtl/include/fft_tw_rom.vh`](rtl/include/fft_tw_rom.vh), [`scripts/gen_twiddle_rom.py`](scripts/gen_twiddle_rom.py)): single 512-entry 38-frac-bit master cosine table deriving sine by exact symmetry (0-ULP verified across `TW_W=8..25`).
- **Zero-License Open-Source Verification Suite** ([`tb/oss/tb_axis_oss.v`](tb/oss/tb_axis_oss.v), [`scripts/run_oss_sim.py`](scripts/run_oss_sim.py), [`.github/workflows/ci.yml`](.github/workflows/ci.yml)): 14-config Icarus Verilog (`-g2005 -Wall`) + NumPy regression (84 FFT/IFFT frames, stress backpressure/bubbles, zero-pad checks, `TLAST` fault injection, mid-frame reset recovery).
- **Full 8-Case Orthogonal 3-Way Benchmark Matrix** ([`bench/run_matrix_benchmark.py`](bench/run_matrix_benchmark.py)): 29 variants comparing Ours v2 vs. Vivado 2022.2 XFFT v9.1 (`P=1`) vs. MATLAB R2025a HDL Coder (`P=1,2,4,8`) in both 5-frame numerical accuracy and 100 MHz Artix-7 OOC synthesis ([`results/full_matrix_benchmark.csv`](results/full_matrix_benchmark.csv)).
- **Vivado 2022.2 Full Routed P&R Signoff** ([`results/v2_routed_pr_summary.csv`](results/v2_routed_pr_summary.csv)): positive WNS/WHS and **0 Critical / 0 Warning** Methodology closure on both `xc7a35tcpg236-1` (200 MHz) and `xc7a200tsbg484-1` (150 MHz).
- **Updated Bilingual Architecture & 8 Cycle-Accurate WaveDrom Timing Diagrams** ([`docs/ARCHITECTURE_CN.md`](docs/ARCHITECTURE_CN.md), [`docs/TIMING_DIAGRAMS_CN.md`](docs/TIMING_DIAGRAMS_CN.md), [`docs/timing/svg/`](docs/timing/svg/)).

### Changed / Breaking Changes from v1 (`v0.1.0`)
- Top-level module renamed from `fft_ssr_axis_top` to `fft_axis_top`; reset changed to synchronous active-low `aresetn` on `aclk`.
- Removed CORDIC (`TW_ARCH=0`) and 4-multiplier (`TW_ARCH=1`) paths; all non-trivial twiddles use pure 3-multiplier DSP48 + 0-DSP $W_4$/$W_8$.
- Removed built-in `FRAME_BUF_EN`, `TLAST_RESYNC`, and `BYTE_ALIGN_TDATA` parameters: `TDATA` is now strictly 8-bit AMBA byte-aligned (zero-padded MSBs on output), and full-frame packet buffering is cleanly delegated to an external standard AXI4-Stream Packet FIFO when required.
- Upgraded UVM 1.2 suite with active SQNR/RMS gates, 0-LSB bit-exact fixed-point reference, byte-pad SVA assertions, exact `err_tlast` pulse count checks, and 5D + 3-cross functional coverage (18/18 PASS, 372 frames).
- Note: v1's physical Artix-7 35T board capture demo (`demo/`) was not ported to v2; v2 hardware signoff is currently provided via Vivado 2022.2 full routed Place & Route (`xc7a35t` & `xc7a200t`).

## [v0.1.0] - Legacy v1 Release
- Initial configurable SSR MDC FFT/IFFT IP with CORDIC / 4-mult / 3-mult twiddles, Unscaled-only datapath, AXI4-Stream wrapper, UVM 1.2 tests, and Artix-7 35T demo.
