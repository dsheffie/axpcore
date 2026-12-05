/* ev5_tb : naive 21164 ITB / DTB (Alpha 21164 HRM EC-QAEQD-TE section 2.1.1.4, 2.1.4.1, 5.1.1-5.1.7,
 * 5.2.1-5.2.13; plan in PALCODE.md "TLB substrate").  Copy-exact semantics, no timing work yet:
 * flop arrays, combinational fully-associative lookup, lowest-index hit wins.
 *
 *   ISIDE=1 (ITB, N=48) : OP_TAG latches the tag (hardware does this on ITBMISS/IACCVIO);
 *                         OP_PTE writes tag + PTE into the NLU slot.
 *   ISIDE=0 (DTB, N=64) : OP_PTE holds the PTE; OP_TAG writes tag + held PTE into the NLU slot.
 *   OP_IA  : clear all valid bits, NLU pointer -> 0.     OP_IAP : clear entries with ASM == 0.
 *   OP_IS  : clear entries matching VA<42:13> (GH-masked) and (ASN == asn or ASM).
 *   OP_RD  : HW_MFPR *_PTE : copy the NLU entry into pte_temp (HRM read format), bump NLU.
 *
 * GH (PTE<6:5>) is honoured : an entry with GH=g maps 8K * 8^g, so the low 3g tag bits are not
 * compared and the low 3g PFN bits come from the VA.  Superpages are NOT here (the caller bypasses).
 */
module ev5_tb(clk,
	      reset,
	      asn,
	      va,
	      hit,
	      pa,
	      hit_asm,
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
	      op_data,
	      pte_temp);

   parameter ISIDE = 0;
   parameter N = 64;
   localparam LG_N = $clog2(N);
   localparam logic IS_I = (ISIDE != 0);
   localparam logic [LG_N-1:0] LAST = LG_N'(N-1);

   localparam OP_TAG = 3'd0;
   localparam OP_PTE = 3'd1;
   localparam OP_IA  = 3'd2;
   localparam OP_IAP = 3'd3;
   localparam OP_IS  = 3'd4;
   localparam OP_RD  = 3'd5;

   input logic clk;
   input logic reset;
   input logic [6:0] asn;
   input logic [42:0] va;
   output logic hit;
   output logic [39:0] pa;
   output logic hit_asm;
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
   output logic [63:0] pte_temp;

   /* per-entry state */
   logic [N-1:0] r_valid;
   logic [29:0] r_tag[N-1:0];   /* VA<42:13> */
   logic [6:0] r_asn[N-1:0];
   logic [N-1:0] r_asm;
   logic [1:0] r_gh[N-1:0];
   logic [26:0] r_pfn[N-1:0];   /* PA<39:13> */
   logic [3:0] r_re[N-1:0];     /* {URE,SRE,ERE,KRE} */
   logic [3:0] r_we[N-1:0];     /* {UWE,SWE,EWE,KWE}, DTB only */
   logic [1:0] r_fo[N-1:0];     /* {FOW,FOR}, DTB only */

   logic [LG_N-1:0] r_nlu, n_nlu;
   logic [29:0] r_tag_latch;    /* ITB_TAG */
   logic [63:0] r_pte_hold;     /* DTB_PTE holding register */
   logic [63:0] r_pte_temp, n_pte_temp;

   /* GH-masked compare of a 30-bit tag : GH=g ignores the low 3g bits */
   function automatic logic tag_eq(input logic [29:0] a, input logic [29:0] b, input logic [1:0] gh);
      logic [29:0] m;
      m = (gh == 2'd0) ? 30'h3fffffff :
	  (gh == 2'd1) ? 30'h3ffffff8 :
	  (gh == 2'd2) ? 30'h3fffffc0 :
	  30'h3ffffe00;
      return ((a ^ b) & m) == 30'd0;
   endfunction

   /* lookup : asn match or ASM, GH-masked tag match, lowest index wins */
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
	     t_match[i] = r_valid[i] & (r_asm[i] | (r_asn[i] == asn)) & tag_eq(r_tag[i], va[42:13], r_gh[i]);
	     t_is_match[i] = r_valid[i] & (r_asm[i] | (r_asn[i] == asn)) & tag_eq(r_tag[i], op_data[42:13], r_gh[i]);
	     if(t_match[i])
	       begin
		  t_hit = 1'b1;
		  t_idx = i[LG_N-1:0];
	       end
	  end
     end // always_comb

   /* PA = {PFN high bits, VA bits inside the GH block, VA<12:0>} */
   logic [26:0] t_pfn;
   logic [1:0] t_gh;
   always_comb
     begin
	t_gh = r_gh[t_idx];
	t_pfn = (t_gh == 2'd0) ? r_pfn[t_idx] :
		(t_gh == 2'd1) ? {r_pfn[t_idx][26:3], va[15:13]} :
		(t_gh == 2'd2) ? {r_pfn[t_idx][26:6], va[18:13]} :
		{r_pfn[t_idx][26:9], va[21:13]};
	hit = t_hit;
	pa = {t_pfn, va[12:0]};
	hit_asm = r_asm[t_idx];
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
	pte_temp = r_pte_temp;
     end // always_comb

   /* commit : ITB on OP_PTE (tag from latch), DTB on OP_TAG (PTE from holding register) */
   logic t_commit;
   logic [29:0] t_new_tag;
   logic [63:0] t_new_pte;
   always_comb
     begin
	t_commit = op_valid & (IS_I ? (op == OP_PTE) : (op == OP_TAG));
	t_new_tag = IS_I ? r_tag_latch : op_data[42:13];
	t_new_pte = IS_I ? op_data : r_pte_hold;
     end // always_comb

   /* NLU pointer : bumps on every commit and every readback, wraps at N, IA resets it */
   logic [LG_N-1:0] t_nlu_inc;
   always_comb
     begin
	t_nlu_inc = (r_nlu == LAST) ? 'd0 : (r_nlu + 'd1);
	n_nlu = r_nlu;
	if(op_valid & (op == OP_IA))
	  begin
	     n_nlu = 'd0;
	  end
	else if(t_commit | (op_valid & (op == OP_RD)))
	  begin
	     n_nlu = t_nlu_inc;
	  end
     end // always_comb

   /* readback in the HRM read format (ITB Fig 5-3, DTB Fig 5-31).  DTB note : the figure labels
    * PFN<39:13> (27 bits) but draws only register bits <38:13> (26 bits) in both EC-QAEQD and
    * EC-QP99C; taken literally, so PFN<39> is not returned.  Only NT's CALL_PAL 0x31 dump reads it. */
   always_comb
     begin
	n_pte_temp = r_pte_temp;
	if(op_valid & (op == OP_RD))
	  begin
	     if(IS_I)
	       begin
		  n_pte_temp = {5'd0, r_pfn[r_nlu],
				(r_gh[r_nlu] == 2'd3), (r_gh[r_nlu] >= 2'd2), (r_gh[r_nlu] != 2'd0),
				7'd0, r_re[r_nlu], 4'd0, r_asm[r_nlu], 13'd0};
	       end
	     else
	       begin
		  n_pte_temp = {25'd0, r_pfn[r_nlu][25:0], 3'd0, r_we[r_nlu], r_re[r_nlu], r_fo[r_nlu][1], r_fo[r_nlu][0]};
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_nlu <= 'd0;
	     r_tag_latch <= 'd0;
	     r_pte_hold <= 'd0;
	     r_pte_temp <= 'd0;
	  end
	else
	  begin
	     r_nlu <= n_nlu;
	     r_pte_temp <= n_pte_temp;
	     if(op_valid & (op == OP_TAG))
	       begin
		  r_tag_latch <= op_data[42:13];
	       end
	     if(op_valid & (op == OP_PTE))
	       begin
		  r_pte_hold <= op_data;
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
	     r_valid[r_nlu] <= 1'b1;
	  end
     end // always_ff

   /* entry fields : memory-format PTE (HRM Fig 5-2 / 5-30) */
   always_ff@(posedge clk)
     begin
	if(t_commit)
	  begin
	     r_tag[r_nlu] <= t_new_tag;
	     r_asn[r_nlu] <= asn;
	     r_asm[r_nlu] <= t_new_pte[4];
	     r_gh[r_nlu] <= t_new_pte[6:5];
	     r_pfn[r_nlu] <= t_new_pte[58:32];
	     r_re[r_nlu] <= t_new_pte[11:8];
	     r_we[r_nlu] <= IS_I ? 4'd0 : t_new_pte[15:12];
	     r_fo[r_nlu] <= IS_I ? 2'd0 : t_new_pte[2:1];
	  end
     end // always_ff

endmodule // ev5_tb
