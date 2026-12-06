# Config_fft_ip 架构评审与设计说明

[English](ARCHITECTURE.md) | [中文架构说明](ARCHITECTURE_CN.md)

## 1. 核心数据通路架构

`Config_fft_ip` 是一个支持参数化配置的 **DIF（按频率抽取）混合基多 Bank 超采样率（SSR）连续流 FFT/IFFT IP**：

- **变换点数**：$N = 2^{\text{N\_LOG2}}$，支持 $\text{N\_LOG2} \in [7, 11]$（$128 \dots 2048$ 点）
- **并行度**：每时钟 $P = 2^{\text{P\_LOG2}}$ 复数采样，支持 $\text{P\_LOG2} \in [0, 3]$（$1, 2, 4, 8$ 路并行）
- **定点精度**：全非缩放（Unscaled）无溢出数据通路（`W_IN` 位有符号输入 $\to$ `W_IN + 1 + N_LOG2` 位有符号输出），中间级保留 `W_FRAC` 位小数保护位，`fft_ssr_bs8` 内部采用 24 位 CSD 移位相加实现 $1/\sqrt{2}$，末级通过 `fft_ssr_round` 进行收敛舍入（Convergent Rounding / 奇进偶舍）。
- **旋转因子架构**：
  - `TW_ARCH = 0`：`ITER` 级流水线 CORDIC（`fft_ssr_cordic`），采用 24 位 CSD 增益补偿与象限/零残差精确旁路（**0 DSP、0 ROM**）。
  - `TW_ARCH = 1`：四分之一周期查找表 + DSP48 复数乘法器（`fft_ssr_cmult`），支持象限预旋转与收敛舍入。

### 编译期统一调度规划（`rtl/include/fft_ssr_plan.vh`）
所有核心模块均包含 `fft_ssr_plan.vh`，直接由 `(NL, PL)` 导出一致的混合基分解、Bank 地址映射与流水线节拍：
- 首级（Stage 0）与末级（Stage $S-1$）固定采用基 $2^{\text{PL}}$，中间级优先采用基 $2^{\text{PL}}$，余数 $(\text{NL} - 2\cdot\text{PL}) \bmod \text{PL}$ 置于 Stage 1（例如 $N=2048, P=8 \to$ 基序列 `8, 4, 8, 8`）。
- 每级 `fft_ssr_stage` 通过 `fft_ssr_aagu` + `fft_ssr_cshift` + $P$ 个 `fft_ssr_mem` 实现**原地地址交替（In-place Alternation）**：同一拍对当前块的读操作与下一块的写操作共用相同的行地址并命中不同的 Bank，依托 `READ_FIRST` 语义实现无冲突单存储体连续流读写。
- 主控逻辑 `fft_ssr_mcl` 基于 $M = N/P$ 拍窗口历史寄存器（深度 $H = \lfloor \text{MC\_EOP}/M \rfloor + 2$）跟踪在途帧，而非与总延迟等长的海量移位寄存器，显著节省了高延迟配置下的触发器开销。

---

## 2. 本次架构评审发现的问题与修改内容

针对初版 RTL 的架构及工程集成评审，共识别并修复了以下 6 项关键问题：

1. **缺少标准 AXI4-Stream 接口与反压支持（新增 `rtl/fft_ssr_axis_top.v`）**
   - *原问题*：`fft_ssr_top` 仅提供裸 `sop` 脉冲接口，不支持 `tready` 反压、帧内气泡（`tvalid` 拉低）及 `tuser` 帧标签。
   - *修改*：新增标准 `fft_ssr_axis_top` 封装，提供完整 `s_axis_*` / `m_axis_*` 握手信号（`tdata`、`tvalid`、`tready`、`tlast`、`tuser`），通过 1-beat 输入缓存 + 1-beat 输出保持寄存器 + `ce` 停顿传播，实现了无组合环路的 `tready` 控制，全面支持上游任意间隙/气泡与下游任意反压。

2. **重叠帧下 `fft_ifft` 实时切换导致数据损坏（`rtl/fft_ssr_mcl.v`, `rtl/fft_ssr_core.v`）**
   - *原问题*：`fft_ifft` 直接连到输入和输出共轭 MUX，导致用户必须在整个流水线排空前保持方向不变，无法背靠背混跑 FFT 与 IFFT。
   - *修改*：在 `fft_ssr_mcl` 中与占用历史同步增加 `dir_now`/`dir_hist` 窗口方向历史，于 `sop` 采样 `fft_ifft` 并分别对齐驱动 `CONJ_IN`（`fft_ifft_in`）和 `CONJ_OUT`（`fft_ifft_out`），实现零气泡背靠背混合 FFT/IFFT 流水线。

3. **`pipe_empty` 状态下 `sop` 静默丢帧 Bug（`rtl/fft_ssr_mcl.v`）**
   - *原问题*：当控制器的 `busy=1` 且 `pipe_empty=1` 但尚未到 `window_last` 时，外部拉高 `sop` 会被直接忽略。
   - *修改*：增加显式的 `else if (pipe_empty)` 分支，立即响应 `sop`、复位相位 `ph`、重载各级计数器 `INIT_CNT` 并更新 `occ_now`/`dir_now`。

4. **端口语义歧义与状态不可见（`rtl/fft_ssr_top.v`）**
   - *原问题*：`eop` 实际指示**首拍**输出而非尾拍，且外部无法获知 `sop_ready`、`busy`、`ce` 和 `fft_ifft_out`。
   - *修改*：将 `eop` 更名为语义清晰的 `first_out`（与 `last_out` 配对），并向上导出 `ce`、`sop_ready`、`busy` 与 `fft_ifft_out`。

5. **强制输出重排缓存带来的面积与延迟开销（新增 `OUT_REORDER` 参数）**
   - *原问题*：双端口乒乓自然序重排缓存（`fft_ssr_out_reorder`）始终强制实例化。
   - *修改*：新增 `OUT_REORDER` 参数（默认 `1` 输出自然序；设为 `0` 时旁路重排），适合频域滤波/卷积等可直接使用自然比特映射输出的场景，节省输出 BRAM 与 $M + \text{RD\_LAT} + 1$ 周期延迟。

6. **综合模板规范化、乘法器舍入优化与静态参数检查**
   - 将 `fft_ssr_mem.v` 的 `G_BRAM` 读写合并为单个 `always @(posedge clk)` `READ_FIRST` 标准综合模板，确保 Vivado 稳定推断 `RAMB18E1`。
   - 将 `fft_ssr_cmult.v` 由有偏的四舍五入（round-half-up）升级为无直流偏置的**收敛舍入（round-half-to-even）**。
   - 在 `fft_ssr_core.v` 中加入综合期参数合法性检查（`$fatal`）并将调度对齐检查升级为 `$error`，同步清理 `fft_ssr_stage.v`、`fft_ssr_aagu.v` 和 `fft_ssr_out_reorder.v` 的位宽匹配问题。

---

## 3. 架构定位与资源权衡分析（单路 `P = 1` vs 多路 `P >= 2`）

- **为何单路（`P = 1`）综合资源高于 Xilinx XFFT / MATLAB HDL Coder**：
  当前 `fft_ssr_top` 在 `P_LOG2 = 0` 时采用 `1 -> 2` 输入变速箱 + `2 -> 1` 输出变速箱复用 **2-lane 内核（`PL = 1`）** 以 50% 时钟使能运行。该方案的优势是全并行度共用同一套验证完备的 SSR 内核，且凭借 5 位小数保护位与 22 级 CORDIC / 25 位 ROM 实现了 **105.16 dB 噪声 SQNR**（高出 XFFT 约 14.6 dB、高出 HDL Coder 约 28.1 dB）；代价是单路模式下仍然占用 2-lane 的蝶形与旋转器硬件，因而逻辑资源明显高于专用的单路 Radix-$2^2$ SDF 架构。
- **核心优势区间**：
  本 IP 的真正主场在于 **多路并行高吞吐流水线（$P = 2, 4, 8$ 采样/拍）** 以及 **零 DSP（`TW_ARCH = 0`）或超高精度（$>105\text{ dB}$ SQNR）** 场景——单核即可提供高达 $8\times f_{\text{clk}}$ 的复数吞吐率，这是常规单路 SDF IP 难以替代的。
