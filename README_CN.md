# Config_fft_ip (v2)

[![RTL CI (Icarus Verilog)](https://github.com/e-laniakea/Config_fft_ip/actions/workflows/ci.yml/badge.svg)](https://github.com/e-laniakea/Config_fft_ip/actions/workflows/ci.yml)

[English](README.md) · [中文](README_CN.md) · [架构与集成](docs/ARCHITECTURE_CN.md) · [接口时序图 (8×WaveDrom)](docs/TIMING_DIAGRAMS_CN.md) · [变更日志](CHANGELOG.md) · [贡献指南](CONTRIBUTING.md) · [MIT](LICENSE)

基于纯可综合 Verilog-2001 重构的精简高性能连续流定点 FFT / IFFT IP，支持 `N = 128..2048` 点与 `P = 1, 2, 4, 8` 路复数并行输入输出，提供标准 AMBA AXI4-Stream 顶层（`fft_axis_top`，固定 8-bit 字节对齐 `TDATA`）。

`v2` 采用双内核架构精炼重构：`P = 1` 采用高能效 **Radix-$2^2$ SDF** 内核，`P = 2, 4, 8` 采用混合基 **SSR MDC** 内核；**彻底移除 CORDIC、4 乘法器、内置乒乓帧缓冲与 `TLAST` 重同步等冗余模块**，全系使用 **3 乘法器 DSP48** + 零 DSP $W_4$/$W_8$ 蝶形 + 单表对称静态 1/4 波整型 ROM（`scripts/gen_twiddle_rom.py`）；同时原生支持 **非缩放（Unscaled, `SCALING_MODE=0`）** 与 **块缩放（Block-Scaled $1/N$, `SCALING_MODE=1`）**。

## 架构特性

- **统一 AXI4-Stream 顶层双核心引擎（`fft_axis_top.v`）**：
  - `P = 1`（`fft_r22sdf_core.v`）：面向单通道场景的连续流 Radix-$2^2$ SDF 内核，LUTRAM 1 拍寄存 / BRAM `DO_REG` 2 拍寄存读取，支持任意帧间间隔无停顿排空，128 点端到端延迟仅 **296 拍**。
  - `P = 2, 4, 8`（`fft_ssr_core.v`）：混合基 DIF SSR MDC 内核，集成 AAGU/循环移位/单端口 READ_FIRST 存储块（`fft_stage.v`）、单拍加法深度全流水线 R=1/2/3 蝶形单元（`fft_bf.v`）、前瞻计数控制（`fft_ctrl.v`）及可选自然序乒乓 BRAM 重排（`fft_reorder.v`）。
- **纯 3 乘法 DSP48 与单表对称静态 1/4 波 ROM**：
  - 凡周期 $2^{NB} \ge 16$ 的非平凡旋转因子均采用 8 拍 3 乘法 DSP48 复数旋转器（`fft_cmult.v`：`P1=(x-y)C, P2=y(C-S), P3=x(C+S)`），从单表对称静态头文件 [`rtl/include/fft_tw_rom.vh`](rtl/include/fft_tw_rom.vh)（512 项 38 位小数 `cos` 主表 + 对称推导 `sin`）查表；默认 `TW_W=18` 精确契合单个 DSP48E1 18-bit B 端口，`TW_W=25` 供大点数/宽输入高精度场景。
  - $W_4$（象限交换取反）与 $W_8$（`fft_csd_w8` 平衡 CSD 展开 + 偶对称收敛舍入）完全 **零 DSP** 实现。
- **标准 AMBA AXI4-Stream 零组合穿透流控**：
  - 固定按 8-bit 字节边界对齐 `s_axis_tdata` / `m_axis_tdata`（输出高位填充固定为 `0`），可直接接入 Vivado Block Design / AXI DMA / AXI-Stream Interconnect；
  - 输入端 2 级零组合穿透 Skid Buffer + 输出端 16 深度 FWFT 弹性 FIFO（`prog_full_q >= 10` 寄存驱动 `core_ce_q`），彻底隔断 `m_axis_tready`、`core_ce_q` 与 `s_axis_tready` 之间的组合路径；若上游存在“残帧死等”需求，外接标准 AXI-Stream Packet FIFO 即可解耦。
- **无偏定点运算**：
  - 全链路采用奇进偶舍收敛舍入（Convergent Rounding），可选非缩放全精度 `WO = W_IN + 1 + N_LOG2` 或 $1/N$ 块缩放 `WO = W_IN + 1`。

## 参数列表（`fft_axis_top`）

| 参数 | 默认值 | 取值与含义 |
|---|---:|---|
| `N_LOG2` | 11 | `7..11`，变换点数 `N = 2^N_LOG2`（`128..2048`） |
| `P_LOG2` | 3 | `0..3`，并行路数 `P = 2^P_LOG2`（`1, 2, 4, 8`） |
| `W_IN` | 14 | `8..24`，有符号二进制补码输入位宽 |
| `W_FRAC` | 4 | `0..6`，级间小数保护位宽 |
| `TW_W` | 18 | `8..25`，旋转系数位宽（`18` 匹配单 DSP48E1 B 端口，`25` 为高精度档） |
| `BAW` | 7 | 存储深度 `>= 2^BAW` 推断 Block RAM（含 `DO_REG`），更小则用 LUTRAM |
| `OUT_REORDER` | 1 | `1` 自然序重排输出，`0` 原生倒序输出 |
| `SCALING_MODE` | 0 | `0` 非缩放（`WO = W_IN + 1 + N_LOG2`），`1` $1/N$ 块缩放（`WO = W_IN + 1`） |

> 接口约定：`aclk` 上升沿同步低有效复位 `aresetn`；`s_axis_tdata` / `m_axis_tdata` 固定向上对齐 8-bit 字节边界，通道 `l` 打包位于 `[2*W*l +: 2*W] = {im, re}`；每帧第 0 拍锁存 `s_axis_tuser` 选择 FFT（`0`）或 IFFT（`1`）并透传至 `m_axis_tuser`；`err_tlast` 在帧界错误时拉高 1 拍诊断脉冲。

## 目录结构

```text
Config_fft_ip/
├── rtl/
│   ├── include/          # fft_plan.vh、fft_tw_rom.vh（单表对称 512 项静态 ROM）
│   ├── fft_axis_top.v    # 精简标准 AXI4-Stream 顶层（2 级 Skid + 16 深度 FWFT FIFO）
│   ├── fft_r22sdf_core.v # 专用 P=1 Radix-2^2 SDF 内核
│   ├── fft_ssr_core.v    # 混合基 P=2,4,8 SSR MDC 内核
│   ├── fft_stage.v       # 单级 SSR（内联 AAGU + RCS/LCS + SP READ_FIRST 存储）
│   ├── fft_bf.v          # 全流水 R=1/2/3 蝶形、平衡 CSD W8 与收敛舍入
│   ├── fft_cmult.v       # 8 拍 3 乘法 DSP48 复数旋转器
│   ├── fft_twiddle.v     # 双口共享 ROM 池与 0-DSP W4/W8 旋转单元
│   ├── fft_reorder.v     # 自然序乒乓 BRAM 输出重排器
│   ├── fft_ctrl.v        # 前瞻式 SSR 级间计数与控制状态机
│   └── fft_mem.v         # SP / SDP BRAM（含 DO_REG）与 LUTRAM 参数化原语
├── tb/
│   ├── oss/              # 零许可纯 Verilog-2001 Icarus Verilog 自检测试台
│   └── ...               # 模块化 UVM 1.2 验证平台 + 双向 SVA + 双轨参考模型 + 多维覆盖率
├── bench/                # Vivado 2022.2 OOC/P&R、MATLAB R2025a 与 8 组正交矩阵对比编排脚本
├── scripts/              # ROM 生成/校验、开源仿真回归、WaveDrom 渲染、UVM 回归与基准脚本
├── results/              # Icarus 回归报告、UVM 回归报告、全矩阵量化/资源 CSV 与 P&R 签核记录
├── docs/
│   ├── ARCHITECTURE*.md  # 中英文双语架构、定点数、延迟与集成指南
│   ├── TIMING_DIAGRAMS*.md # 中英文接口时序说明（8 张实测 WaveDrom SVG）
│   ├── timing/           # WaveJSON 源码与离线渲染独立 SVG 波形图
│   └── images/           # 对比可视化图表
├── .github/workflows/    # GitHub Actions 自动化 CI（Icarus Verilog 14 组回归 + ROM 自检）
├── CHANGELOG.md          # v1 -> v2 演进与接口变更说明
└── CONTRIBUTING.md       # 贡献规范与本地验证清单
```

## 全矩阵三方实测对比（v2 vs Vivado XFFT v9.1 vs MATLAB R2025a HDL Coder）

为全面检验各配置维度（点数 `N = 128..2048`、并行度 `P = 1, 2, 4, 8`、输入位宽 `14/16-bit`、非缩放/块缩放 $1/N$、自然序/倒序输出），构建了 **8 组正交实测矩阵（共 29 个核心变体）**（完整数据见 [`results/full_matrix_benchmark.csv`](results/full_matrix_benchmark.csv)、5 帧逐帧误差见 [`results/full_matrix_accuracy.csv`](results/full_matrix_accuracy.csv)）。所有对比核心均施加完全相同的 5 帧复数测试向量（`impulse`、`single_tone`、`multi_tone`、`chirp`、`noise`），并在 Vivado 2022.2 下执行同等条件 100 MHz Out-of-Context 综合。

> 工具能力边界说明：Vivado XFFT v9.1（`pipelined_streaming_io`）**仅原生支持 `P = 1`**；MATLAB R2025a `dsphdlxfrm2/FFT` 支持 `P = 1, 2, 4, 8`，但 `P > 1` 向量模式下 `BitReversedOutputV` 为只读 `true`，**仅能输出位倒序（BitRev）**。因此在 `P > 1` 场景下同时列出本 IP 的 **自然序（`OUT_REORDER=1`）** 与 **原生序（`OUT_REORDER=0`，与 MATLAB 倒序同口径对齐）** 数据。

### 1. 单路 `P = 1` 全工况对比（`xc7a35tcpg236-1`, OOC 100 MHz）

| 工况 | 核心实现 | LUTs | FFs | BRAM | DSP48E1 | 估算 Fmax (MHz) | 延迟（拍） | 输出位宽 | 噪声 SQNR (dB) | 噪声 RMS / 峰值 (LSB) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **c01** `N=128` 14b 非缩放 自然序 | **Ours v2 (`TW=18`)** | 2626 | **2389** | 1.0 | **6** | 202.3 | **296** | 22 | **100.09** | 0.742 / 1.584 |
| | **Ours v2 (`TW=25`)** | 2707 | 2574 | 1.0 | 12 | 198.5 | **296** | 22 | **105.17** | **0.413 / 0.740** |
| | Vivado XFFT v9.1 (`TW=24`) | **1914** | 3395 | 1.0 | 16 | **280.6** | 363 | 22 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder | 2286 | 4225 | 1.0 | 12 | 226.3 | 306 | 21 | 77.02 | 10.558 / 29.326 |
| **c02** `N=128` 14b 缩放 $1/N$ 自然序 | **Ours v2 Scaled (`TW=18`)** | 2306 | **2071** | **0.5** | **6** | 202.1 | **296** | 15 | **62.20** | **0.454 / 0.805** |
| | Vivado XFFT v9.1 Scaled (`TW=24`) | **1626** | 2626 | **0.5** | 12 | **280.6** | 356 | 14 | 59.87 | 0.595 / 1.098 |
| | MATLAB HDL Coder Scaled | 1975 | 3455 | 1.0 | 12 | 232.3 | 306 | 14 | 50.37 | 1.775 / 5.268 |
| **c03** `N=128` 14b 非缩放 倒序 | **Ours v2 BitRev (`TW=18`)** | 2611 | **2370** | **0.0** | **6** | 202.3 | **166** | 22 | **100.09** | **0.742 / 1.584** |
| | Vivado XFFT v9.1 BitRev (`TW=24`) | **1860** | 3233 | **0.0** | 16 | **280.6** | 231 | 22 | 90.59 | 2.213 / 6.807 |
| | MATLAB HDL Coder BitRev | 2256 | 4163 | **0.0** | 12 | 226.3 | 195 | 21 | 77.02 | 10.558 / 29.326 |
| **c04** `N=1024` 16b 非缩放 自然序 | **Ours v2 (`TW=25`)** | 3831 | **3580** | 6.5 | 24 | 182.8 | 2108 | 27 | **123.43** | **0.575 / 1.394** |
| | Vivado XFFT v9.1 (`TW=24`) | **3192** | 5748 | **4.5** | 22 | **271.7** | 2184 | 27 | 102.52 | 6.382 / 19.769 |
| | MATLAB HDL Coder | 4194 | 7077 | 6.0 | **16** | 175.8 | **2106** | 26 | 88.53 | 31.952 / 92.661 |
| **c05** `N=2048` 14b 缩放 $1/N$ 自然序 | **Ours v2 Scaled (`TW=18`)** | 3586 | **3131** | 8.0 | **12** | 182.7 | 4164 | 15 | **50.93** | **0.415 / 0.767** |
| | Vivado XFFT v9.1 Scaled (`TW=24`) | **2588** | 4248 | 6.5 | 20 | **251.3** | 4228 | 14 | 47.53 | 0.614 / 1.365 |
| | MATLAB HDL Coder Scaled | 3665 | 5614 | **6.0** | 20 | 214.9 | **4136** | 14 | 38.06 | 1.826 / 7.588 |

### 2. 多路高吞吐 `P = 2, 4, 8` 对比（OOC 100 MHz，Vivado XFFT 不支持多路）

| 工况 / 器件 | 核心实现 | 输出序 | LUTs | FFs | BRAM | DSP48E1 | 估算 Fmax (MHz) | 延迟（拍） | 噪声 SQNR (dB) | 噪声 RMS / 峰值 (LSB) |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **c06** `N=256 P=2` 14b 非缩放 (`35T`) | **Ours v2 (`TW=18`)** | **自然序** | 5063 | 4964 | 5.0 | **15** | 206.4 | 593 | **100.39** | **1.027 / 2.796** |
| | **Ours v2 (`TW=18`)** | 原生序 | 4908 | **4856** | 3.0 | **15** | 198.5 | 462 | **100.39** | **1.027 / 2.796** |
| | MATLAB HDL Coder (`P=2`) | 仅 BitRev | **4550** | 8315 | **0.0** | 24 | **215.3** | **196** | 76.30 | 16.428 / 39.820 |
| **c07** `N=512 P=4` 16b 缩放 $1/N$ (`200T`) | **Ours v2 Scaled (`TW=18`)** | **自然序** | 7094 | 7072 | 9.5 | **33** | 184.0 | 500 | **69.12** | **0.411 / 0.687** |
| | **Ours v2 Scaled (`TW=18`)** | 原生序 | **6804** | **6915** | 7.5 | **33** | **184.1** | 369 | **69.12** | **0.411 / 0.687** |
| | MATLAB HDL Coder Scaled (`P=4`) | 仅 BitRev | 9125 | 15883 | **4.0** | 56 | 175.3 | **206** | 56.31 | 1.796 / 5.455 |
| **c08-U** `N=2048 P=8` 14b 非缩放 (`200T`) | **Ours v2 (`TW=18`)** | **自然序** | 20827 | 19255 | 23.5 | **81** | 175.3 | 876 | **99.96** | 3.003 / 9.748 |
| | **Ours v2 (`TW=25`)** | **自然序** | 21548 | 20089 | 27.0 | 120 | 175.2 | 876 | **112.45** | **0.713 / 2.460** |
| | **Ours v2 (`TW=18`)** | 原生序 | **19301** | **18785** | **15.5** | **81** | 175.3 | 617 | **99.96** | 3.003 / 9.748 |
| | MATLAB HDL Coder (`P=8`) | 仅 BitRev | 24582 | 42716 | 16.0 | 140 | **185.6** | **349** | 74.88 | 53.874 / 152.534 |
| **c08-S** `N=2048 P=8` 14b 缩放 $1/N$ (`200T`) | **Ours v2 Scaled (`TW=18`)** | **自然序** | 17034 | 15180 | 19.5 | **60** | 180.1 | 876 | **50.99** | **0.412 / 0.758** |
| | **Ours v2 Scaled (`TW=18`)** | 原生序 | **16150** | **14898** | 15.5 | **60** | 180.1 | 617 | **50.99** | **0.412 / 0.758** |
| | MATLAB HDL Coder Scaled (`P=8`) | 仅 BitRev | 20470 | 33577 | **8.0** | 140 | **193.8** | **349** | 38.06 | 1.826 / 7.588 |

![全 8 组正交矩阵对比图](docs/images/v2_full_matrix_comparison.png)

### 3. v2 相对 v1 演进收益（128 点 `P=1` & 2048 点 `P=8`，OOC 100 MHz）

| 实现版本 | 器件 / 工况 | LUTs | FFs | BRAM | DSP48E1 | 估算 Fmax (MHz) | 延迟（拍） |
|---|---|---:|---:|---:|---:|---:|---:|
| v1 SSR-CORDIC / DSP4 / DSP3 | `35T` 128pt `P=1` | 13440 / 4687 / 4666 | 11699 / 4106 / 4254 | 2.0 / 3.0 / 3.0 | 0 / 44 / 34 | 162.9 / 173.3 / 173.3 | 850 / 646 / 646 |
| **v2 R22SDF (`TW=18`, Unscaled / Scaled)** | `35T` 128pt `P=1` | **2626 / 2306** | **2389 / 2071** | **1.0 / 0.5** | **6 / 6** | **202.3 / 202.1** | **296 / 296** |
| v1 default (SSR-CORDIC, `P=8`) | `200T` 2048pt `P=8` | 61071 | 50708 | 20.0 | 0 | 147.8 | 964 |
| **v2 SSR (`TW=18`, Unscaled / Scaled)** | `200T` 2048pt `P=8` | **20827 (-65.9%) / 17034 (-72.1%)** | **19255 (-62.0%) / 15180 (-70.1%)** | 23.5 / **19.5** | 81 / 60 | **175.3 / 180.1** | **876 / 876** |

### 4. Vivado 2022.2 全布局布线（Place & Route）时序与 Methodology 零告警签核（[`results/v2_routed_pr_summary.csv`](results/v2_routed_pr_summary.csv)）

| 目标配置 | 器件型号 | 目标频率 | LUTs | FFs | BRAM | DSP | 实测 WNS (ns) | 实测 WHS (ns) | 实测 Fmax (MHz) | Meth Crit / Warn |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **v2 P=1 N=128 Unscaled (TW=18)** | `xc7a35tcpg236-1` | 200.0 MHz | 2452 | 2390 | 1.0 | 6 | **+0.131** | **+0.028** | **205.4** | **0 / 0** |
| **v2 P=8 N=2048 Scaled 1/N (TW=18)** | `xc7a200tsbg484-1` | 150.0 MHz | 16028 | 15186 | 19.5 | 60 | **+0.116** | **+0.028** | **152.6** | **0 / 0** |

![v2 硬件资源与延迟对照](docs/images/v2_hardware_comparison.png)

![v2 精度 SQNR 与峰值误差对照](docs/images/v2_accuracy_comparison.png)

## 仿真验证与快速上手

- **零许可开源回归：14/14 PASS（84 帧 FFT/IFFT）**（[`results/oss_sim_summary.txt`](results/oss_sim_summary.txt)）：纯开源 **Icarus Verilog (`-g2005 -Wall`, 0 Warning) + Python/NumPy** 即可一键运行，无需任何商业仿真器许可；覆盖 `P=1,2,4,8`、`N=128..2048`、`W_IN=8/14/16/24`、`TW_W=18/25`、缩放/非缩放、自然序/原生序、反压/气泡/帧间隔压力、字节对齐补零断言、`TLAST` 故障注入及帧中同步复位恢复，并已接入 GitHub Actions CI 自动回归。
- **UVM 1.2 全量矩阵：18/18 PASS（372 帧）**（[`results/v2_uvm_summary.txt`](results/v2_uvm_summary.txt)）：在 ModelSim SE-64 10.5 下额外完成双向 SVA、定点参考模型逐比特 0-LSB 一致性、有效 SQNR/RMS 硬门限与 5 维 + 3 交叉功能覆盖率（全部 `full_regression_test` 达 **100.0%**）。
- 更多模块细节与实测周期延迟表见 [架构与集成说明](docs/ARCHITECTURE_CN.md) 与 [8 张接口时序图](docs/TIMING_DIAGRAMS_CN.md)。

```powershell
# 1. 零许可开源自检回归（仅需 Icarus Verilog + Python NumPy，约 30~45 秒）
python scripts/gen_twiddle_rom.py --check
python scripts/run_oss_sim.py               # 完整 14 组矩阵（--quick 运行 4 组快测）

# 2. UVM 1.2 单项与全量 18 组矩阵回归（ModelSim SE-64 + UVM 1.2）
.\scripts\run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -WIn 14 -TwW 18 -ScalingMode 0
.\scripts\run_regression.ps1

# 3. 离线重新渲染 8 张 WaveDrom 接口时序 SVG（可选）
python scripts/render_timing.py

# 4. 复现 Vivado OOC/P&R 与全 8 组三方正交对比矩阵（需 Vivado 2022.2 + MATLAB R2025a）
.\scripts\run_v2_benchmark.ps1
python bench/run_matrix_benchmark.py
```

本项目采用 [MIT License](LICENSE) 开源发布。
