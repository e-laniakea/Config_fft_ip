# Config_fft_ip

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

纯可综合 Verilog-2001 编写的双缩放连续流定点 FFT/IFFT IP，支持 128 至 2048 点、每拍 1/2/4/8 路复数并行，提供 8-bit 字节对齐的标准 AMBA AXI4-Stream 顶层（`fft_axis_top`）。并在 Artix-7 35T/200T 上与 Vivado XFFT v9.1 及 MATLAB R2025a HDL Coder 完成全矩阵实测对照。

## 架构与参数配置

- `fft_axis_top` 封装双内核引擎：`P = 1` 采用连续流 Radix-2² SDF（`fft_r22sdf_core`，128 点延迟 296 拍、支持任意帧间间隔），`P = 2, 4, 8` 采用混合基 DIF SSR MDC（`fft_ssr_core`）配合可选自然序乒乓 BRAM 重排（`fft_reorder`）。
- 非平凡旋转统一采用 3 乘法器 DSP48 复数旋转器（`fft_cmult`）查单表对称 512 项静态 1/4 波 ROM（[`rtl/include/fft_tw_rom.vh`](rtl/include/fft_tw_rom.vh)，`TW_W = 8..25` 0-ULP 校验），`W4` 与平衡 CSD `W8` 零 DSP 实现。
- 支持非缩放（`SCALING_MODE=0`，`WO = W_IN + 1 + N_LOG2`）与 1/N 块缩放（`SCALING_MODE=1`，`WO = W_IN + 1`）双模式，全链路采用奇进偶舍收敛舍入。
- 标准 AMBA AXI4-Stream 接口（`aclk` 上升沿同步低有效 `aresetn`）：`s_axis_tdata`/`m_axis_tdata` 向上对齐 8-bit 字节边界（通道 `l` 位于 `[2*W*l +: 2*W] = {im, re}`，输出高位填充 `0`），首拍 `s_axis_tuser` 选 FFT（`0`）或 IFFT（`1`），`s_axis_tlast` 错帧拉高 1 拍 `err_tlast`，2 级输入 Skid Buffer + 16 深度 FWFT 输出弹性 FIFO 隔断 `m_axis_tready` 与内核/输入端的组合路径。详见 [`docs/ARCHITECTURE_CN.md`](docs/ARCHITECTURE_CN.md)。

| 参数 | 默认值 | 取值与含义 |
|---|---:|---|
| `N_LOG2` | 11 | `7..11`，变换点数 `N = 2^N_LOG2`（`128..2048`） |
| `P_LOG2` | 3 | `0..3`，并行路数 `P = 2^P_LOG2`（`1, 2, 4, 8`） |
| `W_IN` | 14 | `8..24`，有符号二进制补码输入位宽 |
| `W_FRAC` | 4 | `0..6`，级间小数保护位宽 |
| `TW_W` | 18 | `8..25`，旋转系数位宽（`18` 匹配单 DSP48E1 B 端口，`25` 为高精度档） |
| `BAW` | 7 | 深度 `>= 2^BAW` 推断 Block RAM（`DO_REG`），更小则用 LUTRAM |
| `OUT_REORDER` | 1 | `1` 自然序重排输出，`0` 原生倒序输出 |
| `SCALING_MODE` | 0 | `0` 非缩放（`WO = W_IN + 1 + N_LOG2`），`1` `1/N` 块缩放（`WO = W_IN + 1`） |

## 接口时序

接线前可先查看下列典型时序。 [完整时序手册 (8)](docs/TIMING_DIAGRAMS_CN.md) · [WaveJSON](docs/timing/src/)

### [FFT-03 · 多路 P=4 帧传输](docs/TIMING_DIAGRAMS_CN.md#fft-03)

![FFT-03 · 多路 P=4 帧传输](docs/timing/svg/fft-03.svg)

`N=128`、`P=4`（每帧 32 拍）。C3 接收 `A0`、C35 结束输入 `A31`；C157 输出首拍 `Y0`（空流水线延迟 154 拍），C188 结束输出 `Y31`。

### [FFT-05 · 输出反压隔离](docs/TIMING_DIAGRAMS_CN.md#fft-05)

![FFT-05 · 输出反压隔离](docs/timing/svg/fft-05.svg)

下游拉低 `m_axis_tready` 时 `m_axis_tvalid` 与 `Y1` 保持不变。内部 16 深度 FWFT 弹性 FIFO 吸收至 `fifo_cnt = 10` 后寄存拉高 `prog_full_q`，次拍同步停顿 `core_ce_q`，实现 `m_axis_tready` 零组合穿透。

## 综合与精度对照（vs Vivado XFFT v9.1 & MATLAB HDL Coder）

8 组正交实测矩阵（共 29 个核心变体）施加完全相同的 5 帧复数信号（`impulse`、`single_tone`、`multi_tone`、`chirp`、`noise`），并在 Vivado 2022.2 下执行 100 MHz OOC 综合（[`results/full_matrix_benchmark.csv`](results/full_matrix_benchmark.csv)、[`results/full_matrix_accuracy.csv`](results/full_matrix_accuracy.csv)）。Vivado XFFT v9.1（`pipelined_streaming_io`）仅支持 `P = 1`；MATLAB R2025a `dsphdlxfrm2/FFT` 在 `P > 1` 时仅支持位倒序输出。

单路 `P = 1`（`xc7a35tcpg236-1`，OOC 100 MHz）：

| 工况 | 核心实现 | LUTs | FFs | BRAM | DSP | 估算 MHz | 延迟（拍） | 噪声 SQNR (dB) | 噪声 RMS / 峰值 (LSB) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c01 `N=128` 14b 非缩放 自然序 | Ours v2 (`TW=18`) | 2626 | 2389 | 1.0 | 6 | 202.3 | 296 | 100.09 | 0.742 / 1.584 |
| | Ours v2 (`TW=25`) | 2707 | 2574 | 1.0 | 12 | 198.5 | 296 | 105.17 | 0.413 / 0.740 |
| | Vivado XFFT v9.1 (`TW=24`) | 1914 | 3395 | 1.0 | 16 | 280.6 | 363 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder | 2286 | 4225 | 1.0 | 12 | 226.3 | 306 | 77.02 | 10.558 / 29.326 |
| c02 `N=128` 14b 缩放 自然序 | Ours v2 Scaled (`TW=18`) | 2306 | 2071 | 0.5 | 6 | 202.1 | 296 | 62.20 | 0.454 / 0.805 |
| | Vivado XFFT v9.1 Scaled | 1626 | 2626 | 0.5 | 12 | 280.6 | 356 | 59.87 | 0.595 / 1.098 |
| | MATLAB HDL Coder Scaled | 1975 | 3455 | 1.0 | 12 | 232.3 | 306 | 50.37 | 1.775 / 5.268 |
| c03 `N=128` 14b 非缩放 倒序 | Ours v2 BitRev (`TW=18`) | 2611 | 2370 | 0.0 | 6 | 202.3 | 166 | 100.09 | 0.742 / 1.584 |
| | Vivado XFFT v9.1 BitRev | 1860 | 3233 | 0.0 | 16 | 280.6 | 231 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder BitRev | 2256 | 4163 | 0.0 | 12 | 226.3 | 195 | 77.02 | 10.558 / 29.326 |
| c04 `N=1024` 16b 非缩放 自然序 | Ours v2 (`TW=25`) | 3831 | 3580 | 6.5 | 24 | 182.8 | 2108 | 123.43 | 0.575 / 1.394 |
| | Vivado XFFT v9.1 (`TW=24`) | 3192 | 5748 | 4.5 | 22 | 271.7 | 2184 | 102.52 | 6.382 / 19.769 |
| | MATLAB HDL Coder | 4194 | 7077 | 6.0 | 16 | 175.8 | 2106 | 88.53 | 31.952 / 92.661 |
| c05 `N=2048` 14b 缩放 自然序 | Ours v2 Scaled (`TW=18`) | 3586 | 3131 | 8.0 | 12 | 182.7 | 4164 | 50.93 | 0.415 / 0.767 |
| | Vivado XFFT v9.1 Scaled | 2588 | 4248 | 6.5 | 20 | 251.3 | 4228 | 47.53 | 0.614 / 1.365 |
| | MATLAB HDL Coder Scaled | 3665 | 5614 | 6.0 | 20 | 214.9 | 4136 | 38.06 | 1.826 / 7.588 |

多路 `P = 2, 4, 8`（OOC 100 MHz）：

| 工况 / 器件 | 核心实现 | 输出序 | LUTs | FFs | BRAM | DSP | 估算 MHz | 延迟（拍） | 噪声 SQNR (dB) | 噪声 RMS / 峰值 (LSB) |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| c06 `N=256 P=2` 14b 非缩放 (`35T`) | Ours v2 (`TW=18`) | 自然序 | 5063 | 4964 | 5.0 | 15 | 206.4 | 593 | 100.39 | 1.027 / 2.796 |
| | Ours v2 (`TW=18`) | 原生序 | 4908 | 4856 | 3.0 | 15 | 198.5 | 462 | 100.39 | 1.027 / 2.796 |
| | MATLAB HDL Coder | 仅 BitRev | 4550 | 8315 | 0.0 | 24 | 215.3 | 196 | 76.30 | 16.428 / 39.820 |
| c07 `N=512 P=4` 16b 缩放 (`200T`) | Ours v2 Scaled (`TW=18`) | 自然序 | 7094 | 7072 | 9.5 | 33 | 184.0 | 500 | 69.12 | 0.411 / 0.687 |
| | Ours v2 Scaled (`TW=18`) | 原生序 | 6804 | 6915 | 7.5 | 33 | 184.1 | 369 | 69.12 | 0.411 / 0.687 |
| | MATLAB HDL Coder Scaled | 仅 BitRev | 9125 | 15883 | 4.0 | 56 | 175.3 | 206 | 56.31 | 1.796 / 5.455 |
| c08 `N=2048 P=8` 14b 非缩放 (`200T`) | Ours v2 (`TW=18`) | 自然序 | 20827 | 19255 | 23.5 | 81 | 175.3 | 876 | 99.96 | 3.003 / 9.748 |
| | Ours v2 (`TW=25`) | 自然序 | 21548 | 20089 | 27.0 | 120 | 175.2 | 876 | 112.45 | 0.713 / 2.460 |
| | Ours v2 (`TW=18`) | 原生序 | 19301 | 18785 | 15.5 | 81 | 175.3 | 617 | 99.96 | 3.003 / 9.748 |
| | MATLAB HDL Coder | 仅 BitRev | 24582 | 42716 | 16.0 | 140 | 185.6 | 349 | 74.88 | 53.874 / 152.534 |
| c08 `N=2048 P=8` 14b 缩放 (`200T`) | Ours v2 Scaled (`TW=18`) | 自然序 | 17034 | 15180 | 19.5 | 60 | 180.1 | 876 | 50.99 | 0.412 / 0.758 |
| | Ours v2 Scaled (`TW=18`) | 原生序 | 16150 | 14898 | 15.5 | 60 | 180.1 | 617 | 50.99 | 0.412 / 0.758 |
| | MATLAB HDL Coder Scaled | 仅 BitRev | 20470 | 33577 | 8.0 | 140 | 193.8 | 349 | 38.06 | 1.826 / 7.588 |

![全 8 组正交矩阵对比图](docs/images/v2_full_matrix_comparison.png)

Vivado 2022.2 全布局布线（Place & Route）时序与 Methodology 签核（[`results/v2_routed_pr_summary.csv`](results/v2_routed_pr_summary.csv)）：

| 配置 | 器件 | 目标主频 | LUTs | FFs | BRAM | DSP | 实测 WNS / WHS (ns) | 实测 MHz | Meth Crit / Warn |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| v2 `P=1 N=128` 非缩放 (`TW=18`) | `xc7a35tcpg236-1` | 200 MHz | 2452 | 2390 | 1.0 | 6 | +0.131 / +0.028 | 205.4 | 0 / 0 |
| v2 `P=8 N=2048` 缩放 (`TW=18`) | `xc7a200tsbg484-1` | 150 MHz | 16028 | 15186 | 19.5 | 60 | +0.116 / +0.028 | 152.6 | 0 / 0 |

![Artix-7 资源与延迟对照](docs/images/v2_hardware_comparison.png)

![精度 SQNR 与峰值误差对照](docs/images/v2_accuracy_comparison.png)

## 仿真验证与快速运行

- 开源回归（[`results/oss_sim_summary.txt`](results/oss_sim_summary.txt)）：14/14 组配置（84 帧 FFT/IFFT）在 Icarus Verilog（`-g2005 -Wall`，0 Warning）+ NumPy 及 GitHub Actions CI 下全部通过，覆盖 `P=1..8`、`N=128..2048`、`W_IN=8/14/16/24`、`TW_W=18/25`、反压/气泡、补零断言、`TLAST` 故障注入与帧中复位恢复。
- ModelSim SE-64 10.5 UVM 1.2（[`results/v2_uvm_summary.txt`](results/v2_uvm_summary.txt)）：18/18 组配置（370 帧）全部通过，含双向 SVA、定点参考模型 0-LSB 逐比特校验、有效 SQNR/RMS 门限及全部 `full_regression_test` 100.0% 5 维 + 3 交叉功能覆盖率。
- 静态 ROM 自检（`scripts/gen_twiddle_rom.py --check`）验证 `TW_W = 8..25` 0-ULP 一致；v1 至 v2 演进与变更见 [`CHANGELOG.md`](CHANGELOG.md)。

```powershell
python scripts/gen_twiddle_rom.py --check
python scripts/run_oss_sim.py
.\scripts\run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -WIn 14 -TwW 18 -ScalingMode 0
.\scripts\run_regression.ps1
python scripts/render_timing.py
.\scripts\run_v2_benchmark.ps1
```

本项目采用 [MIT License](LICENSE) 开源协议。
