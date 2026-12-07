[English](README.md) | [中文文档](README_CN.md)

# Config_fft_ip — 可配置连续流定点 FFT/IFFT RTL IP

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![HDL](https://img.shields.io/badge/HDL-Verilog%20%7C%20SystemVerilog-orange.svg)](#仓库目录结构)
[![Verification](https://img.shields.io/badge/Verification-UVM%201.2%20(100%25%20Cov)-brightgreen.svg)](#uvm-12-验证与全参数扫描)
[![FPGA](https://img.shields.io/badge/FPGA-Artix--7%20Synthesized-purple.svg)](#硬件资源与时序对比artix-7-ooc-综合)

**Config_fft_ip** 是一个支持参数化配置的连续流、全精度无溢出（Unscaled）定点 **FFT/IFFT RTL IP**，基于可综合 Verilog-2001/2005 编写，提供标准 **AXI4-Stream** 顶层封装（`fft_ssr_axis_top`）与原生高速流接口（`fft_ssr_top`），配套完整的分层 **UVM 1.2** 验证平台，以及与 **Xilinx Vivado XFFT v9.1**、**MATLAB R2025a HDL Coder** 的可复现精度与综合对比基准。

## 核心特性

- **灵活参数配置**：点数 `N = 2^N_LOG2`（`128, 256, 512, 1024, 2048`），每拍并行路数 `P = 2^P_LOG2`（`1, 2, 4, 8`）。
- **双旋转因子架构可选**：
  - `TW_ARCH = 0`：流水线 CORDIC（`fft_ssr_cordic`，**0 DSP、0 旋转因子 ROM**），带 24 位 CSD 增益补偿与象限/零残差精确旁路。
  - `TW_ARCH = 1`：四分之一周期查找表 + DSP48 复数乘法器（`fft_ssr_cmult`），支持象限预旋转与无偏收敛舍入（奇进偶舍）。
- **超高数值精度**：无缩放防溢出字长增长（`W_IN` → `W_IN + 1 + N_LOG2`），中间级保留 `W_FRAC` 位小数保护位，`fft_ssr_bs8` 内置 24 位 CSD `1/√2` 乘法器，末级使用 `fft_ssr_round` 收敛舍入；128 点多音、线性调频（Chirp）与随机噪声输入下 SQNR 达 **101–112 dB**（比 Xilinx XFFT v9.1 高约 **15 dB**，比 MATLAB HDL Coder 高约 **28 dB**）。
- **标准 AXI4-Stream 与原生双顶层**：
  - `fft_ssr_axis_top`：完整 `s_axis_*` / `m_axis_*` 握手机制，支持上游任意帧间空隙与帧内气泡、下游 `tready` 反压，以及通过 `s_axis_tuser` / `m_axis_tuser` 实现背靠背零气泡混合 FFT/IFFT。
    每帧固定为 `N/P` 个实际握手拍。输入 TLAST 提前或缺失时，新增末尾输出 `frame_error` 在握手后的周期置位；不丢数据、不重新分帧，输出 TLAST 仍按定长产生。不使用诊断时可不连接（建议按名称连接端口）。帧中断流会冻结共享内核，也可能延迟前帧排空；独立排空期限需系统级缓冲。`P=1` 复用双通道内核，不是最小面积的串行 FFT。
  - `fft_ssr_top`：轻量级原生接口，暴露 `ce`、`sop`/`sop_ready`、`busy`、`first_out`、`last_out`、`valid_out`、`fft_ifft_out`，并支持 `OUT_REORDER = 0` 旁路输出重排缓存以节省 BRAM 与延迟。

---

## 仓库目录结构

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
│   ├── fft_ssr_mcl.v               # 基于窗口历史的主控状态机与每帧方向流水线
│   ├── fft_ssr_stage.v             # 存储交替 + 蝶形处理单元单级模块
│   ├── fft_ssr_aagu.v              # 无冲突交织 Bank 地址发生器
│   ├── fft_ssr_cshift.v            # 循环移位交叉开关（RCS / LCS）
│   ├── fft_ssr_mem.v               # 兼容 READ_FIRST 的双端口 BRAM / LUT-RAM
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
│   └── sweep/sweep_tb.sv           # 多配置背靠背混合 FFT/IFFT 参数扫描平台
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

---

## 参数与接口说明

| 参数 | 默认值 | 取值范围 | 说明 |
|---|---:|---|---|
| `N_LOG2` | `11` | `7..11` | 变换点数 `N = 2^N_LOG2`（`128 .. 2048`） |
| `P_LOG2` | `3` | `0..3` | 每拍并行路数 `P = 2^P_LOG2`（`1, 2, 4, 8`） |
| `W_IN` | `14` | `8..24` | 有符号输入 I/Q 位宽；输出位宽为 `WO = W_IN + 1 + N_LOG2` |
| `ITER` | `22` | `8..24` | CORDIC 微旋转迭代级数（`TW_ARCH = 0`） |
| `W_FRAC` | `5` | `0..8` | 中间级小数保护位宽 |
| `TW_ARCH` | `0` | `0, 1` | `0` = CORDIC（纯 LUT，0 DSP），`1` = 四分之一波 ROM + DSP48 |
| `TW_W` | `25` | `8..25` | `TW_ARCH = 1` 时的旋转因子位宽 |
| `BAW` | `7` | 整数 | 行数 ≥ `2^BAW` 时推断 Block RAM，否则使用 LUT-RAM |
| `OUT_REORDER` | `1` | `0, 1` | `1` = 自然序输出重排缓存，`0` = 旁路重排（原生顺序输出） |

### AXI4-Stream 通道打包规范（`fft_ssr_axis_top`）
- **输入（`s_axis_tdata`）**：`[2*W_IN*P-1:0]`，第 `l` 路位于 `[2*W_IN*l +: 2*W_IN]` = `{x_im[l], x_re[l]}`。`s_axis_tuser`（`0` = FFT，`1` = IFFT）在每帧第 0 拍锁存并随流水线传递至 `m_axis_tuser`。
- **输出（`m_axis_tdata`）**：`[2*WO*P-1:0]`，第 `l` 路位于 `[2*WO*l +: 2*WO]` = `{y_im[l], y_re[l]}`。

详细架构评审、修复细节与单路/多路资源权衡请参阅 [docs/ARCHITECTURE_CN.md](docs/ARCHITECTURE_CN.md)。

---

## 三方四核对比结果（Config_fft_ip vs Xilinx XFFT v9.1 vs MATLAB R2025a HDL Coder）

四个 IP 均在完全相同的 **128 点、1 采样/时钟、正向 FFT、非缩放（Unscaled）、自然序输出** 条件下进行测试，输入为完全一致的 5 帧 14-bit 有符号复数序列（`impulse`、`single_tone`、`multi_tone`、`chirp`、`noise`），真值采用输入量化后的双精度 `numpy.fft.fft`。

![四核数值精度对比图](docs/images/accuracy_comparison.png)

### 数值精度实测（`results/accuracy_metrics.csv`）

| IP 核配置 | 单音 SQNR (dB) | 多音 SQNR (dB) | Chirp SQNR (dB) | 噪声 SQNR (dB) | 噪声 RMS (LSB) | 噪声峰值误差 (LSB) |
|---|---:|---:|---:|---:|---:|---:|
| **SSR-CORDIC（本 IP）** | 110.55 | **101.29** | 104.39 | **105.16** | **0.414** | **0.693** |
| **SSR-DSP（本 IP）** | **112.36** | **101.29** | **104.89** | 105.11 | 0.416 | 0.761 |
| Vivado 2022.2 XFFT v9.1 | 94.57 | 86.46 | 88.56 | 90.59 | 2.213 | 6.807 |
| MATLAB R2025a HDL Coder | 77.62 | 77.11 | 76.83 | 77.02 | 10.558 | 29.326 |

*（四个内核在全幅复数冲激帧 `impulse` 上均实现 0.000 LSB 精确匹配。）*

### 硬件资源与时序实测（Artix-7 OOC 综合，`results/hardware_metrics.csv`）

基于 **Vivado 2022.2** 对 `xc7a35tcpg236-1` 进行 Out-of-Context（OOC）综合，时钟约束为 100 MHz（`10.0 ns`，估算主频 `Fmax_est = 1000 / (10.0 - WNS)`）。

![Artix-7 综合资源与精度-延迟权衡图](docs/images/hardware_comparison.png)

| IP 核配置 | Slice LUTs | Slice Registers (FFs) | RAMB18 等效 | DSP48E1 | WNS (ns) | 估算主频 (MHz) | 首入首出延迟 (周期) | 输出位宽 |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **SSR-CORDIC（本 IP，`P=1`）** | 12,962 | 11,296 | 4 | **0** | 3.854 | 162.7 | 850 | 22-bit |
| **SSR-DSP（本 IP，`P=1`）** | 4,669 | 4,098 | 6 | 44 | 4.223 | 173.1 | 646 | 22-bit |
| Vivado 2022.2 XFFT v9.1 | 1,914 | 3,395 | 2 | 16 | 6.436 | 280.6 | 363 | 22-bit |
| MATLAB R2025a HDL Coder | 2,286 | 4,225 | 2 | 12 | 5.582 | 226.3 | 306 | 21-bit |

---

## UVM 1.2 验证与全参数扫描

- **分层 UVM 1.2 平台（`tb/uvm/`）**：包含 AXI4-Stream 接口协议与保持稳定性断言（`fft_axis_if.sv`）、可注入气泡的主动 Driver、可配反压 Responder、双端 Monitor、双精度 DFT/IDFT 计分板以及交叉功能覆盖率收集器。
- **UVM 回归结果（ModelSim SE-64 10.5，`fft_full_regression_test`）**：
  - `N=128, P=1, TW_ARCH=0`：14 帧全部通过，`UVM_ERROR : 0`，功能覆盖率 **100.00%**，最差有限 SQNR `101.29 dB`，峰值误差 `1.140 LSB`（覆盖背靠背混合 FFT/IFFT、上游气泡、下游反压及在途同步复位恢复）。
  - `N=128, P=1, TW_ARCH=1`：14 帧全部通过，`UVM_ERROR : 0`，功能覆盖率 **100.00%**。
  - `N=256, P=4, TW_ARCH=0`：14 帧全部通过，`UVM_ERROR : 0`，功能覆盖率 **100.00%**，最差有限 SQNR `104.40 dB`，峰值误差 `2.000 LSB`。
- **47 组参数扫描（`results/sweep_summary.txt`）**：覆盖 `N` ∈ {128, 256, 512, 1024, 2048}、`P` ∈ {1, 2, 4, 8}、`TW_ARCH` ∈ {0, 1}、`OUT_REORDER` ∈ {0, 1} 以及背靠背混合 FFT/IFFT，47 组全部精确匹配声明 `LATENCY` 并通过验证。

---

## 本地一键复现（PowerShell，仓库根目录）

环境要求：Python 3.10+（`numpy`, `matplotlib`）、ModelSim SE-64 10.5（含 UVM 1.2 与 64 位 MinGW GCC）、Vivado 2022.2（含 Artix-7 器件支持）、MATLAB R2025a（Simulink, Fixed-Point Designer, DSP HDL Toolbox, HDL Coder）以及 Icarus Verilog。

```powershell
# 1. 运行 UVM 1.2 全功能回归测试（CORDIC、DSP、4 路并行）
./scripts/run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -TwArch 0
./scripts/run_uvm.ps1 -TestName fft_full_regression_test -NLog2 7 -PLog2 0 -TwArch 1
./scripts/run_uvm.ps1 -TestName fft_full_regression_test -NLog2 8 -PLog2 2 -TwArch 0

# 2. 运行 47 组全配置混合 FFT/IFFT 参数扫描
./scripts/run_sweep.ps1 -Simulator modelsim

# 3. 一键运行四核仿真 + Vivado Artix-7 OOC 综合 + 精度/硬件对比出图
./scripts/run_benchmark.ps1
```

## 开源许可

本项目采用 [MIT License](LICENSE) 开源发布。
