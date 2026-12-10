# Config_fft_ip

[English](README.md) | [中文文档](README_CN.md)

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL](https://img.shields.io/badge/HDL-Verilog%20%7C%20SystemVerilog-orange.svg)](#目录结构)
[![Verification](https://img.shields.io/badge/Verification-UVM%201.2%20(100%25%20Cov)-brightgreen.svg)](#仿真验证)
[![FPGA](https://img.shields.io/badge/FPGA-Artix--7%20Synthesized-purple.svg)](#硬件资源与时序对比artix-7-ooc-综合)

可综合 Verilog-2001/2005 编写的参数化连续流、全精度无溢出定点 **FFT/IFFT RTL IP**。自带 **AXI4-Stream** 封装（`fft_ssr_axis_top`）、原生流接口（`fft_ssr_top`）、UVM 1.2 验证平台，以及与 **Xilinx Vivado XFFT v9.1**、**MATLAB R2025a HDL Coder** 的精度和硬件资源对比。

## 主要特性

- **点数与并行度**：支持 `N = 128 .. 2048`（`N_LOG2 = 7..11`）和每拍 `P = 1, 2, 4, 8` 路并行样本（`P_LOG2 = 0..3`）
- **双旋转后端**：可选无乘法器流水线 CORDIC（`TW_ARCH = 0`，0 DSP）或四分之一波 ROM + DSP48（`TW_ARCH = 1`）
- **高定点精度**：全精度防溢出位宽增长（`WO = W_IN + 1 + N_LOG2`），内置保护位与收敛舍入（128 点下 SQNR 达 `101-112 dB`）
- **AXI4-Stream 与原生顶层**：`fft_ssr_axis_top` 支持逐帧 `tuser` 切换 FFT/IFFT、上游断流停顿、下游反压与 `frame_error` 诊断；`fft_ssr_top` 支持直连流控与可选 `OUT_REORDER = 0` 重排旁路

## 快速运行

环境要求：Python 3.10+（`numpy`, `matplotlib`）、ModelSim SE-64 10.5（含 UVM 1.2 与 64 位 MinGW GCC）、Vivado 2022.2（`xc7a35tcpg236-1`）、MATLAB R2025a（Simulink, Fixed-Point Designer, DSP HDL Toolbox, HDL Coder）以及 Icarus Verilog。

```powershell
# 1. 运行 UVM 1.2 回归测试（CORDIC、DSP、4 路并行）
.\scripts\run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -TwArch 0
.\scripts\run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -TwArch 1
.\scripts\run_uvm.ps1 -TestName fft_full_regression_test -NLog2 8 -PLog2 2 -TwArch 0

# 2. 运行 47 组混合 FFT/IFFT 参数扫描 + frame_error 诊断（modelsim 或 iverilog）
.\scripts\run_sweep.ps1 -Simulator modelsim
.\scripts\run_sweep.ps1 -Simulator iverilog

# 3. 运行四核仿真对比 + Vivado Artix-7 OOC 综合 + 生成对比图
.\scripts\run_benchmark.ps1
```

## 参数与接口

| 参数 | 默认值 | 取值范围 | 说明 |
|---|---:|---|---|
| `N_LOG2` | `11` | `7..11` | 变换点数 `N = 2^N_LOG2`（`128 .. 2048`） |
| `P_LOG2` | `3` | `0..3` | 每拍并行路数 `P = 2^P_LOG2`（`1, 2, 4, 8`） |
| `W_IN` | `14` | `8..24` | 有符号输入 I/Q 位宽；输出位宽为 `WO = W_IN + 1 + N_LOG2` |
| `ITER` | `22` | `8..24` | CORDIC 微旋转迭代级数（`TW_ARCH = 0`） |
| `W_FRAC` | `5` | `0..8` | 中间级小数保护位宽 |
| `TW_ARCH` | `0` | `0, 1` | `0` = CORDIC（纯 LUT，0 DSP），`1` = 四分之一波 ROM + DSP48 |
| `TW_W` | `25` | `8..25` | `TW_ARCH = 1` 时的旋转因子位宽 |
| `BAW` | `7` | 整数 | 行数 `>= 2^BAW` 时推断 Block RAM，否则使用 LUT-RAM |
| `OUT_REORDER` | `1` | `0, 1` | `1` = 自然序输出重排缓存，`0` = 旁路重排（原生顺序输出） |

### AXI4-Stream 通道打包（`fft_ssr_axis_top`）

- **输入（`s_axis_tdata`）**：`[2*W_IN*P-1:0]`，第 `l` 路位于 `[2*W_IN*l +: 2*W_IN]` = `{x_im[l], x_re[l]}`。`s_axis_tuser`（`0` = FFT，`1` = IFFT）在每帧第 0 拍锁存并传递到 `m_axis_tuser`；`frame_error` 在 `s_axis_tlast` 与 `N/P` 拍定长帧尾不一致时拉高 1 个周期。
- **输出（`m_axis_tdata`）**：`[2*WO*P-1:0]`，第 `l` 路位于 `[2*WO*l +: 2*WO]` = `{y_im[l], y_re[l]}`。

详细架构说明与 `P = 1` / 多路资源权衡见 [docs/ARCHITECTURE_CN.md](docs/ARCHITECTURE_CN.md)。

## 目录结构

```text
Config_fft_ip/
├── LICENSE                         # MIT 开源协议
├── README.md                       # 英文文档
├── README_CN.md                    # 中文文档
├── rtl/
│   ├── include/fft_ssr_plan.vh     # 编译期混合基调度规划与延迟函数
│   ├── fft_ssr_axis_top.v          # 标准 AXI4-Stream 顶层封装
│   ├── fft_ssr_top.v               # 原生接口顶层（多路直连或 P=1 变速箱）
│   ├── fft_ssr_core.v              # 多路混合基 DIF 连续流 FFT/IFFT 核心
│   ├── fft_ssr_mcl.v               # 窗口历史主控状态机与每帧方向流水线
│   ├── fft_ssr_stage.v             # 存储交替 + 蝶形处理单级模块
│   ├── fft_ssr_aagu.v              # 无冲突交织 Bank 地址发生器
│   ├── fft_ssr_cshift.v            # 循环移位交叉开关（RCS / LCS）
│   ├── fft_ssr_mem.v               # READ_FIRST 双端口 BRAM / LUT-RAM
│   ├── fft_ssr_bs.v                # 参数化基-2/4/8 蝶形组
│   ├── fft_ssr_bs8.v               # 8 点蝶形单元（含 CSD W8^1 / W8^3）
│   ├── fft_ssr_bf4.v               # 组合逻辑 4 点蝶形单元
│   ├── fft_ssr_csd_w8.v            # 无乘法器 24 位 CSD 1/sqrt(2) 旋转单元
│   ├── fft_ssr_twiddle.v           # 级间旋转因子分发器
│   ├── fft_ssr_cordic.v            # 流水线 CORDIC 旋转器（0 DSP）
│   ├── fft_ssr_cmult.v             # 四分之一波 ROM + DSP48 复数乘法器（收敛舍入）
│   ├── fft_ssr_delay.v             # 零旋转因子通道延迟对齐线
│   ├── fft_ssr_round.v             # 收敛舍入模块（奇进偶舍）
│   └── fft_ssr_out_reorder.v       # 乒乓自然序输出重排缓存
├── tb/
│   ├── uvm/                        # 分层 UVM 1.2 验证环境
│   │   ├── fft_axis_if.sv          # AXI4-Stream 接口及协议/稳定性断言
│   │   ├── fft_uvm_pkg.sv          # Driver、Responder、Monitors、黄金 DFT 计分板、覆盖率
│   │   └── uvm_tb_top.sv           # 可参数化 UVM 顶层测试平台
│   └── sweep/                      # sweep_tb.sv（47 组参数扫描）& frame_error_tb.sv
├── bench/
│   ├── vectors.py                  # 5 帧 14-bit 复数激励与双精度参考生成器
│   ├── compare.py                  # 精度与 Vivado OOC 综合报告解析及绘图脚本
│   ├── vivado/                     # Xilinx XFFT v9.1 仿真与 Artix-7 OOC 综合 Tcl
│   └── matlab/                     # MATLAB R2025a DSP HDL Toolbox / HDL Coder 生成脚本
├── scripts/                        # 一键仿真与基准测试 PowerShell 脚本
├── docs/
│   ├── ARCHITECTURE.md             # 英文架构评审与设计说明
│   ├── ARCHITECTURE_CN.md          # 中文架构评审与设计说明
│   └── images/                     # 对比结果图表
└── results/                        # 实测精度/硬件 CSV 及 47 组参数扫描报告
```

## 精度与资源对比（vs Xilinx XFFT v9.1 & MATLAB HDL Coder）

四个 IP 均在完全相同的 **128 点、1 采样/时钟、正向 FFT、非缩放（Unscaled）、自然序输出** 条件下测试，输入为完全一致的 5 帧 14-bit 有符号复数序列（`impulse`、`single_tone`、`multi_tone`、`chirp`、`noise`），参考真值使用量化后输入的双精度 `numpy.fft.fft`。

![四核数值精度对比图](docs/images/accuracy_comparison.png)

### 数值精度实测（`results/accuracy_metrics.csv`）

| IP 核配置 | 单音 SQNR (dB) | 多音 SQNR (dB) | Chirp SQNR (dB) | 噪声 SQNR (dB) | 噪声 RMS (LSB) | 噪声峰值误差 (LSB) |
|---|---:|---:|---:|---:|---:|---:|
| **SSR-CORDIC（本 IP）** | 110.55 | **101.29** | 104.39 | **105.16** | **0.414** | **0.693** |
| **SSR-DSP（本 IP）** | **112.36** | **101.29** | **104.89** | 105.11 | 0.416 | 0.761 |
| Vivado 2022.2 XFFT v9.1 | 94.57 | 86.46 | 88.56 | 90.59 | 2.213 | 6.807 |
| MATLAB R2025a HDL Coder | 77.62 | 77.11 | 76.83 | 77.02 | 10.558 | 29.326 |

*（四个内核在全幅复数冲激帧 `impulse` 上均实现 0.000 LSB 精确匹配。）*

### 硬件资源与时序对比（Artix-7 OOC 综合）

基于 **Vivado 2022.2** 对 `xc7a35tcpg236-1` 进行 Out-of-Context（OOC）综合，时钟约束为 100 MHz（`10.0 ns`，估算主频 `Fmax_est = 1000 / (10.0 - WNS)`）。原始数据见 [results/hardware_metrics.csv](results/hardware_metrics.csv)。

![Artix-7 综合资源与精度-延迟权衡图](docs/images/hardware_comparison.png)

| IP 核配置 | Slice LUTs | Slice Registers (FFs) | RAMB18 等效 | DSP48E1 | WNS (ns) | 估算主频 (MHz) | 首入首出延迟 (周期) | 输出位宽 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **SSR-CORDIC（本 IP，`P=1`）** | 12,962 | 11,296 | 4 | **0** | 3.854 | 162.7 | 850 | 22-bit |
| **SSR-DSP（本 IP，`P=1`）** | 4,669 | 4,098 | 6 | 44 | 4.223 | 173.1 | 646 | 22-bit |
| Vivado 2022.2 XFFT v9.1 | 1,914 | 3,395 | 2 | 16 | 6.436 | 280.6 | 363 | 22-bit |
| MATLAB R2025a HDL Coder | 2,286 | 4,225 | 2 | 12 | 5.582 | 226.3 | 306 | 21-bit |

## 仿真验证

- **分层 UVM 1.2 平台（`tb/uvm/`）**：内置 AXI4-Stream 协议与稳定保持断言（`fft_axis_if.sv`）、可注入断流停顿的主动 Driver、可配反压 Responder、双端 Monitor、双精度 DFT/IDFT 计分板与交叉功能覆盖率收集器。
- **UVM 回归结果（ModelSim SE-64 10.5，`fft_full_regression_test`）**：
  - `N=128, P=1, TW_ARCH=0`：14 帧全部通过，`UVM_ERROR : 0`，功能覆盖率 **100.00%**，最差有限 SQNR `101.29 dB`，峰值误差 `1.140 LSB`（覆盖连续混合 FFT/IFFT、上游断流、下游反压及在途同步复位恢复）。
  - `N=128, P=1, TW_ARCH=1`：14 帧全部通过，`UVM_ERROR : 0`，功能覆盖率 **100.00%**。
  - `N=256, P=4, TW_ARCH=0`：14 帧全部通过，`UVM_ERROR : 0`，功能覆盖率 **100.00%**，最差有限 SQNR `104.40 dB`，峰值误差 `2.000 LSB`。
- **全参数扫描与 `frame_error` 诊断（`results/sweep_summary.txt`）**：覆盖 `N in {128, 256, 512, 1024, 2048}`、`P in {1, 2, 4, 8}`、`TW_ARCH in {0, 1}`、`OUT_REORDER in {0, 1}` 及混合 FFT/IFFT，47 组全部精确匹配声明 `LATENCY` 并通过；`frame_error_tb`（`PL = 0 / 1`，含复位 `tready == 0` 屏蔽与下游反压下 `TLAST` 错误检测）在 ModelSim 与 Icarus Verilog 下均通过。

## 开源许可

本项目采用 [MIT License](LICENSE) 开源发布。
