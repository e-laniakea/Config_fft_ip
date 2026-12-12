# FFT / IFFT · DaVinci Pro A7-A 35T

[Open fft_demo.xpr](prj/fft_demo.xpr) · [中文说明](#中文说明) · [English](#english) · [Tcl](build.tcl)

## 中文说明

基础工程采用 128 点、单路、14 位 CORDIC。通过串口写入复数采样，启动 FFT 或 IFFT，再读回每个频点。基础工程与下方精度回归分别生成位流。

1. 完整克隆本仓库，在 Vivado 2022.2 打开 `demo/prj/fft_demo.xpr`。器件为 `xc7a35tfgg484-2`，顶层为 `fft_demo`。
2. 选择 **Generate Bitstream**，生成 `demo/prj/fft_demo.runs/impl_1/fft_demo.bit`。用 Hardware Manager 连接 JTAG，选择 **Program Device** 下载到易失配置存储器。
3. 用板载 CH340 打开 115200、8N1，关闭流控。十六进制发送下表请求，检查返回的标识。确认板卡型号和引脚与 [board.xdc](common/board.xdc) 一致。

[基础工程本次布局布线结果](measurements/base_timing.csv) · Vivado 2022.2 · WNS +6.138 ns · WHS +0.034 ns

## English

The base design uses a 128-point, single-lane 14-bit CORDIC. Write complex samples, start an FFT or IFFT, then read each output bin. Precision regression uses separate images.

1. Clone the entire repository and open `demo/prj/fft_demo.xpr` in Vivado 2022.2. Target `xc7a35tfgg484-2` with top `fft_demo`.
2. Select **Generate Bitstream**. In Hardware Manager, use **Program Device** to load `demo/prj/fft_demo.runs/impl_1/fft_demo.bit` over JTAG into volatile SRAM.
3. Check the board against [board.xdc](common/board.xdc). Open the onboard CH340 at 115200 baud, 8N1, no flow control. Send the hexadecimal request below and compare the ID.

| 读取 / Read | 请求 / Request (hex) | 预期响应 / Expected reply (hex) | ID |
|---|---|---|---|
| `0xFF00` | `A5 52 00 FF 00 00 00 00 98` | `5A 00 31 54 46 46 35` | `0x46465431` |

### 从源码重建 / Rebuild from source

在 Vivado 命令行从仓库根目录执行。第一条 Vivado 命令在 `demo/vivado/` 创建工程，第二条完成综合、实现和时序检查，输出 `demo/fft_demo.bit` 及 `demo/reports/`。如需验证随仓库提供的 XPR，给第二条加 `-tclargs prj`。

From the repository root in a Vivado shell, the first Vivado command prepares `demo/vivado/`. The second builds `demo/fft_demo.bit` and writes timing and implementation reports to `demo/reports/`. Append `-tclargs prj` to build the included XPR instead.

```powershell
cd demo
vivado -mode batch -source build.tcl -tclargs create
vivado -mode batch -source build.tcl
```

### 在电脑上仿真 / Simulate locally

从仓库根目录运行，需 Python 3.10+ 和 Icarus Verilog，FFT 还需 NumPy。Run from the repository root with Python 3.10+ and Icarus Verilog on PATH. FFT also requires NumPy.

```powershell
python -B demo/sim/check.py
```

### 板级回归 / Board regression

8 个回归位流、96 帧、12,288 个复数与 UVM 逐点一致。4 个常规配置满足 4 LSB 和 95 dB，4 个低精度配置未达标。另有 9 个配置仅完成仿真。 [验证说明](rev4/README_CN.md) · [实板逐点记录](rev4/BOARD_CN.md) · [仅仿真配置](measurements/simulation_only.csv)

Eight images matched UVM across 96 frames and 12,288 complex bins. Four profiles met both 4 LSB and 95 dB. Four reduced-precision profiles missed the combined limit. Nine other configurations have simulation results only. [Verification notes](rev4/README.md) · [Bin comparison](rev4/BOARD.md) · [Simulation only](measurements/simulation_only.csv)

[分组 / Groups](measurements/groups.csv) · [逐项 / Details](measurements/comparison.csv) · [镜像 SHA-256 与时序 / Timing and hashes](measurements/images.csv)

[独立运行器 / Standalone runner](STANDALONE.md) 使用回归专用位流，和基础工程分开构建。保存原始串口日志和位流的目录由本地运行生成。The regression images have their own top modules. Run the following from the repository root to regenerate one reference and image without touching the board. Use the local runner instructions for explicit JTAG programming and packet replay.

```powershell
python -B demo/standalone.py w24 --build
python -B demo/standalone.py w24 --check
```
