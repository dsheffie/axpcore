`include "machine.vh"
`include "ev6.vh"

/* ev6_dxlate : 21264 D-stream translation for l1d.sv (21264/EV67 HRM 5.3),
 * mirroring alpha_interp.cc ev6_dxlate.  same registered timing as the
 * placeholder it replaces : whatever is presented is looked up every cycle and
 * the result is read the cycle after an accept.
 *
 *   phys (hw_ld/st 000/001) or no PAL image : pa = va, no checks
 *   mode = vpte ? kernel : alt ? DTB_ALTMODE : IER_CM
 *   non-canonical va  : ACV (VA_CTL[VA_48] picks 48 or 43 bits)
 *   M_CTL[SPE] match  : superpage, kernel only (else ACV)
 *   otherwise         : DTB array 0.  no entry = miss; a read without the
 *                       mode's read enable, or a write (or /w check) without
 *                       its write enable = ACV; else FOR on a read, FOW on a
 *                       write / check
 * outputs are mutually exclusive in that priority : miss, then acv, then
 * the fault-on bits */
module ev6_dxlate(clk,
		  reset,
		  va,
		  phys,
		  vpte,
		  alt,
		  write,
		  wrchk,
		  dtb_ctl,
		  pa,
		  miss,
		  acv,
		  fo_r,
		  fo_w,
		  tb,
		  hit_idx,
		  okr,
		  okw,
		  wr_valid,
		  wr_idx,
		  wr_xl);
   localparam LG_TB = $clog2(`EV6_TB_ENTRIES);
   input logic clk;
   input logic reset;
   input logic [63:0] va;
   input logic phys;
   input logic vpte;
   input logic alt;
   input logic write;
   input logic wrchk;
   input ev6_dtb_ctl_t dtb_ctl;
   output logic [`IO_PA_WIDTH-1:0] pa;
   output logic miss;
   output logic acv;
   output logic fo_r;
   output logic fo_w;
   /* VIVT L1D (ev6_vivt_key.sv, l1d.sv).  tb and hit_idx are registered with pa: the
    * access was translated by DTB array 0 (a hit, no ACV / fault-on), and the entry that
    * did it.  okr / okw are the array's per-entry ok vectors for mode IER_CM (registered
    * from the current entries); wr_* is the PTE write, combinational with the op */
   output logic tb;
   output logic [LG_TB-1:0] hit_idx;
   output logic [`EV6_TB_ENTRIES-1:0] okr;
   output logic [`EV6_TB_ENTRIES-1:0] okw;
   output logic wr_valid;
   output logic [LG_TB-1:0] wr_idx;
   output logic [76:0] wr_xl;

   wire w_tb_hit;
   wire [43:0] w_tb_pa;
   wire w_kre, w_ere, w_sre, w_ure;
   wire w_kwe, w_ewe, w_swe, w_uwe;
   wire w_for, w_fow;
   wire [LG_TB-1:0] w_tb_idx;

   ev6_tlb #(.ISIDE(0)) dtb0(
			    .clk(clk),
			    .reset(reset),
			    .asn(dtb_ctl.asn),
			    .va(va[47:0]),
			    .hit(w_tb_hit),
			    .pa(w_tb_pa),
			    .hit_asm(),
			    .hit_tag(),
			    .hit_asn(),
			    .hit_gh(),
			    .hit_pfn(),
			    .hit_idx(w_tb_idx),
			    .ok_mode(dtb_ctl.cm),
			    .okr(okr),
			    .okw(okw),
			    .wr_valid(wr_valid),
			    .wr_idx(wr_idx),
			    .wr_xl(wr_xl),
			    .kre(w_kre),
			    .ere(w_ere),
			    .sre(w_sre),
			    .ure(w_ure),
			    .kwe(w_kwe),
			    .ewe(w_ewe),
			    .swe(w_swe),
			    .uwe(w_uwe),
			    .fo_r(w_for),
			    .fo_w(w_fow),
			    .op_valid(dtb_ctl.op_valid),
			    .op(dtb_ctl.op),
			    .op_data(dtb_ctl.op_data)
			    );

   logic [1:0] t_mode;
   logic t_canon, t_sp2, t_sp1, t_sp0, t_re, t_we, t_wr;
   logic t_miss, t_acv, t_for, t_fow, t_tb;
   logic [43:0] t_pa;

   always_comb
     begin
	t_mode = vpte ? 2'd0 : alt ? dtb_ctl.altmode : dtb_ctl.cm;
	t_canon = dtb_ctl.va48 ? ((&va[63:47]) | (~(|va[63:47]))) :
		  ((&va[63:42]) | (~(|va[63:42])));
	t_sp2 = dtb_ctl.spe[2] & (va[47:46] == 2'b10);
	t_sp1 = dtb_ctl.spe[1] & (va[47:41] == 7'b1111110);
	t_sp0 = dtb_ctl.spe[0] & (va[47:30] == 18'h3fffe);
	t_re = (t_mode == 2'd0) ? w_kre : (t_mode == 2'd1) ? w_ere : (t_mode == 2'd2) ? w_sre : w_ure;
	t_we = (t_mode == 2'd0) ? w_kwe : (t_mode == 2'd1) ? w_ewe : (t_mode == 2'd2) ? w_swe : w_uwe;
	t_wr = write | wrchk;
	t_pa = va[43:0];
	t_miss = 1'b0;
	t_acv = 1'b0;
	t_for = 1'b0;
	t_fow = 1'b0;
	t_tb = 1'b0;
	if(phys | !dtb_ctl.en)
	  begin
	     t_pa = va[43:0];
	  end
	else if(!t_canon)
	  begin
	     t_acv = 1'b1;
	  end
	else if(t_sp2 | t_sp1 | t_sp0)
	  begin
	     t_pa = t_sp2 ? va[43:0] :
		    t_sp1 ? {{3{va[40]}}, va[40:0]} :
		    {14'd0, va[29:0]};
	     t_acv = (t_mode != 2'd0);
	  end
	else if(!w_tb_hit)
	  begin
	     t_miss = 1'b1;
	  end
	else
	  begin
	     t_pa = w_tb_pa;
	     t_acv = (!write & !t_re) | (t_wr & !t_we);
	     t_for = !t_acv & !write & w_for;
	     t_fow = !t_acv & t_wr & w_fow;
	     t_tb = !t_acv & !t_for & !t_fow;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     pa <= 'd0;
	     miss <= 1'b0;
	     acv <= 1'b0;
	     fo_r <= 1'b0;
	     fo_w <= 1'b0;
	     tb <= 1'b0;
	  end
	else
	  begin
	     pa <= t_pa[`IO_PA_WIDTH-1:0];
	     miss <= t_miss;
	     acv <= t_acv;
	     fo_r <= t_for;
	     fo_w <= t_fow;
	     tb <= t_tb;
	  end
	hit_idx <= w_tb_idx;
     end // always_ff@ (posedge clk)
endmodule // ev6_dxlate
