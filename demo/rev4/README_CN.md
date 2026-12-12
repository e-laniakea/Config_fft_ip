# 宽位 FFT 精度与实板对照

仓库提供[实测明细](../measurements/comparison.csv)和[位流摘要](../measurements/images.csv)。本地编译和下载后可用[独立脚本](../STANDALONE.md)复核本机采集的串口记录。

[English](README.md) · [数值对照](evidence/comparison.csv) · [原测试复跑](evidence/legacy/summary.json) · [新测试记录](evidence/revised/summary.json)

在[实板逐点回读](BOARD_CN.md)中查看 COM8 实测结果、协议校验、位流记录及严格门限判定。重新生成相应位流并采集本地串口记录后，使用 `python -B demo/rev4/board_results.py` 离线核对。

## 测试结果

![七组 24 位正逆变换精度对照](evidence/precision_cn.png)

ModelSim SE-64 10.5、UVM 1.2。每组单音含 12 帧。频点依次为 7、13、127、85、1、39，先做六次 FFT，再对相同输入做六次无缩放 IFFT。将复指数乘以 `2^(W_IN-1)-1`，实部和虚部分别按最近整数取整。UVM 对监视器接受的实际输入计算双精度 DFT。Python 对输出原始文件另算 NumPy FFT，误差采用每个复数频点的欧氏距离，SQNR 取整帧的信号功率与误差功率之比。表中取 12 帧最大误差、最小 SQNR。

| 变换点数 / 并行度 / 位宽 | 架构 | 旧峰值 LSB | 新峰值 LSB | 新最低 SQNR dB |
|---|---|---:|---:|---:|
| 2048 / 8 / 24 | CORDIC | 1657.448 | 1.857 | 182.34 |
| 2048 / 8 / 24 | DSP 四乘、三乘各一组 | 844.303 | 1.763 | 182.40 |
| 2048 / 8 / 14 | CORDIC | 1.934 | 1.934 | 121.65 |
| 2048 / 8 / 14 | DSP 四乘、三乘各一组 | 1.656 | 1.656 | 122.06 |
| 128 / 1 / 24 | CORDIC | 259.676 | 0.691 | 174.85 |
| 128 / 1 / 24 | DSP 四乘、三乘各一组 | 51.624 | 0.755 | 174.60 |
| 128 / 1 / 14 | DSP 三乘 | 0.764 | 0.764 | 114.64 |

新增 13 组、156 帧按原 4 LSB、95 dB 两项门限达标。含 15 位切换边界、24 位 CORDIC 的 `ITER=24, W_FRAC=8`。其中 7 组 24 位旧 RTL 均能复现超限，详见[负例](evidence/baseline/summary.json)。同一批 8 位、14 位输入对应的新旧输出文件逐字节一致。另有 4 组低精度表征共 48 帧，下表单列。上述实测值仅适用于这些信号及设置。

## 设计取舍

满幅相干单音的主频点可到约 `N × 2^(W_IN-1)`，2048 点、24 位对应约 `2^34`。原 DSP 仅有 23 位小数，单次系数舍入误差乘上这种量级后就可能超过数百个输出 LSB。满幅直流走过的平凡旋转无法代表此场景。为控制绝对误差，在最高精度设置下为相干增长额外留出四个系数小数位，另用同样输入验证多级误差累积。

- 输入不超过 14 位时保留原系数和原微旋转路径。位宽超过 14 位时，八点蝶形的 `1/sqrt(2)` 改为 40 位小数的移位加法。
- 对宽数据，`TW_W=25` 选择带 38 位小数的 40 位 DSP 系数。先取整，再将值拆成高位和低 16 位，避免 `$rtoi` 的 32 位上限。显式设置 `TW_W<25` 继续采用该系数位宽。
- 对宽数据，`ITER>=22` 使用 44 位内部相位、40 位小数的增益常数，末 14 级各执行两步移位加法。端口、顶层参数顺序、流水级数、拍使能与变换缩放均保持不变。更宽的乘法和组合路径会增加资源与时序压力，应用工程要重新综合。15 位及以上结果的低位可能改变。

## 低精度设置

以下 128 点、单路配置的原标准测试**均未达标**。独立的 `fft_resolution_test` 只在四个明确的低精度档运行。原 `fft_benchmark_test` 和 `fft_full_regression_test` 保留 4 LSB、95 dB。对照[严格负例](evidence/strict_edges/summary.json)逐组复跑相同向量。两种测试的输出文件必须完全一致，且必须与独立的 [Python 整数模型](integer_model.py) 的每个复数一致。该模型按基 2 频率抽取运算，独立计算系数、旋转、移位与舍入。新旧两个版本的 11 组 128 点仿真各校验 16,896 个复数。

| 其余设置取默认 | 实测峰值 LSB | 最低 SQNR dB | 原标准失败原因 |
|---|---:|---:|---|
| CORDIC，输入 8 位 | 0.949 | 77.34 | SQNR |
| CORDIC，14 位，ITER=8 | 7268.445 | 41.31 | 峰值、SQNR |
| DSP 四乘，14 位，TW_W=8 | 11323.431 | 33.06 | 峰值、SQNR |
| CORDIC，14 位，W_FRAC=0 | 15.071 | 89.50 | 峰值、SQNR |

表征的辅助误差预算只针对本组满幅单音。令 `A=2^(W_IN-1)-1`。8 位按输出 RMS 误差 1 LSB，用 `20 log10(A sqrt(128))` 估算 SQNR 参考下限，峰值仍限 4 LSB。取消小数保护位时，六级传播权重之和为 `64+32+16+8+4+2=126`，用 126 LSB 和 `sqrt(126)` LSB 分别作保守峰值和均方根预算。8 级 CORDIC 的单级旋转残差取 `1/128+0.000011`，含有限迭代增益项。8 位系数的误差取 `sqrt(0.5)/64`。这两档按五个非平凡旋转级的累积比例 `(1+e)^5−1` 估算总误差，外加 5 LSB 舍入余量。辅助预算不能替代整数逐点核对，也不能外推到任意波形。

## 复测范围

| 检查 | 结果 |
|---|---|
| [原 UVM](evidence/legacy/summary.json) | 20 组、255 帧通过，含原序重排、反压、中途复位、满幅直流 |
| [原生接口](evidence/native/summary.txt) | 63 组混合方向和延迟通过，另有两组 TLAST 诊断 |
| [AXIS](evidence/axis_buffer.txt) | 10 组通过，含两种输入缓存、长断流、错误帧尾 |
| [原 DSP 等价性](evidence/dsp_legacy.txt) | 21 组，180,589 个输出，检出 4 个变异 |
| [40 位系数](evidence/dsp_wide.txt) | 10 种 ROM 周期，42,069 个输出，三乘及四乘均与整数参考一致 |

## 2048 点、8 路 CORDIC 独立综合

Vivado 2022.2，`xc7a200tsbg484-1`，100 MHz，顶层 `fft_ssr_axis_top`。仅对时钟施加约束，没有板级 I/O 延迟预算。两者内部未约束端点均为 0。24 位版本使用了 94.89% 的 LUT，尚未验证 200T 实际布局布线。

| 位宽 | LUT | FF | BRAM | DSP | 估计 WNS / WHS (ns) |
|---|---:|---:|---:|---:|---:|
| [14](../measurements/ooc14_util.txt) | 62,077 | 50,710 | 20 | 0 | [+3.234 / +0.253](../measurements/ooc14_timing.txt) |
| [24](../measurements/ooc24_util.txt) | 127,719 | 72,596 | 28 | 0 | [+2.766 / +0.253](../measurements/ooc24_timing.txt) |

## XC7A35T 校验镜像

| 位宽 | 布线后 LUT | FF | BRAM | DSP | WNS / WHS (ns) |
|---|---:|---:|---:|---:|---:|
| [24](../measurements/images.csv) | 6,229 | 6,938 | 4.5 | 72 | +6.830 / +0.051 |
| [14](../measurements/images.csv) | 4,568 | 4,561 | 3.5 | 34 | +4.696 / +0.043 |

数值包含主机桥、送样和回读逻辑。两份镜像都通过最终时序并完成全部布线。24 位报告有 36 个 DSP 流水寄存器提示。14 位报告有 12 个预加器符号位提示，四分之一波表的非负系数之和最大为 `sqrt(2) × 2^23 + 1`，小于 25 位有符号上限。板级复位和异步 UART 输入采用原 XDC 的假路径约束。其他配置见[扩展资源与实现记录](../measurements/resources.csv)，含无法布线的配置。

Vivado 2022.2，`xc7a35tfgg484-2`，50 MHz。每个镜像使用 128 点、单路、DSP 三乘、自然序输出。寄存器 4 报告输入位宽，镜像 ID 均为 `0x46465438`。主机向地址 0 写入频点和方向，位 8 置 1 表示 IFFT。FPGA 用 128 项单位圆表连续送入量化样本，接受完整帧后独立保存每个频点。主机读取 `0x1000+8k` 的实部和 `0x1004+8k` 的虚部，按 32 位有符号数解释。每次命令都重新同步复位，检查 128 次输入、128 次输出、646 拍首输出延迟、790 拍总观察窗口、帧尾和方向，另检查输出连续性及末尾 16 拍没有多余数据。复位进入测量逻辑前经过两拍同步。

[24 位](evidence/probe24/result.json)和[14 位](evidence/probe14/result.json)寄存器级仿真分别有 1,536 个频点与 UVM 完全一致。两次将首个输出最低位翻转的变异均被主机发现。此处记录来自 RTL 仿真。实际板卡应另存串口回包和 `host.run(io)` 的结果。板级对照只涵盖上述两种配置，2048 点、8 路的结论来自仿真与独立综合。板上每帧重启，UVM 单音按连续帧发送，帧数据和方向相同。

### 额外九组配置

[额外寄存器对照](extra/evidence)使用相同的 12 帧和独立 ROM 取整结果。9 组共 13,824 个仿真频点全部与 UVM 一致，每组都检出单比特变异。实际镜像是否可用请逐组查看[构建表](../measurements/resources.csv)。`built` 表示成功写出 bit，`failed` 保留 Vivado 的失败原因。这两个状态都不代表已下载实测。

扩展镜像 ID 为 `0x46465439`。地址 28 标识[具体参数](extra/variants.json)。`extra/host.py` 的 `run(io,key)` 核对参数、所有输出和延迟，`pass` 表示协议、逐点数据和预期的精度判定均与仿真一致，`strict` 单独表示 4 LSB 与 95 dB 是否均达标。低精度四组预期 `strict=false`，不得作为原门限达标组。三乘、四乘和 CORDIC 的芯片资源不能互相折算。24 位 CORDIC 在 35T 上仅逻辑部分就需要 27,339 个 LUT，超过 20,800 个可用 LUT。15 位 CORDIC 的纯逻辑需求同样超过容量。各自的 `failed.json` 保留原始 DRC 文本。

## 复现

在 IP 根目录运行。环境需要 Python 3.10+、NumPy、ModelSim SE-64 10.5 自带 UVM 1.2、64 位 GCC、Icarus 和 Vivado 2022.2。建议在独立副本中复跑，以保留当前结果。旧 RTL 快照附带 SHA256 检查。负例的 UVM_ERROR 是预期的数值超限，缺帧、协议异常和工具失败不算成功复现。

```powershell
python -B demo/rev4/baseline.py --rerun
python -B demo/rev4/regress.py
python -B demo/rev4/regress.py --strict-edges --tag strict_edges
python -B demo/rev4/verify.py
python -B demo/rev4/legacy.py
python -B demo/rev4/native.py
python -B scripts/run_axis_buffer.py --sim modelsim
python -B demo/rev4/dsp.py
python -B demo/rev4/make_rom.py
python -B demo/rev4/probe_sim.py
python -B demo/rev4/build.py 24 14
python -B demo/rev4/ooc.py 14 24
python -B demo/rev4/check_evidence.py
python -B demo/rev4/plot.py
python -B demo/rev4/extra/prepare.py
python -B demo/rev4/extra/probe_sim.py
python -B demo/rev4/extra/build.py --jobs 2 n128_w24_a1 n128_w24_a0 n128_w15_a1 n128_w15_a0 n128_w24_max edge_w8 edge_iter8 edge_tw8 edge_f0
python -B demo/rev4/extra/report.py
```

绘图另需 matplotlib。扩展脚本允许只传需要的配置名。任何一个配置无法生成 bit 时，扩展构建的退出码为 2，仍可执行 `report.py` 核验其余镜像并汇总失败。所有镜像清单的 `bit` 相对 `demo/rev4`，`sources` 中每个路径相对 IP 根。

`build.py` 顺序构建，每个 Vivado 作业最多使用两个线程。构建脚本不连接板卡。程序下载前需核对 `images/w24/latest.json` 或 `images/w14/latest.json` 的 RTL、工程文件和 bit 哈希。加载对应位流后，将已打开的桥接连接传入 `host.run(io)`。返回值包括总通过标志、各帧状态、全部复数、与 UVM 不一致的频点、峰值和 SQNR。
