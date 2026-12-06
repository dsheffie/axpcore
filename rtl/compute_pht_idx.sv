`include "machine.vh"

module compute_pht_idx(pc, hist, idx);
   input logic [`M_WIDTH-1:0] pc;
   input logic [`GBL_HIST_LEN-1:0] hist;
   output logic [`LG_PHT_SZ-1:0]   idx;

`ifdef ENABLE_TAGE
   /* bimodal under the TAGE tables (the history lives in the tagged tables), indexed
    * per 16B line as r9999 l1i.sv: the width follows LG_PHT_SZ */
   assign idx = pc[`LG_PHT_SZ+3:4];
`else
   assign idx = hist ^ pc[19:4] /*^ pc[33:18]) ^ pc[49:34]*/;
`endif
   
endmodule
