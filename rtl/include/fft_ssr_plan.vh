// =============================================================================
// File   : fft_ssr_plan.vh
// Purpose: Constant functions describing the mixed-radix plan, the memory
//          geometry and the pipeline schedule of the fft_ssr core. Included
//          inside every module that needs them, so all of them derive the
//          same numbers from (NL, PL) = (log2 N, log2 core lanes).
//
// Plan (DIF, digits from the MSB of the input index n):
//   n = sum_s d_s * 2^pos_s, k = sum_s k_s * 2^K_s, radix of stage s = 2^r_s
//   r_0 = r_(S-1) = PL (the lane digit is swapped out by the first stage and
//   swapped back by the last); the middle digits are PL bits each, with the
//   remainder (NL - 2*PL) mod PL first.  2048 / 8 lanes -> 3,2,3,3.
//
// Memory of stage s swaps the cycle field holding d_s with the low r_s lane
// bits:
//   s = 0, S-1 : field cycle[M-1 : M-PL]      rows/bank 2^(NL-PL) (full frame)
//   middle     : field cycle[pos_s-PL +: r_s] rows/bank 2^(pos_s+r_s-PL)
//
// Compatible: Verilog-2001 (constant functions)
// =============================================================================

function integer fp_nstages;                 // number of stages S
    input integer nl, pl;
    integer mid;
    begin
        mid = nl - 2*pl;
        fp_nstages = 2 + mid / pl + (((mid % pl) != 0) ? 1 : 0);
    end
endfunction

function integer fp_r;                       // radix bits of stage s
    input integer nl, pl, s;
    integer mid, ns;
    begin
        mid = nl - 2*pl;
        ns  = fp_nstages(nl, pl);
        if (s == 0 || s == ns-1)            fp_r = pl;
        else if (s == 1 && (mid % pl) != 0) fp_r = mid % pl;
        else                                fp_r = pl;
    end
endfunction

function integer fp_pos;                     // pos_s = sum_{j>s} r_j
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

function integer fp_kpos;                    // K_s = sum_{j<s} r_j
    input integer nl, pl, s;
    begin
        fp_kpos = nl - fp_pos(nl, pl, s) - fp_r(nl, pl, s);
    end
endfunction

function integer fp_aw;                      // log2 rows per bank of stage s
    input integer nl, pl, s;
    integer ns;
    begin
        ns = fp_nstages(nl, pl);
        if (s == 0 || s == ns-1) fp_aw = nl - pl;
        else                     fp_aw = fp_pos(nl, pl, s) + fp_r(nl, pl, s) - pl;
    end
endfunction

function integer fp_shlsb;                   // LSB of the swapped cycle field
    input integer nl, pl, s;
    integer ns;
    begin
        ns = fp_nstages(nl, pl);
        if (s == 0 || s == ns-1) fp_shlsb = nl - 2*pl;
        else                     fp_shlsb = fp_pos(nl, pl, s) - pl;
    end
endfunction

// k-bit index carried by bit q of the cycle counter at the output of the
// last stage (= write order of the output buffer). Tracks which labels the
// lane digit holds as every stage swaps its field with the low lane bits.
function integer fp_cyclab;
    input integer nl, pl, q;
    integer ns, s, b, r, lsb, lab, l0, l1, l2, lt, kp;
    begin
        ns  = fp_nstages(nl, pl);
        lab = -1;
        l0  = 0;  l1 = 1;  l2 = 2;           // lane after stage 0: k_0
        for (s = 1; s < ns - 1; s = s + 1) begin
            r   = fp_r(nl, pl, s);
            lsb = fp_pos(nl, pl, s) - pl;
            kp  = fp_kpos(nl, pl, s);
            for (b = 0; b < r; b = b + 1) begin
                lt = (b == 0) ? l0 : (b == 1) ? l1 : l2;
                if (q == lsb + b) lab = lt;
            end
            if (r > 0) l0 = kp;
            if (r > 1) l1 = kp + 1;
            if (r > 2) l2 = kp + 2;
        end
        for (b = 0; b < pl; b = b + 1) begin // last stage: field cycle[M-1:M-PL]
            lt = (b == 0) ? l0 : (b == 1) ? l1 : l2;
            if (q == nl - 2*pl + b) lab = lt;
        end
        fp_cyclab = lab;
    end
endfunction

function integer fp_kloc;                    // cycle bit holding k bit j
    input integer nl, pl, j;
    integer q, res;
    begin
        res = -1;
        for (q = 0; q < nl - pl; q = q + 1)
            if (fp_cyclab(nl, pl, q) == j) res = q;
        fp_kloc = res;
    end
endfunction

// ---------------------------------------------------------------------------
// Latencies (must match the sub-module implementations)
//   memory read: block RAM (aw >= baw) 1 CC registered, LUT RAM 0 CC
//   + LCS output register 1 CC; BS8 5 CC, BS4 / BS2 1 CC;
//   twiddle TWLAT CC (CORDIC: ITER + 3, DSP complex multiplier: 8);
//   final rounding register 1 CC
// ---------------------------------------------------------------------------
function integer fp_rdlat;
    input integer aw, baw;
    begin
        fp_rdlat = (aw >= baw) ? 1 : 0;
    end
endfunction

function integer fp_twlat;                   // twiddle latency
    input integer tw_arch, iter;
    begin
        fp_twlat = (tw_arch == 0) ? iter + 3 : 8;
    end
endfunction

function integer fp_latpe;                   // stage s read -> next write
    input integer nl, pl, s, twlat, baw;
    integer ns, r;
    begin
        ns = fp_nstages(nl, pl);
        r  = fp_r(nl, pl, s);
        fp_latpe = fp_rdlat(fp_aw(nl, pl, s), baw) + 1 + ((r == 3) ? 5 : 1)
                 + ((s < ns - 1) ? twlat : 1);
    end
endfunction

function integer fp_mc_wr;                   // write start of stage s (s = S: out buffer)
    input integer nl, pl, s, twlat, baw;
    integer j, t;
    begin
        t = 1;                               // input register
        for (j = 0; j < s; j = j + 1)
            t = t + (1 << fp_aw(nl, pl, j)) + fp_latpe(nl, pl, j, twlat, baw);
        fp_mc_wr = t;
    end
endfunction

function integer fp_lat_out;                 // out-buffer read -> output port
    input integer nl, pl, baw;
    begin
        fp_lat_out = fp_rdlat(nl - pl + 1, baw) + 2;   // (+ LCS reg + conj reg)
    end
endfunction

function integer fp_mc_eop;                  // first output beat (frame relative)
    input integer nl, pl, twlat, baw;
    begin
        fp_mc_eop = fp_mc_wr(nl, pl, fp_nstages(nl, pl), twlat, baw)
                  + (1 << (nl - pl)) + fp_lat_out(nl, pl, baw);
    end
endfunction

function integer fp_mc_eop_cfg;              // first output beat with optional reorder bypass
    input integer nl, pl, twlat, baw, out_reorder;
    begin
        if (out_reorder != 0)
            fp_mc_eop_cfg = fp_mc_eop(nl, pl, twlat, baw);
        else
            fp_mc_eop_cfg = fp_mc_wr(nl, pl, fp_nstages(nl, pl), twlat, baw) + 1;
    end
endfunction
