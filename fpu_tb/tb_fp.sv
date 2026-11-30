`include "alpha_fp.vh"

/* test wrapper : one pipelined alpha_fpu, NDIV alpha_fdiv instances
 * (run in parallel to speed up the sweep) and the combinational
 * helper functions from alpha_fp.vh. */
module tb_fp(clk, reset,
	     ev6, dnz,
	     fpu_go, fpu_op, fpu_rm, fpu_a, fpu_b, fpu_y, fpu_fx, fpu_unm,
	     div_start, div_op, div_rm, div_a, div_b, div_y, div_fx, div_unm, div_busy, div_done,
	     fn_a, fn_b, fn_m, fn_cmp, fn_lds, fn_sts, fn_pred);
	localparam NDIV = 4;
	input logic clk;
	input logic reset;
	input logic ev6;
	input logic dnz;
	input logic fpu_go;
	input logic [3:0] fpu_op;
	input logic [1:0] fpu_rm;
	input logic [63:0] fpu_a;
	input logic [63:0] fpu_b;
	output logic [63:0] fpu_y;
	output logic [5:0] fpu_fx;
	output logic fpu_unm;
	input logic [NDIV-1:0] div_start;
	input logic [2*NDIV-1:0] div_op;
	input logic [2*NDIV-1:0] div_rm;
	input logic [64*NDIV-1:0] div_a;
	input logic [64*NDIV-1:0] div_b;
	output logic [64*NDIV-1:0] div_y;
	output logic [6*NDIV-1:0] div_fx;
	output logic [NDIV-1:0] div_unm;
	output logic [NDIV-1:0] div_busy;
	output logic [NDIV-1:0] div_done;
	input logic [63:0] fn_a;
	input logic [63:0] fn_b;
	input logic [31:0] fn_m;
	output logic [4:0] fn_cmp;
	output logic [63:0] fn_lds;
	output logic [31:0] fn_sts;
	output logic [11:0] fn_pred;

	alpha_fpu u_fpu (
		.clk(clk),
		.reset(reset),
		.go(fpu_go),
		.op(fpu_op),
		.rm(fpu_rm),
		.ev6(ev6),
		.dnz(dnz),
		.a_in(fpu_a),
		.b_in(fpu_b),
		.y(fpu_y),
		.fx(fpu_fx),
		.fx_unm(fpu_unm)
	);

	genvar g;
	generate
		for(g = 0; g < NDIV; g = g + 1)
		begin : gen_div
			alpha_fdiv u_fdiv (
				.clk(clk),
				.reset(reset),
				.start(div_start[g]),
				.op(div_op[2*g +: 2]),
				.rm(div_rm[2*g +: 2]),
				.ev6(ev6),
				.dnz(dnz),
				.a(div_a[64*g +: 64]),
				.b(div_b[64*g +: 64]),
				.y(div_y[64*g +: 64]),
				.fx(div_fx[6*g +: 6]),
				.fx_unm(div_unm[g]),
				.busy(div_busy[g]),
				.done(div_done[g])
			);
		end
	endgenerate

	always_comb
	begin
		fn_cmp = {fp_is_zero(fn_a), fp_cmp_un(fn_a, fn_b), fp_cmp_le(fn_a, fn_b),
			  fp_cmp_lt(fn_a, fn_b), fp_cmp_eq(fn_a, fn_b)};
		fn_lds = fp_lds_expand(fn_m);
		fn_sts = fp_sts_map(fn_a);
		fn_pred = {fp_fcmovgt(fn_a), fp_fcmovle(fn_a), fp_fcmovge(fn_a),
			   fp_fcmovlt(fn_a), fp_fcmovne(fn_a), fp_fcmoveq(fn_a),
			   fp_fbgt(fn_a), fp_fbge(fn_a), fp_fble(fn_a),
			   fp_fblt(fn_a), fp_fbne(fn_a), fp_fbeq(fn_a)};
	end // always_comb
endmodule // tb_fp
