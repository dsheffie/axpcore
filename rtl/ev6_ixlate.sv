`include "machine.vh"
`include "ev6.vh"

/* ev6_ixlate : 21264 I-stream translation for l1i_2way (21264/EV67 HRM
 * 5.2, 5.3.9), mirroring alpha_interp.cc ev6_ixlate.  the lookup on va
 * (the next fetch pc) lands next cycle with r_cache_pc.
 *
 *   palmode           : physical, pa = va[43:0]
 *   non-canonical va  : IACV (I_CTL[VA_48] picks 48 or 43 bits)
 *   I_CTL[SPE] match  : superpage, kernel only (else IACV)
 *   otherwise         : the ITB (ev6_tlb, ISIDE=1).  no entry = ITB miss
 *                       (hit = 0); an entry without read enable for the
 *                       current mode = IACV
 *
 * the ITB is looked up through a EV6_UITB_ENTRIES micro-ITB
 * so the 48-way CAM is off the fetch recurrence.  a micro miss
 * reports retry : the cycle after, the 48-way looks up the registered va
 * and installs its entry (round robin), while l1i re-presents the pc.  a
 * 48-way miss is remembered for that one replay, which then reports the
 * ITB miss.  any ITB op (itb_ctl.op) flushes the micro-ITB; the entries
 * keep ASN / ASM and the read enables, so a PCTX or IER_CM change needs
 * no flush.
 *
 * no page walk : a miss is reported and PAL refills the ITB through
 * ITB_TAG / ITB_PTE (itb_ctl.op) */
module ev6_ixlate(clk,
		  reset,
		  req,
		  va,
		  itb_ctl,
		  hit,
		  retry,
		  pa,
		  iacv,
		  kesu,
		  asm_o);
   input logic clk;
   input logic reset;
   input logic req;
   input logic [63:0] va;
   input ev6_itb_ctl_t itb_ctl;
   output logic hit;
   output logic retry;
   output logic [`PA_WIDTH-1:0] pa;
   output logic iacv;
   /* VIVT L1I (l1i_2way.sv, the 21264 Icache): registered with pa, the access-check bits and
    * ASM a line filled by this fetch carries (ISS ev6_icache.hh / ev6_fetch): PALmode
    * all four and global, a superpage kernel-only and global, else the ITB entry's read
    * enables and ASM */
   output logic [3:0] kesu;
   output logic asm_o;

   localparam NU = `EV6_UITB_ENTRIES;
   localparam LG_NU = (NU > 1) ? $clog2(NU) : 1;

   /* the 48-way, looked up the cycle after a micro miss on r_va */
   logic [63:0] r_va;
   logic r_retry;
   wire w_tb_hit;
   wire [34:0] w_tb_tag;
   wire [7:0] w_tb_asn;
   wire w_tb_asm;
   wire [1:0] w_tb_gh;
   wire [30:0] w_tb_pfn;
   wire w_kre, w_ere, w_sre, w_ure;

   ev6_tlb #(.ISIDE(1)) itb(
			   .clk(clk),
			   .reset(reset),
			   .asn(itb_ctl.asn),
			   .va(r_va[47:0]),
			   .hit(w_tb_hit),
			   .pa(),
			   .hit_asm(w_tb_asm),
			   .hit_tag(w_tb_tag),
			   .hit_asn(w_tb_asn),
			   .hit_gh(w_tb_gh),
			   .hit_pfn(w_tb_pfn),
			   .hit_idx(),
			   .ok_mode(2'd0),
			   .okr(),
			   .okw(),
			   .wr_valid(),
			   .wr_idx(),
			   .wr_xl(),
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

   /* micro-ITB entries */
   logic [NU-1:0] r_u_valid;
   logic [34:0] r_u_tag[NU-1:0];   /* VA[47:13] */
   logic [7:0] r_u_asn[NU-1:0];
   logic [NU-1:0] r_u_asm;
   logic [1:0] r_u_gh[NU-1:0];
   logic [30:0] r_u_pfn[NU-1:0];   /* PA[43:13] */
   logic [3:0] r_u_re[NU-1:0];     /* {URE,SRE,ERE,KRE} */
   logic [LG_NU-1:0] r_u_rr;
   /* the 48-way missed on this vpn last cycle */
   logic r_bigmiss;
   logic [34:0] r_bigmiss_vpn;

   /* GH-masked compare of a 35-bit VPN, as ev6_tlb */
   function automatic logic tag_eq(input logic [34:0] a, input logic [34:0] b, input logic [1:0] gh);
      logic [34:0] m;
      m = (gh == 2'd0) ? 35'h7ffffffff :
	  (gh == 2'd1) ? 35'h7fffffff8 :
	  (gh == 2'd2) ? 35'h7ffffffc0 :
	  35'h7fffffe00;
      return ((a ^ b) & m) == 35'd0;
   endfunction

   /* micro lookup : one-hot match, AND-OR readout.  an install only follows
    * a micro miss on that page, so only overlapping mappings (a GH block
    * plus a page inside it, which software must not create; the HRM does
    * not define a multiple hit) can match twice : the readout is then
    * garbage, and sim stops on it below */
   logic [NU-1:0] t_u_match;
   logic t_u_hit;
   logic [30:0] t_u_pfn;
   logic [1:0] t_u_gh;
   logic [3:0] t_u_re;
   logic [30:0] t_u_pfn_gh;
   always_comb
     begin
	t_u_pfn = 31'd0;
	t_u_gh = 2'd0;
	t_u_re = 4'd0;
	for(integer i = 0; i < NU; i = i + 1)
	  begin
	     t_u_match[i] = r_u_valid[i] & (r_u_asm[i] | (r_u_asn[i] == itb_ctl.asn)) &
			    tag_eq(r_u_tag[i], va[47:13], r_u_gh[i]);
	     t_u_pfn = t_u_pfn | (r_u_pfn[i] & {31{t_u_match[i]}});
	     t_u_gh = t_u_gh | (r_u_gh[i] & {2{t_u_match[i]}});
	     t_u_re = t_u_re | (r_u_re[i] & {4{t_u_match[i]}});
	  end
	t_u_hit = |t_u_match;
	/* PA = {PFN high bits, VA bits inside the GH block, VA[12:0]} */
	t_u_pfn_gh = (t_u_gh == 2'd0) ? t_u_pfn :
		     (t_u_gh == 2'd1) ? {t_u_pfn[30:3], va[15:13]} :
		     (t_u_gh == 2'd2) ? {t_u_pfn[30:6], va[18:13]} :
		     {t_u_pfn[30:9], va[21:13]};
     end // always_comb

   logic t_canon;
   logic t_sp2, t_sp1, t_sp0;
   logic t_re;
   logic t_hit, t_retry, t_iacv;
   logic [3:0] t_kesu;
   logic t_asm;
   logic [43:0] t_pa;

   always_comb
     begin
	t_canon = itb_ctl.va48 ? ((&va[63:47]) | (~(|va[63:47]))) :
		  ((&va[63:42]) | (~(|va[63:42])));
	t_sp2 = itb_ctl.spe[2] & (va[47:46] == 2'b10);
	t_sp1 = itb_ctl.spe[1] & (va[47:41] == 7'b1111110);
	t_sp0 = itb_ctl.spe[0] & (va[47:30] == 18'h3fffe);
	t_re = (itb_ctl.cm == 2'd0) ? t_u_re[0] :
	       (itb_ctl.cm == 2'd1) ? t_u_re[1] :
	       (itb_ctl.cm == 2'd2) ? t_u_re[2] :
	       t_u_re[3];
	t_hit = 1'b1;
	t_retry = 1'b0;
	t_iacv = 1'b0;
	t_kesu = 4'hf;
	t_asm = 1'b1;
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
	     t_kesu = 4'h1;
	  end
	else if(t_sp1)
	  begin
	     t_pa = {{3{va[40]}}, va[40:0]};
	     t_iacv = (itb_ctl.cm != 2'd0);
	     t_kesu = 4'h1;
	  end
	else if(t_sp0)
	  begin
	     t_pa = {14'd0, va[29:0]};
	     t_iacv = (itb_ctl.cm != 2'd0);
	     t_kesu = 4'h1;
	  end
	else
	  begin
	     t_hit = t_u_hit;
	     t_retry = req & !t_u_hit & !(r_bigmiss & (r_bigmiss_vpn == va[47:13]));
	     t_pa = {t_u_pfn_gh, va[12:0]};
	     t_iacv = t_u_hit & !t_re;
	     t_kesu = t_u_re;
	     t_asm = |(t_u_match & r_u_asm);
	  end
     end // always_comb

   /* install the 48-way's entry the cycle after a micro miss; an ITB op
    * that cycle wins (flush), and fetch's replay just misses again.  a
    * second lookup on the same page can miss before the first install
    * lands, so skip the install if an entry already covers r_va (off the
    * fetch path : r_va is a flop) */
   logic [NU-1:0] t_u_rva_match;
   always_comb
     begin
	for(integer i = 0; i < NU; i = i + 1)
	  begin
	     t_u_rva_match[i] = r_u_valid[i] & (r_u_asm[i] | (r_u_asn[i] == itb_ctl.asn)) &
				tag_eq(r_u_tag[i], r_va[47:13], r_u_gh[i]);
	  end
     end // always_comb
   wire w_install = r_retry & w_tb_hit & !itb_ctl.op_valid & !(|t_u_rva_match);

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     hit <= 1'b0;
	     retry <= 1'b0;
	     iacv <= 1'b0;
	     kesu <= 4'd0;
	     asm_o <= 1'b0;
	     pa <= 'd0;
	     r_va <= 'd0;
	     r_retry <= 1'b0;
	     r_bigmiss <= 1'b0;
	     r_bigmiss_vpn <= 'd0;
	     r_u_rr <= 'd0;
	  end
	else
	  begin
	     hit <= t_hit;
	     retry <= t_retry;
	     iacv <= t_iacv;
	     kesu <= t_kesu;
	     asm_o <= t_asm;
	     pa <= t_pa[`PA_WIDTH-1:0];
	     r_va <= va;
	     r_retry <= t_retry;
	     r_bigmiss <= r_retry & !w_tb_hit & !itb_ctl.op_valid;
	     r_bigmiss_vpn <= r_va[47:13];
	     if(w_install)
	       begin
		  r_u_rr <= (r_u_rr == LG_NU'(NU-1)) ? 'd0 : (r_u_rr + 'd1);
	       end
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset | itb_ctl.op_valid)
	  begin
	     r_u_valid <= 'd0;
	  end
	else if(w_install)
	  begin
	     r_u_valid[r_u_rr] <= 1'b1;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(w_install)
	  begin
	     r_u_tag[r_u_rr] <= w_tb_tag;
	     r_u_asn[r_u_rr] <= w_tb_asn;
	     r_u_asm[r_u_rr] <= w_tb_asm;
	     r_u_gh[r_u_rr] <= w_tb_gh;
	     r_u_pfn[r_u_rr] <= w_tb_pfn;
	     r_u_re[r_u_rr] <= {w_ure, w_sre, w_ere, w_kre};
	  end
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset & ((t_u_match & (t_u_match - 'd1)) != 'd0))
	  begin
	     $display("ev6_ixlate : micro-ITB multi-hit %b for va %x", t_u_match, va);
	     $stop();
	  end
     end
`endif
endmodule // ev6_ixlate
