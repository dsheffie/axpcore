`include "alpha_fp.vh"

/* alpha IEEE S/T floating point units.  bit-exact against the ISS
 * (alpha_interp.cc + softfloat 8086-SSE) ; see alpha_fp.vh for the
 * NaN rules and the op / rounding-mode encodings.
 *
 * common back end (alpha_fp_norm -> alpha_fp_round) :
 *   value = m_raw / 2^(W-1) * 2^(e_raw - 1023)   (e_raw double-biased)
 *   norm  : left shift by min(lzc, e_raw - emin), or right shift (with
 *           sticky) onto the emin grid when e_raw < emin.  emin is the
 *           double emin (1) for T results and the single emin in
 *           double bias (897) for S results.  output m[63] is the
 *           hidden bit (or 0 with e == emin for a denormal).
 *   round : round at bit 11 (T) or bit 40 (S), pack with the
 *           exp-minus-one + significand trick (denormal -> normal
 *           carry falls out), overflow to inf / max-finite per rm.
 *           S results are packed as a single then widened with
 *           fp_lds_expand (single denormals become normal doubles).
 *
 * S arithmetic rounds the EXACT result straight to single precision.
 * that is f32_op() by definition (correctly rounded) for valid-S
 * operands, so the "double then single" double-rounding question
 * never arises in the hardware. */

module alpha_fp_norm(is_s, m_in, e_in, m_out, st_out, e_out);
	parameter W = 106;
	input logic is_s;
	input logic [W-1:0] m_in;
	input logic [13:0] e_in;
	output logic [63:0] m_out;
	output logic st_out;
	output logic [13:0] e_out;

	logic [127:0] t_pad;
	logic [7:0] t_lz;
	logic [13:0] t_emin;
	logic [13:0] t_diff;
	logic [13:0] t_neg;
	logic [7:0] t_sh;
	logic [W-1:0] t_ls;
	/* verilator lint_off UNUSED */
	logic [W-1:0] t_rs;		// only the top 64 bits are kept
	/* verilator lint_on UNUSED */
	logic [W-1:0] t_rmask;
	logic [8:0] t_rlim;

	always_comb
	begin
		t_pad = 128'd0;
		t_pad[127:128-W] = m_in;
		t_lz = fp_lzc128(t_pad);
		t_emin = is_s ? 14'd897 : 14'd1;
		t_diff = e_in - t_emin;
		t_neg = 14'd0 - t_diff;
		t_sh = 8'd0;
		t_ls = {W{1'b0}};
		t_rs = {W{1'b0}};
		t_rmask = {W{1'b0}};
		t_rlim = 9'd0;
		m_out = 64'd0;
		st_out = 1'b0;
		e_out = t_emin;
		if(t_diff[13])
		begin
			/* below emin : right shift onto the emin grid */
			t_sh = (t_neg > 14'd127) ? 8'd127 : t_neg[7:0];
			t_rs = m_in >> t_sh;
			t_rlim = {1'b0, t_sh} + 9'(W - 64);
			for(int i = 0; i < W; i = i + 1)
			begin
				t_rmask[i] = (9'(i) < t_rlim);
			end
			m_out = t_rs[W-1:W-64];
			st_out = |(m_in & t_rmask);
			e_out = t_emin;
		end
		else
		begin
			t_sh = (t_diff < {6'd0, t_lz}) ? t_diff[7:0] : t_lz;
			t_ls = m_in << t_sh;
			m_out = t_ls[W-1:W-64];
			st_out = |t_ls[W-65:0];
			e_out = t_lz[7] ? t_emin : (e_in - {6'd0, t_sh});
		end
	end // always_comb
endmodule // alpha_fp_norm

module alpha_fp_round(is_s, rm, sign, e_in, m_in, st_in, y, ine, ovf, unf, den);
	input logic is_s;
	input logic [1:0] rm;
	input logic sign;
	input logic [13:0] e_in;
	input logic [63:0] m_in;
	input logic st_in;
	output logic [63:0] y;
	/* IEEE flags as softfloat (8086-SSE) raises them : inexact (overflow
	 * included), overflow, underflow = tiny after rounding (rounded at
	 * the full precision with an unbounded exponent) and inexact.  den :
	 * the result is a non-zero denormal (21264 UNF, flushed by the caller) */
	output logic ine;
	output logic ovf;
	output logic unf;
	output logic den;

	logic t_inf;
	logic t_rb_d;
	logic t_sb_d;
	logic t_inc_d;
	logic [63:0] t_sum_d;
	logic t_ovf_d;
	logic [63:0] t_yd;
	logic [13:0] t_es;
	logic t_rb_s;
	logic t_sb_s;
	logic t_inc_s;
	logic [31:0] t_sum_s;
	logic t_ovf_s;
	logic [31:0] t_ys;
	logic t_inc_ud;
	logic t_inc_us;
	logic t_tiny_d;
	logic t_tiny_s;

	always_comb
	begin
		/* overflow goes to inf unless rounding toward zero for this sign */
		t_inf = (rm == FRM_NEAR) | ((rm == FRM_PLUS) & !sign) | ((rm == FRM_MINUS) & sign);

		/* T : keep m[63:11] */
		t_rb_d = m_in[10];
		t_sb_d = (|m_in[9:0]) | st_in;
		t_inc_d = (rm == FRM_NEAR) ? (t_rb_d & (t_sb_d | m_in[11])) :
			  (rm == FRM_PLUS) ? (!sign & (t_rb_d | t_sb_d)) :
			  (rm == FRM_MINUS) ? (sign & (t_rb_d | t_sb_d)) :
			  1'b0;
		t_sum_d = {e_in[11:0] - 12'd1, 52'd0} + {11'd0, m_in[63:11]} + {63'd0, t_inc_d};
		t_ovf_d = ($signed(e_in) > $signed(14'd2046)) | (t_sum_d[63:52] >= 12'd2047);
		t_yd = t_ovf_d ? (t_inf ? {sign, 11'h7ff, 52'd0} : {sign, 11'h7fe, {52{1'b1}}}) :
		       {sign, t_sum_d[62:0]};

		/* S : keep m[63:40] ; single biased exp = e - 896 */
		t_es = e_in - 14'd896;
		t_rb_s = m_in[39];
		t_sb_s = (|m_in[38:0]) | st_in;
		t_inc_s = (rm == FRM_NEAR) ? (t_rb_s & (t_sb_s | m_in[40])) :
			  (rm == FRM_PLUS) ? (!sign & (t_rb_s | t_sb_s)) :
			  (rm == FRM_MINUS) ? (sign & (t_rb_s | t_sb_s)) :
			  1'b0;
		t_sum_s = {t_es[8:0] - 9'd1, 23'd0} + {8'd0, m_in[63:40]} + {31'd0, t_inc_s};
		t_ovf_s = ($signed(t_es) > $signed(14'd254)) | (t_sum_s[31:23] >= 9'd255);
		t_ys = t_ovf_s ? (t_inf ? {sign, 8'hff, 23'd0} : {sign, 8'hfe, {23{1'b1}}}) :
		       {sign, t_sum_s[30:0]};

		y = is_s ? fp_lds_expand(t_ys) : t_yd;

		/* tininess after rounding : a pre-round denormal (m[63] clear on
		 * the emin grid) is tiny unless rounding it with one more bit of
		 * precision (lead at m[62], exponent emin - 1) carries to 1.0 */
		t_inc_ud = (rm == FRM_NEAR) ? (m_in[9] & ((|m_in[8:0]) | st_in | m_in[10])) :
			   (rm == FRM_PLUS) ? (!sign & (m_in[9] | (|m_in[8:0]) | st_in)) :
			   (rm == FRM_MINUS) ? (sign & (m_in[9] | (|m_in[8:0]) | st_in)) :
			   1'b0;
		t_inc_us = (rm == FRM_NEAR) ? (m_in[38] & ((|m_in[37:0]) | st_in | m_in[39])) :
			   (rm == FRM_PLUS) ? (!sign & (m_in[38] | (|m_in[37:0]) | st_in)) :
			   (rm == FRM_MINUS) ? (sign & (m_in[38] | (|m_in[37:0]) | st_in)) :
			   1'b0;
		t_tiny_d = !m_in[63] & !((&m_in[62:10]) & t_inc_ud);
		t_tiny_s = !m_in[63] & !((&m_in[62:39]) & t_inc_us);
		ovf = is_s ? t_ovf_s : t_ovf_d;
		ine = is_s ? (t_rb_s | t_sb_s | t_ovf_s) : (t_rb_d | t_sb_d | t_ovf_d);
		unf = is_s ? (t_tiny_s & (t_rb_s | t_sb_s)) : (t_tiny_d & (t_rb_d | t_sb_d));
		den = is_s ? ((t_ys[30:23] == 8'd0) & (t_ys[22:0] != 23'd0)) :
		      ((t_yd[62:52] == 11'd0) & (t_yd[51:0] != 52'd0));
	end // always_comb
endmodule // alpha_fp_round

/* pipelined add/sub/mul/convert, FP_LAT = 4 :
 *   go at cycle t -> y (= r_y) valid during cycle t+4.
 *   S0 unpack / specials / swap+align / product start | S1 add, product
 *   | S2 normalize | S3 round + pack.  cvttq has its own small datapath
 *   alongside (S1 shift, S2 increment, S3 negate). */
module alpha_fpu(clk, reset, go, op, rm, ev6, dnz, a_in, b_in, y, fx, fx_unm);
	input logic clk;
	/* verilator lint_off UNUSED */
	input logic reset;
	/* verilator lint_on UNUSED */
	input logic go;
	input logic [3:0] op;
	input logic [1:0] rm;
	/* ev6 : the 21264 rules (alpha_interp board mode, HRM A.11) - a
	 * denormal operand reads as zero (dnz = FPCR[DNZ]) or traps INV
	 * unmaskably (fx_unm), an underflowing / denormal result is a signed
	 * zero, cvttq gives 0 for NaN / inf and wraps out of range.  ev6 = 0
	 * leaves y as the plain IEEE (softfloat) result. */
	input logic ev6;
	input logic dnz;
	input logic [63:0] a_in;
	input logic [63:0] b_in;
	output logic [63:0] y;
	/* exceptions {IOV, INE, UNF, OVF, DZE, INV} as alpha_interp's exc
	 * (FX_* >> 1), valid with y */
	output logic [5:0] fx;
	output logic fx_unm;

	localparam QNAN_BIT = 64'h0008000000000000;
	localparam DEF_NAN = 64'hfff8000000000000;

	/* ---- S0 : 21264 operand check (alpha_interp ev6_fp_input) ---- */
	logic [63:0] a;
	logic [63:0] b;
	logic t_uses_a;
	logic t_uses_b;
	logic t_a_den;
	logic t_b_den;
	logic t_unm;
	always_comb
	begin
		/* cvtq* take an integer; cvtts / cvttq read only Fb */
		t_uses_b = (op != FOP_CVTQT) & (op != FOP_CVTQS);
		t_uses_a = t_uses_b & (op != FOP_CVTTS) & (op != FOP_CVTTQ);
		t_a_den = (a_in[62:52] == 11'd0) & (a_in[51:0] != 52'd0);
		t_b_den = (b_in[62:52] == 11'd0) & (b_in[51:0] != 52'd0);
		a = (ev6 & dnz & t_uses_a & t_a_den) ? {a_in[63], 63'd0} : a_in;
		b = (ev6 & dnz & t_uses_b & t_b_den) ? {b_in[63], 63'd0} : b_in;
		t_unm = ev6 & !dnz & ((t_uses_a & t_a_den) | (t_uses_b & t_b_den));
	end // always_comb

	/* ---- S0 ---- */
	logic t_is_s;
	logic t_s_opnd;
	logic t_is_add;
	logic t_is_sub;
	logic t_is_mul;
	logic t_is_cvtq;
	logic t_is_cvtts;
	logic t_is_cvttq;
	logic t_sa;
	logic t_sb;
	logic t_sb_eff;
	logic [10:0] t_ea;
	logic [10:0] t_eb;
	logic [10:0] t_ea_eff;
	logic [10:0] t_eb_eff;
	logic [52:0] t_siga;
	logic [52:0] t_sigb;
	logic t_a_nan;
	logic t_b_nan;
	logic t_a_inf;
	logic t_b_inf;
	logic t_a_zero;
	logic t_b_zero;
	logic t_swap;
	logic [52:0] t_big_sig;
	logic [52:0] t_sml_sig;
	logic [10:0] t_big_e;
	logic [10:0] t_sml_e;
	logic t_big_sign;
	logic [10:0] t_d;
	logic [6:0] t_dc;
	logic [127:0] t_al;
	logic [63:0] t_aln;
	logic [63:0] t_qmag;
	logic [63:0] t_x;
	logic [13:0] t_e;
	logic t_sign;
	logic t_zero_sign;
	logic t_spec;
	logic [63:0] t_spec_val;
	logic [105:0] t_prod;
	logic t_q_ovf;
	logic t_q_left;
	logic [6:0] t_q_sh;
	logic [10:0] t_q_rsh;
	logic t_a_snan;
	logic t_b_snan;
	logic t_inv;
	logic t_q_naninf;
	logic t_q_oor;

	always_comb
	begin
		t_is_s = (op == FOP_ADDS) | (op == FOP_SUBS) | (op == FOP_MULS) |
			 (op == FOP_CVTTS) | (op == FOP_CVTQS);
		t_is_add = (op == FOP_ADDT) | (op == FOP_SUBT) | (op == FOP_ADDS) | (op == FOP_SUBS);
		t_is_sub = (op == FOP_SUBT) | (op == FOP_SUBS);
		t_is_mul = (op == FOP_MULT) | (op == FOP_MULS);
		t_is_cvtq = (op == FOP_CVTQT) | (op == FOP_CVTQS);
		t_is_cvtts = (op == FOP_CVTTS);
		t_is_cvttq = (op == FOP_CVTTQ);

		t_sa = a[63];
		t_sb = b[63];
		t_sb_eff = t_sb ^ t_is_sub;
		t_ea = a[62:52];
		t_eb = b[62:52];
		/* an exponent-0 operand is a denormal on the operand format's
		 * emin grid : S operands (adds/subs/muls) sit at the single emin,
		 * 897, as the STS map of the register defines them (alpha_fpu.hh
		 * sf_reg_to_s); cvtts reads a T operand */
		t_s_opnd = (op == FOP_ADDS) | (op == FOP_SUBS) | (op == FOP_MULS);
		t_ea_eff = (t_ea == 11'd0) ? (t_s_opnd ? 11'd897 : 11'd1) : t_ea;
		t_eb_eff = (t_eb == 11'd0) ? (t_s_opnd ? 11'd897 : 11'd1) : t_eb;
		t_siga = {t_ea != 11'd0, a[51:0]};
		t_sigb = {t_eb != 11'd0, b[51:0]};
		t_a_nan = (t_ea == 11'h7ff) & (a[51:0] != 52'd0);
		t_b_nan = (t_eb == 11'h7ff) & (b[51:0] != 52'd0);
		t_a_inf = (t_ea == 11'h7ff) & (a[51:0] == 52'd0);
		t_b_inf = (t_eb == 11'h7ff) & (b[51:0] == 52'd0);
		t_a_zero = (a[62:0] == 63'd0);
		t_b_zero = (b[62:0] == 63'd0);

		/* add : order by magnitude (bit patterns compare as magnitudes)
		 * so the significand difference is never negative */
		t_swap = b[62:0] > a[62:0];
		t_big_sig = t_swap ? t_sigb : t_siga;
		t_sml_sig = t_swap ? t_siga : t_sigb;
		t_big_e = t_swap ? t_eb_eff : t_ea_eff;
		t_sml_e = t_swap ? t_ea_eff : t_eb_eff;
		t_big_sign = t_swap ? t_sb_eff : t_sa;
		t_d = t_big_e - t_sml_e;
		t_dc = (t_d > 11'd64) ? 7'd64 : t_d[6:0];
		/* {carry, sig53, 10 guard} ; everything shifted past bit 0 is
		 * OR'd into bit 0 (sticky as an extra lsb) */
		t_al = {1'b0, t_sml_sig, 10'd0, 64'd0} >> t_dc;
		t_aln = t_al[127:64] | {63'd0, |t_al[63:0]};
		t_zero_sign = (t_sa ^ t_sb_eff) ? (rm == FRM_MINUS) : t_sa;

		/* mul : raw significand product (DSPs), pipelined over S0/S1 */
		t_prod = t_siga * t_sigb;

		t_qmag = b[63] ? (64'd0 - b) : b;

		t_x = t_is_add ? {1'b0, t_big_sig, 10'd0} :
		      t_is_cvtq ? t_qmag :
		      {t_sigb, 11'd0};
		if(!t_is_add)
		begin
			t_aln = 64'd0;
		end

		/* top bit weight of the unnormalized significand */
		t_e = t_is_add ? ({3'd0, t_big_e} + 14'd1) :
		      t_is_mul ? ({3'd0, t_ea_eff} + {3'd0, t_eb_eff} - 14'd1022) :
		      t_is_cvtq ? 14'd1086 :
		      {3'd0, t_eb_eff};
		t_sign = t_is_add ? t_big_sign :
			 t_is_mul ? (t_sa ^ t_sb) :
			 t_sb;

		/* special operands */
		t_spec = 1'b0;
		t_spec_val = 64'd0;
		if(t_is_add)
		begin
			if(t_a_nan | t_b_nan)
			begin
				t_spec = 1'b1;
				t_spec_val = (t_a_nan ? a : b) | QNAN_BIT;
			end
			else if(t_a_inf & t_b_inf & (t_sa != t_sb_eff))
			begin
				t_spec = 1'b1;
				t_spec_val = DEF_NAN;
			end
			else if(t_a_inf)
			begin
				t_spec = 1'b1;
				t_spec_val = {t_sa, 11'h7ff, 52'd0};
			end
			else if(t_b_inf)
			begin
				t_spec = 1'b1;
				t_spec_val = {t_sb_eff, 11'h7ff, 52'd0};
			end
		end
		else if(t_is_mul)
		begin
			if(t_a_nan | t_b_nan)
			begin
				t_spec = 1'b1;
				t_spec_val = (t_a_nan ? a : b) | QNAN_BIT;
			end
			else if((t_a_inf & t_b_zero) | (t_a_zero & t_b_inf))
			begin
				t_spec = 1'b1;
				t_spec_val = DEF_NAN;
			end
			else if(t_a_inf | t_b_inf)
			begin
				t_spec = 1'b1;
				t_spec_val = {t_sa ^ t_sb, 11'h7ff, 52'd0};
			end
		end
		else if(t_is_cvtts)
		begin
			if(t_b_nan)
			begin
				t_spec = 1'b1;
				t_spec_val = b | QNAN_BIT;
			end
			else if(t_b_inf)
			begin
				t_spec = 1'b1;
				t_spec_val = b;
			end
		end
		/* S NaN : f64->f32->f64 drops frac<28:0> (inf / default NaN have none) */
		if(t_is_s)
		begin
			t_spec_val[28:0] = 29'd0;
		end

		/* cvttq : |b| >= 2^63, inf, NaN all give 0x8000000000000000.
		 * 21264 : NaN / inf give 0 (INV); out of range (not -2^63
		 * itself) wraps to the low 64 bits (IOV, INE) - the left shift
		 * then runs to 64 (all shifted out) */
		t_q_ovf = (t_eb >= 11'd1086);
		t_q_naninf = (t_eb == 11'h7ff);
		t_q_oor = t_q_ovf & (b != 64'hc3e0000000000000);
		t_q_left = (t_eb >= 11'd1075);
		t_q_rsh = 11'd1075 - t_eb_eff;
		t_q_sh = t_q_left ? (((t_eb - 11'd1075) > 11'd64) ? 7'd64 : 7'(t_eb - 11'd1075)) :
			 (t_q_rsh > 11'd64) ? 7'd64 : t_q_rsh[6:0];

		/* INV (softfloat invalid) for the special cases : a signalling
		 * NaN operand (quiet bit <51> clear; S operands are LDS maps, so
		 * the single quiet bit is <51> too), inf - inf, 0 * inf */
		t_a_snan = t_a_nan & !a[51];
		t_b_snan = t_b_nan & !b[51];
		t_inv = t_is_add ? (t_a_snan | t_b_snan | (t_a_inf & t_b_inf & (t_sa != t_sb_eff))) :
			t_is_mul ? (t_a_snan | t_b_snan | (t_a_inf & t_b_zero) | (t_a_zero & t_b_inf)) :
			t_is_cvtts ? t_b_snan :
			t_is_cvttq ? t_q_naninf :
			1'b0;
	end // always_comb

	logic r_s1_is_s;
	logic r_s1_is_add;
	logic r_s1_is_mul;
	logic r_s1_is_cvttq;
	logic [1:0] r_s1_rm;
	logic r_s1_eff_sub;
	logic r_s1_zero_sign;
	logic [63:0] r_s1_x;
	logic [63:0] r_s1_aln;
	logic [13:0] r_s1_e;
	logic r_s1_sign;
	logic r_s1_spec;
	logic [63:0] r_s1_spec_val;
	logic [105:0] r_s1_prod;
	logic r_s1_q_ovf;
	logic r_s1_q_left;
	logic [6:0] r_s1_q_sh;
	logic r_s1_ev6;
	logic r_s1_unm;
	logic r_s1_inv;
	logic r_s1_q_naninf;
	logic r_s1_q_oor;

	always_ff @(posedge clk)
	begin
		if(go)
		begin
			r_s1_is_s <= t_is_s;
			r_s1_is_add <= t_is_add;
			r_s1_is_mul <= t_is_mul;
			r_s1_is_cvttq <= t_is_cvttq;
			r_s1_rm <= rm;
			r_s1_eff_sub <= t_is_add & (t_sa ^ t_sb_eff);
			r_s1_zero_sign <= t_zero_sign;
			r_s1_x <= t_x;
			r_s1_aln <= t_aln;
			r_s1_e <= t_e;
			r_s1_sign <= t_sign;
			r_s1_spec <= t_spec;
			r_s1_spec_val <= t_spec_val;
			r_s1_prod <= t_prod;
			r_s1_q_ovf <= t_q_ovf;
			r_s1_q_left <= t_q_left;
			r_s1_q_sh <= t_q_sh;
			r_s1_ev6 <= ev6;
			r_s1_unm <= t_unm;
			r_s1_inv <= t_inv;
			r_s1_q_naninf <= t_q_naninf;
			r_s1_q_oor <= t_q_oor;
		end
	end // always_ff

	/* ---- S1 ---- */
	logic [63:0] t_sum;
	logic t_sign1;
	logic [52:0] t_q_sig;
	logic [63:0] t_q_mag;
	logic t_q_rb;
	logic t_q_sb;
	logic [52:0] t_q_mask;

	always_comb
	begin
		t_sum = r_s1_eff_sub ? (r_s1_x - r_s1_aln) : (r_s1_x + r_s1_aln);
		/* exact zero sum : sign from the IEEE zero rule */
		t_sign1 = (r_s1_is_add & (t_sum == 64'd0)) ? r_s1_zero_sign : r_s1_sign;

		/* cvttq : integer part + round bit + sticky */
		t_q_sig = r_s1_x[63:11];
		t_q_mask = 53'd0;
		for(int i = 0; i < 53; i = i + 1)
		begin
			t_q_mask[i] = (7'(i) + 7'd1) < r_s1_q_sh;
		end
		if(r_s1_q_left)
		begin
			t_q_mag = {11'd0, t_q_sig} << r_s1_q_sh;
			t_q_rb = 1'b0;
			t_q_sb = 1'b0;
		end
		else
		begin
			t_q_mag = {11'd0, t_q_sig >> r_s1_q_sh};
			t_q_rb = (r_s1_q_sh != 7'd0) & (r_s1_q_sh <= 7'd53) & t_q_sig[6'(r_s1_q_sh - 7'd1)];
			t_q_sb = |(t_q_sig & t_q_mask);
		end
	end // always_comb

	logic r_s2_is_s;
	logic r_s2_is_mul;
	logic r_s2_is_cvttq;
	logic [1:0] r_s2_rm;
	logic [63:0] r_s2_sum;
	logic [105:0] r_s2_prod;
	logic [13:0] r_s2_e;
	logic r_s2_sign;
	logic r_s2_spec;
	logic [63:0] r_s2_spec_val;
	logic r_s2_q_ovf;
	logic [63:0] r_s2_q_mag;
	logic r_s2_q_rb;
	logic r_s2_q_sb;
	logic r_s2_ev6;
	logic r_s2_unm;
	logic r_s2_inv;
	logic r_s2_q_naninf;
	logic r_s2_q_oor;

	always_ff @(posedge clk)
	begin
		r_s2_ev6 <= r_s1_ev6;
		r_s2_unm <= r_s1_unm;
		r_s2_inv <= r_s1_inv;
		r_s2_q_naninf <= r_s1_q_naninf;
		r_s2_q_oor <= r_s1_q_oor;
		r_s2_is_s <= r_s1_is_s;
		r_s2_is_mul <= r_s1_is_mul;
		r_s2_is_cvttq <= r_s1_is_cvttq;
		r_s2_rm <= r_s1_rm;
		r_s2_sum <= t_sum;
		r_s2_prod <= r_s1_prod;
		r_s2_e <= r_s1_e;
		r_s2_sign <= t_sign1;
		r_s2_spec <= r_s1_spec;
		r_s2_spec_val <= r_s1_spec_val;
		r_s2_q_ovf <= r_s1_q_ovf;
		r_s2_q_mag <= t_q_mag;
		r_s2_q_rb <= t_q_rb;
		r_s2_q_sb <= t_q_sb;
	end // always_ff

	/* ---- S2 ---- */
	logic [105:0] t_mraw;
	logic [63:0] t_nm;
	logic t_nst;
	logic [13:0] t_ne;
	logic t_q_inc;
	logic t_q_sign2;

	always_comb
	begin
		t_mraw = r_s2_is_mul ? r_s2_prod : {r_s2_sum, 42'd0};
		/* cvttq sign rides in r_s2_sign (t_sign = sign of b) */
		t_q_sign2 = r_s2_sign;
		t_q_inc = (r_s2_rm == FRM_NEAR) ? (r_s2_q_rb & (r_s2_q_sb | r_s2_q_mag[0])) :
			  (r_s2_rm == FRM_PLUS) ? (!t_q_sign2 & (r_s2_q_rb | r_s2_q_sb)) :
			  (r_s2_rm == FRM_MINUS) ? (t_q_sign2 & (r_s2_q_rb | r_s2_q_sb)) :
			  1'b0;
	end // always_comb

	alpha_fp_norm #(.W(106)) u_norm (
		.is_s(r_s2_is_s),
		.m_in(t_mraw),
		.e_in(r_s2_e),
		.m_out(t_nm),
		.st_out(t_nst),
		.e_out(t_ne)
	);

	logic r_s3_is_s;
	logic r_s3_is_cvttq;
	logic [1:0] r_s3_rm;
	logic r_s3_sign;
	logic r_s3_spec;
	logic [63:0] r_s3_spec_val;
	logic [63:0] r_s3_nm;
	logic r_s3_nst;
	logic [13:0] r_s3_ne;
	logic r_s3_q_ovf;
	logic [63:0] r_s3_q_val;
	logic r_s3_ev6;
	logic r_s3_unm;
	logic r_s3_inv;
	logic r_s3_q_naninf;
	logic r_s3_q_oor;
	logic r_s3_q_ine;

	always_ff @(posedge clk)
	begin
		r_s3_ev6 <= r_s2_ev6;
		r_s3_unm <= r_s2_unm;
		r_s3_inv <= r_s2_inv;
		r_s3_q_naninf <= r_s2_q_naninf;
		r_s3_q_oor <= r_s2_q_oor;
		r_s3_q_ine <= r_s2_q_rb | r_s2_q_sb;
		r_s3_is_s <= r_s2_is_s;
		r_s3_is_cvttq <= r_s2_is_cvttq;
		r_s3_rm <= r_s2_rm;
		r_s3_sign <= r_s2_sign;
		r_s3_spec <= r_s2_spec;
		r_s3_spec_val <= r_s2_spec_val;
		r_s3_nm <= t_nm;
		r_s3_nst <= t_nst;
		r_s3_ne <= t_ne;
		r_s3_q_ovf <= r_s2_q_ovf;
		r_s3_q_val <= r_s2_q_mag + {63'd0, t_q_inc};
	end // always_ff

	/* ---- S3 ---- */
	logic [63:0] t_rnd;
	logic [63:0] t_q_res;
	logic [63:0] t_y;
	logic t_r_ine;
	logic t_r_ovf;
	logic t_r_unf;
	logic t_r_den;
	logic t_flush;
	logic [5:0] t_fx;

	alpha_fp_round u_round (
		.is_s(r_s3_is_s),
		.rm(r_s3_rm),
		.sign(r_s3_sign),
		.e_in(r_s3_ne),
		.m_in(r_s3_nm),
		.st_in(r_s3_nst),
		.y(t_rnd),
		.ine(t_r_ine),
		.ovf(t_r_ovf),
		.unf(t_r_unf),
		.den(t_r_den)
	);

	always_comb
	begin
		t_q_res = (r_s3_ev6 & r_s3_q_naninf) ? 64'd0 :
			  (r_s3_q_ovf & !r_s3_ev6) ? 64'h8000000000000000 :
			  r_s3_sign ? (64'd0 - r_s3_q_val) :
			  r_s3_q_val;
		/* 21264 : underflow (or an exact denormal) gives a signed zero */
		t_flush = r_s3_ev6 & (t_r_unf | t_r_den);
		t_y = r_s3_is_cvttq ? t_q_res :
		      r_s3_spec ? r_s3_spec_val :
		      t_flush ? {r_s3_sign, 63'd0} :
		      t_rnd;
		/* {IOV, INE, UNF, OVF, DZE, INV} */
		t_fx = r_s3_is_cvttq ? (r_s3_q_naninf ? 6'b000001 :
					r_s3_q_oor ? 6'b110000 :
					{1'b0, r_s3_q_ine, 4'b0000}) :
		       r_s3_spec ? {5'd0, r_s3_inv} :
		       {1'b0, t_r_ine, t_r_unf | t_r_den, t_r_ovf, 2'b00};
	end // always_comb

	logic [63:0] r_y;
	logic [5:0] r_fx;
	logic r_fx_unm;
	always_ff @(posedge clk)
	begin
		r_y <= t_y;
		r_fx <= t_fx;
		r_fx_unm <= r_s3_unm;
	end // always_ff

	assign y = r_y;
	assign fx = r_fx;
	assign fx_unm = r_fx_unm;
endmodule // alpha_fpu

/* iterative divide / square root, fixed latency FDIV_LAT (60) :
 *   start at cycle t (op/rm/a/b sampled) -> done pulses and y is valid
 *   during cycle t+FDIV_LAT.  busy is high t+1 .. t+FDIV_LAT-1 ; a new
 *   start is accepted in the done cycle (or any cycle busy is low).
 *   r_cnt 0       : unpack, normalize denormal operands, specials
 *   r_cnt 1..56   : radix-2 restoring recurrence, 56 quotient/root bits
 *   r_cnt 57      : normalize (+ denormalize with sticky)
 *   r_cnt 58      : round + pack -> r_y
 *   r_cnt LAST    : done */
module alpha_fdiv(clk, reset, start, op, rm, ev6, dnz, a, b, y, fx, fx_unm, busy, done);
	input logic clk;
	input logic reset;
	input logic start;
	input logic [1:0] op;
	input logic [1:0] rm;
	/* the 21264 rules, as alpha_fpu (sampled with start) */
	input logic ev6;
	input logic dnz;
	input logic [63:0] a;
	input logic [63:0] b;
	output logic [63:0] y;
	/* {IOV, INE, UNF, OVF, DZE, INV}, valid with y */
	output logic [5:0] fx;
	output logic fx_unm;
	output logic busy;
	output logic done;

	localparam ITERS = 56;
	localparam LAST = FDIV_LAT - 1;
	localparam QNAN_BIT = 64'h0008000000000000;
	localparam DEF_NAN = 64'hfff8000000000000;

	logic r_busy;
	logic [6:0] r_cnt;
	logic [1:0] r_op;
	logic [1:0] r_rm;
	logic [63:0] r_a;
	logic [63:0] r_b;
	logic r_sign;
	logic [13:0] r_e;
	logic r_spec;
	logic [63:0] r_spec_val;
	logic [52:0] r_mb;
	logic [59:0] r_rem;
	logic [55:0] r_q;
	logic [111:0] r_rad;
	logic [63:0] r_nm;
	logic r_nst;
	logic [13:0] r_ne;
	logic [63:0] r_y;
	logic r_ev6;
	logic r_unm;
	logic r_inv;
	logic r_dze;
	logic [5:0] r_fx;

	logic n_busy;
	logic [6:0] n_cnt;
	logic [1:0] n_op;
	logic [1:0] n_rm;
	logic [63:0] n_a;
	logic [63:0] n_b;
	logic n_sign;
	logic [13:0] n_e;
	logic n_spec;
	logic [63:0] n_spec_val;
	logic [52:0] n_mb;
	logic [59:0] n_rem;
	logic [55:0] n_q;
	logic [111:0] n_rad;
	logic [63:0] n_nm;
	logic n_nst;
	logic [13:0] n_ne;
	logic [63:0] n_y;
	logic n_ev6;
	logic n_unm;
	logic n_inv;
	logic n_dze;
	logic [5:0] n_fx;

	logic t_is_s;
	logic t_is_sqrt;
	logic t_sa;
	logic t_sb;
	logic [10:0] t_ea;
	logic [10:0] t_eb;
	logic [52:0] t_siga;
	logic [52:0] t_sigb;
	logic [6:0] t_lza;
	logic [6:0] t_lzb;
	logic [52:0] t_ma;
	logic [52:0] t_mb;
	logic [13:0] t_ea_n;
	logic [13:0] t_eb_n;
	logic [13:0] t_u;
	/* verilator lint_off UNUSED */
	logic [13:0] t_uh;		// even by construction, bit 0 unused
	/* verilator lint_on UNUSED */
	logic t_a_nan;
	logic t_b_nan;
	logic t_a_inf;
	logic t_b_inf;
	logic t_a_zero;
	logic t_b_zero;
	logic t_spec;
	logic [63:0] t_spec_val;
	logic [59:0] t_dd;
	logic [59:0] t_r2;
	logic [59:0] t_sd;
	logic t_qb;
	logic [63:0] t_nm;
	logic t_nst;
	logic [13:0] t_ne;
	logic [63:0] t_rnd;
	logic t_r_ine;
	logic t_r_ovf;
	logic t_r_unf;
	logic t_r_den;
	logic t_inv;
	logic t_dze;
	logic t_flush;
	logic t_a_den;
	logic t_b_den;
	logic t_uses_a;

	alpha_fp_norm #(.W(66)) u_norm (
		.is_s(r_op[0]),
		.m_in({r_q, r_rem != 60'd0, 9'd0}),
		.e_in(r_e),
		.m_out(t_nm),
		.st_out(t_nst),
		.e_out(t_ne)
	);

	alpha_fp_round u_round (
		.is_s(r_op[0]),
		.rm(r_rm),
		.sign(r_sign),
		.e_in(r_ne),
		.m_in(r_nm),
		.st_in(r_nst),
		.y(t_rnd),
		.ine(t_r_ine),
		.ovf(t_r_ovf),
		.unf(t_r_unf),
		.den(t_r_den)
	);

	always_comb
	begin
		n_busy = r_busy;
		n_ev6 = r_ev6;
		n_unm = r_unm;
		n_inv = r_inv;
		n_dze = r_dze;
		n_fx = r_fx;
		t_flush = 1'b0;
		n_cnt = r_cnt;
		n_op = r_op;
		n_rm = r_rm;
		n_a = r_a;
		n_b = r_b;
		n_sign = r_sign;
		n_e = r_e;
		n_spec = r_spec;
		n_spec_val = r_spec_val;
		n_mb = r_mb;
		n_rem = r_rem;
		n_q = r_q;
		n_rad = r_rad;
		n_nm = r_nm;
		n_nst = r_nst;
		n_ne = r_ne;
		n_y = r_y;

		/* ---- unpack (used at r_cnt == 0) ---- */
		t_is_s = r_op[0];
		t_is_sqrt = r_op[1];
		t_sa = r_a[63];
		t_sb = r_b[63];
		t_ea = r_a[62:52];
		t_eb = r_b[62:52];
		t_siga = {t_ea != 11'd0, r_a[51:0]};
		t_sigb = {t_eb != 11'd0, r_b[51:0]};
		t_lza = fp_lzc64({t_siga, 11'd0});
		t_lzb = fp_lzc64({t_sigb, 11'd0});
		t_ma = t_siga << t_lza;
		t_mb = t_sigb << t_lzb;
		/* normalized biased exponents (<= 0 for denormals) */
		/* exponent-0 S operands (divs/sqrts) sit at the single emin, 897 */
		t_ea_n = ((t_ea == 11'd0) ? (t_is_s ? 14'd897 : 14'd1) : {3'd0, t_ea}) - {7'd0, t_lza};
		t_eb_n = ((t_eb == 11'd0) ? (t_is_s ? 14'd897 : 14'd1) : {3'd0, t_eb}) - {7'd0, t_lzb};
		t_u = t_eb_n - 14'd1023;
		t_uh = t_u - {13'd0, t_u[0]};
		t_a_nan = (t_ea == 11'h7ff) & (r_a[51:0] != 52'd0);
		t_b_nan = (t_eb == 11'h7ff) & (r_b[51:0] != 52'd0);
		t_a_inf = (t_ea == 11'h7ff) & (r_a[51:0] == 52'd0);
		t_b_inf = (t_eb == 11'h7ff) & (r_b[51:0] == 52'd0);
		t_a_zero = (r_a[62:0] == 63'd0);
		t_b_zero = (r_b[62:0] == 63'd0);

		t_spec = 1'b0;
		t_spec_val = 64'd0;
		if(t_is_sqrt)
		begin
			if(t_b_nan)
			begin
				t_spec = 1'b1;
				t_spec_val = r_b | QNAN_BIT;
			end
			else if(t_b_zero | (t_b_inf & !t_sb))
			begin
				t_spec = 1'b1;
				t_spec_val = r_b;
			end
			else if(t_sb)
			begin
				t_spec = 1'b1;
				t_spec_val = DEF_NAN;
			end
		end
		else
		begin
			if(t_a_nan | t_b_nan)
			begin
				t_spec = 1'b1;
				t_spec_val = (t_a_nan ? r_a : r_b) | QNAN_BIT;
			end
			else if(t_a_inf)
			begin
				t_spec = 1'b1;
				t_spec_val = t_b_inf ? DEF_NAN : {t_sa ^ t_sb, 11'h7ff, 52'd0};
			end
			else if(t_b_inf)
			begin
				t_spec = 1'b1;
				t_spec_val = {t_sa ^ t_sb, 63'd0};
			end
			else if(t_b_zero)
			begin
				t_spec = 1'b1;
				t_spec_val = t_a_zero ? DEF_NAN : {t_sa ^ t_sb, 11'h7ff, 52'd0};
			end
			else if(t_a_zero)
			begin
				t_spec = 1'b1;
				t_spec_val = {t_sa ^ t_sb, 63'd0};
			end
		end
		if(t_is_s)
		begin
			t_spec_val[28:0] = 29'd0;
		end
		/* INV : a signalling NaN (quiet bit <51> clear), a negative
		 * non-zero radicand, 0 / 0, inf / inf; DZE : finite non-zero / 0 */
		t_inv = t_is_sqrt ? ((t_b_nan & !r_b[51]) | (!t_b_nan & t_sb & !t_b_zero)) :
			((t_a_nan & !r_a[51]) | (t_b_nan & !r_b[51]) |
			 (t_a_inf & t_b_inf) | (t_a_zero & t_b_zero));
		t_dze = !t_is_sqrt & t_b_zero & !t_a_zero & !t_a_nan & !t_a_inf;

		/* ---- recurrence step ---- */
		/* divide : rem < 2*mb, q bit = rem >= mb */
		t_dd = r_rem - {7'd0, r_mb};
		/* sqrt : rem' = 4*rem + next 2 radicand bits - (4*root + 1) */
		t_r2 = {r_rem[57:0], r_rad[111:110]};
		t_sd = t_r2 - {2'd0, r_q, 2'b01};
		t_qb = t_is_sqrt ? !t_sd[59] : !t_dd[59];

		if(r_busy)
		begin
			n_cnt = r_cnt + 7'd1;
			if(r_cnt == 7'(LAST))
			begin
				n_busy = 1'b0;
			end
			if(r_cnt == 7'd0)
			begin
				n_spec = t_spec;
				n_spec_val = t_spec_val;
				n_inv = t_inv;
				n_dze = t_dze;
				n_q = 56'd0;
				n_mb = t_mb;
				if(t_is_sqrt)
				begin
					n_sign = 1'b0;
					n_e = {t_uh[13], t_uh[13:1]} + 14'd1023;
					n_rem = 60'd0;
					n_rad = t_u[0] ? {t_mb, 59'd0} : {1'b0, t_mb, 58'd0};
				end
				else
				begin
					n_sign = t_sa ^ t_sb;
					n_e = t_ea_n - t_eb_n + 14'd1023;
					n_rem = {7'd0, t_ma};
					n_rad = 112'd0;
				end
			end
			else if(r_cnt <= 7'(ITERS))
			begin
				n_q = {r_q[54:0], t_qb};
				if(t_is_sqrt)
				begin
					n_rem = t_qb ? t_sd : t_r2;
					n_rad = r_rad << 2;
				end
				else
				begin
					n_rem = (t_qb ? t_dd : r_rem) << 1;
				end
			end
			else if(r_cnt == 7'(ITERS + 1))
			begin
				n_nm = t_nm;
				n_nst = t_nst;
				n_ne = t_ne;
			end
			else if(r_cnt == 7'(ITERS + 2))
			begin
				/* 21264 : underflow (or an exact denormal) gives a signed zero */
				t_flush = r_ev6 & (t_r_unf | t_r_den);
				n_y = r_spec ? r_spec_val :
				      t_flush ? {r_sign, 63'd0} :
				      t_rnd;
				n_fx = r_spec ? {4'd0, r_dze, r_inv} :
				       {1'b0, t_r_ine, t_r_unf | t_r_den, t_r_ovf, 2'b00};
			end
		end

		/* 21264 operand check (alpha_interp ev6_fp_input) : sqrt reads
		 * only Fb; a denormal reads as zero (dnz) or traps INV unmaskably */
		t_a_den = (a[62:52] == 11'd0) & (a[51:0] != 52'd0);
		t_b_den = (b[62:52] == 11'd0) & (b[51:0] != 52'd0);
		t_uses_a = !op[1];
		if(start)
		begin
			n_busy = 1'b1;
			n_cnt = 7'd0;
			n_op = op;
			n_rm = rm;
			n_a = (ev6 & dnz & t_uses_a & t_a_den) ? {a[63], 63'd0} : a;
			n_b = (ev6 & dnz & t_b_den) ? {b[63], 63'd0} : b;
			n_ev6 = ev6;
			n_unm = ev6 & !dnz & ((t_uses_a & t_a_den) | t_b_den);
		end
	end // always_comb

	always_ff @(posedge clk)
	begin
		if(reset)
		begin
			r_busy <= 1'b0;
			r_cnt <= 7'd0;
		end
		else
		begin
			r_busy <= n_busy;
			r_cnt <= n_cnt;
		end
	end // always_ff

	always_ff @(posedge clk)
	begin
		r_op <= n_op;
		r_rm <= n_rm;
		r_a <= n_a;
		r_b <= n_b;
		r_sign <= n_sign;
		r_e <= n_e;
		r_spec <= n_spec;
		r_spec_val <= n_spec_val;
		r_mb <= n_mb;
		r_rem <= n_rem;
		r_q <= n_q;
		r_rad <= n_rad;
		r_nm <= n_nm;
		r_nst <= n_nst;
		r_ne <= n_ne;
		r_y <= n_y;
		r_ev6 <= n_ev6;
		r_unm <= n_unm;
		r_inv <= n_inv;
		r_dze <= n_dze;
		r_fx <= n_fx;
	end // always_ff

	assign y = r_y;
	assign fx = r_fx;
	assign fx_unm = r_unm;
	assign done = r_busy & (r_cnt == 7'(LAST));
	assign busy = r_busy & !done;
endmodule // alpha_fdiv
