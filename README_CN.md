# Config_fft_ip

[English](README.md) · [中文](README_CN.md) · [MIT](LICENSE)

## Vivado 2022.2 开发板示例

[打开 fft_demo.xpr](demo/prj/fft_demo.xpr) · [工程与引脚说明](demo/README.md) · [分组实测](demo/measurements/groups.csv) · [逐项结果](demo/measurements/comparison.csv)

完整克隆仓库后，用 Vivado 打开 `demo/prj/fft_demo.xpr`。目标为达芬奇 Pro A7-A 35T（`xc7a35tfgg484-2`），板载时钟 50 MHz。也可从 `demo` 目录执行 `vivado -mode batch -source build.tcl` 重建。运行 `python -B demo/sim/check.py` 可在本仓库根目录检查基础工程的后端逻辑。

8 个回归位流、96 帧、12,288 个复数与 UVM 逐点一致。4 个常规配置满足 4 LSB 和 95 dB，4 个低精度配置未达标。另有 9 个配置仅完成仿真。 [回归命令与依赖](demo/STANDALONE.md)

可综合的无缩放定点 FFT / IFFT，支持 128 至 2048 点和每拍 1、2、4、8 个复数。原生接口 `fft_ssr_top` 与 AXI4-Stream 接口 `fft_ssr_axis_top` 的端口和原参数位置保持不变。RTL 默认配置为 2048 点、8 路、14 位输入、CORDIC、自然序，脚本的快速回归默认 128 点、1 路。

## 选择配置

- `TW_ARCH=0` 用移位与加法实现旋转。常规路径使用 28 位相位。输入超过 14 位且 `ITER>=22` 时，内部相位和增益分别扩到 44 和 40 位，最后 14 级每级执行两步微旋转。外部角度接口和流水级数不变。
- 输入超过 14 位时，八点蝶形的常数使用 40 位小数。DSP 架构的 `TW_W=25` 档自动启用 40 位系数，低于 25 的显式设置继续使用所选位宽。宽数据下的末位结果及资源消耗会改变。详见[精度复测和 35T 校验](demo/rev4/README_CN.md)。
- `TW_ARCH=1` 使用原四乘法路径，`2` 使用三个实数乘法和预加器。两个版本均为 8 级流水，使用相同的收敛舍入。128 点测试中，三乘法减少 10 个 DSP，增加 148 个 FF。
- `FRAME_BUFFER_EN=0` 沿用单拍输入缓存。帧中断流会暂停在途计算。上游可能等前帧结果时，请设为 `1`。双帧缓冲收到完整帧才启动该帧，前面的帧可继续输出。首输入至首输出握手间隔从原生核 `LATENCY + 3` 变为 `LATENCY + N/P + 2`，条件是从空闲开始且输入连续、下游始终就绪。

## 接口与参数

每帧固定 `N/P` 次输入握手。通道 `l` 从位 `2*W*l` 开始，低 W 位为实部，高 W 位为虚部。输入 W 为 `W_IN`，输出 W 为 `W_IN+1+N_LOG2`。首拍 `s_axis_tuser` 为 0 表示 FFT，为 1 表示 IFFT。提前或缺失的 TLAST 仅产生 `frame_error` 诊断脉冲，帧界仍按拍数计算。`rst` 同步高有效。反压时数据、有效位、方向和帧尾一起保持。详见[架构说明](docs/ARCHITECTURE_CN.md)。

| 参数 | 默认值 | 范围和含义 |
|---|---:|---|
| `N_LOG2` | 11 | 7–11，点数的二进制对数 |
| `P_LOG2` | 3 | 0–3，并行度的二进制对数 |
| `W_IN` | 14 | 8–24 位补码 |
| `ITER` | 22 | 8–24 级 CORDIC，宽数据高精度档多执行 14 步 |
| `W_FRAC` | 5 | 0–8 位小数保护位 |
| `CORD_G` | 4 | CORDIC 内部保护位 |
| `TW_ARCH` | 0 | 0 / 1 / 2，见上文 |
| `TW_W` | 25 | 8–25，宽数据的最高档使用 40 位内部系数 |
| `BAW` | 7 | 存储器深度达到 2^BAW 时选块 RAM |
| `OUT_REORDER` | 1 | 0 原序，1 自然序 |
| `FRAME_BUFFER_EN` | 0 | 仅 AXIS，0 单拍，1 双帧 |

## 验证与综合实测

[35T 实板逐点回读](demo/rev4/BOARD_CN.md)覆盖 128 点单路的 8 个镜像、96 帧。12,288 个复数频点全部匹配 UVM，其中 4 个镜像同时达到原精度门限，4 个低精度镜像未达标。板端每帧独立复位。2048 点、8 路的[单音对照](demo/rev4/README_CN.md)来自仿真。该配置的 24 位 CORDIC 在 200T 独立综合中使用 127,719 个 LUT，占 94.89%，未验证 200T 布线。

- [原 UVM 20 组复测](demo/rev4/evidence/legacy/summary.json)共 255 帧通过，含 36 位满幅直流结果 `−17179869184`。默认配置 14 帧最低有限 SQNR 为 111.12 dB，峰值 1.618 LSB。
- [新增精度对照](demo/rev4/evidence/comparison.csv)中 13 组、156 帧满足原 4 LSB 和 95 dB 门限。2048 点、8 路、24 位满幅单音的 FFT 和 IFFT 合计 12 帧，CORDIC 峰值从 1657.448 降至 1.857 LSB，两种 DSP 架构从 844.303 降至 1.763 LSB。另 4 组低精度设置没有达到原门限，按各自量化结果单列，未计入达标组。
- [原生核扫描](results/sweep_summary.txt)覆盖 63 组混合 FFT/IFFT。[AXIS 定向测试](results/axis_buffer.txt)覆盖 10 组长断流、复位、反压和帧尾异常。功能覆盖以监视器观察到的握手为准。
- [乘法等价检查](results/dsp_equiv.txt)在 21 组配置中检查 180,589 个输出，检出 4 个变异。[Yosys 时序归纳](results/formal_summary.txt)覆盖两种输入模式的控制逻辑。算术核响应在证明中抽象为任意值。
- [新版默认配置独立综合](demo/measurements/ooc14_util.txt)使用 `xc7a200tsbg484-1`，62,077 LUT、50,710 FF、20 BRAM、0 DSP。较[原记录](results/default_ooc.csv)多 1,006 LUT 和 2 FF。[100 MHz 估计时序](demo/measurements/ooc14_timing.txt)的 WNS 为 +3.234 ns，WHS 为 +0.253 ns。该结果不含板级 I/O 时序。

### 128 点对照

Vivado 2022.2，`xc7a35tcpg236-1`，100 MHz。所有实现使用相同的 5 帧 14 位复数输入、每拍 1 个样本、无缩放正向 FFT 和自然序输出。参考为量化输入的双精度 NumPy FFT。MATLAB R2025a HDL Coder 输出为 21 位，其余为 22 位。综合为独立模块估算，板级布线与 I/O 时序另验。

| 实现 | LUT | FF | RAMB18 等效 | DSP | WNS / WHS (ns) | 估算 MHz | 延迟（拍） |
|---|---:|---:|---:|---:|---:|---:|---:|
| SSR-CORDIC (Ours) | 13440 | 11699 | 4 | 0 | 3.861 / 0.258 | 162.9 | 850 |
| SSR-DSP (Ours) | 4687 | 4106 | 6 | 44 | 4.23 / 0.253 | 173.3 | 646 |
| SSR-DSP3 (Ours) | 4666 | 4254 | 6 | 34 | 4.229 / 0.253 | 173.3 | 646 |
| Xilinx XFFT v9.1 | 1914 | 3395 | 2 | 16 | 6.436 / 0.204 | 280.6 | 363 |
| MATLAB HDL Coder | 2286 | 4225 | 2 | 12 | 5.582 / 0.166 | 226.3 | 306 |
| SSR-DSP3 buffered | 4679 | 4229 | 7 | 34 | 4.262 / 0.213 | 174.3 | 773 |

[综合数据](results/hardware_metrics.csv) · [精度数据](results/accuracy_metrics.csv)。双帧版本的输出逐点等于未缓冲的三乘法版本。

| 实现 | 单音 dB | 多音 dB | 扫频 dB | 噪声 dB | 噪声 RMS / 峰值 LSB |
|---|---:|---:|---:|---:|---:|
| SSR-CORDIC (Ours) | 112.46 | 101.00 | 104.54 | 105.19 | 0.412 / 0.781 |
| SSR-DSP (Ours) | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| SSR-DSP3 (Ours) | 112.36 | 101.29 | 104.89 | 105.11 | 0.416 / 0.761 |
| Xilinx XFFT v9.1 | 94.57 | 86.46 | 88.56 | 90.59 | 2.213 / 6.807 |
| MATLAB HDL Coder | 77.62 | 77.11 | 76.83 | 77.02 | 10.558 / 29.326 |

![Artix-7](docs/images/hardware_comparison.png)

![SQNR](docs/images/accuracy_comparison.png)

## 复现

从仓库根目录运行。编译所有 `rtl/*.v` 并加入 `rtl/include`。仿真使用 ModelSim SE-64 10.5、UVM 1.2、64 位 GCC 和 Icarus。Python 3.10 需要 numpy、matplotlib 和 yosys 或 yowasp-yosys。完整对照还需 Vivado 2022.2、MATLAB R2025a、Simulink、DSP HDL Toolbox、Fixed-Point Designer 和 HDL Coder。

```powershell
./scripts/run_uvm.ps1 -NLog2 11 -PLog2 3 -TwArch 0
./scripts/run_uvm.ps1 -NLog2 7 -PLog2 0 -TwArch 2 -OutReorder 0 -FrameBufferEn 1
./scripts/run_sweep.ps1 -Simulator modelsim
python scripts/run_axis_buffer.py
python scripts/run_dsp_equiv.py
python scripts/run_formal.py
./scripts/run_benchmark.ps1
vivado -mode batch -source bench/vivado/synth_default.tcl
python bench/compare.py --default-only
```
