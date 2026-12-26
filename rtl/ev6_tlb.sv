`include "machine.vh"
/* ev6_tlb : naive 21264 ITB / DTB array (Alpha 21264/EV67 HRM section 5.2.1-5.2.5, 5.3.1-5.3.6; plan in
 * PALCODE.md).  Copy-exact semantics, no timing work yet : flop arrays, combinational fully-associative
 * lookup, lowest-index hit wins.  EV6_TB_ENTRIES (machine.vh) entries, round-robin allocation, 8-bit ASN, ASM, GH honoured
 * (8K * 8^GH), VA[47:13] tags, PA[43:13] PFNs.  No readback : ITB_PTE / DTB_PTE are write-only on EV6.
 *
 * One instance = one array.  The ITB is one instance (ISIDE=1).  The DTB is TWO instances (ISIDE=0),
 * one per memory pipe : DTB_TAG0/PTE0/ASN0/IS0 drive array 0, DTB_TAG1/PTE1/ASN1/IS1 array 1;
 * DTB_IA / DTB_IAP go to both.
 *
 *   OP_TAG : ITB_TAG / DTB_TAGn write - latch VA[47:13] in a register outside the array.
 *   OP_PTE : ITB_PTE / DTB_PTEn write - write latched tag + PTE into the round-robin slot, bump it.
 *            PTE format : ITB Fig 5-9 (PFN in [43:13]), DTB Fig 5-27 (PA[43:13] in [62:32]).
 *   OP_IA  : invalidate all.  DTB_IA also resets the round-robin pointer (HRM 5.3.5); the ITB_IA text
 *            (5.2.4) does not say so, so the ITB pointer is left alone (reset still zeroes it, 5.2.1).
 *   OP_IAP : invalidate entries with ASM == 0.
 *   OP_IS  : invalidate entries whose VPN matches op_data[47:13] (GH-masked) and (ASN == asn or ASM).
 *            asn = PCTX[46:39] for the ITB, DTB_ASNn for DTB array n.
 *
 * Superpages and the mode/protection check are the caller's.
 */
module ev6_tlb(clk,
	      reset,
	      asn,
	      va,
	      hit,
	      pa,
	      hit_asm,
	      hit_tag,
	      hit_asn,
	      hit_gh,
	      hit_pfn,
	      hit_idx,
	      ok_mode,
	      okr,
	      okw,
	      wr_valid,
	      wr_idx,
	      wr_xl,
	      kre,
	      ere,
	      sre,
	      ure,
	      kwe,
	      ewe,
	      swe,
	      uwe,
	      fo_r,
	      fo_w,
	      op_valid,
	      op,
	      op_data);

   parameter ISIDE = 0;
   parameter N = `EV6_TB_ENTRIES;
   localparam LG_N = $clog2(N);
   localparam logic IS_I = (ISIDE != 0);
   localparam logic [LG_N-1:0] LAST = LG_N'(N-1);

   localparam OP_TAG = 3'd0;
   localparam OP_PTE = 3'd1;
   localparam OP_IA  = 3'd2;
   localparam OP_IAP = 3'd3;
   localparam OP_IS  = 3'd4;

   input logic clk;
   input logic reset;
   input logic [7:0] asn;
   input logic [47:0] va;
   output logic hit;
   output logic [43:0] pa;
   output logic hit_asm;
   output logic [34:0] hit_tag;   /* the matched entry, raw : ev6_ixlate's micro-ITB install */
   output logic [7:0] hit_asn;
   output logic [1:0] hit_gh;
   output logic [30:0] hit_pfn;
   /* VIVT L1D (ev6_vivt_key.sv): the matched entry's index; per-entry "a fast hit through this
    * entry may proceed" vectors for an access in mode ok_mode, registered from the current
    * entries + ASN (valid & (ASM | ASN match) & the mode's read enable & !FOR, or its write
    * enable & !FOW), so one cycle behind an op or an ASN / mode change -- the consumer blocks
    * fast hits across that (ev6_vivt_key stale); and the PTE write: the slot it fills and the
    * translation it writes (everything but the enables and fault-on bits, which the ok
    * vectors carry) */
   output logic [LG_N-1:0] hit_idx;
   input logic [1:0] ok_mode;
   output logic [N-1:0] okr;
   output logic [N-1:0] okw;
   output logic wr_valid;
   output logic [LG_N-1:0] wr_idx;
   output logic [76:0] wr_xl;   /* {VA[47:13] tag, ASN, ASM, GH, PFN} */
   output logic kre;
   output logic ere;
   output logic sre;
   output logic ure;
   output logic kwe;
   output logic ewe;
   output logic swe;
   output logic uwe;
   output logic fo_r;
   output logic fo_w;
   input logic op_valid;
   input logic [2:0] op;
   input logic [63:0] op_data;

   /* per-entry state */
   logic [N-1:0] r_valid;
   logic [34:0] r_tag[N-1:0];   /* VA[47:13] */
   logic [7:0] r_asn[N-1:0];
   logic [N-1:0] r_asm;
   logic [1:0] r_gh[N-1:0];
   logic [30:0] r_pfn[N-1:0];   /* PA[43:13] */
   logic [3:0] r_re[N-1:0];     /* {URE,SRE,ERE,KRE} */
   logic [3:0] r_we[N-1:0];     /* {UWE,SWE,EWE,KWE}, DTB only */
   logic [1:0] r_fo[N-1:0];     /* {FOW,FOR}, DTB only */

   logic [LG_N-1:0] r_rr, n_rr;
   logic [34:0] r_tag_latch;

   /* GH-masked compare of a 35-bit VPN : GH=g ignores the low 3g bits */
   function automatic logic tag_eq(input logic [34:0] a, input logic [34:0] b, input logic [1:0] gh);
      logic [34:0] m;
      m = (gh == 2'd0) ? 35'h7ffffffff :
	  (gh == 2'd1) ? 35'h7fffffff8 :
	  (gh == 2'd2) ? 35'h7ffffffc0 :
	  35'h7fffffe00;
      return ((a ^ b) & m) == 35'd0;
   endfunction

   /* lookup : ASN match or ASM, GH-masked tag match, lowest index wins */
   logic [N-1:0] t_match;
   logic [N-1:0] t_is_match;
   logic t_hit;
   logic [LG_N-1:0] t_idx;
   always_comb
     begin
	t_hit = 1'b0;
	t_idx = 'd0;
	for(integer i = N-1; i >= 0; i = i - 1)
	  begin
	     t_match[i] = r_valid[i] & (r_asm[i] | (r_asn[i] == asn)) & tag_eq(r_tag[i], va[47:13], r_gh[i]);
	     t_is_match[i] = r_valid[i] & (r_asm[i] | (r_asn[i] == asn)) & tag_eq(r_tag[i], op_data[47:13], r_gh[i]);
	     if(t_match[i])
	       begin
		  t_hit = 1'b1;
		  t_idx = i[LG_N-1:0];
	       end
	  end
     end // always_comb

   /* PA = {PFN high bits, VA bits inside the GH block, VA[12:0]} */
   logic [30:0] t_pfn;
   logic [1:0] t_gh;
   always_comb
     begin
	t_gh = r_gh[t_idx];
	t_pfn = (t_gh == 2'd0) ? r_pfn[t_idx] :
		(t_gh == 2'd1) ? {r_pfn[t_idx][30:3], va[15:13]} :
		(t_gh == 2'd2) ? {r_pfn[t_idx][30:6], va[18:13]} :
		{r_pfn[t_idx][30:9], va[21:13]};
	hit = t_hit;
	pa = {t_pfn, va[12:0]};
	hit_asm = r_asm[t_idx];
	hit_tag = r_tag[t_idx];
	hit_asn = r_asn[t_idx];
	hit_gh = t_gh;
	hit_pfn = r_pfn[t_idx];
	hit_idx = t_idx;
	kre = r_re[t_idx][0];
	ere = r_re[t_idx][1];
	sre = r_re[t_idx][2];
	ure = r_re[t_idx][3];
	kwe = r_we[t_idx][0];
	ewe = r_we[t_idx][1];
	swe = r_we[t_idx][2];
	uwe = r_we[t_idx][3];
	fo_r = r_fo[t_idx][0];
	fo_w = r_fo[t_idx][1];
     end // always_comb

   /* commit on the PTE write (both ITB and DTB on EV6) */
   logic t_commit;
   logic [30:0] t_new_pfn;
   always_comb
     begin
	t_commit = op_valid & (op == OP_PTE);
	t_new_pfn = IS_I ? op_data[43:13] : op_data[62:32];
     end // always_comb

   always_comb
     begin
	wr_valid = t_commit;
	wr_idx = r_rr;
	wr_xl = {r_tag_latch, asn, op_data[4], op_data[6:5], t_new_pfn};
     end

   always_ff@(posedge clk)
     begin
	for(integer k = 0; k < N; k = k + 1)
	  begin
	     okr[k] <= r_valid[k] & (r_asm[k] | (r_asn[k] == asn)) & r_re[k][ok_mode] & !r_fo[k][0];
	     okw[k] <= r_valid[k] & (r_asm[k] | (r_asn[k] == asn)) & r_we[k][ok_mode] & !r_fo[k][1];
	  end
     end // always_ff

   /* round-robin pointer : bumps on every commit, wraps at N; DTB_IA resets it (ITB_IA does not) */
   always_comb
     begin
	n_rr = r_rr;
	if(op_valid & (op == OP_IA) & !IS_I)
	  begin
	     n_rr = 'd0;
	  end
	else if(t_commit)
	  begin
	     n_rr = (r_rr == LAST) ? 'd0 : (r_rr + 'd1);
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rr <= 'd0;
	     r_tag_latch <= 'd0;
	  end
	else
	  begin
	     r_rr <= n_rr;
	     if(op_valid & (op == OP_TAG))
	       begin
		  r_tag_latch <= op_data[47:13];
	       end
	  end
     end // always_ff

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_valid <= 'd0;
	  end
	else if(op_valid & (op == OP_IA))
	  begin
	     r_valid <= 'd0;
	  end
	else if(op_valid & (op == OP_IAP))
	  begin
	     r_valid <= r_valid & r_asm;
	  end
	else if(op_valid & (op == OP_IS))
	  begin
	     r_valid <= r_valid & ~t_is_match;
	  end
	else if(t_commit)
	  begin
	     r_valid[r_rr] <= 1'b1;
	  end
     end // always_ff

   always_ff@(posedge clk)
     begin
	if(t_commit)
	  begin
	     r_tag[r_rr] <= r_tag_latch;
	     r_asn[r_rr] <= asn;
	     r_asm[r_rr] <= op_data[4];
	     r_gh[r_rr] <= op_data[6:5];
	     r_pfn[r_rr] <= t_new_pfn;
	     r_re[r_rr] <= op_data[11:8];
	     r_we[r_rr] <= IS_I ? 4'd0 : op_data[15:12];
	     r_fo[r_rr] <= IS_I ? 2'd0 : op_data[2:1];
	  end
     end // always_ff

endmodule // ev6_tlb
