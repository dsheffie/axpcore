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

`endif
