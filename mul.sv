`include "machine.vh"

module mul(clk,
	   reset,
	   is_signed,
	   is_high,
	   go,
	   is_mulw,
	   is_fp,
	   fp_op,
	   fp_rm,
	   go_fdiv,
	   fdiv_free,
	   src_A,
	   src_B,
	   rob_ptr_in,
	   prf_ptr_in,
	   y,
	   complete,
	   rob_ptr_out,
	   prf_ptr_val_out,
	   prf_ptr_out);

   input logic clk;
   input logic reset;
   input logic is_signed;
   input logic is_high;
   input logic go;
   input logic is_mulw;
   /* alpha floating point : an FPU op rides this pipe (same latency, same
    * writeback slot); the iterative divider answers FDIV_LAT cycles after
    * go_fdiv on the same output port (exec reserves that slot) */
   input logic is_fp;
   input logic [3:0] fp_op;
   input logic [1:0] fp_rm;
   input logic go_fdiv;
   output logic fdiv_free;

   input logic [`M_WIDTH-1:0] src_A;
   input logic [`M_WIDTH-1:0] src_B;

   input logic [`LG_ROB_ENTRIES-1:0] rob_ptr_in;
   input logic [`LG_PRF_ENTRIES-1:0] prf_ptr_in;


   output logic [`M_WIDTH-1:0] 	     y;
   output logic 			  complete;
   output logic [`LG_ROB_ENTRIES-1:0] 	  rob_ptr_out;
   output logic 			  prf_ptr_val_out;
   output logic [`LG_PRF_ENTRIES-1:0] prf_ptr_out;

   logic [`MUL_LAT:0] 		      r_is_high;
   logic [`MUL_LAT:0]		      r_is_mulw;
   logic [`MUL_LAT:0] 		      r_complete;
   logic [`MUL_LAT:0] 		      r_is_fp;
   wire [63:0] 			      w_fpu_y, w_fdiv_y;
   wire 			      w_fdiv_done;
   logic 			      r_fdiv_active;
   logic [`LG_ROB_ENTRIES-1:0] 	      r_fdiv_rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] 	      r_fdiv_prf_ptr;

   logic [`MUL_LAT:0] 			   r_gpr_val;
   logic [`LG_PRF_ENTRIES-1:0] 		   r_gpr_ptr[`MUL_LAT:0];
   logic [`LG_ROB_ENTRIES-1:0] 		   r_rob_ptr[`MUL_LAT:0];


   assign complete = r_complete[`MUL_LAT] | w_fdiv_done;
   assign rob_ptr_out = w_fdiv_done ? r_fdiv_rob_ptr : r_rob_ptr[`MUL_LAT];

   assign prf_ptr_val_out = r_gpr_val[`MUL_LAT] | w_fdiv_done;
   assign prf_ptr_out = w_fdiv_done ? r_fdiv_prf_ptr : r_gpr_ptr[`MUL_LAT];
   assign fdiv_free = !r_fdiv_active;

   alpha_fpu fpu0
     (
      .clk(clk),
      .reset(reset),
      .go(go & is_fp),
      .op(fp_op),
      .rm(fp_rm),
      .a(src_A),
      .b(src_B),
      .y(w_fpu_y)
      );

   alpha_fdiv fdiv0
     (
      .clk(clk),
      .reset(reset),
      .start(go_fdiv),
      .op(fp_op[1:0]),
      .rm(fp_rm),
      .a(src_A),
      .b(src_B),
      .y(w_fdiv_y),
      .busy(),
      .done(w_fdiv_done)
      );

   always_ff@(posedge clk)
     begin
	if(go_fdiv)
	  begin
	     r_fdiv_rob_ptr <= rob_ptr_in;
	     r_fdiv_prf_ptr <= prf_ptr_in;
	  end
	r_fdiv_active <= reset ? 1'b0 : (go_fdiv ? 1'b1 : (w_fdiv_done ? 1'b0 : r_fdiv_active));
     end // always_ff

   logic [(`M_WIDTH*2)-1:0] 			   t_mul;
   logic [(`M_WIDTH*2)-1:0] 			   r_mul[`MUL_LAT:0];


   wire [(`M_WIDTH*2)-1:0]			   w_sext_A = {{`M_WIDTH{src_A[`M_WIDTH-1]}}, src_A};
   wire [(`M_WIDTH*2)-1:0] 			   w_sext_B = {{`M_WIDTH{src_B[`M_WIDTH-1]}}, src_B};

   wire [63:0]					   w_mulw = {{32{r_mul[`MUL_LAT][31]}}, r_mul[`MUL_LAT][31:0]};

   always_comb
     begin
	t_mul = is_signed ? ($signed(w_sext_A) * $signed(w_sext_B))
	  : src_A * src_B;

	if(w_fdiv_done)
	  begin
	     y = w_fdiv_y;
	  end
	else if(r_is_fp[`MUL_LAT])
	  begin
	     y = w_fpu_y;
	  end
	else if(r_is_high[`MUL_LAT])
	  begin
	     y = r_mul[`MUL_LAT][(`M_WIDTH*2)-1:`M_WIDTH];
	  end
	else
	  begin
	     y = r_is_mulw[`MUL_LAT] ? w_mulw : r_mul[`MUL_LAT][`M_WIDTH-1:0];
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_mul[0] <= t_mul;
	for(integer i = 1; i <= `MUL_LAT; i=i+1)
	  begin
	     r_mul[i] <= r_mul[i-1];
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i <= `MUL_LAT; i=i+1)
	       begin
		  r_rob_ptr[i] <= 'd0;
		  r_gpr_ptr[i] <= 'd0;
	       end
	     r_complete <= 'd0;
	     r_gpr_val <= 'd0;
	     r_is_high <= 'd0;
	     r_is_mulw <= 'd0;
	     r_is_fp <= 'd0;
	  end
	else
	  begin
	     for(integer i = 0; i <= `MUL_LAT; i=i+1)
	       begin
		  if(i == 0)
		    begin
		       r_complete[0] <= go;
		       r_is_high[0] <= is_high;
		       r_rob_ptr[0] <= rob_ptr_in;
		       r_gpr_val[0] <= go;
		       r_gpr_ptr[0] <= prf_ptr_in;
		       r_is_mulw[0] <= is_mulw;
		       r_is_fp[0] <= is_fp;
		    end
		  else
		    begin
		       r_complete[i] <= r_complete[i-1];
		       r_is_high[i] <= r_is_high[i-1];
		       r_rob_ptr[i] <= r_rob_ptr[i-1];
		       r_gpr_val[i] <= r_gpr_val[i-1];
		       r_gpr_ptr[i] <= r_gpr_ptr[i-1];
		       r_is_mulw[i] <= r_is_mulw[i-1];
		       r_is_fp[i] <= r_is_fp[i-1];
		    end
	       end
	  end
     end // always_ff@ (posedge clk)


endmodule
