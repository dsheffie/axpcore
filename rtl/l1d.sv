`include "machine.vh"
`include "ev6.vh"
`include "rob.vh"
`include "alpha_fp.vh"

/* L1D : store buffer, LSU block/wake, inclusive-L2 probes, restart colour.
 *   - little endian: byte k of a line is bits 8k+7:8k and every load/store lane
 *     select uses the address directly;
 *   - cacheability = !PA<43> (alpha_pa_cached);
 *   - translation is the 21264 DTB (ev6_dxlate.sv), its result registered;
 *   - LDx_L/STx_C use the 21264 lock: one 64-byte block, not broken by this
 *     core's ordinary stores, cleared by the STx_C or clr_link_reg;
 *   - LDQ_U/STQ_U are aligned LD/SD : there are no unaligned-merge ops. */

`ifdef VERILATOR
import "DPI-C" function void record_l1d(input int req, 
					input int ack,
					input int ack_st,
					input int block,
					input int stall_reason);
/* co-sim store check: each store written into the array (PA + size-masked data),
 * compared by the harness against the golden ISS store stream (top.cc wr_log) */
import "DPI-C" function void wr_log(input longint pc, input int rob_ptr,
				    input longint unsigned addr,
				    input longint unsigned data, int is_atomic);
`endif

module l1d(clk,
`ifdef FORMAL_DPRELOAD
	   fml_pre_tag,
	   fml_pre_data,
`endif
	   reset,
	   state,
	   head_of_rob_ptr,
	   head_of_rob_ptr_valid,
	   clr_link_reg,
	   memq_empty,
	   dbg_rob_inflight,
	   drain_ds_complete,
	   dead_rob_mask,
	   flush_req,
	   flush_complete,
	   flush_cl_req,
	   flush_cl_addr,
	   flush_cl_inval,
	   probe_req,
	   probe_addr,
	   probe_colour,
	   probe_ack,
	   probe_dirty,
	   probe_data,
	   probe_wbif,
	   //inputs from core
	   core_mem_req_valid,
	   core_mem_req,
	   //outputs to core
	   core_mem_req_ack,
	   core_mem_rsp,
	   core_mem_rsp_valid,
	   core_mem_blk_valid,
	   core_mem_wake_valid,
	   core_mem_st_done_valid,
	   core_mem_st_done_idx,
	   lsu_sb,
	   dtb_ctl,
	   restart_color,
	   mem_color_busy,
	   mem_quiet,
	   //output to the memory system
	   mem_req_ack,
	   mem_req_valid, 
	   mem_req_addr, 
	   mem_req_colour,
	   mem_req_store_data, 
	   mem_req_opcode,
	   mem_req_cacheable,
	   mem_req_mask,
	   //reply from memory system
	   mem_rsp_valid,
	   mem_rsp_load_data,
	   mem_rsp_bad,
	   cache_accesses,
	   cache_hits
	   );

   localparam L1D_NUM_SETS = 1 << `LG_L1D_NUM_SETS;
   localparam L1D_CL_LEN = 1 << `LG_L1D_CL_LEN;
   localparam L1D_CL_LEN_BITS = 1 << (`LG_L1D_CL_LEN + 3);
   
   input logic clk;
   input logic reset;
   output logic [3:0] state;

   /* being at the ROB head is what makes an op non-speculative */
   input logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   input logic 			     head_of_rob_ptr_valid;
   /* 21264 lock flag clear: the core pulses this on trap delivery (it excludes
    * the TB-miss flows itself) */
   input logic			     clr_link_reg;
   output logic			     memq_empty;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);
   logic [2*N_ROB_ENTRIES-1:0] r_rob_inflight;   /* indexed {restart color, rob_ptr} */
   output logic [N_ROB_ENTRIES-1:0] dbg_rob_inflight;
   input logic 			     drain_ds_complete;
   input logic [(1<<`LG_ROB_ENTRIES)-1:0] dead_rob_mask;
   
   
   input logic flush_cl_req;
   input logic [`M_WIDTH-1:0] flush_cl_addr;
   input logic 		      flush_cl_inval;
   /* inclusive-l2-v2 stage B: back-invalidate probe from the L2, which is evicting a line
    * the L1D may hold (L1I/L1D miss eviction, alias, uncached hit, snoop).  The L2 holds probe_req/probe_addr until
    * probe_ack (a 1-cycle pulse); r_prb_seen keeps one held request from being answered
    * twice and clears when probe_req drops.  The probe is taken from ACTIVE or from any
    * state that is only waiting on the L2 -- never dependent on the L1D's own request
    * (rule R2 of INCLUSIVE_L2_PROTOCOL.md).  Hit: the line is invalidated and returned
    * (probe_dirty, probe_data) if dirty. */
   input logic 		      probe_req;
   input logic [`PA_WIDTH-1:0] probe_addr;
   input logic [`L1D_N_COLOUR-1:0] probe_colour;   /* stage C2: the set colour to probe (L2 pidx) */
   output logic 	      probe_ack;
   output logic 	      probe_dirty;
   output logic [127:0]       probe_data;
   /* D3: the dirty data in this ack is this L1D's own writeback (MEM_SW / MEM_WB) of the
    * probed line, issued but not yet taken by the L2 -- it will still arrive there */
   output logic 	      probe_wbif;
   input logic 		      flush_req;
   output logic 	      flush_complete;

   input logic core_mem_req_valid;
   input       mem_req_t core_mem_req;

   
   output logic core_mem_req_ack;
   output 	mem_rsp_t core_mem_rsp;
   output logic core_mem_rsp_valid;
   /* LSU replay: a simple load (lsu_hold) that cannot complete on its port-2 pass
    * returns a block code (core_mem_rsp.blk) instead of waiting in the l1d; its
    * miss-queue entry still reloads the line, and the port-1 pass then sends a
    * wakeup (core_mem_rsp.lsu_idx) instead of the data.  The LSU re-issues it. */
   output logic core_mem_blk_valid;
   output logic core_mem_wake_valid;
   /* a plain-store commit has been written (cache or device): free its LSU slot */
   output logic core_mem_st_done_valid;
   output logic [`LG_MEM_SCHED_ENTRIES-1:0] core_mem_st_done_idx;
   input 	lsu_sb_t lsu_sb;
   /* 21264 DTB controls and fill / invalidate ops, from exec */
   input 	ev6_dtb_ctl_t dtb_ctl;
   /* restart color: a request / queued op / response of the other color belongs
    * to a flushed era (commits exempt) -- dropped instead of drained */
   input logic	restart_color;
   /* an op of color c is still in flight here (the core's flip-back guard) */
   output logic [1:0] mem_color_busy;
   output logic       mem_quiet;       /* nothing accepted is still being worked on */

   input logic 	mem_req_ack;
   
   output logic mem_req_valid;
   output logic [(`IO_PA_WIDTH-1):0] mem_req_addr;
   output logic [`L1D_N_COLOUR-1:0] mem_req_colour;   /* stage C2: the colour of the set this line lives at */
   output logic [L1D_CL_LEN_BITS-1:0] mem_req_store_data;
   output logic [5:0] 			  mem_req_opcode;
   output logic				  mem_req_cacheable;
   output logic [15:0]			  mem_req_mask;
   
   input logic 				  mem_rsp_valid;
   input logic [L1D_CL_LEN_BITS-1:0] 	  mem_rsp_load_data;
   input logic 				  mem_rsp_bad;        /* uncached load answered with a bus error -> mchk */

   
   output logic [63:0] 			 cache_accesses;
   output logic [63:0] 			 cache_hits;

         
   localparam LG_WORDS_PER_CL = `LG_L1D_CL_LEN - 2;
   localparam LG_DWORDS_PER_CL = `LG_L1D_CL_LEN - 3;
   
   localparam WORDS_PER_CL = 1<<(LG_WORDS_PER_CL);
   /* Tag is taken down to LG_PG_SZ (not IDX_STOP) so it INCLUDES the alias bits
    * -- the index bits above the page offset (VIPT synonym bits).  At <=page-size
    * (4KB: IDX_STOP==LG_PG_SZ) this is identical to the old tag.  When the L1D is
    * larger than a page (8KB: IDX_STOP>LG_PG_SZ), including PA[12..] in the tag is
    * what lets the speculatively-VA-indexed port-2 read detect an alias as a tag
    * miss; it then replays through the (already physical) miss-queue retry, which
    * re-indexes with the physical address -> no synonym/duplicate lines can form.
    * (See machine.vh LG_L1D_NUM_SETS.) */
   localparam IDX_START = `LG_L1D_CL_LEN;
   localparam IDX_STOP  = `LG_L1D_CL_LEN + `LG_L1D_NUM_SETS;
   /* TAG_LSB = min(LG_PG_SZ, IDX_STOP).  For cache >= page the tag is still taken down to
    * LG_PG_SZ (carries the VIPT alias bits, unchanged).  For a SUB-page cache
    * (IDX_STOP < LG_PG_SZ) it extends down to IDX_STOP so PA[IDX_STOP..LG_PG_SZ-1] stays
    * tagged (no aliasing) and {tag,idx,offset} reconstructs the full PA_WIDTH address. */
   localparam TAG_LSB = (IDX_STOP < `LG_PG_SZ) ? IDX_STOP : `LG_PG_SZ;
   localparam LG_ALIAS_BITS = IDX_STOP - TAG_LSB;   // == max(0, IDX_STOP - LG_PG_SZ)
   localparam N_TAG_BITS = `PA_WIDTH - TAG_LSB;
`ifdef FORMAL_DPRELOAD
   /* FORMAL PRELOAD (d-side).  The flush walk normally writes valid=0 to every
    * set; here it writes valid=1 and fills tag/data from these FREE inputs, so a
    * load HITS immediately instead of needing a DRAM round trip.  Two payoffs:
    *  (1) REACHABILITY -- no fill latency, so interesting states arrive in a
    *      handful of cycles instead of the ~30 the DIVA controls needed.
    *  (2) It makes `dst_valid` LIVE.  The response only carries dst_valid on a
    *      CACHE-HIT reply (t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2),
    *      and a harness that cannot manufacture a hit leaves every response-field
    *      control CONSTANT-0 -- which is exactly why formal_l1d_rsp's c_dstv /
    *      c_ptr / c_rob / c_dat are all dead and its bad_p0 "proof" is vacuous.
    * These MUST be real ports, not undriven nets: the build does `setundef -zero`,
    * which would silently tie them to 0 (the phantom mem_req_ack trap).
    * OVER-APPROXIMATION: a free tag lets a line claim any address, so this admits
    * cache states no real fill sequence produces.  UNSAT is therefore sound; a SAT
    * counterexample must be checked for realizability before it is believed. */
   input logic [N_TAG_BITS-1:0]      fml_pre_tag;
   input logic [L1D_CL_LEN_BITS-1:0] fml_pre_data;
   /* INIT_CACHE is the RESET walk (INITIALIZE -> INIT_CACHE -> ACTIVE) and needs no
    * flush_req, so the preload happens automatically out of reset.  FLUSH_CACHE is
    * included so an explicit flush re-preloads rather than emptying the cache. */
   wire w_dpreload = ((r_state == INIT_CACHE) | (r_state == FLUSH_CACHE)) & t_mark_invalid;
`endif
   localparam WORD_START = 2;
   localparam WORD_STOP = WORD_START+LG_WORDS_PER_CL;
   localparam DWORD_START = 3;
   localparam DWORD_STOP = DWORD_START + LG_DWORDS_PER_CL;
  
   localparam N_MQ_ENTRIES = (1<<`LG_MRQ_ENTRIES);

   /* byte mask of an access within its 16-byte line.  Alpha accesses are naturally
    * aligned (LDQ_U/STQ_U arrive with addr[2:0] cleared; a misaligned one carries
    * bad_addr and never touches memory), so the mask is the access size shifted to
    * its offset.  A prefetch touches nothing. */
   function logic [15:0] make_mask(mem_req_t r);
      logic [15:0]		  t_m;
      t_m = ((r.op == MEM_SB) || (r.op == MEM_LBU)) ? 16'h0001 :
	    ((r.op == MEM_SH) || (r.op == MEM_LHU)) ? 16'h0003 :
	    ((r.op == MEM_SW) || (r.op == MEM_LW) || (r.op == MEM_LDS) ||
	     (r.op == MEM_LL) || (r.op == MEM_SC)) ? 16'h000f :
	    ((r.op == MEM_SD) || (r.op == MEM_LD) ||
	     (r.op == MEM_LLD) || (r.op == MEM_SCD)) ? 16'h00ff :
	    16'h0000;
      return t_m << r.addr[3:0];
   endfunction

function logic [L1D_CL_LEN_BITS-1:0] merge_cl32(logic [L1D_CL_LEN_BITS-1:0] cl, logic [31:0] w32, logic[LG_WORDS_PER_CL-1:0] pos);
   logic [L1D_CL_LEN_BITS-1:0] 		 cl_out;
   case(pos)
     2'd0:
       cl_out = {cl[127:32], w32};
     2'd1:
       cl_out = {cl[127:64], w32, cl[31:0]};
     2'd2:
       cl_out = {cl[127:96], w32, cl[63:0]};
     2'd3:
       cl_out = {w32, cl[95:0]};
   endcase // case (pos)
   return cl_out;
endfunction

function logic [31:0] select_cl32(logic [L1D_CL_LEN_BITS-1:0] cl, logic[LG_WORDS_PER_CL-1:0] pos);
   logic [31:0] 			 w32;
   case(pos)
     2'd0:
       w32 = cl[31:0];
     2'd1:
       w32 = cl[63:32];
     2'd2:
       w32 = cl[95:64];
     2'd3:
       w32 = cl[127:96];
   endcase // case (pos)
   return w32;
endfunction


function logic [L1D_CL_LEN_BITS-1:0] merge_cl64(logic [L1D_CL_LEN_BITS-1:0] cl, logic [63:0] w64, logic [LG_DWORDS_PER_CL-1:0] pos);
   logic [L1D_CL_LEN_BITS-1:0] cl_out;
   case(pos)
     1'd0:
       cl_out = {cl[127:64], w64};
     1'd1:
       cl_out = {w64, cl[63:0]};
   endcase
   return cl_out;
endfunction

function logic [63:0] select_cl64(logic [L1D_CL_LEN_BITS-1:0] cl, logic [LG_DWORDS_PER_CL-1:0] pos);
   logic [63:0] w64;
   case(pos)
     1'd0:
       w64 = cl[63:0];
     1'd1:
       w64 = cl[127:64];
   endcase
   return w64;
endfunction
   
   logic 				  r_got_req, r_last_wr, n_last_wr;
   logic 				  r_last_rd, n_last_rd;
   logic 				  r_got_req2, r_last_wr2, n_last_wr2;
   logic 				  r_last_rd2, n_last_rd2;
   
   logic 				  rr_got_req, rr_last_wr, rr_is_retry, rr_did_reload;

   logic 				  r_lock_cache, n_lock_cache;
   
   logic [`LG_MRQ_ENTRIES:0] 		  r_n_inflight;   


   
   //1st read port
   logic [`LG_L1D_NUM_SETS-1:0] 	  t_cache_idx, r_cache_idx, rr_cache_idx;
   logic [N_TAG_BITS-1:0] 		  t_cache_tag, r_cache_tag, r_tag_out;
   logic [N_TAG_BITS-1:0] 		  rr_cache_tag;
   /* PA of the line read out on port 1 (writeback / invalidate address).  The tag
    * carries the alias bits (PA above the page offset), so only the in-page index bits
    * come from r_cache_idx: the line's PA no longer depends on WHERE it is stored,
    * which is what lets stage C store lines at their VA index. */
   localparam IDX_IN_PG = TAG_LSB - IDX_START;
   wire [`IO_PA_WIDTH-1:0] 		  w_line_pa = {{(`IO_PA_WIDTH-`PA_WIDTH){1'b0}}, r_tag_out, r_cache_idx[IDX_IN_PG-1:0], {`LG_L1D_CL_LEN{1'b0}}};
   /* the in-page part of a set index; the bits above it are the set's colour */
   localparam [`LG_L1D_NUM_SETS-1:0] IDX_PG_MASK = (1 << IDX_IN_PG) - 1;
   localparam N_COLOUR = `L1D_N_COLOUR;
   logic 				  r_valid_out, r_dirty_out;
   logic [L1D_CL_LEN_BITS-1:0] 		  r_array_out, t_data, t_data2;
   
   //2nd read port
   logic [`LG_L1D_NUM_SETS-1:0] 	  t_cache_idx2, r_cache_idx2;
   logic [N_TAG_BITS-1:0] 		  t_cache_tag2, r_cache_tag2, r_tag_out2;
   logic 				  r_valid_out2, r_dirty_out2;
   logic [L1D_CL_LEN_BITS-1:0] 		  r_array_out2;
   
   
   logic [`LG_L1D_NUM_SETS-1:0] 	  t_miss_idx, r_miss_idx;
   logic [`M_WIDTH-1:0] 		  t_miss_addr, r_miss_addr;

   //write port   
   logic [`LG_L1D_NUM_SETS-1:0] 	  t_array_wr_addr;
   logic [L1D_CL_LEN_BITS-1:0] 		  t_array_wr_data, r_array_wr_data;

   logic 				  t_array_wr_en;
		  

   logic 				  r_flush_req, n_flush_req;
   logic 				  r_flush_cl_req, n_flush_cl_req;
   logic 				  r_flush_complete, n_flush_complete;
   

   logic [31:0] 			  t_w32;
   logic [31:0] 			  t_w32_2;

   logic 				  t_got_rd_retry, t_port2_hit_cache;
`ifdef L1D_PORT2_ALWAYS_MISS
   wire 				  w_p2_force_miss = 1'b1;
`else
   wire 				  w_p2_force_miss = 1'b0;
`endif
      
   logic 				  t_mark_invalid;
   logic 				  t_wr_array;
   logic 				  t_hit_cache;
   logic 				  t_rsp_dst_valid;
   logic 				  t_rsp_fp_dst_valid;
   logic [63:0] 			  t_rsp_data;
   
   logic 				  t_hit_cache2;
   logic 				  t_rsp_dst_valid2;
   logic 				  t_rsp_fp_dst_valid2;
   logic [63:0] 			  t_rsp_data2;


   
   logic [L1D_CL_LEN_BITS-1:0] 		  t_array_data;
   
   logic [`M_WIDTH-1:0] 		  t_addr;
   logic 				  t_got_req, t_got_req2;
   logic 				  t_got_miss;
   logic 				  t_push_miss;
   
   logic 				  t_mh_block, t_cm_block, t_cm_block2,
					  t_cm_block_stall;

   logic 				  r_must_forward, r_must_forward2;
      
   logic 				  n_inhibit_write, r_inhibit_write;
   logic 				  t_got_non_mem, r_got_non_mem;

   logic 				  t_ucld_dead_drop;
      
   logic 				  n_is_retry, r_is_retry;
   logic 				  r_q_priority, n_q_priority;
   
   logic 				  n_core_mem_rsp_valid, r_core_mem_rsp_valid;
   logic 				  n_core_mem_blk_valid, r_core_mem_blk_valid;
   logic 				  n_core_mem_wake_valid, r_core_mem_wake_valid;
   logic 				  n_core_mem_st_done_valid, r_core_mem_st_done_valid;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] 	  n_core_mem_st_done_idx, r_core_mem_st_done_idx;
   mem_rsp_t n_core_mem_rsp, r_core_mem_rsp;

   /* DTB fault outputs, registered in lockstep with w_mapped_addr (see the DTB
    * PLACEHOLDER below): constant 0 until the 21264 DTB stage drives them */
   wire        r_dtb_miss, r_dtb_acv, r_dtb_fo_r, r_dtb_fo_w;
   /* VIVT L1D: registered with them, the access went through DTB array 0 (no fault) and
    * the entry that translated it; the DTB's ok vectors and PTE write (ev6_dxlate) */
   wire        r_dtb_tb;
   wire [$clog2(`EV6_TB_ENTRIES)-1:0] r_dtb_idx;
   wire [`EV6_TB_ENTRIES-1:0] w_dtb_okr, w_dtb_okw;
   wire        w_dtb_wr_valid;
   wire [$clog2(`EV6_TB_ENTRIES)-1:0] w_dtb_wr_idx;
   wire [76:0] w_dtb_wr_xl;
`ifdef VIVT_L1D_FAST
   /* stage B: the DTB translates the REGISTERED port-2 request (r_req2) and its registered
    * outputs (w_cam_*) belong to the replay cycle.  The names the port-2 logic reads
    * (w_mapped_addr, r_dtb_*) are a mux: a physical or superpage access -> its direct
    * translation; a VIVT fast hit -> the line (PA tag, translation legal by the key); the
    * replay cycle -> the CAM. */
   wire [`IO_PA_WIDTH-1:0] w_cam_pa;
   wire        w_cam_miss, w_cam_acv, w_cam_for, w_cam_fow, w_cam_tb;
   wire [$clog2(`EV6_TB_ENTRIES)-1:0] w_cam_idx;
   logic       w_p2_stall;    /* port-2 pass with no translation yet: say nothing, replay */
   logic       r_park;        /* r_req2 is held for a re-inject (r_got_req2 is low) */
   logic       r_vv_replay;   /* this port-2 pass is the replay: the CAM outputs are its */
   logic       t_reinj2;      /* port 2 re-reads the set for the held r_req2 */
   /* always park: a stalled pass re-injects no earlier than the next cycle, so the hold
    * mux and the accept below see only the r_park flop */
   wire        w_p2_hold = r_park;
`else
   wire        w_p2_hold = 1'b0;   /* no stage B: port 2 never holds a request */
`endif

      
   mem_req_t n_req, r_req, t_req;
   mem_req_t n_req2, r_req2;

   mem_req_t r_mem_q[N_MQ_ENTRIES-1:0];
   logic [`LG_MRQ_ENTRIES:0] r_mq_head_ptr, n_mq_head_ptr;
   logic [`LG_MRQ_ENTRIES:0] r_mq_tail_ptr, n_mq_tail_ptr;
   logic [`LG_MRQ_ENTRIES:0] t_mq_tail_ptr_plus_one;

   
   logic [N_MQ_ENTRIES-1:0] r_mq_addr_valid;
   logic [IDX_STOP-IDX_START-1:0] r_mq_addr[N_MQ_ENTRIES-1:0];
   /* per-MQ-entry byte mask: only STORES carry a mask;
    * loads store 0.  Used to refine the port-2 same-set hazard from set-index-only
    * to set-index AND byte-overlap so disjoint-byte accesses no longer serialize. */
   logic [15:0] 		 r_mq_mask[N_MQ_ENTRIES-1:0];
  
   
   mem_req_t t_mem_tail, t_mem_head;
   logic 	mem_q_full, mem_q_empty, mem_q_almost_full;
   
   typedef enum logic [4:0] {INITIALIZE = 'd0, //0
			     INIT_CACHE = 'd1, //1
			     ACTIVE = 'd2, //2
                             INJECT_RELOAD = 'd3, //3
			     WAIT_INJECT_RELOAD = 'd4, //4
                             FLUSH_CACHE = 'd5, //5
                             FLUSH_CACHE_WAIT = 'd6, //6
			     FLUSH_CACHE_LAST_WAIT = 'd7, //6
                             FLUSH_CL = 'd8,
                             FLUSH_CL_WAIT = 'd9,
                             HANDLE_RELOAD = 'd10,
			     INJECT_UNCACHE_STORE = 'd11,
			     INJECT_UNCACHE_LOAD = 'd12,
			     UNCACHE_WB = 'd13,
			     /* 'd14-'d18 are unused; PROBE_CHK keeps its encoding for
			      * trace decoders. */
			     PROBE_CHK = 'd19
                             } state_t;

   
   state_t r_state, n_state;
   /* stage B probe state */
   logic 		      r_prb_seen, n_prb_seen;
   logic 		      r_prb_ack, n_prb_ack;
   logic 		      r_prb_dirty, n_prb_dirty;
   logic 		      r_prb_wbif, n_prb_wbif;
   logic [127:0] 	      r_prb_data, n_prb_data;
   state_t 		      r_prb_ret, n_prb_ret;
   logic [`LG_L1D_NUM_SETS-1:0] r_prb_save, n_prb_save;
   logic [`PA_WIDTH-1:TAG_LSB] r_prb_tag, n_prb_tag;
   logic 		      t_prb_pend, t_prb_ok_state, t_prb_hit;
`ifdef VERILATOR
   /* stage B probe statistics (sim only) */
   logic [63:0] r_dbg_prb, r_dbg_prb_hit, r_dbg_prb_dirty;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dbg_prb <= 'd0;
	     r_dbg_prb_hit <= 'd0;
	     r_dbg_prb_dirty <= 'd0;
	  end
	else if(r_state == PROBE_CHK)
	  begin
	     r_dbg_prb <= r_dbg_prb + 'd1;
	     r_dbg_prb_hit <= r_dbg_prb_hit + (t_prb_hit ? 'd1 : 'd0);
	     r_dbg_prb_dirty <= r_dbg_prb_dirty + ((t_prb_hit && r_dirty_out) ? 'd1 : 'd0);
	  end
     end
   final
     begin
	$display("[PROBE] L1D probes %0d, hit %0d, dirty %0d", r_dbg_prb, r_dbg_prb_hit, r_dbg_prb_dirty);
     end
`endif
   assign probe_ack = r_prb_ack;
   assign probe_dirty = r_prb_dirty;
   assign probe_wbif = r_prb_wbif;
   assign probe_data = r_prb_data;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_prb_seen <= 1'b0;
	     r_prb_ack <= 1'b0;
	     r_prb_dirty <= 1'b0;
	     r_prb_wbif <= 1'b0;
	     r_prb_data <= 'd0;
	     r_prb_ret <= ACTIVE;
	     r_prb_save <= 'd0;
	     r_prb_tag <= 'd0;
	  end
	else
	  begin
	     r_prb_seen <= n_prb_seen;
	     r_prb_ack <= n_prb_ack;
	     r_prb_dirty <= n_prb_dirty;
	     r_prb_wbif <= n_prb_wbif;
	     r_prb_data <= n_prb_data;
	     r_prb_ret <= n_prb_ret;
	     r_prb_save <= n_prb_save;
	     r_prb_tag <= n_prb_tag;
	  end
     end
   logic 	t_pop_mq;
   logic 	n_reload_issue, r_reload_issue;
   logic 	n_did_reload, r_did_reload;
   logic 	n_uncache_wb_dirty, r_uncache_wb_dirty;

   /* debug/trace-only observability port (kept 4b); r_state is 5b, so
    * PROBE_CHK=19 aliases 3 in the trace. */
   assign state = r_state[3:0];
   /* both restart colors folded: "this rob slot has an l1d op in flight" */
   assign dbg_rob_inflight = r_rob_inflight[N_ROB_ENTRIES-1:0] | r_rob_inflight[2*N_ROB_ENTRIES-1:N_ROB_ENTRIES];
   
   logic	r_mem_req_cacheable, n_mem_req_cacheable;
   logic [15:0]	t_mem_req_mask, r_mem_req_mask, n_mem_req_mask;
   
   logic	r_mem_req_valid, n_mem_req_valid;
   logic [(`IO_PA_WIDTH-1):0] r_mem_req_addr, n_mem_req_addr;
   /* stage C2: the L1D set a request's line lives in travels WITH the request
    * (port 2 -> MQ -> r_req -> fill), instead of being re-derived from the PA.
    * C2a: always the PA index (cycle-identical); C2b: the VA index. */
   logic [`LG_L1D_NUM_SETS-1:0] r_mem_req_idx, n_mem_req_idx;   /* the fill's set */
   logic [`LG_L1D_NUM_SETS-1:0] r_req_idx, n_req_idx;           /* r_req's set */
   logic [`LG_L1D_NUM_SETS-1:0] t_req2_idx;                     /* r_req2's set */
   logic [`LG_L1D_NUM_SETS-1:0] t_mq_push_idx;
   logic [L1D_CL_LEN_BITS-1:0] r_mem_req_store_data, n_mem_req_store_data;
   
   logic [5:0] 		       r_mem_req_opcode, n_mem_req_opcode;
   logic [63:0] 	       n_cache_accesses, r_cache_accesses;
   logic [63:0] 	       n_cache_hits, r_cache_hits;

   wire [`IO_PA_WIDTH-1:0]      w_mapped_addr;   /* full PA : PA<43> picks uncached */
   /* port-2 tag is the TRANSLATED physical tag (w_mapped_addr), not the VA tag
    * (r_cache_tag2).  Aligned with r_tag_out2/r_req2 (both clocked off the same
    * port-2 request). */
   wire [N_TAG_BITS-1:0]     w_tlb_tag2 = w_mapped_addr[`PA_WIDTH-1:TAG_LSB];
   
   
   logic [31:0] 			 r_cycle;
   assign flush_complete = r_flush_complete;
   assign mem_req_addr = r_mem_req_addr;
   assign mem_req_colour = N_COLOUR'(r_mem_req_idx >> IDX_IN_PG);
   assign mem_req_store_data = r_mem_req_store_data;
   assign mem_req_opcode = r_mem_req_opcode;
   assign mem_req_valid = r_mem_req_valid;
   assign mem_req_cacheable = r_mem_req_cacheable;
   assign mem_req_mask = r_mem_req_mask;

   /* w_* = the l1d's own view of what it answered (counts every answer);
    * core_mem_* = the same, minus answers for a flushed era (restart color) */
   logic w_rsp_v, w_blk_v, w_wake_v;
   mem_rsp_t w_rsp;
   logic t_req_stale, t_mq_stale_drop, t_mq_stale_owed;
`ifdef REG_L1D_RSP
   /* registered response; see REG_L1D_RSP in machine.vh */
   assign w_rsp_v = r_core_mem_rsp_valid;
   assign w_blk_v = r_core_mem_blk_valid;
   assign w_wake_v = r_core_mem_wake_valid;
   assign w_rsp = r_core_mem_rsp;
   assign core_mem_st_done_valid = r_core_mem_st_done_valid;
   assign core_mem_st_done_idx = r_core_mem_st_done_idx;
`else
   assign w_rsp_v = n_core_mem_rsp_valid;
   assign w_blk_v = n_core_mem_blk_valid;
   assign w_wake_v = n_core_mem_wake_valid;
   assign w_rsp = n_core_mem_rsp;
   assign core_mem_st_done_valid = n_core_mem_st_done_valid;
   assign core_mem_st_done_idx = n_core_mem_st_done_idx;
`endif
   wire w_rsp_stale = (w_rsp.restart_id != restart_color);
   assign core_mem_rsp_valid = w_rsp_v & !w_rsp_stale;
   assign core_mem_blk_valid = w_blk_v & !w_rsp_stale;
   assign core_mem_wake_valid = w_wake_v & !w_rsp_stale;
   always_comb
     begin
	core_mem_rsp = w_rsp;
	core_mem_rsp.dst_valid = w_rsp.dst_valid & !w_rsp_stale;   /* no PRF write / forward */
     end
`ifdef VERILATOR
   /* coverage (sim only) : answers dropped as stale - a dead op of a flushed
    * color answered after the restart (the color-based restart's own path) */
   logic [63:0] r_dbg_stale;
   always_ff@(posedge clk)
     begin
	r_dbg_stale <= reset ? 'd0 : (r_dbg_stale + (((w_rsp_v | w_blk_v | w_wake_v) & w_rsp_stale) ? 'd1 : 'd0));
     end
   final
     begin
	$display("[STALE] answers dropped as stale %0d", r_dbg_stale);
     end
`endif
   
   assign cache_accesses = r_cache_accesses;
   assign cache_hits = r_cache_hits;

   wire					 w_cacheable_mem_rsp_valid = (r_state == INJECT_RELOAD) & 
					 mem_rsp_valid;
   /* fill -> load bypass: the simple load that owns this fill takes its data from
    * the fill itself (no array write + port-1 re-lookup + registered hit).  Its
    * ordering checks were all made on its first pass (an overlapping older LSU store
    * blocks it BLK_SB_*, an MQ store is ahead of it), and the L1D held no copy, so
    * the fill is current.  If a port-2 op answers this cycle (they share the
    * response), the bypass response goes out next cycle from r_fill_rsp: no
    * port-2 request is accepted on the fill cycle and the MQ's next pop answers a
    * cycle later, so that slot is always free. */
   wire					 w_fill_bypass = w_cacheable_mem_rsp_valid &
					 (r_mem_req_opcode == MEM_LW) &
					 r_req.lsu_hold & !r_req.is_store;
   mem_rsp_t				 t_fill_rsp, r_fill_rsp;
   /* start the fill straight from the port-2 miss (no MQ pop + port-1 re-lookup) */
   logic				 t_direct_fill_ok, t_direct_fill;
   logic				 n_fill_rsp_pend, r_fill_rsp_pend;
   
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : (r_cycle + 'd1);
     end
   
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mq_head_ptr <= 'd0;
	     r_mq_tail_ptr <= 'd0;
	  end
	else
	  begin
	     r_mq_head_ptr <= n_mq_head_ptr;
	     r_mq_tail_ptr <= n_mq_tail_ptr;
	  end
     end // always_ff@ (posedge clk)

   logic [N_ROB_ENTRIES-1:0] r_missed;

   /* 21264 LDx_L/STx_C lock: a lock flag and the 64-byte block it covers
    * (PA & ~63), from the translated PA.  Set by LDx_L, an STx_C succeeds iff the
    * flag is set and its block matches; the STx_C itself clears the flag (pass or
    * fail), as does clr_link_reg.  This core's ordinary stores do NOT clear it --
    * the 21264 does not either (the lock is broken only by another agent's write
    * to the block; with no external writers that is moot here). */
   localparam LG_LOCK_BLK = 6;
   logic r_link_reg_val;
   logic [`PA_WIDTH-1:LG_LOCK_BLK] r_link_reg;
   wire w_match_link2 = r_link_reg_val &&
                        (r_link_reg == w_mapped_addr[`PA_WIDTH-1:LG_LOCK_BLK]);
   /* the port-2 op belongs to a flushed path: the drain is still on, or (VIVT stage B: it
    * was held in r_park across the restart) its era is over.  Answer and forget it on this
    * pass -- replaying it into the new era loses its answer, and a store would write a
    * store-buffer slot the new era may own (r9999 e5d1871).  Commits are never dead. */
`ifdef VIVT_L1D_FAST
   wire w_p2_dead = !r_req2.commit && (drain_ds_complete || (r_req2.restart_id != restart_color));
   wire w_p2_go = !w_p2_stall;
`else
   wire w_p2_dead = drain_ds_complete;
   wire w_p2_go = 1'b1;
`endif


   always_ff@(posedge clk)
     begin
	if(reset || clr_link_reg)
	  begin
	     r_link_reg_val <= 1'b0;
	     r_link_reg <= 'd0;
	  end
	/* tracked at the IN-ORDER first pass (port 2 = core_mem_req ingress); misses
	 * replay via port 1, which is OOO and must NOT touch the lock.  An LDx_L that
	 * blocks re-issues and sets it again on its next port-2 pass. */
	else if(r_got_req2 && w_p2_go && !w_p2_dead && (r_req2.op == MEM_LL || r_req2.op == MEM_LLD))
	  begin
	     r_link_reg_val <= 1'b1;
	     r_link_reg <= w_mapped_addr[`PA_WIDTH-1:LG_LOCK_BLK];
	  end
	else if(n_core_mem_rsp_valid && r_got_req2 && w_p2_go && !r_req2.commit &&
		(r_req2.op == MEM_SC || r_req2.op == MEM_SCD))
	  begin
	     /* STx_C: clear at its response, after the w_match_link2 check */
	     r_link_reg_val <= 1'b0;
	  end
     end // always_ff


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_n_inflight <= 'd0;
	  end
	else
	  begin
	     /* a cache-owned block (MISS / ST_CONFLICT) stays counted until its wakeup,
	      * so memq_empty (the drain condition) cannot assert while one is owed */
	     r_n_inflight <= r_n_inflight + {{`LG_MRQ_ENTRIES{1'b0}}, t_got_req2}
			     - {{`LG_MRQ_ENTRIES{1'b0}}, (w_rsp_v | w_wake_v | (w_blk_v & w_rsp.blk[2]))}
			     - {{`LG_MRQ_ENTRIES{1'b0}}, core_mem_st_done_valid}
			     - {{`LG_MRQ_ENTRIES{1'b0}}, t_mq_stale_owed};
	  end
     end // always_ff@ (posedge clk)

   

   
   
   always_comb
     begin
	n_mq_head_ptr = r_mq_head_ptr;
	n_mq_tail_ptr = r_mq_tail_ptr;
	t_mq_tail_ptr_plus_one = r_mq_tail_ptr + 'd1;
	
	if(t_push_miss)
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	  end
	
	if(t_pop_mq)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
	
	t_mem_head = r_mem_q[r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0]];
	
	mem_q_empty = (r_mq_head_ptr == r_mq_tail_ptr);
	
	mem_q_full = (r_mq_head_ptr != r_mq_tail_ptr) &&
		     (r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0] == r_mq_tail_ptr[`LG_MRQ_ENTRIES-1:0]);
	
	mem_q_almost_full = (r_mq_head_ptr != t_mq_tail_ptr_plus_one) &&
			    (r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0] == t_mq_tail_ptr_plus_one[`LG_MRQ_ENTRIES-1:0]);
	
	
     end // always_comb


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_missed <= 'd0;
	  end
	else
	  begin
	     if(t_push_miss && !r_req2.commit)
	       begin
		  r_missed[r_req2.rob_ptr] <= !t_port2_hit_cache;
	       end
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rob_inflight <= 'd0;
	  end
	else
	  begin
	     if(t_direct_fill)
	       begin
		  r_rob_inflight[{r_req2.restart_id, r_req2.rob_ptr}] <= 1'b1;
	       end
	     if(r_got_req2 && !drain_ds_complete && t_push_miss && !r_req2.commit)
	       begin
		  //$display("rob entry %d enters at cycle %d", r_req2.rob_ptr, r_cycle);
		  
		  if(r_rob_inflight[{r_req2.restart_id, r_req2.rob_ptr}] == 1'b1)
		    $display("entry %d should not be inflight\n", r_req2.rob_ptr);
		  
		  r_rob_inflight[{r_req2.restart_id, r_req2.rob_ptr}] <= 1'b1;
	       end
	     if(r_got_req && r_valid_out && (r_tag_out == r_cache_tag) && !r_req.commit)
	       begin
		  //$display("rob entry %d leaves at cycle %d", r_req.rob_ptr, r_cycle);
		  //if(r_rob_inflight[{r_req.restart_id, r_req.rob_ptr}] == 1'b0) 
		  //$display("huh %d should be inflight....\n", r_req.rob_ptr);
		  
		  r_rob_inflight[{r_req.restart_id, r_req.rob_ptr}] <= 1'b0;
	       end
	     else if(w_fill_bypass)
	       begin
		  r_rob_inflight[{r_req.restart_id, r_req.rob_ptr}] <= 1'b0;
	       end
	     else if((r_state == INJECT_UNCACHE_STORE | r_state == INJECT_UNCACHE_LOAD) & mem_rsp_valid & !r_req.commit)
	       begin
		  //if(r_rob_inflight[{r_req.restart_id, r_req.rob_ptr}] == 1'b0) 
		  //$display("huh %d should be inflight....\n", r_req.rob_ptr);
		  
		  r_rob_inflight[{r_req.restart_id, r_req.rob_ptr}] <= 1'b0;
	       end
	     if(t_mq_stale_drop)
	       begin
		  r_rob_inflight[{t_mem_head.restart_id, t_mem_head.rob_ptr}] <= 1'b0;
	       end
	     if(t_ucld_dead_drop)
	       begin
		  r_rob_inflight[{r_req.restart_id, r_req.rob_ptr}] <= 1'b0;
	       end
	  end
     end

   mem_req_t t_remapped_req2;
   always_comb
     begin
	t_remapped_req2 = r_req2;
	t_remapped_req2.addr = {{(`M_WIDTH-`IO_PA_WIDTH){1'b0}}, w_mapped_addr};
`ifdef L1D_PA_INDEX
	t_req2_idx = w_mapped_addr[IDX_STOP-1:IDX_START];   /* (old behaviour) the PA set */
`else
	/* stage C2: lines live at their VA set -- the set port 2 already read.  A
	 * synonym (same PA, other colour) misses here and the L2 probes the old copy. */
	t_req2_idx = r_req2.addr[IDX_STOP-1:IDX_START];
`endif
	/* Alpha cacheability is the translated PA's bit 43 (alpha_pa_cached), ANDed
	 * with exec's pre-translation hint.  w_mapped_addr is registered in lockstep
	 * with r_req2, so it lines up here. */
`ifdef FORCE_UNCACHED
	t_remapped_req2.cached = 1'b0;   /* SCIENCE: force ALL data traffic uncached */
`else
	t_remapped_req2.cached = r_req2.cached & alpha_pa_cached(w_mapped_addr);
`endif
     end

   /* ---------------- LSU store buffer (payload only) ----------------
    * One slot per LSU entry.  A plain store's port-2 pass (translation, fault
    * check, early ack) writes its PA/mask/op/cacheability here; its data arrives
    * separately from the LSU (lsu_sb.data_*).  The LSU owns liveness, age,
    * retirement and drain; a load compares against the slots its LSU entry saw as
    * older stores at issue (lsu_older_st), still holding the same store (epoch). */
   localparam N_LSU = 1 << `LG_MEM_SCHED_ENTRIES;
   logic [`IO_PA_WIDTH-1:0] r_sb_pa[N_LSU-1:0];
   logic [`LG_L1D_NUM_SETS-1:0] r_sb_idx[N_LSU-1:0];   /* the store's L1D set (C2) */
   logic [15:0] 	 r_sb_mask[N_LSU-1:0];
   mem_op_t		 r_sb_op[N_LSU-1:0];
   logic [N_LSU-1:0] 	 r_sb_cached;
   logic [N_LSU-1:0] 	 r_sb_scok;       /* STx_C: lock flag held at the address pass */
   logic [63:0] 	 r_sb_data[N_LSU-1:0];
   logic 		 t_sb_wr;
   /* pipetrace: the port-2 / port-1 outcome for this cycle's op (0 = none) */
   logic [7:0] 		 t_pt2, t_pt1;
   logic 		 t_p2_ok, t_p2_accept;
   /* hit-under-miss: the port-2 request was read from the set being filled */
   logic 		 r_fill_conflict2;

   always_ff@(posedge clk)
     begin
	if(t_sb_wr)
	  begin
	     r_sb_pa[r_req2.lsu_idx] <= w_mapped_addr;
	     r_sb_idx[r_req2.lsu_idx] <= t_req2_idx;
	     r_sb_mask[r_req2.lsu_idx] <= make_mask(r_req2);
	     r_sb_op[r_req2.lsu_idx] <= r_req2.op;
	     r_sb_cached[r_req2.lsu_idx] <= t_remapped_req2.cached;
	     r_sb_scok[r_req2.lsu_idx] <= w_match_link2;
	  end
	if(lsu_sb.data_valid)
	  begin
	     r_sb_data[lsu_sb.data_idx] <= lsu_sb.data;
	  end
     end // always_ff@ (posedge clk)

   /* a store's bytes placed in a 16B line (byte k at bits 8k+7:8k), as the port-1
    * merge writes them (little endian: no byte swap) */
   function logic [L1D_CL_LEN_BITS-1:0] sb_line(mem_op_t op, logic [3:0] off, logic [63:0] d);
      logic [L1D_CL_LEN_BITS-1:0] l;
      l = (op == MEM_SB) ? {120'd0, d[7:0]} :
	  (op == MEM_SH) ? {112'd0, d[15:0]} :
	  (op == MEM_SW) ? {96'd0, d[31:0]} :
	  {64'd0, d};
      return l << {off, 3'd0};
   endfunction

   function logic [L1D_CL_LEN_BITS-1:0] expand_mask(logic [15:0] m);
      logic [L1D_CL_LEN_BITS-1:0] e;
      for(integer b = 0; b < 16; b = b + 1)
	begin
	   e[b*8 +: 8] = {8{m[b]}};
	end
      return e;
   endfunction

   logic [N_LSU-1:0] r_sb_row, t_sb_older, t_sb_match, t_sb_youngest;
   logic [N_LSU-1:0] t_sb_omatch, t_sb_tageq;
   logic 				   t_sb_yfull;
   logic [15:0] 	 r_ld_mask2;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] t_sb_y;
   logic 				   t_sb_fwd, t_sb_blk;
   blk_code_t				   t_sb_code;
   logic [N_LSU-1:0] 			   t_sb_blk_st;
   logic [L1D_CL_LEN_BITS-1:0] 		   t_sb_line, t_sb_bytes;
   logic 				   w_sb_fwd_op;

   /* r_req2's byte mask and LSU age-matrix row, computed a cycle early so the
    * store-buffer compare starts from flops.  A row one cycle stale is safe under the
    * live mask: a freed slot is invalid for at least a cycle before it is reallocated. */
   always_ff@(posedge clk)
     begin
	/* this is n_req2, written as a late select: the accept (t_got_req2) arrives last */
	r_sb_row <= t_got_req2 ? lsu_sb.matrix[core_mem_req.lsu_idx*N_LSU +: N_LSU] :
		    lsu_sb.matrix[r_req2.lsu_idx*N_LSU +: N_LSU];
	r_ld_mask2 <= t_got_req2 ? make_mask(core_mem_req) : r_ld_mask2;
     end // always_ff@ (posedge clk)

   always_comb
     begin
	t_sb_y = 'd0;
	for(integer j = 0; j < N_LSU; j = j + 1)
	  begin
	     /* still the same older store: its bit in the load's LSU age-matrix row drops when
	      * the slot is freed and a reuse never sets it again.  (A 1-bit slot epoch aliases
	      * when the slot is reused twice while the load waits to compare: the load then
	      * blocks on a store younger than itself.) */
	     t_sb_older[j] = r_req2.lsu_older_st[j] & lsu_sb.live[j] & r_sb_row[j];
	     /* split the line compare: the in-page part comes from r_req2 (a flop, and the
	      * same in the VA and the PA), the tag part from w_mapped_addr (under VIVT the
	      * L1D tag BRAM output).  Only the cheap tag compare sits after the BRAM. */
	     t_sb_omatch[j] = t_sb_older[j] &
			      (r_sb_pa[j][TAG_LSB-1:`LG_L1D_CL_LEN] == r_req2.addr[TAG_LSB-1:`LG_L1D_CL_LEN]) &
			      (|(r_sb_mask[j] & r_ld_mask2));
	     /* the full PA : an I/O store must not match a DRAM load with the same low bits */
	     t_sb_tageq[j] = (r_sb_pa[j][`IO_PA_WIDTH-1:TAG_LSB] == w_mapped_addr[`IO_PA_WIDTH-1:TAG_LSB]);
	     t_sb_match[j] = t_sb_omatch[j] & t_sb_tageq[j];
	  end
	/* the youngest page-offset-overlapping older store, picked without the tag (so the
	 * select and the store-buffer reads below start from flops).  It forwards only if
	 * its tag matches too; a full match behind a younger offset-only match (page-offset
	 * aliasing) cannot forward and blocks, as any unforwardable match does. */
	for(integer j = 0; j < N_LSU; j = j + 1)
	  begin
	     t_sb_youngest[j] = t_sb_omatch[j] &
				((t_sb_omatch & ~lsu_sb.matrix[j*N_LSU +: N_LSU] & ~(1 << j)) == 'd0);
	     if(t_sb_youngest[j])
	       begin
		  t_sb_y = j[`LG_MEM_SCHED_ENTRIES-1:0];
	       end
	  end
	/* the youngest overlapping store is a whole-access store sb_line can place
	 * (STx_C never forwards: the load waits for its drain) */
	w_sb_fwd_op = (r_sb_op[t_sb_y] == MEM_SB) | (r_sb_op[t_sb_y] == MEM_SH) |
		      (r_sb_op[t_sb_y] == MEM_SW) | (r_sb_op[t_sb_y] == MEM_SD);
	t_sb_line = sb_line(r_sb_op[t_sb_y], r_sb_pa[t_sb_y][3:0], r_sb_data[t_sb_y]);
	t_sb_bytes = expand_mask(r_sb_mask[t_sb_y]);
	t_sb_yfull = |(t_sb_youngest & t_sb_tageq);
	/* forward when the youngest overlapping older store covers every load byte */
	t_sb_fwd = t_sb_yfull & lsu_sb.data_ok[t_sb_y] & r_sb_cached[t_sb_y] & t_remapped_req2.cached &
		   w_sb_fwd_op &
		   ((r_ld_mask2 & ~r_sb_mask[t_sb_y]) == 16'd0);
	/* an uncached load waits for EVERY older store (device ordering); a cached
	 * one only for overlapping stores it cannot forward from */
	t_sb_blk = r_req2.lsu_hold & !r_req2.is_store &
		   (t_remapped_req2.cached ? ((|t_sb_match) & !t_sb_fwd) : (|t_sb_older));
	t_sb_code = BLK_SB_CONFLICT;
	t_sb_blk_st = t_remapped_req2.cached ? t_sb_match : t_sb_older;
	if(t_remapped_req2.cached && t_sb_yfull && !lsu_sb.data_ok[t_sb_y] && r_sb_cached[t_sb_y] && w_sb_fwd_op &&
	   ((r_ld_mask2 & ~r_sb_mask[t_sb_y]) == 16'd0))
	  begin
	     /* only the data is missing: wait for it, not for the drain */
	     t_sb_code = BLK_SB_DATA;
	     t_sb_blk_st = t_sb_youngest;
	  end
     end // always_comb

   /* commit: the MQ entry is rebuilt from the store buffer (already physical,
    * already retired -- it fires at the MQ head with no graduation wait) */
   mem_req_t t_mq_push_req;
   always_comb
     begin
	t_mq_push_req = t_remapped_req2;
	t_mq_push_idx = t_req2_idx;
	if(r_req2.commit)
	  begin
	     t_mq_push_req = r_req2;
	     t_mq_push_req.addr = {{(`M_WIDTH-`IO_PA_WIDTH){1'b0}}, r_sb_pa[r_req2.lsu_idx]};
	     t_mq_push_idx = r_sb_idx[r_req2.lsu_idx];
	     t_mq_push_req.op = r_sb_op[r_req2.lsu_idx];
	     t_mq_push_req.data = r_sb_data[r_req2.lsu_idx];
	     t_mq_push_req.cached = r_sb_cached[r_req2.lsu_idx];
	     t_mq_push_req.sc_ok = r_sb_scok[r_req2.lsu_idx];
	     t_mq_push_req.is_store = 1'b1;
	     t_mq_push_req.bad_addr = 1'b0;
	  end
     end

`ifdef LSU_TRACE
   always_ff@(negedge clk)
     begin
	if(!reset && t_p2_accept && (r_state == INJECT_RELOAD))
	  begin
	     $display("[L1D] cyc=%0d hum-accept op=%0d", r_cycle, core_mem_req.op);
	  end
	if(!reset && r_got_req2 && (r_state == INJECT_RELOAD) && (n_core_mem_rsp_valid && n_core_mem_rsp.dst_valid))
	  begin
	     $display("[L1D] cyc=%0d hum-hit", r_cycle);
	  end
     end // always_ff@ (negedge clk)
`endif

   /* per-color accounting for the core's flip-back guard: ops accepted and not yet
    * answered (a cache-owned block stays owed until its wakeup/data), plus queued
    * MQ entries (an early-acked old-path store still sits in the MQ) */
   logic [`LG_MRQ_ENTRIES+1:0] r_color_cnt [1:0];
   logic [1:0] 		       t_mq_color;
   always_ff@(posedge clk)
     begin
	for(integer c = 0; c < 2; c = c + 1)
	  begin
	     if(reset)
	       begin
		  r_color_cnt[c] <= 'd0;
	       end
	     else
	       begin
		  r_color_cnt[c] <= r_color_cnt[c]
				    + {{(`LG_MRQ_ENTRIES+1){1'b0}}, (t_got_req2 && !core_mem_req.commit && (core_mem_req.restart_id == c[0]))}
				    - {{(`LG_MRQ_ENTRIES+1){1'b0}}, ((w_rsp_v | w_wake_v | (w_blk_v & w_rsp.blk[2])) && (w_rsp.restart_id == c[0]))}
				    - {{(`LG_MRQ_ENTRIES+1){1'b0}}, (t_mq_stale_owed && (t_mem_head.restart_id == c[0]))};
	       end
	  end
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   /* debug only: exact shadow of the per-color accounting, keyed {color, rob_ptr}.
    * Catches the leak/double-answer the moment it happens, not at the next flip. */
   logic [N_ROB_ENTRIES-1:0] r_dbg_out [1:0];
   logic [7:0] r_dbg_mm_cnt;
   /* next shadow in an always_comb (t_dbg_o0/1), flopped below */
   logic [N_ROB_ENTRIES-1:0] t_dbg_o0, t_dbg_o1;
   always_comb
     begin
	t_dbg_o0 = r_dbg_out[0];
	t_dbg_o1 = r_dbg_out[1];
	if(t_got_req2 && !core_mem_req.commit)
	  begin
	     if(core_mem_req.restart_id)
	       begin
		  t_dbg_o1[core_mem_req.rob_ptr] = 1'b1;
	       end
	     else
	       begin
		  t_dbg_o0[core_mem_req.rob_ptr] = 1'b1;
	       end
	  end
	if((w_rsp_v | w_wake_v | (w_blk_v & w_rsp.blk[2])))
	  begin
	     if(w_rsp.restart_id)
	       begin
		  t_dbg_o1[w_rsp.rob_ptr] = 1'b0;
	       end
	     else
	       begin
		  t_dbg_o0[w_rsp.rob_ptr] = 1'b0;
	       end
	  end
	if(t_mq_stale_owed)
	  begin
	     if(t_mem_head.restart_id)
	       begin
		  t_dbg_o1[t_mem_head.rob_ptr] = 1'b0;
	       end
	     else
	       begin
		  t_dbg_o0[t_mem_head.rob_ptr] = 1'b0;
	       end
	  end
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dbg_out[0] <= '0;
	     r_dbg_out[1] <= '0;
	  end
	else
	  begin
	     if(t_got_req2 && !core_mem_req.commit &&
		(core_mem_req.restart_id ? r_dbg_out[1][core_mem_req.rob_ptr] : r_dbg_out[0][core_mem_req.rob_ptr]))
	       begin
		  $display("[COLORSHADOW] cyc=%0d double accept color=%0d rob=%0d op=%0d", r_cycle, core_mem_req.restart_id, core_mem_req.rob_ptr, core_mem_req.op);
	       end
	     if((w_rsp_v | w_wake_v | (w_blk_v & w_rsp.blk[2])) &&
		!(w_rsp.restart_id ? r_dbg_out[1][w_rsp.rob_ptr] : r_dbg_out[0][w_rsp.rob_ptr]))
	       begin
		  $display("[COLORSHADOW] cyc=%0d answer to non-outstanding color=%0d rob=%0d rsp=%b blk=%b(%0d) wake=%b st_commit_op=%0d",
			   r_cycle, w_rsp.restart_id, w_rsp.rob_ptr, w_rsp_v, w_blk_v, w_rsp.blk, w_wake_v, r_req.op);
	       end
	     r_dbg_out[0] <= t_dbg_o0;
	     r_dbg_out[1] <= t_dbg_o1;
	  end
     end // always_ff
   always_ff@(negedge clk)
     begin
	if(reset)
	  begin
	     r_dbg_mm_cnt <= 8'd0;
	  end
	else if(((32'($countones(r_dbg_out[0])) != 32'(r_color_cnt[0])) || (32'($countones(r_dbg_out[1])) != 32'(r_color_cnt[1]))) && (r_dbg_mm_cnt < 8'd20))
	  begin
	     r_dbg_mm_cnt <= r_dbg_mm_cnt + 8'd1;
	     $display("[COLORSHADOW] cyc=%0d count mismatch shadow=%0d/%0d cnt=%0d/%0d", r_cycle,
		      $countones(r_dbg_out[0]), $countones(r_dbg_out[1]), r_color_cnt[0], r_color_cnt[1]);
	  end
     end
`endif
`ifdef VERILATOR
   /* debug only: a color counter must never underflow or run away */
   always_ff@(negedge clk)
     begin
	for(integer c = 0; c < 2; c = c + 1)
	  begin
	     if(!reset && (r_color_cnt[c] > (N_MQ_ENTRIES + 8)))
	       begin
		  $display("[COLORCNT] cyc=%0d color %0d count %0d runaway/underflow", r_cycle, c, r_color_cnt[c]);
	       end
	  end
     end
`endif
   always_comb
     begin
	t_mq_color = 2'd0;
	for(integer i = 0; i < N_MQ_ENTRIES; i = i + 1)
	  begin
	     if(r_mq_addr_valid[i] && !r_mem_q[i].commit)
	       begin
		  t_mq_color[r_mem_q[i].restart_id] = 1'b1;
	       end
	  end
	mem_color_busy[0] = (r_color_cnt[0] != 'd0) | t_mq_color[0];
	mem_color_busy[1] = (r_color_cnt[1] != 'd0) | t_mq_color[1];
	/* independent of the color counters: the queue is empty, no pass or fill is
	 * in progress and no answer is on its way out */
	mem_quiet = mem_q_empty && (r_state == ACTIVE) && !r_got_req && !r_got_req2 &&
		    !r_fill_rsp_pend && !w_rsp_v && !w_blk_v && !w_wake_v
`ifdef VIVT_L1D_FAST
		    && !r_park
`endif
		    ;
     end // always_comb

`ifdef VERILATOR
   /* restart_id check: nothing of a flushed era may be accepted */
   always_ff@(negedge clk)
     begin
	if(!reset && t_got_req2 && !core_mem_req.commit && (core_mem_req.restart_id != restart_color))
	  begin
	     $display("cycle %0d : current restart color is %0d but ingesting %0d", r_cycle, restart_color, core_mem_req.restart_id);
	     $stop();
	  end
     end // always_ff@ (negedge clk)
`endif

`ifdef PIPETRACE
   import "DPI-C" function void pt_event(input int rob_ptr, input int letter, input longint cycle);
   always_ff@(negedge clk)
     begin
	if(!reset && (t_pt2 != 8'd0))
	  begin
	     pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, r_req2.rob_ptr}, {24'd0, t_pt2}, {32'd0, r_cycle});
	  end
	if(!reset && (t_pt1 != 8'd0))
	  begin
	     pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, r_req.rob_ptr}, {24'd0, t_pt1}, {32'd0, r_cycle});
	  end
	/* L1D-miss path of a load (the owner is r_req; stores/commits are skipped --
	 * a commit's rob_ptr is stale) */
	if(!reset && t_pop_mq && !t_mem_head.is_store && !t_mem_head.commit)
	  begin
	     pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, t_mem_head.rob_ptr}, "O", {32'd0, r_cycle});
	  end
	if(!reset && t_direct_fill)
	  begin
	     pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, r_req2.rob_ptr}, "E", {32'd0, r_cycle});
	  end
	if(!reset && n_mem_req_valid && !r_mem_req_valid && !r_req.is_store && !t_direct_fill)
	  begin
	     pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, r_req.rob_ptr}, (n_mem_req_opcode == MEM_LW) ? "E" : "Y", {32'd0, r_cycle});
	  end
	if(!reset && (r_state == HANDLE_RELOAD) && !r_req.is_store)
	  begin
	     pt_event({{(32-`LG_ROB_ENTRIES){1'b0}}, r_req.rob_ptr}, "J", {32'd0, r_cycle});
	  end
     end // always_ff@ (negedge clk)
`endif

   /* the deferred fill response: FUNCTIONAL state, so it must not live under
    * `ifdef VERILATOR (it once did -- synthesis dropped the register, the FPGA
    * delivered a zero response and the waiting load wedged; sim never saw it) */
   always_ff@(posedge clk)
     begin
	if(n_fill_rsp_pend)
	  begin
	     r_fill_rsp <= t_fill_rsp;
	  end
     end

`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && r_fill_rsp_pend && (r_got_req2 || r_got_req))
	  begin
	     $display("[LSU] cyc=%0d deferred fill rsp collides with a port pass", r_cycle);
	     $stop();
	  end
     end // always_ff@ (posedge clk)

   /* rsp / block / wakeup share core_mem_rsp: port 1 and port 2 never answer in
    * the same cycle (a port-1 read retry holds off the port-2 accept) */
   always_ff@(posedge clk)
     begin
	if(!reset && ((n_core_mem_rsp_valid + n_core_mem_blk_valid + n_core_mem_wake_valid) > 2'd1))
	  begin
	     $display("[LSU] cyc=%0d l1d rsp/blk/wake collide %b%b%b", r_cycle,
		      n_core_mem_rsp_valid, n_core_mem_blk_valid, n_core_mem_wake_valid);
	     $stop();
	  end
     end // always_ff@ (posedge clk)

   /* an uncached LOAD must reach memory only when non-speculative (at the ROB
    * head, or draining dead ops, which the t_ucld_dead_drop arm answers without
    * an access) */
   always_ff@(posedge clk)
     begin
	if(!reset && (r_state == ACTIVE) && (n_state == INJECT_UNCACHE_LOAD) &&
	   !(head_of_rob_ptr_valid && (head_of_rob_ptr == r_req.rob_ptr)))
	  begin
	     $display("[UCSPEC] cyc=%0d speculative uncached load pa=%x rob_ptr=%0d head=%0d",
		      r_cycle, r_req.addr, r_req.rob_ptr, head_of_rob_ptr);
	  end
     end // always_ff@ (posedge clk)
`endif


   /* incoming byte masks for the port-2 same-set hazard refinement.
    * t_mq_mask  = the request being PUSHED to the miss-queue (registered port2 = r_req2).
    * t_req_mask = the INCOMING port-2 request tested against the MQ (core_mem_req,
    *              the one whose set index feeds t_cache_idx2).  Mirrors nu_l1d. */
   logic [15:0] t_mq_mask, t_req_mask;
   always_comb
     begin
	t_mq_mask = make_mask(t_mq_push_req);
`ifdef VIVT_L1D_FAST
	t_req_mask = w_p2_hold ? make_mask(r_req2) : make_mask(core_mem_req);
`else
	t_req_mask = make_mask(core_mem_req);
`endif
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i < N_MQ_ENTRIES; i = i + 1)
	       begin
		  r_mq_mask[i] <= 16'd0;
	       end
	  end
	else if(t_push_miss)
	  begin
	     r_mem_q[r_mq_tail_ptr[`LG_MRQ_ENTRIES-1:0] ] <= t_mq_push_req;
	     r_mq_addr[r_mq_tail_ptr[`LG_MRQ_ENTRIES-1:0]] <= t_mq_push_idx;
	     /* only stores carry a mask; loads store 0 (mirror nu_l1d:924) */
	     r_mq_mask[r_mq_tail_ptr[`LG_MRQ_ENTRIES-1:0]] <= t_mq_mask & {16{r_req2.is_store}};
	  end
     end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mq_addr_valid <= 'd0;
	  end
	else 
	  begin
	     if(t_push_miss)
	       begin
		  r_mq_addr_valid[r_mq_tail_ptr[`LG_MRQ_ENTRIES-1:0]] <= 1'b1;
	       end
	     if(t_pop_mq)
	       begin
		  r_mq_addr_valid[r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0]] <= 1'b0;		  
	       end
	  end
     end // always_ff@ (posedge clk)

   wire [N_MQ_ENTRIES-1:0] w_hit_busy_addrs;
   logic [N_MQ_ENTRIES-1:0] r_hit_busy_addrs;
   logic 		   r_hit_busy_addr;
   
   wire [N_MQ_ENTRIES-1:0] w_hit_busy_addrs2;
   wire [N_MQ_ENTRIES-1:0] w_addr_intersect;
   logic [N_MQ_ENTRIES-1:0] r_hit_busy_addrs2;
   logic 		   r_hit_busy_addr2;

   generate
      for(genvar i = 0; i < N_MQ_ENTRIES; i=i+1)
	begin
	   assign w_hit_busy_addrs[i] = (t_pop_mq && r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0] == i) ? 1'b0 :
					r_mq_addr_valid[i] ? ((r_mq_addr[i] & IDX_PG_MASK) == (t_cache_idx & IDX_PG_MASK)) :
					1'b0;
	   /* byte-overlap between an in-flight (store) MQ entry and the incoming port-2
	    * request.  Loads in the MQ carry mask 0 -> no intersect.  A load overlapping
	    * an in-flight store's bytes still intersects (stays a hazard); only genuinely
	    * disjoint-byte accesses to the same set are released to hit.  Mirrors nu_l1d. */
	   assign w_addr_intersect[i] = (|(r_mq_mask[i] & t_req_mask));
	   assign w_hit_busy_addrs2[i] = //(t_pop_mq && r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0] == i) ? 1'b0 :
					 r_mq_addr_valid[i] ? (((r_mq_addr[i] & IDX_PG_MASK) == (t_cache_idx2 & IDX_PG_MASK)) & w_addr_intersect[i]) : 1'b0;
	end
   endgenerate
   

   always_ff@(posedge clk)
     begin
	r_hit_busy_addr <= reset ? 1'b0 : |w_hit_busy_addrs;
	r_hit_busy_addrs <= t_got_req ? w_hit_busy_addrs : {{N_MQ_ENTRIES{1'b1}}};
	
	r_hit_busy_addr2 <= reset ? 1'b0 : |w_hit_busy_addrs2;
	/* hit-under-miss: the port-2 read raced the outstanding fill (or the dirty
	 * victim writeback) of its set -- its RAM output is not trustworthy */
`ifdef VIVT_L1D_FAST
	r_fill_conflict2 <= reset ? 1'b0 : ((t_got_req2 || t_reinj2) && (r_state == INJECT_RELOAD) &&
					    (t_cache_idx2 == r_mem_req_idx));
	r_hit_busy_addrs2 <= (t_got_req2 || t_reinj2) ? w_hit_busy_addrs2 : {{N_MQ_ENTRIES{1'b1}}};
`else
	r_fill_conflict2 <= reset ? 1'b0 : (t_got_req2 && (r_state == INJECT_RELOAD) &&
					    (t_cache_idx2 == r_mem_req_idx));
	r_hit_busy_addrs2 <= t_got_req2 ? w_hit_busy_addrs2 : {{N_MQ_ENTRIES{1'b1}}};
`endif
     end


   
   
`ifdef VERBOSE_L1D
   always_ff@(negedge clk)
   begin
      if(t_push_miss)
   	begin
	   $display("pushing uuid %d rob ptr %d at cycle %d", 
		    r_req2.uuid, r_req2.rob_ptr, r_cycle);  
	end
      if(t_pop_mq)
	begin
	   $display("popping uuid %d rob ptr %d at cycle %d", 
		     t_mem_head.uuid, t_mem_head.rob_ptr, r_cycle);
	end
   end
`endif


   always_ff@(posedge clk)
     begin
	r_array_wr_data <= t_array_wr_data;
     end
  
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin

	     r_reload_issue <= 1'b0;
	     r_did_reload <= 1'b0;
	     
	     r_is_retry <= 1'b0;
	     r_flush_complete <= 1'b0;
	     r_flush_req <= 1'b0;
	     r_flush_cl_req <= 1'b0;
	     r_cache_idx <= 'd0;
	     r_cache_tag <= 'd0;
	     r_cache_idx2 <= 'd0;
	     r_cache_tag2 <= 'd0;
	     rr_cache_idx <= 'd0;
	     rr_cache_tag <= 'd0;
	     r_miss_addr <= 'd0;
	     r_miss_idx <= 'd0;
	     r_got_req <= 1'b0;
	     r_got_req2 <= 1'b0;
	     
	     rr_got_req <= 1'b0;
	     r_lock_cache <= 1'b0;
	     rr_is_retry <= 1'b0;
	     rr_did_reload <= 1'b0;
	     
	     rr_last_wr <= 1'b0;
	     r_got_non_mem <= 1'b0;
	     r_last_wr <= 1'b0;
	     r_last_rd <= 1'b0;
	     r_last_wr2 <= 1'b0;
	     r_last_rd2 <= 1'b0;	     
	     r_state <= INITIALIZE;
	     r_mem_req_valid <= 1'b0;
	     r_mem_req_cacheable <= 1'b0;
	     r_mem_req_mask <= 'd0;
	     
	     r_mem_req_addr <= 'd0;
	     r_mem_req_idx <= 'd0;
	     r_mem_req_store_data <= 'd0;
	     r_mem_req_opcode <= 'd0;
	     r_core_mem_rsp_valid <= 1'b0;
	     r_core_mem_blk_valid <= 1'b0;
	     r_core_mem_wake_valid <= 1'b0;
	     r_core_mem_st_done_valid <= 1'b0;
	     r_fill_rsp_pend <= 1'b0;
	     r_cache_hits <= 'd0;
	     r_cache_accesses <= 'd0;
	     r_inhibit_write <= 1'b0;
	     r_uncache_wb_dirty <= 1'b0;
	     memq_empty <= 1'b1;
	     r_q_priority <= 1'b0;
	     r_must_forward <= 1'b0;
	     r_must_forward2 <= 1'b0;
	  end
	else
	  begin
	     r_reload_issue <= n_reload_issue;
	     r_did_reload <= n_did_reload;
	     r_uncache_wb_dirty <= n_uncache_wb_dirty;
	     r_is_retry <= n_is_retry;
	     r_flush_complete <= n_flush_complete;
	     r_flush_req <= n_flush_req;
	     r_flush_cl_req <= n_flush_cl_req;
	     r_cache_idx <= t_cache_idx;
	     r_cache_tag <= t_cache_tag;
	     
	     r_cache_idx2 <= t_cache_idx2;
	     r_cache_tag2 <= t_cache_tag2;
	     rr_cache_idx <= r_cache_idx;
	     rr_cache_tag <= r_cache_tag;
	     
	     r_miss_idx <= t_miss_idx;
	     r_miss_addr <= t_miss_addr;
	     r_got_req <= t_got_req;
`ifdef VIVT_L1D_FAST
	     r_got_req2 <= t_got_req2 | t_reinj2;
`else
	     r_got_req2 <= t_got_req2;
`endif
	     
	     rr_got_req <= r_got_req;
	     r_lock_cache <= n_lock_cache;
	     rr_is_retry <= r_is_retry;
	     rr_did_reload <= r_did_reload;
	     
	     rr_last_wr <= r_last_wr;
	     r_got_non_mem <= t_got_non_mem;
	     r_last_wr <= n_last_wr;
	     r_last_rd <= n_last_rd;
	     r_last_wr2 <= n_last_wr2;
	     r_last_rd2 <= n_last_rd2;	     
	     r_state <= n_state;
	     r_mem_req_valid <= n_mem_req_valid;
	     r_mem_req_cacheable <= n_mem_req_cacheable;
	     r_mem_req_mask <= n_mem_req_mask;
	     r_mem_req_addr <= n_mem_req_addr;
	     r_mem_req_idx <= n_mem_req_idx;
	     r_mem_req_store_data <= n_mem_req_store_data;
	     r_mem_req_opcode <= n_mem_req_opcode;
	     r_core_mem_rsp_valid <= n_core_mem_rsp_valid;
	     r_core_mem_blk_valid <= n_core_mem_blk_valid;
	     r_core_mem_wake_valid <= n_core_mem_wake_valid;
	     r_core_mem_st_done_valid <= n_core_mem_st_done_valid;
	     r_fill_rsp_pend <= n_fill_rsp_pend;
	     r_core_mem_st_done_idx <= n_core_mem_st_done_idx;
	     r_cache_hits <= n_cache_hits;
	     r_cache_accesses <= n_cache_accesses;
	     r_inhibit_write <= n_inhibit_write;
	     memq_empty <= mem_q_empty 
			   && drain_ds_complete 
			   && !core_mem_req_valid 
			   && !t_got_req && !t_got_req2 
			   && !t_push_miss
			   && (r_n_inflight == 'd0);
	     
	     r_q_priority <= n_q_priority;
	     r_must_forward  <= t_mh_block & t_pop_mq;
`ifdef VIVT_L1D_FAST
	     r_must_forward2 <= t_cm_block & (core_mem_req_ack | t_reinj2);
`else
	     r_must_forward2 <= t_cm_block & core_mem_req_ack;
`endif
	  end
     end // always_ff@ (posedge clk)

`ifdef VERBOSE_L1D
   always_ff@(negedge clk)
     begin
	if(memq_empty)
	  begin
	     $display("MEMQ EMTPY AT CYCLE %d", r_cycle);
	  end
     end
`endif
   
   always_ff@(posedge clk)
     begin
	r_req <= n_req;
	r_req_idx <= n_req_idx;
	r_req2 <= n_req2;
	r_core_mem_rsp <= n_core_mem_rsp;
     end

   always_comb
     begin
	t_array_wr_addr = mem_rsp_valid ? r_mem_req_idx : r_cache_idx;
	t_array_wr_data = mem_rsp_valid ? mem_rsp_load_data : t_array_data;
	t_array_wr_en = w_cacheable_mem_rsp_valid || t_wr_array;
     end

`ifdef VERBOSE_L1D
   always_ff@(negedge clk)
     begin
   	if(t_wr_array)
   	  begin
   	     $display("cycle %d : WRITING set %d WITH data %x, addr %x, op %d ptr %d, retry %b, uuid %d", 
   		      r_cycle, r_cache_idx, t_array_data, r_req.addr, r_req.op, r_req.rob_ptr, r_is_retry, r_req.uuid);
   	  end	
     end // always_ff@ (negedge clk)
   
   always_comb
     begin
   	if(w_cacheable_mem_rsp_valid)
   	  begin
   	     $display("cycle %d : CACHERELOAD from addr %x -> set %d data %x", 
   		      r_cycle, r_mem_req_addr, r_mem_req_idx, t_array_wr_data);
   	  end

     end
`endif

`ifdef VERILATOR
   /* sim-only: an INVL tells the L2 "I dropped my copy at this colour", so the
    * L2 does not probe.  Flag one sent for a line the L1D still holds at the index it
    * reports, unless this cycle's invalidate hits that set. */
   int unsigned dbg_invl_keep_n = 0;
   always_ff@(posedge clk)
     begin
	if(!reset && n_mem_req_valid && !r_mem_req_valid &&
	   (n_mem_req_opcode == MEM_INVL) &&
	   dc_valid.b0.r_ram[n_mem_req_idx] &&
	   (dc_tag.b0.r_ram[n_mem_req_idx] == n_mem_req_addr[`PA_WIDTH-1:TAG_LSB]) &&
	   !(t_mark_invalid && (t_valid_wr_addr == n_mem_req_idx)) &&
	   (dbg_invl_keep_n < 40))
	  begin
	     $display("[l1d-invl-keep] cyc=%0d state=%0d op=%0d pa=%x req_idx=%0d cache_idx=%0d mark_inv=%b inv_addr=%0d",
		      r_cycle, r_state, n_mem_req_opcode, n_mem_req_addr, n_mem_req_idx, r_cache_idx,
		      t_mark_invalid, t_valid_wr_addr);
	     dbg_invl_keep_n <= dbg_invl_keep_n + 1;
	  end
     end // always_ff
`endif

`ifdef VERILATOR
   /* sim-only per-set history, read by the PRESCHK inclusion checker in
    * core_l1d_l1i.sv: the last valid-bit write and the last fill of each set */
   int unsigned dbg_v_cyc [1 << `LG_L1D_NUM_SETS];
   int 	        dbg_v_state [1 << `LG_L1D_NUM_SETS];
   bit 	        dbg_v_val [1 << `LG_L1D_NUM_SETS];
   int unsigned dbg_f_cyc [1 << `LG_L1D_NUM_SETS];
   longint unsigned dbg_f_pa [1 << `LG_L1D_NUM_SETS];
   int 	        dbg_f_state [1 << `LG_L1D_NUM_SETS];
   always_ff@(posedge clk)
     begin
	if(t_write_valid_en)
	  begin
	     dbg_v_cyc[t_valid_wr_addr] <= r_cycle;
	     dbg_v_state[t_valid_wr_addr] <= int'(r_state);
	     dbg_v_val[t_valid_wr_addr] <= t_valid_value;
	  end
	if(w_cacheable_mem_rsp_valid)
	  begin
	     dbg_f_cyc[r_mem_req_idx] <= r_cycle;
	     dbg_f_pa[r_mem_req_idx] <= longint'(r_mem_req_addr);
	     dbg_f_state[r_mem_req_idx] <= int'(r_state);
	  end
     end // always_ff
`endif

 ram2r1w #(.WIDTH(N_TAG_BITS), .LG_DEPTH(`LG_L1D_NUM_SETS)) dc_tag
     (
      .clk(clk),
      .rd_addr0(t_cache_idx),
      .rd_addr1(t_cache_idx2),
`ifdef FORMAL_DPRELOAD
      .wr_addr(w_dpreload ? r_cache_idx : r_mem_req_idx),
      .wr_data(w_dpreload ? fml_pre_tag : r_mem_req_addr[`PA_WIDTH-1:TAG_LSB]),
      .wr_en(w_cacheable_mem_rsp_valid | w_dpreload),
`else
      .wr_addr(r_mem_req_idx),
      .wr_data(r_mem_req_addr[`PA_WIDTH-1:TAG_LSB]),
      .wr_en(w_cacheable_mem_rsp_valid),
`endif
      .rd_data0(r_tag_out),
      .rd_data1(r_tag_out2)
      );
     

   ram2r1w #(.WIDTH(L1D_CL_LEN_BITS), .LG_DEPTH(`LG_L1D_NUM_SETS)) dc_data
     (
      .clk(clk),
      .rd_addr0(t_cache_idx),
      .rd_addr1(t_cache_idx2),
`ifdef FORMAL_DPRELOAD
      .wr_addr(w_dpreload ? r_cache_idx : t_array_wr_addr),
      .wr_data(w_dpreload ? fml_pre_data : t_array_wr_data),
      .wr_en(t_array_wr_en | w_dpreload),
`else
      .wr_addr(t_array_wr_addr),
      .wr_data(t_array_wr_data),
      .wr_en(t_array_wr_en),
`endif
      .rd_data0(r_array_out),
      .rd_data1(r_array_out2)
      );

   logic t_dirty_value;
   logic t_write_dirty_en;
   logic [`LG_L1D_NUM_SETS-1:0] t_dirty_wr_addr;
   
   always_comb
     begin
	t_dirty_value = 1'b0;
	t_write_dirty_en = 1'b0;
	t_dirty_wr_addr = r_cache_idx;
	if(t_mark_invalid)
	  begin
	     t_write_dirty_en = 1'b1;	     
	  end
	else if(w_cacheable_mem_rsp_valid)
	  begin
	     t_dirty_wr_addr = r_mem_req_idx;
	     t_write_dirty_en = 1'b1;
	  end
	else if(t_wr_array)
	  begin
	     t_dirty_value = 1'b1;
	     t_write_dirty_en = 1'b1;
	  end	
     end
   
   ram2r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1D_NUM_SETS)) dc_dirty
     (
      .clk(clk),
      .rd_addr0(t_cache_idx),
      .rd_addr1(t_cache_idx2),
      .wr_addr(t_dirty_wr_addr),
      .wr_data(t_dirty_value),
      .wr_en(t_write_dirty_en),
      .rd_data0(r_dirty_out),
      .rd_data1(r_dirty_out2)
      );


   logic t_valid_value;
   logic t_write_valid_en;
   logic [`LG_L1D_NUM_SETS-1:0] t_valid_wr_addr;

   always_comb
     begin
	t_valid_value = 1'b0;
	t_write_valid_en = 1'b0;
	t_valid_wr_addr = r_cache_idx;
	if(t_mark_invalid)
	  begin
	     t_write_valid_en = 1'b1;
`ifdef FORMAL_DPRELOAD
	     /* mark VALID instead of invalid, so the line is live after the walk */
	     if(w_dpreload) begin t_valid_value = 1'b1; end
`endif
	  end
	else if(w_cacheable_mem_rsp_valid)
	  begin
	     t_valid_wr_addr = r_mem_req_idx;
	     t_valid_value = !r_inhibit_write;
	     t_write_valid_en = 1'b1;
	  end
     end // always_comb
      
   ram2r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1D_NUM_SETS)) dc_valid
     (
      .clk(clk),
      .rd_addr0(t_cache_idx),
      .rd_addr1(t_cache_idx2),
      .wr_addr(t_valid_wr_addr),
      .wr_data(t_valid_value),
      .wr_en(t_write_valid_en),
      .rd_data0(r_valid_out),
      .rd_data1(r_valid_out2)
      );



   always_comb
     begin
	t_data2 = r_got_req2 && r_must_forward2 ? r_array_wr_data : r_array_out2;
	if(t_sb_fwd)
	  begin
	     t_data2 = (t_data2 & ~t_sb_bytes) | (t_sb_line & t_sb_bytes);
	  end
	t_w32_2 = (select_cl32(t_data2, r_req2.addr[WORD_STOP-1:WORD_START]));

	t_hit_cache2 = r_valid_out2 && (r_tag_out2 == w_tlb_tag2) && r_got_req2 && !r_fill_conflict2 &&
		      ((r_state == ACTIVE) || (r_state == INJECT_RELOAD));
	t_rsp_dst_valid2 = 1'b0;
	t_rsp_fp_dst_valid2 = 1'b0;
	t_rsp_data2 = 'd0;
	
	/* little endian: byte addr[1:0] of the word is t_w32_2[8*addr[1:0]+7 : 8*addr[1:0]] */
	case(r_req2.op)
	  MEM_LBU:
	    begin
	       t_rsp_data2 = {56'd0, (r_req2.addr[1:0] == 2'd0) ? t_w32_2[7:0] :
			      (r_req2.addr[1:0] == 2'd1) ? t_w32_2[15:8] :
			      (r_req2.addr[1:0] == 2'd2) ? t_w32_2[23:16] :
			      t_w32_2[31:24]};
	       t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2;	       
	    end
	  MEM_LHU:
	    begin
	       t_rsp_data2 = {48'd0, r_req2.addr[1] ? t_w32_2[31:16] : t_w32_2[15:0]};
	       t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2;	       
	    end
	  MEM_LW:
	    begin
	       t_rsp_data2 = {{32{t_w32_2[31]}}, t_w32_2};
	       t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2;
	    end
	  MEM_LDS:
	    begin
	       /* S-float memory format -> register format, on the same 32 bits LW reads */
	       t_rsp_data2 = fp_lds_map(t_w32_2);
	       t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2;
	    end
	  MEM_LL:
	    begin
	       t_rsp_data2 = {{32{t_w32_2[31]}}, t_w32_2};
	       t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2;
	    end
	  MEM_LLD:
	    begin
	       t_rsp_data2 = select_cl64(t_data2, r_req2.addr[DWORD_START]);
	       t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2;
	    end
	  MEM_LD:
	    begin
	       t_rsp_data2 = select_cl64(t_data2, r_req2.addr[DWORD_START]);
	       t_rsp_dst_valid2 = r_req2.dst_valid & t_hit_cache2;
	    end
	  default:
	    begin
	    end
	endcase // case (r_req2.op)
     end // always_comb
   
   always_comb
     begin
	t_data = ((r_state == INJECT_UNCACHE_LOAD) | w_fill_bypass) ? mem_rsp_load_data :
		 (r_got_req & r_must_forward ? r_array_wr_data : r_array_out);
	
	t_w32 = (select_cl32(t_data, r_req.addr[WORD_STOP-1:WORD_START]));
	/* an uncached op never hits : its tag compare can match a DRAM line with
	 * the same PA<31:0> (tags hold only the cached width), and an I/O store
	 * must not write that line */
	t_hit_cache = r_valid_out && (r_tag_out == r_cache_tag) && r_got_req && r_req.cached &&
		      (r_state == ACTIVE || r_state == INJECT_RELOAD);
	t_array_data = 'd0;
	t_wr_array = 1'b0;
	t_rsp_dst_valid = 1'b0;
	t_rsp_fp_dst_valid = 1'b0;
	t_rsp_data = 'd0;
	
	/* little endian throughout: loads select their lanes by address, stores
	 * merge their low bytes at the address */
	case(r_req.op)
	  MEM_LBU:
	    begin
	       t_rsp_data = {56'd0, (r_req.addr[1:0] == 2'd0) ? t_w32[7:0] :
			     (r_req.addr[1:0] == 2'd1) ? t_w32[15:8] :
			     (r_req.addr[1:0] == 2'd2) ? t_w32[23:16] :
			     t_w32[31:24]};
	       t_rsp_dst_valid = r_req.dst_valid & t_hit_cache;	       
	    end
	  MEM_LHU:
	    begin
	       t_rsp_data = {48'd0, r_req.addr[1] ? t_w32[31:16] : t_w32[15:0]};
	       t_rsp_dst_valid = r_req.dst_valid & t_hit_cache;	       
	    end
	  MEM_LW:
	    begin
	       t_rsp_data = {{32{t_w32[31]}}, t_w32};
	       t_rsp_dst_valid = r_req.dst_valid & t_hit_cache;
	    end
	  MEM_LDS:
	    begin
	       /* S-float memory format -> register format (also the fill bypass and the
		* uncached-load response, which use this decode) */
	       t_rsp_data = fp_lds_map(t_w32);
	       t_rsp_dst_valid = r_req.dst_valid & t_hit_cache;
	    end
	  MEM_LL:
	    begin
	       t_rsp_data = {{32{t_w32[31]}}, t_w32};
	       t_rsp_dst_valid = r_req.dst_valid & t_hit_cache;
	    end
	  MEM_LLD:
	    begin
	       t_rsp_data = select_cl64(t_data, r_req.addr[DWORD_START]);
	       t_rsp_dst_valid = r_req.dst_valid & t_hit_cache;
	    end
	  MEM_LD:
	    begin
	       t_rsp_data = select_cl64(t_data, r_req.addr[DWORD_START]);
	       t_rsp_dst_valid = r_req.dst_valid & t_hit_cache;
	    end
	  MEM_SB:
	    begin
	       t_array_data = merge_cl32(t_data,
					 (r_req.addr[1:0] == 2'd0) ? {t_w32[31:8], r_req.data[7:0]} :
					 (r_req.addr[1:0] == 2'd1) ? {t_w32[31:16], r_req.data[7:0], t_w32[7:0]} :
					 (r_req.addr[1:0] == 2'd2) ? {t_w32[31:24], r_req.data[7:0], t_w32[15:0]} :
					 {r_req.data[7:0], t_w32[23:0]},
					 r_req.addr[WORD_STOP-1:WORD_START]);
	       t_wr_array = t_hit_cache && (r_is_retry || r_did_reload);
	    end
	  MEM_SH:
	    begin
	       t_array_data = merge_cl32(t_data,
					 r_req.addr[1] ? {r_req.data[15:0], t_w32[15:0]} : {t_w32[31:16], r_req.data[15:0]},
					 r_req.addr[WORD_STOP-1:WORD_START]);
	       t_wr_array = t_hit_cache && (r_is_retry || r_did_reload);
	    end
	  MEM_SW:
	    begin
	       t_array_data = merge_cl32(t_data, r_req.data[31:0], r_req.addr[WORD_STOP-1:WORD_START]);
	       t_wr_array = t_hit_cache && (r_is_retry || r_did_reload);
	    end
	  MEM_SD:
	    begin
	       t_array_data = merge_cl64(t_data, r_req.data[63:0], r_req.addr[DWORD_START]);
	       t_wr_array = t_hit_cache && (r_is_retry || r_did_reload);
	    end
	  MEM_SC:
	    begin
	       /* A FAILED STx_C must not merge its store data into t_array_data: that data
		* is forwarded to a same-line load via r_array_wr_data (store->load
		* forwarding, see r_must_forward) even though the array write is gated
		* off.  Keep the line unchanged so a failed STx_C is invisible to a later load. */
	       t_array_data = r_req.sc_ok ? merge_cl32(t_data, r_req.data[31:0], r_req.addr[WORD_STOP-1:WORD_START]) : t_data;
	       t_rsp_data = 'd0;
	       t_rsp_dst_valid = 1'b0;
	       t_wr_array = t_hit_cache && (r_is_retry || r_did_reload) && r_req.sc_ok;
	    end
	  MEM_SCD:
	    begin
	       t_array_data = r_req.sc_ok ? merge_cl64(t_data, r_req.data[63:0], r_req.addr[DWORD_START]) : t_data;
	       t_rsp_data = 'd0;
	       t_rsp_dst_valid = 1'b0;
	       t_wr_array = t_hit_cache && (r_is_retry || r_did_reload) && r_req.sc_ok;
	    end
	  default:
	    begin
	    end
	endcase // case r_req.op
     end // always_comb



   
   logic [31:0] r_fwd_cnt;
   always_ff@(posedge clk)
     begin
	r_fwd_cnt <= reset ? 'd0 : (r_got_req && r_must_forward ? r_fwd_cnt + 'd1 : r_fwd_cnt);
	//$display("at cycle %d, state = %d", r_cycle, r_state);
     end

   /* memory system should be idle before dealing with an uncachable req */
   wire w_memq_empty = mem_q_empty & (r_n_inflight == 'd0) & (r_state == ACTIVE);

   /* the L1D is fully drained: nothing in either pipe stage, nothing owed (every
    * accepted op answered), the MQ empty and no retired store still to be written.
    * Every flush (flush_req whole-cache, flush_cl line) starts only from here.  A flush that started with a port-1 miss or a port-2 direct
    * fill in hand overwrote n_state, the fill's response was consumed as a flush
    * beat, the load was never answered and its {color,rob} inflight bit leaked:
    * the next (EXCEPTION_)DRAIN waited on that color forever (a wedge seen on
    * silicon).  A flush that ran ahead of a retired store to its line also let that
    * store land after the flush (the !retired_pending term). */
   wire w_l1d_drained = mem_q_empty & (r_n_inflight == 'd0) & !r_got_req & !r_got_req2 & !lsu_sb.retired_pending;

`ifdef L1D_ONE_MEMOP
   /* DIAGNOSTIC (opt-in via SV2V_DEFINES=L1D_ONE_MEMOP): accept a new core memory op
    * ONLY when the L1D is fully idle -- nothing in either pipe stage (r_got_req/req2),
    * no outstanding miss (r_n_inflight==0), and the store queue drained (mem_q_empty).
    * This removes ALL inter-memop overlap/forwarding, to test whether the long-lived
    * pointer corruption is a concurrent-memop (store-forward / bypass) race.  Slow. */
   wire w_one_memop_ok = mem_q_empty & (r_n_inflight == 'd0) & !r_got_req & !r_got_req2;
`else
   wire w_one_memop_ok = 1'b1;
`endif
   /* only the ROB head -- or a drain, where everything left is dead -- is
    * non-speculative in the three tests below */
   /* the queued head op is non-speculative */
   wire	w_mq_head_nonspec = (head_of_rob_ptr_valid ? (head_of_rob_ptr == t_mem_head.rob_ptr) : 1'b0) |
			    drain_ds_complete;
   /* the port-2 op is non-speculative (same test as w_uncachable_req) */
   wire	w_req2_nonspec = (head_of_rob_ptr_valid ? (head_of_rob_ptr == r_req2.rob_ptr) : 1'b0) |
			 drain_ds_complete;
   /* NB: never hold an LSU-held op (lsu_hold) here waiting for the ROB head: the
    * exec request FIFO is in order, and an OLDER op re-issued after a block may be
    * queued behind it -> deadlock.  An uncached simple load answers BLK_UNCACHEABLE
    * at port 2 instead; a plain store's address pass touches no memory (the device
    * write is its post-retire commit).  Only a non-lsu_hold op exec already marks
    * uncached (mem_req_t.cached hint) waits here; one that turns out uncached only
    * after translation is held at the MQ head instead (w_mq_head_nonspec). */
   wire	w_uncachable_req = (core_mem_req_valid & (core_mem_req.cached==1'b0) & !core_mem_req.lsu_hold) ?
	((head_of_rob_ptr_valid ? (head_of_rob_ptr == core_mem_req.rob_ptr) : 1'b0) | drain_ds_complete) : 1'b1;

   //always@(negedge clk)
   //begin
   //if(core_mem_req_valid & (core_mem_req.cached==1'b0))
   //begin
   //$display("uncachable with rob ptr %d, head of rob %d, drain_ds_complete = %b", 
   //core_mem_req.rob_ptr, head_of_rob_ptr, drain_ds_complete);
   //end
   //end
   
   // always_ff@(negedge clk)
   //   begin
   // 	if(core_mem_req_valid & core_mem_req.is_atomic)
   // 	  begin
   // 	     $display("cycle %d, w_uncachable_req = %b, addr = %x, rob_ptr = %x, is_store = %b, pc = %x, cached = %b, mem_q_empty = %b, inflight %d", 
   // 		      r_cycle,
   // 		      w_uncachable_req, 
   // 		      core_mem_req.addr,
   // 		      core_mem_req.rob_ptr,
   // 		      core_mem_req.is_store,
   // 		      core_mem_req.pc, 
   // 		      core_mem_req.cached,
   // 		      mem_q_empty,
   // 		      r_n_inflight);
   // 	  end
   //   end


   
   /* ---------------- 21264 DTB (ev6_dxlate.sv) ----------------
    * translates whatever is presented every cycle and
    * registers the result, which is read only in the cycle after an accept
    * (r_got_req2) - keeping the port-2 accept decision off the CAM path.  a
    * commit's address comes from the store buffer, not from here */
`ifdef VIVT_L1D_FAST
   /* stage B: translate the registered port-2 request; the outputs are read only on its
    * replay pass, the cycle after it was (re-)injected */
   ev6_dxlate dxlate(
		     .clk(clk),
		     .reset(reset),
		     .va(r_req2.addr),
		     .phys(r_req2.dx_phys),
		     .vpte(r_req2.dx_vpte),
		     .alt(r_req2.dx_alt),
		     .write(r_req2.is_store),
		     .wrchk(r_req2.dx_wrchk),
		     .dtb_ctl(dtb_ctl),
		     .pa(w_cam_pa),
		     .miss(w_cam_miss),
		     .acv(w_cam_acv),
		     .fo_r(w_cam_for),
		     .fo_w(w_cam_fow),
		     .tb(w_cam_tb),
		     .hit_idx(w_cam_idx),
`else
   ev6_dxlate dxlate(
		     .clk(clk),
		     .reset(reset),
		     .va(core_mem_req.addr),
		     .phys(core_mem_req.dx_phys),
		     .vpte(core_mem_req.dx_vpte),
		     .alt(core_mem_req.dx_alt),
		     .write(core_mem_req.is_store),
		     .wrchk(core_mem_req.dx_wrchk),
		     .dtb_ctl(dtb_ctl),
		     .pa(w_mapped_addr),
		     .miss(r_dtb_miss),
		     .acv(r_dtb_acv),
		     .fo_r(r_dtb_fo_r),
		     .fo_w(r_dtb_fo_w),
		     .tb(r_dtb_tb),
		     .hit_idx(r_dtb_idx),
`endif
		     .okr(w_dtb_okr),
		     .okw(w_dtb_okw),
		     .wr_valid(w_dtb_wr_valid),
		     .wr_idx(w_dtb_wr_idx),
		     .wr_xl(w_dtb_wr_xl)
		     );

`ifdef VIVT_L1D
   /* ---------------- VIVT L1D binding (stage A: SHADOW; r9999 l1d.sv) ----------------
    * Each set also holds {kv, vtag, ti, ep} (dc_vtag; kv = the key is valid).  A plain
    * port-2 access (ev6_d_plain: DTB array 0, mode IER_CM) "fast-hits" when the line is valid
    * and key-valid, the VA tag matches, ep == epoch[ti], and DTB entry ti still allows the
    * access (ev6_tlb's ok vectors: ASN / ASM, the mode's enable, no FOR / FOW).  The line's PA
    * tag is unchanged and still supplies the PA.  Physical and superpage accesses never use
    * or write a key: their PA is a function of the VA alone.
    *
    * Stage A changes no behaviour: the DTB still decides everything.  The key state evolves
    * as the real design's would -- a fill clears the set's key (the MQ carries only the PA),
    * a plain access the DTB hit and VIVT missed REBINDS the line (writes vtag + the key read
    * at CAM time) -- and a sim-only checker asserts that every VIVT fast hit agrees with the
    * DTB: same PA tag, translation legal for the access.
    *
    * No key is ever captured across a miss (fills install key-invalid; only a rebind sets a
    * key, the cycle after its own CAM), so the in-flight-miss ABA the Murphi model found
    * cannot arise, and a DTB fill need not wait for the L1D to go quiet. */
   localparam VV_VT_BITS = 48 - IDX_STOP;   /* VA[47:IDX_STOP]: the set index holds the rest */
`ifdef VIVT_EP_BITS
   localparam VV_EP_BITS = `VIVT_EP_BITS;   /* sim: tiny epochs to exercise the wrap */
`else
   localparam VV_EP_BITS = 10;
`endif
   localparam VV_TI_BITS = $clog2(`EV6_TB_ENTRIES);
   typedef struct packed {
      logic 		     kv;     /* the key is valid */
      logic [VV_VT_BITS-1:0] vt;
      logic [VV_TI_BITS-1:0] ti;
      logic [VV_EP_BITS-1:0] ep;
   } vv_t;

   vv_t r_vv_out2, t_vv_wr;
   logic t_vv_wr_en;
   logic r_tagwr_conflict2;
   logic t_vv_ram_we;
   logic [`LG_L1D_NUM_SETS-1:0] t_vv_ram_idx;
   vv_t t_vv_ram_data;
   wire w_vv_sweep_req;
   wire [`LG_L1D_NUM_SETS-1:0] w_vv_sweep_idx;
   wire [VV_EP_BITS-1:0] w_vv_ep_cur, w_vv_ep_cap;
   wire w_vv_wrap, w_vv_stale;
   wire [`LG_L1D_NUM_SETS-1:0] w_req2_set = r_req2.addr[IDX_STOP-1:IDX_START];
   wire [VV_VT_BITS-1:0] w_req2_vt = r_req2.addr[47:IDX_STOP];
   wire w_req2_plain = ev6_d_plain(r_req2.addr, r_req2.dx_phys, r_req2.dx_vpte, r_req2.dx_alt,
				   r_req2.dx_wrchk, dtb_ctl);
   /* the translation controls: a change makes the ok vectors and a CAM result stale */
   wire [16:0] w_vv_ctl = {dtb_ctl.en, dtb_ctl.cm, dtb_ctl.altmode, dtb_ctl.spe, dtb_ctl.va48,
			   dtb_ctl.asn};

   ev6_vivt_key #(.EP_BITS(VV_EP_BITS), .LG_SETS(`LG_L1D_NUM_SETS)) vkey
     (
      .clk(clk),
      .reset(reset),
      .ctl(w_vv_ctl),
      .op_valid(dtb_ctl.op_valid),
      .wr_valid(w_dtb_wr_valid),
      .wr_idx(w_dtb_wr_idx),
      .wr_xl(w_dtb_wr_xl),
      .rd_ti(r_vv_out2.ti),
      .rd_ep(w_vv_ep_cur),
      .cap_ti(r_dtb_idx),
      .cap_ep(w_vv_ep_cap),
      .rd2_ti('d0),
      .rd2_ep(),
      .wrap(w_vv_wrap),
      .stale(w_vv_stale),
      .sweep_req(w_vv_sweep_req),
      .sweep_idx(w_vv_sweep_idx),
      .sweep_ack(!w_cacheable_mem_rsp_valid)
      );

   /* dc_vtag's one write port: a fill replaces the line, so it clears the key (and wins); a
    * sweep clears a set (no rebind then: stale holds); else a rebind */
   always_comb
     begin
	t_vv_ram_we = w_cacheable_mem_rsp_valid || w_vv_sweep_req || t_vv_wr_en;
	t_vv_ram_idx = w_cacheable_mem_rsp_valid ? r_mem_req_idx :
		       w_vv_sweep_req ? w_vv_sweep_idx : w_req2_set;
	t_vv_ram_data = t_vv_wr;
	t_vv_ram_data.kv = !(w_cacheable_mem_rsp_valid || w_vv_sweep_req);
     end // always_comb

   ram1r1w #(.WIDTH($bits(vv_t)), .LG_DEPTH(`LG_L1D_NUM_SETS)) dc_vtag
     (
      .clk(clk),
      .rd_addr(t_cache_idx2),
      .wr_addr(t_vv_ram_idx),
      .wr_data(t_vv_ram_data),
      .wr_en(t_vv_ram_we),
      .rd_data(r_vv_out2)
      );

   always_ff@(posedge clk)
     begin
	/* the port-2 read raced a fill's tag write to the same set: its outputs are old */
	r_tagwr_conflict2 <= w_cacheable_mem_rsp_valid && (r_mem_req_idx == t_cache_idx2);
     end // always_ff

   logic w_vv_hit2, t_vv_cand2, t_conv_ok2;
   always_comb
     begin
	w_vv_hit2 = r_valid_out2 && r_vv_out2.kv && (r_vv_out2.vt == w_req2_vt) &&
		    (r_vv_out2.ep == w_vv_ep_cur) &&
		    (r_req2.is_store ? w_dtb_okw[r_vv_out2.ti] : w_dtb_okr[r_vv_out2.ti]) &&
		    !w_vv_stale && !r_tagwr_conflict2;
     end // always_comb

   always_comb
     begin
	/* a plain port-2 first pass that looks the line up for a cacheable access */
	t_vv_cand2 = r_got_req2 && w_p2_go && ((r_state == ACTIVE) || (r_state == INJECT_RELOAD)) &&
		     !r_req2.commit && !w_p2_dead && !r_req2.bad_addr &&
		     (r_req2.op != MEM_MOV) && w_req2_plain &&
		     t_remapped_req2.cached && !r_fill_conflict2;
	/* the conventional path: the DTB translated the access legally, and the line's PA tag */
	t_conv_ok2 = r_dtb_tb && r_valid_out2 && (r_tag_out2 == w_tlb_tag2);
	/* rebind: the conventional path hit a line VIVT did not */
	t_vv_wr_en = t_vv_cand2 && !w_vv_hit2 && t_conv_ok2 && !r_tagwr_conflict2 && !w_vv_stale;
	t_vv_wr.kv = 1'b1;
	t_vv_wr.vt = w_req2_vt;
	t_vv_wr.ti = r_dtb_idx;
	t_vv_wr.ep = w_vv_ep_cap;
`ifdef VIVT_L1D_FAST
	/* the CAM outputs are this request's only on its replay pass */
	if(!r_vv_replay)
	  begin
	     t_vv_wr_en = 1'b0;
	  end
`endif
     end // always_comb

`ifdef VIVT_L1D_FAST
   /* ---------------- stage B: the VIVT result decides port 2 ----------------
    * A plain port-2 pass goes ahead on a VIVT fast hit; a physical or superpage access on
    * its direct translation (ev6_d_direct, no CAM); a pass that needs no translation
    * (commit, prefetch, GPR<->FPR move, misaligned) as it is.  Anything else says nothing
    * this cycle (w_p2_stall), always parks, and re-injects from the park -- re-reading its
    * set while the DTB translates r_req2 -- and the replay pass runs the old logic on the
    * CAM outputs (and rebinds).  DTB misses, faults, VPTE / alt / wrchk accesses and
    * uncached TB-mapped accesses all replay.  A held request goes ahead of any new one. */
   wire w_p2_state_ok = (r_state == ACTIVE) || (r_state == INJECT_RELOAD);
   wire [45:0] w_req2_direct = ev6_d_direct(r_req2.addr, r_req2.dx_phys, r_req2.dx_vpte,
					    r_req2.dx_alt, dtb_ctl);
   wire w_dir2 = w_req2_direct[45];
   wire w_p2_need_xl = !r_req2.commit && !r_req2.bad_addr && (r_req2.op != MEM_MOV) &&
		       (r_req2.op != MEM_PREFETCH);
   wire w_vv_fast2 = w_vv_hit2 && w_req2_plain && !r_fill_conflict2;
   always_comb
     begin
	w_p2_stall = r_got_req2 && w_p2_state_ok && !r_vv_replay && w_p2_need_xl && !w_dir2 &&
		     !w_vv_fast2 && !w_p2_dead;   /* a dead op needs no translation */
     end
   assign w_mapped_addr = r_vv_replay ? w_cam_pa :
			  w_dir2 ? w_req2_direct[43:0] :
			  {{(`IO_PA_WIDTH-`PA_WIDTH){1'b0}}, r_tag_out2, r_req2.addr[TAG_LSB-1:0]};
   assign r_dtb_miss = r_vv_replay ? w_cam_miss : 1'b0;
   assign r_dtb_acv = r_vv_replay ? w_cam_acv : w_dir2 ? w_req2_direct[44] : 1'b0;
   assign r_dtb_fo_r = r_vv_replay ? w_cam_for : 1'b0;
   assign r_dtb_fo_w = r_vv_replay ? w_cam_fow : 1'b0;
   assign r_dtb_tb = r_vv_replay ? w_cam_tb : !w_dir2;
   assign r_dtb_idx = r_vv_replay ? w_cam_idx : r_vv_out2.ti;

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_park <= 1'b0;
	     r_vv_replay <= 1'b0;
	  end
	else
	  begin
	     r_park <= w_p2_stall || (r_park && !t_reinj2);
	     r_vv_replay <= t_reinj2;
	  end
     end // always_ff

`ifdef VERILATOR
   /* sim-only reference: a second DTB on the pre-stage-B timing (the request as it is
    * accepted), so every fast-hit and direct pass is checked against a real lookup in its
    * own cycle.  Its array follows the same ops, so it holds the same entries. */
   wire [`IO_PA_WIDTH-1:0] w_chk_pa;
   wire w_chk_miss, w_chk_acv, w_chk_for, w_chk_fow, w_chk_tb;
   ev6_dxlate dxlate_chk(
		     .clk(clk),
		     .reset(reset),
		     .va(core_mem_req.addr),
		     .phys(core_mem_req.dx_phys),
		     .vpte(core_mem_req.dx_vpte),
		     .alt(core_mem_req.dx_alt),
		     .write(core_mem_req.is_store),
		     .wrchk(core_mem_req.dx_wrchk),
		     .dtb_ctl(dtb_ctl),
		     .pa(w_chk_pa),
		     .miss(w_chk_miss),
		     .acv(w_chk_acv),
		     .fo_r(w_chk_for),
		     .fo_w(w_chk_fow),
		     .tb(w_chk_tb),
		     .hit_idx(),
		     .okr(),
		     .okw(),
		     .wr_valid(),
		     .wr_idx(),
		     .wr_xl()
		     );
   /* the reference is good only on a fresh accept's pass (its input was this request) */
   logic r_chk_fresh;
   always_ff@(posedge clk)
     begin
	r_chk_fresh <= reset ? 1'b0 : t_got_req2;
     end
   longint unsigned r_b_fast, r_b_dir, r_b_stall, r_b_park, r_b_viol;
   wire w_b_pass = r_got_req2 && w_p2_go && w_p2_state_ok && !r_vv_replay && w_p2_need_xl &&
		   !w_p2_dead && r_chk_fresh;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_b_fast <= 0;
	     r_b_dir <= 0;
	     r_b_stall <= 0;
	     r_b_park <= 0;
	     r_b_viol <= 0;
	  end
	else
	  begin
	     if(w_b_pass && !w_dir2)
	       begin
		  r_b_fast <= r_b_fast + 1;
		  if(!(w_chk_tb && (w_chk_pa[`IO_PA_WIDTH-1:`LG_L1D_CL_LEN] == w_mapped_addr[`IO_PA_WIDTH-1:`LG_L1D_CL_LEN])))
		    begin
		       r_b_viol <= r_b_viol + 1;
		       $display("VIVT-B-VIOLATION cyc=%0d pc=%x va=%x st=%b pa=%x chk_pa=%x tb=%b miss=%b acv=%b for=%b fow=%b",
				r_cycle, r_req2.pc, r_req2.addr, r_req2.is_store, w_mapped_addr, w_chk_pa,
				w_chk_tb, w_chk_miss, w_chk_acv, w_chk_for, w_chk_fow);
		    end
	       end
	     if(w_b_pass && w_dir2)
	       begin
		  r_b_dir <= r_b_dir + 1;
		  if((w_chk_pa != w_mapped_addr) || (w_chk_acv != r_dtb_acv) || w_chk_miss ||
		     w_chk_for || w_chk_fow)
		    begin
		       r_b_viol <= r_b_viol + 1;
		       $display("VIVT-B-DIRECT-VIOLATION cyc=%0d pc=%x va=%x st=%b pa=%x chk_pa=%x acv=%b chk_acv=%b miss=%b",
				r_cycle, r_req2.pc, r_req2.addr, r_req2.is_store, w_mapped_addr, w_chk_pa,
				r_dtb_acv, w_chk_acv, w_chk_miss);
		    end
	       end
	     if(w_p2_stall)
	       begin
		  r_b_stall <= r_b_stall + 1;
	       end
	     if(r_park)
	       begin
		  r_b_park <= r_b_park + 1;
	       end
	  end
     end // always_ff
   final
     begin
	$display("VIVT-B: fast %0d direct %0d stall %0d park-cycles %0d VIOLATIONS %0d",
		 r_b_fast, r_b_dir, r_b_stall, r_b_park, r_b_viol);
     end
`endif
`endif //  VIVT_L1D_FAST

`ifdef VERILATOR
   longint unsigned r_vv_cand, r_vv_conv, r_vv_hit, r_vv_rebind, r_vv_viol, r_vv_wraps;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_vv_cand <= 0;
	     r_vv_conv <= 0;
	     r_vv_hit <= 0;
	     r_vv_rebind <= 0;
	     r_vv_viol <= 0;
	     r_vv_wraps <= 0;
	  end
	else
	  begin
	     if(t_vv_cand2)
	       begin
		  r_vv_cand <= r_vv_cand + 1;
	       end
	     if(t_vv_cand2 && t_conv_ok2)
	       begin
		  r_vv_conv <= r_vv_conv + 1;
	       end
	     if(t_vv_cand2 && w_vv_hit2)
	       begin
		  r_vv_hit <= r_vv_hit + 1;
	       end
	     if(t_vv_wr_en)
	       begin
		  r_vv_rebind <= r_vv_rebind + 1;
	       end
	     if(w_vv_wrap)
	       begin
		  r_vv_wraps <= r_vv_wraps + 1;
	       end
`ifndef VIVT_L1D_FAST
	     if(t_vv_cand2 && w_vv_hit2 && !t_conv_ok2)
`else
	     if(1'b0)   /* stage B: the fast pass's "conventional" view is the line itself; dxlate_chk checks it */
`endif
	       begin
		  r_vv_viol <= r_vv_viol + 1;
		  $display("VIVT-VIOLATION cyc=%0d pc=%x va=%x st=%b ti=%0d ep=%0d cur=%0d dtb_tb=%b miss=%b acv=%b for=%b fow=%b dtb_idx=%0d tag=%x dtbtag=%x",
			   r_cycle, r_req2.pc, r_req2.addr, r_req2.is_store,
			   r_vv_out2.ti, r_vv_out2.ep, w_vv_ep_cur, r_dtb_tb, r_dtb_miss, r_dtb_acv,
			   r_dtb_fo_r, r_dtb_fo_w, r_dtb_idx, r_tag_out2, w_tlb_tag2);
	       end
	  end
     end // always_ff
   final
     begin
	$display("VIVT: cand %0d conv_hit %0d vivt_hit %0d rebind %0d wraps %0d VIOLATIONS %0d",
		 r_vv_cand, r_vv_conv, r_vv_hit, r_vv_rebind, r_vv_wraps, r_vv_viol);
     end
`endif
`endif //  `ifdef VIVT_L1D
   


   //always@(negedge clk)
   //begin
   //if(r_cycle > 'd23594309)
   //begin
   //	     $display("memory queue empty %b", mem_q_empty);
   //	  end
   //  end
   
   
   always_comb
     begin
	t_got_rd_retry = 1'b0;
`ifdef L1D_PORT2_ALWAYS_MISS
	/* DIAGNOSTIC: force every core access to MISS the speculative VA-indexed port-2 read,
	 * so it serializes through the in-order miss queue.
	 * Removes the speculative VIPT hit + TLB-physical-tag race entirely -> memory system is
	 * fully in-order.  If a data corruption disappears, port-2 speculation (fed
	 * by the timing-critical TLB) is the culprit.  Very slow (every load refills from L2). */
	t_port2_hit_cache = 1'b0;
`else
	t_port2_hit_cache = r_valid_out2 && (r_tag_out2 == w_tlb_tag2);
`endif
	t_mem_req_mask = make_mask(r_req);
	n_state = r_state;
	n_prb_seen = r_prb_seen & probe_req;
	n_prb_ack = 1'b0;
	n_prb_dirty = r_prb_dirty;
	n_prb_wbif = r_prb_wbif;
	n_prb_data = r_prb_data;
	n_prb_ret = r_prb_ret;
	n_prb_save = r_prb_save;
	n_prb_tag = r_prb_tag;
	t_prb_hit = 1'b0;
	/* a probe the L1D has not answered yet: stop taking new port-1/port-2 work so the
	 * pipes drain and it can be taken (a steady request stream must not starve it) */
	t_prb_pend = probe_req & !r_prb_seen;
	t_prb_ok_state = (r_state == ACTIVE) || (r_state == INJECT_RELOAD) ||
			 (r_state == INJECT_UNCACHE_STORE) || (r_state == INJECT_UNCACHE_LOAD) ||
			 (r_state == FLUSH_CL_WAIT) || (r_state == FLUSH_CACHE_WAIT) ||
			 (r_state == FLUSH_CACHE_LAST_WAIT) ||
			 ((r_state == UNCACHE_WB) && r_uncache_wb_dirty);
	t_miss_idx = r_miss_idx;
	t_miss_addr = r_miss_addr;
	t_cache_idx = 'd0;
	t_cache_tag = 'd0;
	
	t_cache_idx2 = 'd0;
	t_cache_tag2 = 'd0;	

	
	t_got_req = 1'b0;
	t_got_req2 = 1'b0;
`ifdef VIVT_L1D_FAST
	t_reinj2 = 1'b0;
`endif
	
	t_got_non_mem = 1'b0;
	n_last_wr = 1'b0;
	n_last_rd = 1'b0;
	n_last_wr2 = 1'b0;
	n_last_rd2 = 1'b0;
	
	t_got_miss = 1'b0;
	t_push_miss = 1'b0;
	
	n_req = r_req;
	n_req_idx = r_req_idx;
	n_req2 = r_req2;
	
	core_mem_req_ack = 1'b0;
	
	n_mem_req_valid = 1'b0;
	n_mem_req_cacheable = r_mem_req_cacheable;
	n_mem_req_mask = r_mem_req_mask;
	n_mem_req_addr = r_mem_req_addr;
	n_mem_req_idx = r_mem_req_idx;
	n_mem_req_store_data = r_mem_req_store_data;
	n_mem_req_opcode = r_mem_req_opcode;
	t_pop_mq = 1'b0;
	n_core_mem_rsp_valid = 1'b0;
	n_core_mem_blk_valid = 1'b0;
	n_core_mem_wake_valid = 1'b0;
	n_core_mem_st_done_valid = 1'b0;
	n_core_mem_st_done_idx = r_req.lsu_idx;
	t_sb_wr = 1'b0;
	t_pt2 = 8'd0;
	t_pt1 = 8'd0;
	t_p2_accept = 1'b0;
	/* port-2 accept conditions shared by ACTIVE and hit-under-miss */
	t_req_stale = core_mem_req_valid && !core_mem_req.commit && (core_mem_req.restart_id != restart_color);
	t_mq_stale_drop = 1'b0;
	t_mq_stale_owed = 1'b0;
	t_p2_ok = core_mem_req_valid && !t_req_stale &&
		  !(mem_q_almost_full||mem_q_full) &&
		  !(r_last_wr2 && (r_cache_idx2 == core_mem_req.addr[IDX_STOP-1:IDX_START]) && !core_mem_req.is_store) &&
		  w_uncachable_req &&
		  (core_mem_req.is_atomic ? mem_q_empty : 1'b1) &&
		  w_one_memop_ok &&
		  (core_mem_req.commit || !r_rob_inflight[{core_mem_req.restart_id, core_mem_req.rob_ptr}]);
`ifdef VIVT_L1D_FAST
	/* a held port-2 request (stall/park) re-injects ahead of anything new: it was
	 * accepted already, so it needs only the MQ room a fresh accept would */
	if(w_p2_hold)
	  begin
	     t_p2_ok = !(mem_q_almost_full||mem_q_full);
	  end
	/* the stall cycle takes nothing new: r_req2 is parked into r_park */
	if(w_p2_stall)
	  begin
	     t_p2_ok = 1'b0;
	  end
`endif
	
	/* whole-struct default first: every field is set just below, but Verilator 4.200's
	 * latch check does not count field-by-field assignment as assigning the struct */
	n_core_mem_rsp = 'd0;
	n_core_mem_rsp.data = r_req.addr;
	n_core_mem_rsp.rob_ptr = r_req.rob_ptr;
	n_core_mem_rsp.dst_ptr = r_req.dst_ptr;
	n_core_mem_rsp.dst_valid = 1'b0;
	n_core_mem_rsp.fp_dst = r_req.fp_dst;
	n_core_mem_rsp.bad_addr = 1'b0;
	n_core_mem_rsp.mchk = 1'b0;
	
	n_core_mem_rsp.dtb_miss = 1'b0;
	n_core_mem_rsp.acv = 1'b0;
	n_core_mem_rsp.fo_r = 1'b0;
	n_core_mem_rsp.fo_w = 1'b0;
	n_core_mem_rsp.lsu_hold = r_req.lsu_hold;
	n_core_mem_rsp.lsu_idx = r_req.lsu_idx;
	n_core_mem_rsp.blk = BLK_NONE;
	n_core_mem_rsp.blk_st = 'd0;
	n_core_mem_rsp.restart_id = r_req.restart_id;
	
	n_cache_accesses = r_cache_accesses;
	n_cache_hits = r_cache_hits;
	
	n_flush_req = r_flush_req | flush_req;
	n_flush_cl_req = r_flush_cl_req | flush_cl_req;
	n_flush_complete = 1'b0;
	t_addr = 'd0;
	
	n_inhibit_write = r_inhibit_write;
	
	t_mark_invalid = 1'b0;
	n_is_retry = 1'b0;
	t_ucld_dead_drop = 1'b0;
	

	n_q_priority = !r_q_priority;
	
	n_reload_issue = r_reload_issue;
	n_did_reload = 1'b0;
	n_uncache_wb_dirty = r_uncache_wb_dirty;
	n_lock_cache = r_lock_cache;
	
	t_mh_block = r_got_req && r_last_wr && 
		     (r_cache_idx == r_mq_addr[r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0]] );
	
	/* store->load forward match is INDEX-ONLY. The
	 * incoming load's PHYSICAL tag is not available here: the dtlb pa output is
	 * registered (ev6_dxlate.sv), so w_mapped_addr/w_tlb_tag2 still hold the PREVIOUS
	 * request's translation this cycle -- any tag compare here is wrong. The old
	 * code compared core_mem_req.addr's high bits (the untranslated VA tag), which
	 * for a MAPPED access (VA != PA) wrongly fails -> no forward -> the load reads
	 * stale array data -> every mapped store->load round-trip silently corrupted
	 * (unmapped kseg0 has w_mapped_addr==va so it happened to match -> kernel boots).
	 * The index is within the page offset (VA index == PA index); the physical tag
	 * is enforced one cycle later by the hit-test (r_tag_out2 == w_tlb_tag2), which
	 * gates whether the forwarded data is actually used. */
`ifdef VIVT_L1D_FAST
	t_cm_block = r_got_req && r_last_wr &&
		     (r_cache_idx == (w_p2_hold ? r_req2.addr[IDX_STOP-1:IDX_START] :
				      core_mem_req.addr[IDX_STOP-1:IDX_START]));
`else
	t_cm_block = r_got_req && r_last_wr &&
		     (r_cache_idx == core_mem_req.addr[IDX_STOP-1:IDX_START]);
`endif


	t_cm_block_stall = t_cm_block && !(r_did_reload||r_is_retry);//1'b0;
	
	/* direct fill: a cacheable simple load that misses on port 2 while the l1d is
	 * otherwise idle (ACTIVE, MQ empty, port 1 idle, no flush) and whose victim is
	 * clean and not just written by port 1 (rr_last_wr: the port-2 read could predate
	 * that write) starts its fill here.  Anything else takes the MQ path. */
	t_direct_fill = 1'b0;
	t_direct_fill_ok = (r_state == ACTIVE) && r_got_req2 && !w_p2_dead &&
			   r_req2.lsu_hold && !r_req2.is_store && t_remapped_req2.cached &&
			   !t_port2_hit_cache && !r_hit_busy_addr2 &&
			   mem_q_empty && !r_got_req && !rr_last_wr && !r_lock_cache &&
			   !n_flush_req && !n_flush_cl_req && !r_fill_rsp_pend &&
			   !(r_valid_out2 && r_dirty_out2) &&
			   /* the victim port 2 read (VA index) must be the set the fill
			    * replaces (PA index): differs only when the L1D exceeds a page */
			   (r_cache_idx2 == t_req2_idx);

	/* fill -> load bypass response (w_fill_bypass): built from the port-1 defaults
	 * above; a deferred one (r_fill_rsp_pend) goes out in the always-free next slot */
	n_fill_rsp_pend = 1'b0;
	t_fill_rsp = n_core_mem_rsp;
	t_fill_rsp.data = t_rsp_data[`M_WIDTH-1:0];
	t_fill_rsp.dst_valid = r_req.dst_valid;
	t_fill_rsp.bad_addr = r_req.bad_addr;
	if(r_fill_rsp_pend)
	  begin
	     n_core_mem_rsp = r_fill_rsp;
	     n_core_mem_rsp_valid = 1'b1;
	  end

	/* port 2 (first pass) -- processed in ACTIVE and, for hit-under-miss, while a
	 * fill is outstanding (INJECT_RELOAD): port 2 only READS the arrays and the
	 * fill is the only writer, so the two never collide.  A request to the set
	 * being filled is treated as a miss (r_fill_conflict2). */
	if(r_got_req2 && w_p2_go && ((r_state == ACTIVE) || (r_state == INJECT_RELOAD)))
		 begin
		    n_core_mem_rsp.data = r_req2.addr;
		    n_core_mem_rsp.rob_ptr = r_req2.rob_ptr;
		    n_core_mem_rsp.dst_ptr = r_req2.dst_ptr;
		    n_core_mem_rsp.fp_dst = r_req2.fp_dst;
		    n_core_mem_rsp.lsu_hold = r_req2.lsu_hold;
		    n_core_mem_rsp.lsu_idx = r_req2.lsu_idx;
		    n_core_mem_rsp.restart_id = r_req2.restart_id;
		    if(r_req2.commit)
		      begin
			 /* retired plain store: queue its write (fires at the MQ head) */
			 t_push_miss = 1'b1;
		      end
		    else if(w_p2_dead)
		      begin
			 n_core_mem_rsp.dst_valid = r_req2.dst_valid;
			 n_core_mem_rsp.bad_addr = r_req2.bad_addr;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_req2.op == MEM_PREFETCH)
		      begin
			 /* load to r31/f31 (no destination): the 21264 drops a prefetch that
			  * would fault and need not fetch the line; answer at once with no
			  * register write and no fault.  (TODO: start a fill on a miss.) */
			 n_core_mem_rsp.dst_valid = 1'b0;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_req2.op == MEM_MOV)
		      begin
			 /* int <-> fp register move: no memory access and no
			  * translation, the value rides in addr and is echoed back */
			 n_core_mem_rsp.dst_valid = r_req2.dst_valid;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_req2.bad_addr)
		      begin
			 n_core_mem_rsp.data = r_req2.addr;
			 n_core_mem_rsp.dst_valid = r_req2.dst_valid;
			 n_core_mem_rsp.bad_addr = r_req2.bad_addr;
			 n_core_mem_rsp_valid = 1'b1;			 
		      end
		    /* DTB faults (placeholders, constant 0 -- see DTB PLACEHOLDER), in
		     * priority order.  The faulting VA (r_req2.addr) goes back in .data:
		     * the trap flow loads it into VA / MM_STAT. */
		    else if(r_dtb_miss)
		      begin
			 n_core_mem_rsp.data = r_req2.addr;
			 n_core_mem_rsp.dst_valid = 1'b0;
			 n_core_mem_rsp.dtb_miss = 1'b1;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_dtb_acv)
		      begin
			 n_core_mem_rsp.data = r_req2.addr;
			 n_core_mem_rsp.dst_valid = 1'b0;
			 n_core_mem_rsp.acv = 1'b1;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_dtb_fo_r | r_dtb_fo_w)
		      begin
			 /* a /w load can raise both (MM_STAT FOR | FOW) */
			 n_core_mem_rsp.data = r_req2.addr;
			 n_core_mem_rsp.dst_valid = 1'b0;
			 n_core_mem_rsp.fo_w = r_dtb_fo_w;
			 n_core_mem_rsp.fo_r = r_dtb_fo_r;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_req2.is_store && r_req2.lsu_hold)
		      begin
			 /* plain store address pass: record PA/mask in the store buffer and
			  * ack (the ROB entry completes); the LSU holds the store until it
			  * retires, then commits it */
			 t_sb_wr = 1'b1;
			 n_core_mem_rsp.dst_valid = 1'b0;
			 if(r_req2.op == MEM_SC || r_req2.op == MEM_SCD)
			   begin
			      /* STx_C: answer the lock flag now; the commit writes only if it
			       * held (sc_ok).  Do NOT require a cache hit, else a
			       * conflict-displaced line livelocks the STx_C. */
			      n_core_mem_rsp.data = {{(`M_WIDTH-1){1'b0}}, w_match_link2};
			      n_core_mem_rsp.dst_valid = r_req2.dst_valid;
			   end
			 n_core_mem_rsp.bad_addr = r_req2.bad_addr;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_req2.lsu_hold && !r_req2.is_store && !t_remapped_req2.cached && !w_req2_nonspec)
		      begin
			 /* uncached simple load, still speculative: back to the LSU */
			 t_pt2 = "U";
			 n_core_mem_blk_valid = 1'b1;
			 n_core_mem_rsp.blk = BLK_UNCACHEABLE;
		      end
		    else if(t_sb_blk)
		      begin
			 n_core_mem_blk_valid = 1'b1;
			 n_core_mem_rsp.blk = t_sb_code;
			 n_core_mem_rsp.blk_st = t_sb_blk_st;
		      end
		    else if(t_sb_fwd && r_req2.lsu_hold)
		      begin
			 /* store->load forward (t_data2 already merged) */
			 t_pt2 = "V";
			 n_core_mem_rsp.data = t_rsp_data2[`M_WIDTH-1:0];
			 n_core_mem_rsp.dst_valid = r_req2.dst_valid;
			 n_core_mem_rsp.bad_addr = r_req2.bad_addr;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    /* L1D_PORT2_ALWAYS_MISS: force port-2 ops off the FAST-HIT reply path
		     * and down the miss queue instead.  Diagnostic for whether the
		     * port-2 fast-hit reply is the source of the stale-register
		     * load-use failure captured 2026-08-29/30.
		     * Deliberately gates only the REPLY, not t_port2_hit_cache itself,
		     * so hit counters and r_missed[] stay truthful.  The else branch
		     * below already services present-but-busy lines via the MQ, so this
		     * reuses an exercised path rather than a new one -- and unlike
		     * L1D_ONE_MEMOP it never REFUSES a request, which is what wedged
		     * retirement on silicon in the 2026-07-26 attempt. */
		    /* An access whose translated PA is uncached (t_remapped_req2.cached,
		     * PA<43>) must not fast-hit: w_uncachable_req only saw exec's hint.
		     * It falls to the miss queue, where it waits for the ROB head. */
		    else if(t_port2_hit_cache && !r_hit_busy_addr2 && !w_p2_force_miss && !r_fill_conflict2 && t_remapped_req2.cached)
		      begin
`ifdef P2_FASTHIT_PROBE
			 $display("[P2FH] port2 fast-hit reply");
`endif
`ifdef VERBOSE_L1D
			 $display("cycle %d port2 hit for uuid %d, addr %x, data %x", 
				  r_cycle, r_req2.uuid, r_req2.addr, t_rsp_data2);
`endif
			 t_pt2 = "H";
			 n_core_mem_rsp.data = t_rsp_data2[`M_WIDTH-1:0];
                         n_core_mem_rsp.dst_valid = t_rsp_dst_valid2;
			 if(!r_req2.is_store)
			   begin
			      n_cache_hits = r_cache_hits + 'd1;
			      n_cache_accesses = r_cache_accesses + 'd1;
			   end
                         n_core_mem_rsp_valid = 1'b1;
			 n_core_mem_rsp.bad_addr = r_req2.bad_addr;
		      end
		    else
		      begin
			 if(t_direct_fill_ok)
			   begin
			      /* same request the port-1 clean-miss arm would make, one pass
			       * earlier; r_req becomes the fill's owner (w_fill_bypass) */
			      t_direct_fill = 1'b1;
			      n_req = t_remapped_req2;
			      n_req_idx = t_req2_idx;
			      n_reload_issue = 1'b1;
			      t_miss_idx = t_req2_idx;
			      t_miss_addr = t_remapped_req2.addr;
			      n_inhibit_write = 1'b0;
			      n_lock_cache = 1'b0;
			      n_mem_req_cacheable = 1'b1;
			      n_mem_req_mask = 16'hffff;
			      n_mem_req_addr = {{(`IO_PA_WIDTH-`PA_WIDTH){1'b0}}, t_remapped_req2.addr[`PA_WIDTH-1:`LG_L1D_CL_LEN], {`LG_L1D_CL_LEN{1'b0}}};
			      n_mem_req_idx = t_req2_idx;
			      n_mem_req_opcode = MEM_LW;
			      n_mem_req_valid = 1'b1;
			      n_state = INJECT_RELOAD;
			   end
			 else
			   begin
			      t_push_miss = 1'b1;
			   end
			 /* the access counters count load lookups: a fast hit (above) or a
			  * tag miss here.  A load whose line is present but busy replays
			  * and is counted then; stores are not counted */
			 if(!t_port2_hit_cache && !r_req2.is_store)
			   begin
			      n_cache_accesses = r_cache_accesses + 'd1;
			   end
			 t_pt2 = r_req2.is_store ? 8'd0 : "M";
			 /* cacheable simple load: hand it back to the LSU with a block
			  * code; the MQ entry only fetches the line and sends the wakeup */
			 if(r_req2.lsu_hold && t_remapped_req2.cached)
			   begin
			      n_core_mem_blk_valid = 1'b1;
			      n_core_mem_rsp.blk = (t_port2_hit_cache && !r_fill_conflict2) ? BLK_ST_CONFLICT : BLK_MISS;
			   end
		      end
		 end // if (r_got_req2)

	case(r_state)
	  INITIALIZE:
	    begin
	       n_state = INIT_CACHE;
	       t_cache_idx = 'd0;	       
	    end
	  INIT_CACHE:
	    begin
	       t_cache_idx = r_cache_idx + 'd1;
	       t_mark_invalid = 1'b1;   /* every set, the last one included */
	       if(r_cache_idx == (L1D_NUM_SETS-1))
		 begin
		    //$display("flush done at cycle %d", r_cycle);
		    n_state = ACTIVE;
		    n_flush_complete = 1'b1;
		 end
	       else
		 begin
		    t_cache_idx = r_cache_idx + 'd1;		    
		 end
	    end
	  ACTIVE:
	    begin
	       

	       if(r_got_req)
		 begin
		    /* flush_cl / flush_req cover PALcode's needs, and I/O space is
		     * uncached by PA<43> */
		    if((r_req.cached == 1'b0) && !r_req.is_store && drain_ds_complete && dead_rob_mask[r_req.rob_ptr])
		      begin
			 /* dead uncached load (younger than a mispredict/fault, parked in the
			  * queue waiting for a ROB head it will never reach): complete it with
			  * no memory access so the inflight counts drain */
			 t_ucld_dead_drop = 1'b1;
			 n_core_mem_rsp.dst_valid = r_req.dst_valid;
			 n_core_mem_rsp.bad_addr = r_req.bad_addr;
			 n_core_mem_rsp_valid = 1'b1;
		      end
		    else if(r_req.cached == 1'b0)
		      begin
			 if(r_valid_out && (r_tag_out == r_cache_tag))
			   begin
			      /* uncached access aliases a resident cache line: invalidate
			       * it (write back first if dirty) so DRAM is authoritative,
			       * then re-issue the uncached request (no longer aliasing). */
			      t_got_miss = 1'b1;
			      t_mark_invalid = 1'b1;
			      n_uncache_wb_dirty = r_dirty_out;
			      n_state = UNCACHE_WB;
			      if(r_dirty_out)
				begin
				   n_mem_req_addr = w_line_pa;
				   n_mem_req_idx = r_cache_idx;
				   n_mem_req_cacheable = 1'b1;
				   n_mem_req_opcode = MEM_SW;
				   n_mem_req_store_data = t_data;
				   n_mem_req_mask = 16'hffff;
				   n_mem_req_valid = 1'b1;
				   n_inhibit_write = 1'b1;
				end
			   end
			 else
			   begin
			      n_mem_req_cacheable = 1'b0;
			      n_mem_req_mask = t_mem_req_mask;
			 n_state = r_req.is_store ? INJECT_UNCACHE_STORE : INJECT_UNCACHE_LOAD;
			 n_mem_req_valid = 1'b1;
			 n_mem_req_opcode = r_req.is_store ? MEM_SW : MEM_LW;
			 n_mem_req_addr = {r_req.addr[`IO_PA_WIDTH-1:`LG_L1D_CL_LEN], {`LG_L1D_CL_LEN{1'b0}}};   /* the uncached op : the full PA */
			 n_mem_req_idx = r_req_idx;
			 n_mem_req_store_data = t_array_data;
			 t_got_miss = 1'b1;
			 
			 //$display("uncachable req at pc %x to addr %x, is store %b, data %x, mask %b, rob ptr %x\n", 
			 //r_req.pc, {r_req.addr[31:4], 4'd0}, r_req.is_store, r_req.data,
			 //t_mem_req_mask, r_req.rob_ptr);
			 
			   end
		      end // if (r_req.cached == 1'b0)
		    else if(r_valid_out && (r_tag_out == r_cache_tag))
		      begin /* valid cacheline - hit in cache */
			 if(r_req.commit)
			   begin
			      /* plain store written: free its LSU slot */
			      n_core_mem_st_done_valid = 1'b1;
			   end
			 else if(r_req.is_store)
			   begin
			      /* unreachable: every store is a commit */
			   end
			 else
			   begin
			      t_pt1 = "P";
			      n_core_mem_rsp.data = t_rsp_data[`M_WIDTH-1:0];
			      n_core_mem_rsp.dst_valid = t_rsp_dst_valid;
			      n_core_mem_rsp_valid = 1'b1;
			      n_core_mem_rsp.bad_addr = r_req.bad_addr;
			   end
		      end // if (r_valid_out && (r_tag_out == r_cache_tag))
		    else if(r_valid_out && r_dirty_out && (r_tag_out != r_cache_tag) )
		      begin
			 
			 n_reload_issue = 1'b1; //r_is_retry;			 			 
			 t_got_miss = 1'b1;
			 n_inhibit_write = 1'b1;
			 if(r_hit_busy_addr && r_is_retry || !r_hit_busy_addr)
			   begin
			      n_reload_issue = 1'b1;
			      n_mem_req_addr = w_line_pa;
			      n_mem_req_idx = r_cache_idx;
			      n_mem_req_cacheable = 1'b1;
			      n_mem_req_opcode = MEM_SW;
			      n_mem_req_store_data = t_data;
			      n_mem_req_mask = 16'hffff;
			      
			      n_inhibit_write = 1'b1;
			      t_miss_idx = r_cache_idx;
			      t_miss_addr = r_req.addr;

			      n_lock_cache = 1'b1;
			      if((rr_cache_idx == r_cache_idx) && rr_last_wr)
				begin
				   //$display("inflight write to line, must wait");
				   t_cache_idx = r_cache_idx;
				   n_state = WAIT_INJECT_RELOAD;
				   n_mem_req_valid = 1'b0;				   
				end
			      else
				begin
				   //$display("no wait");
				   n_state = INJECT_RELOAD;				   
				   n_mem_req_valid = 1'b1;
				end
			   end // if (!t_stall_for_busy)
		      end
		  else
		    begin
		       
`ifdef VERBOSE_L1D
		       $display("at cycle %d : cache invalid miss for rob ptr %d, r_is_retry %b, addr %x, uuid %d, is store %b, r_cache_idx = %d, r_cache_tag = %d, valid %b",
				r_cycle, r_req.rob_ptr, r_is_retry, r_req.addr, r_req.uuid, r_req.is_store, r_cache_idx, r_cache_tag, r_valid_out);
`endif

		       t_got_miss = 1'b1;
		       n_inhibit_write = 1'b0;	

		       if(r_hit_busy_addr && r_is_retry || !r_hit_busy_addr || r_lock_cache)
			 begin
			    n_reload_issue = 1'b1; 


			    t_miss_idx = r_cache_idx;
			    t_miss_addr = r_req.addr;		       
			    n_mem_req_cacheable = 1'b1;
			    n_mem_req_mask = 16'hffff;
			    t_cache_idx = r_cache_idx;
			    
			    if((rr_cache_idx == r_cache_idx) && rr_last_wr)
			      begin
				 n_mem_req_addr = w_line_pa;
				 n_mem_req_idx = r_cache_idx;
			    n_lock_cache = 1'b1;
			    n_mem_req_opcode = MEM_SW;
			    n_state = WAIT_INJECT_RELOAD;
			    n_mem_req_valid = 1'b0;
			      end                                                             
			    else
			      begin
				 n_lock_cache = 1'b0;
				 n_mem_req_addr = {{(`IO_PA_WIDTH-`PA_WIDTH){1'b0}}, r_req.addr[`PA_WIDTH-1:`LG_L1D_CL_LEN], {`LG_L1D_CL_LEN{1'b0}}};
				 n_mem_req_idx = r_req_idx;
				 n_mem_req_opcode = MEM_LW;				 
				 n_state = INJECT_RELOAD;
				 n_mem_req_valid = 1'b1;
			      end
			 end // if (!t_stall_for_busy)
		    end // else: !if(r_valid_out && r_dirty_out && (r_tag_out != r_cache_tag)...
	       end // if (r_got_req)




	       
	     if(!mem_q_empty && !t_got_miss && !r_lock_cache && !t_prb_pend)
	       begin
		  if(!t_mh_block)
		    begin
		       if(!t_mem_head.commit && (t_mem_head.restart_id != restart_color))
			 begin
			    /* queued op of a flushed era: drop it (a dead store never
			     * writes, a dead uncached load never touches the device).
			     * (store-buffer and LSU state belong to the new era) */
			    t_pop_mq = 1'b1;
			    t_mq_stale_drop = 1'b1;
			    t_mq_stale_owed = !t_mem_head.is_store;
			 end
		       else if(t_mem_head.commit)
			 begin
			    /* retired plain store: data is in the entry, no graduation wait */
			    t_pop_mq = 1'b1;
			    n_req = t_mem_head;
			    n_req_idx = r_mq_addr[r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0]];
			    t_cache_idx = r_mq_addr[r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0]];
			    t_cache_tag = t_mem_head.addr[`PA_WIDTH-1:TAG_LSB];
			    t_addr = t_mem_head.addr;
			    t_got_req = 1'b1;
			    n_is_retry = 1'b1;
			    n_last_wr = 1'b1;
			 end
		       else if(t_mem_head.cached || w_mq_head_nonspec)
			 begin
			    /* an uncached load (TLB C bit, carried in the queued req) is
			     * released only when non-speculative, like w_uncachable_req at
			     * admission; a dead one reaching drain is answered without the
			     * device access by the port-1 uncached arm */
			    t_pop_mq = 1'b1;
			    n_req = t_mem_head;
			    n_req_idx = r_mq_addr[r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0]];
			    t_cache_idx = r_mq_addr[r_mq_head_ptr[`LG_MRQ_ENTRIES-1:0]];
			    t_cache_tag = t_mem_head.addr[`PA_WIDTH-1:TAG_LSB];
			    t_addr = t_mem_head.addr;
			    t_got_req = 1'b1;
			    n_is_retry = 1'b1;
			    n_last_rd = 1'b1;
			    t_got_rd_retry = 1'b1;
			    
`ifdef VERBOSE_L1D			    
			    $display("firing load for %x at cycle %d for rob ptr %d, uuid %d", 
				     t_mem_head.addr, r_cycle, t_mem_head.rob_ptr, t_mem_head.uuid);
`endif
			 end
		    end
	       end

	       
	       if(t_prb_pend)
		 begin
		    /* stage B: a probe is waiting for the port-1/port-2 pipes to drain */
		 end
	       else if((core_mem_req_valid || w_p2_hold) &&
		  /* port2 is a 2-stage pipe: the request is ACKed here in ACTIVE but
		   * PROCESSED next cycle under `ACTIVE:`.  If this cycle's logic already
		   * decided to leave ACTIVE (a miss, a flush -> FLUSH_CL_WAIT, ...), the
		   * accepted request lands in a state
		   * with no port2 handling and is SILENTLY DROPPED -- no ack, no MQ push,
		   * no fault.  The op then never completes and, being older, blocks retire
		   * forever.  Don't
		   * take it: core_mem_req_valid stays asserted and we accept once back in
		   * ACTIVE. */
		  (n_state == ACTIVE) &&
		  !t_got_miss && 
		  !t_got_rd_retry &&
		  !t_cm_block_stall &&
		  t_p2_ok
		  )
	       begin
		  t_p2_accept = 1'b1;
	       end // if (core_mem_req_valid &&...
	       else if(r_flush_req && w_l1d_drained)
		 begin
		    n_state = FLUSH_CACHE;
		    n_mem_req_mask = 16'hffff;
		    n_mem_req_cacheable = 1'b1;
`ifdef VERILATOR
		    if(!mem_q_empty) $stop();
		    if(r_got_req && r_last_wr) $stop();
`endif
		    //$display("flush begins at cycle %d, mem_q_empty = %b", 
		    //r_cycle, mem_q_empty);
		    t_cache_idx = 'd0;
		    n_flush_req = 1'b0;
		 end
	       else if(r_flush_cl_req && w_l1d_drained)
		 begin
`ifdef VERILATOR
		    if(!mem_q_empty) $stop();
		    if(r_got_req && r_last_wr) $stop();
`endif
		    t_cache_idx = flush_cl_addr[IDX_STOP-1:IDX_START];
		    //$display("flush addr %x, maps to cl %d at cycle", flush_cl_addr, t_cache_idx, r_cycle);
		    n_flush_cl_req = 1'b0;
		    n_state = FLUSH_CL;
		 end
	    end // case: ACTIVE
	  PROBE_CHK:
	    begin
	       /* r_*_out are the probed line (read in the entry cycle; r_cache_idx is its
		* index, so t_mark_invalid writes valid/dirty there) */
	       t_prb_hit = r_valid_out && (r_tag_out == r_prb_tag);
	       if(t_prb_hit)
		 begin
		    t_mark_invalid = 1'b1;
		 end
	       n_prb_ack = 1'b1;
	       n_prb_dirty = t_prb_hit && r_dirty_out;
	       n_prb_wbif = 1'b0;
	       n_prb_data = r_array_out;
	       /* D3 (in-transit writeback): if this L1D is waiting on its own writeback of
		* the probed line (MEM_SW victim / MEM_WB flush_cl writeback -- the line was already
		* invalidated when it was issued), that dirty data is not in the array but
		* is still newer than the L2's.  The L2 serves one request to completion and
		* takes a snoop only in IDLE, so the writeback has not been accepted yet:
		* hand its data over in the ack.  Without it a DMA-out between this probe
		* and the writeback's landing would read stale DRAM.  probe_wbif tells the
		* L2 that the request is still coming, so a snoop can absorb it (the late
		* landing would otherwise put this data back over a DMA-in).  Cacheable only:
		* an uncached store (I/O space, PA<43>) is not a line of DRAM, whatever its
		* low PA bits. */
	       if((r_prb_ret != ACTIVE) && r_mem_req_cacheable &&
		  ((r_mem_req_opcode == MEM_SW) || (r_mem_req_opcode == MEM_WB)) &&
		  (r_mem_req_addr[`PA_WIDTH-1:`LG_L1D_CL_LEN] == probe_addr[`PA_WIDTH-1:`LG_L1D_CL_LEN]))
		 begin
		    n_prb_dirty = 1'b1;
		    n_prb_wbif = 1'b1;
		    n_prb_data = r_mem_req_store_data;
		 end
	       n_prb_seen = 1'b1;
	       t_cache_idx = r_prb_save;
	       n_state = r_prb_ret;
	    end
	  WAIT_INJECT_RELOAD:
	    begin
	       n_mem_req_valid = 1'b1;
	       n_state = INJECT_RELOAD;
	       n_mem_req_store_data = t_data;
	    end
	  INJECT_RELOAD:
	    begin
	       //$display("waiting reload for addr %x at cycle %d", r_req.addr, r_cycle);
	       	if(mem_rsp_valid)
		  begin
		     if(w_fill_bypass)
		       begin
			  t_pt1 = "P";
			  if(r_got_req2 && w_p2_go)
			    begin
			       n_fill_rsp_pend = 1'b1;
			    end
			  else
			    begin
			       n_core_mem_rsp = t_fill_rsp;
			       n_core_mem_rsp_valid = 1'b1;
			    end
			  n_state = ACTIVE;
		       end
		     else
		       begin
			  n_state = r_reload_issue ? HANDLE_RELOAD : ACTIVE;
		       end
		     n_inhibit_write = 1'b0;
		     n_reload_issue = 1'b0;
		  end
		else if(t_p2_ok && (w_p2_hold || !core_mem_req.is_atomic) && !t_prb_pend)
		  begin
		     /* hit-under-miss: keep taking port-2 requests while the fill is out */
		     t_p2_accept = 1'b1;
		  end
	    end
	  INJECT_UNCACHE_STORE:
	    begin
	       //$display("cycle %d, waiting for rsp %b", r_cycle, mem_rsp_valid);
	       if(mem_rsp_valid)
		 begin
		    //$display("rsp complete, going to active");
		    n_state = ACTIVE;
		    n_core_mem_st_done_valid = r_req.commit;
		 end
	    end
	  INJECT_UNCACHE_LOAD:
	    begin
	       if(mem_rsp_valid)
		 begin
		    //$display("data returns for uncached load");
		    t_pt1 = "P";
		    n_core_mem_rsp.data = t_rsp_data[`M_WIDTH-1:0];
                    n_core_mem_rsp.dst_valid = r_req.dst_valid & !mem_rsp_bad;
		    n_core_mem_rsp.bad_addr = r_req.bad_addr;		    
		    n_core_mem_rsp.mchk = mem_rsp_bad;   /* bus error -> machine check at retirement */
                    n_core_mem_rsp_valid = 1'b1;
		    n_state = ACTIVE;		    
		 end
	       
	    end
	  UNCACHE_WB:
	    begin
	       /* aliasing line invalidated (+ written back if dirty); re-issue
		* the uncached request now that it no longer aliases. */
	       if(!r_uncache_wb_dirty || mem_rsp_valid)
		 begin
		    n_inhibit_write = 1'b0;
		    n_uncache_wb_dirty = 1'b0;
		    t_got_req = 1'b1;
		    t_cache_idx = r_req_idx;
		    t_cache_tag = r_req.addr[`PA_WIDTH-1:TAG_LSB];
		    t_addr = r_req.addr;
		    n_state = ACTIVE;
		 end
	    end
	  HANDLE_RELOAD:
	    begin
	       t_cache_idx = r_req_idx;
	       t_cache_tag = r_req.addr[`PA_WIDTH-1:TAG_LSB];
	       n_last_wr = n_req.is_store;
	       t_got_req = 1'b1;
	       //$display("firing got req at cycle %d, rob ptr %d from HANDLE_RELOAD for uuid %d", r_cycle, r_req.rob_ptr, r_req.uuid);
	       t_addr = r_req.addr;
	       //n_is_retry = 1'b1;
	       n_did_reload = 1'b1;
	       n_state = ACTIVE;
	    end
	  FLUSH_CL:
	    begin
	       if(flush_cl_inval)
		 begin
		    /* line invalidate: drop the line WITHOUT writeback, but only on a
		     * real hit (tag match) so we never discard a different dirty line
		     * that happens to alias this index.  Then tell the L2 to drop its
		     * copy too. */
		    if(r_valid_out && (r_tag_out == flush_cl_addr[`PA_WIDTH-1:TAG_LSB]))
		      begin
			 t_mark_invalid = 1'b1;
		      end
		    n_mem_req_addr = {{(`IO_PA_WIDTH-`PA_WIDTH){1'b0}}, flush_cl_addr[`PA_WIDTH-1:`LG_L1D_CL_LEN],{`LG_L1D_CL_LEN{1'b0}}};
		    n_mem_req_idx = flush_cl_addr[IDX_STOP-1:IDX_START];
		    n_mem_req_opcode = MEM_INVL;
		    n_mem_req_cacheable = 1'b1;
		    n_mem_req_mask = 16'hffff;
		    n_mem_req_valid = 1'b1;
		    n_state = FLUSH_CL_WAIT;
		 end
	       else if(r_dirty_out)
		 begin
		    /* line writeback: write the dirty line through to DRAM via MEM_WB --
		     * the L2 flushes its copy (or writes the carried data straight to
		     * DRAM on an L2 miss) so the line actually reaches memory.
		     * Invalidate the line too: it must not stay VALID+DIRTY, or a later
		     * DMA-in to that line is shadowed by the stale copy (read hits it,
		     * eviction writes it over the DMA data). */
		    t_mark_invalid = 1'b1;
		    n_mem_req_addr = w_line_pa;
		    n_mem_req_idx = r_cache_idx;
		    n_mem_req_opcode = MEM_WB;
		    n_mem_req_cacheable = 1'b1;
		    n_mem_req_store_data = t_data;
		    n_state = FLUSH_CL_WAIT;
		    n_inhibit_write = 1'b1;
		    n_mem_req_valid = 1'b1;
		 end
	       else
		 begin
		    /* clean (or non-hit) line: nothing to write back. */
		    t_mark_invalid = 1'b1;
		    n_flush_complete = 1'b1;
		    n_state = ACTIVE;
		 end
	    end // case: FLUSH_CL
	  FLUSH_CL_WAIT:
	    begin
	       	if(mem_rsp_valid)
		  begin
		     n_inhibit_write = 1'b0;
		     /* the flush_cl line is done; complete the handshake */
		     n_flush_complete = 1'b1;
		     n_state = ACTIVE;
		  end
	    end
	  FLUSH_CACHE:
	    begin
	       t_cache_idx = r_cache_idx + 'd1;
	       if(!r_dirty_out)
		 begin
		    t_mark_invalid = 1'b1;
		    t_cache_idx = r_cache_idx + 'd1;
		    if(r_cache_idx == (L1D_NUM_SETS-1))
		      begin
			 n_state = ACTIVE;
			 n_flush_complete = 1'b1;
		      end
		 end
	       else
		 begin
		    /* dirty: write it back AND invalidate it now, like FLUSH_CL.  The
		     * MEM_SW response lands in FLUSH_CACHE_WAIT, where
		     * w_cacheable_mem_rsp_valid (INJECT_RELOAD only) never writes the
		     * valid bit, so without this the line stayed VALID+DIRTY after a
		     * whole-cache flush: the L2 cleared pd on the SW, the L2 flush then
		     * dropped its copy (inclusion broken), DMA data landed under a stale
		     * L1D copy, and a later eviction wrote the stale line back over it.
		     * An external flush must leave every line in I.  A probe during the
		     * wait is served from the in-transit data (D3). */
		    t_mark_invalid = 1'b1;
		    n_mem_req_addr = w_line_pa;
		    n_mem_req_idx = r_cache_idx;
	       n_mem_req_opcode = MEM_SW;
	       n_mem_req_store_data = t_data;
	       n_state = (r_cache_idx == (L1D_NUM_SETS-1)) ? FLUSH_CACHE_LAST_WAIT : FLUSH_CACHE_WAIT;
	       n_inhibit_write = 1'b1;
	       n_mem_req_valid = 1'b1;
	    end // else: !if(r_valid_out && !r_dirty_out)
	    end // case: FLUSH_CACHE
	  FLUSH_CACHE_LAST_WAIT:
	    begin
	       t_cache_idx = r_cache_idx;
	       //$display("stuck in flush cache at cycle %d", r_cycle);
	       	if(mem_rsp_valid)
		  begin
		     n_state = ACTIVE;
		     n_inhibit_write = 1'b0;
		     n_flush_complete = 1'b1;
		  end
	    end	  
	  FLUSH_CACHE_WAIT:
	    begin
	       t_cache_idx = r_cache_idx;
	       //$display("stuck in flush cache at cycle %d", r_cycle);
	       	if(mem_rsp_valid)
		  begin
		     n_state = FLUSH_CACHE;
		     n_inhibit_write = 1'b0;
		  end
	    end
	  default:
	    begin
	    end
	endcase // case r_state
	/* stage B: take a pending probe when neither port pipe holds a request, no response
	 * is arriving, and the current state is ACTIVE or only waiting on the L2 (and is not
	 * leaving this cycle).  The read this state wanted (t_cache_idx) is saved and
	 * re-issued when the probe is done, so the state resumes with its RAM outputs. */
	if(t_prb_pend && !r_got_req && !r_got_req2 && !mem_rsp_valid &&
	   (n_state == r_state) && t_prb_ok_state)
	  begin
	     n_prb_save = t_cache_idx;
	     n_prb_ret = r_state;
	     n_prb_tag = probe_addr[`PA_WIDTH-1:TAG_LSB];
	     t_cache_idx = (probe_addr[IDX_STOP-1:IDX_START] & IDX_PG_MASK) | (`LG_L1D_NUM_SETS'(probe_colour) << IDX_IN_PG);
	     n_state = PROBE_CHK;
	  end
	/* a request from a flushed era (restart_id): ack and drop it */
	if(t_req_stale && ((r_state == ACTIVE) || (r_state == INJECT_RELOAD)))
	  begin
	     core_mem_req_ack = 1'b1;
	  end
`ifdef VIVT_L1D_FAST
	if(t_p2_accept && w_p2_hold)
	  begin
	     /* re-inject the held request: re-read its set; the DTB has its PA next cycle */
	     t_cache_idx2 = r_req2.addr[IDX_STOP-1:IDX_START];
	     t_cache_tag2 = r_req2.addr[`PA_WIDTH-1:TAG_LSB];
	     t_reinj2 = 1'b1;
	     n_last_wr2 = r_last_wr2;
	     n_last_rd2 = r_last_rd2;
	  end
	else
`endif
	if(t_p2_accept)
	  begin
		  //use 2nd read port
		  t_cache_idx2 = core_mem_req.addr[IDX_STOP-1:IDX_START];
		  t_cache_tag2 = core_mem_req.addr[`PA_WIDTH-1:TAG_LSB];
		  n_req2 = core_mem_req;
		  core_mem_req_ack = 1'b1;
		  t_got_req2 = 1'b1;

		  //if(core_mem_req.op == MEM_LW && core_mem_req.addr[1:0] != 'd0)
		  //begin
		  //$display("unaligned load!!!! from pc %x", core_mem_req.pc);
		  //end
		  
`ifdef VERBOSE_L1D		       
		  $display("accepting new op %d, pc %x, addr %x for rob ptr %d at cycle %d, mem_q_empty %b", 
			   core_mem_req.op, core_mem_req.pc, core_mem_req.addr,
			   core_mem_req.rob_ptr, r_cycle, mem_q_empty);
`endif
		  
		  n_last_wr2 = core_mem_req.is_store && !core_mem_req.commit;
		  n_last_rd2 = !core_mem_req.is_store;
	  end
     end // always_comb

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
      if(t_push_miss && mem_q_full)
	begin
	   $display("attempting to push to a full memory queue");
	   `ifdef VERILATOR $stop(); `endif
	end
	if(t_pop_mq && mem_q_empty)
	  begin
	   $display("attempting to pop an empty memory queue");
	   `ifdef VERILATOR $stop(); `endif
	  end
     end


   logic [31:0] t_stall_reason;
   always_comb
     begin
	t_stall_reason = 'd0;
	if(core_mem_req_valid && !core_mem_req_ack)
	  begin
	     if(t_got_miss) 
	       begin
		  //$display("miss prevents ack at cycle %d", r_cycle);
		  t_stall_reason = 'd1;
	       end
	     else if(mem_q_almost_full||mem_q_full) 
	       begin
		  //$display("full prevents ack at cycle %d", r_cycle);
		  t_stall_reason = 'd2;
	       end
	     else if(t_got_rd_retry)
	       begin
		  //$display("retried load prevents ack at cycle %d", r_cycle);
		  t_stall_reason = 'd4;
	       end
	     else if(r_last_wr2 && (r_cache_idx2 == core_mem_req.addr[IDX_STOP-1:IDX_START]) && !core_mem_req.is_store) 
	       begin
		  //$display("previous write to the same set prevents ack at cycle %d", r_cycle);
		  t_stall_reason = 'd5;
	       end
	     else if(t_cm_block_stall) 
	       begin
		  //$display("retried store prevents ack at cycle %d", r_cycle);
		  t_stall_reason = 'd6;
	       end
	  end // if (core_mem_req_valid && !core_mem_req_ack)
     end // always_comb
   
   always_ff@(negedge clk)
     begin
	record_l1d(core_mem_req_valid ? 32'd1 : 32'd0,
		   core_mem_req_ack & core_mem_req_valid ? 32'd1 : 32'd0,
		   core_mem_req_ack & core_mem_req_valid & core_mem_req.is_store ? 32'd1 : 32'd0,		   
		   {{32-N_MQ_ENTRIES{1'b0}},r_hit_busy_addrs},
		   t_stall_reason);
     end
`endif
    
`ifdef VERILATOR
   /* co-sim store check: report each store written into the array -- its PA (a
    * commit's r_req.addr is the store buffer's translated PA) and its data -- so the
    * harness can diff it against the golden ISS stream */
   always_ff @(negedge clk)
     begin
	if(t_wr_array & ((r_req.op == MEM_SB) | (r_req.op == MEM_SH) |
			 (r_req.op == MEM_SW) | (r_req.op == MEM_SD) |
			 (r_req.op == MEM_SC) | (r_req.op == MEM_SCD)))
	  begin
	     /* the data as the store's source register held it (sts : already
	      * narrowed by exec) - the convention alpha_interp's log_store and
	      * the old nu_l1d use, which the harness compares against */
	     wr_log(r_req.pc, 32'(r_req.rob_ptr), r_req.addr,
		    r_req.data,
		    ((r_req.op == MEM_SC) | (r_req.op == MEM_SCD)) ? 32'd1 : 32'd0);
	  end
     end // always_ff
`endif

`ifdef L1D_STATE_PROFILE
   /* WHERE DO THE CYCLES GO -- per-state occupancy of the L1D FSM.
    *
    * membw showed cyc/elem = 48.5 + 2.49*mem_latency: ~2.5 SERIALIZED memory round
    * trips per element plus ~48 cycles of latency-INDEPENDENT overhead.  Occupancy
    * counters localise both without per-load tagging, because the L1D
    * is blocking -- exactly one miss is ever in flight.
    *
    * INJECT_RELOAD is split by r_reload_issue: a DIRTY miss issues MEM_SW and waits
    * here for the writeback, THEN re-enters to wait for the fill.  Two sequential
    * trips through one state is the serialization we are trying to price, so lumping
    * them would hide the very thing being measured. */
   integer r_p_active, r_p_inject_wb, r_p_inject_fill, r_p_wait_inject;
   integer r_p_handle, r_p_uncache, r_p_flush, r_p_other, r_p_total;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_p_active <= 0; r_p_inject_wb <= 0; r_p_inject_fill <= 0;
	     r_p_wait_inject <= 0; r_p_handle <= 0; r_p_uncache <= 0;
	     r_p_flush <= 0; r_p_other <= 0; r_p_total <= 0;
	  end
	else
	  begin
	     r_p_total <= r_p_total + 1;
	     case(r_state)
	       ACTIVE:
		 begin
		    r_p_active <= r_p_active + 1;
		 end
	       INJECT_RELOAD:
		 begin
		    /* r_reload_issue set => HANDLE_RELOAD follows, i.e. a line is being
		     * INSTALLED: this wait is the FILL leg.  Clear => the response
		     * completes a writeback-only trip and we return straight to ACTIVE.
		     * (Named the other way round on first cut -- the transition
		     * `n_state = r_reload_issue ? HANDLE_RELOAD : ACTIVE` is what settles
		     * it.) */
		    if(r_reload_issue)
		      begin
			 r_p_inject_fill <= r_p_inject_fill + 1;
		      end
		    else
		      begin
			 r_p_inject_wb <= r_p_inject_wb + 1;
		      end
		 end
	       WAIT_INJECT_RELOAD:
		 begin
		    r_p_wait_inject <= r_p_wait_inject + 1;
		 end
	       HANDLE_RELOAD:
		 begin
		    r_p_handle <= r_p_handle + 1;
		 end
	       INJECT_UNCACHE_STORE, INJECT_UNCACHE_LOAD, UNCACHE_WB:
		 begin
		    r_p_uncache <= r_p_uncache + 1;
		 end
	       FLUSH_CACHE, FLUSH_CACHE_WAIT, FLUSH_CACHE_LAST_WAIT, FLUSH_CL, FLUSH_CL_WAIT:
		 begin
		    r_p_flush <= r_p_flush + 1;
		 end
	       default:
		 begin
		    r_p_other <= r_p_other + 1;
		 end
	     endcase // case (r_state)
	     if((r_p_total % `L1D_PROFILE_PERIOD) == (`L1D_PROFILE_PERIOD-1))
	       begin
		  $display("[l1dprof] total=%0d active=%0d inject_wb=%0d inject_fill=%0d wait_inject=%0d handle=%0d uncache=%0d flush=%0d other=%0d",
			   r_p_total, r_p_active, r_p_inject_wb, r_p_inject_fill,
			   r_p_wait_inject, r_p_handle, r_p_uncache, r_p_flush, r_p_other);
	       end
	  end
     end // always_ff
`endif


endmodule // l1d

