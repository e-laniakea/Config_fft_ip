"""Generate static pure Verilog-2001 quarter-wave twiddle ROM header (fft_tw_rom.vh).

Stores a single 512-entry master cosine table (38 fractional bits) and derives
sine via exact quarter-wave symmetry: sin(idx) = (idx == 0) ? 0 : cos(512 - idx).
"""
import argparse
import math
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "rtl" / "include" / "fft_tw_rom.vh"


def round_half_up_pos(val: float) -> int:
    """Round non-negative float half-up to nearest integer (matches floor(v + 0.5))."""
    return int(math.floor(val + 0.5))


def main() -> None:
    OUT.parent.mkdir(parents=True, exist_ok=True)
    master_scale = 1 << 38
    cos_vals = [
        round_half_up_pos(math.cos(2.0 * math.pi * idx / 2048.0) * master_scale)
        for idx in range(512)
    ]

    # Self-verify that the single symmetric cosine table reproduces both cos and
    # sin at every tww in 8..25 with 0 ULP error.
    for tww in range(8, 26):
        ts = tww - 2
        shift = 38 - ts
        bias = 1 << (shift - 1)
        for idx in range(512):
            ang = 2.0 * math.pi * idx / 2048.0
            c_ref = round_half_up_pos(math.cos(ang) * (1 << ts))
            s_ref = round_half_up_pos(math.sin(ang) * (1 << ts))
            c_master = cos_vals[idx]
            s_master = 0 if idx == 0 else cos_vals[(512 - idx) & 0x1FF]
            c_got = (c_master + bias) >> shift
            s_got = (s_master + bias) >> shift
            assert c_got == c_ref, f"cos mismatch tww={tww} idx={idx}: {c_got} != {c_ref}"
            assert s_got == s_ref, f"sin mismatch tww={tww} idx={idx}: {s_got} != {s_ref}"

    lines = [
        "// =============================================================================",
        "// File   : fft_tw_rom.vh",
        "// Purpose: Auto-generated static quarter-wave twiddle lookup table (N <= 2048).",
        "//          Single 512-entry master cosine table (38 frac bits); sine derived",
        "//          by exact symmetry sin(idx) = cos(512 - idx) for idx != 0.",
        "//          Pure Verilog-2001 constant functions (no $cos/$sin/real).",
        "// =============================================================================",
        "",
        "function [39:0] tw_cos_q512;",
        "    input [8:0] idx;",
        "    begin",
        "        case (idx)",
    ]
    for idx, val in enumerate(cos_vals):
        lines.append(f"            9'd{idx}: tw_cos_q512 = 40'h{val:010x};")
    lines.extend([
        "            default: tw_cos_q512 = 40'h0000000000;",
        "        endcase",
        "    end",
        "endfunction",
        "",
        "function [39:0] tw_sin_q512;",
        "    input [8:0] idx;",
        "    reg [8:0] rev_idx;",
        "    begin",
        "        if (idx == 9'd0) begin",
        "            tw_sin_q512 = 40'h0000000000;",
        "        end else begin",
        "            rev_idx     = 9'd0 - idx;",
        "            tw_sin_q512 = tw_cos_q512(rev_idx);",
        "        end",
        "    end",
        "endfunction",
        "",
        "function [39:0] tw_scale_val;",
        "    input [39:0] master_val;",
        "    input integer tww;",
        "    integer shift;",
        "    begin",
        "        if (tww >= 40) begin",
        "            tw_scale_val = master_val;",
        "        end else begin",
        "            shift = 38 - (tww - 2);",
        "            tw_scale_val = (master_val + (40'd1 << (shift - 1))) >> shift;",
        "        end",
        "    end",
        "endfunction",
        "",
    ])

    ap = argparse.ArgumentParser(description="Generate or verify rtl/include/fft_tw_rom.vh")
    ap.add_argument("--check", action="store_true",
                    help="Verify existing fft_tw_rom.vh matches generator byte-for-byte")
    args = ap.parse_args()

    payload = ("\n".join(lines)).encode("utf-8")
    if args.check:
        if not OUT.is_file() or OUT.read_bytes().replace(b"\r\n", b"\n") != payload:
            print(f"ERROR: {OUT} is out of date; run python scripts/gen_twiddle_rom.py", file=sys.stderr)
            sys.exit(1)
        print(f"OK: {OUT} matches generator (0 ULP verified for tww=8..25)")
        return

    OUT.write_bytes(payload)
    print(f"Generated {OUT} (single symmetric 512-entry cos table, 0 ULP verified for tww=8..25)")


if __name__ == "__main__":
    main()
