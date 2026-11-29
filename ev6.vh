`ifndef __ev6_hdr__
`define __ev6_hdr__

/* 21264 PAL substrate controls that leave exec (PALCODE.md phase 2) */

/* I-stream translation : exec -> l1i_2way (ev6_ixlate).  the mode
 * fields only change in serializing ops followed by a restart, so fetch
 * reads them directly; op is the ITB IPR write (ev6_tb OP_*),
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

`endif
