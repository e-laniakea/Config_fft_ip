# Config_fft_ip

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

可综合 Verilog-2001/2005 编写的无缩放连续流定点 FFT / IFFT IP，支持 128 至 2048 点和每拍 1、2、4、8 路复数并行（原生流接口 `fft_ssr_top` 与标准 AXI4-Stream 封装 `fft_ssr_axis_top`）。仓库内置 Vivado 2022.2 Artix-7 35T 实板工程（[`demo/`](demo/README.md)），并附与 Xilinx XFFT v9.1、MATLAB R2025a HDL Coder 的实测对比。

## 架构与配置说明

- 旋转因子后端（`TW_ARCH`）：`0` 为无乘法器流水线 CORDIC（0 DSP；当 `W_IN > 14` 且 `ITER >= 22` 时自动将内部相位与增益扩至 44/40 位并增加微旋转）；`1` 为 4 乘法 DSP48 架构；`2` 为带预加器的 3 乘法 DSP48 架构（128 点可省 10 个 DSP 且输出逐比特一致）。
- 全精度防溢出字长增长（`WO = W_IN + 1 + N_LOG2`）、`W_FRAC` 保护位及奇进偶舍收敛舍入；`W_IN > 14` 时八点蝶形与 `TW_W=25` 旋转系数自动启用 40 位内部精度（详见[精度实测说明](demo/rev4/README_CN.md)）。
- AXI4-Stream（`fft_ssr_axis_top`）：每帧固定 `N/P` 次输入握手，通道 `l` 位于 `[2*W*l +: 2*W]` = `{im, re}`，每帧第 0 拍锁存 `s_axis_tuser` 选择 FFT（`0`）或 IFFT（`1`），`s_axis_tlast` 异常时 `frame_error` 拉高 1 拍，同步高电平复位 `rst`。
- 可选双帧输入缓冲（`FRAME_BUFFER_EN=1`）：上游帧内暂停时流水线中已接收完成的旧帧仍可继续排出，空载下首入首出延迟由 `LATENCY + 3` 变为 `LATENCY + N/P + 2`。架构细节见 [`docs/ARCHITECTURE_CN.md`](docs/ARCHITECTURE_CN.md)。

| 参数 | 默认值 | 取值与含义 |
|---|---:|---|
| `N_LOG2` | 11 | `7..11`，变换点数 `N = 2^N_LOG2`（`128..2048`） |
| `P_LOG2` | 3 | `0..3`，并行路数 `P = 2^P_LOG2`（`1, 2, 4, 8`） |
| `W_IN` | 14 | `8..24`，有符号二进制补码输入位宽 |
| `ITER` | 22 | `8..24`，CORDIC 迭代级数（宽输入高精度档多执行 14 级微旋转） |
| `W_FRAC` | 5 | `0..8`，中间小数保护位宽 |
| `CORD_G` | 4 | CORDIC 内部保护位 |
| `TW_ARCH` | 0 | `0` CORDIC、`1` 4 乘法 DSP48、`2` 3 乘法 DSP48 |
| `TW_W` | 25 | `8..25`，旋转系数位宽（宽输入取 `25` 时内部用 40 位系数） |
| `BAW` | 7 | 行数 `>= 2^BAW` 推断 Block RAM，否则用 LUTRAM |
| `OUT_REORDER` | 1 | `0` 原生序输出，`1` 自然序重排输出 |
| `FRAME_BUFFER_EN` | 0 | 仅 AXIS 有效（`0` 单拍暂存，`1` 双帧乒乓缓冲） |

## 接口时序

接线前可先查看下列典型时序。 [完整时序手册 (9)](docs/TIMING_DIAGRAMS_CN.md) · [WaveJSON](docs/timing/src/)

### [FFT-03 · AXI4-Stream 帧传输](docs/TIMING_DIAGRAMS_CN.md#fft-03)

![FFT-03 · AXI4-Stream 帧传输](docs/timing/svg/fft-03.svg)

C3 接收 A0，C201 传出 Y0，延迟 198 拍。A31 在 C35 结束输入帧，Y31 在 C232 结束输出帧。编号跳变处省略了中间拍。

### [FFT-05 · 帧尾反压](docs/TIMING_DIAGRAMS_CN.md#fft-05)

![FFT-05 · 帧尾反压](docs/timing/svg/fft-05.svg)

C232 起下游连续三拍不接收。Y31、TLAST、TUSER 一直保持，C235 才真正传输 Y31，C236 紧接下一帧 Z0。

## Vivado 2022.2 实板示例

打开 [`demo/prj/fft_demo.xpr`](demo/prj/fft_demo.xpr) 可直接面向达芬奇 Pro A7-A 35T（`xc7a35tfgg484-2`，50 MHz，128 点单路 14 位 CORDIC）构建，也可在 `demo/` 目录用 `vivado -mode batch -source build.tcl` 批处理生成，并运行 `python -B demo/sim/check.py` 做本地验证。8 组回归位流 96 帧共 12,288 个复数频点均与 UVM 逐点一致，4 组常规精度配置满足 4 LSB / 95 dB 门限，其余 4 组低精度配置单独列出对照结果。

详见 [demo/README.md](demo/README.md)、[demo/STANDALONE.md](demo/STANDALONE.md)、[demo/rev4/README_CN.md](demo/rev4/README_CN.md) 与 [demo/rev4/BOARD_CN.md](demo/rev4/BOARD_CN.md)。

## 128 点精度与综合对照（vs Xilinx XFFT v9.1 & MATLAB HDL Coder）

四类实现统一运行于 **128 点、每拍 1 样本、正向非缩放 FFT、自然序输出**，激励为相同 5 帧 14 位复数信号，参考真值为量化后输入的双精度 NumPy FFT（[`results/hardware_metrics.csv`](results/hardware_metrics.csv)、[`results/accuracy_metrics.csv`](results/accuracy_metrics.csv)）。Artix-7 综合基于 Vivado 2022.2 `xc7a35tcpg236-1`、100 MHz（默认 `2048 点 8 路 14 位 CORDIC` 在 `xc7a200tsbg484-1` 下占 62,077 LUT / 50,710 FF / 20 BRAM / 0 DSP，WNS `+3.234 ns` — [`ooc14_util.txt`](demo/measurements/ooc14_util.txt)）。

| 实现 | LUTs | FFs | RAMB18 等效 | DSP | WNS / WHS (ns) | 估算 MHz | 延迟（拍） |
|---|---:|---:|---:|---:|---:|---:|---:|
| SSR-CORDIC（本 IP） | 13440 | 11699 | 4 | 0 | 3.861 / 0.258 | 162.9 | 850 |
| SSR-DSP（本 IP） | 4687 | 4106 | 6 | 44 | 4.23 / 0.253 | 173.3 | 646 |
| SSR-DSP3（本 IP） | 4666 | 4254 | 6 | 34 | 4.229 / 0.253 | 173.3 | 646 |
| Xilinx XFFT v9.1 | 1914 | 3395 | 2 | 16 | 6.436 / 0.204 | 280.6 | 363 |
| MATLAB HDL Coder | 2286 | 4225 | 2 | 12 | 5.582 / 0.166 | 226.3 | 306 |
| SSR-DSP3 buffered | 4679 | 4229 | 7 | 34 | 4.262 / 0.213 | 174.3 | 773 |

| 实现 | 单音 dB | 多音 dB | 扫频 dB | 噪声 dB | 噪声 RMS / 峰值 LSB |
|---|---:|---:|---:|---:|---:|
| SSR-CORDIC（本 IP） | 112.46 | 101.00 | 104.54 | 105.19 | 0.412 / 0.781 |
| SSR-DSP（本 IP） | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| SSR-DSP3（本 IP） | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| Xilinx XFFT v9.1 | 94.57 | 86.46 | 88.56 | 90.59 | 2.213 / 6.807 |
| MATLAB HDL Coder | 77.62 | 77.11 | 76.83 | 77.02 | 10.558 / 29.326 |

![Artix-7 综合资源对照](docs/images/hardware_comparison.png)

![四核 SQNR 精度对照](docs/images/accuracy_comparison.png)

## 仿真验证与快速运行

- UVM 1.2 回归：20 组基准配置共 255 帧全部通过（[`demo/rev4/evidence/legacy/summary.json`](demo/rev4/evidence/legacy/summary.json)，默认 14 帧最低有限 SQNR 111.12 dB、峰值误差 1.618 LSB）；13 组新增精度配置 156 帧通过（[`demo/rev4/evidence/comparison.csv`](demo/rev4/evidence/comparison.csv)，2048 点 8 路 24 位满幅单音峰值误差降至 1.857 LSB CORDIC 与 1.763 LSB DSP）。
- 参数扫描与 AXIS 控制：63 组混合 FFT/IFFT 原生配置扫描通过（[`results/sweep_summary.txt`](results/sweep_summary.txt)），10 组长断流、复位、反压与错帧 `TLAST` 测试通过（[`results/axis_buffer.txt`](results/axis_buffer.txt)）。
- 等价性与形式证明：DSP3 与传统 4 乘法在 21 组配置共 180,589 个输出下完全等价并检出 4/4 变异（[`results/dsp_equiv.txt`](results/dsp_equiv.txt)），两种缓冲模式的 AXIS 控制均通过 Yosys 时序归纳证明（[`results/formal_summary.txt`](results/formal_summary.txt)）。

环境要求：ModelSim SE-64 10.5（UVM 1.2 + MinGW GCC）、Icarus Verilog、Python 3.10（`numpy`、`matplotlib`）、Yosys / `yowasp-yosys`；运行完整对照另需 Vivado 2022.2 与 MATLAB R2025a：

```powershell
.\scripts\run_uvm.ps1 -NLog2 11 -PLog2 3 -TwArch 0
.\scripts\run_uvm.ps1 -NLog2 7 -PLog2 0 -TwArch 2 -OutReorder 0 -FrameBufferEn 1
.\scripts\run_sweep.ps1 -Simulator modelsim
python scripts/run_axis_buffer.py
python scripts/run_dsp_equiv.py
python scripts/run_formal.py
.\scripts\run_benchmark.ps1
```

本项目采用 [MIT License](LICENSE) 开源发布。
