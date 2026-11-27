`include "machine.vh"

`ifdef VERILATOR
import "DPI-C" function longint loadgpr(input int regid);
`endif

module rf6r3w(clk, reset,
	      rdptr0,rdptr1,rdptr2,rdptr3,rdptr4,rdptr5,
	      wrptr0,wrptr1,wrptr2,
	      wen0,wen1,wen2,
	      wr0, wr1, wr2,
	      rd0, rd1, rd2, rd3,rd4,rd5);
   
   parameter WIDTH = 1;
   parameter LG_DEPTH = 1;
   input logic clk;
   input logic reset;
   
   input logic [LG_DEPTH-1:0] rdptr0;
   input logic [LG_DEPTH-1:0] rdptr1;
   input logic [LG_DEPTH-1:0] rdptr2;
   input logic [LG_DEPTH-1:0] rdptr3;
   input logic [LG_DEPTH-1:0] rdptr4;
   input logic [LG_DEPTH-1:0] rdptr5;   
   
   input logic [LG_DEPTH-1:0] wrptr0;
   input logic [LG_DEPTH-1:0] wrptr1;
   input logic [LG_DEPTH-1:0] wrptr2;
   
   input logic 		      wen0;
   input logic 		      wen1;
   input logic 		      wen2;
   input logic [WIDTH-1:0]    wr0;
   input logic [WIDTH-1:0]    wr1;
   input logic [WIDTH-1:0]    wr2;
   
   output logic [WIDTH-1:0]   rd0;
   output logic [WIDTH-1:0]   rd1;
   output logic [WIDTH-1:0]   rd2;
   output logic [WIDTH-1:0]   rd3;
   output logic [WIDTH-1:0]   rd4;
   output logic [WIDTH-1:0]   rd5;   
   
   localparam DEPTH = 1<<LG_DEPTH;
   localparam H_DEPTH = 1<<(LG_DEPTH-1);   
   
   /* ALU bank as a live-value table (LVT): each ALU write port (wr0 = pipe 0
    * and the multiplier, wr2 = pipe 1) owns a copy of the bank, and r_lvt
    * records which copy holds the latest value of each register.  One writer
    * per copy lets both map to LUTRAM; with two writers into one array the
    * bank was flops + 6 x 64:1 read muxes per bit (~14K LUT, see the r9999
    * PRF write-port cost note).  Reads stay registered, so read-during-write
    * still returns the old value (array and r_lvt are both read pre-write). */
   (* ram_style = "distributed" *) logic [WIDTH-1:0] r_ram_alu_a[H_DEPTH-1:0];
   (* ram_style = "distributed" *) logic [WIDTH-1:0] r_ram_alu_b[H_DEPTH-1:0];
   logic [H_DEPTH-1:0]	    r_lvt;
   logic [WIDTH-1:0]	    r_ram_mem[H_DEPTH-1:0];   
   
`ifdef SECOND_EXEC_PORT
   wire			    wen2_ = wen2;
   wire [LG_DEPTH-1:0]	    rdptr4_ = rdptr4;
`ifdef TWO_SRC_CHEAP   
   wire [LG_DEPTH-1:0]	    rdptr5_ = rdptr5;
`else
   wire [LG_DEPTH-1:0]	    rdptr5_ = 'd0;   
`endif
`else
   wire			    wen2_ = 1'b0;
   wire [LG_DEPTH-1:0]	    rdptr4_ = 'd0;   
   wire [LG_DEPTH-1:0]	    rdptr5_ = 'd0;   
`endif

   wire			    rd0_mem = rdptr0[LG_DEPTH-1];
   wire			    rd1_mem = rdptr1[LG_DEPTH-1];
   wire			    rd2_mem = rdptr2[LG_DEPTH-1];
   wire			    rd3_mem = rdptr3[LG_DEPTH-1];
   wire			    rd4_mem = rdptr4_[LG_DEPTH-1];
   wire			    rd5_mem = rdptr5_[LG_DEPTH-1];


   logic [WIDTH-1:0]	    r_rd_mem0,r_rd_mem1,r_rd_mem2,r_rd_mem3,r_rd_mem4,r_rd_mem5;
   logic [WIDTH-1:0]	    t_rd_alu0,t_rd_alu1,t_rd_alu2,t_rd_alu3,t_rd_alu4,t_rd_alu5;
   logic [WIDTH-1:0]	    r_rd_a0,r_rd_a1,r_rd_a2,r_rd_a3,r_rd_a4,r_rd_a5;
   logic [WIDTH-1:0]	    r_rd_b0,r_rd_b1,r_rd_b2,r_rd_b3,r_rd_b4,r_rd_b5;
   logic		    r_lvt0, r_lvt1, r_lvt2, r_lvt3, r_lvt4, r_lvt5;

   logic		    r_rdptr0_z, r_rdptr1_z, r_rdptr2_z, r_rdptr3_z, r_rdptr4_z, r_rdptr5_z;
   logic		    r_rdptr0_m, r_rdptr1_m, r_rdptr2_m, r_rdptr3_m, r_rdptr4_m, r_rdptr5_m;


   always_ff@(posedge clk)
     begin
	r_rdptr0_z <= rdptr0 == 'd0;
	r_rdptr1_z <= rdptr1 == 'd0;
	r_rdptr2_z <= rdptr2 == 'd0;
	r_rdptr3_z <= rdptr3 == 'd0;
	r_rdptr4_z <= rdptr4 == 'd0;
	r_rdptr5_z <= rdptr5 == 'd0;		
	r_rdptr0_m <= rd0_mem;
	r_rdptr1_m <= rd1_mem;
	r_rdptr2_m <= rd2_mem;
	r_rdptr3_m <= rd3_mem;	
	r_rdptr4_m <= rd4_mem;
	r_rdptr5_m <= rd5_mem;		
     end // always_ff@ (posedge clk)

   always_comb
     begin
	rd0 = r_rdptr0_z ? 'd0 : (r_rdptr0_m ? r_rd_mem0 : t_rd_alu0);
	rd1 = r_rdptr1_z ? 'd0 : (r_rdptr1_m ? r_rd_mem1 : t_rd_alu1);
	rd2 = r_rdptr2_z ? 'd0 : (r_rdptr2_m ? r_rd_mem2 : t_rd_alu2);
	rd3 = r_rdptr3_z ? 'd0 : (r_rdptr3_m ? r_rd_mem3 : t_rd_alu3);
	rd4 = r_rdptr4_z ? 'd0 : (r_rdptr4_m ? r_rd_mem4 : t_rd_alu4);
	rd5 = r_rdptr5_z ? 'd0 : (r_rdptr5_m ? r_rd_mem5 : t_rd_alu5);	
     end
     
   
   always_comb
     begin
	t_rd_alu0 = r_lvt0 ? r_rd_b0 : r_rd_a0;
	t_rd_alu1 = r_lvt1 ? r_rd_b1 : r_rd_a1;
	t_rd_alu2 = r_lvt2 ? r_rd_b2 : r_rd_a2;
	t_rd_alu3 = r_lvt3 ? r_rd_b3 : r_rd_a3;
	t_rd_alu4 = r_lvt4 ? r_rd_b4 : r_rd_a4;
	t_rd_alu5 = r_lvt5 ? r_rd_b5 : r_rd_a5;
     end // always_comb

   /* copy a: written by port 0 */
   always_ff@(posedge clk)
     begin
`ifdef VERILATOR
	if(reset)
	  begin
	     for(integer i = 1; i < 32; i=i+1)
	       begin
		  r_ram_alu_a[i] <= loadgpr(i);
	       end
	  end
	else
	  begin
`endif //  `ifdef VERILATOR
	     r_rd_a0 <= r_ram_alu_a[rdptr0[LG_DEPTH-2:0]];
	     r_rd_a1 <= r_ram_alu_a[rdptr1[LG_DEPTH-2:0]];
	     r_rd_a2 <= r_ram_alu_a[rdptr2[LG_DEPTH-2:0]];
	     r_rd_a3 <= r_ram_alu_a[rdptr3[LG_DEPTH-2:0]];
	     r_rd_a4 <= r_ram_alu_a[rdptr4[LG_DEPTH-2:0]];
	     r_rd_a5 <= r_ram_alu_a[rdptr5[LG_DEPTH-2:0]];
	     if(wen0)
	       begin
		  r_ram_alu_a[wrptr0[LG_DEPTH-2:0]] <= wr0;
	       end
`ifdef VERILATOR
	  end // else: !if(reset)
`endif
     end // always_ff@ (posedge clk)

   /* copy b: written by port 2 (second ALU pipe) */
   always_ff@(posedge clk)
     begin
	r_rd_b0 <= r_ram_alu_b[rdptr0[LG_DEPTH-2:0]];
	r_rd_b1 <= r_ram_alu_b[rdptr1[LG_DEPTH-2:0]];
	r_rd_b2 <= r_ram_alu_b[rdptr2[LG_DEPTH-2:0]];
	r_rd_b3 <= r_ram_alu_b[rdptr3[LG_DEPTH-2:0]];
	r_rd_b4 <= r_ram_alu_b[rdptr4[LG_DEPTH-2:0]];
	r_rd_b5 <= r_ram_alu_b[rdptr5[LG_DEPTH-2:0]];
	if(wen2_)
	  begin
	     r_ram_alu_b[wrptr2[LG_DEPTH-2:0]] <= wr2;
	  end
     end // always_ff@ (posedge clk)

   /* live-value table: 1 = the latest write came from port 2 */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_lvt <= 'd0;
	  end
	else
	  begin
	     if(wen0)
	       begin
		  r_lvt[wrptr0[LG_DEPTH-2:0]] <= 1'b0;
	       end
	     if(wen2_)
	       begin
		  r_lvt[wrptr2[LG_DEPTH-2:0]] <= 1'b1;
	       end
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	r_lvt0 <= r_lvt[rdptr0[LG_DEPTH-2:0]];
	r_lvt1 <= r_lvt[rdptr1[LG_DEPTH-2:0]];
	r_lvt2 <= r_lvt[rdptr2[LG_DEPTH-2:0]];
	r_lvt3 <= r_lvt[rdptr3[LG_DEPTH-2:0]];
	r_lvt4 <= r_lvt[rdptr4[LG_DEPTH-2:0]];
	r_lvt5 <= r_lvt[rdptr5[LG_DEPTH-2:0]];
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && wen0 && wen2_ && (wrptr0[LG_DEPTH-2:0] == wrptr2[LG_DEPTH-2:0]))
	  begin
	     $display("RF: both ALU write ports hit register %d in one cycle", wrptr0);
	     $stop;
	  end
     end
`endif

   always_ff@(posedge clk)
     begin
`ifdef VERILATOR
	if(reset)
	  begin
	     for(integer i = 1; i < 32; i=i+1)
	       begin
		  r_ram_mem[i] <= loadgpr(i);		  
	       end
	  end
	else
	  begin
`endif //  `ifdef VERILATOR
	     r_rd_mem0 <= r_ram_mem[rdptr0[LG_DEPTH-2:0]];
	     r_rd_mem1 <= r_ram_mem[rdptr1[LG_DEPTH-2:0]];
	     r_rd_mem2 <= r_ram_mem[rdptr2[LG_DEPTH-2:0]];
	     r_rd_mem3 <= r_ram_mem[rdptr3[LG_DEPTH-2:0]];
	     r_rd_mem4 <= r_ram_mem[rdptr4[LG_DEPTH-2:0]];
	     r_rd_mem5 <= r_ram_mem[rdptr5[LG_DEPTH-2:0]];				    				    
	     	     
	     if(wen1)
	       begin
		  r_ram_mem[wrptr1[LG_DEPTH-2:0]] <= wr1;
	       end
	     
`ifdef VERILATOR
	  end // else: !if(reset)
`endif
     end // always_ff@ (posedge clk)      


   
   
endmodule
