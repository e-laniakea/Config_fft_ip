# Config_fft_ip (v2) · 接口时序图

[项目首页](../README_CN.md) · [English](TIMING_DIAGRAMS.md) · [架构说明](ARCHITECTURE_CN.md) · [开源仿真记录](../results/oss_sim_summary.txt)

本文档展示 `fft_axis_top`（v2）在真实 Icarus Verilog 仿真下记录的 AXI4-Stream 接口时序。`aclk` 上升沿触发，同步低有效复位 `aresetn`。`s_axis_tuser` 在每帧第 0 次有效握手拍锁存（`0` = FFT，`1` = IFFT），`A`/`B` 表示输入帧拍号，`Y`/`Z` 表示对应输出帧拍号。`core_ce_q`、`core_sop`、`b0_v`、`fifo_cnt`、`prog_full_q` 为内部观察节点。

**读图说明**：逐拍图（FFT-01、FFT-04、FFT-08）中的拍号 `Cn` 表示第 `n` 个 `aclk` 上升沿采样前的值，`Cn` 沿上的动作在 `Cn+1` 可见；带 `//` 断线的示意图（FFT-02、FFT-03、FFT-05、FFT-06）省略了稳定传输的中间周期。可使用 `python scripts/render_timing.py` 离线重新渲染全部 SVG。

## 图表索引

- [FFT-01 · 同步低有效复位与首次握手](#fft-01)
- [FFT-02 · 单路 P=1 Radix-2² SDF 帧传输与延迟](#fft-02)
- [FFT-03 · 多路 P=4 SSR MDC 帧传输与延迟](#fft-03)
- [FFT-04 · 帧内输入气泡与 Skid Buffer 排空](#fft-04)
- [FFT-05 · 输出反压与 16 深度 FWFT 弹性 FIFO 隔离](#fft-05)
- [FFT-06 · 背靠背交替 FFT 与 IFFT 帧](#fft-06)
- [FFT-07 · AMBA 8-bit 字节对齐多通道打包格式](#fft-07)
- [FFT-08 · 早到与缺失 TLAST 帧界诊断](#fft-08)

---

## FFT-01

**同步低有效复位与首次握手** · 逐拍仿真 · [WaveJSON](timing/src/fft-01.json) · [SVG](timing/svg/fft-01.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-01 · 同步低有效复位与首次握手](timing/svg/fft-01.svg)

`aresetn = 0` 时 `s_axis_tready` 与 `m_axis_tvalid` 均清零。`C2` 释放复位后，寄存信号 `s_axis_tready` 于 `C3` 拉高并接收首拍 `A0`；`C4` 接收 `A1` 同时内部发起 `core_sop` 启动 SSR 帧；`C5` 期间 2 级 Skid Buffer 将 `A0` 送入内核并将 `A1` 移至 `b0`，`s_axis_tready` 短暂拉低 1 拍（`A2` 保持），自 `C6` 起全速连续接收无停顿。

## FFT-02

**单路 P=1 Radix-2² SDF 帧传输与延迟** · 关键事件 · [WaveJSON](timing/src/fft-02.json) · [SVG](timing/svg/fft-02.svg)

`N=128 · P=1 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-02 · 单路 P=1 帧传输与延迟](timing/svg/fft-02.svg)

`C3` 接收 `A0`，连续 128 拍后于 `C130` 随 `s_axis_tlast=1` 结束输入；`C299` 输出首拍 `Y0`（空流水线端到端延迟精确 **296 拍**），`C426` 随 `m_axis_tlast=1` 输出末拍 `Y127`。

## FFT-03

**多路 P=4 SSR MDC 帧传输与延迟** · 关键事件 · [WaveJSON](timing/src/fft-03.json) · [SVG](timing/svg/fft-03.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-03 · 多路 P=4 帧传输与延迟](timing/svg/fft-03.svg)

每帧仅需 `M = 128 / 4 = 32` 拍。`C3` 接收 `A0`，`C35` 接收 `A31`（`s_axis_tlast=1`）；`C157` 输出首拍 `Y0`（空流水线延迟精确 **154 拍**），`C188` 输出末拍 `Y31`。

## FFT-04

**帧内输入气泡与 Skid Buffer 排空** · 逐拍仿真 · [WaveJSON](timing/src/fft-04.json) · [SVG](timing/svg/fft-04.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-04 · 帧内输入气泡与 Skid Buffer 排空](timing/svg/fft-04.svg)

`C6` 上游拉低 `s_axis_tvalid` 插入气泡，此时 Skid Buffer `b0` 仍将暂存的 `A1` 送入内核；`C7–C9` 期间 `b0_v = 0` 且 `core_ce_q = 0`，内核冻结状态等待；`C9` 上游恢复 `s_axis_tvalid = 1` 接收 `A2`，次拍 `C10` 同步恢复 `core_ce_q = 1`，全过程零数据丢失。

## FFT-05

**输出反压与 16 深度 FWFT 弹性 FIFO 隔离** · 关键事件 · [WaveJSON](timing/src/fft-05.json) · [SVG](timing/svg/fft-05.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-05 · 输出反压与 16 深度弹性 FIFO 隔离](timing/svg/fft-05.svg)

下游拉低 `m_axis_tready` 时，输出端严格保持 `m_axis_tvalid = 1` 与 `Y1` 数据不变；内部弹性 FIFO 计数从 `0` 增至 `10` 时寄存拉高 `prog_full_q`，次拍同步拉低 `core_ce_q`（计数停在 `11/16`，留 5 槽余量），实现 `m_axis_tready` 与内核/输入端之间的 **零组合穿透**。当 `m_axis_tready` 恢复后立即排出 `Y1, Y2, ...`，待计数回落至 `9` 时自动解除停顿。

## FFT-06

**背靠背交替 FFT 与 IFFT 帧** · 关键事件 · [WaveJSON](timing/src/fft-06.json) · [SVG](timing/svg/fft-06.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-06 · 背靠背交替 FFT 与 IFFT 帧](timing/svg/fft-06.svg)

Frame A（`A0..A31`，首拍 `s_axis_tuser = 0` 选 FFT）与 Frame B（`B0..B31`，首拍 `s_axis_tuser = 1` 选 IFFT）紧邻输入无空闲拍；输出端 `Y31` 结束后次拍即连续输出 `Z0..Z31`，且 `m_axis_tuser` 精确同步由 `0` 切换为 `1`。

## FFT-07

**AMBA 8-bit 字节对齐多通道打包格式** · 位域图 · [WaveJSON](timing/src/fft-07.json) · [SVG](timing/svg/fft-07.svg)

![FFT-07 · AMBA 8-bit 字节对齐多通道打包格式](timing/svg/fft-07.svg)

通道 `l`（`0 <= l < P`）固定按 `[2*W*l +: 2*W] = {Im, Re}` 打包；总位宽向上取整到 8 的倍数。例如：
- `P=4, W_IN=14`：`S_RAW_W = 112`（14 字节恰好整除，如上图）；
- `P=1, W_IN=14`：`S_RAW_W = 28 → s_axis_tdata[31:0]`（高位 `[31:28]` 输入忽略）；非缩放 `WO=22` 时 `M_RAW_W = 44 → m_axis_tdata[47:0]`，高位 `[47:44]` 固定补 `4'b0000`。

## FFT-08

**早到与缺失 TLAST 帧界诊断** · 逐拍仿真 · [WaveJSON](timing/src/fft-08.json) · [SVG](timing/svg/fft-08.svg)

`N=128 · P=4 · W_IN=14 · TW_W=18 · OUT_REORDER=1 · SCALING_MODE=0`

![FFT-08 · 早到与缺失 TLAST 帧界诊断](timing/svg/fft-08.svg)

第 3 拍 `A3` 上误置早到 `s_axis_tlast = 1`，次拍拉高 `err_tlast` 1 拍；第 31 拍 `A31` 上缺失 `s_axis_tlast = 0`，次拍再次拉高 `err_tlast` 1 拍。内核仍严格按固定 32 拍切分帧边界，输出 `m_axis_tlast` 不受干扰。
