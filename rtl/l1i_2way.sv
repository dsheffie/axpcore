`include "machine.vh"
`include "ev6.vh"
`include "rob.vh"
`include "uop.vh"

`ifdef VERILATOR
import "DPI-C" function void record_fetch(int push1, int push2, int push3, int push4,
					  longint pc0, longint pc1, longint pc2, longint pc3,
					  int bubble, int fq_full);
`endif


module l1i_2way(clk,
	   reset,
	   l1i_state,
	   itb_ctl,
	   mode64,
	   page_walk_req_va,
	   page_walk_req_valid,
	   page_walk_rsp_valid,
	   page_walk_rsp,
	   flush_req,
           wb_no_inv,
	   flush_complete,
	   restart_pc,
	   restart_src_pc,
	   restart_src_is_indirect,
	   restart_valid,
	   restart_ack,
	   retire_valid,
	   retired_call,
	   retired_call_ret_addr,
	   retired_ret,
	   retire_reg_data,
	   retire_reg_valid,
	   branch_pc_valid,
	   branch_pc_is_indirect,
	   branch_pc,
	   target_pc,
	   took_branch,
	   branch_fault,
	   bpu_idx,
	   
	   insn,
	   insn_valid,
	   insn_ack,
	   
	   insn_two,
	   insn_valid_two,
	   insn_ack_two,
	   
	   //output to the memory system
	   mem_req_valid, 
	   mem_req_addr, 
	   mem_req_opcode,
	   //reply from memory system
	   mem_rsp_valid,
	   mem_rsp_load_data,
	   cache_accesses,
	   cache_hits,
	   tlb_accesses,
	   tlb_hits
	   );

   input logic clk;
   input logic reset;
   output logic [3:0] l1i_state;
   input ev6_itb_ctl_t itb_ctl;   /* 21264 I-stream translation (ev6_ixlate) */
   input logic mode64;
   
   output      logic [63:0] page_walk_req_va;
   output logic		    page_walk_req_valid;
   
   input logic		    page_walk_rsp_valid;
   input 		    page_walk_rsp_t 	    page_walk_rsp;

   
   input logic 	      flush_req;
   input logic	      wb_no_inv;
   
   output logic       flush_complete;
   //restart signals
   input logic [`M_WIDTH-1:0] restart_pc;
   input logic [`M_WIDTH-1:0] restart_src_pc;
   input logic 	      restart_src_is_indirect;
   input logic 	      restart_valid;
   output logic       restart_ack;
   //return stack signals
   input logic 			retire_valid;
   input logic 			retired_call;
   input logic [(`M_WIDTH-1):0]	retired_call_ret_addr;
	
   input logic 			retired_ret;

   input logic [`M_WIDTH-1:0] 	retire_reg_data;
   input logic 			retire_reg_valid;

   input logic 			branch_pc_valid;
   input logic			branch_pc_is_indirect;
   input logic [`M_WIDTH-1:0] 	branch_pc;
   input logic [`M_WIDTH-1:0]	target_pc;   
   
   input logic 			took_branch;
   input logic 			branch_fault;
   
   input logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;

   
   output insn_fetch_t insn;
   output logic insn_valid;
   input logic 	insn_ack;
   
   output 	insn_fetch_t insn_two;
   output logic insn_valid_two;
   input logic 	insn_ack_two;

   output logic mem_req_valid;
   
   localparam L1I_NUM_SETS = 1 << `LG_L1I_NUM_SETS;
   localparam L1I_CL_LEN = 1 << `LG_L1D_CL_LEN;
   localparam L1I_CL_LEN_BITS = 1 << (`LG_L1D_CL_LEN + 3);
   localparam LG_WORDS_PER_CL = `LG_L1D_CL_LEN - 2;
   localparam WORDS_PER_CL = 1<<LG_WORDS_PER_CL;
   localparam IDX_START = `LG_L1D_CL_LEN;
   localparam IDX_STOP  = `LG_L1D_CL_LEN + `LG_L1I_NUM_SETS;
   /* VIPT alias handling: a way can be bigger than a page (32KB
    * ways, 8KB Alpha pages), so the index bits above the page offset are VA bits
    * that translation changes.  The tag starts at LG_PG_SZ, so it carries those
    * alias bits and an aliased lookup MISSES; the refill is written at the miss's
    * VA index (r_miss_pc), where the re-lookup reads.  Indexing the refill by PA
    * instead put it in a set the lookup never reads: the fetch missed for ever
    * (Linux's aboot on the ES40, 12-01).  Read-only cache : a synonym is a
    * harmless duplicate line, and IMB / IC_FLUSH invalidate the whole cache.
    * Cache way <= page : TAG_LSB == IDX_STOP, the old tag. */
   localparam TAG_LSB = (IDX_STOP < `LG_PG_SZ) ? IDX_STOP : `LG_PG_SZ;
   localparam N_TAG_BITS = `PA_WIDTH - TAG_LSB;
   localparam WORD_START = 2;
   localparam WORD_STOP = WORD_START+LG_WORDS_PER_CL;
   localparam N_FQ_ENTRIES = 1 << `LG_FQ_ENTRIES;
   localparam RETURN_STACK_ENTRIES = 1 << `LG_RET_STACK_ENTRIES;
   localparam PHT_ENTRIES = 1 << `LG_PHT_SZ;
   localparam BTB_ENTRIES = 1 << `LG_BTB_SZ;

   output logic [(`PA_WIDTH-1):0] mem_req_addr;
   output logic [4:0] 			  mem_req_opcode;
   input logic 				  mem_rsp_valid;
   input logic [L1I_CL_LEN_BITS-1:0] 	  mem_rsp_load_data;
   output logic [63:0] 			  cache_accesses;
   output logic [63:0] 			  cache_hits;
   output logic [63:0] 			  tlb_accesses;
   output logic [63:0] 			  tlb_hits;   
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   wire w_itb_iacv;

   logic [N_TAG_BITS-1:0]		  t_cache_tag, r_cache_tag;

   wire					  w_last_out;
   
   wire [N_TAG_BITS-1:0]		  w_tag_out0, w_tag_out1;

   logic 				  r_pht_update;
   logic [1:0] 				  r_pht_out;
   logic [1:0]				  t_pht_out;
   logic [1:0] 				  t_pht_val;
   logic [7:0]				  r_pht_out_vec, r_pht_update_out;
   logic [7:0]				  t_pht_val_vec;
   
   logic 				  t_do_pht_wr;
   
   logic [`LG_PHT_SZ-1:0] 		  n_pht_idx,r_pht_idx;
   logic [`LG_PHT_SZ-1:0] 		  r_pht_update_idx;
   
   logic 				  r_take_br;
   
   logic [(`M_WIDTH-1):0] 		  r_btb[BTB_ENTRIES-1:0];
   /* branch-predictor update state kept in the front end (291b0cb, bpu_update_indirection):
    * every pushed fetch group writes its predictor metadata here and its insns carry only
    * r_bpu_idx; at retire the core hands back bpu_idx and l1i looks the state up.
    * 2^LG_BPU_TBL_SZ entries >> the insns that can be in flight (FQ + DQ + ROB + stages),
    * so a live entry never wraps. */
   localparam N_BPU_TBL = 1 << `LG_BPU_TBL_SZ;
   logic [`LG_PHT_SZ-1:0] 		  r_bpu_tbl[N_BPU_TBL-1:0];
   logic [`LG_BPU_TBL_SZ-1:0] 		  r_bpu_idx;
   logic 				  t_bpu_alloc;
   wire [`LG_PHT_SZ-1:0] 		  w_branch_pht_idx = r_bpu_tbl[bpu_idx];
   /* BTB: indexed by pc ^ the newest history bits (the original gshare hash, kept
    * separate from the PHT index so a bimodal PHT does not change indirect prediction) */
   wire [`LG_BTB_SZ-1:0] 		  w_btb_n_idx;
   logic [`LG_BTB_SZ-1:0] 		  r_btb_idx;
   logic [`LG_BTB_SZ-1:0] 		  r_bpu_btb_idx[N_BPU_TBL-1:0];
`ifdef ENABLE_ITTAGE
   /* mini-ITTAGE.  Entry: [ITT_W-1] valid, [ITT_W-2 -: ITT_TAG_W] tag,
    * [M_WIDTH+1:M_WIDTH] conf, [M_WIDTH-1:0] target */
   localparam ITT_W = 1 + `ITT_TAG_W + 2 + `M_WIDTH;
   logic [`LG_ITT_SZ-1:0] 		  t_itt_n_idx, r_itt_idx;
   logic [`ITT_TAG_W-1:0] 		  t_itt_n_tag, r_itt_tag;
   logic [ITT_W-1:0] 			  r_itt_out, t_itt_wr_data;
   logic 				  t_itt_hit, t_itt_wr;
   logic [`LG_ITT_SZ-1:0] 		  r_bpu_itt_idx[N_BPU_TBL-1:0];
   logic [`ITT_TAG_W-1:0] 		  r_bpu_itt_tag[N_BPU_TBL-1:0];
   logic 				  r_bpu_itt_hit[N_BPU_TBL-1:0];
   logic [ITT_W-1:0] 			  r_bpu_itt_ent[N_BPU_TBL-1:0];
   logic [`LG_ITT_SZ-1:0] 		  t_ittu_idx;
   logic [`ITT_TAG_W-1:0] 		  t_ittu_tag;
   logic 				  t_ittu_hit;
   logic [1:0] 				  t_ittu_conf;
   logic [ITT_W-1:0] 			  t_ittu_ent;
`endif
   /* direction bits after the TAGE override, in r_pht_out_vec's layout (bit 2k+1 = slot k) */
   wire  [7:0] 				  w_pht_pred_vec;
`ifdef ENABLE_TAGE
   /* mini-TAGE.  Tagged entry: [16] valid, [15:7] tag,
    * [6:5] slot, [4:2] 3b ctr, [1:0] useful */
   localparam T1_W = 1 + `TAGE_TAG_W + 2 + 3 + 2;
   logic [`LG_TAGE_SZ-1:0] 		  t_t1_n_idx, r_t1_idx, t_t2_n_idx, r_t2_idx;
   logic [`TAGE_TAG_W-1:0] 		  t_t1_n_tag, r_t1_tag, t_t2_n_tag, r_t2_tag;
   logic [T1_W-1:0] 			  r_t1_out, r_t2_out;
   wire  				  w_t1_hit, w_t2_hit;
   /* fetch-time copies per bpu entry (blind update at retire) */
   logic [`LG_TAGE_SZ-1:0] 		  r_bpu_t1_idx[N_BPU_TBL-1:0], r_bpu_t2_idx[N_BPU_TBL-1:0];
   logic [`TAGE_TAG_W-1:0] 		  r_bpu_t1_tag[N_BPU_TBL-1:0], r_bpu_t2_tag[N_BPU_TBL-1:0];
   logic 				  r_bpu_t1_hit[N_BPU_TBL-1:0], r_bpu_t2_hit[N_BPU_TBL-1:0];
   logic [T1_W-1:0] 			  r_bpu_t1_ent[N_BPU_TBL-1:0], r_bpu_t2_ent[N_BPU_TBL-1:0];
   /* retire stage, aligned with r_pht_update / r_pht_update_out */
   logic [`LG_TAGE_SZ-1:0] 		  r_t1u_idx, r_t2u_idx;
   logic [`TAGE_TAG_W-1:0] 		  r_t1u_tag, r_t2u_tag;
   logic 				  r_t1u_hit, r_t2u_hit;
   logic [T1_W-1:0] 			  r_t1u_ent, r_t2u_ent;
   logic 				  t_t1_provider, t_t2_provider, t_t1_wr, t_t2_wr;
   logic 				  t_prov_pred, t_alt_pred, t_t1_free, t_t2_free;
   logic [2:0] 				  t_t1_ctr, t_t2_ctr;
   logic [1:0] 				  t_t1_u, t_t2_u, t_pht_old;
   logic [T1_W-1:0] 			  t_t1_wr_data, t_t2_wr_data;
`endif
   
   
   logic [(`N_PD_BITS*WORDS_PER_CL)-1:0]  w_jump_out0, w_jump_out1;
   
   logic [`LG_L1I_NUM_SETS-1:0] 	    t_cache_idx, r_cache_idx;   
   logic 				    r_mem_req_valid, n_mem_req_valid;
   logic [(`M_WIDTH-1):0] 		    r_mem_req_addr, n_mem_req_addr;

   wire [127:0]				    w_array_out0, w_array_out1;   
   

   /* 2-wide fetch queue in two banks: entry i lives in bank i[0] at row i>>1.  The
    * fetch unit pushes and decode pops at most two consecutive entries, so each
    * bank sees one write and one read per cycle (1W1R -> LUTRAM). */
   localparam N_FQ_ROWS = N_FQ_ENTRIES/2;
   insn_fetch_t r_fq_b0[N_FQ_ROWS-1:0];
   insn_fetch_t r_fq_b1[N_FQ_ROWS-1:0];
   
   logic [`LG_FQ_ENTRIES:0] r_fq_head_ptr, n_fq_head_ptr;
   logic [`LG_FQ_ENTRIES:0] r_fq_next_head_ptr, n_fq_next_head_ptr;
   logic [`LG_FQ_ENTRIES:0] r_fq_next_tail_ptr, n_fq_next_tail_ptr;
   
   logic [`LG_FQ_ENTRIES:0] r_fq_tail_ptr, n_fq_tail_ptr;
   logic 		    r_resteer_bubble, n_resteer_bubble;
   
   
   logic 		    fq_full, fq_next_empty, fq_empty;
   logic 		    fq_full2;
   
   
   logic [(`M_WIDTH-1):0]   r_spec_return_stack [RETURN_STACK_ENTRIES-1:0];
   logic [(`M_WIDTH-1):0]   r_arch_return_stack [RETURN_STACK_ENTRIES-1:0];
   logic [`LG_RET_STACK_ENTRIES-1:0] n_arch_rs_tos, r_arch_rs_tos;
   logic [`LG_RET_STACK_ENTRIES-1:0] n_spec_rs_tos, r_spec_rs_tos, t_next_spec_rs_tos;   
   
   logic [`GBL_HIST_LEN-1:0] 	     n_arch_gbl_hist, r_arch_gbl_hist;
   logic [`GBL_HIST_LEN-1:0] 	     n_spec_gbl_hist, r_spec_gbl_hist;

   logic [`GBL_HIST_LEN-1:0] 	     r_last_spec_gbl_hist;
   

   logic [LG_WORDS_PER_CL-1:0]	     t_insn_idx,t_branch_idx;
   
   logic [63:0] 			 n_cache_accesses, r_cache_accesses;
   logic [63:0] 			 n_cache_hits, r_cache_hits;
   
function logic [31:0] select_cl32(logic [L1I_CL_LEN_BITS-1:0] cl, logic[LG_WORDS_PER_CL-1:0] pos);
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
endfunction // select_cl32

function logic [63:0] select_jal_simm(logic [L1I_CL_LEN_BITS-1:0] cl, logic[LG_WORDS_PER_CL-1:0] pos);
   localparam				 PP = (`M_WIDTH-32);   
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
   return {{(`M_WIDTH-23){w32[20]}}, w32[20:0], 2'd0} + 'd4;
endfunction   

function logic [63:0] select_br_simm(logic [L1I_CL_LEN_BITS-1:0] cl, logic[LG_WORDS_PER_CL-1:0] pos);
   localparam				 PP = (`M_WIDTH-32);   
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
   return {{(`M_WIDTH-23){w32[20]}}, w32[20:0], 2'd0} + 'd4;
endfunction   

   
function logic [`N_PD_BITS-1:0] select_pd(logic [(`N_PD_BITS*4)-1:0] cl, logic[LG_WORDS_PER_CL-1:0] pos);
   logic [`N_PD_BITS-1:0] j;
   case(pos)
     2'd0:
       j = cl[(`N_PD_BITS-1):0];
     2'd1:
       j = cl[(2*(`N_PD_BITS))-1:`N_PD_BITS];
     2'd2:
       j = cl[(3*(`N_PD_BITS))-1:(2*(`N_PD_BITS))];       
     2'd3:
       j = cl[(4*(`N_PD_BITS))-1:(3*(`N_PD_BITS))];       
   endcase // case (pos)
   return j;
endfunction

   
   typedef enum logic [3:0] {INITIALIZE = 'd0,
			     IDLE = 'd1,
                             ACTIVE = 'd2,
                             INJECT_RELOAD = 'd3,
			     RELOAD_TURNAROUND = 'd4,
                             FLUSH_CACHE = 'd5,
			     WAIT_FOR_NOT_FULL = 'd6,
			     INIT_PHT = 'd7,
			     TLB_MISS = 'd8,
			     TLB_MISS_TURNAROUND = 'd9,
			     ZERO_PAGE_TLB_MISS = 'd10
			    } state_t;
   
   logic [(`M_WIDTH-1):0] r_pc, n_pc, r_miss_pc, n_miss_pc;
   logic [(`M_WIDTH-1):0] r_cache_pc, n_cache_pc;
   logic [(`M_WIDTH-1):0] r_btb_pc;
   logic [9:0]		  n_tlb_zero_cycles, r_tlb_zero_cycles;
   

   wire [(`M_WIDTH-1):0]  w_cache_pc4 = r_cache_pc + 'd4;
   wire [(`M_WIDTH-1):0]  w_cache_pc8 = r_cache_pc + 'd8;
   wire [(`M_WIDTH-1):0]  w_cache_pc12 = r_cache_pc + 'd12;


   state_t n_state, r_state;
   assign l1i_state = r_state;

   
   // wire [27:0]		  w_cache_page = n_cache_pc[39:12];
   // wire [27:0]		  w_tlb_miss_page = r_miss_pc[39:12];
   // wire			  w_update_pf_cache = (r_state == TLB_MISS) & page_walk_rsp_valid;

   // localparam		  LG_PFC_SZ = 14;
   
   // localparam		  PFC_SZ = 1<<LG_PFC_SZ;
   
   // logic [1:0]		  r_pf_cache[(PFC_SZ-1):0];
   // logic [27-LG_PFC_SZ:0] r_pf_tag[(PFC_SZ-1):0];
   
   // logic [1:0]		  r_pf_score;
   // logic		  r_pf_hit;
   
   // wire [1:0]		  w_new_pf_score = (&r_pf_score) ? r_pf_score : (r_pf_score + 'd1);

   // wire [LG_PFC_SZ-1:0]	  w_pfc_rd_idx = w_cache_page[LG_PFC_SZ-1:0] ^ w_cache_page[(2*LG_PFC_SZ)-1:LG_PFC_SZ];
   // wire [LG_PFC_SZ-1:0]	  w_pfc_wr_idx = w_tlb_miss_page[LG_PFC_SZ-1:0] ^ w_tlb_miss_page[(2*LG_PFC_SZ)-1:LG_PFC_SZ];
   
   // wire [1:0]		  w_pf_score = r_pf_cache[w_pfc_rd_idx];
   // wire			  w_pf_tag_hit = r_pf_tag[w_pfc_rd_idx] == w_cache_page[27:LG_PFC_SZ];
			  
   // always_ff@(posedge clk)
   //   begin
   // 	if(reset)
   // 	  begin
   // 	     r_pf_score <= 'd0;
   // 	     r_pf_hit <= 1'b0;
   // 	  end
   // 	else if(r_state == ACTIVE)
   // 	  begin
   // 	     r_pf_score <= w_pf_score;
   // 	     r_pf_hit <= w_pf_tag_hit;
   // 	  end
   //   end // always_ff@ (posedge clk)
   
   // always_ff@(posedge clk)
   //   begin
   // 	if(w_update_pf_cache)
   // 	  begin
   // 	     r_pf_cache[w_pfc_wr_idx] <= (page_walk_rsp.fault) ? w_new_pf_score : 'd0;
   // 	     r_pf_tag[w_pfc_wr_idx] <= w_tlb_miss_page[27:LG_PFC_SZ];
   // 	  end
   //   end // always_ff@ (posedge clk)

   
   
   logic 		  r_restart_req, n_restart_req;
   logic 		  r_restart_ack, n_restart_ack;
   logic 		  r_req, n_req;
   logic		  w_valid_out0, w_valid_out1;
   
   logic 		  t_miss, t_hit;
   logic		  t_qual_miss, t_qual_hit;
   
   logic 		  t_push_insn, t_push_insn2;
   
   logic		  n_page_fault, r_page_fault;
   logic		  n_tlb_miss, r_tlb_miss;
   
   wire [`PA_WIDTH-1:0]	  w_tlb_pc;
   wire			  w_tlb_hit;
   wire			  w_itb_retry;
`ifdef VIVT_L1I
   wire			  w_ixl_hit, w_ixl_retry, w_ixl_iacv, w_ixl_asm;
   wire [3:0]		  w_ixl_kesu;
`endif
   logic		  t_reload_tlb;
   
   logic 		  t_clear_fq;
   logic 		  r_flush_req, n_flush_req;
   logic		  r_wb_no_inv, n_wb_no_inv;
   
   logic 		  r_flush_complete, n_flush_complete;
   logic 		  t_take_br, t_is_cflow;
   logic		  t_take_br0, t_take_br1, t_take_br2, t_take_br3;
   
   logic 		  t_update_spec_hist;
   
   logic [31:0] 	  t_insn_data, t_insn_data2;
   logic [`M_WIDTH-1:0]   t_jal_simm, t_br_simm;
   logic 		  t_is_call, t_is_ret;
   logic [`M_WIDTH-1:0]	  t_ret_pc;
   
   logic [4:0]		  t_spec_branch_marker;
   logic [3:0]		  t_branch_marker, t_any_branch;
   logic [2:0] 		  t_first_branch;
   logic [2:0]		  t_taken_branch_idx;

   logic [63:0]		  r_branch_pc;   
   logic 		  t_init_pht, t_init_rsb;
   logic [`LG_PHT_SZ-1:0] r_init_pht_idx, n_init_pht_idx;


   
   localparam PP = (`M_WIDTH-32);
   localparam SEXT = `M_WIDTH-16;
   insn_fetch_t t_insn, t_insn2;
   logic [`N_PD_BITS-1:0] t_pd0, t_pd1, t_pd2, t_pd3, t_pd, t_first_pd;
   logic       t_tcb0, t_tcb1, t_tcb2, t_tcb3;
   logic       t_br0,t_br1,t_br2,t_br3;
   
   
   logic [63:0] 	  r_cycle;
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;
     end

   assign flush_complete = r_flush_complete;
   
   assign insn_valid = !fq_empty;
   assign insn_valid_two = !(fq_next_empty || fq_empty);

   
   assign restart_ack = r_restart_ack;

   assign mem_req_valid = r_mem_req_valid;
   assign mem_req_addr = r_mem_req_addr[`PA_WIDTH-1:0];
   assign mem_req_opcode = 5'(MEM_LW);   /* fills are MEM_LW (4) in both op encodings */
   assign cache_hits = r_cache_hits;
   assign cache_accesses = r_cache_accesses;

   assign page_walk_req_valid = r_tlb_miss;
   assign page_walk_req_va = r_miss_pc;
   
   
   wire [`M_WIDTH-1:0] w_restart_pc = restart_pc;
   
   always_comb
     begin
	n_fq_tail_ptr = r_fq_tail_ptr;
	n_fq_head_ptr = r_fq_head_ptr;
	n_fq_next_head_ptr = r_fq_next_head_ptr;
	n_fq_next_tail_ptr = r_fq_next_tail_ptr;
	
	fq_empty = (r_fq_head_ptr == r_fq_tail_ptr);
	fq_next_empty = (r_fq_next_head_ptr == r_fq_tail_ptr);
	
	fq_full = (r_fq_head_ptr != r_fq_tail_ptr) &&
		  (r_fq_head_ptr[`LG_FQ_ENTRIES-1:0] == r_fq_tail_ptr[`LG_FQ_ENTRIES-1:0]);
	
	fq_full2 = (r_fq_head_ptr != r_fq_next_tail_ptr) &&
		   (r_fq_head_ptr[`LG_FQ_ENTRIES-1:0] == r_fq_next_tail_ptr[`LG_FQ_ENTRIES-1:0]) || fq_full;
	
	/* head and next_head are consecutive entries, so they sit in opposite banks */
	insn = r_fq_head_ptr[0] ? r_fq_b1[r_fq_head_ptr[`LG_FQ_ENTRIES-1:1]] :
	       r_fq_b0[r_fq_head_ptr[`LG_FQ_ENTRIES-1:1]];
	insn_two = r_fq_next_head_ptr[0] ? r_fq_b1[r_fq_next_head_ptr[`LG_FQ_ENTRIES-1:1]] :
		   r_fq_b0[r_fq_next_head_ptr[`LG_FQ_ENTRIES-1:1]];

	if(t_push_insn2)
	  begin
	     n_fq_tail_ptr = r_fq_tail_ptr + 'd2;
	     n_fq_next_tail_ptr = r_fq_next_tail_ptr + 'd2;
	  end
	else if(t_push_insn)
	  begin
	     n_fq_tail_ptr = r_fq_tail_ptr + 'd1;
	     n_fq_next_tail_ptr = r_fq_next_tail_ptr + 'd1;
	  end
	
	if(insn_ack && !insn_ack_two)
	  begin
	     n_fq_head_ptr = r_fq_head_ptr + 'd1;
	     n_fq_next_head_ptr = r_fq_next_head_ptr + 'd1;
	  end
	else if(insn_ack && insn_ack_two)
	  begin
	     n_fq_head_ptr = r_fq_head_ptr + 'd2;
	     n_fq_next_head_ptr = r_fq_next_head_ptr + 'd2;
	  end
     end // always_comb

   /* bank write port: the tail entry goes to bank tail[0]; a second push goes to
    * the other bank at next_tail's row */
   logic 		  t_fq_wr0, t_fq_wr1;
   logic [`LG_FQ_ENTRIES-2:0] t_fq_wr_row0, t_fq_wr_row1;
   insn_fetch_t t_fq_wr_data0, t_fq_wr_data1;
   always_comb
     begin
	t_fq_wr0 = 1'b0;
	t_fq_wr1 = 1'b0;
	t_fq_wr_row0 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
	t_fq_wr_row1 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
	t_fq_wr_data0 = t_insn;
	t_fq_wr_data1 = t_insn;
	if(t_push_insn | t_push_insn2)
	  begin
	     if(r_fq_tail_ptr[0])
	       begin
		  t_fq_wr1 = 1'b1;
		  t_fq_wr_row1 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data1 = t_insn;
		  t_fq_wr0 = t_push_insn2;
		  t_fq_wr_row0 = r_fq_next_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data0 = t_insn2;
	       end
	     else
	       begin
		  t_fq_wr0 = 1'b1;
		  t_fq_wr_row0 = r_fq_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data0 = t_insn;
		  t_fq_wr1 = t_push_insn2;
		  t_fq_wr_row1 = r_fq_next_tail_ptr[`LG_FQ_ENTRIES-1:1];
		  t_fq_wr_data1 = t_insn2;
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_fq_wr0)
	  begin
	     r_fq_b0[t_fq_wr_row0] <= t_fq_wr_data0;
	  end
	if(t_fq_wr1)
	  begin
	     r_fq_b1[t_fq_wr_row1] <= t_fq_wr_data1;
	  end
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	if(r_state == INIT_PHT)
	  begin
	     r_btb[r_init_pht_idx[`LG_BTB_SZ-1:0]] <= 64'd0;
	  end
	else if(branch_pc_is_indirect & branch_pc_valid)
	  begin
	     r_btb[r_bpu_btb_idx[bpu_idx]] <= target_pc;
	  end	
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	r_btb_pc <= reset ? 'd0 : r_btb[w_btb_n_idx];
     end


`ifdef VIVT_L1I
   /* ---------------- VIVT L1I: the 21264 Icache (HRM 2.1.5.1; ISS ev6_icache.hh) ----------------
    * Each way also holds {VA[47:IDX_STOP], ASN, ASM, PAL, KESU} (iv_tag).  A fetch hits when
    * the line is valid, its VA tag matches, it was filled in the same PALmode, and (PAL
    * lines and ASM lines aside) its ASN is PCTX's -- no translation.  A non-PAL hit whose
    * KESU bit for IER_CM is clear is an IACV.  The PA tag is no longer compared.
    *
    * A miss re-presents the pc through TLB_MISS_TURNAROUND, where ev6_ixlate (PALmode,
    * superpages, the ITB behind the micro-ITB, as before) translates the registered miss
    * pc; the slow pass after it (r_iv_slow) reports its retry / ITB miss / IACV as before,
    * or fills the line, tagged with the context that translated it.  As on the chip the
    * lines outlive their ITB entries: software keeps the Icache coherent with remaps and
    * code writes through IC_FLUSH / IC_FLUSH_ASM (core.sv flushes the whole L1I for both,
    * which only drops more lines than IC_FLUSH_ASM must). */
   localparam IV_VT_BITS = 48 - IDX_STOP;   /* VA[47:IDX_STOP]: the set index holds the rest */
   typedef struct packed {
      logic [IV_VT_BITS-1:0] vt;
      logic [7:0] 	     asn;
      logic 		     asm_;
      logic 		     pal;
      logic [3:0] 	     kesu;   /* {U,S,E,K} read enables */
   } iv_t;

   iv_t r_iv_out0, r_iv_out1, r_iv_fill, n_iv_fill;
   logic r_iv_slow;    /* this pass follows a turnaround: the ixlate outputs are its */

   ram1r1w #(.WIDTH($bits(iv_t)), .LG_DEPTH(`LG_L1I_NUM_SETS)) iv_tag0
     (
      .clk(clk),
      .rd_addr(t_cache_idx),
      .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
      .wr_data(r_iv_fill),
      .wr_en(mem_rsp_valid & (r_reload == 1'b0)),
      .rd_data(r_iv_out0)
      );

   ram1r1w #(.WIDTH($bits(iv_t)), .LG_DEPTH(`LG_L1I_NUM_SETS)) iv_tag1
     (
      .clk(clk),
      .rd_addr(t_cache_idx),
      .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
      .wr_data(r_iv_fill),
      .wr_en(mem_rsp_valid & (r_reload == 1'b1)),
      .rd_data(r_iv_out1)
      );

   /* the way a fetch hits (a miss fills only after both ways missed, so at most one) */
   function automatic logic iv_match(input logic v, input iv_t t, input logic [IV_VT_BITS-1:0] vt,
				     input ev6_itb_ctl_t c);
      return v && (t.vt == vt) && (t.pal == c.palmode) && (t.pal || t.asm_ || (t.asn == c.asn));
   endfunction
   wire [IV_VT_BITS-1:0] w_iv_vt = r_cache_pc[47:IDX_STOP];
   wire w_hit0_iv = iv_match(w_valid_out0, r_iv_out0, w_iv_vt, itb_ctl);
   wire w_hit1_iv = iv_match(w_valid_out1, r_iv_out1, w_iv_vt, itb_ctl);
   wire w_iv_hit = w_hit0_iv | w_hit1_iv;
   wire [3:0] w_iv_kesu = w_hit1_iv ? r_iv_out1.kesu : r_iv_out0.kesu;
   wire w_iv_pal = w_hit1_iv ? r_iv_out1.pal : r_iv_out0.pal;
   wire w_iv_iacv = !w_iv_pal && !w_iv_kesu[itb_ctl.cm];
   /* the slow pass's translation (a VIVT hit on it -- the line arrived meanwhile -- wins) */
   wire w_slowxl = r_iv_slow && !w_iv_hit;
   wire w_iv_goslow = r_req && !r_iv_slow && !w_iv_hit;
   assign w_itb_retry = w_slowxl && w_ixl_retry;
   assign w_tlb_hit = w_slowxl ? w_ixl_hit : 1'b1;
   assign w_itb_iacv = w_slowxl ? w_ixl_iacv : (w_iv_hit && w_iv_iacv);
   /* an IACV on the slow pass is pushed as a faulting fetch without filling the line */
   wire w_hit0 = w_hit0_iv || (w_slowxl && w_ixl_iacv);
   wire w_hit1 = w_hit1_iv;
   wire	w_hit = w_hit0 | w_hit1;
   wire [127:0]	w_array = w_hit1_iv ? w_array_out1 : w_array_out0;
   wire [(`N_PD_BITS*WORDS_PER_CL)-1:0] w_jump = w_hit1_iv ? w_jump_out1 : w_jump_out0;

   always_comb
     begin
	/* the slow pass that starts a fill tags the line with the context it was translated in */
	n_iv_fill = r_iv_fill;
	if((r_state == ACTIVE) && t_qual_miss)
	  begin
	     n_iv_fill.vt = w_iv_vt;
	     n_iv_fill.asn = itb_ctl.asn;
	     n_iv_fill.asm_ = w_ixl_asm;
	     n_iv_fill.pal = itb_ctl.palmode;
	     n_iv_fill.kesu = w_ixl_kesu;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_iv_fill <= n_iv_fill;
	/* through the turnaround and the pass after it */
	r_iv_slow <= reset ? 1'b0 : ((n_state == TLB_MISS_TURNAROUND) || (r_state == TLB_MISS_TURNAROUND));
     end // always_ff

`ifdef VERILATOR
   longint unsigned r_iv_fast, r_iv_slowp, r_iv_fills;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_iv_fast <= 0;
	     r_iv_slowp <= 0;
	     r_iv_fills <= 0;
	  end
	else
	  begin
	     if((r_state == ACTIVE) && t_qual_hit && w_iv_hit)
	       begin
		  r_iv_fast <= r_iv_fast + 1;
	       end
	     if((r_state == ACTIVE) && w_iv_goslow)
	       begin
		  r_iv_slowp <= r_iv_slowp + 1;
	       end
	     if(mem_rsp_valid)
	       begin
		  r_iv_fills <= r_iv_fills + 1;
	       end
	  end
     end // always_ff
   final
     begin
	$display("VIVT-I: hit %0d miss %0d fill %0d", r_iv_fast, r_iv_slowp, r_iv_fills);
     end
`endif // VERILATOR
`else // !VIVT_L1I
   wire w_hit0 = w_valid_out0 ? w_tag_out0 == w_tlb_pc[`PA_WIDTH-1:TAG_LSB] : 1'b0;
   wire	w_hit1 = w_valid_out1 ? w_tag_out1 == w_tlb_pc[`PA_WIDTH-1:TAG_LSB] : 1'b0;   
   wire	w_hit = w_hit0 | w_hit1;
   wire [127:0]	w_array = w_hit0 ? w_array_out0 : w_array_out1;
   wire [(`N_PD_BITS*WORDS_PER_CL)-1:0] w_jump = w_hit0 ? w_jump_out0 : w_jump_out1;
`endif // VIVT_L1I

   
   logic			r_reload, n_reload;
   logic [63:0]			t_br_disp, t_j_disp;
   logic [15:0]			n_wait_cycles,r_wait_cycles;
   
   always_ff@(posedge clk)
     begin
	r_wait_cycles <= reset ? 'd0 : n_wait_cycles;
     end
   always_comb
     begin
	n_wait_cycles = r_wait_cycles;
	n_page_fault = r_page_fault;
	n_pc = r_pc;
	n_miss_pc = r_miss_pc;
	n_cache_pc = 'd0;
	n_state = r_state;
	n_reload = r_reload;
	n_tlb_zero_cycles = r_tlb_zero_cycles;
	
	n_restart_ack = 1'b0;
	n_flush_req = r_flush_req | flush_req;
	n_wb_no_inv = r_wb_no_inv | wb_no_inv;
	
	n_flush_complete = 1'b0;
	t_cache_idx = 'd0;
	t_cache_tag = 'd0;
	n_req = 1'b0;
	n_mem_req_valid = 1'b0;
	n_mem_req_addr = r_mem_req_addr;
	n_resteer_bubble = 1'b0;
	t_next_spec_rs_tos = r_spec_rs_tos+'d1;
	n_restart_req = restart_valid | r_restart_req;
		
	t_miss = r_req & !w_hit;
	t_hit = r_req & w_hit;
	t_qual_miss = 1'b0;
	t_qual_hit = 1'b0;
	

	t_insn_idx = r_cache_pc[WORD_STOP-1:WORD_START];
	
	t_pd = select_pd(w_jump, t_insn_idx);
	t_pd0 = select_pd(w_jump, 'd0);
	t_pd1 = select_pd(w_jump, 'd1);
	t_pd2 = select_pd(w_jump, 'd2);
	t_pd3 = select_pd(w_jump, 'd3);	
	
	t_br0 = (t_pd0 != 'd0);
	t_br1 = (t_pd1 != 'd0);
	t_br2 = (t_pd2 != 'd0);
	t_br3 = (t_pd3 != 'd0);	
	
	
	t_insn_data  = select_cl32(w_array, t_insn_idx);
	t_insn_data2 = select_cl32(w_array, t_insn_idx + 2'd1);

	r_pht_out = t_insn_idx == 2'd0 ? w_pht_pred_vec[1:0] :
		    t_insn_idx == 2'd1 ? w_pht_pred_vec[3:2] :
		    t_insn_idx == 2'd2 ? w_pht_pred_vec[5:4] :
		    w_pht_pred_vec[7:6];
	
	t_tcb0 = (((t_pd0 == 'd1) & (w_pht_pred_vec[1]==1'b0)) | (t_pd0 == 'd0))==1'b0;
	t_tcb1 = (((t_pd1 == 'd1) & (w_pht_pred_vec[3]==1'b0)) | (t_pd1 == 'd0))==1'b0;
	t_tcb2 = (((t_pd2 == 'd1) & (w_pht_pred_vec[5]==1'b0)) | (t_pd2 == 'd0))==1'b0;
	t_tcb3 = (((t_pd3 == 'd1) & (w_pht_pred_vec[7]==1'b0)) | (t_pd3 == 'd0))==1'b0;	
	
	t_spec_branch_marker = ({1'b1,
				 t_tcb3,
				 t_tcb2,
				 t_tcb1,
				 t_tcb0
				 } >> t_insn_idx);
	

	t_branch_marker = ({t_tcb3,
			    t_tcb2,
			    t_tcb1,
			    t_tcb0
			    } >> t_insn_idx);

	t_any_branch = ({t_br3,
                         t_br2,
                         t_br1,
                         t_br0
                         } >> t_insn_idx);
	
	t_taken_branch_idx = 'd7;
	casez(t_branch_marker)
	  4'b???1:
	    t_taken_branch_idx = 'd0;
	  4'b??10:
	    t_taken_branch_idx = 'd1;
	  4'b?100:
	    t_taken_branch_idx = 'd2;
	  4'b1000:
	    t_taken_branch_idx = 'd3;
	  default:
	    t_taken_branch_idx = 'd7;
	endcase	
	
	t_first_branch = 'd0;
	casez(t_spec_branch_marker)
	  5'b????1:
	    t_first_branch = 'd0;
	  5'b???10:
	    t_first_branch = 'd1;
	  5'b??100:
	    t_first_branch = 'd2;
	  5'b?1000:
	    t_first_branch = 'd3;
	  5'b10000:
	    t_first_branch = 'd4;
	  default:
	    t_first_branch = 'd7;
	endcase

	t_branch_idx = t_taken_branch_idx[1:0] + t_insn_idx;
	t_pht_out = t_branch_idx=='d0 ? w_pht_pred_vec[1:0] :
		    t_branch_idx=='d1 ? w_pht_pred_vec[3:2] :
		    t_branch_idx=='d2 ? w_pht_pred_vec[5:4] :
		    w_pht_pred_vec[7:6];
	
	t_first_pd = select_pd(w_jump, t_branch_idx);
	
		
	t_jal_simm = {{(`M_WIDTH-23){t_insn_data[20]}}, t_insn_data[20:0], 2'd0} + 'd4;

	t_br_simm = {{(`M_WIDTH-23){t_insn_data[20]}}, t_insn_data[20:0], 2'd0} + 'd4;

	t_br_disp = select_br_simm(w_array, t_branch_idx);
	t_j_disp = select_jal_simm(w_array, t_branch_idx);
	
	
	t_clear_fq = 1'b0;
	t_push_insn = 1'b0;
	t_push_insn2 = 1'b0;
	
	t_take_br = 1'b0;
	t_take_br0 = 1'b0;
	t_take_br1 = 1'b0;
	t_take_br2 = 1'b0;
	t_take_br3 = 1'b0;	
	t_is_cflow = 1'b0;
	t_update_spec_hist = 1'b0;
	t_is_call = 1'b0;
	t_ret_pc = w_cache_pc4;
	t_is_ret = 1'b0;
	t_init_pht = 1'b0;
	t_init_rsb = 1'b0;
	n_init_pht_idx = r_init_pht_idx;
	t_reload_tlb = 1'b0;
	n_tlb_miss = 1'b0;
	
	case(r_state)
	  INITIALIZE:
	    begin
	       n_state = INIT_PHT;
	    end
	  INIT_PHT:
	    begin
	       t_init_pht = 1'b1;
	       t_init_rsb = 1'b1;	       
	       n_init_pht_idx = r_init_pht_idx + 'd1;
	       if(r_init_pht_idx == (PHT_ENTRIES-1))
		 begin
		    n_state = FLUSH_CACHE;	       		    
		    t_cache_idx = 0;
		 end
	    end
	  IDLE:
	    begin
	       if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_pc = w_restart_pc;
		    //$display("restart ack, pc %x at cycle %d", n_pc, r_cycle);
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		 end
	    end	  
	  ACTIVE:
	    begin
	       t_cache_idx = r_pc[IDX_STOP-1:IDX_START];
	       t_cache_tag = r_pc[(`PA_WIDTH-1):TAG_LSB];
	       /* accessed with this address */
	       n_cache_pc = r_pc;
	       n_req = 1'b1;
	       n_pc = r_pc + 'd4;
	       if(r_resteer_bubble)
		 begin
		    //do nothing?
		 end
	       else if(n_flush_req)
		 begin
		    n_flush_req = 1'b0;
		    t_clear_fq = 1'b1;
		    if(n_wb_no_inv)
		      begin
			 n_flush_complete = 1'b1;
			 n_state = IDLE;
		      end
		    else
		      begin
			 n_state = FLUSH_CACHE;
		      end
		    t_cache_idx = 0;
		 end
	       else if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_pc = w_restart_pc;
		    //$display("restart ack, pc %x at cycle %d", n_pc, r_cycle);		    
		    n_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		    n_page_fault = 1'b0;
		 end // if (n_restart_req)
	       else if(r_page_fault)
		 begin
		    if(!fq_full)
		      begin
			 //$display("taking page fault for pc %x at cycle %d", 
			 //r_cache_pc, r_cycle);
			 n_page_fault = 1'b0;
			 t_push_insn = 1'b1;
		      end
		    else
		      begin
			 /* hold the faulting pc until the fault uop can be pushed;
			  * otherwise the default r_pc + 4 advance walks r_cache_pc
			  * forward and the fault is reported at a later pc */
			 n_pc = r_pc;
			 n_cache_pc = r_cache_pc;
		      end
		 end
`ifdef VIVT_L1I
	       else if(w_iv_goslow)
		 begin
		    /* Icache miss : re-present the pc through the turnaround,
		     * where the ITB translates it (r_iv_slow) */
		    n_pc = r_pc;
		    n_req = 1'b0;
		    n_miss_pc = r_cache_pc;
		    n_state = TLB_MISS_TURNAROUND;
		 end
`endif
	       else if(w_itb_retry & r_req)
		 begin
		    /* micro-ITB miss : the 48-way installs the entry this
		     * cycle; re-present the pc through the turnaround */
		    n_pc = r_pc;
		    n_req = 1'b0;
		    n_miss_pc = r_cache_pc;
		    n_state = TLB_MISS_TURNAROUND;
		 end
	       else if(!w_tlb_hit & r_req)
		 begin
		    /* ITB miss : no page walk on the 21264.  re-present the pc
		     * through the turnaround with the fault flag set; the
		     * r_page_fault branch then pushes the FETCH_PF uop */
		    n_pc = r_pc;
		    n_miss_pc = r_cache_pc;
		    n_page_fault = 1'b1;
		    n_state = TLB_MISS_TURNAROUND;
		 end
	       else if(t_miss)
		 begin
		    t_qual_miss = 1'b1;
		    n_state = INJECT_RELOAD;
		    n_mem_req_addr = {{(64-`PA_WIDTH){1'b0}}, w_tlb_pc[`PA_WIDTH-1:`LG_L1D_CL_LEN], {`LG_L1D_CL_LEN{1'b0}}};
		    n_mem_req_valid = 1'b1;
		    n_miss_pc = r_cache_pc;
		    n_pc = r_pc;
		    n_reload = r_cycle[0];//!w_last_out;
		    //$display("cycle %d :missed for pc %x, set idx %d, replace way %d, w_tag_out0 = %x w_tag_out1 = %x",
		    //r_cycle,
		    //n_mem_req_addr,
		    //r_cache_pc[11:4],
		    //n_reload,
		    //	     {w_tag_out0, r_cache_pc[11:4], 4'd0},
		    //{w_tag_out1, r_cache_pc[11:4], 4'd0}
		    //);
		 end
	       else if(t_hit && !fq_full)
		 begin
		    t_qual_hit = 1'b1;
		    /* [slot 0, taken branch] : slot 0 must not be a branch, so the pair
		     * shifts exactly one history bit (one bit per branch, as at retire) */
		    if((t_taken_branch_idx == 'd1) & !fq_full2 & !t_any_branch[0] &
		       (t_first_pd == 'd1 | t_first_pd == 'd3))
		      begin
			 t_update_spec_hist = 1'b1;
			 t_push_insn2 = 1'b1;
			 t_is_cflow = 1'b1;
			 t_take_br = 1;
			 n_pc = w_cache_pc4 + ((t_first_pd=='d3) ? t_j_disp : t_br_disp);
			 //$display("branch = %x, n_pc = %x", w_cache_pc4, n_pc);			 
		      end // if ((t_taken_branch_idx == 'd1) & !fq_full2)
		    else
		      begin
			 t_update_spec_hist = (t_pd != 'd0);
			 
			 if(t_pd == 'd5 || t_pd == 'd3) /* jal and j */
			   begin
			      t_is_cflow = 1'b1;
			      t_take_br = 1;
			      t_is_call = (t_pd == 'd5);
			      n_pc = r_cache_pc + t_jal_simm;
			      t_push_insn = 1'b1;
			   end
			 else if(t_pd == 'd1 && r_pht_out[1])
			   begin
			      t_is_cflow = 1'b1;
			      t_take_br = 1;			 
			      n_pc = (r_cache_pc + t_br_simm);
			      t_push_insn = 1'b1;
			   end
			 else if(t_pd == 'd2) /* return */
			   begin
			      t_is_cflow = 1'b1;
			      t_is_ret = 1'b1;
			      t_take_br = 1'b1;
			      n_pc = r_spec_return_stack[t_next_spec_rs_tos];
			      t_push_insn = 1'b1;
			   end
			 else if(t_pd == 'd4 || t_pd == 'd6)
			   begin
			      t_is_cflow = 1'b1;			 
			      t_take_br = 1'b1;
			      t_is_call = (t_pd == 'd6);
`ifdef ENABLE_ITTAGE
			      n_pc = t_itt_hit ? r_itt_out[`M_WIDTH-1:0] : r_btb_pc;
`else
			      n_pc = r_btb_pc;
`endif
			      t_push_insn = 1'b1;			      
			   end
			 else if(t_pd == 'd7)
			   begin
			      //$stop();
			      t_is_cflow = 1'b1;			 
			      t_take_br = 1'b1;
			      t_is_call = 1'b1;
			      t_is_ret = 1'b1;
			      n_pc = r_spec_return_stack[t_next_spec_rs_tos];
			      t_push_insn = 1'b1;
			   end
			 //$display("branch = %x, n_pc = %x", r_cache_pc, n_pc);			 
		      end // else: !if((t_taken_branch_idx == 'd1) & !fq_full2)

		    n_resteer_bubble = t_is_cflow;
		    
		    //initial push multiple logic
		    if(t_is_cflow==1'b0)
		      begin
			 /* two sequential insns, no predicted-taken cflow among them and
			  * at most one (not-taken) branch, which shifts in its 0 */
			 if(t_first_branch >= 'd2 && !fq_full2 && !(t_any_branch[0] & t_any_branch[1]))
			   begin
			      t_push_insn2 = 1'b1;
			      n_cache_pc = w_cache_pc8;
			      t_cache_tag = n_cache_pc[(`PA_WIDTH-1):TAG_LSB];
			      n_pc = w_cache_pc12;
			      t_update_spec_hist = t_any_branch[0] | t_any_branch[1];
			      if(t_insn_idx == 2)
				begin
				   t_cache_idx = r_cache_idx + 'd1;
				end
			   end
			 else
			   begin
			      t_push_insn = 1'b1;
			   end // else: !if(t_first_branch == 'd2 && !fq_full2)
		      end
		 end // if (t_hit && !fq_full)
	       else if(t_hit && fq_full)
		 begin
		    t_qual_hit = 1'b1;
		    //$display("full insn queue at cycle %d", r_cycle);
		    n_pc = r_pc;
		    n_miss_pc = r_cache_pc;
		    n_state = WAIT_FOR_NOT_FULL;
		 end
	    end
	  INJECT_RELOAD:
	    begin
	       n_wait_cycles = r_wait_cycles + 'd1;
	       if(&r_wait_cycles)
		 begin
		    $display("icache fetch request for %x timed out at cycle %d, r_miss_pc %x, phys addr %x, cycles %d", 
			     r_pc, r_cycle, r_miss_pc, r_mem_req_addr, r_wait_cycles);
		    $stop();
		 end
	       if(mem_rsp_valid)
		 begin
		    //$display("icache fetch request for %x returns with data %x at cycle %d, r_miss_pc %x", r_pc, mem_rsp_load_data, r_cycle, r_miss_pc);
		    n_state = RELOAD_TURNAROUND;
		    n_wait_cycles = 'd0;
		 end
	    end
	  RELOAD_TURNAROUND:
	    begin
	       t_cache_idx = r_miss_pc[IDX_STOP-1:IDX_START];
	       t_cache_tag = r_miss_pc[(`PA_WIDTH-1):TAG_LSB];
	       if(n_flush_req)
		 begin
		    n_flush_req = 1'b0;
		    t_clear_fq = 1'b1;
		    if(n_wb_no_inv)
		      begin
			 n_flush_complete = 1'b1;
			 n_state = IDLE;
		      end
		    else
		      begin
			 n_state = FLUSH_CACHE;
		      end
		    t_cache_idx = 0;
		 end
	       else if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_pc = w_restart_pc;
		    //$display("restart ack, pc %x at cycle %d", n_pc, r_cycle);		    
		    n_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		    n_page_fault = 1'b0;
		 end // if (n_restart_req)
	       else if(!fq_full)
		 begin
		    /* accessed with this address */
		    n_cache_pc = r_miss_pc;
		    n_req = 1'b1;
		    n_state = ACTIVE;
		 end
	    end
	  FLUSH_CACHE:
	    begin
	       if(r_cache_idx == (L1I_NUM_SETS-1))
		 begin
		    //$display("REQ FLUSHING COMPLETE at %d", r_cycle);
		    n_flush_complete = 1'b1;
		    n_state = IDLE;
		 end
	       t_cache_idx = r_cache_idx + 'd1;
	    end
	  WAIT_FOR_NOT_FULL:
	    begin
	       t_cache_idx = r_miss_pc[IDX_STOP-1:IDX_START];
	       t_cache_tag = r_miss_pc[(`PA_WIDTH-1):TAG_LSB];
	       n_cache_pc = r_miss_pc;
	       if(n_flush_req)
		 begin
		    n_flush_req = 1'b0;
		    //n_flush_complete = 1'b1;
		    t_clear_fq = 1'b1;
		    if(n_wb_no_inv)
		      begin
			 n_flush_complete = 1'b1;
			 n_state = IDLE;
		      end
		    else
		      begin
			 n_state = FLUSH_CACHE;
		      end
		    t_cache_idx = 0;		    
		 end	       
	       else if(!fq_full)
		 begin
		    n_req = 1'b1;
		    n_state = ACTIVE;
		 end
	       else if(n_restart_req)
		 begin
		    n_restart_ack = 1'b1;
		    n_restart_req = 1'b0;
		    n_pc = w_restart_pc;
		    //$display("restart ack, pc %x at cycle %d", n_pc, r_cycle);
		    n_req = 1'b0;
		    n_state = ACTIVE;
		    t_clear_fq = 1'b1;
		    n_page_fault = 1'b0;
		 end // if (n_restart_req)
	    end // case: WAIT_FOR_NOT_FULL
	  TLB_MISS:
	    begin
	       if(page_walk_rsp_valid)
	         begin
		    /* $display("got page fault for address %x",r_miss_pc); */
	             n_page_fault = page_walk_rsp.fault;
	             t_reload_tlb = page_walk_rsp.fault==1'b0;
		     n_state = TLB_MISS_TURNAROUND;
	          end
	    end // case: TLB_MISS
	  TLB_MISS_TURNAROUND:
	    begin
	       n_cache_pc = r_miss_pc;
	       t_cache_idx = r_miss_pc[IDX_STOP-1:IDX_START];
	       t_cache_tag = r_miss_pc[(`PA_WIDTH-1):TAG_LSB];
	       n_state = ACTIVE;
	       n_req = 1'b1;
	    end
	  ZERO_PAGE_TLB_MISS:
	    begin
	       n_tlb_zero_cycles = r_tlb_zero_cycles + 'd1;
	       if(n_restart_req)
                 begin
		    //$display("restart after %d cycles", r_tlb_zero_cycles); 
                    n_restart_ack = 1'b1;
                    n_restart_req = 1'b0;
                    n_pc = w_restart_pc;
                    n_req = 1'b0;
                    n_state = ACTIVE;
                    t_clear_fq = 1'b1;
                    n_page_fault = 1'b0;
                 end
	       else if(&r_tlb_zero_cycles)
		 begin
		    $display("actually perform zero page tlb walk for %x", r_miss_pc);
		    n_state = TLB_MISS;
		    n_tlb_miss = 1'b1;		    
		 end 
	    end
	  default:
	    begin
	    end
	endcase // case (r_state)
     end // always_comb
   
   always_comb
     begin
	n_cache_accesses = r_cache_accesses;
	n_cache_hits = r_cache_hits;	
	if(t_qual_hit)
	  begin
	     n_cache_hits = r_cache_hits + 'd1;
	  end
	if(t_qual_hit | t_qual_miss)
	  begin
	     n_cache_accesses = r_cache_accesses + 'd1;
	  end
     end // always_comb


   wire		w_bad_page_permissions = w_itb_iacv;   /* IACV (ev6_ixlate) */
   
   always_comb
     begin
	t_insn.insn_bytes = t_insn_data;
	t_insn.page_fault = r_page_fault;
	t_insn.bad_page_permissions = w_bad_page_permissions;
	t_insn.pc = r_cache_pc;
	t_insn.pred_target = n_pc;
	t_insn.pred = t_taken_branch_idx=='d0;
	t_insn.bpu_idx = r_bpu_idx;
`ifdef	ENABLE_CYCLE_ACCOUNTING
	t_insn.fetch_cycle = r_cycle;
`endif
	t_insn2.insn_bytes = t_insn_data2;
	t_insn2.page_fault = 1'b0;
	t_insn2.bad_page_permissions = 1'b0;
	t_insn2.pc = w_cache_pc4;
	t_insn2.pred_target = n_pc;
	t_insn2.pred = t_taken_branch_idx=='d1;
	t_insn2.bpu_idx = r_bpu_idx;
`ifdef	ENABLE_CYCLE_ACCOUNTING
	t_insn2.fetch_cycle = r_cycle;
`endif
     end // always_comb
   
   logic t_wr_valid_ram_en0, t_wr_valid_ram_en1;
   logic t_valid_ram_value0, t_valid_ram_value1;

   logic t_last_ram_value, t_last_ram_en;
   
   logic [`LG_L1I_NUM_SETS-1:0] t_valid_ram_idx;


   

   always_comb
     begin
	t_last_ram_en = r_req || (r_state == FLUSH_CACHE);
	t_last_ram_value = w_hit1;
     end
   
   always_comb
     begin
	t_bpu_alloc = t_push_insn | t_push_insn2;
     end

`ifdef VERILATOR
   /* sim-only: the history a fetch group predicted with must equal the
    * architectural history when its branch retires */
   logic [15:0] r_bpu_hist[N_BPU_TBL-1:0];
   longint	r_hist_chk, r_hist_bad;
   always_ff@(posedge clk)
     begin
	if(t_bpu_alloc)
	  begin
	     r_bpu_hist[r_bpu_idx] <= r_last_spec_gbl_hist[15:0];
	  end
	if(reset)
	  begin
	     r_hist_chk <= 0;
	     r_hist_bad <= 0;
	  end
	else if(branch_pc_valid)
	  begin
	     r_hist_chk <= r_hist_chk + 1;
	     r_hist_bad <= r_hist_bad + ((r_bpu_hist[bpu_idx] != r_arch_gbl_hist[15:0]) ? 1 : 0);
	  end
     end // always_ff@ (posedge clk)
   final
     begin
	$display("HISTCHK branches %0d hist_wrong %0d", r_hist_chk, r_hist_bad);
     end
`endif

   always_ff@(posedge clk)
     begin
	if(t_bpu_alloc)
	  begin
	     r_bpu_tbl[r_bpu_idx] <= r_pht_idx;
	     r_bpu_btb_idx[r_bpu_idx] <= r_btb_idx;
`ifdef ENABLE_ITTAGE
	     r_bpu_itt_idx[r_bpu_idx] <= r_itt_idx;
	     r_bpu_itt_tag[r_bpu_idx] <= r_itt_tag;
	     r_bpu_itt_hit[r_bpu_idx] <= t_itt_hit;
	     r_bpu_itt_ent[r_bpu_idx] <= r_itt_out;
`endif
`ifdef ENABLE_TAGE
	     r_bpu_t1_idx[r_bpu_idx] <= r_t1_idx;
	     r_bpu_t1_tag[r_bpu_idx] <= r_t1_tag;
	     r_bpu_t1_hit[r_bpu_idx] <= w_t1_hit;
	     r_bpu_t1_ent[r_bpu_idx] <= r_t1_out;
	     r_bpu_t2_idx[r_bpu_idx] <= r_t2_idx;
	     r_bpu_t2_tag[r_bpu_idx] <= r_t2_tag;
	     r_bpu_t2_hit[r_bpu_idx] <= w_t2_hit;
	     r_bpu_t2_ent[r_bpu_idx] <= r_t2_out;
`endif
	  end
     end

   always_ff@(posedge clk)
     begin
	r_bpu_idx <= reset ? 'd0 : (t_bpu_alloc ? r_bpu_idx + 'd1 : r_bpu_idx);
	r_btb_idx <= w_btb_n_idx;
     end

`ifdef ENABLE_TAGE
   always_ff@(posedge clk)
     begin
	r_t1_idx <= t_t1_n_idx;
	r_t1_tag <= t_t1_n_tag;
	r_t2_idx <= t_t2_n_idx;
	r_t2_tag <= t_t2_n_tag;
	r_t1u_idx <= r_bpu_t1_idx[bpu_idx];
	r_t1u_tag <= r_bpu_t1_tag[bpu_idx];
	r_t1u_hit <= r_bpu_t1_hit[bpu_idx];
	r_t1u_ent <= r_bpu_t1_ent[bpu_idx];
	r_t2u_idx <= r_bpu_t2_idx[bpu_idx];
	r_t2u_tag <= r_bpu_t2_tag[bpu_idx];
	r_t2u_hit <= r_bpu_t2_hit[bpu_idx];
	r_t2u_ent <= r_bpu_t2_ent[bpu_idx];
     end

   ram1r1w #(.WIDTH(T1_W), .LG_DEPTH(`LG_TAGE_SZ)) t1
     (
      .clk(clk),
      .rd_addr(t_t1_n_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx[`LG_TAGE_SZ-1:0] : r_t1u_idx),
      .wr_data(t_t1_wr_data),
      .wr_en(t_t1_wr),
      .rd_data(r_t1_out)
      );

   ram1r1w #(.WIDTH(T1_W), .LG_DEPTH(`LG_TAGE_SZ)) t2
     (
      .clk(clk),
      .rd_addr(t_t2_n_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx[`LG_TAGE_SZ-1:0] : r_t2u_idx),
      .wr_data(t_t2_wr_data),
      .wr_en(t_t2_wr),
      .rd_data(r_t2_out)
      );
`endif

   assign w_btb_n_idx = r_spec_gbl_hist[`LG_BTB_SZ-1:0] ^ n_cache_pc[`LG_BTB_SZ+3:4];

`ifdef ENABLE_ITTAGE
   /* mini-ITTAGE lookup + retire update */
   always_comb
     begin
	t_itt_n_idx = n_cache_pc[`LG_ITT_SZ+1:2] ^ r_spec_gbl_hist[7:0] ^ r_spec_gbl_hist[15:8];
	t_itt_n_tag = n_cache_pc[`LG_ITT_SZ+`ITT_TAG_W+1:`LG_ITT_SZ+2] ^ r_spec_gbl_hist[15:7] ^ {r_spec_gbl_hist[6:0], 2'd0};
	t_itt_hit = r_itt_out[ITT_W-1] && (r_itt_out[ITT_W-2:`M_WIDTH+2] == r_itt_tag);
	t_ittu_idx = r_bpu_itt_idx[bpu_idx];
	t_ittu_tag = r_bpu_itt_tag[bpu_idx];
	t_ittu_hit = r_bpu_itt_hit[bpu_idx];
	t_ittu_ent = r_bpu_itt_ent[bpu_idx];
	t_ittu_conf = t_ittu_ent[`M_WIDTH+1:`M_WIDTH];
	t_itt_wr = 1'b0;
	t_itt_wr_data = {1'b1, t_ittu_tag, t_ittu_conf, target_pc};
	if(t_init_pht)
	  begin
	     t_itt_wr = 1'b1;
	     t_itt_wr_data = 'd0;
	  end
	else if(branch_pc_valid && branch_pc_is_indirect)
	  begin
	     if(t_ittu_hit)
	       begin
		  /* the ITT provided: confirm, or weaken and finally replace the target */
		  t_itt_wr = 1'b1;
		  if(!branch_fault)
		    begin
		       t_itt_wr_data = {1'b1, t_ittu_tag, (t_ittu_conf == 2'd3) ? 2'd3 : t_ittu_conf + 2'd1, target_pc};
		    end
		  else if(t_ittu_conf != 2'd0)
		    begin
		       t_itt_wr_data = {t_ittu_ent[ITT_W-1:`M_WIDTH+2], t_ittu_conf - 2'd1, t_ittu_ent[`M_WIDTH-1:0]};
		    end
		  else
		    begin
		       t_itt_wr_data = {1'b1, t_ittu_tag, 2'd0, target_pc};
		    end
	       end
	     else if(branch_fault)
	       begin
		  /* the BTB provided and missed: allocate here if free, else age it */
		  t_itt_wr = 1'b1;
		  t_itt_wr_data = (!t_ittu_ent[ITT_W-1] || (t_ittu_conf == 2'd0)) ?
				  {1'b1, t_ittu_tag, 2'd0, target_pc} :
				  {t_ittu_ent[ITT_W-1:`M_WIDTH+2], t_ittu_conf - 2'd1, t_ittu_ent[`M_WIDTH-1:0]};
	       end
	  end
     end // always_comb

   ram1r1w #(.WIDTH(ITT_W), .LG_DEPTH(`LG_ITT_SZ)) itt
     (
      .clk(clk),
      .rd_addr(t_itt_n_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx[`LG_ITT_SZ-1:0] : t_ittu_idx),
      .wr_data(t_itt_wr_data),
      .wr_en(t_itt_wr),
      .rd_data(r_itt_out)
      );

   always_ff@(posedge clk)
     begin
	r_itt_idx <= t_itt_n_idx;
	r_itt_tag <= t_itt_n_tag;
     end
`endif

`ifdef ENABLE_TAGE
   /* the prediction reads only flops.  wires, not the always_comb below: an
    * event-driven sim (XSIM) ping-pongs a shared always_comb with the fetch block.
    * the longest matching history (t2) wins its slot, then t1, then the PHT */
   assign w_t1_hit = r_t1_out[16] && (r_t1_out[15:7] == r_t1_tag);
   assign w_t2_hit = r_t2_out[16] && (r_t2_out[15:7] == r_t2_tag);
   assign w_pht_pred_vec[0] = r_pht_out_vec[0];
   assign w_pht_pred_vec[1] = (w_t2_hit && (r_t2_out[6:5] == 2'd0)) ? r_t2_out[4] :
			      (w_t1_hit && (r_t1_out[6:5] == 2'd0)) ? r_t1_out[4] :
			      r_pht_out_vec[1];
   assign w_pht_pred_vec[2] = r_pht_out_vec[2];
   assign w_pht_pred_vec[3] = (w_t2_hit && (r_t2_out[6:5] == 2'd1)) ? r_t2_out[4] :
			      (w_t1_hit && (r_t1_out[6:5] == 2'd1)) ? r_t1_out[4] :
			      r_pht_out_vec[3];
   assign w_pht_pred_vec[4] = r_pht_out_vec[4];
   assign w_pht_pred_vec[5] = (w_t2_hit && (r_t2_out[6:5] == 2'd2)) ? r_t2_out[4] :
			      (w_t1_hit && (r_t1_out[6:5] == 2'd2)) ? r_t1_out[4] :
			      r_pht_out_vec[5];
   assign w_pht_pred_vec[6] = r_pht_out_vec[6];
   assign w_pht_pred_vec[7] = (w_t2_hit && (r_t2_out[6:5] == 2'd3)) ? r_t2_out[4] :
			      (w_t1_hit && (r_t1_out[6:5] == 2'd3)) ? r_t1_out[4] :
			      r_pht_out_vec[7];
   always_comb
     begin
	/* index/tag from the same pc + history the PHT read uses, so the registered
	 * reads line up with r_cache_pc (folds: 10b index, 9b tag) */
	t_t1_n_idx = n_cache_pc[`LG_TAGE_SZ+3:4] ^ r_spec_gbl_hist[9:0] ^ {4'd0, r_spec_gbl_hist[15:10]};
	t_t1_n_tag = n_cache_pc[`LG_TAGE_SZ+`TAGE_TAG_W+3:`LG_TAGE_SZ+4] ^ r_spec_gbl_hist[15:7] ^
		     {r_spec_gbl_hist[6:0], 2'd0};
	/* T2 folds all 48 history bits */
	t_t2_n_idx = n_cache_pc[`LG_TAGE_SZ+3:4] ^ r_spec_gbl_hist[9:0] ^ r_spec_gbl_hist[19:10] ^
		     r_spec_gbl_hist[29:20] ^ r_spec_gbl_hist[39:30] ^ {2'd0, r_spec_gbl_hist[47:40]};
	t_t2_n_tag = n_cache_pc[`LG_TAGE_SZ+`TAGE_TAG_W+3:`LG_TAGE_SZ+4] ^ r_spec_gbl_hist[47:39] ^
		     r_spec_gbl_hist[38:30] ^ r_spec_gbl_hist[29:21] ^ r_spec_gbl_hist[20:12] ^
		     r_spec_gbl_hist[11:3] ^ {r_spec_gbl_hist[2:0], 6'd0};
     end // always_comb
`else
   assign w_pht_pred_vec = r_pht_out_vec;
`endif

   //compute_pht_idx cpi0 (.pc(n_cache_pc), .hist(r_spec_gbl_hist), .idx(n_pht_idx));
   compute_pht_idx cpi0 (.pc({n_cache_pc[63:4], 4'd0}), .hist(r_spec_gbl_hist), .idx(n_pht_idx));

   
   always_comb
     begin
	t_wr_valid_ram_en0 = (mem_rsp_valid && (r_reload == 1'b0)) || (r_state == FLUSH_CACHE);
	t_wr_valid_ram_en1 = (mem_rsp_valid && (r_reload == 1'b1)) || (r_state == FLUSH_CACHE);
	
	t_valid_ram_value0 = (r_state != FLUSH_CACHE);
	t_valid_ram_value1 = (r_state != FLUSH_CACHE);
	
	t_valid_ram_idx = mem_rsp_valid ? r_miss_pc[IDX_STOP-1:IDX_START] : r_cache_idx;
     end

   always_comb
     begin
	t_pht_val = 'd0;
`ifdef ENABLE_TAGE
	t_pht_old = (r_branch_pc[3:2] == 2'd0) ? r_pht_update_out[1:0] :
		    (r_branch_pc[3:2] == 2'd1) ? r_pht_update_out[3:2] :
		    (r_branch_pc[3:2] == 2'd2) ? r_pht_update_out[5:4] :
		    r_pht_update_out[7:6];
`endif
	case(r_branch_pc[3:2])
	  2'd0:
	    t_pht_val = r_pht_update_out[1:0];
	  2'd1:
	    t_pht_val = r_pht_update_out[3:2];
	  2'd2:
	    t_pht_val = r_pht_update_out[5:4];
	  2'd3:
	    t_pht_val = r_pht_update_out[7:6];
	endcase // case (r_branch_pc[4:3])
	
	t_do_pht_wr = r_pht_update;

	case(t_pht_val)
	  2'd0:
	    begin
	       if(r_take_br)
		 begin
		    t_pht_val =  2'd1;
		 end
	       else
		 begin
		    t_do_pht_wr = 1'b0;
		 end
	    end
	  2'd1:
	    begin
	       t_pht_val = r_take_br ? 2'd2 : 2'd0;
	    end
	  2'd2:
	    begin
	       t_pht_val = r_take_br ? 2'd3 : 2'd1;
	    end
	  2'd3:
	    begin
	       if(!r_take_br)
		 begin
		    t_pht_val = 2'd2;
		 end
	       else
		 begin
		    t_do_pht_wr = 1'b0;
		 end
	    end
	endcase // case (r_pht_update_out)
	t_pht_val_vec = 8'd0;
	case(r_branch_pc[3:2])
	  2'd0:
	    t_pht_val_vec = {r_pht_update_out[7:2], t_pht_val};
	  2'd1:
	    t_pht_val_vec = {r_pht_update_out[7:4], t_pht_val, r_pht_update_out[1:0]};
	  2'd2:
	    t_pht_val_vec = {r_pht_update_out[7:6], t_pht_val, r_pht_update_out[3:0]};
	  2'd3:
	    t_pht_val_vec = {t_pht_val, r_pht_update_out[5:0]};
	endcase // case (r_branch_pc[4:3])
`ifdef ENABLE_TAGE
	/* tagged-table update from the fetch-time copies (blind writes, no read at
	 * retire).  Provider = the longest table that hit for this branch's slot (T2,
	 * then T1), else the bimodal; alt = the next shorter one.  Only the provider
	 * trains.  A provider mispredict allocates in the first longer table whose
	 * entry is free (!valid || u == 0), else ages every longer candidate. */
	t_t2_provider = r_t2u_hit && (r_t2u_ent[6:5] == r_branch_pc[3:2]);
	t_t1_provider = !t_t2_provider && r_t1u_hit && (r_t1u_ent[6:5] == r_branch_pc[3:2]);
	t_t1_free = !r_t1u_ent[16] || (r_t1u_ent[1:0] == 2'd0);
	t_t2_free = !r_t2u_ent[16] || (r_t2u_ent[1:0] == 2'd0);
	t_prov_pred = t_t2_provider ? r_t2u_ent[4] : t_t1_provider ? r_t1u_ent[4] : t_pht_old[1];
	t_alt_pred = (t_t2_provider && r_t1u_hit && (r_t1u_ent[6:5] == r_branch_pc[3:2])) ? r_t1u_ent[4] :
		     t_pht_old[1];
	t_t1_ctr = r_t1u_ent[4:2];
	t_t1_u = r_t1u_ent[1:0];
	t_t2_ctr = r_t2u_ent[4:2];
	t_t2_u = r_t2u_ent[1:0];
	t_t1_wr = 1'b0;
	t_t2_wr = 1'b0;
	t_t1_wr_data = r_t1u_ent;
	t_t2_wr_data = r_t2u_ent;
	if(t_init_pht)
	  begin
	     t_t1_wr = 1'b1;
	     t_t1_wr_data = 'd0;
	     t_t2_wr = 1'b1;
	     t_t2_wr_data = 'd0;
	  end
	else if(r_pht_update)
	  begin
	     /* train the provider (the bimodal only when it provided) */
	     if(t_t2_provider)
	       begin
		  t_do_pht_wr = 1'b0;
		  t_t2_ctr = r_take_br ? ((t_t2_ctr == 3'd7) ? 3'd7 : t_t2_ctr + 3'd1) :
			     ((t_t2_ctr == 3'd0) ? 3'd0 : t_t2_ctr - 3'd1);
		  if((t_prov_pred == r_take_br) && (t_prov_pred != t_alt_pred) && (t_t2_u != 2'd3))
		    begin
		       t_t2_u = t_t2_u + 2'd1;
		    end
		  t_t2_wr = 1'b1;
		  t_t2_wr_data = {1'b1, r_t2u_ent[15:7], r_t2u_ent[6:5], t_t2_ctr, t_t2_u};
	       end
	     else if(t_t1_provider)
	       begin
		  t_do_pht_wr = 1'b0;
		  t_t1_ctr = r_take_br ? ((t_t1_ctr == 3'd7) ? 3'd7 : t_t1_ctr + 3'd1) :
			     ((t_t1_ctr == 3'd0) ? 3'd0 : t_t1_ctr - 3'd1);
		  if((t_prov_pred == r_take_br) && (t_prov_pred != t_alt_pred) && (t_t1_u != 2'd3))
		    begin
		       t_t1_u = t_t1_u + 2'd1;
		    end
		  t_t1_wr = 1'b1;
		  t_t1_wr_data = {1'b1, r_t1u_ent[15:7], r_t1u_ent[6:5], t_t1_ctr, t_t1_u};
	       end
	     /* provider mispredicted: allocate in a longer table */
	     if(t_prov_pred != r_take_br)
	       begin
		  if(!t_t2_provider && !t_t1_provider)
		    begin
		       if(t_t1_free)
			 begin
			    t_t1_wr = 1'b1;
			    t_t1_wr_data = {1'b1, r_t1u_tag, r_branch_pc[3:2], r_take_br ? 3'd4 : 3'd3, 2'd0};
			 end
		       else if(t_t2_free)
			 begin
			    t_t2_wr = 1'b1;
			    t_t2_wr_data = {1'b1, r_t2u_tag, r_branch_pc[3:2], r_take_br ? 3'd4 : 3'd3, 2'd0};
			 end
		       else
			 begin
			    t_t1_wr = 1'b1;
			    t_t1_wr_data = {r_t1u_ent[16:2], r_t1u_ent[1:0] - 2'd1};
			    t_t2_wr = 1'b1;
			    t_t2_wr_data = {r_t2u_ent[16:2], r_t2u_ent[1:0] - 2'd1};
			 end
		    end
		  else if(t_t1_provider)
		    begin
		       t_t2_wr = 1'b1;
		       if(t_t2_free)
			 begin
			    t_t2_wr_data = {1'b1, r_t2u_tag, r_branch_pc[3:2], r_take_br ? 3'd4 : 3'd3, 2'd0};
			 end
		       else
			 begin
			    t_t2_wr_data = {r_t2u_ent[16:2], r_t2u_ent[1:0] - 2'd1};
			 end
		    end
	       end
	  end
`endif
     end // always_comb

   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_pht_idx <= 'd0;
	     r_last_spec_gbl_hist <= 'd0;
	     r_pht_update <= 1'b0;
	     r_pht_update_idx <= 'd0;
	     r_take_br <= 1'b0;
	     r_branch_pc <= 'd0;
	  end
	else
	  begin
	     r_pht_idx <= n_pht_idx;
	     r_last_spec_gbl_hist <= r_spec_gbl_hist;
	     r_pht_update <= branch_pc_valid;
	     r_pht_update_idx <= w_branch_pht_idx;
	     r_take_br <= took_branch;
	     r_branch_pc <= branch_pc;
	  end
     end // always_ff@


   
   /* 21264 : no page walk.  palmode is physical, superpages map
    * directly, otherwise the ITB; a miss is an ITB_MISS fault on the
    * instruction (r_page_fault -> FETCH_PF), an access violation is
    * IACV (bad_page_permissions -> FETCH_NOT_EXEC).  PAL refills the
    * ITB through hw_mtpr (itb_ctl.op) */
`ifdef VIVT_L1I
   /* VIVT: the ITB is consulted only on a miss, so it looks up the REGISTERED miss pc,
    * and only while the turnaround re-presents it (off the next-pc recurrence); its outputs
    * belong to the slow pass after that (r_iv_slow) */
   ev6_ixlate ixlate(
		     .clk(clk),
		     .reset(reset),
		     .req(r_state == TLB_MISS_TURNAROUND),
		     .va(r_miss_pc),
		     .itb_ctl(itb_ctl),
		     .hit(w_ixl_hit),
		     .retry(w_ixl_retry),
		     .pa(w_tlb_pc),
		     .iacv(w_ixl_iacv),
		     .kesu(w_ixl_kesu),
		     .asm_o(w_ixl_asm)
		     );
`else
   ev6_ixlate ixlate(
		     .clk(clk),
		     .reset(reset),
		     .req(n_req),
		     .va(n_cache_pc),
		     .itb_ctl(itb_ctl),
		     .hit(w_tlb_hit),
		     .retry(w_itb_retry),
		     .pa(w_tlb_pc),
		     .iacv(w_itb_iacv),
		     .kesu(),
		     .asm_o()
		     );
`endif
   assign tlb_hits = 64'd0;
   assign tlb_accesses = 64'd0;
   
   
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	//$display("fe in state %d at cycle %d", r_state, r_cycle);
	//$display("%b %b", t_push_insn, t_push_insn2);
	record_fetch(t_push_insn ? 32'd1 : 32'd0,
		     t_push_insn2 ? 32'd1 : 32'd0,
		     32'd0,
		     32'd0,
		     { {(64-`M_WIDTH){1'b0}},t_insn.pc},
		     { {(64-`M_WIDTH){1'b0}},t_insn2.pc},
		     64'd0,
		     64'd0,
		     r_resteer_bubble ? 32'd1 : 32'd0,
		     fq_full ? 32'd1 : 32'd0);
	
	
     end
`endif


   ram1r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1I_NUM_SETS))
   last_array (
	       .clk(clk),
	       .rd_addr(t_cache_idx),
	       .wr_addr(t_cache_idx),
	       .wr_data(t_last_ram_value),
	       .wr_en(t_last_ram_en),
	       .rd_data(w_last_out)
	       );

   	  
   ram2r1w #(.WIDTH(8), .LG_DEPTH(`LG_PHT_SZ) ) pht0
     (
      .clk(clk),
      .rd_addr0(n_pht_idx),
      .rd_addr1(w_branch_pht_idx),
      .wr_addr(t_init_pht ? r_init_pht_idx : r_pht_update_idx),
      .wr_data(t_init_pht ? 8'b01010101 : t_pht_val_vec),
      .wr_en(t_init_pht || t_do_pht_wr),
      .rd_data0(r_pht_out_vec),
      .rd_data1(r_pht_update_out)
      );

   
         
   ram1r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1I_NUM_SETS))
   valid_array0 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(t_valid_ram_idx),
	   .wr_data(t_valid_ram_value0),
	   .wr_en(t_wr_valid_ram_en0),
	   .rd_data(w_valid_out0)
	   );

   
   ram1r1w #(.WIDTH(N_TAG_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS))
   tag_array0 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	   .wr_data(r_mem_req_addr[`PA_WIDTH-1:TAG_LSB]),
	   .wr_en(mem_rsp_valid & (r_reload == 1'b0)),
	   .rd_data(w_tag_out0)
	   );
   
   ram1r1w #(.WIDTH(L1I_CL_LEN_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS)) 
   insn_array0 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	   .wr_data({mem_rsp_load_data[127:96],
		     mem_rsp_load_data[95:64],
		     mem_rsp_load_data[63:32], 
		     mem_rsp_load_data[31:0]}),
	   .wr_en(mem_rsp_valid & (r_reload == 1'b0)),
	   .rd_data(w_array_out0)
	   );


   
   ram1r1w #(.WIDTH(1), .LG_DEPTH(`LG_L1I_NUM_SETS))
   valid_array1 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
	   .wr_addr(t_valid_ram_idx),
	   .wr_data(t_valid_ram_value1),
	   .wr_en(t_wr_valid_ram_en1),
	   .rd_data(w_valid_out1)
	   );

   
   ram1r1w #(.WIDTH(N_TAG_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS))
   tag_array1 (
    	       .clk(clk),
	       .rd_addr(t_cache_idx),
	       .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	       .wr_data(r_mem_req_addr[`PA_WIDTH-1:TAG_LSB]),
	       .wr_en(mem_rsp_valid & (r_reload == 1'b1)),
	       .rd_data(w_tag_out1)
	       );
   
   ram1r1w #(.WIDTH(L1I_CL_LEN_BITS), .LG_DEPTH(`LG_L1I_NUM_SETS)) 
   insn_array1 (
	   .clk(clk),
	   .rd_addr(t_cache_idx),
		.wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
		.wr_data({mem_rsp_load_data[127:96],
			  mem_rsp_load_data[95:64],
			  mem_rsp_load_data[63:32], 
			  mem_rsp_load_data[31:0]}),
		.wr_en(mem_rsp_valid & (r_reload == 1'b1)),
		.rd_data(w_array_out1)
		);

   
   wire [(`N_PD_BITS-1):0] w_pd0, w_pd1, w_pd2, w_pd3;
   predecode pd0 (.pc(r_mem_req_addr), .insn(mem_rsp_load_data[31:0]),   .pd(w_pd0));
   predecode pd1 (.pc(r_mem_req_addr+'d4), .insn(mem_rsp_load_data[63:32]),  .pd(w_pd1));
   predecode pd2 (.pc(r_mem_req_addr+'d8), .insn(mem_rsp_load_data[95:64]),  .pd(w_pd2));
   predecode pd3 (.pc(r_mem_req_addr+'d12), .insn(mem_rsp_load_data[127:96]), .pd(w_pd3));   


   
   
   ram1r1w #(.WIDTH((`N_PD_BITS)*WORDS_PER_CL), .LG_DEPTH(`LG_L1I_NUM_SETS))
   pd_data0 (
	    .clk(clk),
	    .rd_addr(t_cache_idx),
	    .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	    .wr_data({w_pd3,w_pd2,w_pd1,w_pd0}),
	    .wr_en(mem_rsp_valid & (r_reload == 1'b0)),
	    .rd_data(w_jump_out0)
	    );

   ram1r1w #(.WIDTH((`N_PD_BITS)*WORDS_PER_CL), .LG_DEPTH(`LG_L1I_NUM_SETS))
   pd_data1 (
	    .clk(clk),
	    .rd_addr(t_cache_idx),
	    .wr_addr(r_miss_pc[IDX_STOP-1:IDX_START]),
	    .wr_data({w_pd3,w_pd2,w_pd1,w_pd0}),
	    .wr_en(mem_rsp_valid & (r_reload == 1'b1)),
	    .rd_data(w_jump_out1)
	    );
	    
	     
   always_comb
     begin
	n_spec_rs_tos = r_spec_rs_tos;
	if(t_init_rsb)
	  begin
	     n_spec_rs_tos = r_spec_rs_tos + 'd1;
	  end
	else if(n_restart_ack)
	  begin
	     /* n_arch, not r_arch: the retire of the mispredicted branch itself
	      * (retired_call/ret, flopped in core) arrives the same cycle as
	      * restart_valid, so r_arch_* is one push/pop stale here */
	     n_spec_rs_tos = n_arch_rs_tos;
	  end
	else if(t_is_call & (!t_is_ret))
	  begin
	     n_spec_rs_tos = r_spec_rs_tos - 'd1;
	  end
	else if((!t_is_call) & t_is_ret)
	  begin
	     n_spec_rs_tos = r_spec_rs_tos + 'd1;
	  end
     end

   always_ff@(posedge clk)
     begin
	if(t_init_rsb)
	  begin
	     r_spec_return_stack[r_spec_rs_tos] <= 64'd0;
	  end
	else if(t_is_call)
	  begin
	     r_spec_return_stack[r_spec_rs_tos] <= t_ret_pc;
	  end
	else if(n_restart_ack)
	  begin
	     r_spec_return_stack <= r_arch_return_stack;
	     /* the mispredicted call's own arch push lands this same cycle */
	     if(retire_reg_valid && retire_valid && retired_call)
	       begin
		  r_spec_return_stack[r_arch_rs_tos] <= retired_call_ret_addr;
	       end
	  end
     end // always_ff@ (posedge clk)

   
   // always_ff@(negedge clk)
   //   begin
   // 	if(t_is_call)
   // 	  begin
   // 	     $display("push to rsb at cycle %d, call addr %x, ret addr %x, tos %d", 
   // 		      r_cycle, r_cache_pc, t_ret_pc, t_next_spec_rs_tos);
   // 	  end
   // 	if(t_is_ret)
   // 	  begin
   // 	     $display("pop from rsb at cycle %d, %x addr src, target %x, tos %d",
   // 		      r_cycle, r_cache_pc,
   // 		      r_spec_return_stack[t_next_spec_rs_tos], t_next_spec_rs_tos);
   // 	  end
   //   end
   
   always_ff@(posedge clk)
     begin
	if(t_init_rsb)
	  begin
	     r_arch_return_stack[r_arch_rs_tos] <= 64'd0;
	  end
	else if(retire_reg_valid && retire_valid && retired_call)
	  begin
	     // if(retired_call_ret_addr != retire_reg_data)
	     //   begin
	     // 	  $display("retired_call_ret_addr = %x, retire_reg_data = %x", retired_call_ret_addr, retire_reg_data);	     	     
	     //   end
	     r_arch_return_stack[r_arch_rs_tos] <= retired_call_ret_addr;
	  end
     end // always_ff@ (posedge clk)
   
   always_comb
     begin
	n_arch_rs_tos = r_arch_rs_tos;
	if(t_init_rsb)
	  begin
	     n_arch_rs_tos = r_arch_rs_tos + 'd1;
	  end
	else if(retire_valid && retired_call)
	  begin
	     n_arch_rs_tos = r_arch_rs_tos - 'd1;
	  end
	else if(retire_valid && retired_ret)
	  begin
	     n_arch_rs_tos = r_arch_rs_tos + 'd1;
	  end
     end

   always_comb
     begin
	n_spec_gbl_hist = r_spec_gbl_hist;
	if(n_restart_ack)
	  begin
	     n_spec_gbl_hist = n_arch_gbl_hist;
	  end
	else if(t_update_spec_hist)
	  begin
	     n_spec_gbl_hist = {r_spec_gbl_hist[`GBL_HIST_LEN-2:0], t_take_br};
	  end
     end // always_comb


   always_comb
     begin
	n_arch_gbl_hist = r_arch_gbl_hist;
	if(branch_pc_valid)
	  begin
	     n_arch_gbl_hist = {r_arch_gbl_hist[`GBL_HIST_LEN-2:0], took_branch};
	  end
     end

    //   begin
    // 	if(n_restart_ack)
    // 	  begin
    // 	     $display("restart pc %x, r_state = %d, n_state = %d", 
    // 		      n_pc, r_state, n_state);
    // 	  end
    //   end
   
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin	  
	     r_tlb_miss <= 1'b0;
	     r_state <= INITIALIZE;
	     r_reload <= 1'b0;
	     r_page_fault <= 1'b0;
	     r_init_pht_idx <= 'd0;
	     r_pc <= 'd0;
	     r_miss_pc <= 'd0;
	     r_cache_pc <= 'd0;
	     r_restart_ack <= 1'b0;
	     r_cache_idx <= 'd0;
	     r_cache_tag <= 'd0;
	     r_req <= 1'b0;
	     r_mem_req_valid <= 1'b0;
	     r_mem_req_addr <= 'd0;
	     r_fq_head_ptr <= 'd0;
	     r_fq_next_head_ptr <= 'd1;
	     r_fq_next_tail_ptr <= 'd1;
	     r_fq_tail_ptr <= 'd0;
	     r_restart_req <= 1'b0;
	     r_flush_req <= 1'b0;
	     r_wb_no_inv <= 1'b0;
	     r_flush_complete <= 1'b0;
	     r_spec_rs_tos <= RETURN_STACK_ENTRIES-1;
	     r_arch_rs_tos <= RETURN_STACK_ENTRIES-1;
	     r_arch_gbl_hist <= 'd0;
	     r_spec_gbl_hist <= 'd0;
	     r_cache_hits <= 'd0;
	     r_cache_accesses <= 'd0;
	     r_resteer_bubble <= 1'b0;
	     r_tlb_zero_cycles <= 'd0;
	  end
	else
	  begin
	     r_tlb_miss <= n_tlb_miss;
	     r_state <= n_state;
	     r_reload <= n_reload;
	     r_page_fault <= n_page_fault;
	     r_init_pht_idx <= n_init_pht_idx;
	     r_pc <= n_pc;
	     r_miss_pc <= n_miss_pc;
	     r_cache_pc <= n_cache_pc;
	     r_restart_ack <= n_restart_ack;
	     r_cache_idx <= t_cache_idx;
	     r_cache_tag <= t_cache_tag;	     
	     r_req <= n_req;
	     r_mem_req_valid <= n_mem_req_valid;
	     r_mem_req_addr <= n_mem_req_addr;
	     r_fq_head_ptr <= t_clear_fq ? 'd0 : n_fq_head_ptr;
	     r_fq_next_head_ptr <= t_clear_fq ? 'd1 : n_fq_next_head_ptr;
	     r_fq_next_tail_ptr <= t_clear_fq ? 'd1 : n_fq_next_tail_ptr;
	     r_fq_tail_ptr <= t_clear_fq ? 'd0 : n_fq_tail_ptr;
	     r_restart_req <= n_restart_req;
	     r_flush_req <= n_flush_req;
	     r_wb_no_inv <= n_flush_complete ? 1'b0 : n_wb_no_inv;	     
	     r_flush_complete <= n_flush_complete;
	     r_spec_rs_tos <= n_spec_rs_tos;
	     r_arch_rs_tos <= n_arch_rs_tos;
	     r_arch_gbl_hist <= n_arch_gbl_hist;
	     r_spec_gbl_hist <= n_spec_gbl_hist;
	     r_cache_hits <= n_cache_hits;
	     r_cache_accesses <= n_cache_accesses;
	     r_resteer_bubble <= n_resteer_bubble;
	     r_tlb_zero_cycles <= n_tlb_zero_cycles;
	  end
     end
   
endmodule
