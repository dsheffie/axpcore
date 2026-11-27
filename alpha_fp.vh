`ifndef __alpha_fp_vh__
`define __alpha_fp_vh__

/* alpha IEEE FP : shared constants + combinational helpers.
 *
 * golden model = the ISS (alpha_interp.cc) on Berkeley SoftFloat with
 * the 8086-SSE specialization :
 *   default NaN      : f64 0xFFF8000000000000, f32 0xFFC00000
 *   2-operand NaN    : A is NaN ? quiet(A) : quiet(B)   (quiet = set msb of frac)
 *   f64<->f32 NaN    : sign kept, frac truncated / zero-extended, quieted
 *
 * register format : T = the double; S = the single's value held as a
 * double (f32_to_f64 on the way in, f64_to_f32 on the way out).
 *
 * everything here lives at compilation-unit scope (same idiom as
 * uop.vh) so any .sv can `include it at the top of the file. */

/* verilator lint_off UNUSED */
/* (shared header : not every includer uses every constant / bit) */

localparam FP_LAT = 4;		// alpha_fpu : go at t -> y valid during t+4
localparam FDIV_LAT = 60;	// alpha_fdiv : start at t -> done/y at t+60 (>= 60)

/* alpha_fpu op (4 bits) ; bit 2 set = S precision arithmetic */
localparam FOP_ADDT = 4'd0;
localparam FOP_SUBT = 4'd1;
localparam FOP_MULT = 4'd2;
localparam FOP_ADDS = 4'd4;
localparam FOP_SUBS = 4'd5;
localparam FOP_MULS = 4'd6;
localparam FOP_CVTTS = 4'd8;
localparam FOP_CVTTQ = 4'd9;
localparam FOP_CVTQT = 4'd10;
localparam FOP_CVTQS = 4'd11;

/* alpha_fdiv op (2 bits) ; bit 0 = S, bit 1 = sqrt */
localparam FDOP_DIVT = 2'd0;
localparam FDOP_DIVS = 2'd1;
localparam FDOP_SQRTT = 2'd2;
localparam FDOP_SQRTS = 2'd3;

/* resolved rounding mode */
localparam FRM_CHOP = 2'd0;	// round_minMag
localparam FRM_MINUS = 2'd1;	// round_min
localparam FRM_NEAR = 2'd2;	// round_near_even
localparam FRM_PLUS = 2'd3;	// round_max

/* leading zeros of a byte : 0..8 */
function automatic logic [3:0] fp_lz8(input logic [7:0] x);
	fp_lz8 = x[7] ? 4'd0 :
		 x[6] ? 4'd1 :
		 x[5] ? 4'd2 :
		 x[4] ? 4'd3 :
		 x[3] ? 4'd4 :
		 x[2] ? 4'd5 :
		 x[1] ? 4'd6 :
		 x[0] ? 4'd7 :
		 4'd8;
endfunction // fp_lz8

/* leading zeros of 64 bits : 0..64 (byte lzc, then first nonzero byte) */
function automatic logic [6:0] fp_lzc64(input logic [63:0] x);
	logic [3:0] t_lz;
	fp_lzc64 = 7'd64;
	for(int j = 0; j < 8; j = j + 1)
	begin
		t_lz = fp_lz8(x[(8*j) +: 8]);
		if(t_lz != 4'd8)
		begin
			fp_lzc64 = {1'b0, 3'(7 - j), t_lz[2:0]};
		end
	end
endfunction // fp_lzc64

/* leading zeros of 128 bits : 0..128 */
function automatic logic [7:0] fp_lzc128(input logic [127:0] x);
	logic [6:0] t_hi;
	logic [6:0] t_lo;
	t_hi = fp_lzc64(x[127:64]);
	t_lo = fp_lzc64(x[63:0]);
	fp_lzc128 = t_hi[6] ? (8'd64 + {1'b0, t_lo}) : {1'b0, t_hi};
endfunction // fp_lzc128

function automatic logic fp_is_nan(input logic [63:0] r);
	fp_is_nan = (r[62:52] == 11'h7ff) && (r[51:0] != 52'd0);
endfunction // fp_is_nan

/* ISS fp_is_zero : +0 / -0 bit test (FCMOVEQ/NE, FB*) */
function automatic logic fp_is_zero(input logic [63:0] r);
	fp_is_zero = (r[62:0] == 63'd0);
endfunction // fp_is_zero

/* f64_eq : false on any NaN, +0 == -0 */
function automatic logic fp_cmp_eq(input logic [63:0] a, input logic [63:0] b);
	logic [63:0] t_or;
	t_or = a | b;
	fp_cmp_eq = !fp_is_nan(a) && !fp_is_nan(b) && ((a == b) || (t_or[62:0] == 63'd0));
endfunction // fp_cmp_eq

/* f64_lt : false on any NaN */
function automatic logic fp_cmp_lt(input logic [63:0] a, input logic [63:0] b);
	logic [63:0] t_or;
	t_or = a | b;
	if(fp_is_nan(a) || fp_is_nan(b))
	begin
		fp_cmp_lt = 1'b0;
	end
	else if(a[63] != b[63])
	begin
		fp_cmp_lt = a[63] && (t_or[62:0] != 63'd0);
	end
	else
	begin
		fp_cmp_lt = (a != b) && (a[63] ^ (a[62:0] < b[62:0]));
	end
endfunction // fp_cmp_lt

/* f64_le : false on any NaN */
function automatic logic fp_cmp_le(input logic [63:0] a, input logic [63:0] b);
	logic [63:0] t_or;
	t_or = a | b;
	if(fp_is_nan(a) || fp_is_nan(b))
	begin
		fp_cmp_le = 1'b0;
	end
	else if(a[63] != b[63])
	begin
		fp_cmp_le = a[63] || (t_or[62:0] == 63'd0);
	end
	else
	begin
		fp_cmp_le = (a == b) || (a[63] ^ (a[62:0] < b[62:0]));
	end
endfunction // fp_cmp_le

/* cmptun : either operand NaN */
function automatic logic fp_cmp_un(input logic [63:0] a, input logic [63:0] b);
	fp_cmp_un = fp_is_nan(a) || fp_is_nan(b);
endfunction // fp_cmp_un

/* f32_to_f64 (LDS / ITOFS / S results) : exact.  single denormals
 * normalize into double normals ; a NaN keeps sign + payload and is
 * quieted (an sNaN comes back as a qNaN, exactly like softfloat). */
function automatic logic [63:0] fp_lds_expand(input logic [31:0] m);
	logic [6:0] t_lz;
	logic [22:0] t_f;
	fp_lds_expand = {m[31], 63'd0};
	t_lz = fp_lzc64({m[22:0], 41'd0});
	t_f = m[22:0] << (t_lz + 7'd1);
	if(m[30:23] == 8'hff)
	begin
		if(m[22:0] == 23'd0)
		begin
			fp_lds_expand = {m[31], 11'h7ff, 52'd0};
		end
		else
		begin
			fp_lds_expand = {m[31], 11'h7ff, 1'b1, m[21:0], 29'd0};
		end
	end
	else if(m[30:23] == 8'd0)
	begin
		if(m[22:0] != 23'd0)
		begin
			/* value = 2^(22-lz-149) * 1.f -> biased exp 896 - lz */
			fp_lds_expand = {m[31], 11'd896 - {4'd0, t_lz}, t_f, 29'd0};
		end
	end
	else
	begin
		fp_lds_expand = {m[31], {3'd0, m[30:23]} + 11'd896, m[22:0], 29'd0};
	end
endfunction // fp_lds_expand

/* f64_to_f32 (STS / FTOIS) for VALID-S register values : exact, incl.
 * producing single denormals ; NaN keeps sign + frac<51:29>, quieted.
 * non-S inputs (not exactly representable) are TRUNCATED : low frac
 * bits dropped, |x| >= 2^128 -> +-inf, |x| < 2^-149 -> +-0.  (the ISS
 * would round those with whatever softfloat_roundingMode was last.) */
function automatic logic [31:0] fp_sts_narrow(input logic [63:0] r);
	logic [10:0] t_e;
	logic [10:0] t_dsh;
	logic [23:0] t_dn;
	t_e = r[62:52];
	t_dsh = 11'd897 - t_e;
	t_dn = {1'b1, r[51:29]} >> t_dsh[4:0];
	fp_sts_narrow = {r[63], 31'd0};
	if(t_e == 11'h7ff)
	begin
		if(r[51:0] == 52'd0)
		begin
			fp_sts_narrow = {r[63], 8'hff, 23'd0};
		end
		else
		begin
			fp_sts_narrow = {r[63], 8'hff, 1'b1, r[50:29]};
		end
	end
	else if(t_e > 11'd1150)
	begin
		fp_sts_narrow = {r[63], 8'hff, 23'd0};
	end
	else if(t_e >= 11'd897)
	begin
		fp_sts_narrow = {r[63], 8'(t_e - 11'd896), r[51:29]};
	end
	else if(t_e >= 11'd874)
	begin
		fp_sts_narrow = {r[63], 8'd0, t_dn[22:0]};
	end
endfunction // fp_sts_narrow

/* FP branches (ISS opcodes 0x31..0x37) : pure sign / zero bit tests,
 * a NaN is just its sign bit here. */
function automatic logic fp_fbeq(input logic [63:0] r);
	fp_fbeq = fp_is_zero(r);
endfunction // fp_fbeq

function automatic logic fp_fbne(input logic [63:0] r);
	fp_fbne = !fp_is_zero(r);
endfunction // fp_fbne

function automatic logic fp_fblt(input logic [63:0] r);
	fp_fblt = r[63] && !fp_is_zero(r);
endfunction // fp_fblt

function automatic logic fp_fble(input logic [63:0] r);
	fp_fble = r[63] || fp_is_zero(r);
endfunction // fp_fble

function automatic logic fp_fbge(input logic [63:0] r);
	fp_fbge = !r[63] || fp_is_zero(r);
endfunction // fp_fbge

function automatic logic fp_fbgt(input logic [63:0] r);
	fp_fbgt = !r[63] && !fp_is_zero(r);
endfunction // fp_fbgt

/* FCMOVxx (ISS 0x17) : eq/ne are the bit test, lt/ge/le/gt are
 * f64_lt(fa,0) / f64_le(fa,0) -- so a NaN is never lt/le, and is
 * therefore ALWAYS ge/gt (differs from fblt/fbge for -NaN). */
function automatic logic fp_fcmoveq(input logic [63:0] r);
	fp_fcmoveq = fp_is_zero(r);
endfunction // fp_fcmoveq

function automatic logic fp_fcmovne(input logic [63:0] r);
	fp_fcmovne = !fp_is_zero(r);
endfunction // fp_fcmovne

function automatic logic fp_fcmovlt(input logic [63:0] r);
	fp_fcmovlt = fp_cmp_lt(r, 64'd0);
endfunction // fp_fcmovlt

function automatic logic fp_fcmovge(input logic [63:0] r);
	fp_fcmovge = !fp_cmp_lt(r, 64'd0);
endfunction // fp_fcmovge

function automatic logic fp_fcmovle(input logic [63:0] r);
	fp_fcmovle = fp_cmp_le(r, 64'd0);
endfunction // fp_fcmovle

function automatic logic fp_fcmovgt(input logic [63:0] r);
	fp_fcmovgt = !fp_cmp_le(r, 64'd0);
endfunction // fp_fcmovgt

/* verilator lint_on UNUSED */
`endif
