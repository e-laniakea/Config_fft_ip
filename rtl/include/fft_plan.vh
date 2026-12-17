// =============================================================================
// File   : fft_plan.vh
// Purpose: Single source of truth for mixed-radix DIF SSR schedule, memory
//          geometry, bit-width growth/scaling, and exact pipeline latencies.
// Compatible: Verilog-2001
// =============================================================================

localparam integer FFT_CMULT_LAT  = 8;
localparam integer FFT_CSD_W8_LAT = 4;
localparam integer FFT_BS8_LAT    = 8;

function integer fp_nstages;
    input integer nl, pl;
    integer mid;
    begin
        mid = nl - 2 * pl;
        fp_nstages = 2 + mid / pl + (((mid % pl) != 0) ? 1 : 0);
    end
endfunction

function integer fp_r;
    input integer nl, pl, s;
    integer mid, ns;
    begin
        mid = nl - 2 * pl;
        ns  = fp_nstages(nl, pl);
        if (s == 0 || s == ns - 1)             fp_r = pl;
        else if (s == 1 && (mid % pl) != 0)    fp_r = mid % pl;
        else                                   fp_r = pl;
    end
endfunction

function integer fp_pos;
    input integer nl, pl, s;
    integer j, ns, acc;
    begin
        ns  = fp_nstages(nl, pl);
        acc = 0;
        for (j = s + 1; j < ns; j = j + 1)
            acc = acc + fp_r(nl, pl, j);
        fp_pos = acc;
    end
endfunction

function integer fp_kpos;
    input integer nl, pl, s;
    begin
        fp_kpos = nl - fp_pos(nl, pl, s) - fp_r(nl, pl, s);
    end
endfunction

function integer fp_aw;
    input integer nl, pl, s;
    integer ns;
    begin
        ns = fp_nstages(nl, pl);
        if (s == 0 || s == ns - 1) fp_aw = nl - pl;
        else                       fp_aw = fp_pos(nl, pl, s) + fp_r(nl, pl, s) - pl;
    end
endfunction

function integer fp_shlsb;
    input integer nl, pl, s;
    integer ns;
    begin
        ns = fp_nstages(nl, pl);
        if (s == 0 || s == ns - 1) fp_shlsb = nl - 2 * pl;
        else                       fp_shlsb = fp_pos(nl, pl, s) - pl;
    end
endfunction

function integer fp_cyclab;
    input integer nl, pl, q;
    integer ns, s, b, r, lsb, lab, l0, l1, l2, lt, kp;
    begin
        ns  = fp_nstages(nl, pl);
        lab = -1;
        l0  = 0;
        l1  = 1;
        l2  = 2;
        for (s = 1; s < ns - 1; s = s + 1) begin
            r   = fp_r(nl, pl, s);
            lsb = fp_pos(nl, pl, s) - pl;
            kp  = fp_kpos(nl, pl, s);
            for (b = 0; b < r; b = b + 1) begin
                lt = (b == 0) ? l0 : ((b == 1) ? l1 : l2);
                if (q == lsb + b) lab = lt;
            end
            if (r > 0) l0 = kp;
            if (r > 1) l1 = kp + 1;
            if (r > 2) l2 = kp + 2;
        end
        for (b = 0; b < pl; b = b + 1) begin
            lt = (b == 0) ? l0 : ((b == 1) ? l1 : l2);
            if (q == nl - 2 * pl + b) lab = lt;
        end
        fp_cyclab = lab;
    end
endfunction

function integer fp_kloc;
    input integer nl, pl, j;
    integer q, res;
    begin
        res = -1;
        for (q = 0; q < nl - pl; q = q + 1)
            if (fp_cyclab(nl, pl, q) == j) res = q;
        fp_kloc = res;
    end
endfunction

// BRAM read has 2-cycle latency (DO_REG enabled); LUTRAM read is combinational (0 CC).
function integer fp_rdlat;
    input integer aw, baw;
    begin
        fp_rdlat = (aw >= baw) ? 2 : 0;
    end
endfunction

// Twiddle latency by period 2^NB:
//   NB <= 2 (W4) : 1 CC exact quadrant swap/negate (0 DSP)
//   NB == 3 (W8) : 5 CC quadrant pre-rotation + CSD W8 (0 DSP)
//   NB >= 4      : 8 CC shared ROM + 3-mult DSP48
function integer fp_twlat;
    input integer nb;
    begin
        if (nb <= 2)      fp_twlat = 1;
        else if (nb == 3) fp_twlat = 1 + FFT_CSD_W8_LAT;
        else              fp_twlat = FFT_CMULT_LAT;
    end
endfunction

function integer fp_bflat;
    input integer r;
    begin
        if (r == 3)      fp_bflat = FFT_BS8_LAT;
        else if (r == 2) fp_bflat = 3;
        else             fp_bflat = 2;
    end
endfunction

function integer fp_stage_win;
    input integer nl, pl, s, w_in, w_frac, scaling_mode;
    begin
        if (s == 0)
            fp_stage_win = w_in + 1;
        else if (scaling_mode != 0)
            fp_stage_win = w_in + 1 + w_frac;
        else
            fp_stage_win = w_in + 1 + w_frac + (nl - fp_pos(nl, pl, s) - fp_r(nl, pl, s));
    end
endfunction

function integer fp_stage_wout;
    input integer nl, pl, s, w_in, w_frac, scaling_mode;
    begin
        if (scaling_mode != 0)
            fp_stage_wout = w_in + 1 + w_frac;
        else
            fp_stage_wout = w_in + 1 + w_frac + (nl - fp_pos(nl, pl, s));
    end
endfunction

function integer fp_wo;
    input integer nl, w_in, scaling_mode;
    begin
        fp_wo = (scaling_mode != 0) ? (w_in + 1) : (w_in + 1 + nl);
    end
endfunction

function integer fp_latpe;
    input integer nl, pl, s, baw;
    integer ns, r, nb;
    begin
        ns = fp_nstages(nl, pl);
        r  = fp_r(nl, pl, s);
        nb = fp_pos(nl, pl, s) + r;
        fp_latpe = fp_rdlat(fp_aw(nl, pl, s), baw) + 1
                 + fp_bflat(r)
                 + ((s < ns - 1) ? fp_twlat(nb) : 1);
    end
endfunction

function integer fp_mc_wr;
    input integer nl, pl, s, baw;
    integer j, t;
    begin
        t = 1;
        for (j = 0; j < s; j = j + 1)
            t = t + (1 << fp_aw(nl, pl, j)) + fp_latpe(nl, pl, j, baw);
        fp_mc_wr = t;
    end
endfunction

function integer fp_lat_out;
    input integer nl, pl, baw;
    begin
        fp_lat_out = fp_rdlat(nl - pl + 1, baw) + 2;
    end
endfunction

function integer fp_mc_eop_cfg;
    input integer nl, pl, baw, out_reorder;
    begin
        if (out_reorder != 0)
            fp_mc_eop_cfg = fp_mc_wr(nl, pl, fp_nstages(nl, pl), baw)
                          + (1 << (nl - pl)) + fp_lat_out(nl, pl, baw);
        else
            fp_mc_eop_cfg = fp_mc_wr(nl, pl, fp_nstages(nl, pl), baw) + 1;
    end
endfunction
