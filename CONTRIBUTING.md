# Contributing to Config_fft_ip

Thank you for your interest in improving `Config_fft_ip`! All RTL in `rtl/` must remain **pure synthesizable Verilog-2001** with zero vendor-locked primitives and zero compiler warnings under `iverilog -g2005 -Wall`.

## Local Verification Checklist

Before opening a pull request, run the checks applicable to your changes:

1. **Twiddle ROM integrity check** (always run if touching `scripts/gen_twiddle_rom.py` or `rtl/include/fft_tw_rom.vh`):
   ```bash
   python scripts/gen_twiddle_rom.py --check
   ```

2. **Zero-license open-source Icarus Verilog regression** (required for every RTL change; runs in ~30–45s):
   ```bash
   python scripts/run_oss_sim.py
   ```
   For a quick 4-config sanity check (`P=1,2,4,8`):
   ```bash
   python scripts/run_oss_sim.py --quick
   ```

3. **UVM 1.2 full 18-configuration matrix** (if ModelSim SE-64 with UVM 1.2 is available):
   ```powershell
   .\scripts\run_regression.ps1
   ```

4. **WaveDrom timing SVG regeneration** (if editing `docs/timing/src/*.json`):
   ```bash
   python scripts/render_timing.py /path/to/wavedrom-editor.exe
   ```

5. **Vivado / MATLAB full 8-case benchmark matrix** (optional, when changing datapath area, DSP count, or precision):
   ```bash
   python bench/run_matrix_benchmark.py
   ```

## Coding Conventions

- Pure Verilog-2001 (`` `default_nettype none `` at top, `` `default_nettype wire `` at bottom).
- Synchronous active-low reset (`aresetn`) on rising `aclk`; avoid asynchronous resets on datapath/RAM pipelines.
- Maintain zero combinational paths between `m_axis_tready`, `core_ce_q`, and `s_axis_tready`.
- Keep both `P = 1` (`fft_r22sdf_core.v`) and `P = 2, 4, 8` (`fft_ssr_core.v`) numerically and protocol-consistent.
