`include "machine.vh"

/* FP register file (r9999 fp_regfile) : two banks by the MSB of the physical
 * name, each with one writer so both map to LUTRAM.
 *   bank 0 (MSB 0) : FP pipe results
 *   bank 1 (MSB 1) : mem pipe results (lds / ldt, itofs / itoft)
 * Reads are registered.  A reader waits until its source has been written
 * (exec's r_fp_prf_inflight), so there is no bypass.  Name 0 is f31 and reads
 * as zero. */
module fp_regfile(clk,
		  rdptr0, rdptr1, rdptr2, rdptr3,
		  wrptr0, wrptr1,
		  wen0, wen1,
		  wr0, wr1,
		  rd0, rd1, rd2, rd3);

   parameter WIDTH = 64;
   parameter LG_DEPTH = 7;
   input logic clk;

   input logic [LG_DEPTH-1:0] rdptr0;
   input logic [LG_DEPTH-1:0] rdptr1;
   input logic [LG_DEPTH-1:0] rdptr2;
   input logic [LG_DEPTH-1:0] rdptr3;

   input logic [LG_DEPTH-1:0] wrptr0;
   input logic [LG_DEPTH-1:0] wrptr1;
   input logic 		      wen0;
   input logic 		      wen1;
   input logic [WIDTH-1:0]    wr0;
   input logic [WIDTH-1:0]    wr1;

   output logic [WIDTH-1:0]   rd0;
   output logic [WIDTH-1:0]   rd1;
   output logic [WIDTH-1:0]   rd2;
   output logic [WIDTH-1:0]   rd3;

   localparam H_DEPTH = 1<<(LG_DEPTH-1);
   (* ram_style = "distributed" *) logic [WIDTH-1:0] r_ram_fpu[H_DEPTH-1:0];
   (* ram_style = "distributed" *) logic [WIDTH-1:0] r_ram_mem[H_DEPTH-1:0];

   always_ff@(posedge clk)
     begin
	rd0 <= (rdptr0 == 'd0) ? 'd0 :
	       rdptr0[LG_DEPTH-1] ? r_ram_mem[rdptr0[LG_DEPTH-2:0]] : r_ram_fpu[rdptr0[LG_DEPTH-2:0]];
	rd1 <= (rdptr1 == 'd0) ? 'd0 :
	       rdptr1[LG_DEPTH-1] ? r_ram_mem[rdptr1[LG_DEPTH-2:0]] : r_ram_fpu[rdptr1[LG_DEPTH-2:0]];
	rd2 <= (rdptr2 == 'd0) ? 'd0 :
	       rdptr2[LG_DEPTH-1] ? r_ram_mem[rdptr2[LG_DEPTH-2:0]] : r_ram_fpu[rdptr2[LG_DEPTH-2:0]];
	rd3 <= (rdptr3 == 'd0) ? 'd0 :
	       rdptr3[LG_DEPTH-1] ? r_ram_mem[rdptr3[LG_DEPTH-2:0]] : r_ram_fpu[rdptr3[LG_DEPTH-2:0]];
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(wen0)
	  begin
	     r_ram_fpu[wrptr0[LG_DEPTH-2:0]] <= wr0;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(wen1)
	  begin
	     r_ram_mem[wrptr1[LG_DEPTH-2:0]] <= wr1;
	  end
     end // always_ff@ (posedge clk)

endmodule // fp_regfile
