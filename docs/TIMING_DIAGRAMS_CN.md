# Config_fft_ip · 接口时序

[首页](../README_CN.md) · [English](TIMING_DIAGRAMS.md) · [架构](ARCHITECTURE_CN.md) · [回归记录](../results/axis_buffer.txt)

`s_axis_tuser` 在每帧首个握手拍锁存，0 选 FFT，1 选 IFFT。A 为 FFT 帧，B 为 IFFT 帧，Y、Z 表示相应的输出**拍号**而非数值。每帧 32 拍，每拍四个复数。`core_ce`、`core_sop` 为内部观察点，FB 指 `FRAME_BUFFER_EN`。

**读图方法。** 逐拍图 Cn 表示第 n 个上升沿采样、寄存器更新前的值，最左刻度为第一格。Cn 引起的寄存器变化在 Cn+1 可见。示意图压缩时间，不表示电气限值。X 表示忽略或未指定，Z 为高阻。载荷与地址用十六进制，计数用十进制。

## 图表索引

- [FFT-01 · 复位与首次握手](#fft-01)
- [FFT-02 · 原生帧与流水线延迟](#fft-02)
- [FFT-03 · AXI4-Stream 帧传输](#fft-03)
- [FFT-04 · 输入间断](#fft-04)
- [FFT-05 · 帧尾反压](#fft-05)
- [FFT-06 · 背靠背 FFT 与 IFFT](#fft-06)
- [FFT-07 · 四通道并行排列](#fft-07)
- [FFT-08 · 提前与缺失的 TLAST](#fft-08)
- [FFT-09 · 下一帧断流对比](#fft-09)

## FFT-01

**复位与首次握手** · 逐拍仿真 · [WaveJSON](timing/src/fft-01.json) · [SVG](timing/svg/fft-01.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-01 · 复位与首次握手](timing/svg/fft-01.svg)

C3 接收 A0。C4 内部发起 SOP，A1 必须保持到 C5 握手。同步高有效复位会丢弃在途数据。

## FFT-02

**原生帧与流水线延迟** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/fft-02.json) · [SVG](timing/svg/fft-02.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · ce=1`

![FFT-02 · 原生帧与流水线延迟](timing/svg/fft-02.svg)

C3 接受 SOP，下一个使能沿 C4 送 A0；C199 采样 Y0，间隔 195 个使能周期。ce 为低时不重复计算保持的有效电平。

## FFT-03

**AXI4-Stream 帧传输** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/fft-03.json) · [SVG](timing/svg/fft-03.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-03 · AXI4-Stream 帧传输](timing/svg/fft-03.svg)

C3 接收 A0，C201 传出 Y0，延迟 198 拍。A31 在 C35 结束输入帧，Y31 在 C232 结束输出帧。编号跳变处省略了中间拍。

## FFT-04

**输入间断** · 逐拍仿真 · [WaveJSON](timing/src/fft-04.json) · [SVG](timing/svg/fft-04.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-04 · 输入间断](timing/svg/fft-04.svg)

C7 仍消耗缓存中的字，C8–C10 内核暂停。C10 重新接收输入，下一拍内核继续；只按握手次数计数。

## FFT-05

**帧尾反压** · 逐拍仿真 · [WaveJSON](timing/src/fft-05.json) · [SVG](timing/svg/fft-05.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-05 · 帧尾反压](timing/svg/fft-05.svg)

C232 起下游连续三拍不接收。Y31、TLAST、TUSER 一直保持，C235 才真正传输 Y31，C236 紧接下一帧 Z0。

## FFT-06

**背靠背 FFT 与 IFFT** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/fft-06.json) · [SVG](timing/svg/fft-06.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-06 · 背靠背 FFT 与 IFFT](timing/svg/fft-06.svg)

上下是不同时间窗。A31 后的 C36 由 B0 锁存 IFFT 方向；输出标签在 Z0 才切换，不会提前改变 Y31。

## FFT-07

**四通道并行排列** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/fft-07.json) · [SVG](timing/svg/fft-07.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1`

![FFT-07 · 四通道并行排列](timing/svg/fft-07.svg)

按各自的有效拍序号对齐，并非输入输出同拍。通道 0 在最低位，各路按 {虚部,实部} 打包，输入每路 28 位，输出 44 位。输出频点按自然序。

## FFT-08

**提前与缺失的 TLAST** · 逐拍仿真 · [WaveJSON](timing/src/fft-08.json) · [SVG](timing/svg/fft-08.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1 · FRAME_BUFFER_EN=0`

![FFT-08 · 提前与缺失的 TLAST](timing/svg/fft-08.svg)

A29 提前给出 TLAST，C34 报错；A31 缺失 TLAST，C36 再次报错。两次异常都不会改变每帧 32 拍的边界。

## FFT-09

**下一帧断流对比** · 示意图 / 选取关键事件 · [WaveJSON](timing/src/fft-09.json) · [SVG](timing/svg/fft-09.svg)

`N=128 · P=4 · W_IN=14 · TW_ARCH=0 · OUT_REORDER=1`

![FFT-09 · 下一帧断流对比](timing/svg/fft-09.svg)

两种模式均在 B0 后停止输入。直通模式冻结流水；双帧缓存允许完整的 A 帧继续排出，从 C3 到 C232 共 229 拍。

## 编辑与重新渲染

可用 WaveDrom Editor 打开任一[源文件](timing/src/)，保存为不含注释的标准 JSON。在仓库根目录执行以下命令生成白底独立 SVG。需要 Python 3.9+、可信的 Windows WaveDrom Editor 3.5.0（内含 JS）和 Chrome 或 Edge。自定义浏览器路径用 `WAVEDROM_BROWSER` 指定，不需要 npm 安装。

```powershell
.\scripts\render_timing.ps1 -Editor 'C:\Tools\WaveDrom\wavedrom-editor.exe'
```

将示例路径换成本机程序路径。修改后同时保存 JSON 与 SVG。脚本仅重绘图形，不会自动运行 RTL 仿真或改写图注。
