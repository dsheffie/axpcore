`include "machine.vh"
`include "ev6.vh"

/* ev6_ixlate : 21264 I-stream translation for l1i_2way (21264/EV67 HRM
 * 5.2, 5.3.9), mirroring alpha_interp.cc ev6_ixlate.  same registered
 * timing as the old tlb.sv : the lookup on va (the next fetch pc) lands
 * next cycle with r_cache_pc.
 *
 *   palmode           : physical, pa = va[43:0]
 *   non-canonical va  : IACV (I_CTL[VA_48] picks 48 or 43 bits)
 *   I_CTL[SPE] match  : superpage, kernel only (else IACV)
 *   otherwise         : the ITB (ev6_tlb, ISIDE=1).  no entry = ITB miss
 *                       (hit = 0); an entry without read enable for the
 *                       current mode = IACV
 *
 * no page walk : a miss is reported and PAL refills the ITB through
 * ITB_TAG / ITB_PTE (itb_ctl.op) */
module ev6_ixlate(clk,
		  reset,
		  va,
		  itb_ctl,
		  hit,
		  pa,
		  iacv);
   input logic clk;
   input logic reset;
   input logic [63:0] va;
   input ev6_itb_ctl_t itb_ctl;
   output logic hit;
   output logic [`PA_WIDTH-1:0] pa;
   output logic iacv;

   wire w_tb_hit;
   wire [43:0] w_tb_pa;
   wire w_kre, w_ere, w_sre, w_ure;

   ev6_tlb #(.ISIDE(1)) itb(
			   .clk(clk),
			   .reset(reset),
			   .asn(itb_ctl.asn),
			   .va(va[47:0]),
			   .hit(w_tb_hit),
			   .pa(w_tb_pa),
			   .hit_asm(),
			   .kre(w_kre),
			   .ere(w_ere),
			   .sre(w_sre),
			   .ure(w_ure),
			   .kwe(),
			   .ewe(),
			   .swe(),
			   .uwe(),
			   .fo_r(),
			   .fo_w(),
			   .op_valid(itb_ctl.op_valid),
			   .op(itb_ctl.op),
			   .op_data(itb_ctl.op_data)
			   );

   logic t_canon;
   logic t_sp2, t_sp1, t_sp0;
   logic t_re;
   logic t_hit, t_iacv;
   logic [43:0] t_pa;

   always_comb
     begin
	t_canon = itb_ctl.va48 ? ((&va[63:47]) | (~(|va[63:47]))) :
		  ((&va[63:42]) | (~(|va[63:42])));
	t_sp2 = itb_ctl.spe[2] & (va[47:46] == 2'b10);
	t_sp1 = itb_ctl.spe[1] & (va[47:41] == 7'b1111110);
	t_sp0 = itb_ctl.spe[0] & (va[47:30] == 18'h3fffe);
	t_re = (itb_ctl.cm == 2'd0) ? w_kre :
	       (itb_ctl.cm == 2'd1) ? w_ere :
	       (itb_ctl.cm == 2'd2) ? w_sre :
	       w_ure;
	t_hit = 1'b1;
	t_iacv = 1'b0;
	t_pa = va[43:0];
	if(itb_ctl.palmode)
	  begin
	     t_pa = va[43:0];
	  end
	else if(!t_canon)
	  begin
	     t_iacv = 1'b1;
	  end
	else if(t_sp2)
	  begin
	     t_pa = va[43:0];
	     t_iacv = (itb_ctl.cm != 2'd0);
	  end
	else if(t_sp1)
	  begin
	     t_pa = {{3{va[40]}}, va[40:0]};
	     t_iacv = (itb_ctl.cm != 2'd0);
	  end
	else if(t_sp0)
	  begin
	     t_pa = {14'd0, va[29:0]};
	     t_iacv = (itb_ctl.cm != 2'd0);
	  end
	else
	  begin
	     t_hit = w_tb_hit;
	     t_pa = w_tb_pa;
	     t_iacv = w_tb_hit & !t_re;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     hit <= 1'b0;
	     iacv <= 1'b0;
	     pa <= 'd0;
	  end
	else
	  begin
	     hit <= t_hit;
	     iacv <= t_iacv;
	     pa <= t_pa[`PA_WIDTH-1:0];
	  end
     end // always_ff@ (posedge clk)
endmodule // ev6_ixlate
