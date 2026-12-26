`ifndef __ev6_hdr__
`define __ev6_hdr__

/* 21264 PAL substrate controls that leave exec (PALCODE.md phase 2) */

/* I-stream translation : exec -> l1i_2way (ev6_ixlate).  the mode
 * fields only change in serializing ops followed by a restart, so fetch
 * reads them directly; op is the ITB IPR write (ev6_tlb OP_*),
 * registered one cycle after the hw_mtpr executes */
typedef struct packed {
   logic       palmode;   /* fetch is physical (palmode, or no PAL image) */
   logic [1:0] cm;        /* IER_CM[4:3] : 0 K, 1 E, 2 S, 3 U */
   logic [2:0] spe;       /* I_CTL[5:3] superpage enables */
   logic       va48;      /* I_CTL[15] VA_48 */
   logic [7:0] asn;       /* PCTX[46:39] */
   logic       op_valid;
   logic [2:0] op;
   logic [63:0] op_data;
} ev6_itb_ctl_t;

/* D-stream translation : exec -> l1d (ev6_dxlate).  mode bits change only in
 * serializing hw_mtpr (followed by a restart); op is the DTB0 IPR write
 * (DTB_TAG0 / PTE0 / IS0 and DTB_IAP / IA) as an ev6_tlb op, registered.
 * array 1 (DTB_TAG1 / PTE1 / IS1) is never looked up, as in alpha_interp */
typedef struct packed {
   logic       en;        /* a PAL image is loaded : translate (else VA = PA) */
   logic [1:0] cm;        /* IER_CM[4:3] */
   logic [1:0] altmode;   /* DTB_ALTMODE[1:0] : hw_ld/st /a */
   logic [2:0] spe;       /* M_CTL[3:1] superpage enables */
   logic       va48;      /* VA_CTL[1] */
   logic [7:0] asn;       /* DTB_ASN0[63:56] */
   logic       op_valid;
   logic [2:0] op;
   logic [63:0] op_data;
} ev6_dtb_ctl_t;

/* VIVT L1D: a "plain" D-stream access -- translated by DTB array 0 in mode IER_CM, the
 * case the VIVT keys cover.  Physical, VPTE, /a and /w accesses, non-canonical VAs and
 * superpages are not plain (ev6_dxlate's priority order) */
function automatic logic ev6_d_plain(input logic [63:0] va, input logic phys, input logic vpte,
				     input logic alt, input logic wrchk, input ev6_dtb_ctl_t c);
   logic t_canon, t_sp;
   t_canon = c.va48 ? ((&va[63:47]) | (~(|va[63:47]))) :
	     ((&va[63:42]) | (~(|va[63:42])));
   t_sp = (c.spe[2] & (va[47:46] == 2'b10)) |
	  (c.spe[1] & (va[47:41] == 7'b1111110)) |
	  (c.spe[0] & (va[47:30] == 18'h3fffe));
   return c.en & !phys & !vpte & !alt & !wrchk & t_canon & !t_sp;
endfunction

/* VIVT L1D stage B: the D-stream translations that need no DTB lookup (ev6_dxlate's
 * order): physical (hw_ld/st, or no PAL image) -> PA = VA; a canonical superpage VA ->
 * its fixed PA, ACV outside kernel mode.  {direct, acv, pa[43:0]} */
function automatic logic [45:0] ev6_d_direct(input logic [63:0] va, input logic phys,
					     input logic vpte, input logic alt,
					     input ev6_dtb_ctl_t c);
   logic t_canon, t_sp2, t_sp1, t_sp0;
   logic [1:0] t_mode;
   logic [43:0] t_pa;
   t_mode = vpte ? 2'd0 : alt ? c.altmode : c.cm;
   t_canon = c.va48 ? ((&va[63:47]) | (~(|va[63:47]))) :
	     ((&va[63:42]) | (~(|va[63:42])));
   t_sp2 = c.spe[2] & (va[47:46] == 2'b10);
   t_sp1 = c.spe[1] & (va[47:41] == 7'b1111110);
   t_sp0 = c.spe[0] & (va[47:30] == 18'h3fffe);
   t_pa = t_sp2 ? va[43:0] :
	  t_sp1 ? {{3{va[40]}}, va[40:0]} :
	  {14'd0, va[29:0]};
   if(phys | !c.en)
     begin
	return {1'b1, 1'b0, va[43:0]};
     end
   else if(t_canon & (t_sp2 | t_sp1 | t_sp0))
     begin
	return {1'b1, (t_mode != 2'd0), t_pa};
     end
   return {1'b0, 1'b0, va[43:0]};
endfunction


`endif
