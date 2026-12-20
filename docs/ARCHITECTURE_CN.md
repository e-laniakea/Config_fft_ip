# Config_fft_ip (v2) 架构与集成说明

[English](ARCHITECTURE.md) · [项目首页](../README_CN.md) · [接口时序](TIMING_DIAGRAMS_CN.md) · [变更日志](../CHANGELOG.md)

每帧包含 `N = 2^N_LOG2` 个复数样本（`128..2048`），每拍并行处理 `P = 2^P_LOG2` 个复数样本（`1, 2, 4, 8`），一帧共 `M = N / P` 次有效握手。在流水线填满、输入连续且下游持续就绪的稳态下，吞吐率恒为 `P × f_clk` 复数样本/秒。

---

## 1. 双引擎架构设计

`fft_axis_top.v` 在统一的 AMBA AXI4-Stream 顶层下根据 `P_LOG2` 编译期静态例化两套专用内核：

| 并行度 | 例化内核 | 核心架构 | 典型特点 |
|---|---|---|---|
| `P = 1` (`P_LOG2=0`) | [`fft_r22sdf_core.v`](../rtl/fft_r22sdf_core.v) | 连续流 **Radix-$2^2$ SDF** | LUTRAM 1 拍寄存 / BRAM `DO_REG` 2 拍寄存延迟线；支持任意帧间间隔无停顿排空；128 点端到端延迟仅 **296 拍**、仅需 **6 个 DSP48E1** |
| `P = 2, 4, 8` (`P_LOG2=1..3`) | [`fft_ssr_core.v`](../rtl/fft_ssr_core.v) | 混合基 DIF **SSR MDC** | 内联 AAGU + 循环移位 + 单端口 `READ_FIRST` 存储块（[`fft_stage.v`](../rtl/fft_stage.v)）；全流水线 R=1/2/3 蝶形（[`fft_bf.v`](../rtl/fft_bf.v)）；前瞻计数控制（[`fft_ctrl.v`](../rtl/fft_ctrl.v)）；可选自然序乒乓 BRAM 重排（[`fft_reorder.v`](../rtl/fft_reorder.v)） |

### 模块层次

```text
fft_axis_top (AMBA 8-bit 字节对齐 AXI4-Stream + 2 级 Skid + 16 深度 FWFT 弹性 FIFO)
 ├── [P_LOG2 == 0] fft_r22sdf_core
 │    ├── fft_mem     (SDP BRAM 含 DO_REG / 寄存 LUTRAM)
 │    ├── fft_bf      (BF2I / BF2II / 平衡 CSD W8 / 收敛舍入)
 │    └── fft_cmult   (8 拍 3 乘法 DSP48 旋转器 + 静态 fft_tw_rom.vh)
 └── [P_LOG2 >= 1] fft_ssr_core
      ├── fft_ctrl    (前瞻级间计数与方向队列)
      ├── fft_stage   (AAGU + RCS/LCS + SP READ_FIRST 存储 + fft_bf + fft_twiddle)
      │    ├── fft_mem
      │    ├── fft_bf
      │    └── fft_twiddle (共享双口 ROM 池 + 0-DSP W4/W8 + 8 拍 fft_cmult)
      └── fft_reorder (可选自然序乒乓 BRAM 输出重排)
```

---

## 2. AMBA AXI4-Stream 接口与流控

### 2.1 固定 8-bit 字节对齐 `TDATA`

依据 AMBA IHI 0051A 规范，`s_axis_tdata` 与 `m_axis_tdata` 的位宽固定向上取整至 8-bit 字节边界：

- 原始有效位宽：`S_RAW_W = 2 × W_IN × P`，`M_RAW_W = 2 × WO × P`；
- 总线端口位宽：`TDATA_W = ((RAW_W + 7) / 8) × 8`；
- 通道 `l`（`0 <= l < P`）打包位置：`[2*W*l +: W]` 为有符号实部 `Re`，`[2*W*l + W +: W]` 为有符号虚部 `Im`；
- 当 `M_TDATA_W > M_RAW_W` 时，输出高位 `[M_TDATA_W-1 : M_RAW_W]` 固定补零（输入侧忽略高位填充位）。

示例：
- `P=1, W_IN=14`：`S_RAW_W=28 → s_axis_tdata[31:0]`（`[31:28]` 忽略）；非缩放 `WO=22`：`M_RAW_W=44 → m_axis_tdata[47:0]`（`[47:44] = 4'b0`）；
- `P=4, W_IN=14`：`S_RAW_W=112 → s_axis_tdata[111:0]`（14 字节恰好整除，无填充位）。

### 2.2 零组合穿透流控（Skid Buffer + FWFT Elastic FIFO）

为保证 200 MHz（`P=1`）与 150+ MHz（`P=8`）高主频下的布局布线时序收敛，顶层彻底隔离输入、内核与输出三段反压路径：

1. **输入端 2 级 Skid Buffer**：`s_axis_tready` 由寄存信号 `s_ready_q` 直接驱动，与 `s_axis_tvalid` 及下游 `m_axis_tready` **零组合通路**；
2. **输出端 16 深度 FWFT 弹性 FIFO**：当 `m_axis_tready = 0` 时，输出寄存器保持 `m_axis_tvalid`/`m_axis_tdata`/`m_axis_tlast`/`m_axis_tuser` 严格不变，内核数据暂存至 16 深度 FIFO；当 `fifo_cnt_next >= 10` 时寄存拉高 `prog_full_q`，在下一拍同步拉低高扇出使能 `core_ce_q`（带 `max_fanout = 128` 综合属性），预留 6 拍余量防止溢出；
3. **残帧防护外置解耦**：v2 刻意不在 IP 内部堆砌整帧乒乓缓冲（避免无谓增加 BRAM 与整帧延迟）。若系统上游存在"发送半帧后停住等待前帧结果"的死锁风险，请在 IP 输入前外接标准 **AXI4-Stream Data FIFO（Packet Mode）** 即可完全解耦。

### 2.3 方向控制与帧界诊断

- **FFT / IFFT 切换**：每帧第 0 次有效握手拍锁存 `s_axis_tuser`（`0` = FFT，`1` = IFFT），在内核流水中逐帧传递并同步输出至 `m_axis_tuser`，支持零空闲拍交替输入 FFT/IFFT；
- **固定帧长与 `err_tlast`**：内部按每帧固定 `M = N / P` 次握手计数。若某拍握手时 `s_axis_tlast != (accepted_index == M - 1)`，次拍拉高 `err_tlast` 1 个时钟周期作为诊断脉冲，但不破坏后续固定帧节拍。

---

## 3. 定点算术、双缩放与旋转因子

### 3.1 数值定义与双缩放模式

- **正变换（FFT）**：`Y[k] = sum_{n=0}^{N-1} x[n] · exp(-j 2πnk/N)`；
- **逆变换（IFFT）**：通过输入/输出复共轭复用正变换内核：`conj(FFT(conj(x))) = N · IFFT(x)`；
- **非缩放（`SCALING_MODE = 0`）**：每级逐比特保留完整增长位宽，输出位宽 `WO = W_IN + 1 + N_LOG2`，无溢出风险；
- **块缩放 $1/N$（`SCALING_MODE = 1`）**：逐级右移 `R` 位（等效总缩放 $1/N$），输出位宽恒定 `WO = W_IN + 1`；此时 IFFT 输出直接为标准归一化的 `IFFT(x)`。

全链路中间级保留 `W_FRAC`（默认 4）位小数保护位，末级与缩放位宽裁剪处均采用 **奇进偶舍收敛舍入（Convergent Rounding）** 消除直流偏置。

### 3.2 纯 3 乘法 DSP48 与单表对称 1/4 波 ROM

- 凡周期 $2^{NB} \ge 16$ 的非平凡旋转因子均采用 8 拍 3 乘法 DSP48 复数旋转器（[`fft_cmult.v`](../rtl/fft_cmult.v)）：象限预旋转至第一象限后计算 `P1 = (x - y)·C`、`P2 = y·(C - S)`、`P3 = x·(C + S)`，并重构 `Re = P1 + P2`、`Im = P3 - P1`；
- 旋转系数全部来自静态纯 Verilog-2001 头文件 [`rtl/include/fft_tw_rom.vh`](../rtl/include/fft_tw_rom.vh)（由 [`scripts/gen_twiddle_rom.py`](../scripts/gen_twiddle_rom.py) 生成并自检 0-ULP 误差）：仅存储 1 份 512 项 38-bit 小数 `cos` 主表，`sin` 由精确对称关系 `sin(idx) = (idx == 0) ? 0 : cos(512 - idx)` 推导；
- 默认 `TW_W = 18` 精确匹配 Xilinx 7 系列 DSP48E1 的 18-bit B 端口；高动态范围大点数场景（如 `W_IN >= 16` 或 `N >= 1024` 非缩放）可选 `TW_W = 25`；
- $W_4$（象限交换取反，1 拍）与 $W_8$（[`fft_bf.v`](../rtl/fft_bf.v) 中平衡三项加拆分 CSD `fft_csd_w8`，总 5 拍）完全 **0 DSP** 实现。

---

## 4. 空流水线实测延迟表

以下为 `aresetn` 释放后空流水线、满速连续输入（`s_axis_tvalid=1, m_axis_tready=1`）条件下，从第 0 拍输入握手至第 0 拍输出握手的实测时钟周期数（`W_FRAC=4, TW_W=18, BAW=7`，由 Icarus Verilog 与 ModelSim 双重实测一致）：

| 点数 `N` | 并行度 `P` | 每帧拍数 `M` | 内核引擎 | `OUT_REORDER=1`（自然序）延迟 | `OUT_REORDER=0`（原生序）延迟 |
|---:|---:|---:|---|---:|---:|
| 128 | 1 | 128 | R2^2 SDF | **296 拍** | **166 拍** |
| 128 | 2 | 64 | SSR MDC | **322 拍** | **255 拍** |
| 128 | 4 | 32 | SSR MDC | **154 拍** | **121 拍** |
| 128 | 8 | 16 | SSR MDC | **94 拍** | **77 拍** |
| 256 | 1 | 256 | R2^2 SDF | **558 拍** | **300 拍** |
| 256 | 2 | 128 | SSR MDC | **593 拍** | **462 拍** |
| 512 | 4 | 128 | SSR MDC | **500 拍** | **369 拍** |
| 1024 | 1 | 1024 | R2^2 SDF | **2108 拍** | **1082 拍** |
| 2048 | 1 | 2048 | R2^2 SDF | **4164 拍** | **2114 拍** |
| 2048 | 8 | 256 | SSR MDC | **876 拍** | **617 拍** |

> 解析模型：`P >= 2` 的内部核心流水线延迟由 [`rtl/include/fft_plan.vh`](../rtl/include/fft_plan.vh) 中的 `fp_mc_eop_cfg(N_LOG2, P_LOG2, BAW, OUT_REORDER)` 精确描述；AXI4-Stream 封装增加输入 Skid 与输出寄存开销（约 3~4 拍）。

---

## 5. 验证与签核闭环

| 验证层级 | 工具链 | 覆盖内容 | 结果记录 |
|---|---|---|---|
| **零许可开源回归** | Icarus Verilog (`-g2005 -Wall`) + NumPy | 14 组正交配置（84 帧 FFT/IFFT）、`P=1,2,4,8`、`W_IN=8..24`、反压/气泡/间隔压力、字节补零断言、`TLAST` 故障注入、帧中复位恢复 | [`results/oss_sim_summary.txt`](../results/oss_sim_summary.txt)（14/14 PASS） |
| **UVM 1.2 全量矩阵** | ModelSim SE-64 10.5 | 18 组配置（370 帧）、双向 SVA、定点 0-LSB 逐比特参考 + 双精度 SQNR/RMS 硬门限、两阶段 TLAST/复位故障恢复、5 维 + 3 交叉功能覆盖率 | [`results/v2_uvm_summary.txt`](../results/v2_uvm_summary.txt)（18/18 PASS，100% 覆盖） |
| **三方全矩阵对比** | Vivado 2022.2 + MATLAB R2025a + ModelSim | 8 组正交工况（29 变体）同向量 5 帧精度 + 100 MHz OOC 综合资源/延迟对比 | [`results/full_matrix_benchmark.csv`](../results/full_matrix_benchmark.csv) |
| **全布局布线签核** | Vivado 2022.2 Routed P&R | `xc7a35t` 200 MHz (`P=1 N=128`) 与 `xc7a200t` 150 MHz (`P=8 N=2048`)，WNS/WHS 全正且 Methodology 0/0 告警 | [`results/v2_routed_pr_summary.csv`](../results/v2_routed_pr_summary.csv) |
