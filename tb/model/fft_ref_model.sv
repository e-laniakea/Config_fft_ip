// =============================================================================
// File   : fft_ref_model.sv
// Purpose: Dual-track FFT reference model:
//            1) O(N log N) double-precision Cooley-Tukey FFT/IFFT
//            2) Bit-exact integer model matching both P=1 R2^2 SDF and
//               P=2/4/8 mixed-radix SSR RTL down to 0 LSB.
// =============================================================================

class fft_ref_model;
    `include "fft_plan.vh"
    `include "fft_tw_rom.vh"

    int N_LOG2;
    int P_LOG2;
    int W_IN;
    int W_FRAC;
    int TW_W;
    int OUT_REORDER;
    int SCALING_MODE;

    function new(int nl, int pl, int win, int wfrac, int tww, int reorder, int scaling);
        N_LOG2       = nl;
        P_LOG2       = pl;
        W_IN         = win;
        W_FRAC       = wfrac;
        TW_W         = tww;
        OUT_REORDER  = reorder;
        SCALING_MODE = scaling;
    endfunction

    function int decode_bin(int out_idx);
        int N, P, PC, beat, lane, q, b;
        N = 1 << N_LOG2;
        P = 1 << P_LOG2;
        if (OUT_REORDER != 0)
            return out_idx;
        if (P_LOG2 == 0) begin
            b = 0;
            for (q = 0; q < N_LOG2; q++)
                b = (b << 1) | ((out_idx >> q) & 1);
            return b;
        end
        PC   = P_LOG2;
        beat = out_idx >> PC;
        lane = out_idx & (P - 1);
        b    = lane << (N_LOG2 - PC);
        for (q = 0; q < N_LOG2 - PC; q++) begin
            if ((beat >> q) & 1)
                b = b | (1 << fp_cyclab(N_LOG2, PC, q));
        end
        return b;
    endfunction

    // O(N log N) iterative radix-2 Cooley-Tukey reference (always natural order)
    function void compute_golden_fft(
        input  longint in_re[],
        input  longint in_im[],
        input  bit     is_ifft,
        output real    g_re[],
        output real    g_im[]
    );
        int N = 1 << N_LOG2;
        real pi = 3.14159265358979323846;
        real dir = is_ifft ? 1.0 : -1.0;
        real scale = (SCALING_MODE != 0) ? (1.0 / real'(N)) : 1.0;

        g_re = new[N];
        g_im = new[N];

        // Bit-reversed copy
        for (int i = 0; i < N; i++) begin
            int r = 0;
            for (int b = 0; b < N_LOG2; b++)
                r = (r << 1) | ((i >> b) & 1);
            g_re[r] = real'(in_re[i]);
            g_im[r] = real'(in_im[i]);
        end

        // Butterfly stages
        for (int s = 1; s <= N_LOG2; s++) begin
            int m = 1 << s;
            int mh = m >> 1;
            real ang_step = dir * 2.0 * pi / real'(m);
            for (int k = 0; k < N; k += m) begin
                for (int j = 0; j < mh; j++) begin
                    real ang = ang_step * real'(j);
                    real wr  = $cos(ang);
                    real wi  = $sin(ang);
                    int  idx1 = k + j;
                    int  idx2 = idx1 + mh;
                    real tr = g_re[idx2] * wr - g_im[idx2] * wi;
                    real ti = g_re[idx2] * wi + g_im[idx2] * wr;
                    real ur = g_re[idx1];
                    real ui = g_im[idx1];
                    g_re[idx1] = ur + tr;
                    g_im[idx1] = ui + ti;
                    g_re[idx2] = ur - tr;
                    g_im[idx2] = ui - ti;
                end
            end
        end

        if (SCALING_MODE != 0) begin
            for (int i = 0; i < N; i++) begin
                g_re[i] *= scale;
                g_im[i] *= scale;
            end
        end
    endfunction

    static function longint conv_round(longint v, int f);
        longint half, mask, low, q;
        bit odd, up;
        if (f <= 0) return v;
        half = 64'sd1 << (f - 1);
        mask = (64'sd1 << f) - 64'sd1;
        low  = v & mask;
        q    = v >>> f;
        odd  = ((v >>> f) & 64'sd1) != 0;
        up   = (low > half) || ((low == half) && odd);
        return q + (up ? 64'sd1 : 64'sd0);
    endfunction

    static function void csd_w8(
        input  longint xr, input longint xi, input int K,
        output longint yr, output longint yi
    );
        longint u, v, C;
        C = 64'sd11863283;
        if (K == 1) begin
            u = xr + xi;
            v = xi - xr;
        end else if (K == 3) begin
            u = xi - xr;
            v = -xr - xi;
        end else begin
            u = xr - xi;
            v = xr + xi;
        end
        yr = conv_round(u * C, 24);
        yi = conv_round(v * C, 24);
    endfunction

    function void cmult_3m(
        input  longint xr, input longint xi,
        input  int nb, input longint m_neg,
        output longint yr, output longint yi
    );
        int q, ri, sh;
        longint x1, y1, c, s, p1, p2, p3;
        q  = (m_neg >> (nb - 2)) & 3;
        ri = m_neg & ((1 << (nb - 2)) - 1);
        case (q)
            0: begin x1 =  xr; y1 =  xi; end
            1: begin x1 = -xi; y1 =  xr; end
            2: begin x1 = -xr; y1 = -xi; end
            default: begin x1 = xi; y1 = -xr; end
        endcase
        sh = 11 - nb;
        begin
            logic [8:0] midx;
            midx = ri << sh;
            c  = longint'(tw_scale_val(tw_cos_q512(midx), TW_W));
            s  = longint'(tw_scale_val(tw_sin_q512(midx), TW_W));
        end
        p1 = (x1 - y1) * c;
        p2 = y1 * (c - s);
        p3 = x1 * (c + s);
        yr = conv_round(p1 + p2, TW_W - 2);
        yi = conv_round(p3 - p1, TW_W - 2);
    endfunction

    function void apply_twiddle(
        input  longint xr, input longint xi,
        input  int nb, input longint m,
        output longint yr, output longint yi
    );
        longint mask, m_neg;
        int q;
        mask  = (64'sd1 << nb) - 64'sd1;
        m_neg = ((64'sd1 << nb) - (m & mask)) & mask;
        if (nb <= 2) begin
            q = m_neg & 3;
            case (q)
                0: begin yr =  xr; yi =  xi; end
                1: begin yr = -xi; yi =  xr; end
                2: begin yr = -xr; yi = -xi; end
                default: begin yr = xi; yi = -xr; end
            endcase
        end else if (nb == 3) begin
            longint x1, y1;
            q = (m_neg >> 1) & 3;
            case (q)
                0: begin x1 =  xr; y1 =  xi; end
                1: begin x1 = -xi; y1 =  xr; end
                2: begin x1 = -xr; y1 = -xi; end
                default: begin x1 = xi; y1 = -xr; end
            endcase
            if (m_neg & 1) begin
                csd_w8(x1, y1, 7, yr, yi);
            end else begin
                yr = x1;
                yi = y1;
            end
        end else begin
            cmult_3m(xr, xi, nb, m_neg, yr, yi);
        end
    endfunction

    // Bit-exact integer model matching P=1 R2^2 SDF or P=2/4/8 SSR
    function void compute_bitexact_fft(
        input  longint in_re[],
        input  longint in_im[],
        input  bit     is_ifft,
        output longint fx_re[],
        output longint fx_im[]
    );
        int N = 1 << N_LOG2;
        longint cur_r[], cur_i[], nxt_r[], nxt_i[];
        cur_r = new[N];
        cur_i = new[N];
        nxt_r = new[N];
        nxt_i = new[N];
        fx_re = new[N];
        fx_im = new[N];

        for (int n = 0; n < N; n++) begin
            cur_r[n] = in_re[n];
            cur_i[n] = is_ifft ? -in_im[n] : in_im[n];
        end

        if (P_LOG2 == 0) begin
            // R2^2 SDF model
            int n_pairs = N_LOG2 / 2;
            int has_odd = N_LOG2 % 2;
            for (int p = 0; p < n_pairs; p++) begin
                int bs  = N_LOG2 - 2 * p;
                int d1  = 1 << (bs - 1);
                int d2  = 1 << (bs - 2);
                int blk = 1 << bs;
                for (int base = 0; base < N; base += blk) begin
                    for (int off = 0; off < d2; off++) begin
                        longint x0r = cur_r[base + off];
                        longint x0i = cur_i[base + off];
                        longint x1r = cur_r[base + off + d2];
                        longint x1i = cur_i[base + off + d2];
                        longint x2r = cur_r[base + off + d1];
                        longint x2i = cur_i[base + off + d1];
                        longint x3r = cur_r[base + off + d1 + d2];
                        longint x3i = cur_i[base + off + d1 + d2];

                        // BF2I
                        longint a0r = x0r + x2r, a0i = x0i + x2i;
                        longint b0r = x0r - x2r, b0i = x0i - x2i;
                        longint a1r = x1r + x3r, a1i = x1i + x3i;
                        longint b1r = x1r - x3r, b1i = x1i - x3i;
                        // BF2II: -j on b1 (i.e. cnt[m+1:m]==2'b11)
                        longint b1j_r = b1i, b1j_i = -b1r;
                        longint y0r, y0i, y1r, y1i, y2r, y2i, y3r, y3i;
                        if (SCALING_MODE != 0) begin
                            a0r = conv_round(a0r, 1); a0i = conv_round(a0i, 1);
                            b0r = conv_round(b0r, 1); b0i = conv_round(b0i, 1);
                            a1r = conv_round(a1r, 1); a1i = conv_round(a1i, 1);
                            b1j_r = conv_round(b1i, 1); b1j_i = conv_round(-b1r, 1);
                        end

                        y0r = a0r + a1r;   y0i = a0i + a1i;
                        y2r = a0r - a1r;   y2i = a0i - a1i;
                        y1r = b0r + b1j_r; y1i = b0i + b1j_i;
                        y3r = b0r - b1j_r; y3i = b0i - b1j_i;

                        if (SCALING_MODE != 0) begin
                            y0r = conv_round(y0r, 1); y0i = conv_round(y0i, 1);
                            y1r = conv_round(y1r, 1); y1i = conv_round(y1i, 1);
                            y2r = conv_round(y2r, 1); y2i = conv_round(y2i, 1);
                            y3r = conv_round(y3r, 1); y3i = conv_round(y3i, 1);
                        end
                        if (p == 0 && W_FRAC > 0) begin
                            y0r = y0r <<< W_FRAC; y0i = y0i <<< W_FRAC;
                            y1r = y1r <<< W_FRAC; y1i = y1i <<< W_FRAC;
                            y2r = y2r <<< W_FRAC; y2i = y2i <<< W_FRAC;
                            y3r = y3r <<< W_FRAC; y3i = y3i <<< W_FRAC;
                        end

                        // Store in BF2II output order: [X0, X2, X1, X3] at slots 0, d2, d1, d1+d2
                        // Twiddle applies to k_pair = {0, 2, 1, 3} with nu = off
                        if (bs > 2) begin
                            apply_twiddle(y0r, y0i, bs, 64'sd0 * off, nxt_r[base + off],           nxt_i[base + off]);
                            apply_twiddle(y2r, y2i, bs, 64'sd2 * off, nxt_r[base + off + d2],      nxt_i[base + off + d2]);
                            apply_twiddle(y1r, y1i, bs, 64'sd1 * off, nxt_r[base + off + d1],      nxt_i[base + off + d1]);
                            apply_twiddle(y3r, y3i, bs, 64'sd3 * off, nxt_r[base + off + d1 + d2], nxt_i[base + off + d1 + d2]);
                        end else begin
                            nxt_r[base + off]           = y0r; nxt_i[base + off]           = y0i;
                            nxt_r[base + off + d2]      = y2r; nxt_i[base + off + d2]      = y2i;
                            nxt_r[base + off + d1]      = y1r; nxt_i[base + off + d1]      = y1i;
                            nxt_r[base + off + d1 + d2] = y3r; nxt_i[base + off + d1 + d2] = y3i;
                        end
                    end
                end
                for (int i = 0; i < N; i++) begin
                    cur_r[i] = nxt_r[i];
                    cur_i[i] = nxt_i[i];
                end
            end

            if (has_odd != 0) begin
                for (int base = 0; base < N; base += 2) begin
                    longint r0 = cur_r[base] + cur_r[base+1];
                    longint i0 = cur_i[base] + cur_i[base+1];
                    longint r1 = cur_r[base] - cur_r[base+1];
                    longint i1 = cur_i[base] - cur_i[base+1];
                    if (SCALING_MODE != 0) begin
                        r0 = conv_round(r0, 1); i0 = conv_round(i0, 1);
                        r1 = conv_round(r1, 1); i1 = conv_round(i1, 1);
                    end
                    cur_r[base]   = r0; cur_i[base]   = i0;
                    cur_r[base+1] = r1; cur_i[base+1] = i1;
                end
            end

            // Output rounding + bit-reversal (cur_r[i] is at bit-reversed natural bin)
            for (int i = 0; i < N; i++) begin
                int dst;
                longint rr, ri;
                if (OUT_REORDER != 0) begin
                    dst = 0;
                    for (int b = 0; b < N_LOG2; b++)
                        dst = (dst << 1) | ((i >> b) & 1);
                end else begin
                    dst = i;
                end
                rr = conv_round(cur_r[i], W_FRAC);
                ri = conv_round(cur_i[i], W_FRAC);
                fx_re[dst] = rr;
                fx_im[dst] = is_ifft ? -ri : ri;
            end
        end else begin
            // Mixed-radix SSR model (tracks sample index n directly in natural space)
            int ns = fp_nstages(N_LOG2, P_LOG2);
            for (int s = 0; s < ns; s++) begin
                int r   = fp_r(N_LOG2, P_LOG2, s);
                int pos = fp_pos(N_LOG2, P_LOG2, s);
                int rx  = 1 << r;
                int nb  = pos + r;
                int step = 1 << pos;
                int blk  = 1 << nb;

                for (int hi = 0; hi < N; hi += blk) begin
                    for (int lo = 0; lo < step; lo++) begin
                        longint xr[8], xi[8], yr[8], yi[8];
                        for (int d = 0; d < rx; d++) begin
                            int idx = hi + d * step + lo;
                            xr[d] = (s == 0 && W_FRAC > 0) ? (cur_r[idx] <<< W_FRAC) : cur_r[idx];
                            xi[d] = (s == 0 && W_FRAC > 0) ? (cur_i[idx] <<< W_FRAC) : cur_i[idx];
                        end
                        if (r == 1) begin
                            yr[0] = xr[0] + xr[1]; yi[0] = xi[0] + xi[1];
                            yr[1] = xr[0] - xr[1]; yi[1] = xi[0] - xi[1];
                        end else if (r == 2) begin
                            longint ar = xr[0] + xr[2], ai = xi[0] + xi[2];
                            longint br = xr[0] - xr[2], bi = xi[0] - xi[2];
                            longint cr = xr[1] + xr[3], ci = xi[1] + xi[3];
                            longint dr = xr[1] - xr[3], di = xi[1] - xi[3];
                            yr[0] = ar + cr; yi[0] = ai + ci;
                            yr[1] = br + di; yi[1] = bi - dr;
                            yr[2] = ar - cr; yi[2] = ai - ci;
                            yr[3] = br - di; yi[3] = bi + dr;
                        end else begin
                            // BS8: 4xR2 -> W8 -> 2xR4
                            longint u0r[4], u0i[4], u1r[4], u1i[4];
                            longint t1r[4], t1i[4];
                            for (int q = 0; q < 4; q++) begin
                                u0r[q] = xr[q] + xr[q+4]; u0i[q] = xi[q] + xi[q+4];
                                u1r[q] = xr[q] - xr[q+4]; u1i[q] = xi[q] - xi[q+4];
                            end
                            t1r[0] = u1r[0];  t1i[0] = u1i[0];
                            t1r[2] = u1i[2];  t1i[2] = -u1r[2];
                            csd_w8(u1r[1], u1i[1], 1, t1r[1], t1i[1]);
                            csd_w8(u1r[3], u1i[3], 3, t1r[3], t1i[3]);
                            begin
                                longint ar0 = u0r[0] + u0r[2], ai0 = u0i[0] + u0i[2];
                                longint br0 = u0r[0] - u0r[2], bi0 = u0i[0] - u0i[2];
                                longint cr0 = u0r[1] + u0r[3], ci0 = u0i[1] + u0i[3];
                                longint dr0 = u0r[1] - u0r[3], di0 = u0i[1] - u0i[3];
                                longint ar1 = t1r[0] + t1r[2], ai1 = t1i[0] + t1i[2];
                                longint br1 = t1r[0] - t1r[2], bi1 = t1i[0] - t1i[2];
                                longint cr1 = t1r[1] + t1r[3], ci1 = t1i[1] + t1i[3];
                                longint dr1 = t1r[1] - t1r[3], di1 = t1i[1] - t1i[3];
                                yr[0] = ar0 + cr0; yi[0] = ai0 + ci0;
                                yr[2] = br0 + di0; yi[2] = bi0 - dr0;
                                yr[4] = ar0 - cr0; yi[4] = ai0 - ci0;
                                yr[6] = br0 - di0; yi[6] = bi0 + dr0;
                                yr[1] = ar1 + cr1; yi[1] = ai1 + ci1;
                                yr[3] = br1 + di1; yi[3] = bi1 - dr1;
                                yr[5] = ar1 - cr1; yi[5] = ai1 - ci1;
                                yr[7] = br1 - di1; yi[7] = bi1 + dr1;
                            end
                        end

                        for (int k = 0; k < rx; k++) begin
                            int idx = hi + k * step + lo;
                            if (SCALING_MODE != 0) begin
                                yr[k] = conv_round(yr[k], r);
                                yi[k] = conv_round(yi[k], r);
                            end
                            if (s < ns - 1) begin
                                apply_twiddle(yr[k], yi[k], nb, longint'(k) * longint'(lo), nxt_r[idx], nxt_i[idx]);
                            end else begin
                                nxt_r[idx] = yr[k];
                                nxt_i[idx] = yi[k];
                            end
                        end
                    end
                end
                for (int i = 0; i < N; i++) begin
                    cur_r[i] = nxt_r[i];
                    cur_i[i] = nxt_i[i];
                end
            end

            // cur_r/i are now indexed by natural k when we map via bit-digit permutation!
            // Wait: in DIF over digit d_s at bit POS, after stage s the index bit
            // slot [POS +: r] holds k_s in NATURAL order? Wait:
            // Look: stage s takes x[hi + d*step + lo] and puts Y[k_s] at [hi + k_s*step + lo]!
            // That means after all stages, bit [POS_s +: r_s] holds k_s (i.e. cur_r is indexed
            // by {k_0, k_1, ..., k_{S-1}} = digit-reversed k)!
            // Let's map digit-reversed index -> natural k, and then to output index!
            begin
                longint nat_r[], nat_i[];
                nat_r = new[N];
                nat_i = new[N];
                for (int idx = 0; idx < N; idx++) begin
                    int k_nat = 0;
                    for (int s = 0; s < ns; s++) begin
                        int r    = fp_r(N_LOG2, P_LOG2, s);
                        int pos  = fp_pos(N_LOG2, P_LOG2, s);
                        int kpos = fp_kpos(N_LOG2, P_LOG2, s);
                        int dig  = (idx >> pos) & ((1 << r) - 1);
                        k_nat |= (dig << kpos);
                    end
                    nat_r[k_nat] = conv_round(cur_r[idx], W_FRAC);
                    nat_i[k_nat] = is_ifft ? -conv_round(cur_i[idx], W_FRAC)
                                           :  conv_round(cur_i[idx], W_FRAC);
                end
                for (int out_i = 0; out_i < N; out_i++) begin
                    int k_bin = decode_bin(out_i);
                    fx_re[out_i] = nat_r[k_bin];
                    fx_im[out_i] = nat_i[k_bin];
                end
            end
        end
    endfunction

endclass
