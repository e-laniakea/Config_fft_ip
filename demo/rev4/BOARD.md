# XC7A35T hardware readback

See the [case data](../measurements/comparison.csv) and [image digests](../measurements/images.csv). Use the [standalone runner](../STANDALONE.md) to generate fresh images and capture your own packet logs before replay.

[CSV](evidence/board_measurements.csv) · [Frames / 逐帧](evidence/board_frames.csv)

![XC7A35T](evidence/board.png)

Vivado 2022.2, 50 MHz, CH340 on COM8. 8 images, 96 frames, 12288/12288 complex bins matched UVM. Offline replay verified 25390 transactions and reproduced the saved results. 4 images met both 4 LSB and 95 dB.

| Image | Bits | Matched bins | Peak LSB | Min dB | Both limits | Latency | WNS / WHS ns |
|---|---:|---:|---:|---:|---|---:|---:|
| [w14](evidence/board_frames.csv) | 14 | 1536/1536 | 0.764 | 114.64 | Yes | 646 | +4.696 / +0.043 |
| [w24](evidence/board_frames.csv) | 24 | 1536/1536 | 0.755 | 174.60 | Yes | 646 | +6.830 / +0.051 |
| [n128_w24_a1](evidence/board_frames.csv) | 24 | 1536/1536 | 0.755 | 174.60 | Yes | 646 | +6.759 / +0.043 |
| [n128_w15_a1](evidence/board_frames.csv) | 15 | 1536/1536 | 0.966 | 120.86 | Yes | 646 | +5.683 / +0.045 |
| [edge_w8](evidence/board_frames.csv) | 8 | 1536/1536 | 0.949 | 77.34 | No | 850 | +6.158 / +0.034 |
| [edge_iter8](evidence/board_frames.csv) | 14 | 1536/1536 | 7268.445 | 41.31 | No | 682 | +4.155 / +0.040 |
| [edge_tw8](evidence/board_frames.csv) | 14 | 1536/1536 | 11323.431 | 33.06 | No | 646 | +5.275 / +0.043 |
| [edge_f0](evidence/board_frames.csv) | 14 | 1536/1536 | 15.071 | 89.50 | No | 850 | +5.400 / +0.007 |

Each image runs 128 points on one lane. Six FFT and six unscaled IFFT frames use bins 7, 13, 127, 85, 1 and 39. The FPGA streams each frame from a ROM at 50 MHz after a fresh reset. The PC reads every signed output over UART. UVM sent consecutive frames. This comparison checks the same samples and directions, with independent reset and idle timing. It does not cover continuous multi-frame operation, 2048 points, eight lanes or other clock rates.

Every row links to its board run. The CSV retains file hashes. Replay checks the bitstream and source hashes, JTAG startup, image ID, rejected CRC writes, response CRCs, request order, all bins, direction, timing and protocol status. A reduced-resolution setting can match UVM exactly and still miss the accuracy limits.

The 14-bit three-product build carries 12 REQP-1724 pre-adder warnings. The generic D-port recommendation is signed 24-bit data. At unity a coefficient can reach 2^23. The actual operation uses a signed 25-bit sum or difference. Both operands are quarter-wave cosine and sine at the same angle, so the absolute result is bounded by sqrt(2) × 2^23 + 1, within the 25-bit range. This bound applies to the generated coefficient table only. The board results cover the listed inputs and do not establish safety for arbitrary operands.

The [independent table check](evidence/w14_preadder.csv) covered all 63 quarter-wave entries for periods 4 to 128. The six unity entries exceed signed 24-bit range by one. The largest absolute pre-adder output was 11,863,284 against a limit of 16,777,215.

The zero-guard-bit image meets hold timing by only 0.007 ns. Recheck timing after any change.

Replay from the IP root using

`python -B demo/rev4/board_results.py`
