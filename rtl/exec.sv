`include "uop.vh"
`include "rob.vh"
`include "alpha_fp.vh"
`include "ev6.vh"

`ifdef VERILATOR
import "DPI-C" function void pt_sched(input longint cycle,
				      input int	rob_id);

import "DPI-C" function void pt_complete(input longint cycle,
					 input int rob_id);

import "DPI-C" function void record_sched(input int p);
import "DPI-C" function void record_sched_alloc(input int p);

import "DPI-C" function void record_exec_mispred(input longint cycle);

import "DPI-C" function void csr_putchar(input byte x);
import "DPI-C" function void csr_puttime(input longint mtime);
import "DPI-C" function void term_sim();
import "DPI-C" function int load_priv();
import "DPI-C" function int is_satp_armed();
import "DPI-C" function longint load_scounteren();
import "DPI-C" function longint load_satp();
import "DPI-C" function longint load_stval();
import "DPI-C" function longint load_scause();
import "DPI-C" function longint load_sepc();
import "DPI-C" function longint load_mcause();
import "DPI-C" function longint load_mie();
import "DPI-C" function longint load_mip();
import "DPI-C" function longint load_mstatus();
import "DPI-C" function longint load_mtvec();
import "DPI-C" function longint load_stvec();
import "DPI-C" function longint load_mcounteren();
import "DPI-C" function longint load_mideleg();
import "DPI-C" function longint load_medeleg();
import "DPI-C" function longint load_mscratch();
import "DPI-C" function longint load_sscratch();
import "DPI-C" function longint load_mepc();
import "DPI-C" function longint load_mtval();
import "DPI-C" function longint load_icnt();


import "DPI-C" function void report_exec(input int int_valid, 
					 input int int_blocked,
					 input int int2_valid, 
					 input int int2_blocked, 
					 input int mem_valid, 
					 input int mem_blocked,
					 input int fp_valid, 
					 input int fp_blocked,
					 input int iq_full,
					 input int mq_full,
					 input int fq_full,
					 input int blocked_by_store,
					 input int int_ready,
					 input int int_ready2
					 );
`endif

module exec(clk, 
	    reset,
	    putchar_fifo_out,
	    putchar_fifo_empty,
	    putchar_fifo_pop,
	    putchar_fifo_wptr,
	    putchar_fifo_rptr,
	    cause,
	    epc,
	    tval,
	    irq,
	    mie,
	    mip,
	    mideleg,
	    mstatus,
	    exc_pc,
	    update_csr_exc,
	    priv,
	    priv_update,
	    page_table_root,
	    paging_active,
	    pal_en,
	    palmode,
	    shadow_en,
	    hw_ok,
	    cm_kernel,
	    itb_ctl,
	    dtb_ctl,
	    fen,
	    alpha_irq,
	    alpha_eir,
	    reset_pal_en,
	    reset_palmode,
	    reset_pal_base,
	    reset_i_ctl,
	    fp_retired,
	    fpcr,
	    exc_fpsum,
	    exc_mminfo,
	    exc_mmbits,
	    clear_tlb,
	    mode64,
	    retire,
	    retire_two,
`ifdef VERILATOR
	    clear_cnt,
`endif
	    divide_ready,
	    ds_done,
	    restart_complete,
	    uq_wait,
	    mq_wait,
	    fp_uq_wait,
	    uq_full,
	    uq_next_full,
	    uq_uop,
	    uq_uop_two,
	    uq_push,
	    uq_push_two,
	    complete_bundle_1,
	    complete_valid_1,
	    complete_bundle_2,
	    complete_valid_2,
	    mem_req, 
	    mem_req_valid, 
	    mem_req_ack,
	    //tell rob store data has been read
	    core_store_data_ptr,
	    core_store_data_ptr_valid,
	    mem_rsp_dst_ptr,
	    mem_rsp_dst_valid,
	    mem_rsp_fp_dst_valid,
	    mem_rsp_load_data,
	    mem_rsp_valid,
	    mem_rsp_rob_ptr,
	    mem_rsp_lsu_hold,
	    mem_rsp_lsu_idx,
	    mem_blk_valid,
	    mem_blk_code,
	    mem_blk_st,
	    mem_wake_valid,
	    mem_st_done_valid,
	    mem_st_done_idx,
	    lsu_sb,
	    restart_color,
	    mem_color_pending,
	    retired_rob_ptr_valid,
	    retired_rob_ptr_two_valid,
	    retired_rob_ptr,
	    retired_rob_ptr_two,
	    head_of_rob_ptr_valid,
	    head_of_rob_ptr,
	    retire_iprw_valid,
	    mtimecmp,
	    mtimecmp_val,	    
	    branch_valid,
	    branch_fault,
	    branch_indirect,
	    counters
	    );
   input logic clk;
   input logic reset;
   output logic [7:0] putchar_fifo_out;
   output logic       putchar_fifo_empty;
   input logic 	      putchar_fifo_pop;
   output logic [3:0] putchar_fifo_wptr;
   output logic [3:0] putchar_fifo_rptr;   
   
   output logic [1:0] priv;
   output logic       priv_update;
   input logic [4:0]  cause;
   input logic [63:0] epc;
   input logic [63:0] tval;
   input logic 	      irq;
   output logic [63:0] mip;
   output logic [63:0] mie;
   output logic [63:0] mideleg;
   output logic [63:0] mstatus;
   
   output logic [63:0] exc_pc;
   input logic	       update_csr_exc;
   output logic [63:0] page_table_root;
   
   output logic	       paging_active;
   /* 21264 PAL substrate state, to decode (decode_alpha) */
   output logic	       pal_en;
   output logic	       palmode;
   output logic	       shadow_en;
   output logic	       hw_ok;
   output logic	       cm_kernel;
   output ev6_itb_ctl_t itb_ctl;
   output ev6_dtb_ctl_t dtb_ctl;
   /* PCTX[FPE] clear with a PAL image : FP instructions take FEN (decode) */
   output logic       fen;
   /* ISUM != 0 outside palmode : take an interrupt at the next instruction */
   output logic       alpha_irq;
   /* the board's irq_h<5:0> (level) : ISUM EI<38:33> */
   input logic [5:0]  alpha_eir;
   /* the PAL substrate's reset state (sampled while reset is high) */
   input logic        reset_pal_en;
   input logic        reset_palmode;
   input logic [63:0] reset_pal_base;
   input logic [63:0] reset_i_ctl;
   /* an FP instruction retired (core) : EXC_SUM clears */
   input logic 	      fp_retired;
   /* FPCR, for the FP trap decision at retire (core) */
   output logic [63:0] fpcr;
   /* EXC_SUM for an ARITH trap entry (core forms it at retire) */
   input logic [63:0] exc_fpsum;
   /* the faulting memory op at exception entry (core.sv ROB) : decode's
    * {hw, quad, hw type[2:0], opcode[5:0], ra[4:0]} and the l1d's
    * {fo_w, fo_r, acv} - for VA / MM_STAT / EXC_SUM (HRM 5.3.12) */
   input logic [15:0] exc_mminfo;
   input logic [2:0]  exc_mmbits;
   
   output logic	      clear_tlb;
   input logic	      mode64;
   input logic	      retire;
   input logic	      retire_two;
   
`ifdef VERILATOR
   input logic [31:0] clear_cnt;
`endif
   output logic       divide_ready;
   input logic ds_done;
   input logic restart_complete;
   
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);   
   output logic [N_ROB_ENTRIES-1:0]  uq_wait;   
   output logic [N_ROB_ENTRIES-1:0]  mq_wait;
   output logic [N_ROB_ENTRIES-1:0]  fp_uq_wait;
   
   output logic 			     uq_full;
   output logic 			     uq_next_full;
   
   input 				     uop_t uq_uop;
   input 				     uop_t uq_uop_two;
   
   input logic 				     uq_push;
   input logic 				     uq_push_two;
   
   output 	complete_t complete_bundle_1;
   output logic complete_valid_1;
   output 	complete_t complete_bundle_2;
   output logic complete_valid_2;   


   output 	mem_req_t mem_req;
   output 	logic mem_req_valid;
   input logic 	      mem_req_ack;

   
   output logic [`LG_ROB_ENTRIES-1:0] core_store_data_ptr;
   output logic 		      core_store_data_ptr_valid;
   
   
   input logic [`LG_PRF_ENTRIES-1:0] mem_rsp_dst_ptr;
   input logic 			     mem_rsp_dst_valid;      /* int register result */
   input logic 			     mem_rsp_fp_dst_valid;   /* FP register result */
   input logic [63:0]		     mem_rsp_load_data;
   /* r9999 LSU (PALCODE.md 2e) : a completing simple load frees its entry
    * (mem_rsp_valid & lsu_hold); a block parks it with a code; a wakeup
    * makes it issuable again; st_done frees a drained store */
   input logic 			     mem_rsp_valid;
   input logic [`LG_ROB_ENTRIES-1:0] mem_rsp_rob_ptr;
   input logic 			     mem_rsp_lsu_hold;
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] mem_rsp_lsu_idx;
   input logic 			     mem_blk_valid;
   input 			     blk_code_t mem_blk_code;
   input logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] mem_blk_st;
   input logic 			     mem_wake_valid;
   input logic 			     mem_st_done_valid;
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] mem_st_done_idx;
   output 			     lsu_sb_t lsu_sb;
   /* restart color : flips at every restart, stamped into each request */
   output logic 		     restart_color;
   /* a request of color c is between issue and the l1d (AGU stage / FIFO) */
   output logic [1:0] 		     mem_color_pending;
   /* retirement : a plain store in the LSU becomes committable */
   input logic 			     retired_rob_ptr_valid;
   input logic 			     retired_rob_ptr_two_valid;
   input logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr;
   input logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr_two;
   input logic 			     head_of_rob_ptr_valid;
   input logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   /* a DTB_TAG0/PTE0 writer retired last cycle (core.sv is_iprw) : commit
    * the oldest DTB fill ring entry to the TB */
   input logic			     retire_iprw_valid;

   input logic [63:0]		      mtimecmp;
   input logic			      mtimecmp_val;
   
   input logic 			     branch_valid;
   input logic 			     branch_fault;
   input logic			     branch_indirect;
   

   input	      counters_t counters;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   wire w_exc_vpte;
   localparam FP_WB_BITS = `FDIV_LAT + 1;
   logic t_fp_sched_next_full;
   logic [FP_WB_BITS-1:0] r_fp_wb_bitvec, n_fp_wb_bitvec;
   

   
   localparam N_INT_SCHED0_ENTRIES = 1<<`LG_INT_SCHED0_ENTRIES;
   localparam N_INT_SCHED1_ENTRIES = 1<<`LG_INT_SCHED1_ENTRIES;
   
   localparam N_MEM_SCHED_ENTRIES = 1<<`LG_MEM_SCHED_ENTRIES;
   
   localparam N_INT_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);
   localparam N_MEM_UQ_ENTRIES = (1<<`LG_MEM_UQ_ENTRIES);
   
   localparam N_FP_SCHED_ENTRIES = (1<<`LG_FP_SCHED_ENTRIES);

   logic [N_INT_PRF_ENTRIES-1:0]  r_prf_inflight;

   /* FP pipe (below) */
   logic [N_INT_PRF_ENTRIES-1:0]  r_fp_prf_inflight;
   logic [N_ROB_ENTRIES-1:0] 	  r_fp_uq_wait;
   uop_t t_picked_fp_uop, r_fp_iss_uop;
   logic 			  t_fp_issue, r_fp_iss_valid;
   logic 			  t_fp_sched_empty, t_fp_sched_full;
   wire [63:0] 			  w_fp_srcA, w_fp_srcB, w_fp_mov_src, w_fp_sd_src;
   wire [63:0] 			  w_fp_rf_srcA, w_fp_rf_srcB;
`ifdef FP_BYPASS
   logic 			  t_fwd_fp_srcA, t_fwd_fp_srcB, t_fwd_fp_mem_srcA, t_fwd_fp_mem_srcB;
`endif
   logic 			  t_fp_complete, t_wr_fp_prf, t_fp_mispred;
   logic [63:0] 		  t_fp_result;
   logic [`LG_PRF_ENTRIES-1:0] 	  t_fp_dst;
   logic [`LG_ROB_ENTRIES-1:0] 	  t_fp_rob_ptr;
   logic [6:0] 			  t_fp_fx;
   
   logic 			  t_wr_int_prf, t_wr_int_prf2;
   logic			  r_clear_tlb, t_clear_tlb;
   logic [1:0]			  r_priv, n_priv;
   assign priv = r_priv;
   assign clear_tlb = r_clear_tlb;
   
   logic 	t_take_br, t_take_br2;
   logic	t_call, t_call2;
   
   logic 	t_mispred_br, t_mispred_br2;
   logic 	t_alu_valid, t_alu_valid2;
   logic 	t_got_break;
   
   mem_req_t t_mem_tail;

   
   wire [`LG_PRF_ENTRIES-1:0] w_mul_prf_ptr;
   logic [`LG_PRF_ENTRIES-1:0] r_mul_prf_ptr;
   logic 		       r_mul_complete;

   wire			       w_pop_uq, w_pop_uq2;
   wire			       w_alloc_uq, w_alloc_uq2,w_uq_swizzle;   

   logic		       t_pop_mem_uq;
   
   
   logic 	r_mem_ready, r_dq_ready;
   logic	r_paging_active;
   
   localparam E_BITS = `M_WIDTH-16;
   localparam HI_EBITS = `M_WIDTH-32;
   
   logic [`M_WIDTH-1:0] t_result, t_result2;
   wire [`M_WIDTH-2:0] 	w_zf = 'd0;
      
   
   logic [63:0] t_pc, t_pc_2;
   logic 	t_srcs_rdy;

   /* int alu scheduler signals */
   logic [N_INT_SCHED0_ENTRIES-1:0] r_alu_sched_valid;
   logic [N_INT_SCHED1_ENTRIES-1:0] r_alu_sched_valid2;   
   logic [`LG_INT_SCHED0_ENTRIES:0] t_alu_sched_alloc_ptr;
   logic [`LG_INT_SCHED1_ENTRIES:0] t_alu_sched_alloc_ptr2;   
   logic [N_INT_SCHED0_ENTRIES-1:0]  t_alu_alloc_entry, t_alu_select_entry;
   logic [N_INT_SCHED1_ENTRIES-1:0]  t_alu_alloc_entry2, t_alu_select_entry2;
   
   uop_t r_alu_sched_uops[N_INT_SCHED0_ENTRIES-1:0], t_picked_uop;
   uop_t r_alu_sched_uops2[N_INT_SCHED1_ENTRIES-1:0], t_picked_uop2;
   logic [N_INT_SCHED0_ENTRIES-1:0] t_alu_entry_rdy;
   logic [`LG_INT_SCHED0_ENTRIES:0] t_alu_sched_select_ptr;
   logic [N_INT_SCHED1_ENTRIES-1:0] t_alu_entry_rdy2;
   logic [`LG_INT_SCHED1_ENTRIES:0] t_alu_sched_select_ptr2;
   
   
	
   logic [N_INT_SCHED0_ENTRIES-1:0]  r_alu_srcA_rdy, r_alu_srcB_rdy;
   logic [N_INT_SCHED1_ENTRIES-1:0]  r_alu_srcA_rdy2, r_alu_srcB_rdy2;
   
   logic [N_INT_SCHED0_ENTRIES-1:0]  t_alu_srcA_match, t_alu_srcB_match;
   logic [N_INT_SCHED1_ENTRIES-1:0]  t_alu_srcA_match2, t_alu_srcB_match2;
   
   logic			     t_alu_alloc_srcA_match, t_alu_alloc_srcB_match, t_alu_alloc_srcA_match2, t_alu_alloc_srcB_match2;
   
   wire [N_INT_SCHED0_ENTRIES-1:0]   w_alu_sched_oldest_ready;
   wire [N_INT_SCHED1_ENTRIES-1:0]   w_alu_sched_oldest_ready2;   
   logic [N_INT_SCHED0_ENTRIES-1:0]  t_alu_sched_mask_valid;
   logic [N_INT_SCHED1_ENTRIES-1:0]  t_alu_sched_mask_valid2;
   logic [N_INT_SCHED0_ENTRIES-1:0]  r_alu_sched_matrix [N_INT_SCHED0_ENTRIES-1:0];
   logic [N_INT_SCHED1_ENTRIES-1:0]  r_alu_sched_matrix2 [N_INT_SCHED1_ENTRIES-1:0];
   

   /* mem scheduler signals */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_valid, r_mem_sched_store;
   logic [`LG_MEM_SCHED_ENTRIES:0] t_mem_sched_alloc_ptr;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_alloc_entry, t_mem_select_entry;
   uop_t r_mem_sched_uops[N_MEM_SCHED_ENTRIES-1:0], t_picked_mem_uop;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_entry_reg_rdy;
   logic [`LG_MEM_SCHED_ENTRIES:0] t_mem_sched_select_ptr;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_srcA_rdy, r_mem_srcB_rdy;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_srcA_match, t_mem_srcB_match;
   logic			   t_mem_alloc_srcA_match, t_mem_alloc_srcB_match;
   wire [N_MEM_SCHED_ENTRIES-1:0]  w_mem_sched_oldest_ready;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_sched_mask_valid;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_matrix [N_MEM_SCHED_ENTRIES-1:0];
   /* r9999 LSU (exec.sv, PALCODE.md 2e) : the age-matrix scheduler extended to
    * hold simple loads until answered and plain stores until written.  axpcore
    * has none of r9999's CACHE / merge classes */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ld, n_mem_sched_ld;          /* simple load */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_st, n_mem_sched_st;          /* plain store (incl. stx_c) */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_old1, n_mem_sched_old1;      /* stx_c : issues only when oldest */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_mv, n_mem_sched_mv;          /* int <-> fp move : no memory ordering */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_issued, n_mem_sched_issued;  /* address pass issued */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_sd_sel, n_mem_sched_sd_sel;  /* store data read issued */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_sd_ok, n_mem_sched_sd_ok;    /* store data in the l1d */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ret, n_mem_sched_ret;        /* store retired */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_cmt, n_mem_sched_cmt;        /* store commit issued */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ep, n_mem_sched_ep;          /* slot epoch (per alloc) */
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_valid;
   blk_code_t r_mem_sched_blk[N_MEM_SCHED_ENTRIES-1:0];
   blk_code_t n_mem_sched_blk[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_blk_st[N_MEM_SCHED_ENTRIES-1:0];   /* LSU-owned block : stores waited on */
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_blk_st[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ep_snap[N_MEM_SCHED_ENTRIES-1:0];  /* epochs at issue */
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_ep_snap[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] n_mem_sched_matrix[N_MEM_SCHED_ENTRIES-1:0];
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_entry_rdy, t_mem_elig, t_mem_strict, t_mem_pending, t_mem_st_live;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_free_entry, t_mem_survive;
   logic [N_MEM_SCHED_ENTRIES-1:0] t_mem_cmt_rdy, t_mem_sd_rdy, t_mem_st_retire, t_blk_release;
   logic [`LG_MEM_SCHED_ENTRIES:0] t_mem_sched_pick_ptr, t_mem_cmt_ptr, t_mem_sd_ptr;
   logic 	t_mem_issue, t_mem_issue_addr, t_mem_issue_cmt;
   logic 	t_mem_uq_generic_load, t_mem_uq_plain_store, t_mem_uq_old1, t_mem_uq_move;
   /* the issued op, one stage on (AGU) */
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_mem_uq_lsu_idx;
   logic 	r_mem_uq_lsu_hold, r_mem_uq_commit, r_mem_uq_color;
   logic 	r_restart_color;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_uq_older_st, r_mem_uq_older_ep;
   /* store data capture (store-data PRF port 3) */
   logic 	t_sd_go, r_sd_go, r_sd_sts, r_sd_fp;
   logic [`LG_PRF_ENTRIES-1:0] t_sd_src;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_sd_idx;
   logic [`LG_ROB_ENTRIES-1:0] r_sd_rob;
   
   
   
   wire [63:0] w_srcA, w_srcB;
   logic [63:0] t_srcA_2, t_srcB_2;
   wire [63:0] 	w_srcA_2, w_srcB_2;
   
   wire [63:0] w_mem_srcA, w_mem_srcB;
   
   logic [63:0] r_mem_result, r_int_result, r_int_result2;
   
   logic		r_fwd_int_srcA, r_fwd_int_srcB, r_fwd_int2_srcA, r_fwd_int2_srcB;
   logic		r_fwd_int_srcA2, r_fwd_int_srcB2, r_fwd_int2_srcA2, r_fwd_int2_srcB2;

   logic		r_fwd_mul_srcA, r_fwd_mul_srcB;
   logic		r_fwd_mul_srcA2, r_fwd_mul_srcB2;   
   
   
   logic 	r_fwd_mem_srcA, r_fwd_mem_srcB, r_fwd_mem_srcA2, r_fwd_mem_srcB2;

   logic t_fwd_int_mem_srcA,t_fwd_int_mem_srcB,t_fwd_int2_mem_srcA, t_fwd_int2_mem_srcB, 
	 t_fwd_mem_mem_srcA,t_fwd_mem_mem_srcB;
   logic r_fwd_int_mem_srcA,r_fwd_int_mem_srcB,r_fwd_int2_mem_srcA,r_fwd_int2_mem_srcB,
	 r_fwd_mem_mem_srcA,r_fwd_mem_mem_srcB;
   
      
   logic [63:0] t_srcA, t_srcB;
   logic [63:0] t_mem_srcA, t_mem_srcB;
   
   
   
   logic 	t_has_cause;
   cause_t      t_cause;
   
   logic	t_wr_csr_en, t_rd_csr_en;
   logic [63:0] t_rd_csr, t_wr_csr;
   logic	t_wr_priv;
   logic [1:0] 	t_priv;
   

   logic [63:0]	r_stvec, r_sscratch;
   logic [63:0]	r_sepc, r_stval;
   logic [63:0]	r_satp, r_mstatus, r_mideleg, r_medeleg;
   logic [63:0]	r_mcounteren, r_mie, r_mscratch, r_mepc;
   logic [63:0]	r_mtvec, r_mtval, r_misa, r_mip,  r_scounteren;
   logic [63:0]	r_mcause, r_scause;
   logic [63:0]	r_pmpaddr0, r_pmpaddr1, r_pmpaddr2, r_pmpaddr3, r_pmpcfg0;
   logic t_push_putchar;

   wire [1:0] w_mpp = r_mstatus[12:11];
   wire	      w_spp = r_mstatus[8];
   wire	      w_mpie = r_mstatus[7];
   wire	      w_spie = r_mstatus[5];
   
   assign mie = r_mie;
   assign mip = r_mip;
   assign mideleg = r_mideleg;
   assign mstatus = r_mstatus;
   
   logic 	t_signed_shift, t_circular_shift;
   logic 	t_left_shift;

   logic [5:0] 	t_shift_amt;
   wire [63:0] w_shifter_out;

   logic	       t_start_mul,t_is_mulw,t_signed_mul;
   wire 	       w_mul_iov;  /* mull/v, mulq/v overflow with t_mul_result */
   logic [63:0]	       r_fpcr;
   /* 21264 PAL substrate (PALCODE.md phase 2a) : the IPRs (21264/EV67
    * HRM Table 5-1), one register each, as rv64core's CSRs - only the
    * IPRs that hold state; the TB, flush and cycle-counter IPRs act
    * through their side effects.  written only by serializing hw_mtpr
    * (nothing younger in flight) and by exception entry */
   localparam IPR_EXC_ADDR = 8'h06;
   localparam IPR_IVA_FORM = 8'h07;
   localparam IPR_IER_CM = 8'h0b;
   localparam IPR_SIRR = 8'h0c;
   localparam IPR_ISUM = 8'h0d;
   localparam IPR_EXC_SUM = 8'h0f;
   localparam IPR_PAL_BASE = 8'h10;
   localparam IPR_I_CTL = 8'h11;
   localparam IPR_PCTR_CTL = 8'h14;
   localparam IPR_I_STAT = 8'h16;
   localparam IPR_MM_STAT = 8'h27;
   localparam IPR_DC_STAT = 8'h2a;
   localparam IPR_C_DATA = 8'h2b;
   localparam IPR_PCTX = 8'h40;
   localparam IPR_CC = 8'hc0;
   localparam IPR_VA_FORM = 8'hc3;
   localparam IPR_DTB_ASN0 = 8'h25;
   localparam IPR_DTB_ALTMODE = 8'h26;
   localparam IPR_M_CTL = 8'h28;
   localparam IPR_VA = 8'hc2;
   localparam IPR_VA_CTL = 8'hc4;
   localparam [63:0] PAL_BASE_MASK = 64'h00000fffffff8000;   /* [43:15] */
   localparam [63:0] CM_MASK = 64'h18;                       /* IER_CM[4:3] */
   localparam [63:0] IER_MASK = 64'h7fffffe000;              /* IER_CM[38:13] */
   localparam [7:0] CHIP_ID = 8'h21;                         /* I_CTL[29:24] : EV68CB */
   logic [63:0]	       r_exc_addr, r_ier_cm, r_sirr, r_exc_sum, r_pal_base, r_i_ctl;
   logic [63:0]	       r_pctr_ctl, r_i_stat, r_dtb_asn0, r_dtb_altmode, r_mm_stat, r_m_ctl;
   logic [63:0]	       r_dc_stat, r_c_data, r_pctx, r_va, r_va_ctl;
   logic	       r_palmode, n_palmode;
   logic	       r_pal_en;
   logic	       t_wr_ipr, t_hw_ret, t_call_pal;
   logic [63:0]	       t_ipr_rd;
   logic [63:0]	       t_ipr_wmask;
   logic [7:0]	       t_ipr_widx;
   logic [63:0]	       w_tl_rd;   /* HW_MFTL : a trap-latched IPR */
   logic		       r_iprw_commit_d;   /* a DTB fill ring entry committed last cycle */
   logic [63:0]	       t_ipr_wval;
   logic	       t_ipr_unimpl;
   wire		       w_fdiv_free;
   
   logic	       t_is_clzw_ctzw_cpopw;
   
   logic 	t_mul_complete;
   logic [63:0] t_mul_result, r_mul_result;
   
   logic [`LG_ROB_ENTRIES-1:0] t_rob_ptr_out;

   
   
   logic [`MAX_LAT:0] r_wb_bitvec, n_wb_bitvec;


   logic [N_ROB_ENTRIES-1:0] 	    r_uq_wait, r_mq_wait;
   /* non mem uop queue: banked by entry parity into LUTRAM (r9999 f939744).
    * The two pushes go to tail/tail+1 and the two reads to head/head+1, which
    * always differ in parity, so each bank needs one write and one read port
    * (same trick as r_rob_even/odd).  As flops the full uops cost a 2-write-port
    * data mux per bit plus an N:1 read mux. */
   localparam N_UQ_BANK = N_UQ_ENTRIES/2;
   (* ram_style = "distributed" *) uop_t r_uq_even[N_UQ_BANK];
   (* ram_style = "distributed" *) uop_t r_uq_odd[N_UQ_BANK];
   logic [`LG_UQ_ENTRIES-2:0] r_uq_even_raddr, r_uq_odd_raddr;
   logic [`LG_UQ_ENTRIES-2:0] t_uq_even_waddr, t_uq_odd_waddr;
   logic t_uq_even_we, t_uq_odd_we;
   uop_t t_uq_even_wdata, t_uq_odd_wdata;
   uop_t t_uq_even_rdata, t_uq_odd_rdata;
   uop_t uq, uq2, int_uop, int_uop2;
   /* wide fields of int_uop/int_uop2, read from the ROB-indexed table (below) */
   logic [`M_WIDTH-1:0]  r_int_pc, r_int_rvimm, r_int2_pc, r_int2_rvimm;
   logic [`M_WIDTH-17:0] r_int_jmp_imm, r_int2_jmp_imm;
   uop_t t_uq, t_uq2;
   
   logic 			    r_start_int2;
   /* intr_flag (ARM 4.12) : read by rc / rs, then cleared / set.  only
    * rc / rs change it (REI clearing it is the PALcode's job on the 21264;
    * LDx_L / STx_C leave it alone, the ARM's UNPREDICTABLE choice).  0 at
    * reset (the HRM's init code clears it with rc) */
   logic r_intr_flag;
   logic t_wr_intr_flag;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_intr_flag <= 1'b0;
	  end
	else if(t_wr_intr_flag)
	  begin
	     r_intr_flag <= int_uop.imm[0];
	  end
     end
   logic 			    r_start_int;
   
   
   
   logic 			    t_uq_read, t_uq_empty, t_uq_full, t_uq_next_full, t_uq_next_empty;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_head_ptr, n_uq_head_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_tail_ptr, n_uq_tail_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_next_head_ptr, n_uq_next_head_ptr;
   logic [`LG_UQ_ENTRIES:0] 	    r_uq_next_tail_ptr, n_uq_next_tail_ptr;

   /* mem uop queue */
   uop_t r_mem_uq[N_MEM_UQ_ENTRIES];
   uop_t t_mem_uq;
   logic 	      t_mem_uq_read, t_mem_uq_empty, t_mem_uq_full,
		      t_mem_uq_next_full;
   
   logic [`LG_MEM_UQ_ENTRIES:0]  r_mem_uq_head_ptr, n_mem_uq_head_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0]  r_mem_uq_tail_ptr, n_mem_uq_tail_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0] r_mem_uq_next_head_ptr, n_mem_uq_next_head_ptr;
   logic [`LG_MEM_UQ_ENTRIES:0] r_mem_uq_next_tail_ptr, n_mem_uq_next_tail_ptr;



   
   logic             t_push_two_mem,  t_push_two_int;
   logic             t_push_one_mem,  t_push_one_int;
   
   logic 			t_flash_clear;
   always_comb
     begin
	t_flash_clear = ds_done;
     end

   always_comb
     begin
	/* the LSU captures store data itself (store-data PRF port): no data queue */
	uq_full = t_uq_full | t_mem_uq_full | t_fp_sched_full;
	uq_next_full = t_uq_next_full | t_mem_uq_next_full | t_fp_sched_next_full;
     end
   
   always_ff@(posedge clk)
     begin
	if(reset | t_flash_clear)
	  begin
	     r_uq_head_ptr <= 'd0;
	     r_uq_tail_ptr <= 'd0;
	     r_uq_next_head_ptr <= 'd1;
	     r_uq_next_tail_ptr <= 'd1;	     
	  end
	else
	  begin
	     r_uq_head_ptr <=  n_uq_head_ptr;
	     r_uq_tail_ptr <=  n_uq_tail_ptr;
	     r_uq_next_head_ptr <= n_uq_next_head_ptr;
	     r_uq_next_tail_ptr <= n_uq_next_tail_ptr;	     
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset | t_flash_clear)
	  begin
	     r_mem_uq_head_ptr <= 'd0;
	     r_mem_uq_tail_ptr <= 'd0;
	     r_mem_uq_next_head_ptr <= 'd1;
	     r_mem_uq_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_mem_uq_head_ptr <= n_mem_uq_head_ptr;
	     r_mem_uq_tail_ptr <= n_mem_uq_tail_ptr;
	     r_mem_uq_next_head_ptr <= n_mem_uq_next_head_ptr;
	     r_mem_uq_next_tail_ptr <= n_mem_uq_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk// )
   

   always_comb
     begin
	n_mem_uq_head_ptr = r_mem_uq_head_ptr;
	n_mem_uq_tail_ptr = r_mem_uq_tail_ptr;
	n_mem_uq_next_head_ptr = r_mem_uq_next_head_ptr;
	n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr;
	


	
	t_mem_uq_empty = (r_mem_uq_head_ptr == r_mem_uq_tail_ptr);
	t_mem_uq_full = (r_mem_uq_head_ptr != r_mem_uq_tail_ptr) && (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

	t_mem_uq_next_full = (r_mem_uq_head_ptr != r_mem_uq_next_tail_ptr) && 
			     (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_next_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

		
	t_mem_uq = r_mem_uq[r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0]];


	t_push_two_mem = uq_push && uq_push_two && uq_uop.is_mem && uq_uop_two.is_mem;
	t_push_one_mem = ((uq_push && uq_uop.is_mem) || (uq_push_two && uq_uop_two.is_mem)) && !t_push_two_mem;

	/* these need work */
	if(t_push_two_mem)
	  begin
	     n_mem_uq_tail_ptr = r_mem_uq_tail_ptr + 'd2;
	     n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr + 'd2;

	  end
	else if(uq_push_two && uq_uop_two.is_mem || uq_push && uq_uop.is_mem)
	  begin
	     n_mem_uq_tail_ptr = r_mem_uq_tail_ptr + 'd1;
	     n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr + 'd1;
	  end
	
	if(t_pop_mem_uq)
	  begin
	     n_mem_uq_head_ptr = r_mem_uq_head_ptr + 'd1;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mq_wait <= 'd0;
	     r_uq_wait <= 'd0;
	  end
	else if(restart_complete)
	  begin
	     r_mq_wait <= 'd0;
	     r_uq_wait <= 'd0;
	  end
	else
	  begin
	     //mem port
	     if(t_push_two_mem)
	       begin
		  r_mq_wait[uq_uop_two.rob_ptr] <= 1'b1;
		  r_mq_wait[uq_uop.rob_ptr] <= 1'b1;
		  
		  //$display("uop with rob ptr %d, fetch cycle %d goes to mem port at cycle %d", uq_uop.rob_ptr, uq_uop.fetch_cycle, r_cycle);
		  //$display("uop with rob ptr %d, fetch cycle %d goes to mem port at cycle %d", uq_uop_two.rob_ptr, uq_uop_two.fetch_cycle, r_cycle);		  
	       end
	     else if(t_push_one_mem)
	       begin
		  r_mq_wait[uq_uop.is_mem ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1;
		  
		  //if(uq_uop.is_mem) $display("uop with rob ptr %d, fetch cycle %d goes to mem port at cycle %d", uq_uop.rob_ptr, uq_uop.fetch_cycle, r_cycle);
		  //else $display("uop with rob ptr %d, fetch cycle %d goes to mem port at cycle %d", uq_uop_two.rob_ptr, uq_uop_two.fetch_cycle, r_cycle);
	       end
	     /* r_mq_wait = "back in the LSU; will not complete if the machine
	      * flushes now" (t_clr_mask drops its ROB inflight bit).  cleared at
	      * the address issue and by the l1d's answer; set again only by an
	      * LSU-owned block (it is re-picked).  a cache-owned block stays in
	      * the l1d and is answered (r9999 exec.sv) */
	     if(t_mem_issue_addr)
	       begin
		  r_mq_wait[t_picked_mem_uop.rob_ptr] <= 1'b0;
	       end
	     if(mem_rsp_valid)
	       begin
		  r_mq_wait[mem_rsp_rob_ptr] <= 1'b0;
	       end
	     if(mem_blk_valid && mem_blk_code[2])
	       begin
		  r_mq_wait[mem_rsp_rob_ptr] <= 1'b1;
	       end
	     //int port
	     if(t_push_two_int)
	       begin
		  r_uq_wait[uq_uop.rob_ptr] <= 1'b1;
		  r_uq_wait[uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     else if(t_push_one_int)
	       begin
		  r_uq_wait[uq_uop.is_int ? uq_uop.rob_ptr : uq_uop_two.rob_ptr] <= 1'b1; 
	       end
	     
	     if(r_start_int)
	       begin
		  r_uq_wait[int_uop.rob_ptr] <= 1'b0;
	       end

	  end // else: !if(reset)
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_push_two_mem)
	  begin
	     //$display("cycle %d : pushing mem ops for rob slots %d & %d", r_cycle, uq_uop_two.rob_ptr, uq_uop.rob_ptr);
	     r_mem_uq[r_mem_uq_next_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= uq_uop_two;
	     r_mem_uq[r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= uq_uop;
	  end
	else if(t_push_one_mem)
	  begin
	     //$display("cycle %d : pushing mem ops for rob slots %d", r_cycle, uq_uop.rob_ptr);
	     r_mem_uq[r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]] <= uq_uop.is_mem ? uq_uop : uq_uop_two;
	  end	
     end // always_ff@ (posedge clk)



   always_comb
     begin
	t_uq_even_rdata = r_uq_even[r_uq_even_raddr];
	t_uq_odd_rdata = r_uq_odd[r_uq_odd_raddr];
	t_uq = r_uq_head_ptr[0] ? t_uq_odd_rdata : t_uq_even_rdata;
	t_uq2 = r_uq_head_ptr[0] ? t_uq_even_rdata : t_uq_odd_rdata;
     end

   wire w_alu_sched_avail = ((&r_alu_sched_valid) == 1'b0) & (t_flash_clear == 1'b0);
`ifdef SECOND_EXEC_PORT   
   wire	w_alu_sched_avail2 = ((&r_alu_sched_valid2) == 1'b0) & (t_flash_clear == 1'b0);
`else
   wire	w_alu_sched_avail2 = 1'b0;
`endif
   
   wire	w_uop1_on_sched1 = w_alu_sched_avail & (t_uq_empty==1'b0);
   wire	w_uop1_on_sched2 = w_alu_sched_avail2 & (t_uq_empty==1'b0) & t_uq.is_cheap_int;

   // always_ff@(negedge clk)
   //   begin
   // 	if(w_pop_uq & (w_sched_two_uops == 1'b0))
   // 	  begin
   // 	     $display("cycle %d : uop1 on sched1 = %b, uop1 on sched 2 = %b, cheap %b, pc %x", 
   // 		      r_cycle, w_uop1_on_sched1, w_uop1_on_sched2, t_uq.is_cheap_int, t_uq.pc);
   // 	  end
   //   end
   
   wire w_sched_two_uops = w_alu_sched_avail & 
	w_alu_sched_avail2 & 
	(t_uq_empty==1'b0) & (t_uq_next_empty == 1'b0) &
	(t_uq.is_cheap_int | t_uq2.is_cheap_int);

   assign w_pop_uq = w_sched_two_uops | w_uop1_on_sched2 | w_uop1_on_sched1;
   assign w_pop_uq2 = w_sched_two_uops;
   assign w_alloc_uq = w_sched_two_uops  | ((w_sched_two_uops==1'b0) & (w_uop1_on_sched2 ==1'b0) & w_uop1_on_sched1);
   assign w_alloc_uq2 = w_sched_two_uops | ((w_sched_two_uops==1'b0) & w_uop1_on_sched2);
   assign w_uq_swizzle = (w_sched_two_uops & (t_uq.is_cheap_int) & (!t_uq2.is_cheap_int)) | ((w_sched_two_uops==1'b0) & w_uop1_on_sched2);
   
   
   always_comb
     begin
	n_uq_head_ptr = r_uq_head_ptr;
	n_uq_tail_ptr = r_uq_tail_ptr;
	n_uq_next_head_ptr = r_uq_next_head_ptr;
	n_uq_next_tail_ptr = r_uq_next_tail_ptr;
	
	
	t_uq_empty = (r_uq_head_ptr == r_uq_tail_ptr);
	t_uq_next_empty = (r_uq_next_head_ptr == r_uq_tail_ptr);
	
	t_uq_full = (r_uq_head_ptr != r_uq_tail_ptr) && 
		    (r_uq_head_ptr[`LG_UQ_ENTRIES-1:0] == r_uq_tail_ptr[`LG_UQ_ENTRIES-1:0]);

	t_uq_next_full = (r_uq_head_ptr != r_uq_next_tail_ptr) && 
			 (r_uq_head_ptr[`LG_UQ_ENTRIES-1:0] == r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:0]);

	t_push_two_int = uq_push && uq_push_two && uq_uop.is_int && uq_uop_two.is_int;
	t_push_one_int = ((uq_push && uq_uop.is_int) || (uq_push_two && uq_uop_two.is_int)) && !t_push_two_int;



	uq  = w_uq_swizzle ? t_uq2 : t_uq;
	uq2 = w_uq_swizzle ? t_uq : t_uq2;
	

	
	if(t_push_two_int)
	  begin	     
	     n_uq_tail_ptr = r_uq_tail_ptr + 'd2;
	     n_uq_next_tail_ptr = r_uq_next_tail_ptr + 'd2;
	  end
	else if(uq_push_two && uq_uop_two.is_int || uq_push && uq_uop.is_int)
	  begin	     
	     n_uq_tail_ptr = r_uq_tail_ptr + 'd1;
	     n_uq_next_tail_ptr = r_uq_next_tail_ptr + 'd1;
	  end

	if(w_pop_uq2)
	  begin
	     n_uq_next_head_ptr = r_uq_next_head_ptr + 'd2;
	     n_uq_head_ptr = r_uq_head_ptr + 'd2;
	  end
	else if(w_pop_uq)
	  begin
	     n_uq_head_ptr = r_uq_head_ptr + 'd1;
	     n_uq_next_head_ptr = r_uq_next_head_ptr + 'd1;	     
	  end
     end // always_comb

   /* bank write ports: a push-two writes uq_uop at tail and uq_uop_two at
    * tail+1; a push-one writes whichever of the two is the int op at tail */
   always_comb
     begin
	t_uq_even_waddr = r_uq_tail_ptr[0] ? r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_tail_ptr[`LG_UQ_ENTRIES-1:1];
	t_uq_odd_waddr = r_uq_tail_ptr[0] ? r_uq_tail_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_next_tail_ptr[`LG_UQ_ENTRIES-1:1];
	t_uq_even_we = t_push_two_int | (t_push_one_int & !r_uq_tail_ptr[0]);
	t_uq_odd_we = t_push_two_int | (t_push_one_int & r_uq_tail_ptr[0]);
	t_uq_even_wdata = ((t_push_two_int & r_uq_tail_ptr[0]) | (t_push_one_int & !uq_uop.is_int)) ? uq_uop_two : uq_uop;
	t_uq_odd_wdata = ((t_push_two_int & !r_uq_tail_ptr[0]) | (t_push_one_int & !uq_uop.is_int)) ? uq_uop_two : uq_uop;
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_uq_even_we)
	  begin
	     r_uq_even[t_uq_even_waddr] <= t_uq_even_wdata;
	  end
	if(t_uq_odd_we)
	  begin
	     r_uq_odd[t_uq_odd_waddr] <= t_uq_odd_wdata;
	  end
     end // always_ff@ (posedge clk)

   /* bank read addresses are registered from the next head pointers so the
    * LUTRAM address comes straight from a flop (no parity mux in front) */
   always_ff@(posedge clk)
     begin
	if(reset | t_flash_clear)
	  begin
	     r_uq_even_raddr <= 'd0;
	     r_uq_odd_raddr <= 'd0;
	  end
	else
	  begin
	     r_uq_even_raddr <= n_uq_head_ptr[0] ? n_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1] : n_uq_head_ptr[`LG_UQ_ENTRIES-1:1];
	     r_uq_odd_raddr <= n_uq_head_ptr[0] ? n_uq_head_ptr[`LG_UQ_ENTRIES-1:1] : n_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1];
	  end
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	/* the build has no --assert, so check with $stop */
	if(!reset && ((r_uq_next_head_ptr != (r_uq_head_ptr + {{`LG_UQ_ENTRIES{1'b0}},1'b1})) ||
		      (r_uq_next_tail_ptr != (r_uq_tail_ptr + {{`LG_UQ_ENTRIES{1'b0}},1'b1})) ||
		      (r_uq_even_raddr != (r_uq_head_ptr[0] ? r_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_head_ptr[`LG_UQ_ENTRIES-1:1])) ||
		      (r_uq_odd_raddr != (r_uq_head_ptr[0] ? r_uq_head_ptr[`LG_UQ_ENTRIES-1:1] : r_uq_next_head_ptr[`LG_UQ_ENTRIES-1:1]))))
	  begin
	     $display("UQ: bank read address out of step: head %d nhead %d tail %d ntail %d er %d or %d", r_uq_head_ptr, r_uq_next_head_ptr, r_uq_tail_ptr, r_uq_next_tail_ptr, r_uq_even_raddr, r_uq_odd_raddr);
	     $stop;
	  end
     end
`endif
   
   logic [63:0]        r_cycle, r_retired_insns, r_branches, r_branch_faults, r_indirect_branch_faults;

   logic [63:0]	       r_mtime;
   logic [63:0]	       r_mtimecmp;
   wire		       w_mtip = r_mtime >= r_mtimecmp;
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mtimecmp <= 64'd0;
	  end
	else if(mtimecmp_val)
	  begin
	     //$display("setting timecmp to %d", mtimecmp);
	     r_mtimecmp <= mtimecmp;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;
	r_branches <= reset ? 'd0 : branch_valid ? (r_branches + 'd1) : r_branches;
	r_branch_faults <= reset ? 'd0 : branch_fault ? (r_branch_faults + 'd1) : r_branch_faults;
	r_indirect_branch_faults <= reset ? 'd0 : (branch_fault & branch_indirect) ? (r_indirect_branch_faults + 'd1) : r_indirect_branch_faults;
     end
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_retired_insns <= 'd0;
	  end
	else if(retire_two)
	  begin
	     r_retired_insns <= r_retired_insns + 'd2;
	  end
	else if(retire) 
	  begin
	     r_retired_insns <= r_retired_insns + 'd1;
	  end
     end // always_ff@ (posedge clk)


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_wb_bitvec <= 'd0;
	  end
	else
	  begin
	     r_wb_bitvec <= n_wb_bitvec;
	  end
     end // always_ff@ (posedge clk)


   always_comb
     begin
	for(integer i = (`MAX_LAT-1); i > -1; i = i-1)
	  begin
	     n_wb_bitvec[i] = r_wb_bitvec[i+1];	     
	  end
	
	/* the top bit : a multiply is the longest op that reserves a slot */
	n_wb_bitvec[`MUL_LAT] = t_start_mul&r_start_int;
     end // always_comb

   
   always_comb
     begin
	t_srcA = r_fwd_int_srcA ? r_int_result :
		 r_fwd_int2_srcA ? r_int_result2 :
		 r_fwd_mem_srcA ? r_mem_result :
		 r_fwd_mul_srcA ? r_mul_result :
		 w_srcA;
	
	t_srcB = r_fwd_int_srcB ? r_int_result :
		 r_fwd_int2_srcB ? r_int_result2 :		 
		 r_fwd_mem_srcB ? r_mem_result :
		 r_fwd_mul_srcB ? r_mul_result :		 
		 w_srcB;

	t_srcA_2 = r_fwd_int_srcA2 ? r_int_result :
		   r_fwd_int2_srcA2 ? r_int_result2 :
		   r_fwd_mem_srcA2 ? r_mem_result :
		   r_fwd_mul_srcA2 ? r_mul_result :		   
		   w_srcA_2;

	t_srcB_2 = r_fwd_int_srcB2 ? r_int_result :
		   r_fwd_int2_srcB2 ? r_int_result2 :
		   r_fwd_mem_srcB2 ? r_mem_result :
		   r_fwd_mul_srcB2 ? r_mul_result :		   		   
		   w_srcB_2;
	
	
	t_mem_srcA = r_fwd_int_mem_srcA ? r_int_result :
		     r_fwd_mem_mem_srcA ? r_mem_result :
		     r_fwd_int2_mem_srcA ? r_int_result2 :
		     w_mem_srcA;

	t_mem_srcB = r_fwd_int_mem_srcB ? r_int_result :
		     r_fwd_mem_mem_srcB ? r_mem_result :
		     r_fwd_int2_mem_srcB ? r_int_result2 :
		     w_mem_srcB;
     end // always_comb

   /* predicate bit for cracked cmov : the low uop writes it alongside
    * its register-file write, the high uop consumes it.  cmov uops are
    * not marked cheap so only pipe 0 executes them - the bit rides
    * only the pipe 0 result path and the int bank of the prf. */
   logic [(N_INT_PRF_ENTRIES/2)-1:0] r_cmov_pred;
   logic			     r_int_pred;
   /* alpha cmov condition codes, from decode's imm[2:0] :
    * 0=eq 1=ne 2=lt 3=ge 4=le 5=gt 6=lbs 7=lbc */
   function logic alpha_cmov_cond(logic [2:0] c, logic [63:0] v);
      logic x;
      x = 1'b0;
      case(c)
	3'd0:
	  begin
	     x = (v == 'd0);
	  end
	3'd1:
	  begin
	     x = (v != 'd0);
	  end
	3'd2:
	  begin
	     x = v[63];
	  end
	3'd3:
	  begin
	     x = !v[63];
	  end
	3'd4:
	  begin
	     x = v[63] | (v == 'd0);
	  end
	3'd5:
	  begin
	     x = !v[63] & (v != 'd0);
	  end
	3'd6:
	  begin
	     x = v[0];
	  end
	3'd7:
	  begin
	     x = !v[0];
	  end
	default:
	  begin
	     x = 1'b0;
	  end
      endcase // case (c)
      return x;
   endfunction // alpha_cmov_cond

   wire	w_int_uop_is_cmov_lo = (int_uop.op == CMOV_LO);
   wire	w_cmov_pred = alpha_cmov_cond(int_uop.imm[2:0], t_srcA);
   wire	w_cmov_hi_pred = r_fwd_int_srcA ? r_int_pred :
	r_cmov_pred[int_uop.srcA[`LG_PRF_ENTRIES-2:0]];

   always_ff@(posedge clk)
     begin
	r_int_pred <= w_cmov_pred;
	if(r_start_int & t_wr_int_prf & w_int_uop_is_cmov_lo)
	  begin
	     r_cmov_pred[int_uop.dst[`LG_PRF_ENTRIES-2:0]] <= w_cmov_pred;
	  end
     end // always_ff

   /* alpha reg-or-lit8 operand B : decode clears srcB_valid for the
    * literal form and parks the literal in rvimm */
   wire [63:0]	w_opB = int_uop.srcB_valid ? t_srcB : r_int_rvimm;
   wire [63:0]	w_opB_2 = int_uop2.srcB_valid ? t_srcB_2 : r_int2_rvimm;

   wire [63:0]	w_zapper_out;
   alpha_zapper zap0
     (
      .op(int_uop.op),
      .a(t_srcA),
      .b(w_opB),
      .y(w_zapper_out)
      );


   find_first_set#(`LG_INT_SCHED0_ENTRIES) ffs_int_sched_alloc( .in(~r_alu_sched_valid),
							      .y(t_alu_sched_alloc_ptr));
   
   find_first_set#(`LG_INT_SCHED0_ENTRIES) ffs_int_sched_select( .in(w_alu_sched_oldest_ready),
								.y(t_alu_sched_select_ptr));

   find_first_set#(`LG_INT_SCHED1_ENTRIES) ffs_int_sched_alloc2( .in(~r_alu_sched_valid2),
								.y(t_alu_sched_alloc_ptr2));
   
   find_first_set#(`LG_INT_SCHED1_ENTRIES) ffs_int_sched_select2( .in(w_alu_sched_oldest_ready2),
								 .y(t_alu_sched_select_ptr2));
     
   always_comb
     begin
	t_alu_alloc_entry = 'd0;
	t_alu_select_entry = 'd0;
	if(w_alloc_uq)
	  begin
	     t_alu_alloc_entry[t_alu_sched_alloc_ptr[`LG_INT_SCHED0_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_alu_entry_rdy != 'd0)
	  begin
	     t_alu_select_entry[t_alu_sched_select_ptr[`LG_INT_SCHED0_ENTRIES-1:0]] = 1'b1;
	  end
     end // always_comb

   always_comb
     begin
	t_alu_alloc_entry2 = 'd0;
	t_alu_select_entry2 = 'd0;
	if(w_alloc_uq2)
	  begin
	     t_alu_alloc_entry2[t_alu_sched_alloc_ptr2[`LG_INT_SCHED1_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_alu_entry_rdy2 != 'd0)
	  begin
	     t_alu_select_entry2[t_alu_sched_select_ptr2[`LG_INT_SCHED1_ENTRIES-1:0]] = 1'b1;
	  end
     end // always_comb


   always_comb
     begin
	t_picked_uop = r_alu_sched_uops[t_alu_sched_select_ptr[`LG_INT_SCHED0_ENTRIES-1:0]];
     end

   always_comb
     begin
	t_picked_uop2 = r_alu_sched_uops2[t_alu_sched_select_ptr2[`LG_INT_SCHED1_ENTRIES-1:0]];
     end
   
   
   always_ff@(posedge clk)
     begin
	int_uop <= t_picked_uop;
     end
   
   always_ff@(posedge clk)
     begin
	r_start_int <= reset ? 1'b0 : ((t_alu_entry_rdy != 'd0) & !ds_done);
     end // always_comb
   
   always_ff@(posedge clk)
     begin
	int_uop2 <= t_picked_uop2;
     end

   /* Wide-immediate table (r9999 f939744, widened for alpha): the 64b pc,
    * the 64b rvimm (immediates and precomputed branch targets) and the 48b
    * jmp_imm (upper bits of the predicted indirect target) live in a
    * ROB-indexed LUTRAM instead of riding in every uop-queue and scheduler
    * entry.  Written when the uop is pushed to the issue queues; read with
    * each pipe's picked rob_ptr into r_int*_{pc,rvimm,jmp_imm}, which line up
    * with int_uop / int_uop2.  The two uops pushed in one cycle hold adjacent
    * ROB slots, so banking by rob_ptr[0] gives each bank one write port; the
    * pipes read independently (3 read ports = 3 LUTRAM copies, still far
    * below the flops).  uop_t is unchanged: synthesis drops the now-unread
    * bits from r_uq and the ALU schedulers. */
   localparam N_WIT_BANK = N_ROB_ENTRIES/2;
   localparam WIT_W = `M_WIDTH + `M_WIDTH + (`M_WIDTH-16);
   (* ram_style = "distributed" *) logic [WIT_W-1:0] r_wit_even[N_WIT_BANK];
   (* ram_style = "distributed" *) logic [WIT_W-1:0] r_wit_odd[N_WIT_BANK];
   logic t_wit_even_we, t_wit_odd_we, t_wit_even_two, t_wit_odd_two;
   uop_t t_wit_even_uop, t_wit_odd_uop;
   logic [`LG_ROB_ENTRIES-2:0] t_wit_raddr, t_wit_raddr2;
   logic [WIT_W-1:0] t_wit_rd, t_wit_rd2;

   always_comb
     begin
	t_wit_even_two = uq_push_two & !uq_uop_two.rob_ptr[0];
	t_wit_odd_two = uq_push_two & uq_uop_two.rob_ptr[0];
	t_wit_even_we = (uq_push & !uq_uop.rob_ptr[0]) | t_wit_even_two;
	t_wit_odd_we = (uq_push & uq_uop.rob_ptr[0]) | t_wit_odd_two;
	t_wit_even_uop = t_wit_even_two ? uq_uop_two : uq_uop;
	t_wit_odd_uop = t_wit_odd_two ? uq_uop_two : uq_uop;
	t_wit_raddr = t_picked_uop.rob_ptr[`LG_ROB_ENTRIES-1:1];
	t_wit_raddr2 = t_picked_uop2.rob_ptr[`LG_ROB_ENTRIES-1:1];
	t_wit_rd = t_picked_uop.rob_ptr[0] ? r_wit_odd[t_wit_raddr] : r_wit_even[t_wit_raddr];
	t_wit_rd2 = t_picked_uop2.rob_ptr[0] ? r_wit_odd[t_wit_raddr2] : r_wit_even[t_wit_raddr2];
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(t_wit_even_we)
	  begin
	     r_wit_even[t_wit_even_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= {t_wit_even_uop.pc, t_wit_even_uop.rvimm, t_wit_even_uop.jmp_imm};
	  end
	if(t_wit_odd_we)
	  begin
	     r_wit_odd[t_wit_odd_uop.rob_ptr[`LG_ROB_ENTRIES-1:1]] <= {t_wit_odd_uop.pc, t_wit_odd_uop.rvimm, t_wit_odd_uop.jmp_imm};
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	{r_int_pc, r_int_rvimm, r_int_jmp_imm} <= t_wit_rd;
	{r_int2_pc, r_int2_rvimm, r_int2_jmp_imm} <= t_wit_rd2;
     end // always_ff@ (posedge clk)

`ifdef VERILATOR
   always_ff@(posedge clk)
     begin
	if(!reset && uq_push && uq_push_two && (uq_uop.rob_ptr[0] == uq_uop_two.rob_ptr[0]))
	  begin
	     $display("WIT: two pushes to the same bank, rob_ptr %d and %d", uq_uop.rob_ptr, uq_uop_two.rob_ptr);
	     $stop;
	  end
	if(!reset && r_start_int && ((r_int_pc != int_uop.pc) || (r_int_rvimm != int_uop.rvimm) || (r_int_jmp_imm != int_uop.jmp_imm)))
	  begin
	     $display("WIT: pipe 0 table mismatch at rob_ptr %d: pc %x vs %x", int_uop.rob_ptr, r_int_pc, int_uop.pc);
	     $stop;
	  end
	if(!reset && r_start_int2 && ((r_int2_pc != int_uop2.pc) || (r_int2_rvimm != int_uop2.rvimm) || (r_int2_jmp_imm != int_uop2.jmp_imm)))
	  begin
	     $display("WIT: pipe 1 table mismatch at rob_ptr %d: pc %x vs %x", int_uop2.rob_ptr, r_int2_pc, int_uop2.pc);
	     $stop;
	  end
     end // always_ff@ (posedge clk)
`endif
   
   always_ff@(posedge clk)
     begin
	r_start_int2 <= reset ? 1'b0 : ((t_alu_entry_rdy2 != 'd0) & !ds_done);
     end
  
   

 
   always_comb
     begin
	//allocation forwarding
	t_alu_alloc_srcA_match = uq.srcA_valid && (
						   (mem_rsp_dst_valid & (mem_rsp_dst_ptr == uq.srcA)) ||
						   (t_mul_complete && (w_mul_prf_ptr == uq.srcA)) ||
						   (r_start_int2 && t_wr_int_prf2 && (int_uop2.dst == uq.srcA)) ||
						   (r_start_int && t_wr_int_prf & (int_uop.dst == uq.srcA))
						   );
	t_alu_alloc_srcB_match = uq.srcB_valid && (
						   (mem_rsp_dst_valid & (mem_rsp_dst_ptr == uq.srcB)) ||
						   (t_mul_complete && (w_mul_prf_ptr == uq.srcB)) ||						   
						   (r_start_int2 && t_wr_int_prf2 && (int_uop2.dst == uq.srcB)) ||
						   (r_start_int && t_wr_int_prf & (int_uop.dst == uq.srcB))
						   );
	
	t_alu_alloc_srcA_match2 = uq2.srcA_valid && (
						     (mem_rsp_dst_valid & (mem_rsp_dst_ptr == uq2.srcA)) ||
						     (t_mul_complete && (w_mul_prf_ptr == uq2.srcA)) ||
						     (r_start_int2 && t_wr_int_prf2 && (int_uop2.dst == uq2.srcA)) ||
						     (r_start_int && t_wr_int_prf & (int_uop.dst == uq2.srcA))
						     );
	t_alu_alloc_srcB_match2 = uq2.srcB_valid && (
						     (mem_rsp_dst_valid & (mem_rsp_dst_ptr == uq2.srcB)) ||
						     (t_mul_complete && (w_mul_prf_ptr == uq2.srcB)) ||						     
						     (r_start_int2 && t_wr_int_prf2 && (int_uop2.dst == uq2.srcB)) ||	
						     (r_start_int && t_wr_int_prf & (int_uop.dst == uq2.srcB))
						     );		
     end // always_comb
      
   
   always_comb
     begin
	t_alu_sched_mask_valid = r_alu_sched_valid & (~t_alu_select_entry);
	t_alu_sched_mask_valid2 = r_alu_sched_valid2 & (~t_alu_select_entry2);	
     end

   generate
      for(genvar i = 0; i < N_INT_SCHED0_ENTRIES; i=i+1)
	begin
	   assign w_alu_sched_oldest_ready[i] = t_alu_entry_rdy[i] & (~(|(t_alu_entry_rdy & r_alu_sched_matrix[i])));
	   always_ff@(posedge clk)
	     begin
		if(reset || t_flash_clear)
		  begin
		     r_alu_sched_matrix[i] <= 'd0;
		  end
		else if(t_alu_alloc_entry[i])
		  begin
		     r_alu_sched_matrix[i] <= t_alu_sched_mask_valid;
		  end
		else if(t_alu_entry_rdy != 'd0)
		  begin
		     r_alu_sched_matrix[i] <= r_alu_sched_matrix[i] & (~t_alu_select_entry);
		  end
	     end
	end // for (genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
   endgenerate

   generate
      for(genvar i = 0; i < N_INT_SCHED1_ENTRIES; i=i+1)
	begin
	   assign w_alu_sched_oldest_ready2[i] = t_alu_entry_rdy2[i] & (~(|(t_alu_entry_rdy2 & r_alu_sched_matrix2[i])));
	   always_ff@(posedge clk)
	     begin
		if(reset || t_flash_clear)
		  begin
		     r_alu_sched_matrix2[i] <= 'd0;
		  end
		else if(t_alu_alloc_entry2[i])
		  begin
		     r_alu_sched_matrix2[i] <= t_alu_sched_mask_valid2;
		     
		  end
		else if(t_alu_entry_rdy2 != 'd0)
		  begin
		     r_alu_sched_matrix2[i] <= r_alu_sched_matrix2[i] & (~t_alu_select_entry2);
		  end
	     end
	end // for (genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
   endgenerate

`ifdef VERILATOR   
   always_ff@(negedge clk)
     begin
	if(|w_alu_sched_oldest_ready2)
	  begin
	     record_sched(32'd1);
	  end
	if(|w_alu_sched_oldest_ready)
	  begin
	     record_sched(32'd0);
	  end
	if(w_alloc_uq)
	  begin
	     record_sched_alloc(32'd0);
	  end
	if(w_alloc_uq2)
	  begin
	     record_sched_alloc(32'd1);
	  end
     end // always_ff@ (negedge clk)
`endif
   
   
   generate
      for(genvar i = 0; i < N_INT_SCHED0_ENTRIES; i=i+1)
	begin
	   always_comb
	     begin
		t_alu_srcA_match[i] = r_alu_sched_uops[i].srcA_valid & (
									 (mem_rsp_dst_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcA)) |
									 (t_mul_complete & (w_mul_prf_ptr == r_alu_sched_uops[i].srcA)) |
									 (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == r_alu_sched_uops[i].srcA)) |			 
									 (r_start_int & t_wr_int_prf & (int_uop.dst == r_alu_sched_uops[i].srcA))
									 );
		t_alu_srcB_match[i] = r_alu_sched_uops[i].srcB_valid & (
									 (mem_rsp_dst_valid & (mem_rsp_dst_ptr == r_alu_sched_uops[i].srcB)) |
									 (t_mul_complete & (w_mul_prf_ptr == r_alu_sched_uops[i].srcB)) |
									 (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == r_alu_sched_uops[i].srcB)) |
									 (r_start_int & t_wr_int_prf & (int_uop.dst == r_alu_sched_uops[i].srcB))
									 );
		
		t_alu_entry_rdy[i] = r_alu_sched_valid[i] &&
				     (uses_mul(r_alu_sched_uops[i].op) | !r_wb_bitvec[1])
				     ? (
					(t_alu_srcA_match[i] |r_alu_srcA_rdy[i]) & 
					(t_alu_srcB_match[i] |r_alu_srcB_rdy[i]) &
					/* r9999 oldest_first : only at the ROB head (hw_mfpr;
					 * never on sched1, not cheap), and one cycle after the
					 * DTB fill ring has drained : at the head nothing older
					 * is in flight and nothing younger is allocated, so the
					 * only ring writes left are retired ones still
					 * committing -- an IPR read sees every older write */
					(!r_alu_sched_uops[i].oldest_first ||
					 (head_of_rob_ptr_valid &&
					  (r_alu_sched_uops[i].rob_ptr == head_of_rob_ptr) &&
					  !retire_iprw_valid && !r_iprw_commit_d))
					 ) : 1'b0;
	     end // always_comb
	   
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alu_srcA_rdy[i] <= 1'b0;
		     r_alu_srcB_rdy[i] <= 1'b0;
		  end
		else
		  begin
		     if(t_alu_alloc_entry[i])
		       begin //allocating to this entry
			  r_alu_srcA_rdy[i] <= uq.srcA_valid ? (!r_prf_inflight[uq.srcA] | t_alu_alloc_srcA_match) : 1'b1;
			  r_alu_srcB_rdy[i] <= uq.srcB_valid ? (!r_prf_inflight[uq.srcB] | t_alu_alloc_srcB_match) : 1'b1;
		       end
		     else if(t_alu_select_entry[i])
		       begin
			  r_alu_srcA_rdy[i] <= 1'b0;
			  r_alu_srcB_rdy[i] <= 1'b0;
		       end
		     else if(r_alu_sched_valid[i])
		       begin
			  r_alu_srcA_rdy[i] <= r_alu_srcA_rdy[i] | t_alu_srcA_match[i];
			  r_alu_srcB_rdy[i] <= r_alu_srcB_rdy[i] | t_alu_srcB_match[i];
		       end // else: !if(t_pop_uq&&(t_alu_sched_alloc_ptr == i))
		     
		  end // else: !if(reset)
	     end // always_ff@ (posedge clk)
	end // for (genvar i = 0; i < LG_INT_SCHED_ENTRIES; i=i+1)
   endgenerate


   generate
      for(genvar i = 0; i < N_INT_SCHED1_ENTRIES; i=i+1)
	begin
	   always_comb
	     begin
		t_alu_srcA_match2[i] = r_alu_sched_uops2[i].srcA_valid && (
									   (mem_rsp_dst_valid & (mem_rsp_dst_ptr == r_alu_sched_uops2[i].srcA)) ||
									   (t_mul_complete && (w_mul_prf_ptr == r_alu_sched_uops2[i].srcA)) ||
									   (r_start_int2 && t_wr_int_prf2 & (int_uop2.dst == r_alu_sched_uops2[i].srcA)) ||			 
									   (r_start_int && t_wr_int_prf & (int_uop.dst == r_alu_sched_uops2[i].srcA))
									   );
		
		t_alu_srcB_match2[i] = r_alu_sched_uops2[i].srcB_valid && (
									   (mem_rsp_dst_valid & (mem_rsp_dst_ptr == r_alu_sched_uops2[i].srcB)) ||
									   (t_mul_complete && (w_mul_prf_ptr == r_alu_sched_uops2[i].srcB)) ||
									   (r_start_int2 && t_wr_int_prf2 & (int_uop2.dst == r_alu_sched_uops2[i].srcB)) ||
									   (r_start_int && t_wr_int_prf & (int_uop.dst == r_alu_sched_uops2[i].srcB))
									   );
		
		/* completes next cycle on complete_bundle_2, the FP pipe's port */
		t_alu_entry_rdy2[i] = (r_alu_sched_valid2[i] & !r_fp_wb_bitvec[1])
				      ? (
					 (t_alu_srcA_match2[i] |r_alu_srcA_rdy2[i]) & 
					 (t_alu_srcB_match2[i] |r_alu_srcB_rdy2[i]) 
					 ) : 1'b0;
	     end // always_comb
	   
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_alu_srcA_rdy2[i] <= 1'b0;
		     r_alu_srcB_rdy2[i] <= 1'b0;
		  end
		else
		  begin
		     if(t_alu_alloc_entry2[i])
		       begin //allocating to this entry
			  r_alu_srcA_rdy2[i] <= uq2.srcA_valid ? (!r_prf_inflight[uq2.srcA] | t_alu_alloc_srcA_match2) : 1'b1;
			  r_alu_srcB_rdy2[i] <= uq2.srcB_valid ? (!r_prf_inflight[uq2.srcB] | t_alu_alloc_srcB_match2) : 1'b1;
		       end
		     else if(t_alu_select_entry2[i])
		       begin
			  r_alu_srcA_rdy2[i] <= 1'b0;
			  r_alu_srcB_rdy2[i] <= 1'b0;
		       end
		     else if(r_alu_sched_valid2[i])
		       begin
			  r_alu_srcA_rdy2[i] <= r_alu_srcA_rdy2[i] | t_alu_srcA_match2[i];
			  r_alu_srcB_rdy2[i] <= r_alu_srcB_rdy2[i] | t_alu_srcB_match2[i];
		       end // else: !if(t_pop_uq&&(t_alu_sched_alloc_ptr == i))
		     
		  end // else: !if(reset)
	     end // always_ff@ (posedge clk)
	end // for (genvar i = 0; i < LG_INT_SCHED_ENTRIES; i=i+1)
   endgenerate
   
   

   logic t_left_shift2, t_signed_shift2,t_circular_shift2;
   wire [63:0] w_shifter_out2;
   logic [5:0] t_shift_amt2;   
   wire [63:0] w_pc2_4;

   wire [63:0] w_shift2_srcA = t_srcA_2;
   
   shift_right #(.LG_W(6))
   s1(.is_left(t_left_shift2), 
      .is_signed(t_signed_shift2),
      .is_circular(t_circular_shift2),
      .data(w_shift2_srcA), 
      .distance(t_shift_amt2), 
      .y(w_shifter_out2));

   
   
  

   mwidth_add npc_2 (.A(r_int2_pc), .B(64'd4), .Y(w_pc2_4));
 
   logic  t_sub2, t_addi_2;
   wire [31:0] w_s_sub32, w_c_sub32;

   logic       t_sub, t_addi;


   csa #(.N(32)) csa0 (.a(t_srcA[31:0]), 
		       .b( (t_addi ? r_int_rvimm[31:0] : (t_sub ? ~t_srcB[31:0] : t_srcB[31:0]))), 
		       .cin(t_sub ? 32'd1 : 32'd0), 
		       .s(w_s_sub32), 
		       .cout(w_c_sub32) );
   

   wire [63:0] w_as64_, w_as64_2_;

   wire [63:0] w_srcA_shl = 
	       (int_uop.op == SH2ADD) ? {t_srcA[61:0], 2'b0} :
	       (int_uop.op == SH3ADD) ? {t_srcA[60:0], 3'b0} :
	       (int_uop.op == S4ADDL) ? {t_srcA[61:0], 2'b0} :
	       (int_uop.op == S4SUBL) ? {t_srcA[61:0], 2'b0} :
	       (int_uop.op == S4SUBQ) ? {t_srcA[61:0], 2'b0} :
	       (int_uop.op == S8ADDL) ? {t_srcA[60:0], 3'b0} :
	       (int_uop.op == S8SUBL) ? {t_srcA[60:0], 3'b0} :
	       (int_uop.op == S8SUBQ) ? {t_srcA[60:0], 3'b0} :
	       t_srcA;

   wire [63:0] w_srcA_shl_2 = 
	       (int_uop2.op == SH2ADD) ? {t_srcA_2[61:0], 2'b0} :
	       (int_uop2.op == SH3ADD) ? {t_srcA_2[60:0], 3'b0} :
	       (int_uop2.op == S4ADDL) ? {t_srcA_2[61:0], 2'b0} :
	       (int_uop2.op == S4SUBL) ? {t_srcA_2[61:0], 2'b0} :
	       (int_uop2.op == S4SUBQ) ? {t_srcA_2[61:0], 2'b0} :
	       (int_uop2.op == S8ADDL) ? {t_srcA_2[60:0], 3'b0} :
	       (int_uop2.op == S8SUBL) ? {t_srcA_2[60:0], 3'b0} :
	       (int_uop2.op == S8SUBQ) ? {t_srcA_2[60:0], 3'b0} :
	       t_srcA_2;

   
   addsub #(.W(64)) as0 
     (
      .A(w_srcA_shl), 
      .B(t_addi ? r_int_rvimm : w_opB), 
      .is_sub(t_sub), 
      .Y(w_as64_)
      );
   
   addsub #(.W(64)) as1
     (
      .A(w_srcA_shl_2), 
      .B(t_addi_2 ? r_int2_rvimm : w_opB_2), 
      .is_sub(t_sub2), 
      .Y(w_as64_2_)
      );

   wire [63:0] w_as64_sext = {{32{w_as64_[31]}}, w_as64_[31:0]};
   wire [63:0] w_as64 = mode64 ? w_as64_ : w_as64_sext;
   /* addl/v subl/v addq/v subq/v (port 1) : signed overflow of the longword
    * (bit 31) or quadword (bit 63) sum / difference */
   wire        w_ovf_s31 = (t_sub ? (t_srcA[31] ^ w_opB[31]) : !(t_srcA[31] ^ w_opB[31])) & (t_srcA[31] ^ w_as64_[31]);
   wire        w_ovf_s63 = (t_sub ? (t_srcA[63] ^ w_opB[63]) : !(t_srcA[63] ^ w_opB[63])) & (t_srcA[63] ^ w_as64_[63]);
   wire        w_alu_iov = int_uop.ovf_trap &
			   (((int_uop.op == ADDW) | (int_uop.op == SUBW)) ? w_ovf_s31 :
			    ((int_uop.op == ADDU) | (int_uop.op == SUBU)) ? w_ovf_s63 :
			    1'b0);
   
   wire [63:0] w_as64_2_sext = {{32{w_as64_2_[31]}}, w_as64_2_[31:0]};
   wire [63:0] w_as64_2 = mode64 ? w_as64_2_ : w_as64_2_sext;
   
   
   wire [`M_WIDTH-1:0] w_indirect_target2;
   mwidth_add itgt (.A(t_srcA_2), .B(r_int2_rvimm), .Y(w_indirect_target2));

   wire [63:0] w_fe_indirect_target2 = {r_int2_jmp_imm,int_uop2.imm};
   
   wire	       w_mispredicted_indirect2 = w_indirect_target2 != w_fe_indirect_target2;
   
   wire	       w_signed_A_lt_B_2 = $signed(t_srcA_2) < $signed(w_opB_2);
   wire	       w_A_lt_B_2 = t_srcA_2 < w_opB_2;   

   
   always_comb
     begin
	t_call2 = 1'b0;
	t_sub2 = 1'b0;
	t_addi_2 = 1'b0;
	t_take_br2 = 1'b0;
	t_mispred_br2= 1'b0;
	t_pc_2 = r_int2_pc;
	t_left_shift2 = 1'b0;
	t_signed_shift2 = 1'b0;
	t_circular_shift2 = 1'b0;
	t_shift_amt2 = 'd0;
	t_alu_valid2 = 1'b0;
	t_result2 = 'd0;
	t_wr_int_prf2 = 1'b0;
`ifdef SECOND_EXEC_PORT	
	case(int_uop2.op)
`ifdef TWO_SRC_CHEAP	  
`endif
	  JAL:
	    begin
	       t_take_br2 = 1'b1;
	       t_mispred_br2 = int_uop2.br_pred != 1'b1;
	       t_pc_2 = r_int2_rvimm;
	       t_result2 = w_pc2_4;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	       t_call2 = 1'b1;
	    end
	  JALR:
	    begin
	       t_take_br2 = 1'b1;
	       t_mispred_br2 = w_mispredicted_indirect2;	       
	       t_pc_2 = w_indirect_target2;
	       t_alu_valid2 = 1'b1;
	       t_result2 = w_pc2_4;
	       t_wr_int_prf2 = 1'b1;
	       t_call2 = 1'b1;	       
	    end
	  JR:
	    begin
	       t_take_br2 = 1'b1;
	       t_mispred_br2 = w_mispredicted_indirect2;	       
	       t_pc_2 = w_indirect_target2;
	       t_alu_valid2 = 1'b1;
	    end
	  RET:
	    begin
	       t_take_br2 = 1'b1;
	       t_mispred_br2 = w_mispredicted_indirect2;	       
	       t_pc_2 = w_indirect_target2;
	       t_alu_valid2 = 1'b1;
	    end	  
	  BEQZ:
	    begin
	       t_take_br2 = (t_srcA_2 == 'd0);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  BNEZ:
	    begin
	       t_take_br2 = (t_srcA_2 != 'd0);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  BLTZ:
	    begin
	       t_take_br2 = t_srcA_2[63];
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  BGEZ:
	    begin
	       t_take_br2 = !t_srcA_2[63];
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  BLEZ:
	    begin
	       t_take_br2 = t_srcA_2[63] | (t_srcA_2 == 'd0);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  BGTZ:
	    begin
	       t_take_br2 = !t_srcA_2[63] & (t_srcA_2 != 'd0);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  BLBC:
	    begin
	       t_take_br2 = !t_srcA_2[0];
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  BLBS:
	    begin
	       t_take_br2 = t_srcA_2[0];
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  CMPEQ:
	    begin
	       t_result2 = {63'd0, t_srcA_2 == w_opB_2};
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  CMPLE:
	    begin
	       t_result2 = {63'd0, $signed(t_srcA_2) <= $signed(w_opB_2)};
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  CMPULE:
	    begin
	       t_result2 = {63'd0, t_srcA_2 <= w_opB_2};
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  S4ADDL:
	    begin
	       t_result2 = w_as64_2_sext;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  S8ADDL:
	    begin
	       t_result2 = w_as64_2_sext;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  S4SUBL:
	    begin
	       t_sub2 = 1'b1;
	       t_result2 = w_as64_2_sext;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  S8SUBL:
	    begin
	       t_sub2 = 1'b1;
	       t_result2 = w_as64_2_sext;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  S4SUBQ:
	    begin
	       t_sub2 = 1'b1;
	       t_result2 = w_as64_2;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  S8SUBQ:
	    begin
	       t_sub2 = 1'b1;
	       t_result2 = w_as64_2;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
	  ADDI:
	    begin
	       t_addi_2 = 1'b1;
	       t_result2 = w_as64_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
`ifdef TWO_SRC_CHEAP
	  ADDU:
	    begin
	       t_result2 = w_as64_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  SH2ADD:
	    begin
	       t_result2 = w_as64_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  SH3ADD:
	    begin
	       t_result2 = w_as64_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  ADDW:
	    begin
	       t_result2 = w_as64_2_sext;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  SLT:
	    begin
	       t_result2 = {w_zf, w_signed_A_lt_B_2};
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  SLTU:
	    begin
	       t_result2 = {w_zf, w_A_lt_B_2};
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
`endif
`ifdef TWO_SRC_CHEAP
	  SUBU:
	    begin
	       t_sub2 = 1'b1;
	       t_result2 = w_as64_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  SUBW:
	    begin
	       t_sub2 = 1'b1;
	       t_result2 = w_as64_2_sext;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
`endif
	  ANDI:
	    begin
	       t_result2 = r_int2_rvimm & t_srcA_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
`ifdef TWO_SRC_CHEAP			 	  
	  AND:
	    begin
	       t_result2 = t_srcA_2 & w_opB_2;	       
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  ANDN:
	    begin
	       t_result2 = t_srcA_2 & (~w_opB_2);	       
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  OR:
	    begin
	       t_result2 = t_srcA_2 | w_opB_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  ORN:
	    begin
	       t_result2 = t_srcA_2 | (~w_opB_2);
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end	  
	  XOR:
	    begin
	       t_result2 = t_srcA_2 ^ w_opB_2;
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  XNOR:
	    begin
	       t_result2 = ~(t_srcA_2 ^ w_opB_2);
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end	  
	  SRL:
	    begin
	       t_shift_amt2 = {(mode64 ? w_opB_2[5] : 1'b0), w_opB_2[4:0]};	
	       t_result2 = w_shifter_out2;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
`endif
`ifdef TWO_SRC_CHEAP			 	  	  
	  SRA:
	    begin
	       t_signed_shift2 = 1'b1;
	       t_shift_amt2 = {(mode64 ? w_opB_2[5] : 1'b0), w_opB_2[4:0]};	       
	       t_result2 = w_shifter_out2;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
`endif
	  
`ifdef TWO_SRC_CHEAP			 	  	  
	  SLL:
	    begin
	       t_left_shift2 = 1'b1;
	       t_shift_amt2 = {(mode64 ? w_opB_2[5] : 1'b0), w_opB_2[4:0]};
	       t_result2 = w_shifter_out2;
	       t_wr_int_prf2 = 1'b1;
	       t_alu_valid2 = 1'b1;
	    end
`endif
	  SEXTB:
	    begin
	       t_result2 = { {56{t_srcA_2[7]}}, t_srcA_2[7:0] };
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  SEXTH:
	    begin
	       t_result2 = { {48{t_srcA_2[15]}}, t_srcA_2[15:0] };
	       t_alu_valid2 = 1'b1;
	       t_wr_int_prf2 = 1'b1;
	    end
	  default:
	    begin
	    end
	endcase // case (int_uop2.op)
	/* zero-register backstop (r9999 SSNOP/lw-zero class): a uop that
	 * renamed no destination keeps its ARCH dst number, which can be a
	 * live phys reg (r0 -> phys 31), so it must never write or forward */
	t_wr_int_prf2 = t_wr_int_prf2 & int_uop2.dst_valid;
`endif
     end

   
   
   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_alu_sched_valid <= 'd0;
	  end
	else
	  begin
	     if(w_alloc_uq)
	       begin
		  r_alu_sched_valid[t_alu_sched_alloc_ptr[`LG_INT_SCHED0_ENTRIES-1:0]] <= 1'b1;
		  r_alu_sched_uops[t_alu_sched_alloc_ptr[`LG_INT_SCHED0_ENTRIES-1:0]] <= uq;
	       end
	     if(t_alu_entry_rdy != 'd0)
	       begin
		  r_alu_sched_valid[t_alu_sched_select_ptr[`LG_INT_SCHED0_ENTRIES-1:0]] <= 1'b0;
	       end
	  end // else: !if(reset)
     end // always_ff@ (posedge clk)


   always_ff@(posedge clk)
     begin
	if(reset || t_flash_clear)
	  begin
	     r_alu_sched_valid2 <= 'd0;
	  end
	else
	  begin
	     if(w_alloc_uq2)
	       begin
		  r_alu_sched_valid2[t_alu_sched_alloc_ptr2[`LG_INT_SCHED1_ENTRIES-1:0]] <= 1'b1;
		  r_alu_sched_uops2[t_alu_sched_alloc_ptr2[`LG_INT_SCHED1_ENTRIES-1:0]] <= uq2;
	       end
	     if(t_alu_entry_rdy2 != 'd0)
	       begin
		  r_alu_sched_valid2[t_alu_sched_select_ptr2[`LG_INT_SCHED1_ENTRIES-1:0]] <= 1'b0;
	       end
	  end // else: !if(reset)
     end // always_ff@ (posedge clk)
   
   
   wire [63:0] w_shift_src = t_srcA;
   
   
   shift_right #(.LG_W(`LG_M_WIDTH)) 
   s0(.is_left(t_left_shift), 
      .is_signed(t_signed_shift),
      .is_circular(t_circular_shift),
      .data(w_shift_src),
      .distance(t_shift_amt), 
      .y(w_shifter_out));

   // 	  begin
   // 		      t_srcA[31:0],
   // 	  end
   //   end
   
   
   always_ff@(posedge clk)
     begin
	r_mul_prf_ptr <= w_mul_prf_ptr;
	r_mul_complete <= reset ? 1'b0 : t_mul_complete;
     end


   always_ff@(negedge clk)
     begin
	if(t_mul_complete & (r_wb_bitvec[0] == 1'b0))
	  begin
	     $stop();
	  end
     end
   
   mul m
     (
      .clk(clk), 
      .reset(reset), 
      .is_signed(t_signed_mul),
      .is_high(int_uop.op == MULHU),
      .go(t_start_mul&r_start_int),
      .is_mulw(t_is_mulw),
      .is_v(int_uop.ovf_trap),
      .src_A(t_srcA),
      .src_B(w_opB),
      .rob_ptr_in(int_uop.rob_ptr),
      .prf_ptr_in(int_uop.dst),
      .y(t_mul_result),
      .iov(w_mul_iov),
      .complete(t_mul_complete),
      .rob_ptr_out(t_rob_ptr_out),
      .prf_ptr_val_out(),
      .prf_ptr_out(w_mul_prf_ptr)
      );
   
`ifdef VERILATOR   
   always_ff@(negedge clk)
     begin
	if(t_mul_complete & r_start_int & t_wr_int_prf)
	  $stop();
     end
`endif
   
	       
   assign divide_ready = w_fdiv_free;
   
   /* request FIFO between the AGU stage and the l1d (r9999 exec.sv) : the l1d
    * accepts in order and never holds an lsu_hold op at admission, so the LSU
    * only issues while the FIFO has room */
   localparam N_MQ_ENTRIES = 1 << `LG_MQ_ENTRIES;
   mem_req_t r_mem_q[N_MQ_ENTRIES-1:0];
   logic [`LG_MQ_ENTRIES:0] r_mq_head_ptr, n_mq_head_ptr;
   logic [`LG_MQ_ENTRIES:0] r_mq_tail_ptr, n_mq_tail_ptr;
   logic [`LG_MQ_ENTRIES:0] r_mq_next_tail_ptr, n_mq_next_tail_ptr;
   logic 		    mem_q_empty, mem_q_full, mem_q_next_full;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mq_head_ptr <= 'd0;
	     r_mq_tail_ptr <= 'd0;
	     r_mq_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_mq_head_ptr <= n_mq_head_ptr;
	     r_mq_tail_ptr <= n_mq_tail_ptr;
	     r_mq_next_tail_ptr <= n_mq_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk)
`ifdef ENABLE_L1D_SKID
   /* skid (r9999 dd0f734): bypass the FIFO when it is empty and a fresh AGU'd
    * request is ready this cycle -- drive t_mem_tail straight to the L1D (which
    * accepts combinationally and registers it into r_req2), saving the
    * enqueue->dequeue cycle.  Not accepted -> it is enqueued as usual. */
   wire w_skid_bypass = (r_mq_head_ptr == r_mq_tail_ptr) & r_mem_ready;
`endif
   always_comb
     begin
	n_mq_head_ptr = r_mq_head_ptr;
	n_mq_tail_ptr = r_mq_tail_ptr;
	n_mq_next_tail_ptr = r_mq_next_tail_ptr;
`ifdef ENABLE_L1D_SKID
	/* enqueue a fresh request only if it was NOT bypassed-and-accepted this
	 * cycle; advance head only for requests that actually came from the FIFO */
	if(r_mem_ready & !(w_skid_bypass & mem_req_ack))
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	     n_mq_next_tail_ptr = r_mq_next_tail_ptr + 'd1;
	  end
	if(mem_req_ack & !w_skid_bypass)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
`else
	if(r_mem_ready)
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	     n_mq_next_tail_ptr = r_mq_next_tail_ptr + 'd1;
	  end
	if(mem_req_ack)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
`endif
	mem_q_empty = (r_mq_head_ptr == r_mq_tail_ptr);
	mem_q_full = (r_mq_head_ptr != r_mq_tail_ptr) &&
		     (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]);
	mem_q_next_full = (r_mq_head_ptr != r_mq_next_tail_ptr) &&
			  (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_next_tail_ptr[`LG_MQ_ENTRIES-1:0]);
     end // always_comb
   always_ff@(posedge clk)
     begin
`ifdef ENABLE_L1D_SKID
	if(r_mem_ready & !(w_skid_bypass & mem_req_ack))
`else
	if(r_mem_ready)
`endif
	  begin
	     r_mem_q[r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]] <= t_mem_tail;
	  end
     end
`ifdef ENABLE_L1D_SKID
   assign mem_req = w_skid_bypass ? t_mem_tail : r_mem_q[r_mq_head_ptr[`LG_MQ_ENTRIES-1:0]];
   assign mem_req_valid = !mem_q_empty | r_mem_ready;
`else
   assign mem_req = r_mem_q[r_mq_head_ptr[`LG_MQ_ENTRIES-1:0]];
   assign mem_req_valid = !mem_q_empty;
`endif
   /* ---------------- FP pipe (r9999's, plus alpha's FP branches) ----------------
    * a scheduler in front of one pipe, filled straight from the core (up to two
    * a cycle).  FP_OOO_SCHED : out of order, the int scheduler's age matrix and
    * wakeup; else r9999's in-order queue.  an entry is ready once its FP
    * sources have been written (FP_BYPASS : are being written) and the writeback
    * slot its latency needs is free; the oldest ready one is picked at t, has
    * its operands at t+1 (r_fp_iss_*), and writes bank 0 of fp_regfile and
    * completes on complete_bundle_2 at
    *   t+2              compares, copies, cmov, fpcr moves, branches (r_fp_sc_*)
    *   t+1+FPU_LAT      alpha_fpu
    *   t+1+FDIV_LAT     alpha_fdiv (one in flight)
    * a flush empties the scheduler but not the pipe : a picked op runs to
    * completion, so its r_rob_inflight bit clears and DRAIN finishes. */
   localparam FP_SC_DIST = 2;
   wire w_fp_iss_is_fdiv = r_fp_iss_valid & (r_fp_iss_uop.op == FDIV);

`ifdef FP_OOO_SCHED
   uop_t r_fp_sched_uops[N_FP_SCHED_ENTRIES-1:0];
   logic [N_FP_SCHED_ENTRIES-1:0] r_fp_sched_valid;
   logic [N_FP_SCHED_ENTRIES-1:0] r_fp_sched_matrix [N_FP_SCHED_ENTRIES-1:0];
   logic [N_FP_SCHED_ENTRIES-1:0] r_fp_srcA_rdy, r_fp_srcB_rdy;
   logic [N_FP_SCHED_ENTRIES-1:0] t_fp_srcA_match, t_fp_srcB_match;
   logic [N_FP_SCHED_ENTRIES-1:0] t_fp_entry_rdy, t_fp_select_entry;
   logic [N_FP_SCHED_ENTRIES-1:0] t_fp_free_one, t_fp_free_two;
   logic [N_FP_SCHED_ENTRIES-1:0] t_fp_alloc_one, t_fp_alloc_two, t_fp_sched_mask_valid;
   logic [`LG_FP_SCHED_ENTRIES:0] t_fp_free_one_ptr, t_fp_free_two_ptr, t_fp_select_ptr;
   logic t_fp_one_srcA_rdy, t_fp_one_srcB_rdy, t_fp_two_srcA_rdy, t_fp_two_srcB_rdy;
   wire [N_FP_SCHED_ENTRIES-1:0] w_fp_oldest_ready;

   find_first_set#(`LG_FP_SCHED_ENTRIES) ffs_fp_free_one( .in(~r_fp_sched_valid),
							  .y(t_fp_free_one_ptr));

   find_first_set#(`LG_FP_SCHED_ENTRIES) ffs_fp_free_two( .in(~(r_fp_sched_valid | t_fp_free_one)),
							  .y(t_fp_free_two_ptr));

   find_first_set#(`LG_FP_SCHED_ENTRIES) ffs_fp_select( .in(w_fp_oldest_ready),
							.y(t_fp_select_ptr));

   always_comb
     begin
	t_fp_free_one = 'd0;
	if(!(&r_fp_sched_valid))
	  begin
	     t_fp_free_one[t_fp_free_one_ptr[`LG_FP_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
     end // always_comb

   always_comb
     begin
	t_fp_free_two = 'd0;
	if(!(&(r_fp_sched_valid | t_fp_free_one)))
	  begin
	     t_fp_free_two[t_fp_free_two_ptr[`LG_FP_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
     end // always_comb

   always_comb
     begin
	t_fp_sched_empty = (r_fp_sched_valid == 'd0);
	t_fp_sched_full = (t_fp_free_one == 'd0);
	t_fp_sched_next_full = (t_fp_free_two == 'd0);
	/* entries for the first and the second uop of the cycle */
	t_fp_alloc_one = (uq_push & uq_uop.is_fp_uq) ? t_fp_free_one : 'd0;
	t_fp_alloc_two = !(uq_push_two & uq_uop_two.is_fp_uq) ? 'd0 :
			 (uq_push & uq_uop.is_fp_uq) ? t_fp_free_two :
			 t_fp_free_one;
	t_fp_issue = (t_fp_entry_rdy != 'd0) & !t_flash_clear;
	t_fp_select_entry = 'd0;
	if(t_fp_issue)
	  begin
	     t_fp_select_entry[t_fp_select_ptr[`LG_FP_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	t_fp_sched_mask_valid = r_fp_sched_valid & (~t_fp_select_entry);
	t_picked_fp_uop = r_fp_sched_uops[t_fp_select_ptr[`LG_FP_SCHED_ENTRIES-1:0]];
     end // always_comb

   /* sources already written at allocation, or written this cycle.  the second
    * uop can also read the first one's result, whose r_fp_prf_inflight bit is
    * only being set now */
   always_comb
     begin
	t_fp_one_srcA_rdy = !uq_uop.fp_srcA_valid | !r_fp_prf_inflight[uq_uop.srcA] |
			    (t_wr_fp_prf & (t_fp_dst == uq_uop.srcA)) |
			    (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == uq_uop.srcA));
	t_fp_one_srcB_rdy = !uq_uop.fp_srcB_valid | !r_fp_prf_inflight[uq_uop.srcB] |
			    (t_wr_fp_prf & (t_fp_dst == uq_uop.srcB)) |
			    (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == uq_uop.srcB));
	t_fp_two_srcA_rdy = !uq_uop_two.fp_srcA_valid |
			    (!(uq_push & uq_uop.fp_dst_valid & (uq_uop.dst == uq_uop_two.srcA)) &
			     (!r_fp_prf_inflight[uq_uop_two.srcA] |
			      (t_wr_fp_prf & (t_fp_dst == uq_uop_two.srcA)) |
			      (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == uq_uop_two.srcA))));
	t_fp_two_srcB_rdy = !uq_uop_two.fp_srcB_valid |
			    (!(uq_push & uq_uop.fp_dst_valid & (uq_uop.dst == uq_uop_two.srcB)) &
			     (!r_fp_prf_inflight[uq_uop_two.srcB] |
			      (t_wr_fp_prf & (t_fp_dst == uq_uop_two.srcB)) |
			      (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == uq_uop_two.srcB))));
     end // always_comb

   generate
      for(genvar i = 0; i < N_FP_SCHED_ENTRIES; i=i+1)
	begin
	   assign w_fp_oldest_ready[i] = t_fp_entry_rdy[i] & (~(|(t_fp_entry_rdy & r_fp_sched_matrix[i])));
	   always_comb
	     begin
		t_fp_srcA_match[i] = (t_wr_fp_prf & (t_fp_dst == r_fp_sched_uops[i].srcA)) |
				     (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == r_fp_sched_uops[i].srcA));
		t_fp_srcB_match[i] = (t_wr_fp_prf & (t_fp_dst == r_fp_sched_uops[i].srcB)) |
				     (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == r_fp_sched_uops[i].srcB));
		/* the fpcr moves wait for everything older to issue.  (nothing
		 * reserves further out than a divide, so its slot is free) */
		t_fp_entry_rdy[i] = r_fp_sched_valid[i] &
 `ifdef FP_BYPASS
				    (r_fp_srcA_rdy[i] | t_fp_srcA_match[i]) & (r_fp_srcB_rdy[i] | t_fp_srcB_match[i]) &
 `else
				    r_fp_srcA_rdy[i] & r_fp_srcB_rdy[i] &
 `endif
				    ((r_fp_sched_uops[i].op == FDIV) ? (w_fdiv_free & !w_fp_iss_is_fdiv) :
				     (r_fp_sched_uops[i].op == FPU) ? !r_fp_wb_bitvec[`FPU_LAT+1] :
				     !r_fp_wb_bitvec[FP_SC_DIST]) &
				    (!((r_fp_sched_uops[i].op == MTFPCR) | (r_fp_sched_uops[i].op == MFFPCR)) |
				     (r_fp_sched_matrix[i] == 'd0));
	     end // always_comb

	   always_ff@(posedge clk)
	     begin
		if(reset | t_flash_clear)
		  begin
		     r_fp_sched_valid[i] <= 1'b0;
		     r_fp_sched_matrix[i] <= 'd0;
		  end
		else if(t_fp_alloc_one[i])
		  begin
		     r_fp_sched_valid[i] <= 1'b1;
		     r_fp_sched_matrix[i] <= t_fp_sched_mask_valid;
		  end
		else if(t_fp_alloc_two[i])
		  begin
		     r_fp_sched_valid[i] <= 1'b1;
		     r_fp_sched_matrix[i] <= t_fp_sched_mask_valid | t_fp_alloc_one;
		  end
		else
		  begin
		     r_fp_sched_valid[i] <= t_fp_sched_mask_valid[i];
		     r_fp_sched_matrix[i] <= r_fp_sched_matrix[i] & (~t_fp_select_entry);
		  end
	     end // always_ff@ (posedge clk)

	   always_ff@(posedge clk)
	     begin
		if(t_fp_alloc_one[i])
		  begin
		     r_fp_sched_uops[i] <= uq_uop;
		     r_fp_srcA_rdy[i] <= t_fp_one_srcA_rdy;
		     r_fp_srcB_rdy[i] <= t_fp_one_srcB_rdy;
		  end
		else if(t_fp_alloc_two[i])
		  begin
		     r_fp_sched_uops[i] <= uq_uop_two;
		     r_fp_srcA_rdy[i] <= t_fp_two_srcA_rdy;
		     r_fp_srcB_rdy[i] <= t_fp_two_srcB_rdy;
		  end
		else
		  begin
		     r_fp_srcA_rdy[i] <= r_fp_srcA_rdy[i] | t_fp_srcA_match[i];
		     r_fp_srcB_rdy[i] <= r_fp_srcB_rdy[i] | t_fp_srcB_match[i];
		  end
	     end // always_ff@ (posedge clk)
	end // for (genvar i = 0; i < N_FP_SCHED_ENTRIES; i=i+1)
   endgenerate
`else // !`ifdef FP_OOO_SCHED
   /* in-order queue (r9999) : only the head can issue.  two LUTRAM banks by the
    * pointer's LSB, so two pushes in a cycle write one entry in each */
   (* ram_style = "distributed" *) uop_t r_fp_q_even[(N_FP_SCHED_ENTRIES/2)-1:0];
   (* ram_style = "distributed" *) uop_t r_fp_q_odd[(N_FP_SCHED_ENTRIES/2)-1:0];
   logic [`LG_FP_SCHED_ENTRIES:0] r_fp_q_head_ptr, n_fp_q_head_ptr;
   logic [`LG_FP_SCHED_ENTRIES:0] r_fp_q_tail_ptr, n_fp_q_tail_ptr;
   logic t_fp_push_one, t_fp_push_two, t_fp_q_wr_even, t_fp_q_wr_odd;
   logic t_fp_srcA_rdy, t_fp_srcB_rdy, t_fp_slot_free;
   uop_t t_fp_push_uop;
   wire [`LG_FP_SCHED_ENTRIES:0] w_fp_q_next_tail_ptr = r_fp_q_tail_ptr + 'd1;
   wire [`LG_FP_SCHED_ENTRIES:0] w_fp_q_cnt = r_fp_q_tail_ptr - r_fp_q_head_ptr;
   /* the first push goes to the tail's bank, the second to the other one */
   wire [`LG_FP_SCHED_ENTRIES-2:0] w_fp_q_even_ptr = r_fp_q_tail_ptr[0] ? w_fp_q_next_tail_ptr[`LG_FP_SCHED_ENTRIES-1:1] :
				   r_fp_q_tail_ptr[`LG_FP_SCHED_ENTRIES-1:1];

   always_comb
     begin
	t_fp_sched_empty = (w_fp_q_cnt == 'd0);
	t_fp_sched_full = (w_fp_q_cnt == N_FP_SCHED_ENTRIES);
	t_fp_sched_next_full = (w_fp_q_cnt >= (N_FP_SCHED_ENTRIES-1));
	t_fp_push_two = uq_push & uq_uop.is_fp_uq & uq_push_two & uq_uop_two.is_fp_uq;
	t_fp_push_one = (uq_push & uq_uop.is_fp_uq) | (uq_push_two & uq_uop_two.is_fp_uq);
	t_fp_push_uop = (uq_push & uq_uop.is_fp_uq) ? uq_uop : uq_uop_two;
	t_fp_q_wr_even = t_fp_push_two | (t_fp_push_one & !r_fp_q_tail_ptr[0]);
	t_fp_q_wr_odd = t_fp_push_two | (t_fp_push_one & r_fp_q_tail_ptr[0]);
	n_fp_q_tail_ptr = t_fp_push_two ? (r_fp_q_tail_ptr + 'd2) :
			  t_fp_push_one ? w_fp_q_next_tail_ptr :
			  r_fp_q_tail_ptr;
	n_fp_q_head_ptr = t_fp_issue ? (r_fp_q_head_ptr + 'd1) : r_fp_q_head_ptr;
	t_picked_fp_uop = r_fp_q_head_ptr[0] ? r_fp_q_odd[r_fp_q_head_ptr[`LG_FP_SCHED_ENTRIES-1:1]] :
			  r_fp_q_even[r_fp_q_head_ptr[`LG_FP_SCHED_ENTRIES-1:1]];
     end // always_comb

   always_comb
     begin
	t_fp_srcA_rdy = !t_picked_fp_uop.fp_srcA_valid | !r_fp_prf_inflight[t_picked_fp_uop.srcA];
	t_fp_srcB_rdy = !t_picked_fp_uop.fp_srcB_valid | !r_fp_prf_inflight[t_picked_fp_uop.srcB];
 `ifdef FP_BYPASS
	t_fp_srcA_rdy = t_fp_srcA_rdy | t_fwd_fp_srcA | t_fwd_fp_mem_srcA;
	t_fp_srcB_rdy = t_fp_srcB_rdy | t_fwd_fp_srcB | t_fwd_fp_mem_srcB;
 `endif
	/* (nothing reserves further out than a divide, so its slot is free) */
	t_fp_slot_free = (t_picked_fp_uop.op == FDIV) ? (w_fdiv_free & !w_fp_iss_is_fdiv) :
			 (t_picked_fp_uop.op == FPU) ? !r_fp_wb_bitvec[`FPU_LAT+1] :
			 !r_fp_wb_bitvec[FP_SC_DIST];
	t_fp_issue = !t_fp_sched_empty & !t_flash_clear & t_fp_srcA_rdy & t_fp_srcB_rdy & t_fp_slot_free;
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_fp_q_head_ptr <= (reset | t_flash_clear) ? 'd0 : n_fp_q_head_ptr;
	r_fp_q_tail_ptr <= (reset | t_flash_clear) ? 'd0 : n_fp_q_tail_ptr;
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_fp_q_wr_even)
	  begin
	     r_fp_q_even[w_fp_q_even_ptr] <= r_fp_q_tail_ptr[0] ? uq_uop_two : t_fp_push_uop;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_fp_q_wr_odd)
	  begin
	     r_fp_q_odd[r_fp_q_tail_ptr[`LG_FP_SCHED_ENTRIES-1:1]] <= r_fp_q_tail_ptr[0] ? t_fp_push_uop : uq_uop_two;
	  end
     end // always_ff@ (posedge clk)
`endif // !`ifdef FP_OOO_SCHED

   /* waiting in the FP scheduler : will not complete if the machine flushes now
    * (t_clr_mask, core.sv).  cleared at issue - from there it completes */
   always_ff@(posedge clk)
     begin
	if(reset | restart_complete)
	  begin
	     r_fp_uq_wait <= 'd0;
	  end
	else
	  begin
	     if(uq_push && uq_uop.is_fp_uq)
	       begin
		  r_fp_uq_wait[uq_uop.rob_ptr] <= 1'b1;
	       end
	     if(uq_push_two && uq_uop_two.is_fp_uq)
	       begin
		  r_fp_uq_wait[uq_uop_two.rob_ptr] <= 1'b1;
	       end
	     if(t_fp_issue)
	       begin
		  r_fp_uq_wait[t_picked_fp_uop.rob_ptr] <= 1'b0;
	       end
	  end
     end // always_ff@ (posedge clk)
   assign fp_uq_wait = r_fp_uq_wait;

   /* writeback slots : bit i = the FP writeback port is taken i cycles from now */
   always_comb
     begin
	n_fp_wb_bitvec = {1'b0, r_fp_wb_bitvec[FP_WB_BITS-1:1]};
	if(t_fp_issue)
	  begin
	     if(t_picked_fp_uop.op == FDIV)
	       begin
		  n_fp_wb_bitvec[`FDIV_LAT] = 1'b1;
	       end
	     else if(t_picked_fp_uop.op == FPU)
	       begin
		  n_fp_wb_bitvec[`FPU_LAT] = 1'b1;
	       end
	     else
	       begin
		  n_fp_wb_bitvec[FP_SC_DIST-1] = 1'b1;
	       end
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_fp_wb_bitvec <= reset ? 'd0 : n_fp_wb_bitvec;
	r_fp_iss_valid <= reset ? 1'b0 : t_fp_issue;
	r_fp_iss_uop <= t_picked_fp_uop;
     end // always_ff@ (posedge clk)

   /* rounding : the qualifier in imm[5:4] (0 chopped 1 minus 2 normal
    * 3 dynamic); dynamic takes FPCR<59:58> (0 chopped 1 minus 2 normal
    * 3 plus), so both use the alpha_fpu rm encoding */
   wire [1:0]	       w_fp_rm = (r_fp_iss_uop.imm[5:4] == 2'd3) ? r_fpcr[59:58] : r_fp_iss_uop.imm[5:4];

   /* FP compares in board mode (alpha_interp FLTI 0x24-0x27) : FPCR[DNZ]
    * reads a denormal operand as zero, otherwise it traps INV unmaskably;
    * INV for a signalling NaN (cmptun : Fa first, then Fb only if Fa is
    * not a NaN - the short-circuit in the ISS) or, for lt / le, any NaN */
   wire 	       w_fc_a_den = (w_fp_srcA[62:52] == 11'd0) & (w_fp_srcA[51:0] != 52'd0);
   wire 	       w_fc_b_den = (w_fp_srcB[62:52] == 11'd0) & (w_fp_srcB[51:0] != 52'd0);
   wire 	       w_fc_dnz = r_pal_en & r_fpcr[48];
   wire [63:0] 	       w_fc_a = (w_fc_dnz & w_fc_a_den) ? {w_fp_srcA[63], 63'd0} : w_fp_srcA;
   wire [63:0] 	       w_fc_b = (w_fc_dnz & w_fc_b_den) ? {w_fp_srcB[63], 63'd0} : w_fp_srcB;
   wire 	       w_fc_a_nan = (w_fp_srcA[62:52] == 11'h7ff) & (w_fp_srcA[51:0] != 52'd0);
   wire 	       w_fc_b_nan = (w_fp_srcB[62:52] == 11'h7ff) & (w_fp_srcB[51:0] != 52'd0);
   wire 	       w_fc_a_snan = w_fc_a_nan & !w_fp_srcA[51];
   wire 	       w_fc_b_snan = w_fc_b_nan & !w_fp_srcB[51];
   wire 	       w_fc_inv = (r_fp_iss_uop.imm[1:0] == 2'd0) ? (w_fc_a_snan | (!w_fc_a_nan & w_fc_b_snan)) :
			  (r_fp_iss_uop.imm[1:0] == 2'd1) ? (w_fc_a_snan | w_fc_b_snan) :
			  (w_fc_a_nan | w_fc_b_nan);
   wire [6:0] 	       w_fcmp_fx = r_pal_en ? {!r_fpcr[48] & (w_fc_a_den | w_fc_b_den), 5'd0, w_fc_inv} : 7'd0;

   /* fcmov : cracked like the int cmov.  the low uop passes old Fc through and
    * records the predicate beside its bank 0 result, the high uop selects
    * (conditions from decode's imm[2:0] : 0=eq 1=ne 2=lt 3=ge 4=le 5=gt) */
   logic [(N_INT_PRF_ENTRIES/2)-1:0] r_fcmov_pred;
   wire 	       w_fp_iss_is_lo = (r_fp_iss_uop.op == CMOV_LO);
   wire 	       w_fcmov_base = (r_fp_iss_uop.imm[2:1] == 2'd0) ? fp_fcmoveq(w_fp_srcA) :
		       (r_fp_iss_uop.imm[2:1] == 2'd1) ? fp_fcmovlt(w_fp_srcA) :
		       fp_fcmovle(w_fp_srcA);
   always_ff@(posedge clk)
     begin
	if(r_fp_iss_valid & w_fp_iss_is_lo)
	  begin
	     r_fcmov_pred[r_fp_iss_uop.dst[`LG_PRF_ENTRIES-2:0]] <= w_fcmov_base ^ r_fp_iss_uop.imm[0];
	  end
     end // always_ff@ (posedge clk)

   /* the single-cycle class */
   logic [63:0]        t_fp_sc_data;
   logic [6:0] 	       t_fp_sc_fx;
   logic 	       t_fp_take_br, t_fp_is_br;
   always_comb
     begin
	t_fp_sc_data = 64'd0;
	t_fp_sc_fx = 7'd0;
	t_fp_take_br = 1'b0;
	t_fp_is_br = 1'b0;
	case(r_fp_iss_uop.op)
	  FBEQ:
	    begin
	       t_fp_is_br = 1'b1;
	       t_fp_take_br = fp_is_zero(w_fp_srcA);
	    end
	  FBNE:
	    begin
	       t_fp_is_br = 1'b1;
	       t_fp_take_br = !fp_is_zero(w_fp_srcA);
	    end
	  FBLT:
	    begin
	       t_fp_is_br = 1'b1;
	       t_fp_take_br = w_fp_srcA[63] & !fp_is_zero(w_fp_srcA);
	    end
	  FBLE:
	    begin
	       t_fp_is_br = 1'b1;
	       t_fp_take_br = w_fp_srcA[63] | fp_is_zero(w_fp_srcA);
	    end
	  FBGE:
	    begin
	       t_fp_is_br = 1'b1;
	       t_fp_take_br = !w_fp_srcA[63] | fp_is_zero(w_fp_srcA);
	    end
	  FBGT:
	    begin
	       t_fp_is_br = 1'b1;
	       t_fp_take_br = !w_fp_srcA[63] & !fp_is_zero(w_fp_srcA);
	    end
	  FCMP:
	    begin
	       t_fp_sc_data = ((r_fp_iss_uop.imm[1:0] == 2'd0) ? fp_cmp_un(w_fc_a, w_fc_b) :
			       (r_fp_iss_uop.imm[1:0] == 2'd1) ? fp_cmp_eq(w_fc_a, w_fc_b) :
			       (r_fp_iss_uop.imm[1:0] == 2'd2) ? fp_cmp_lt(w_fc_a, w_fc_b) :
			       fp_cmp_le(w_fc_a, w_fc_b)) ? 64'h4000000000000000 : 64'd0;
	       t_fp_sc_fx = w_fcmp_fx;
	    end
	  FCPYS:
	    begin
	       t_fp_sc_data = {w_fp_srcA[63], w_fp_srcB[62:0]};
	    end
	  FCPYSN:
	    begin
	       t_fp_sc_data = {!w_fp_srcA[63], w_fp_srcB[62:0]};
	    end
	  FCPYSE:
	    begin
	       t_fp_sc_data = {w_fp_srcA[63:52], w_fp_srcB[51:0]};
	    end
	  FCVTLQ:
	    begin
	       /* longword in the <63:62>,<58:29> register layout -> quadword */
	       t_fp_sc_data = {{32{w_fp_srcB[63]}}, w_fp_srcB[63:62], w_fp_srcB[58:29]};
	    end
	  FCVTQL:
	    begin
	       t_fp_sc_data = {w_fp_srcB[31:30], 3'd0, w_fp_srcB[29:0], 29'd0};
	    end
	  CMOV_LO:
	    begin
	       t_fp_sc_data = w_fp_srcB;
	    end
	  CMOV_HI:
	    begin
	       t_fp_sc_data = r_fcmov_pred[r_fp_iss_uop.srcA[`LG_PRF_ENTRIES-2:0]] ? w_fp_srcB : w_fp_srcA;
	    end
	  MFFPCR:
	    begin
	       t_fp_sc_data = r_fpcr;
	    end
	  default: /* MTFPCR writes r_fpcr (below) */
	    begin
	    end
	endcase // case (r_fp_iss_uop.op)
     end // always_comb

   /* FPCR : written by the serializing mt_fpcr, which runs alone at the head,
    * so later dynamic-rounding ops all see the new value */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fpcr <= 64'd0;
	  end
	else if(r_fp_iss_valid & (r_fp_iss_uop.op == MTFPCR))
	  begin
	     /* 21264 (alpha_interp ev6_fpcr) : <47:0> reserved, SUM <63> is
	      * the OR of the status bits <57:52> */
	     r_fpcr <= r_pal_en ? {(|w_fp_srcA[57:52]), w_fp_srcA[62:48], 48'd0} : w_fp_srcA;
	  end
     end // always_ff
   assign fpcr = r_fpcr;

   logic 	       r_fp_sc_valid, r_fp_sc_dst_valid, r_fp_sc_take_br, r_fp_sc_mispred;
   logic [`LG_ROB_ENTRIES-1:0] r_fp_sc_rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] r_fp_sc_dst;
   logic [63:0]        r_fp_sc_data;
   logic [6:0] 	       r_fp_sc_fx;
   always_ff@(posedge clk)
     begin
	r_fp_sc_valid <= reset ? 1'b0 : (r_fp_iss_valid & (r_fp_iss_uop.op != FPU) & (r_fp_iss_uop.op != FDIV));
	r_fp_sc_dst_valid <= r_fp_iss_uop.fp_dst_valid;
	r_fp_sc_rob_ptr <= r_fp_iss_uop.rob_ptr;
	r_fp_sc_dst <= r_fp_iss_uop.dst;
	r_fp_sc_data <= t_fp_sc_data;
	r_fp_sc_fx <= t_fp_sc_fx;
	r_fp_sc_take_br <= t_fp_take_br;
	r_fp_sc_mispred <= t_fp_is_br & (r_fp_iss_uop.br_pred != t_fp_take_br);
     end // always_ff@ (posedge clk)

   /* alpha_fpu : pipelined, the name and ROB slot ride alongside */
   wire [63:0] 	       w_fpu_y, w_fdiv_y;
   wire [5:0] 	       w_fpu_fx, w_fdiv_fx;
   wire 	       w_fpu_unm, w_fdiv_unm, w_fdiv_done;
   wire 	       w_fpu_go = r_fp_iss_valid & (r_fp_iss_uop.op == FPU);
   logic [`FPU_LAT-1:0] r_fpu_valid;
   logic [`LG_ROB_ENTRIES-1:0] r_fpu_rob_ptr[`FPU_LAT-1:0];
   logic [`LG_PRF_ENTRIES-1:0] r_fpu_dst[`FPU_LAT-1:0];
   always_ff@(posedge clk)
     begin
	r_fpu_valid <= reset ? 'd0 : {r_fpu_valid[`FPU_LAT-2:0], w_fpu_go};
	r_fpu_rob_ptr[0] <= r_fp_iss_uop.rob_ptr;
	r_fpu_dst[0] <= r_fp_iss_uop.dst;
	for(integer i = 1; i < `FPU_LAT; i=i+1)
	  begin
	     r_fpu_rob_ptr[i] <= r_fpu_rob_ptr[i-1];
	     r_fpu_dst[i] <= r_fpu_dst[i-1];
	  end
     end // always_ff@ (posedge clk)

   alpha_fpu fpu0
     (
      .clk(clk),
      .reset(reset),
      .go(w_fpu_go),
      .op(r_fp_iss_uop.imm[3:0]),
      .rm(w_fp_rm),
      .ev6(r_pal_en),
      .dnz(r_fpcr[48]),
      .a_in(w_fp_srcA),
      .b_in(w_fp_srcB),
      .y(w_fpu_y),
      .fx(w_fpu_fx),
      .fx_unm(w_fpu_unm)
      );

   logic 	       r_fdiv_active;
   logic [`LG_ROB_ENTRIES-1:0] r_fdiv_rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] r_fdiv_dst;
   assign w_fdiv_free = !r_fdiv_active;
   always_ff@(posedge clk)
     begin
	if(w_fp_iss_is_fdiv)
	  begin
	     r_fdiv_rob_ptr <= r_fp_iss_uop.rob_ptr;
	     r_fdiv_dst <= r_fp_iss_uop.dst;
	  end
	r_fdiv_active <= reset ? 1'b0 : (w_fp_iss_is_fdiv ? 1'b1 : (w_fdiv_done ? 1'b0 : r_fdiv_active));
     end // always_ff@ (posedge clk)

   alpha_fdiv fdiv0
     (
      .clk(clk),
      .reset(reset),
      .start(w_fp_iss_is_fdiv),
      .op(r_fp_iss_uop.imm[1:0]),
      .rm(w_fp_rm),
      .ev6(r_pal_en),
      .dnz(r_fpcr[48]),
      .a(w_fp_srcA),
      .b(w_fp_srcB),
      .y(w_fdiv_y),
      .fx(w_fdiv_fx),
      .fx_unm(w_fdiv_unm),
      .busy(),
      .done(w_fdiv_done)
      );

   /* the one FP writeback port (r_fp_wb_bitvec keeps the three apart) */
   wire 	       w_fpu_done = r_fpu_valid[`FPU_LAT-1];
   always_comb
     begin
	t_fp_complete = w_fdiv_done | w_fpu_done | r_fp_sc_valid;
	t_wr_fp_prf = w_fdiv_done | w_fpu_done | (r_fp_sc_valid & r_fp_sc_dst_valid);
	t_fp_result = w_fdiv_done ? w_fdiv_y :
		      w_fpu_done ? w_fpu_y :
		      r_fp_sc_data;
	t_fp_dst = w_fdiv_done ? r_fdiv_dst :
		   w_fpu_done ? r_fpu_dst[`FPU_LAT-1] :
		   r_fp_sc_dst;
	t_fp_rob_ptr = w_fdiv_done ? r_fdiv_rob_ptr :
		       w_fpu_done ? r_fpu_rob_ptr[`FPU_LAT-1] :
		       r_fp_sc_rob_ptr;
	t_fp_fx = w_fdiv_done ? {w_fdiv_unm, w_fdiv_fx} :
		  w_fpu_done ? {w_fpu_unm, w_fpu_fx} :
		  r_fp_sc_fx;
	t_fp_mispred = r_fp_sc_valid & r_fp_sc_mispred;
     end // always_comb

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(!reset && ((t_fp_complete != r_fp_wb_bitvec[0]) ||
		      (w_fdiv_done & w_fpu_done) || (w_fdiv_done & r_fp_sc_valid) || (w_fpu_done & r_fp_sc_valid)))
	  begin
	     $display("FP: writeback slot out of step: fdiv %b fpu %b sc %b slot %b", w_fdiv_done, w_fpu_done, r_fp_sc_valid, r_fp_wb_bitvec[0]);
	     $stop;
	  end
	if(!reset && t_wr_fp_prf && (t_fp_dst[`LG_PRF_ENTRIES-1] || (t_fp_dst == 'd0)))
	  begin
	     $display("FP: pipe result to name %d, not in bank 0", t_fp_dst);
	     $stop;
	  end
	if(!reset && mem_rsp_fp_dst_valid && !mem_rsp_dst_ptr[`LG_PRF_ENTRIES-1])
	  begin
	     $display("FP: mem result to name %d, not in bank 1", mem_rsp_dst_ptr);
	     $stop;
	  end
     end // always_ff@ (negedge clk)
`endif

   always_ff@(posedge clk)
     begin
	if(reset | ds_done)
	  begin
	     r_fp_prf_inflight <= 'd0;
	  end
	else
	  begin
	     /* core.sv allocates at most one FP destination a cycle, and each
	      * writer owns a bank */
	     if((uq_push & uq_uop.fp_dst_valid) | (uq_push_two & uq_uop_two.fp_dst_valid))
	       begin
		  r_fp_prf_inflight[(uq_push & uq_uop.fp_dst_valid) ? uq_uop.dst : uq_uop_two.dst] <= 1'b1;
	       end
	     if(mem_rsp_fp_dst_valid)
	       begin
		  r_fp_prf_inflight[{1'b1, mem_rsp_dst_ptr[`LG_PRF_ENTRIES-2:0]}] <= 1'b0;
	       end
	     if(t_wr_fp_prf)
	       begin
		  r_fp_prf_inflight[{1'b0, t_fp_dst[`LG_PRF_ENTRIES-2:0]}] <= 1'b0;
	       end
	  end
     end // always_ff@ (posedge clk)

   /* without FP_BYPASS a dependent FP op waits for the register file write and
    * then reads it here.  with it, an op picked in the cycle its source is
    * written takes the value from r_fp_result / r_mem_result instead, as
    * r_fwd_* do for the int pipes.  (FP store data and ftoix still read the
    * register file) */
`ifdef FP_BYPASS
   logic 	       r_fwd_fp_srcA, r_fwd_fp_srcB, r_fwd_fp_mem_srcA, r_fwd_fp_mem_srcB;
   logic [63:0]        r_fp_result;
   always_comb
     begin
	t_fwd_fp_srcA = t_wr_fp_prf & (t_fp_dst == t_picked_fp_uop.srcA);
	t_fwd_fp_srcB = t_wr_fp_prf & (t_fp_dst == t_picked_fp_uop.srcB);
	t_fwd_fp_mem_srcA = mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == t_picked_fp_uop.srcA);
	t_fwd_fp_mem_srcB = mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == t_picked_fp_uop.srcB);
     end // always_comb
   always_ff@(posedge clk)
     begin
	r_fwd_fp_srcA <= t_fwd_fp_srcA;
	r_fwd_fp_srcB <= t_fwd_fp_srcB;
	r_fwd_fp_mem_srcA <= t_fwd_fp_mem_srcA;
	r_fwd_fp_mem_srcB <= t_fwd_fp_mem_srcB;
	r_fp_result <= t_fp_result;
     end // always_ff@ (posedge clk)
   assign w_fp_srcA = r_fwd_fp_srcA ? r_fp_result :
		      r_fwd_fp_mem_srcA ? r_mem_result :
		      w_fp_rf_srcA;
   assign w_fp_srcB = r_fwd_fp_srcB ? r_fp_result :
		      r_fwd_fp_mem_srcB ? r_mem_result :
		      w_fp_rf_srcB;
`else
   assign w_fp_srcA = w_fp_rf_srcA;
   assign w_fp_srcB = w_fp_rf_srcB;
`endif
   fp_regfile #(.WIDTH(`M_WIDTH), .LG_DEPTH(`LG_PRF_ENTRIES))
   fpprf (.clk(clk),
	  .rdptr0(t_picked_fp_uop.srcA),
	  .rdptr1(t_picked_fp_uop.srcB),
	  .rdptr2(t_picked_mem_uop.srcB),
	  .rdptr3(t_sd_src),
	  .wrptr0(t_fp_dst),
	  .wrptr1(mem_rsp_dst_ptr),
	  .wen0(t_wr_fp_prf),
	  .wen1(mem_rsp_fp_dst_valid),
	  .wr0(t_fp_result),
	  .wr1(mem_rsp_load_data),
	  .rd0(w_fp_rf_srcA),
	  .rd1(w_fp_rf_srcB),
	  .rd2(w_fp_mov_src),
	  .rd3(w_fp_sd_src)
	  );

   assign uq_wait = r_uq_wait;
   assign mq_wait = r_mq_wait;
   assign paging_active = r_paging_active;
   

   
   always_ff@(posedge clk)
     begin
	if(reset || ds_done)
	  begin
	     r_prf_inflight <= 'd0;
	  end
	else
	  begin
	     if(uq_push && uq_uop.dst_valid)
	       begin
		  r_prf_inflight[uq_uop.dst] <= 1'b1;
	       end
	     if(uq_push_two && uq_uop_two.dst_valid)
	       begin
		  r_prf_inflight[uq_uop_two.dst] <= 1'b1;
	       end
	     if(mem_rsp_dst_valid)
	       begin
		  r_prf_inflight[mem_rsp_dst_ptr] <= 1'b0;
	       end
	     
	     if(r_start_int && t_wr_int_prf)
	       begin
		  r_prf_inflight[int_uop.dst] <= 1'b0;
	       end
	     else if(t_mul_complete)
	       begin
		  r_prf_inflight[w_mul_prf_ptr] <= 1'b0;
	       end
	     if(r_start_int2 && t_wr_int_prf2)
	       begin
		  r_prf_inflight[int_uop2.dst] <= 1'b0;
	       end	     
	  end
     end // always_ff@ (posedge clk)
   
   

   
`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	report_exec(t_uq_empty ? 32'd0 : 32'd1,
		    w_pop_uq ? 32'd1 : 32'd0,
		    !t_uq_next_empty & w_pop_uq & uq2.is_cheap_int ? 32'd1 : 32'd0,
		    w_pop_uq2 ? 32'd1 : 32'd0,
		    t_mem_uq_empty ? 32'd0 : 32'd1,
		    t_pop_mem_uq ? 32'd1 : 32'd0,
		    t_fp_sched_empty ? 32'd0 : 32'd1,
		    (!t_fp_sched_empty & !t_fp_issue) ? 32'd1 : 32'd0,
		    t_uq_full ? 32'd1 : 32'd0,
		    t_mem_uq_full ? 32'd1 : 32'd0,
		    t_fp_sched_full ? 32'd1 : 32'd0,
		    32'd0,
		    {{(32-N_INT_SCHED0_ENTRIES){1'b0}}, t_alu_entry_rdy},
		    {{(32-N_INT_SCHED1_ENTRIES){1'b0}}, t_alu_entry_rdy2}
		    );
     end
`endif //  `ifdef VERILATOR

   
   wire [`M_WIDTH-1:0] w_pc4;
   wire [`M_WIDTH-1:0] w_indirect_target;
   mwidth_add add2 (.A(t_srcA), .B(r_int_rvimm), .Y(w_indirect_target));

   wire [63:0]	       w_fe_indirect_target = {r_int_jmp_imm,int_uop.imm};
   wire		       w_mispredicted_indirect = w_indirect_target != w_fe_indirect_target;
      
   mwidth_add add3 (.A(r_int_pc), .B(64'd4), .Y(w_pc4));

   
   wire		       w_signed_A_lt_B = $signed(t_srcA) < $signed(w_opB);
   wire		       w_A_lt_B = t_srcA < w_opB;


   wire [63:0] w_clz0_in = t_is_clzw_ctzw_cpopw ? {32'd0, t_srcA[31:0]} : t_srcA;
   wire	       w_clz0_zero = t_is_clzw_ctzw_cpopw ? (|w_clz0_in[31:0]==1'b0) : 
	       (|w_clz0_in == 1'b0);
   
   wire [6:0]  w_clz0_out, w_ctz0_out, w_cpop0_out;
   
   wire [6:0]  w_clz0_out32 = w_clz0_out - 7'd32;
   
   wire [63:0] w_orcb0;
   assign w_orcb0[7:0]   = |t_srcA[7:0] ? 8'hff : 8'd0;
   assign w_orcb0[15:8]  = |t_srcA[15:8] ? 8'hff : 8'd0;
   assign w_orcb0[23:16] = |t_srcA[23:16] ? 8'hff : 8'd0;
   assign w_orcb0[31:24] = |t_srcA[31:24] ? 8'hff : 8'd0;
   
   assign w_orcb0[39:32] = |t_srcA[39:32] ? 8'hff : 8'd0;
   assign w_orcb0[47:40] = |t_srcA[47:40] ? 8'hff : 8'd0;
   assign w_orcb0[55:48] = |t_srcA[55:48] ? 8'hff : 8'd0;
   assign w_orcb0[63:56] = |t_srcA[63:56] ? 8'hff : 8'd0;      
   

   
   clz64 clz0 
     ( 
       .A(w_clz0_in), 
       .Y(w_clz0_out)
       );
   ctz64 ctz0 
     ( 
       .A(w_clz0_in), 
       .Y(w_ctz0_out)
       );

   popcount #(.LG_N(6)) pc0
     (
      .in(w_clz0_in),
      .out(w_cpop0_out)
      );
      
   always_comb
     begin
	t_call = 1'b0;
	t_is_clzw_ctzw_cpopw = 1'b0;
	t_sub = 1'b0;
	t_addi = 1'b0;
	t_pc = r_int_pc;
	t_result ='d0;
	t_has_cause = 1'b0;
	t_cause = MISALIGNED_FETCH;
	t_clear_tlb = 1'b0;
	t_wr_csr_en = 1'b0;
	t_rd_csr_en = 1'b0;
	t_wr_priv = 1'b0;
	t_priv = 2'd0;
	t_wr_csr = 64'd0;
	t_wr_int_prf = 1'b0;
	t_take_br = 1'b0;
	t_mispred_br = 1'b0;
	t_alu_valid = 1'b0;
	t_got_break = 1'b0;
	t_signed_shift = 1'b0;
	t_circular_shift = 1'b0;
	t_left_shift = 1'b0;
	t_shift_amt = 'd0;
	t_start_mul = 1'b0;
	t_signed_mul = 1'b0;
	t_is_mulw = 1'b0;
	t_wr_ipr = 1'b0;
	t_wr_intr_flag = 1'b0;
	t_hw_ret = 1'b0;
	t_call_pal = 1'b0;
	
	case(int_uop.op)
	  //riscv
	  MUL:
	    begin
	       t_signed_mul = 1'b1;	       	       
	       t_start_mul = r_start_int&!ds_done;
	    end
	  MULW:
	    begin
	       t_is_mulw = 1'b1;	       
	       t_signed_mul = 1'b1;	       
	       t_start_mul = r_start_int&!ds_done;	       
	    end
	  MULHU:
	    begin
	       t_start_mul = r_start_int&!ds_done;
	    end
	  ADDI:
	    begin
	       t_addi = 1'b1;
	       t_result = w_as64;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  ADDU:
	    begin
	       t_result = w_as64;	       
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  SH2ADD:
	    begin
	       t_result = w_as64;	       
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  SH3ADD:
	    begin
	       t_result = w_as64;	       
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  ADDW:
	    begin
	       t_result = w_as64_sext;	       
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  SUBW:
	    begin
	       t_sub = 1'b1;
	       t_result = w_as64_sext;	       
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end	  	  
	  RDCYCLE:
	    begin
	       t_result = r_cycle[`M_WIDTH-1:0];
	       t_alu_valid = 1'b1;
	       t_wr_int_prf = 1'b1;
	       t_pc = w_pc4;	       
	    end
	  AND:
	    begin
	       t_result = t_srcA & w_opB;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;	       
	    end
	  ANDN:
	    begin
	       t_result = t_srcA & (~w_opB);
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;	       
	    end
	  SUBU:
	    begin
	       t_sub = 1'b1;
	       t_result = w_as64;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  ANDI:
	    begin
	       t_result = t_srcA & r_int_rvimm;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  SEXTB:
	    begin
	       t_result = { {56{t_srcA[7]}}, t_srcA[7:0] };
	       t_alu_valid = 1'b1;
	       t_wr_int_prf = 1'b1;
	    end
	  SEXTH:
	    begin
	       t_result = { {48{t_srcA[15]}}, t_srcA[15:0] };
	       t_alu_valid = 1'b1;
	       t_wr_int_prf = 1'b1;
	    end
	  CMOV_HI:
	    begin
	       /* high uop of cracked cmov : srcA is the low uop's
		* passthrough, srcB is rs2 */
	       t_result = w_cmov_hi_pred ? t_srcB : t_srcA;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  CMOV_LO:
	    begin
	       /* alpha register-form cmov, low uop : pass old rc (srcB
		* after the crack) through, predicate recorded beside
		* the prf write */
	       t_result = t_srcB;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  CMOV_LIT:
	    begin
	       /* alpha literal-form cmov, single uop : srcB is old rc */
	       t_result = alpha_cmov_cond(int_uop.imm[2:0], t_srcA) ? r_int_rvimm : t_srcB;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  BEQZ:
	    begin
	       t_take_br = (t_srcA == 'd0);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  BNEZ:
	    begin
	       t_take_br = (t_srcA != 'd0);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  BLTZ:
	    begin
	       t_take_br = t_srcA[63];
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  BGEZ:
	    begin
	       t_take_br = !t_srcA[63];
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  BLEZ:
	    begin
	       t_take_br = t_srcA[63] | (t_srcA == 'd0);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  BGTZ:
	    begin
	       t_take_br = !t_srcA[63] & (t_srcA != 'd0);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  BLBC:
	    begin
	       t_take_br = !t_srcA[0];
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  BLBS:
	    begin
	       t_take_br = t_srcA[0];
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  CMPEQ:
	    begin
	       t_result = {63'd0, t_srcA == w_opB};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  CMPLE:
	    begin
	       t_result = {63'd0, $signed(t_srcA) <= $signed(w_opB)};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  CMPULE:
	    begin
	       t_result = {63'd0, t_srcA <= w_opB};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  S4ADDL:
	    begin
	       t_result = w_as64_sext;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  S8ADDL:
	    begin
	       t_result = w_as64_sext;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  S4SUBL:
	    begin
	       t_sub = 1'b1;
	       t_result = w_as64_sext;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  S8SUBL:
	    begin
	       t_sub = 1'b1;
	       t_result = w_as64_sext;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  S4SUBQ:
	    begin
	       t_sub = 1'b1;
	       t_result = w_as64;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  S8SUBQ:
	    begin
	       t_sub = 1'b1;
	       t_result = w_as64;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  ZAP, ZAPNOT, CMPBGE,
	  EXTBL, EXTWL, EXTLL, EXTQL, EXTWH, EXTLH, EXTQH,
	  INSBL, INSWL, INSLL, INSQL, INSWH, INSLH, INSQH,
	  MSKBL, MSKWL, MSKLL, MSKQL, MSKWH, MSKLH, MSKQH:
	    begin
	       t_result = w_zapper_out;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  
	  JAL:
	    begin
	       t_take_br = 1'b1;
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = r_int_rvimm;
	       t_result = w_pc4;
	       t_alu_valid = 1'b1;
	       t_wr_int_prf = 1'b1;
	       t_call = 1'b1;
	    end
	  JALR:
	    begin
	       t_take_br = 1'b1;
	       t_mispred_br = w_mispredicted_indirect;	       
	       t_pc = w_indirect_target;
	       t_alu_valid = 1'b1;
	       t_result = w_pc4;
	       t_wr_int_prf = 1'b1;
	       t_call = 1'b1;
	    end
	  JR:
	     begin
		t_take_br = 1'b1;
		t_mispred_br = w_mispredicted_indirect;
		t_pc = w_indirect_target;
		t_alu_valid = 1'b1;
	     end
	  RET:
	    begin
	       t_take_br = 1'b1;
	       t_mispred_br = w_mispredicted_indirect;
	       t_pc = w_indirect_target;
	       t_alu_valid = 1'b1;
	    end
	   OR:
	     begin
		t_result = t_srcA | w_opB;	       
		t_wr_int_prf = 1'b1;
		t_alu_valid = 1'b1;
	     end
	   ORN:
	     begin
		t_result = t_srcA | (~w_opB);	       
		t_wr_int_prf = 1'b1;
		t_alu_valid = 1'b1;
	     end
	  SLL:
	    begin
	       t_left_shift = 1'b1;
	       t_shift_amt = {(mode64 ? w_opB[5] : 1'b0), w_opB[4:0]};
	       t_result = w_shifter_out;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  SLT:
	    begin
	       t_result = {w_zf, w_signed_A_lt_B};	       
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  SLTU:
	    begin
	       t_result = {w_zf, w_A_lt_B};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  CLZ:
	    begin
	       t_result = w_clz0_zero ? 64'd64 : {57'd0,w_clz0_out};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  CTZ:
	    begin
	       t_result = w_clz0_zero ? 64'd64 : {57'd0,w_ctz0_out};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  CPOP:
	    begin
	       t_result = {57'd0,w_cpop0_out};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end	  
	  
	  SRA:
	    begin
	       t_signed_shift = 1'b1;
	       t_shift_amt = {(mode64 ? w_opB[5] : 1'b0), w_opB[4:0]};
	       t_result = w_shifter_out;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  SRL:
	    begin
	       t_shift_amt = {(mode64 ? w_opB[5] : 1'b0), w_opB[4:0]};	       
	       t_result = w_shifter_out;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  
	  XOR:
	    begin
	       t_result = t_srcA ^ w_opB;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  XNOR:
	    begin
	       t_result = ~(t_srcA ^ w_opB);
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end	  
	  HW_MFPR:
	    begin
	       t_result = t_ipr_rd;
	       t_wr_int_prf = 1'b1;
	       t_pc = w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  HW_MFTL:
	    begin
	       t_result = w_tl_rd;
	       t_wr_int_prf = 1'b1;
	       t_pc = w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  RCRS:
	    begin
	       t_result = {{(`M_WIDTH-1){1'b0}}, r_intr_flag};
	       t_wr_int_prf = int_uop.dst_valid;
	       t_wr_intr_flag = r_start_int;
	       t_pc = w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  HW_MTPR:
	    begin
	       t_wr_ipr = r_start_int;
	       t_pc = w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  HW_RET:
	    begin
	       t_hw_ret = r_start_int;
	       t_pc = {t_srcA[63:2], 2'd0};
	       t_alu_valid = 1'b1;
	    end
	  CALL_PAL:
	    begin
	       /* link = next pc | old palmode; entry PAL_BASE[43:15] | 0x2000 |
		* func<7> << 12 | func<5:0> << 6 (HRM 6.8.1) */
	       t_call_pal = r_start_int;
	       t_result = {w_pc4[63:1], r_palmode};
	       t_wr_int_prf = 1'b1;
	       t_pc = (r_pal_base & PAL_BASE_MASK) | 64'h2000 |
		      {51'd0, int_uop.imm[7], 12'd0} | {52'd0, int_uop.imm[5:0], 6'd0};
	       t_alu_valid = 1'b1;
	    end
	  SRET:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_wr_csr_en = r_start_int;
	       t_wr_csr = t_rd_csr;
	       t_wr_priv = r_start_int;
	       t_priv = {1'b0, r_mstatus[8]};	       
	       t_pc = r_sepc;
	       t_alu_valid = 1'b1;
	    end
	  MRET:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_wr_csr_en = r_start_int;
	       t_wr_csr = t_rd_csr;
	       t_wr_priv = r_start_int;
	       t_priv = w_mpp;
	       t_pc = r_mepc;
	       t_alu_valid = 1'b1;
	    end
	  ECALL:
	    begin
	       t_has_cause = 1'b1;
	       t_cause = r_priv=='d0 ? USER_ECALL :
			 r_priv=='d1 ? SUPERVISOR_ECALL :
			 r_priv=='d2 ? HYPERVISOR_ECALL :
			 MACHINE_ECALL;
	       t_alu_valid = 1'b1;
	    end
	  EBREAK:
	    begin
	       t_has_cause = 1'b1;
	       t_cause = BREAKPOINT;
	       t_alu_valid = 1'b1;
	    end
	  SFENCEVMA:
	    begin
	       t_pc = w_pc4;
	       t_alu_valid = 1'b1;
	       t_clear_tlb = r_start_int;
	    end
	  FENCEI:
	    begin
	       t_pc = w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  WB_CACHES:
	    begin
	       t_pc = w_pc4;
	       t_alu_valid = 1'b1;
	    end	    
	  CSRRW:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_result = t_rd_csr;
	       t_wr_csr_en = r_start_int;
	       t_wr_csr = t_srcA;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	       t_pc = w_pc4;	       
	    end
	  CSRRS:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_result = t_rd_csr;
	       t_wr_csr_en = r_start_int & (int_uop.imm[10:6] != 'd0);
	       t_wr_csr = t_rd_csr | t_srcA;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	       t_pc = w_pc4;	       
	    end
	  CSRRC:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_result = t_rd_csr;
	       t_wr_csr_en = r_start_int & (int_uop.imm[10:6] != 'd0);
	       t_wr_csr = t_rd_csr & (~t_srcA);
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	       t_pc = w_pc4;	       
	    end
	  CSRRWI:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_wr_csr_en = r_start_int;
	       t_wr_csr = {59'd0, int_uop.imm[10:6]};
	       t_result = t_rd_csr;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	       t_pc = w_pc4;
	    end
	  CSRRSI:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_wr_csr_en = (int_uop.imm[10:6] != 'd0)&r_start_int;
	       t_wr_csr = t_rd_csr | {59'd0, int_uop.imm[10:6]};
	       t_result = t_rd_csr;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	       t_pc = w_pc4;
	    end	  
	  CSRRCI:
	    begin
	       t_rd_csr_en = 1'b1;
	       t_wr_csr_en = (int_uop.imm[10:6] != 'd0)&r_start_int;
	       t_wr_csr = t_rd_csr & (~{59'd0, int_uop.imm[10:6]});
	       t_result = t_rd_csr;
	       t_wr_int_prf = int_uop.dst_valid;
	       t_alu_valid = 1'b1;
	       t_pc = w_pc4;
	    end
	  BREAK:
	    begin
	       t_cause = BREAKPOINT;
	    end
	  II:
	    begin
	       t_has_cause = 1'b1;
	       t_cause = ILLEGAL_INSTRUCTION;
	       t_alu_valid = 1'b1;
	    end
	  FETCH_PF:
	    begin
	       t_has_cause = 1'b1;
	       t_cause = FETCH_PAGE_FAULT;
	       t_alu_valid = 1'b1;
	    end
	  default:
	    begin
	       t_has_cause = 1'b1;
	       t_cause = ILLEGAL_INSTRUCTION;
	       t_alu_valid = 1'b1;
	    end
	endcase // case (int_uop.op)
	/* zero-register backstop, as for pipe 1 above */
	t_wr_int_prf = t_wr_int_prf & int_uop.dst_valid;
     end // always_comb



   logic	       t_delegate;

   assign page_table_root = {8'd0, r_satp[43:0], 12'd0};
   
   wire [31:0]	       w_mideleg =	       r_mideleg[31:0];
   wire [15:0]	       w_medeleg = r_medeleg[15:0];
   
   // always_ff@(negedge clk)
   //   begin
   // 	if(int_uop.op == ORCB & t_alu_valid)
   // 	  begin
   // 	     $display("ORCB IN  = %b", t_srcA);
   // 	     $display("ORCB OUT = %b", w_orcb0);
   // 	  end
   //   end
   
   always_comb
     begin
	t_delegate = 1'b0;
	if(r_priv[1]  ==  1'b0)
	  begin
	     t_delegate = irq ? w_mideleg[cause] : w_medeleg[cause[3:0]];
	  end
	exc_pc = t_delegate ? r_stvec : r_mtvec;
	if(r_pal_en)
	  begin
	     /* 21264 PAL entry (HRM Table 6-8) : PAL_BASE[43:15] + the
	      * vector for the cause.  phase 2a routes OPCDEC only */
	     exc_pc = (r_pal_base & PAL_BASE_MASK) |
		      ((cause == ILLEGAL_INSTRUCTION) ? 64'h400 :   /* OPCDEC */
		       (cause == FETCH_PAGE_FAULT) ? 64'h580 :      /* ITB_MISS */
		       (cause == FAULT_FETCH) ? 64'h480 :           /* IACV */
		       (cause == ALPHA_UNALIGN) ? 64'h280 :         /* UNALIGN */
		       (cause == ALPHA_FEN) ? 64'h200 :             /* FEN */
		       (cause == ALPHA_INTERRUPT) ? 64'h680 :       /* INTERRUPT */
		       (cause == ALPHA_ARITH) ? 64'h600 :           /* ARITH */
		       (cause == ALPHA_DFAULT) ? 64'h380 :          /* DFAULT */
		       ((cause == ALPHA_DTBM) & w_exc_vpte) ?
		       (r_i_ctl[15] ? 64'h180 : 64'h100) : /* DTBM_DOUBLE_4 / _3 */
		       (cause == ALPHA_DTBM) ? 64'h300 :            /* DTBM_SINGLE */
		       64'h780);
	  end
     end
   
   always_ff@(posedge clk)
     begin
	r_clear_tlb <= reset ? 1'b0 : t_clear_tlb;
     end

   /* ISUM (HRM 5.2.11, alpha_interp.cc ev6_isum) : enabled external lines
    * EI<38:33> (the board's irq_h lines), software interrupts SI<28:14>, and the
    * AST requests for modes up to the current one (ASTER & ASTRR), placed at
    * <4:3> (kernel / executive) and <10:9> (supervisor / user) */
   logic [63:0] w_isum;
   logic [3:0] t_ast;
   always_comb
     begin
	logic [63:0] t_ier;
	t_ier = r_ier_cm;
	w_isum = ({25'd0, alpha_eir, 33'd0} & t_ier) |
		 (r_sirr & t_ier & 64'h1fffc000);
	t_ast = 4'd0;
	if(t_ier[13])
	  begin
	     t_ast = ((4'd1 << ({2'd0, r_ier_cm[4:3]} + 4'd1)) - 4'd1) &
		     r_pctx[8:5] & r_pctx[12:9];
	  end
	w_isum = w_isum | {53'd0, t_ast[3:2], 4'd0, t_ast[1:0], 3'd0};
     end
   assign alpha_irq = r_pal_en & !r_palmode & (w_isum != 64'd0);
   assign fen = r_pal_en & !r_pctx[2];

   /* VA_FORM / IVA_FORM (HRM 5.1.5, alpha_interp.cc ev6_va_form) */
   function automatic logic [63:0] ev6_va_form(input logic [63:0] vptb, input logic va48,
					       input logic form32, input logic [63:0] va);
      logic [63:0] t_s;
      t_s = va >> 10;
      if(form32)
	begin
	   ev6_va_form = (vptb & 64'hffffffffc0000000) | (t_s & 64'h00000000003ffff8);
	end
      else if(va48)
	begin
	   ev6_va_form = (vptb & 64'hfffff80000000000) | (t_s & 64'h0000003ffffffff8) |
			 (t_s[37] ? 64'h000007c000000000 : 64'd0);
	end
      else
	begin
	   ev6_va_form = (vptb & 64'hfffffffe00000000) | (t_s & 64'h00000001fffffff8);
	end
   endfunction // ev6_va_form

   /* the faulting D-stream op (exc_mminfo) at exception entry */
   wire w_exc_dstream = (cause == ALPHA_UNALIGN) | (cause == ALPHA_DTBM) | (cause == ALPHA_DFAULT);
   wire [5:0] w_exc_opc = exc_mminfo[10:5];
   assign w_exc_vpte = exc_mminfo[15] & (exc_mminfo[13:11] == 3'b010) & (w_exc_opc == 6'h1b);
   wire w_exc_double = (cause == ALPHA_DTBM) & w_exc_vpte;
   /* MM_STAT shows hw_ld as 3, hw_st as 7 */
   wire [5:0] w_exc_mm_opc = (w_exc_opc == 6'h1b) ? 6'h03 : (w_exc_opc == 6'h1f) ? 6'h07 : w_exc_opc;
   /* WR : the op writes memory (stores, stx_c, hw_st) */
   wire w_exc_wr = (w_exc_opc == 6'h0d) | (w_exc_opc == 6'h0e) | (w_exc_opc == 6'h0f) |
		   (w_exc_opc[5:2] == 4'b1001) | (w_exc_opc[5:2] == 4'b1011) | (w_exc_opc == 6'h1f);
   /* the VA the last D-stream fault latched, for VA_FORM (alpha_interp va_form_va) */
   logic [63:0] r_va_form_va;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_va_form_va <= 64'd0;
	  end
	else if(update_csr_exc & r_pal_en & w_exc_dstream)
	  begin
	     r_va_form_va <= tval;
	  end
     end // always_ff@ (posedge clk)

`ifdef PAL_TRACE
   always_ff@(negedge clk)
     begin
	if(update_csr_exc & r_pal_en)
	  begin
	     $display("[PAL] cyc=%0d trap cause=%0d epc=%x tval=%x vec=%x mminfo=%x mmbits=%b",
		      r_cycle, cause, epc, tval, exc_pc, exc_mminfo, exc_mmbits);
	  end
	if(r_dtb_op_valid)
	  begin
	     $display("[PAL] cyc=%0d dtb op %0d data %x asn %x", r_cycle, r_dtb_op, r_dtb_op_data, dtb_ctl.asn);
	  end
     end
`endif

   /* D-stream controls for the l1d (ev6_dxlate) : the DTB0 IPR writes as
    * ev6_tlb ops, registered (DTB_TAG0 -> OP_TAG, PTE0 -> OP_PTE, IS0 -> OP_IS,
    * DTB_IAP -> OP_IAP, DTB_IA -> OP_IA).  array 1 is never looked up */
   logic r_dtb_op_valid;
   logic [2:0] r_dtb_op;
   logic [63:0] r_dtb_op_data;
   /* DTB fill ring : hw_mtpr DTB_TAG0/PTE0 (decode_alpha) are not ordered;
    * each writes its value into its slot (uop.iprw_seq) when it executes,
    * and the slots commit to the TB in program order as the writers retire
    * (TAG0 -> OP_TAG, PTE0 -> OP_PTE).  a flush needs nothing here : core
    * resyncs its alloc sequence and the dead slots are rewritten */
   logic [63:0] r_iprw_val[4];
   logic [3:0]	r_iprw_pte;
   logic [2:0]	r_iprw_commit_seq;
   wire 	w_iprw_exec = r_start_int & (int_uop.op == HW_MTPR) & (int_uop.imm[7:1] == 7'h10);
   wire [1:0] 	w_iprw_cidx = r_iprw_commit_seq[1:0];
   always_ff@(posedge clk)
     begin
	if(w_iprw_exec)
	  begin
	     r_iprw_val[int_uop.iprw_seq[1:0]] <= t_srcA;
	     r_iprw_pte[int_uop.iprw_seq[1:0]] <= int_uop.imm[0];
	  end
	r_iprw_commit_seq <= reset ? 3'd0 : (r_iprw_commit_seq + (retire_iprw_valid ? 3'd1 : 3'd0));
	r_iprw_commit_d <= reset ? 1'b0 : retire_iprw_valid;
     end // always_ff@ (posedge clk)
   always_ff@(posedge clk)
     begin
	r_dtb_op_valid <= reset ? 1'b0 :
			  (retire_iprw_valid |
			   (t_wr_ipr && ((int_uop.imm[7:0] == 8'h24) || (int_uop.imm[7:0] == 8'ha2) ||
					 (int_uop.imm[7:0] == 8'ha3))));
	r_dtb_op <= retire_iprw_valid ? {2'd0, r_iprw_pte[w_iprw_cidx]} :
		    (int_uop.imm[7:0] == 8'ha3) ? 3'd2 :
		    (int_uop.imm[7:0] == 8'ha2) ? 3'd3 :
		    3'd4;
	r_dtb_op_data <= retire_iprw_valid ? r_iprw_val[w_iprw_cidx] : t_srcA;
     end // always_ff@ (posedge clk)
`ifdef VERILATOR
   /* the other DTB ops (DTB_ASN0, IS0, IA) are serializing : they run with
    * the ROB empty, long after the last fill committed */
   always_ff@(negedge clk)
     begin
	if(!reset && retire_iprw_valid && t_wr_ipr &&
	   ((int_uop.imm[7:0] == 8'h24) || (int_uop.imm[7:0] == 8'ha2) || (int_uop.imm[7:0] == 8'ha3)))
	  begin
	     $display("exec: DTB fill commit collides with a serializing DTB op");
	     $finish();
	  end
     end
`endif
   always_comb
     begin
	dtb_ctl.en = r_pal_en;
	dtb_ctl.cm = r_ier_cm[4:3];
	dtb_ctl.altmode = r_dtb_altmode[1:0];
	dtb_ctl.spe = r_m_ctl[3:1];
	dtb_ctl.va48 = r_va_ctl[1];
	dtb_ctl.asn = r_dtb_asn0[63:56];
	dtb_ctl.op_valid = r_dtb_op_valid;
	dtb_ctl.op = r_dtb_op;
	dtb_ctl.op_data = r_dtb_op_data;
     end

   /* ---- 21264 PAL substrate ---- */
   assign pal_en = r_pal_en;
   assign palmode = r_palmode;
   assign shadow_en = r_palmode & r_i_ctl[7];          /* SDE[1] */
   assign cm_kernel = ((r_ier_cm & CM_MASK) == 64'd0);
   assign hw_ok = r_palmode | (r_i_ctl[12] & cm_kernel);  /* HWE */

   /* HW_MFTL (decode_alpha) : the six trap-latched IPRs only */
   assign w_tl_rd = (int_uop.imm[7:0] == IPR_EXC_ADDR) ? r_exc_addr :
			 (int_uop.imm[7:0] == IPR_IVA_FORM) ? ev6_va_form(r_i_ctl, r_i_ctl[15], r_i_ctl[16], r_exc_addr) :
			 (int_uop.imm[7:0] == IPR_EXC_SUM) ? r_exc_sum :
			 (int_uop.imm[7:0] == IPR_MM_STAT) ? r_mm_stat :
			 (int_uop.imm[7:0] == IPR_VA) ? r_va :
			 ev6_va_form(r_va_ctl, r_va_ctl[1], r_va_ctl[2], r_va_form_va);

   /* hw_mfpr (alpha_interp.cc ipr_read) */
   always_comb
     begin
	t_ipr_rd = 64'd0;
	t_ipr_unimpl = 1'b0;
	if(int_uop.imm[7:6] == 2'b01)
	  begin
	     t_ipr_rd = r_pctx;
	  end
	else if(int_uop.imm[7:2] == 6'b000010)
	  begin
	     t_ipr_rd = r_ier_cm;
	  end
	else
	  begin
	     case(int_uop.imm[7:0])
	       IPR_EXC_ADDR:
		 begin
		    t_ipr_rd = r_exc_addr;
		 end
	       IPR_IVA_FORM:
		 begin
		    /* from EXC_ADDR and I_CTL VPTB / VA_48 / VA_FORM_32 */
		    t_ipr_rd = ev6_va_form(r_i_ctl, r_i_ctl[15], r_i_ctl[16], r_exc_addr);
		 end
	       IPR_SIRR:
		 begin
		    t_ipr_rd = r_sirr;
		 end
	       IPR_ISUM:
		 begin
		    t_ipr_rd = w_isum;
		 end
	       IPR_EXC_SUM:
		 begin
		    t_ipr_rd = r_exc_sum;
		 end
	       IPR_PAL_BASE:
		 begin
		    t_ipr_rd = r_pal_base;
		 end
	       IPR_I_CTL:
		 begin
		    /* CHIP_ID [29:24] RO, BIST_FAIL / SL_RCV read 0, VPTB [47:30]
		     * sign-extended; SL_XMIT [13] reads back what was written */
		    t_ipr_rd = (r_i_ctl & 64'h0000ffffc07fbfff) | {34'd0, CHIP_ID[5:0], 24'd0};
		    t_ipr_rd[63:48] = {16{t_ipr_rd[47]}};
		 end
	       IPR_PCTR_CTL:
		 begin
		    t_ipr_rd = r_pctr_ctl;
		 end
	       IPR_I_STAT:
		 begin
		    t_ipr_rd = r_i_stat;
		 end
	       IPR_DTB_ASN0:
		 begin
		    t_ipr_rd = r_dtb_asn0;
		 end
	       IPR_DTB_ALTMODE:
		 begin
		    t_ipr_rd = r_dtb_altmode;
		 end
	       IPR_MM_STAT:
		 begin
		    t_ipr_rd = r_mm_stat;
		 end
	       IPR_M_CTL:
		 begin
		    t_ipr_rd = r_m_ctl;
		 end
	       IPR_DC_STAT:
		 begin
		    t_ipr_rd = r_dc_stat;
		 end
	       IPR_C_DATA:
		 begin
		    t_ipr_rd = r_c_data;
		 end
	       IPR_VA:
		 begin
		    t_ipr_rd = r_va;
		 end
	       IPR_VA_FORM:
		 begin
		    /* from the last D-stream fault VA and VA_CTL VPTB / VA_48 / VA_FORM_32 */
		    t_ipr_rd = ev6_va_form(r_va_ctl, r_va_ctl[1], r_va_ctl[2], r_va_form_va);
		 end
	       IPR_VA_CTL:
		 begin
		    t_ipr_rd = r_va_ctl;
		 end
	       default:
		 begin
		    /* CC (a later phase 2 step) and the write-only IPRs, which
		     * hold no state here : the ISS keeps every index, so the
		     * lockstep checker catches a read of one */
		    t_ipr_unimpl = 1'b1;
		 end
	     endcase
	  end
     end

   /* hw_mtpr (alpha_interp.cc ipr_write) : the masked update of one
    * index; the field-select forms all land in their base IPR */
   always_comb
     begin
	t_ipr_widx = int_uop.imm[7:0];
	t_ipr_wval = t_srcA;
	t_ipr_wmask = 64'hffffffffffffffff;
	if(int_uop.imm[7:6] == 2'b01)
	  begin
	     /* PCTX (5.2.21) : index [4:0] selects ASN, ASTER, ASTRR, PPCE, FPE */
	     t_ipr_widx = IPR_PCTX;
	     t_ipr_wmask = (int_uop.imm[0] ? (64'hff << 39) : 64'd0) |
			   (int_uop.imm[1] ? (64'hf << 5) : 64'd0) |
			   (int_uop.imm[2] ? (64'hf << 9) : 64'd0) |
			   (int_uop.imm[3] ? 64'h2 : 64'd0) |
			   (int_uop.imm[4] ? 64'h4 : 64'd0);
	  end
	else if(int_uop.imm[7:2] == 6'b000010)
	  begin
	     /* IER_CM (5.2.7-5.2.9) : index bit 0 writes CM[4:3], bit 1 IER[38:13] */
	     t_ipr_widx = IPR_IER_CM;
	     t_ipr_wmask = (int_uop.imm[0] ? CM_MASK : 64'd0) | (int_uop.imm[1] ? IER_MASK : 64'd0);
	  end
	else if(int_uop.imm[7:0] == IPR_SIRR)
	  begin
	     t_ipr_wval = t_srcA & 64'h1fffc000;   /* SIR[28:14] */
	  end
	else if((int_uop.imm[7:0] == IPR_I_STAT) || (int_uop.imm[7:0] == IPR_DC_STAT))
	  begin
	     t_ipr_wval = ((int_uop.imm[7:0] == IPR_I_STAT) ? r_i_stat : r_dc_stat) & ~t_srcA;   /* W1C */
	  end
     end

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(r_start_int && (int_uop.op == HW_MFPR) && t_ipr_unimpl)
	  begin
	     $display("exec: hw_mfpr of unimplemented IPR %x at pc %x", int_uop.imm[7:0], r_int_pc);
	  end
	if(t_wr_ipr)
	  begin
	     case(int_uop.imm[7:0])
	       /* cycle counter : a later phase 2 step (alpha_interp.cc ipr_write) */
	       8'hc0, 8'hc1:
		 begin
		    $display("exec: hw_mtpr to IPR %x with unmodelled side effects at pc %x", int_uop.imm[7:0], r_int_pc);
		 end
	       default:
		 begin
		 end
	     endcase
	  end
     end
`endif

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_exc_addr <= 64'd0;
	     r_ier_cm <= 64'd0;
	     r_sirr <= 64'd0;
	     r_exc_sum <= 64'd0;
	     r_pctr_ctl <= 64'd0;
	     r_i_stat <= 64'd0;
	     r_dtb_asn0 <= 64'd0;
	     r_dtb_altmode <= 64'd0;
	     r_mm_stat <= 64'd0;
	     r_m_ctl <= 64'd0;
	     r_dc_stat <= 64'd0;
	     r_c_data <= 64'd0;
	     r_pctx <= 64'd0;
	     r_va <= 64'd0;
	     r_va_ctl <= 64'd0;
	     r_pal_en <= reset_pal_en;
	     r_pal_base <= reset_pal_base;
	     r_i_ctl <= reset_i_ctl;
	  end
	else if(update_csr_exc & r_pal_en)
	  begin
	     /* exception entry (HRM 6.8.2) : EXC_ADDR <- pc | old palmode;
	      * IACV clears EXC_SUM (alpha_interp.cc ev6_ixlate) */
	     r_exc_addr <= {epc[63:2], 1'b0, r_palmode};
	     if(cause == FAULT_FETCH)
	       begin
		  r_exc_sum <= 64'd0;
	       end
	     if(cause == ALPHA_ARITH)
	       begin
		  r_exc_sum <= exc_fpsum;
	       end
	     if(w_exc_dstream)
	       begin
		  /* alpha_interp.cc ev6_dfault : VA, MM_STAT {opcode, FOW, FOR,
		   * ACV, WR}, EXC_SUM REG = Ra.  a VPTE double miss leaves VA
		   * and MM_STAT alone (HRM 5.3.8) */
		  r_exc_sum <= {51'd0, exc_mminfo[4:0], 8'd0};
		  if(!w_exc_double)
		    begin
		       r_va <= tval;
		       r_mm_stat <= {54'd0, w_exc_mm_opc, exc_mmbits, w_exc_wr};
		    end
	       end
	  end
	else if(t_wr_ipr)
	  begin
	     /* EXC_ADDR, EXC_SUM, MM_STAT and VA are hardware-written; the
	      * write-only IPRs act through their side effects */
	     case(t_ipr_widx)
	       IPR_PCTX:
		 begin
		    r_pctx <= (r_pctx & ~t_ipr_wmask) | (t_ipr_wval & t_ipr_wmask);
		 end
	       IPR_IER_CM:
		 begin
		    r_ier_cm <= (r_ier_cm & ~t_ipr_wmask) | (t_ipr_wval & t_ipr_wmask);
		 end
	       IPR_SIRR:
		 begin
		    r_sirr <= t_ipr_wval;
		 end
	       IPR_PAL_BASE:
		 begin
		    r_pal_base <= t_ipr_wval;
		 end
	       IPR_I_CTL:
		 begin
		    r_i_ctl <= t_ipr_wval;
		 end
	       IPR_PCTR_CTL:
		 begin
		    r_pctr_ctl <= t_ipr_wval;
		 end
	       IPR_I_STAT:
		 begin
		    r_i_stat <= t_ipr_wval;
		 end
	       IPR_DTB_ASN0:
		 begin
		    r_dtb_asn0 <= t_ipr_wval;
		 end
	       IPR_DTB_ALTMODE:
		 begin
		    r_dtb_altmode <= t_ipr_wval;
		 end
	       IPR_M_CTL:
		 begin
		    r_m_ctl <= t_ipr_wval;
		 end
	       IPR_DC_STAT:
		 begin
		    r_dc_stat <= t_ipr_wval;
		 end
	       IPR_C_DATA:
		 begin
		    r_c_data <= t_ipr_wval;
		 end
	       IPR_VA_CTL:
		 begin
		    r_va_ctl <= t_ipr_wval;
		 end
	       default:
		 begin
		 end
	     endcase
	  end
	else if(fp_retired & r_pal_en)
	  begin
	     r_exc_sum <= 64'd0;
	  end
     end // always_ff@ (posedge clk)

   /* I-stream controls for l1i_2way (ev6_ixlate) : the ITB IPR writes
    * (HRM 5.2.1-5.2.5) as ev6_tlb ops, registered.  ITB_IAP (idx 2) is
    * OP_IAP (3), ITB_IA (idx 3) is OP_IA (2) */
   logic r_itb_op_valid;
   logic [2:0] r_itb_op;
   logic [63:0] r_itb_op_data;
   always_ff@(posedge clk)
     begin
	r_itb_op_valid <= reset ? 1'b0 : (t_wr_ipr && (int_uop.imm[7:0] <= 8'h04));
	r_itb_op <= (int_uop.imm[2:0] == 3'd2) ? 3'd3 :
		    (int_uop.imm[2:0] == 3'd3) ? 3'd2 :
		    int_uop.imm[2:0];
	r_itb_op_data <= t_srcA;
     end
   always_comb
     begin
	/* no PAL image (the syscall-emulated co-sim) : fetch stays physical */
	itb_ctl.palmode = r_palmode | !r_pal_en;
	itb_ctl.cm = r_ier_cm[4:3];
	itb_ctl.spe = r_i_ctl[5:3];
	itb_ctl.va48 = r_i_ctl[15];
	itb_ctl.asn = r_pctx[46:39];
	itb_ctl.op_valid = r_itb_op_valid;
	itb_ctl.op = r_itb_op;
	itb_ctl.op_data = r_itb_op_data;
     end

   always_comb
     begin
	n_palmode = r_palmode;
	if(update_csr_exc & r_pal_en)
	  begin
	     n_palmode = 1'b1;
	  end
	else if(t_hw_ret)
	  begin
	     n_palmode = t_srcA[0];
	  end
	else if(t_call_pal)
	  begin
	     n_palmode = 1'b1;
	  end
     end

   always_ff@(posedge clk)
     begin
	r_palmode <= reset ? reset_palmode : n_palmode;
     end

   logic r_priv_update0, r_priv_update;
   assign priv_update = r_priv_update;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_priv_update0 <= 1'b0;
	     r_priv_update <= 1'b0;
	  end
	else
	  begin
	     r_priv_update0 <= update_csr_exc|t_wr_priv;
	     r_priv_update <= r_priv_update0;
	  end
     end
   
   always_comb
     begin
	n_priv = r_priv;
	if(update_csr_exc)
	  begin
	     n_priv = t_delegate ? 'd1 : 'd3;
	  end
	else if(t_wr_priv)
	  begin
	     n_priv = t_priv;
	  end	
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin /* begin in machine priv mode */
`ifdef VERILATOR
	     /* verilator lint_off WIDTH */
	     r_priv <= load_priv();
	     /* verilator lint_on WIDTH */
`else
	     r_priv <= 2'd3;
`endif
	  end
	else
	  begin
	     r_priv <= n_priv;	    
	  end
     end // always_ff@ (posedge clk)

   // always_ff@(negedge clk)
   //   begin
   // 	if(r_priv != n_priv)
   // 	  begin
   // 	     $display("cycle %d, priv change %d -> %d, update_csr_exc %b, wr_priv %b\n", 
   // 		      r_cycle, r_priv, n_priv, update_csr_exc, t_wr_priv);
   // 	  end
   //   end
   

   logic [3:0] r_rd_pc_idx, n_rd_pc_idx;
   logic [3:0] r_wr_pc_idx, n_wr_pc_idx;
   logic [7:0] r_pc_buf [7:0];
   
   
   always_comb
     begin
	n_wr_pc_idx = r_wr_pc_idx;
	n_rd_pc_idx = r_rd_pc_idx;
	t_push_putchar = t_wr_csr_en & (RDBRANCH_CSR == int_uop.imm[5:0]);
	if(t_push_putchar)
	  begin
	     n_wr_pc_idx = r_wr_pc_idx + 'd1;
	  end
	if(putchar_fifo_pop)
	  begin
	     n_rd_pc_idx = r_rd_pc_idx + 'd1;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	r_wr_pc_idx <= reset ? 'd0 : n_wr_pc_idx;
	r_rd_pc_idx <= reset ? 'd0 : n_rd_pc_idx;
     end

   always_ff@(posedge clk)
     begin
	if(t_push_putchar)
	  begin
	     r_pc_buf[r_wr_pc_idx[2:0]] <= t_wr_csr[7:0];
	  end
     end
   assign putchar_fifo_out = r_pc_buf[r_rd_pc_idx[2:0]];
   assign putchar_fifo_empty = r_wr_pc_idx == r_rd_pc_idx;
   wire w_putchar_fifo_full = (r_wr_pc_idx[2:0] == r_rd_pc_idx[2:0]) & (r_wr_pc_idx[3] != r_rd_pc_idx[3]);
   assign putchar_fifo_wptr = r_wr_pc_idx;
   assign putchar_fifo_rptr = r_rd_pc_idx;
   

   always_comb
     begin
	t_rd_csr = 'd0;
	case(int_uop.imm[5:0])
	  SSTATUS:
	    t_rd_csr = r_mstatus & 64'h3000de133;
	  SIE:
	    t_rd_csr = r_mie & r_mideleg;
	  STVEC:
	    t_rd_csr = r_stvec;
	  SSCRATCH:
	    t_rd_csr = r_sscratch;
	  SEPC:
	    t_rd_csr = r_sepc;
	  SCAUSE:
	    t_rd_csr = r_scause;
	  SCOUNTEREN:
	    t_rd_csr = r_scounteren;
	  STVAL:
	    t_rd_csr = r_stval;
	  SIP:
	    t_rd_csr = r_mip & r_mideleg;
	  SATP:
	    t_rd_csr = r_satp;
	  MSTATUS:
	    t_rd_csr = r_mstatus;
	  MCAUSE:
	    t_rd_csr = r_mcause;
	  MCOUNTEREN:
	    t_rd_csr = r_mcounteren;
	  MISA:
	    t_rd_csr = r_misa;
	  MTVEC:
	    t_rd_csr = r_mtvec;
	  MIE:
	    t_rd_csr = r_mie;
	  MIDELEG:
	    t_rd_csr = r_mideleg;
	  MEDELEG:
	    t_rd_csr = r_medeleg;
	  MEPC:
	    t_rd_csr = r_mepc;
	  MSCRATCH:
	    t_rd_csr = r_mscratch;
	  MIP:
	    t_rd_csr = r_mip;
	  PMPADDR0:
	    t_rd_csr = r_pmpaddr0;
	  PMPADDR1:
	    t_rd_csr = r_pmpaddr1;
	  PMPADDR2:
	    t_rd_csr = r_pmpaddr2;
	  PMPADDR3:
	    t_rd_csr = r_pmpaddr3;
	  PMPCFG0:
	    t_rd_csr = r_pmpcfg0;
	  RDBRANCH_CSR:
	    begin
	       t_rd_csr = {63'd0, w_putchar_fifo_full};
	    end
	  RDFAULTEDBRANCH_CSR:
	    t_rd_csr = 'd0;
	  RDTIME_CSR:
	    begin
	       t_rd_csr = r_mtime;
	    end
	  RDL1DTLBHIT_CSR:
	    t_rd_csr = counters.dtlb_hits;
	  RDL1DTLBACCESS_CSR:
	    t_rd_csr = counters.dtlb_accesses;
	  RDL1ITLBHIT_CSR:
	    t_rd_csr = counters.itlb_hits;
	  RDL1ITLBACCESS_CSR:
	    t_rd_csr = counters.itlb_accesses;
	  RDL1DHIT_CSR:
	    t_rd_csr = counters.l1d_hits;
	  RDL1DACCESS_CSR:
	    t_rd_csr = counters.l1d_accesses;
	  RDL1IHIT_CSR:
	    t_rd_csr = counters.l1i_hits;
	  RDL1IACCESS_CSR:
	    t_rd_csr = counters.l1i_accesses;
	  RDL2HIT_CSR:
	    t_rd_csr = counters.l2_hits;
	  RDL2ACCESS_CSR:
	    t_rd_csr = counters.l2_accesses;
	  	  
	  default:
	    begin
`ifdef VERILATOR
	       if(t_rd_csr_en)
		 begin
		    $display("read csr %d unimplemented for pc %x", int_uop.imm[5:0], r_int_pc);
		    $stop();
		 end
`endif
	    end
	endcase
     end // always_comb

   logic r_satp_armed;
   logic n_paging_active;
   always_comb
     begin
	n_paging_active = r_satp_armed & (!r_priv[1]);
     end
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_paging_active <= 1'b0;
	  end
	else
	  begin
	     r_paging_active <= n_paging_active;
	  end
     end // always_ff@ (posedge clk)

   //always_ff@(negedge clk)
   //begin
   //if(r_paging_active != n_paging_active)
   //	  $display("paging switch to %b from %b at %d", n_paging_active, r_paging_active, r_cycle);
   //end


   
   
   wire [3:0] w_mret_mstatus_b30 = 
	      w_mpp == 2'd0 ? {r_mstatus[3:1], w_mpie} :
	      w_mpp == 2'd1 ? {r_mstatus[3:2], w_mpie, r_mstatus[0]} :
	      w_mpp == 2'd2 ? {r_mstatus[3], w_mpie, r_mstatus[1:0]} :
	      {w_mpie, r_mstatus[2:0]};

   wire [1:0] w_sret_mstatus_b10 = 
	      w_spp ? {w_spie, r_mstatus[0]} : {r_mstatus[1], w_spie};

	      
   wire [63:0] w_mret_mstatus = {r_mstatus[63:13],
				 2'd0,
				 r_mstatus[10:8],
				 1'b1, /*mpie*/
				 r_mstatus[6:4],
				 w_mret_mstatus_b30
				 };

   wire [63:0] w_sret_mstatus = {r_mstatus[63:9],
				 1'd0, /* spp */
				 r_mstatus[7:6],
				 1'b1, /*spie*/
				 r_mstatus[4:2],
				 w_sret_mstatus_b10
				 };

   wire w_ie = 
	r_priv == 2'd0 ? r_mstatus[0] :
	r_priv == 2'd1 ? r_mstatus[1] :
	r_priv == 2'd2 ? r_mstatus[2] :
	r_mstatus[3];
   
   wire [63:0] w_exc_del_mstatus = {r_mstatus[63:9],
				    /* spp */ r_priv[0],
				    r_mstatus[7:6],
				    /* spie */ w_ie,
				    r_mstatus[4:2],
				    /* sie */ 1'b0,
				    r_mstatus[0]
				    };

   wire [63:0] w_exc_mstatus = {r_mstatus[63:13],
				/* mpp */ r_priv,
				r_mstatus[10:8],
				/* mpie */ w_ie, //bit 7
				r_mstatus[6:4],
				1'b0, /* mie */
				r_mstatus[2:0]
				};

   
   logic [63:0]	r_foo;
   always_ff@(posedge clk)
     begin
	r_foo <= reset ? 'd0 : r_mstatus;
     end
   //always_ff@(negedge clk)
   //begin
   //if(r_start_int && int_uop.op == MRET)
   ///	  begin
   //$display("MRET to %x from %x at cycle %d, mstatus %x old %x",
   //		      r_mepc, int_uop.pc, r_cycle, w_mret_mstatus, r_mstatus);
   //end
   //if(r_start_int && int_uop.op == SRET)
   //begin
   //   $display("SRET to %x from %x at cycle %d, mstatus %x",
   //	      r_mepc, int_uop.pc, r_cycle, w_mret_mstatus);
   //end	
   //end

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
`ifdef VERILATOR
	     r_mtime <= load_icnt();
`else
	     r_mtime <= 'd0;
`endif
	  end
	else
	  begin
`ifdef TIME_IS_INST_RET
	     r_mtime <= r_retired_insns;	     
`else
	     r_mtime <= r_mtime + 'd1;	     
`endif
	  end	
     end // always_ff@ (posedge clk)
   
   
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
`ifdef VERILATOR
	     r_scounteren <= load_scounteren();
	     r_satp <= load_satp();
	     r_stval <= load_stval();
	     r_scause <= load_scause();
	     r_sepc <= load_sepc();
	     r_mcause <= load_mcause();
	     r_mie <= load_mie();
	     r_mip <= load_mip();
	     r_mstatus <= load_mstatus();
	     r_stvec <= load_stvec();
	     r_mtvec <= load_mtvec();
	     r_mcounteren <= load_mcounteren();
	     r_mideleg <= load_mideleg();
	     r_medeleg <= load_medeleg();
	     r_sscratch <= load_sscratch();
	     r_mscratch <= load_mscratch();
	     r_mepc <= load_mepc();
	     r_mtval <= load_mtval();
	     /* verilator lint_off WIDTH */	     
	     r_satp_armed <= is_satp_armed();
	     /* verilator lint_on WIDTH */	     
`else
	     r_scounteren <= 'd0;
	     r_satp <= 'd0;
	     //r_stval <= 'd0;
	     //r_scause <= 'd0;
	     //r_sepc <= 'd0;
	     //r_mcause <= 'd0;
	     r_mie <= 'd0;
	     r_mip <= 'd0;
	     r_mstatus <= 64'ha00000000;
	    // r_mtvec <= 'd0;
	    // r_stvec <= 'd0;
	     r_mcounteren <= 'd0;
	     //r_mideleg <= 'd0;
	     //r_medeleg <= 'd0;
	     //r_sscratch <= 'd0;
	     //r_mscratch <= 'd0;
	     //r_mepc <= 'd0;
	     //r_mtval <= 'd0;
	     r_satp_armed <= 1'b0;
`endif // !`ifdef VERILATOR
	     r_pmpaddr0 <= 'd0;
	     r_pmpaddr1 <= 'd0;
	     r_pmpaddr2 <= 'd0;
	     r_pmpaddr3 <= 'd0;
	     r_pmpcfg0 <= 'd0;
	     r_misa <= 64'h8000000000141101;
	     
	  end // if (reset)
	else if(update_csr_exc)
	  begin
	     //$display("trapping, delegate = %b, epc = %x, tval %x, cause %d, r_priv %d", t_delegate, epc, tval, cause, r_priv);
	     if(t_delegate)
	       begin
		  //$display("delegate cause %x, tval %x, epc %x, mstatus %x",
		  //cause, tval, epc, w_exc_del_mstatus);
		  r_scause <= {irq, 58'd0, cause};
		  r_stval <= tval;
		  r_sepc <= epc;
		  r_mstatus <= w_exc_del_mstatus;
	       end
	     else
	       begin
		  r_mcause <= {irq, 58'd0, cause};
		  r_mtval <= tval;
		  r_mepc <= epc;
		  r_mstatus <= w_exc_mstatus;
	       end
	  end
	else if(t_wr_csr_en)
	  begin
	     case(int_uop.imm[5:0])
	       SSTATUS:
		 begin
		    r_mstatus <= (t_wr_csr & 64'hde133) | (r_mstatus & (~(64'hde133)));
		 end
	       SIE:
		 r_mie <= (r_mie & ~(r_mideleg)) | (t_wr_csr & r_mideleg);	       
	       STVEC:
		 r_stvec <= t_wr_csr;
	       SSCRATCH:
		 begin
		    r_sscratch <= t_wr_csr;
		 end
	       SEPC:
		 r_sepc <= t_wr_csr;
	       SCOUNTEREN:
		 r_scounteren <= t_wr_csr;
	       SCAUSE:
		 r_scause <= t_wr_csr;
	       STVAL:
		 r_stval <= t_wr_csr;
	       SIP:
		 r_mip <= (r_mip & ~(r_mideleg)) | (t_wr_csr & r_mideleg);
	       SATP:
		 begin
		    if((t_wr_csr[63:60] == 4'h8) && (t_wr_csr[59:44] == 'd0))
		      begin
			 r_satp_armed <= 1'b1;
			 r_satp <= t_wr_csr;
		      end
		    else if(t_wr_csr[63:60] == 4'h0)
		      begin
			 r_satp_armed <= 1'b0;			 
			 r_satp <= t_wr_csr;
		      end
		 end
	       MSTATUS:
		 begin
		    if(int_uop.op == MRET)
		      begin
			 //mpp : bits 12:11
			 //mpie : bit 7
			 r_mstatus <= w_mret_mstatus;
		      end
		    else if(int_uop.op == SRET)
		      begin
			 r_mstatus <= w_sret_mstatus;
		      end
		    else
		      begin
			 r_mstatus <= (t_wr_csr & 64'he79bb) | (r_mstatus & 64'hfffffffffff18644);
		      end
		 end
	       MCOUNTEREN:
		 r_mcounteren <= t_wr_csr;
	       MISA:
		 r_misa <= t_wr_csr;
	       MTVEC:
		 r_mtvec <= t_wr_csr;
	       MIE:
		 begin
		    r_mie <= t_wr_csr;
		 end
	       MIP:
		 r_mip <= t_wr_csr;
	       MCAUSE:
		 r_mcause <= t_wr_csr;
	       MEDELEG:
		 r_medeleg <= t_wr_csr;
	       MIDELEG:
		 r_mideleg <= t_wr_csr;
	       MSCRATCH:
		 r_mscratch <= t_wr_csr;
	       MEPC:
		 r_mepc <= t_wr_csr;
	       PMPADDR0:
		 r_pmpaddr0 <= t_wr_csr;
	       PMPADDR1:
		 r_pmpaddr1 <= t_wr_csr;
	       PMPADDR2:
		 r_pmpaddr2 <= t_wr_csr;
	       PMPADDR3:
		 r_pmpaddr3 <= t_wr_csr;
	       PMPCFG0:
		 r_pmpcfg0 <= t_wr_csr;
	       RDBRANCH_CSR:
		 begin
		    //csr_putchar(t_wr_csr[7:0]);
		 end
`ifdef VERILATOR
	       RDFAULTEDBRANCH_CSR:
		 begin
		    term_sim();
		 end
`endif	       	       
	       default:
		 begin
`ifdef VERILATOR		 		    
		    $display("write csr implement %d for pc %x opcode %d", 
			     int_uop.imm[5:0], r_int_pc, int_uop.op);
		    $stop();
`endif		    
		 end

	     endcase // case (int_uop.imm[4:0])
	  end // if (t_wr_csr_en)
	else if(mtimecmp_val)
	  begin
	     /* $display("mtimecmp write at cycle %d", r_cycle); */
	     r_mip <= {r_mip[63:8], 1'b0, r_mip[6:0]};
	  end
	else if(w_mtip)
	  begin
	     // if(r_mip[7] == 1'b0)
	     //   begin
	     // 	  $display("setting timer irq pending at cycle %d", r_cycle);
	     //   end
	     r_mip <= {r_mip[63:8], 1'b1, r_mip[6:0]};
	  end
	 // else if(1'b1)
	 // begin
	 //    r_mip <= 64'd128;
	 // end
     end // always_ff@ (posedge clk)

   


   /* the LSU reads store data itself (see the LSU block) */
   always_comb
     begin
	/* store-data complete (the ROB's retire gate) : an LSU data capture */
	core_store_data_ptr = r_sd_rob;
	core_store_data_ptr_valid = r_sd_go;
     end
   //cases were address wraps the cacheline

   /* ---------------- LSU (r9999 exec.sv, PALCODE.md 2e) ----------------
    * entry classes, by op at allocation :
    *   simple load (r_mem_sched_ld) : held from issue until its data returns;
    *     a block parks it (code in r_mem_sched_blk) until its wake condition.
    *   plain store (r_mem_sched_st, incl. stx_c) : address pass at issue (PA
    *     and mask land in the l1d store buffer, the ROB entry is acked), data
    *     captured separately when its source is ready, held until it retires,
    *     then committed oldest store first and freed when the l1d has written
    *     it.  stx_c (r_mem_sched_old1) also issues only when oldest : it checks
    *     the lock on its address pass.
    *   move (r_mem_sched_mv : itofx / ftoix) : borrows the mem pipe as the path
    *     between the register files.  touches no memory, so it issues as soon as
    *     its source is ready, past anything older, and leaves at issue.
    *   strict (everything else : ldx_l) : issues only when every older entry
    *     is gone and leaves at issue.
    * ordering : an entry may issue only when no older entry is pending (a
    * strict op, or a store whose address pass has not issued), so every older
    * store has its PA in the store buffer before a load reaches the l1d. */
   localparam logic [N_MEM_SCHED_ENTRIES-1:0] MEM_SCHED_USABLE = {N_MEM_SCHED_ENTRIES{1'b1}};

   /* source A (the address base) : axpcore's per-entry ready bit with the
    * same wakeup sources as the old scheduler, except that a multiply wakes
    * its dependents a cycle after it completes : there is no multiply bypass
    * to the mem pipe, so they read the PRF.  it stays set once ready, so an
    * entry the l1d blocked re-issues without waiting on it again */
   always_comb
     begin
	t_mem_alloc_srcA_match = (
				  (mem_rsp_dst_valid & (mem_rsp_dst_ptr == t_mem_uq.srcA)) |
				  (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == t_mem_uq.srcA)) |
				  (r_start_int & t_wr_int_prf & (int_uop.dst == t_mem_uq.srcA))
				  );
     end
   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin : mem_srcA
	   always_comb
	     begin
		t_mem_srcA_match[i] = (
				       (mem_rsp_dst_valid & (mem_rsp_dst_ptr == r_mem_sched_uops[i].srcA)) |
				       (r_mul_complete & (r_mul_prf_ptr == r_mem_sched_uops[i].srcA)) |
				       (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == r_mem_sched_uops[i].srcA)) |
				       (r_start_int & t_wr_int_prf & (int_uop.dst == r_mem_sched_uops[i].srcA))
				       );
	     end
	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_mem_srcA_rdy[i] <= 1'b0;
		  end
		else if(t_mem_alloc_entry[i])
		  begin
		     r_mem_srcA_rdy[i] <= (!t_mem_uq.srcA_valid | !r_prf_inflight[t_mem_uq.srcA] | t_mem_alloc_srcA_match);
		  end
		else if(r_mem_sched_valid[i])
		  begin
		     r_mem_srcA_rdy[i] <= r_mem_srcA_rdy[i] | t_mem_srcA_match[i];
		  end
	     end // always_ff@ (posedge clk)
	end // block: mem_srcA
   endgenerate

   /* source B (store data, int or FP, and ftoix's FP source) : set on the edge
    * that clears the source's in-flight bit, as its producer writes the
    * register file, so the read a cycle later sees the value (no bypass) */
   wire 	w_int_wr = (r_start_int & t_wr_int_prf) | t_mul_complete;
   wire [`LG_PRF_ENTRIES-1:0] w_int_wr_ptr = t_mul_complete ? w_mul_prf_ptr : int_uop.dst;
   always_comb
     begin
	t_mem_alloc_srcB_match = t_mem_uq.fp_srcB_valid ?
				 (!r_fp_prf_inflight[t_mem_uq.srcB] |
				  (t_wr_fp_prf & (t_fp_dst == t_mem_uq.srcB)) |
				  (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == t_mem_uq.srcB))) :
				 (!r_prf_inflight[t_mem_uq.srcB] |
				  (w_int_wr & (w_int_wr_ptr == t_mem_uq.srcB)) |
				  (mem_rsp_dst_valid & (mem_rsp_dst_ptr == t_mem_uq.srcB)) |
				  (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == t_mem_uq.srcB)));
     end // always_comb
   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin : mem_srcB
	   always_comb
	     begin
		t_mem_srcB_match[i] = r_mem_sched_uops[i].fp_srcB_valid ?
				      ((t_wr_fp_prf & (t_fp_dst == r_mem_sched_uops[i].srcB)) |
				       (mem_rsp_fp_dst_valid & (mem_rsp_dst_ptr == r_mem_sched_uops[i].srcB))) :
				      ((w_int_wr & (w_int_wr_ptr == r_mem_sched_uops[i].srcB)) |
				       (mem_rsp_dst_valid & (mem_rsp_dst_ptr == r_mem_sched_uops[i].srcB)) |
				       (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == r_mem_sched_uops[i].srcB)));
	     end // always_comb
	   always_ff@(posedge clk)
	     begin
		if(t_mem_alloc_entry[i])
		  begin
		     r_mem_srcB_rdy[i] <= !(t_mem_uq.srcB_valid | t_mem_uq.fp_srcB_valid) | t_mem_alloc_srcB_match;
		  end
		else
		  begin
		     r_mem_srcB_rdy[i] <= r_mem_srcB_rdy[i] | t_mem_srcB_match[i];
		  end
	     end // always_ff@ (posedge clk)
	end // block: mem_srcB
   endgenerate

   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin : mem_rdy
	   always_comb
	     begin
		t_mem_entry_rdy[i] = r_mem_sched_valid[i] && !r_mem_sched_issued[i] &&
				     (r_mem_sched_blk[i] == BLK_NONE) &&
				     !(mem_q_next_full || mem_q_full) && !t_flash_clear &&
				     (r_mem_srcA_rdy[i] | t_mem_srcA_match[i]) &&
				     /* ftoix : the FP source, read with no bypass */
				     !(r_mem_sched_mv[i] && !r_mem_srcB_rdy[i]);
		t_mem_elig[i] = t_mem_entry_rdy[i] &
				(r_mem_sched_mv[i] ? 1'b1 :
				 (t_mem_strict[i] | r_mem_sched_old1[i]) ? ((|r_mem_sched_matrix[i]) == 1'b0) :
				 ((|(r_mem_sched_matrix[i] & t_mem_pending)) == 1'b0));
		/* retired store, no older store still to commit, data in the l1d :
		 * commit it (commits stay in program order through the FIFO and the
		 * l1d MQ, so they pipeline back to back) */
		t_mem_cmt_rdy[i] = t_mem_st_live[i] && r_mem_sched_ret[i] && r_mem_sched_sd_ok[i] && !r_mem_sched_cmt[i] &&
				   ((|(r_mem_sched_matrix[i] & t_mem_st_live & ~r_mem_sched_cmt)) == 1'b0) &&
				   !(mem_q_next_full || mem_q_full);
		/* store data source ready : read through the store-data PRF port */
		t_mem_sd_rdy[i] = t_mem_st_live[i] && !r_mem_sched_sd_sel[i] && !t_flash_clear &&
				  r_mem_srcB_rdy[i];
		t_mem_st_retire[i] = t_mem_st_live[i] && r_mem_sched_issued[i] && !r_mem_sched_ret[i] &&
				     ((retired_rob_ptr_valid && (r_mem_sched_uops[i].rob_ptr == retired_rob_ptr)) ||
				      (retired_rob_ptr_two_valid && (r_mem_sched_uops[i].rob_ptr == retired_rob_ptr_two)));
		/* LSU-owned blocks release when the stores they wait on have drained
		 * (or, for BLK_SB_DATA, have their data); an uncached load waits for
		 * the ROB head */
		t_blk_release[i] = ((r_mem_sched_blk[i] == BLK_UNCACHEABLE) &&
				    head_of_rob_ptr_valid && (head_of_rob_ptr == r_mem_sched_uops[i].rob_ptr)) ||
				   ((r_mem_sched_blk[i] == BLK_SB_CONFLICT) && ((r_mem_sched_blk_st[i] & ~t_mem_free_entry) == 'd0)) ||
				   ((r_mem_sched_blk[i] == BLK_SB_DATA) &&
				    ((r_mem_sched_blk_st[i] & ~t_mem_free_entry & ~r_mem_sched_sd_ok) == 'd0));
	     end // always_comb
	   assign w_mem_sched_oldest_ready[i] = t_mem_elig[i] & (~(|(t_mem_elig & r_mem_sched_matrix[i])));
	end // block: mem_rdy
   endgenerate

   find_first_set#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_alloc( .in(~r_mem_sched_valid & MEM_SCHED_USABLE),
							       .y(t_mem_sched_alloc_ptr));
   find_first_set#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_select( .in(w_mem_sched_oldest_ready),
								.y(t_mem_sched_pick_ptr));
   find_first_set#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_cmt( .in(t_mem_cmt_rdy),
							     .y(t_mem_cmt_ptr));
   find_first_set#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_sd( .in(t_mem_sd_rdy),
							    .y(t_mem_sd_ptr));

   always_comb
     begin
	/* a memory op translates through the DTB : it leaves the (in order)
	 * mem uq only once every older DTB_TAG0/PTE0 has committed, so it
	 * never misses on a fill still in flight (a second refill would make a
	 * duplicate TB entry) */
	t_pop_mem_uq = (!t_mem_uq_empty) & ((&r_mem_sched_valid) == 1'b0) & (!t_flash_clear) &
		       (t_mem_uq.iprw_seq == r_iprw_commit_seq);
     end

   /* restart color (rv64core's r_restart_counter, 1 bit) */
   always_ff@(posedge clk)
     begin
	r_restart_color <= reset ? 1'b0 : (restart_complete ? !r_restart_color : r_restart_color);
     end
   assign restart_color = r_restart_color;

   /* colors still on their way to the l1d : the AGU stage and the request FIFO
    * (commits are never dead, so their color does not matter) */
   always_comb
     begin
	logic [`LG_MQ_ENTRIES:0] t_cnt, t_p;
	mem_color_pending = 2'd0;
	if(r_mem_ready && !r_mem_uq_commit)
	  begin
	     mem_color_pending[r_mem_uq_color] = 1'b1;
	  end
	t_cnt = r_mq_tail_ptr - r_mq_head_ptr;
	for(integer i = 0; i < N_MQ_ENTRIES; i = i + 1)
	  begin
	     t_p = r_mq_head_ptr + i[`LG_MQ_ENTRIES:0];
	     if((i < t_cnt) && !r_mem_q[t_p[`LG_MQ_ENTRIES-1:0]].commit)
	       begin
		  mem_color_pending[r_mem_q[t_p[`LG_MQ_ENTRIES-1:0]].restart_id] = 1'b1;
	       end
	  end
     end // always_comb

   /* entry classes (registered state only) */
   always_comb
     begin
	t_mem_strict = r_mem_sched_valid & ~r_mem_sched_ld & ~r_mem_sched_st & ~r_mem_sched_mv;
	t_mem_st_live = r_mem_sched_valid & r_mem_sched_st;
	t_mem_pending = t_mem_strict | (t_mem_st_live & ~r_mem_sched_issued);
     end // always_comb

   always_comb
     begin
	/* one issue per cycle into the mem pipe : loads / address passes first
	 * (when the LSU fills with retired stores nothing else is ready, so
	 * commits cannot starve) */
	t_mem_issue_addr = |w_mem_sched_oldest_ready;
	t_mem_issue_cmt = (|t_mem_cmt_rdy) & !t_mem_issue_addr;
	t_mem_issue = t_mem_issue_cmt | t_mem_issue_addr;
	t_mem_sched_select_ptr = t_mem_issue_cmt ? t_mem_cmt_ptr : t_mem_sched_pick_ptr;
	t_picked_mem_uop = r_mem_sched_uops[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	/* store data capture : the store-data PRF read port (port 3) */
	t_sd_go = |t_mem_sd_rdy;
	t_sd_src = r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].srcB;
	t_mem_alloc_entry = 'd0;
	t_mem_select_entry = 'd0;
	if(t_pop_mem_uq)
	  begin
	     t_mem_alloc_entry[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_mem_issue)
	  begin
	     t_mem_select_entry[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	/* freed : a strict op or a move at issue, a simple load at its data response, a
	 * plain store when the l1d has written it */
	t_mem_free_entry = t_mem_select_entry & (t_mem_strict | r_mem_sched_mv) & {N_MEM_SCHED_ENTRIES{t_mem_issue_addr}};
	if(mem_rsp_valid && mem_rsp_lsu_hold && r_mem_sched_ld[mem_rsp_lsu_idx])
	  begin
	     t_mem_free_entry[mem_rsp_lsu_idx] = 1'b1;
	  end
	if(mem_st_done_valid)
	  begin
	     t_mem_free_entry[mem_st_done_idx] = 1'b1;
	  end
	t_mem_free_entry = t_mem_free_entry & r_mem_sched_valid;
	t_mem_sched_mask_valid = r_mem_sched_valid & (~t_mem_free_entry);
	t_mem_uq_generic_load = (t_mem_uq.op == LW) | (t_mem_uq.op == LD) |
				(t_mem_uq.op == LBU) | (t_mem_uq.op == LHU) |
				(t_mem_uq.op == LDQU) | (t_mem_uq.op == LDS) |
				(t_mem_uq.op == PREFETCH_R);
	t_mem_uq_plain_store = (t_mem_uq.op == SB) | (t_mem_uq.op == SH) |
			       (t_mem_uq.op == SW) | (t_mem_uq.op == SD) |
			       (t_mem_uq.op == STQU) | (t_mem_uq.op == STS) |
			       (t_mem_uq.op == SCW) | (t_mem_uq.op == SCD);
	t_mem_uq_old1 = (t_mem_uq.op == SCW) | (t_mem_uq.op == SCD);
	t_mem_uq_move = (t_mem_uq.op == ITOFT) | (t_mem_uq.op == ITOFS) |
			(t_mem_uq.op == FTOIT) | (t_mem_uq.op == FTOIS);
     end // always_comb

   /* LSU state next-values */
   always_comb
     begin
	n_mem_sched_valid = r_mem_sched_valid;
	n_mem_sched_ld = r_mem_sched_ld;
	n_mem_sched_st = r_mem_sched_st;
	n_mem_sched_old1 = r_mem_sched_old1;
	n_mem_sched_mv = r_mem_sched_mv;
	n_mem_sched_issued = r_mem_sched_issued;
	n_mem_sched_sd_sel = r_mem_sched_sd_sel;
	n_mem_sched_sd_ok = r_mem_sched_sd_ok;
	n_mem_sched_ret = r_mem_sched_ret | t_mem_st_retire;
	n_mem_sched_cmt = r_mem_sched_cmt;
	n_mem_sched_ep = r_mem_sched_ep;
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     n_mem_sched_blk[i] = t_blk_release[i] ? BLK_NONE : r_mem_sched_blk[i];
	     n_mem_sched_blk_st[i] = r_mem_sched_blk_st[i] & ~t_mem_free_entry;
	     n_mem_sched_ep_snap[i] = r_mem_sched_ep_snap[i];
	     n_mem_sched_matrix[i] = t_mem_alloc_entry[i] ? t_mem_sched_mask_valid :
				     (r_mem_sched_matrix[i] & ~t_mem_free_entry);
	  end
	if(t_pop_mem_uq)
	  begin
	     n_mem_sched_valid[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	     n_mem_sched_ld[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_generic_load;
	     n_mem_sched_st[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_plain_store;
	     n_mem_sched_old1[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_old1;
	     n_mem_sched_mv[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = t_mem_uq_move;
	     n_mem_sched_ep[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = !r_mem_sched_ep[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	  end
	if(t_mem_issue_addr)
	  begin
	     n_mem_sched_issued[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	     n_mem_sched_ep_snap[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = r_mem_sched_ep;
	  end
	if(t_mem_issue_cmt)
	  begin
	     n_mem_sched_cmt[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(t_sd_go)
	  begin
	     n_mem_sched_sd_sel[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(r_sd_go)
	  begin
	     n_mem_sched_sd_ok[r_sd_idx] = 1'b1;
	  end
	if(mem_blk_valid)
	  begin
	     n_mem_sched_issued[mem_rsp_lsu_idx] = 1'b0;
	     n_mem_sched_blk[mem_rsp_lsu_idx] = mem_blk_code;
	     /* LSU-owned : the stores to wait on, minus any drained (or slot
	      * reused) since the l1d compared */
	     n_mem_sched_blk_st[mem_rsp_lsu_idx] = mem_blk_st & t_mem_st_live & ~t_mem_free_entry &
						   r_mem_sched_matrix[mem_rsp_lsu_idx];
	  end
	if(mem_wake_valid)
	  begin
	     n_mem_sched_blk[mem_rsp_lsu_idx] = BLK_NONE;
	  end
	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	  begin
	     if(t_mem_free_entry[i])
	       begin
		  n_mem_sched_valid[i] = 1'b0;
		  n_mem_sched_ld[i] = 1'b0;
		  n_mem_sched_st[i] = 1'b0;
		  n_mem_sched_old1[i] = 1'b0;
		  n_mem_sched_mv[i] = 1'b0;
		  n_mem_sched_issued[i] = 1'b0;
		  n_mem_sched_sd_sel[i] = 1'b0;
		  n_mem_sched_sd_ok[i] = 1'b0;
		  n_mem_sched_ret[i] = 1'b0;
		  n_mem_sched_cmt[i] = 1'b0;
		  n_mem_sched_blk[i] = BLK_NONE;
		  n_mem_sched_blk_st[i] = 'd0;
	       end
	  end
	/* flush : everything speculative goes; retired stores are committed
	 * state and stay (they keep draining through the flush) */
	t_mem_survive = n_mem_sched_valid & n_mem_sched_st & n_mem_sched_ret;
	if(t_flash_clear)
	  begin
	     n_mem_sched_valid = t_mem_survive;
	     n_mem_sched_ld = 'd0;
	     n_mem_sched_mv = 'd0;
	     n_mem_sched_old1 = n_mem_sched_old1 & t_mem_survive;
	     n_mem_sched_st = t_mem_survive;
	     n_mem_sched_issued = n_mem_sched_issued & t_mem_survive;
	     n_mem_sched_sd_sel = n_mem_sched_sd_sel & t_mem_survive;
	     n_mem_sched_sd_ok = n_mem_sched_sd_ok & t_mem_survive;
	     n_mem_sched_ret = n_mem_sched_ret & t_mem_survive;
	     n_mem_sched_cmt = n_mem_sched_cmt & t_mem_survive;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  n_mem_sched_blk[i] = BLK_NONE;
		  n_mem_sched_blk_st[i] = 'd0;
		  n_mem_sched_matrix[i] = n_mem_sched_matrix[i] & t_mem_survive;
	       end
	  end
	n_mem_sched_valid = n_mem_sched_valid & MEM_SCHED_USABLE;
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mem_sched_valid <= 'd0;
	     r_mem_sched_ld <= 'd0;
	     r_mem_sched_st <= 'd0;
	     r_mem_sched_old1 <= 'd0;
	     r_mem_sched_mv <= 'd0;
	     r_mem_sched_issued <= 'd0;
	     r_mem_sched_sd_sel <= 'd0;
	     r_mem_sched_sd_ok <= 'd0;
	     r_mem_sched_ret <= 'd0;
	     r_mem_sched_cmt <= 'd0;
	     r_mem_sched_ep <= 'd0;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  r_mem_sched_blk[i] <= BLK_NONE;
		  r_mem_sched_blk_st[i] <= 'd0;
		  r_mem_sched_ep_snap[i] <= 'd0;
		  r_mem_sched_matrix[i] <= 'd0;
	       end
	  end
	else
	  begin
	     r_mem_sched_valid <= n_mem_sched_valid;
	     r_mem_sched_ld <= n_mem_sched_ld;
	     r_mem_sched_st <= n_mem_sched_st;
	     r_mem_sched_old1 <= n_mem_sched_old1;
	     r_mem_sched_mv <= n_mem_sched_mv;
	     r_mem_sched_issued <= n_mem_sched_issued;
	     r_mem_sched_sd_sel <= n_mem_sched_sd_sel;
	     r_mem_sched_sd_ok <= n_mem_sched_sd_ok;
	     r_mem_sched_ret <= n_mem_sched_ret;
	     r_mem_sched_cmt <= n_mem_sched_cmt;
	     r_mem_sched_ep <= n_mem_sched_ep;
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  r_mem_sched_blk[i] <= n_mem_sched_blk[i];
		  r_mem_sched_blk_st[i] <= n_mem_sched_blk_st[i];
		  r_mem_sched_ep_snap[i] <= n_mem_sched_ep_snap[i];
		  r_mem_sched_matrix[i] <= n_mem_sched_matrix[i];
	       end
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_pop_mem_uq)
	  begin
	     r_mem_sched_uops[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= t_mem_uq;
	  end
     end // always_ff@ (posedge clk)

   /* store data capture : read at t (store-data PRF port), write the l1d
    * store buffer at t+1 - also the ROB's store-data-complete (retire gate) */
   always_ff@(posedge clk)
     begin
	r_sd_go <= reset ? 1'b0 : t_sd_go;
	r_sd_idx <= t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0];
	r_sd_rob <= r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].rob_ptr;
	r_sd_fp <= r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].fp_srcB_valid;
	r_sd_sts <= (r_mem_sched_uops[t_mem_sd_ptr[`LG_MEM_SCHED_ENTRIES-1:0]].op == STS);
     end // always_ff@ (posedge clk)

   always_comb
     begin
	lsu_sb.live = t_mem_st_live;
	lsu_sb.epoch = r_mem_sched_ep;
	lsu_sb.data_ok = r_mem_sched_sd_ok;
	for(integer j = 0; j < N_MEM_SCHED_ENTRIES; j = j + 1)
	  begin
	     for(integer k = 0; k < N_MEM_SCHED_ENTRIES; k = k + 1)
	       begin
		  lsu_sb.matrix[j*N_MEM_SCHED_ENTRIES + k] = r_mem_sched_matrix[j][k];
	       end
	  end
	lsu_sb.retired_pending = |(t_mem_st_live & r_mem_sched_ret);
	lsu_sb.data_valid = r_sd_go;
	lsu_sb.data_idx = r_sd_idx;
	/* sts : the store buffer holds memory format - narrow it here
	 * (alpha_fp.vh fp_sts_map) */
	lsu_sb.data = r_sd_sts ? {32'd0, fp_sts_map(w_fp_sd_src)} :
		      r_sd_fp ? w_fp_sd_src : t_mem_srcB;
     end // always_comb

`ifdef LSU_TRACE
   always_ff@(negedge clk)
     begin
	if(mem_blk_valid)
	  begin
	     $display("[LSU] cyc=%0d blk idx=%0d code=%0d rob=%0d st=%b", r_cycle, mem_rsp_lsu_idx, mem_blk_code, mem_rsp_rob_ptr, mem_blk_st);
	  end
	if(mem_wake_valid)
	  begin
	     $display("[LSU] cyc=%0d wake idx=%0d", r_cycle, mem_rsp_lsu_idx);
	  end
	if(t_mem_issue)
	  begin
	     $display("[LSU] cyc=%0d %s idx=%0d rob=%0d pc=%x", r_cycle, t_mem_issue_cmt ? "commit" : "issue",
		      t_mem_sched_select_ptr, t_picked_mem_uop.rob_ptr, t_picked_mem_uop.pc);
	  end
	if(mem_st_done_valid)
	  begin
	     $display("[LSU] cyc=%0d st_done idx=%0d", r_cycle, mem_st_done_idx);
	  end
	if(r_sd_go)
	  begin
	     $display("[LSU] cyc=%0d sdata idx=%0d data=%x", r_cycle, r_sd_idx, lsu_sb.data);
	  end
	if(r_mem_ready)
	  begin
	     $display("[LSU] cyc=%0d agu pc=%x rob=%0d cmt=%b addr=%x bad=%b srcA=%0d fwd(int=%b int2=%b mem=%b) base=%x",
		      r_cycle, mem_uop.pc, mem_uop.rob_ptr, r_mem_uq_commit, t_mem_tail.addr, t_mem_tail.bad_addr,
		      mem_uop.srcA, r_fwd_int_mem_srcA, r_fwd_int2_mem_srcA, r_fwd_mem_mem_srcA, t_mem_srcA);
	  end
     end // always_ff@ (negedge clk)
`endif

   uop_t mem_uop;
   always_ff@(posedge clk)
     begin
	/* NOT gated by ds_done : address issues are already held off during a
	 * flush (t_mem_entry_rdy), and a retired store's commit must keep
	 * draining through one - dropping it here loses the store (found by the
	 * checker : stq_u commit issued in the first flush cycle) */
	r_mem_ready <= reset ? 1'b0 : t_mem_issue;
	mem_uop <= t_picked_mem_uop;
	r_mem_uq_lsu_idx <= t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0];
	r_mem_uq_lsu_hold <= r_mem_sched_ld[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] |
			     r_mem_sched_st[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
	r_mem_uq_commit <= t_mem_issue_cmt;
	r_mem_uq_color <= r_restart_color;
	r_mem_uq_older_st <= r_mem_sched_matrix[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] & t_mem_st_live;
	r_mem_uq_older_ep <= r_mem_sched_ep;
     end // always_ff@ (posedge clk)
   wire [`M_WIDTH-1:0] w_agu_addr_raw;
   mwidth_add agu (.A(t_mem_srcA), .B(mem_uop.rvimm), .Y(w_agu_addr_raw));
   /* hw_ld / hw_st (decode imm[15], quad = imm[14]) take no alignment
    * trap : the address is forced aligned (HRM 6.4.1) */
   wire [`M_WIDTH-1:0] w_agu_addr = mem_uop.imm[15] ?
			{w_agu_addr_raw[`M_WIDTH-1:3], mem_uop.imm[14] ? 1'b0 : w_agu_addr_raw[2], 2'd0} :
			w_agu_addr_raw;
   
   wire [31:0] w_ftois = fp_sts_map(w_fp_mov_src);

   wire w_bad_16b_addr = &w_agu_addr[3:0];
   wire w_bad_32b_addr = (&w_agu_addr[3:2]) & (|w_agu_addr[1:0]);
   wire	w_bad_64b_addr = w_agu_addr[3] & (|w_agu_addr[2:0]);


`ifdef MEM_SCHED_DEBUG	
   always_ff@(negedge clk)
     begin
	if(|w_mem_sched_oldest_ready)
	  begin
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	       begin
		  $display("%b %b : %b, pc %x, rob ptr %d, fetch cycle %d", 
			   r_mem_sched_valid[i], 
			   w_mem_sched_oldest_ready[i], 
			   r_mem_sched_matrix[i], 
			   r_mem_sched_uops[i].pc, 
			   r_mem_sched_uops[i].rob_ptr,
			   r_mem_sched_uops[i].fetch_cycle);
	       end
	     
	     $display("picked mem uop has pc %x, store %b, rob ptr %d, data ptr %d, fetch cycle %d, slot %d", 
		      t_picked_mem_uop.pc,
		      t_picked_mem_uop.is_store,
		      t_picked_mem_uop.rob_ptr,
		      t_picked_mem_uop.srcB,
		      t_picked_mem_uop.fetch_cycle, 
		      t_mem_sched_select_ptr);
	  end

	
	if(t_pop_mem_uq)
	  begin
	     $display("allocate into slot %d, pc %x fetch cycle %d cycle %d", t_mem_sched_alloc_ptr[`LG_INT_SCHED_ENTRIES-1:0], t_mem_uq.pc, t_mem_uq.fetch_cycle, r_cycle);
	  end

	if(restart_complete)
	  begin
	     $display("restart complete asserted at cycle %d", r_cycle);
	  end

	for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	  begin
	     for(integer j = i+1; j < N_MEM_SCHED_ENTRIES; j=j+1)
	       begin
		  if(w_mem_sched_oldest_ready[i] & w_mem_sched_oldest_ready[j])
		    begin
		       $stop();
		    end
	       end
	  end
     end
`endif
   
   /* AGU stage -> the r9999 mem_req_t.  misaligned accesses are flagged here
    * (bad_addr) and the l1d answers them as faults; hw_ld / hw_st arrive
    * already aligned (imm[15]).  cacheability is the l1d's call (PA<43>), so
    * the hint is always 1.  ldx_l / stx_c are atomic : the l1d admits them
    * only with its MQ empty */
   always_comb
     begin
	t_mem_tail.op = MEM_LW;
	t_mem_tail.addr = w_agu_addr;
	t_mem_tail.rob_ptr = mem_uop.rob_ptr;
	t_mem_tail.dst_valid = 1'b0;
	t_mem_tail.dst_ptr = mem_uop.dst;
	t_mem_tail.fp_dst = mem_uop.fp_dst_valid;
	t_mem_tail.is_store = 1'b0;
	t_mem_tail.is_atomic = 1'b0;
	t_mem_tail.data = 'd0;
	t_mem_tail.bad_addr = 1'b0;
	/* hw_ld / hw_st type (decode imm[13:11]) : 000 / 001 physical, 010 VPTE
	 * (hw_ld) or virtual (hw_st), 100 virtual, 101 /w, 110 /a, 111 /w/a */
	t_mem_tail.dx_phys = mem_uop.imm[15] & (mem_uop.imm[13:12] == 2'b00);
	t_mem_tail.dx_vpte = mem_uop.imm[15] & (mem_uop.imm[13:11] == 3'b010) & (mem_uop.imm[10:5] == 6'h1b);
	t_mem_tail.dx_alt = mem_uop.imm[15] & (mem_uop.imm[13:12] == 2'b11);
	t_mem_tail.dx_wrchk = mem_uop.imm[15] & (mem_uop.imm[13:11] != 3'b110) & mem_uop.imm[13] & mem_uop.imm[11] &
			      (mem_uop.imm[10:5] == 6'h1b);
	t_mem_tail.cached = 1'b1;
	t_mem_tail.pc = mem_uop.pc;
	t_mem_tail.lsu_hold = r_mem_uq_lsu_hold;
	t_mem_tail.lsu_idx = r_mem_uq_lsu_idx;
	t_mem_tail.commit = 1'b0;
	t_mem_tail.restart_id = r_mem_uq_color;
	t_mem_tail.sc_ok = 1'b0;
	t_mem_tail.lsu_older_st = r_mem_uq_older_st;
	t_mem_tail.lsu_older_ep = r_mem_uq_older_ep;
`ifdef VERILATOR
	t_mem_tail.uuid = {32'd0, r_cycle[31:0]};
`endif
	case(mem_uop.op)
	  SB:
	    begin
	       t_mem_tail.op = MEM_SB;
	       t_mem_tail.is_store = 1'b1;
	    end
	  SH:
	    begin
	       t_mem_tail.op = MEM_SH;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.bad_addr = w_agu_addr[0];
	    end
	  SW:
	    begin
	       t_mem_tail.op = MEM_SW;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.bad_addr = (w_agu_addr[1:0] != 2'd0);
	    end
	  STS:
	    begin
	       /* the data is narrowed to S memory format at capture (lsu_sb) */
	       t_mem_tail.op = MEM_SW;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.bad_addr = (w_agu_addr[1:0] != 2'd0);
	    end
	  SD:
	    begin
	       t_mem_tail.op = MEM_SD;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.bad_addr = (w_agu_addr[2:0] != 3'd0);
	    end
	  STQU:
	    begin
	       t_mem_tail.op = MEM_SD;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.addr = {w_agu_addr[`M_WIDTH-1:3], 3'd0};
	    end
	  SCW:
	    begin
	       t_mem_tail.op = MEM_SC;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[1:0] != 2'd0);
	    end
	  SCD:
	    begin
	       t_mem_tail.op = MEM_SCD;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[2:0] != 3'd0);
	    end
	  LRW:
	    begin
	       t_mem_tail.op = MEM_LL;
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[1:0] != 2'd0);
	    end
	  LRD:
	    begin
	       t_mem_tail.op = MEM_LLD;
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[2:0] != 3'd0);
	    end
	  LW:
	    begin
	       t_mem_tail.op = MEM_LW;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[1:0] != 2'd0);
	    end
	  LDS:
	    begin
	       t_mem_tail.op = MEM_LDS;
	       t_mem_tail.dst_valid = mem_uop.fp_dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[1:0] != 2'd0);
	    end
	  LD:
	    begin
	       t_mem_tail.op = MEM_LD;
	       t_mem_tail.dst_valid = mem_uop.dst_valid | mem_uop.fp_dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[2:0] != 3'd0);
	    end
	  LDQU:
	    begin
	       /* ldq_u : quad load with the low address bits cleared */
	       t_mem_tail.op = MEM_LD;
	       t_mem_tail.addr = {w_agu_addr[`M_WIDTH-1:3], 3'd0};
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	    end
	  LBU:
	    begin
	       t_mem_tail.op = MEM_LBU;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	    end
	  LHU:
	    begin
	       t_mem_tail.op = MEM_LHU;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.bad_addr = w_agu_addr[0];
	    end
	  PREFETCH_R:
	    begin
	       t_mem_tail.op = MEM_PREFETCH;
	    end
	  ITOFT:
	    begin
	       t_mem_tail.op = MEM_MOV;
	       t_mem_tail.addr = t_mem_srcA;
	       t_mem_tail.dst_valid = mem_uop.fp_dst_valid;
	    end
	  ITOFS:
	    begin
	       t_mem_tail.op = MEM_MOV;
	       t_mem_tail.addr = fp_lds_map(t_mem_srcA[31:0]);
	       t_mem_tail.dst_valid = mem_uop.fp_dst_valid;
	    end
	  FTOIT:
	    begin
	       t_mem_tail.op = MEM_MOV;
	       t_mem_tail.addr = w_fp_mov_src;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	    end
	  FTOIS:
	    begin
	       t_mem_tail.op = MEM_MOV;
	       t_mem_tail.addr = {{32{w_ftois[31]}}, w_ftois};
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	    end
	  default:
	    begin
	    end
	endcase // case (mem_uop.op)
	if(r_mem_uq_commit)
	  begin
	     /* retired plain store drain : the l1d rebuilds it from its store
	      * buffer (PA, data); non-faulting and cached so admission never
	      * waits on the ROB head */
	     t_mem_tail.commit = 1'b1;
	     t_mem_tail.is_store = 1'b1;
	     t_mem_tail.dst_valid = 1'b0;
	     t_mem_tail.bad_addr = 1'b0;
	     t_mem_tail.dx_phys = 1'b1;
	     t_mem_tail.cached = 1'b1;
	     t_mem_tail.addr = 'd0;
	  end
     end // always_comb

   

   always_ff@(posedge clk)
     begin
	r_int_result <= t_result;
	r_int_result2 <= t_result2;
	r_mul_result <= t_mul_result;
	r_mem_result <= mem_rsp_load_data;
     end

   always_comb
     begin
	t_fwd_int_mem_srcA = r_start_int & t_wr_int_prf &&(t_picked_mem_uop.srcA == int_uop.dst);
	t_fwd_int_mem_srcB = r_start_int & t_wr_int_prf &&(t_sd_src == int_uop.dst);

	t_fwd_int2_mem_srcA = r_start_int2 & t_wr_int_prf2 &&(t_picked_mem_uop.srcA == int_uop2.dst);
	t_fwd_int2_mem_srcB = r_start_int2 & t_wr_int_prf2 &&(t_sd_src == int_uop2.dst);
	
	t_fwd_mem_mem_srcA = mem_rsp_dst_valid & (t_picked_mem_uop.srcA == mem_rsp_dst_ptr);
	t_fwd_mem_mem_srcB = mem_rsp_dst_valid & (t_sd_src == mem_rsp_dst_ptr);
     end
   
   always_ff@(posedge clk)
     begin
	r_fwd_int_mem_srcA <= t_fwd_int_mem_srcA;
	r_fwd_int_mem_srcB <= t_fwd_int_mem_srcB;
	r_fwd_int2_mem_srcA <= t_fwd_int2_mem_srcA;
	r_fwd_int2_mem_srcB <= t_fwd_int2_mem_srcB;
	
	r_fwd_mem_mem_srcA <= t_fwd_mem_mem_srcA;
	r_fwd_mem_mem_srcB <= t_fwd_mem_mem_srcB;
	
	r_fwd_int_srcA <= r_start_int & t_wr_int_prf & (t_picked_uop.srcA == int_uop.dst);
	r_fwd_int_srcB <= r_start_int & t_wr_int_prf & (t_picked_uop.srcB == int_uop.dst);
	r_fwd_mul_srcA <= t_mul_complete & (t_picked_uop.srcA == w_mul_prf_ptr);
	r_fwd_mul_srcB <= t_mul_complete & (t_picked_uop.srcB == w_mul_prf_ptr);
	r_fwd_int2_srcA <= r_start_int2 & t_wr_int_prf2 & (t_picked_uop.srcA == int_uop2.dst);
	r_fwd_int2_srcB <= r_start_int2 & t_wr_int_prf2 & (t_picked_uop.srcB == int_uop2.dst);
	r_fwd_int_srcA2 <= r_start_int & t_wr_int_prf & (t_picked_uop2.srcA == int_uop.dst);
	r_fwd_int_srcB2 <= r_start_int & t_wr_int_prf & (t_picked_uop2.srcB == int_uop.dst);
	r_fwd_mul_srcA2 <= t_mul_complete & (t_picked_uop2.srcA == w_mul_prf_ptr);
	r_fwd_mul_srcB2 <= t_mul_complete & (t_picked_uop2.srcB == w_mul_prf_ptr);
	r_fwd_int2_srcA2 <= r_start_int2 & t_wr_int_prf2 & (t_picked_uop2.srcA == int_uop2.dst);
	r_fwd_int2_srcB2 <= r_start_int2 & t_wr_int_prf2 & (t_picked_uop2.srcB == int_uop2.dst);
	r_fwd_mem_srcA <= mem_rsp_dst_valid & (t_picked_uop.srcA == mem_rsp_dst_ptr);
	r_fwd_mem_srcB <= mem_rsp_dst_valid & (t_picked_uop.srcB == mem_rsp_dst_ptr);
	r_fwd_mem_srcA2 <= mem_rsp_dst_valid & (t_picked_uop2.srcA == mem_rsp_dst_ptr);
	r_fwd_mem_srcB2 <= mem_rsp_dst_valid & (t_picked_uop2.srcB == mem_rsp_dst_ptr);	
     end
   
   rf6r3w #(.WIDTH(`M_WIDTH), .LG_DEPTH(`LG_PRF_ENTRIES)) 
   intprf (.clk(clk),
	   .reset(reset),
	   .rdptr0(t_picked_uop.srcA),
	   .rdptr1(t_picked_uop.srcB),
	   .rdptr2(t_picked_mem_uop.srcA),
	   .rdptr3(t_sd_src),
	   .rdptr4(t_picked_uop2.srcA),
	   .rdptr5(t_picked_uop2.srcB),
	   .wrptr0(t_mul_complete ? w_mul_prf_ptr :
		   int_uop.dst),
	   .wrptr1(mem_rsp_dst_ptr),
	   .wrptr2(int_uop2.dst),
	   .wen0(t_mul_complete | (r_start_int & t_wr_int_prf)),
	   .wen1(mem_rsp_dst_valid),
	   .wen2(r_start_int2 & t_wr_int_prf2),
	   .wr0(t_mul_complete ? t_mul_result :
		t_result),
	   .wr1(mem_rsp_load_data),
	   .wr2(t_result2),
	   .rd0(w_srcA),
	   .rd1(w_srcB),
	   .rd2(w_mem_srcA),
	   .rd3(w_mem_srcB),
	   .rd4(w_srcA_2),
	   .rd5(w_srcB_2)
	   
	   );

`ifdef VERILATOR
always_ff@(negedge clk)
  begin
     if(r_start_int & t_alu_valid & t_mispred_br)
       begin
	  record_exec_mispred(r_cycle);
       end
     if(r_start_int2 & t_mispred_br2)
       begin
	  record_exec_mispred(r_cycle);
       end
     if(t_fp_mispred)
       begin
	  record_exec_mispred(r_cycle);
       end
  end
`endif
   
//`define FLOP_EXEC_COMPLETE
`ifdef FLOP_EXEC_COMPLETE
   always_ff@(posedge clk)
     begin
	complete_valid_1 <= reset ? 1'b0 :(r_start_int & t_alu_valid) | t_mul_complete;
	complete_valid_2 <= reset ? 1'b0 : (r_start_int2 | t_fp_complete);
     end

   always_ff@(posedge clk)
     begin
	/* the FP pipe's completion, or int pipe 2 (which holds off for it) */
	complete_bundle_2.rob_ptr <= t_fp_complete ? t_fp_rob_ptr : int_uop2.rob_ptr;
	complete_bundle_2.complete <= t_fp_complete | t_alu_valid2;
	complete_bundle_2.is_int <= !t_fp_complete & t_alu_valid2;
	complete_bundle_2.faulted <= t_fp_complete ? t_fp_mispred : t_mispred_br2;
	complete_bundle_2.restart_pc <= t_pc_2;
	complete_bundle_2.cause <= MISALIGNED_FETCH;
	complete_bundle_2.has_cause <= 1'b0;
	complete_bundle_2.take_br <= t_fp_complete ? (r_fp_sc_valid & r_fp_sc_take_br) : t_take_br2;
	complete_bundle_2.data <= t_fp_complete ? t_fp_result : t_result2;
	complete_bundle_2.rsb_ptr <= int_uop2.rsb_ptr;
	complete_bundle_2.rsb_ptr_valid <= !t_fp_complete & t_call2;
	complete_bundle_2.fx <= t_fp_complete ? t_fp_fx : 7'd0;
	complete_bundle_2.iov <= 1'b0;
     end
   
   always_ff@(posedge clk)
     begin
	complete_bundle_1.rsb_ptr <= int_uop.rsb_ptr;	
	if(t_mul_complete)
	  begin
	     complete_bundle_1.rob_ptr <= t_rob_ptr_out;
	     complete_bundle_1.complete <= 1'b1;
	     complete_bundle_1.is_int <= 1'b1;
	     complete_bundle_1.faulted <= 1'b0;
	     complete_bundle_1.restart_pc <= 'd0;
	     complete_bundle_1.cause <= MISALIGNED_FETCH;
	     complete_bundle_1.has_cause <= 1'b0;	     
	     complete_bundle_1.take_br <= 1'b0;
	     complete_bundle_1.data <= t_mul_result;
	     complete_bundle_1.rsb_ptr_valid <= 1'b0;
	     complete_bundle_1.fx <= 7'd0;
	     complete_bundle_1.iov <= w_mul_iov;
	  end
	else
	  begin
	     complete_bundle_1.rob_ptr <= int_uop.rob_ptr;
	     complete_bundle_1.complete <= t_alu_valid;
	     complete_bundle_1.is_int <= 1'b1;
	     complete_bundle_1.faulted <= t_mispred_br || t_has_cause;
	     complete_bundle_1.restart_pc <= t_pc;
	     complete_bundle_1.cause <= t_cause;
	     complete_bundle_1.has_cause <= t_has_cause;
	     complete_bundle_1.take_br <= t_take_br;
	     complete_bundle_1.data <= t_result;
	     complete_bundle_1.rsb_ptr_valid <= t_call;	     
	     complete_bundle_1.fx <= 7'd0;
	     complete_bundle_1.iov <= w_alu_iov;
	  end
     end // always_ff@ (posedge clk)
`else
   always_comb
     begin
	complete_valid_1 = (r_start_int & t_alu_valid) | t_mul_complete;
	complete_valid_2 = r_start_int2 | t_fp_complete;
     end

   always_comb
     begin
	/* the FP pipe's completion, or int pipe 2 (which holds off for it) */
	complete_bundle_2.rob_ptr = t_fp_complete ? t_fp_rob_ptr : int_uop2.rob_ptr;
	complete_bundle_2.complete = t_fp_complete | t_alu_valid2;
	complete_bundle_2.is_int = !t_fp_complete & t_alu_valid2;
	complete_bundle_2.faulted = t_fp_complete ? t_fp_mispred : t_mispred_br2;
	complete_bundle_2.restart_pc = t_pc_2;
	complete_bundle_2.cause = MISALIGNED_FETCH;
	complete_bundle_2.has_cause = 1'b0;
	complete_bundle_2.take_br = t_fp_complete ? (r_fp_sc_valid & r_fp_sc_take_br) : t_take_br2;
	complete_bundle_2.data = t_fp_complete ? t_fp_result : t_result2;
	complete_bundle_2.rsb_ptr = int_uop2.rsb_ptr;
	complete_bundle_2.rsb_ptr_valid = !t_fp_complete & t_call2;	
	complete_bundle_2.fx = t_fp_complete ? t_fp_fx : 7'd0;
	complete_bundle_2.iov = 1'b0;
     end
   
   always_comb
     begin
	complete_bundle_1.rsb_ptr = int_uop.rsb_ptr;		
	if(t_mul_complete)
	  begin
	     complete_bundle_1.rob_ptr = t_rob_ptr_out;
	     complete_bundle_1.complete = 1'b1;
	     complete_bundle_1.is_int = 1'b1;
	     complete_bundle_1.faulted = 1'b0;
	     complete_bundle_1.restart_pc = 'd0;
	     complete_bundle_1.cause = MISALIGNED_FETCH;
	     complete_bundle_1.has_cause = 1'b0;	     
	     complete_bundle_1.take_br = 1'b0;
	     complete_bundle_1.data = t_mul_result;
	     complete_bundle_1.rsb_ptr_valid = 1'b0;
	     complete_bundle_1.fx = 7'd0;
	     complete_bundle_1.iov = w_mul_iov;	     	     	     
	  end
	else
	  begin
	     complete_bundle_1.rob_ptr = int_uop.rob_ptr;
	     complete_bundle_1.complete = t_alu_valid;
	     complete_bundle_1.is_int = 1'b1;
	     complete_bundle_1.faulted = t_mispred_br || t_has_cause;
	     complete_bundle_1.restart_pc = t_pc;
	     complete_bundle_1.cause = t_cause;
	     complete_bundle_1.has_cause = t_has_cause;
	     complete_bundle_1.take_br = t_take_br;
	     complete_bundle_1.data = t_result;
	     complete_bundle_1.rsb_ptr_valid = t_call;	     	     
	     complete_bundle_1.fx = 7'd0;
	     complete_bundle_1.iov = w_alu_iov;
	  end
     end // always_ff@ (posedge clk)
`endif // !`ifdef FLOP_EXEC_COMPLETE


`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(t_pop_mem_uq)
	  begin
	     pt_sched(r_cycle, 
		      {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_mem_uq.rob_ptr});
	  end
	
	if(((t_alu_entry_rdy != 'd0) & !ds_done))
	  begin
	     pt_sched(r_cycle, 
		      {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_picked_uop.rob_ptr});
	     
	  end

	if(((t_alu_entry_rdy2 != 'd0) & !ds_done))
	  begin
	     pt_sched(r_cycle, 
		      {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_picked_uop2.rob_ptr});
	  end
	if(t_fp_issue)
	  begin
	     pt_sched(r_cycle,
		      {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_picked_fp_uop.rob_ptr});
	  end
	if(t_fp_complete)
	  begin
	     pt_complete(r_cycle,
			 {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_fp_rob_ptr});
	  end
	      
	if(r_start_int && t_alu_valid || t_mul_complete)
	  begin
	     if(t_mul_complete)	       
	       begin
		  pt_complete(r_cycle, 
			      {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_rob_ptr_out});		  
	       end
	     else
	       begin
		  pt_complete(r_cycle, 
			      {{ (32-`LG_ROB_ENTRIES){1'b0}}, int_uop.rob_ptr});
	       end
	  end
	if(r_start_int2)
	  begin
	     pt_complete(r_cycle,
			 {{ (32-`LG_ROB_ENTRIES){1'b0}}, int_uop2.rob_ptr});
	  end
     end
`endif

`ifdef PIPETRACE
   /* pipetrace memory-pipe stage events (letters in gen_html.cc), joined by
    * rob index in top.cc.  sched_cycle of a memory op is its LSU entry (Q);
    * S here is each address pass, again after a wake. */
   import "DPI-C" function void pt_event(input int rob_ptr, input int letter, input longint cycle);
   function int pt_rob(logic [`LG_ROB_ENTRIES-1:0] p);
      return {{(32-`LG_ROB_ENTRIES){1'b0}}, p};
   endfunction
   always_ff@(negedge clk)
     begin
	if(!reset)
	  begin
	     if(t_pop_mem_uq)
	       begin
		  pt_event(pt_rob(t_mem_uq.rob_ptr), "Q", r_cycle);
	       end
	     if(t_mem_issue_addr)
	       begin
		  pt_event(pt_rob(t_picked_mem_uop.rob_ptr), "S", r_cycle);
	       end
	     if(mem_blk_valid)
	       begin
		  pt_event(pt_rob(mem_rsp_rob_ptr),
			   (mem_blk_code == BLK_MISS) ? "B" :
			   (mem_blk_code == BLK_ST_CONFLICT) ? "X" :
			   (mem_blk_code == BLK_SB_CONFLICT) ? "W" :
			   (mem_blk_code == BLK_UNCACHEABLE) ? "U" : "D", r_cycle);
	       end
	     if(mem_wake_valid && r_mem_sched_valid[mem_rsp_lsu_idx])
	       begin
		  pt_event(pt_rob(r_mem_sched_uops[mem_rsp_lsu_idx].rob_ptr), "K", r_cycle);
	       end
	     for(integer i = 0; i < N_MEM_SCHED_ENTRIES; i = i + 1)
	       begin
		  if(t_blk_release[i] && r_mem_sched_valid[i])
		    begin
		       pt_event(pt_rob(r_mem_sched_uops[i].rob_ptr), "K", r_cycle);
		    end
	       end
	     if(r_sd_go)
	       begin
		  pt_event(pt_rob(r_sd_rob), "Z", r_cycle);
	       end
	  end
     end // always_ff@ (negedge clk)
`endif

endmodule
