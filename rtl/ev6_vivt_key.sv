`include "machine.vh"

/* VIVT binding keys for a 21264 TB (r9999 vivt_key.sv; Murphi r9999_vivt.m, BUMP=1 LASTVALID).
 *
 * One epoch per TB entry.  A cache line is bound to {ti, ep}; it may fast-hit only while
 * ep == epoch[ti] and entry ti still allows the access (the TB's registered ok vectors).
 * A PTE write to entry e bumps epoch[e] unless it writes the LAST VALID translation the
 * entry held (lastv: compared against what the lines were bound to, not the current entry,
 * which TBIS / TBIA / TBIAP may have invalidated -- an invalid entry drops out of the ok
 * vectors, so the invalidates need no bump, and a refill of the same translation revives
 * the lines).  The enables, FOR/FOW and ASN match are not in the key: the hit reads the ok
 * vectors.
 *
 * Wrap: the key-valid bit lives in the cache's key RAM, so when any epoch wraps to 0 a sweep
 * clears it one set per cycle (sweep_req/sweep_idx, sweep_ack = the cache gave it the RAM's
 * write port).  `stale` holds until the last clear is visible to a read, so no pre-wrap key
 * is ever used.  Another wrap restarts the sweep, and reset runs one.
 *
 * `stale` also covers the cycles in which the TB's registered ok vectors and a CAM result
 * may predate a TB op or a change of the translation controls (ASN, mode, superpage
 * enables, ...; ctl): no fast hit, no rebind. */
module ev6_vivt_key(clk,
		    reset,
		    ctl,
		    op_valid,
		    wr_valid,
		    wr_idx,
		    wr_xl,
		    rd_ti,
		    rd_ep,
		    cap_ti,
		    cap_ep,
		    rd2_ti,
		    rd2_ep,
		    wrap,
		    stale,
		    sweep_req,
		    sweep_idx,
		    sweep_ack);
   parameter N = `EV6_TB_ENTRIES;
   parameter EP_BITS = 10;
   parameter LG_SETS = 10;     /* sets in the cache whose keys are swept */
   parameter XL_BITS = 77;
   parameter CTL_BITS = 17;
   parameter BUG_NOBUMP = 0;   /* sim control for one instance: the checker must fire */
   localparam LG_N = $clog2(N);
   input logic clk;
   input logic reset;
   input logic [CTL_BITS-1:0] ctl;
   input logic op_valid;      /* any TB op (tag latch, PTE write, invalidates) */
   input logic wr_valid;      /* a PTE write ... */
   input logic [LG_N-1:0] wr_idx;   /* ... into this slot ... */
   input logic [XL_BITS-1:0] wr_xl; /* ... of this translation */
   input logic [LG_N-1:0] rd_ti;
   output logic [EP_BITS-1:0] rd_ep;
   input logic [LG_N-1:0] cap_ti;
   output logic [EP_BITS-1:0] cap_ep;
   /* a third read port: the l1i checks two ways' keys and captures a rebind's epoch in one
    * cycle (the l1d ties it off) */
   input logic [LG_N-1:0] rd2_ti;
   output logic [EP_BITS-1:0] rd2_ep;
   output logic wrap;
   output logic stale;
   output logic sweep_req;
   output logic [LG_SETS-1:0] sweep_idx;
   input logic sweep_ack;

   /* distributed RAM: no reset.  An entry's epoch starts anywhere (every key-valid bit is
    * clear at reset); r_has gates the lastv compare until the first write.  It is zeroed
    * once after reset anyway, an entry a cycle while the caches run their reset sweep: any
    * start value is correct on the FPGA, but a 4-state sim would keep X + 1 = X forever. */
   logic [EP_BITS-1:0] r_epoch[N-1:0];
   logic r_ep_clr;
   logic [LG_N-1:0] r_ep_clr_idx;
   logic [XL_BITS-1:0] r_lastv[N-1:0];
   logic [N-1:0] r_has;
   logic [CTL_BITS-1:0] r_ctl;
   logic [2:0] r_stale_sr;
   logic r_wrap;

   logic t_bump;
   logic [EP_BITS-1:0] t_next_ep;

   always_comb
     begin
	t_bump = wr_valid && !(r_has[wr_idx] && (r_lastv[wr_idx] == wr_xl));
`ifdef VIVT_BUG_NOBUMP
	t_bump = 1'b0;   /* sim control: the checker must fire */
`endif
	if(BUG_NOBUMP != 0)
	  begin
	     t_bump = 1'b0;
	  end
	t_next_ep = r_epoch[wr_idx] + 'd1;
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_bump)
	  begin
	     r_epoch[wr_idx] <= t_next_ep;
	     r_lastv[wr_idx] <= wr_xl;
	  end
	else if(r_ep_clr)
	  begin
	     r_epoch[r_ep_clr_idx] <= 'd0;
	  end
     end // always_ff

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_ep_clr <= 1'b1;
	     r_ep_clr_idx <= 'd0;
	  end
	else if(r_ep_clr)
	  begin
	     r_ep_clr <= (r_ep_clr_idx != LG_N'(N - 1));
	     r_ep_clr_idx <= r_ep_clr_idx + 'd1;
	  end
     end // always_ff

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_has <= '0;
	     r_wrap <= 1'b0;
	     r_stale_sr <= 3'b111;
	  end
	else
	  begin
	     if(t_bump)
	       begin
		  r_has[wr_idx] <= 1'b1;
	       end
	     r_wrap <= t_bump && (t_next_ep == 'd0);
	     /* the TB registers its ok vectors one cycle after an op or a control change, and
	      * a CAM result is a cycle behind its request: three quiet cycles cover both */
	     r_stale_sr <= {r_stale_sr[1:0], op_valid || (ctl != r_ctl)};
	  end
	r_ctl <= ctl;
     end // always_ff

   logic r_sweep, r_sweep_d1;
   logic [LG_SETS-1:0] r_sweep_idx;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_sweep <= 1'b1;
	     r_sweep_d1 <= 1'b1;
	     r_sweep_idx <= 'd0;
	  end
	else
	  begin
	     /* a read in the cycle of the last clear still returns the old word */
	     r_sweep_d1 <= r_sweep;
	     if(r_wrap)
	       begin
		  r_sweep <= 1'b1;
		  r_sweep_idx <= 'd0;
	       end
	     else if(r_sweep && sweep_ack)
	       begin
		  r_sweep <= (r_sweep_idx != {LG_SETS{1'b1}});
		  r_sweep_idx <= r_sweep_idx + 'd1;
	       end
	  end
     end // always_ff
`ifdef VIVT_BUG_NOSWEEP
   assign sweep_req = 1'b0;   /* sim control: with no clears the checker must fire */
   wire w_sweeping = 1'b0;
`else
   assign sweep_req = r_sweep;
   wire w_sweeping = r_sweep | r_sweep_d1;
`endif
   assign sweep_idx = r_sweep_idx;

   assign rd_ep = r_epoch[rd_ti];
   assign cap_ep = r_epoch[cap_ti];
   assign rd2_ep = r_epoch[rd2_ti];
   assign wrap = r_wrap;
   assign stale = (|r_stale_sr) || op_valid || (ctl != r_ctl) || w_sweeping;

endmodule // ev6_vivt_key
