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
/* 21264 PAL substrate reset state (PALCODE.md phase 2) : the harness
 * stands in for the reset PAL, as alpha_iss's loader does */
import "DPI-C" function int load_pal_en();
import "DPI-C" function longint load_pal_base();
import "DPI-C" function longint load_i_ctl();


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
	    clear_tlb,
	    mode64,
	    retire,
	    retire_two,
`ifdef VERILATOR
	    clear_cnt,
`endif
	    divide_ready,
	    ds_done,
	    mem_dq_clr,
	    restart_complete,
	    uq_wait,
	    mq_wait,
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
	    core_store_data_valid,
	    core_store_data,
	    core_store_data_ack,
	    //tell rob store data has been read
	    core_store_data_ptr,
	    core_store_data_ptr_valid,
	    mem_rsp_dst_ptr,
	    mem_rsp_dst_valid,
	    mem_rsp_load_data,
`ifdef R9999_MEM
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
`endif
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
   
   output logic	      clear_tlb;
   input logic	      mode64;
   input logic	      retire;
   input logic	      retire_two;
   
`ifdef VERILATOR
   input logic [31:0] clear_cnt;
`endif
   output logic       divide_ready;
   input logic ds_done;
   input logic mem_dq_clr;
   input logic restart_complete;
   
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);   
   output logic [N_ROB_ENTRIES-1:0]  uq_wait;   
   output logic [N_ROB_ENTRIES-1:0]  mq_wait;
   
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

   output logic 	      core_store_data_valid;
   output 		      mem_data_t core_store_data;
   input logic 		      core_store_data_ack;
   
   output logic [`LG_ROB_ENTRIES-1:0] core_store_data_ptr;
   output logic 		      core_store_data_ptr_valid;
   
   
   input logic [`LG_PRF_ENTRIES-1:0] mem_rsp_dst_ptr;
   input logic 			     mem_rsp_dst_valid;
   input logic [63:0]		     mem_rsp_load_data;
`ifdef R9999_MEM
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
`endif

   input logic [63:0]		      mtimecmp;
   input logic			      mtimecmp_val;
   
   input logic 			     branch_valid;
   input logic 			     branch_fault;
   input logic			     branch_indirect;
   

   input	      counters_t counters;
   

   
   localparam N_INT_SCHED0_ENTRIES = 1<<`LG_INT_SCHED0_ENTRIES;
   localparam N_INT_SCHED1_ENTRIES = 1<<`LG_INT_SCHED1_ENTRIES;
   
   localparam N_MEM_SCHED_ENTRIES = 1<<`LG_MEM_SCHED_ENTRIES;
   
   localparam N_MDQ_ENTRIES = (1<<`LG_MDQ_ENTRIES);   
   localparam N_INT_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);
   localparam N_MEM_UQ_ENTRIES = (1<<`LG_MEM_UQ_ENTRIES);
   localparam N_MEM_DQ_ENTRIES = (1<<`LG_MEM_DQ_ENTRIES);
   
   logic [N_INT_PRF_ENTRIES-1:0]  r_prf_inflight;
   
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

   mem_data_t r_mdq[N_MDQ_ENTRIES-1:0];
   mem_data_t t_mdq_tail, t_mdq_head;
   
   logic [`LG_MDQ_ENTRIES:0] r_mdq_head_ptr, n_mdq_head_ptr;
   logic [`LG_MDQ_ENTRIES:0] r_mdq_tail_ptr, n_mdq_tail_ptr;
   logic [`LG_MDQ_ENTRIES:0] r_mdq_next_tail_ptr, n_mdq_next_tail_ptr;
   logic 		    mem_mdq_full,mem_mdq_next_full, mem_mdq_empty;
   
   wire [`LG_PRF_ENTRIES-1:0] w_mul_prf_ptr;
   logic [`LG_PRF_ENTRIES-1:0] r_mul_prf_ptr;
   logic 		       r_mul_complete;

   wire			       w_pop_uq, w_pop_uq2;
   wire			       w_alloc_uq, w_alloc_uq2,w_uq_swizzle;   

   logic		       t_pop_mem_uq,t_pop_mem_dq;
   
   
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
`ifdef R9999_MEM
   /* r9999 LSU (exec.sv, PALCODE.md 2e) : the age-matrix scheduler extended to
    * hold simple loads until answered and plain stores until written.  axpcore
    * has none of r9999's CACHE / merge / FP-move classes */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_ld, n_mem_sched_ld;          /* simple load */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_st, n_mem_sched_st;          /* plain store (incl. stx_c) */
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_sched_old1, n_mem_sched_old1;      /* stx_c : issues only when oldest */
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
   logic 	t_mem_uq_generic_load, t_mem_uq_plain_store, t_mem_uq_old1;
   /* the issued op, one stage on (AGU) */
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_mem_uq_lsu_idx;
   logic 	r_mem_uq_lsu_hold, r_mem_uq_commit, r_mem_uq_color;
   logic 	r_restart_color;
   logic [N_MEM_SCHED_ENTRIES-1:0] r_mem_uq_older_st, r_mem_uq_older_ep;
   /* store data capture (store-data PRF port 3) */
   logic 	t_sd_go, r_sd_go, r_sd_sts;
   logic [`LG_PRF_ENTRIES-1:0] t_sd_src;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] r_sd_idx;
   logic [`LG_ROB_ENTRIES-1:0] r_sd_rob;
`endif
   
   
   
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
   /* floating point : t_is_fp marks an FPU op in the mul pipe, t_start_fdiv
    * starts the iterative divider; FPCR (only <59:58>, the dynamic rounding
    * mode, affects results) is written by the serializing mt_fpcr */
   logic	       t_is_fp, t_start_fdiv, t_wr_fpcr;
   logic [63:0]	       r_fpcr;
   /* 21264 PAL substrate (PALCODE.md phase 2a) : the IPR file
    * (21264/EV67 HRM Table 5-1), indexed like alpha_iss's ipr[] - a
    * raw 256 x 64 store plus the side effects the substrate needs.
    * written only by serializing hw_mtpr (nothing younger in flight)
    * and by exception entry */
   localparam IPR_EXC_ADDR = 8'h06;
   localparam IPR_IVA_FORM = 8'h07;
   localparam IPR_IER_CM = 8'h0b;
   localparam IPR_SIRR = 8'h0c;
   localparam IPR_ISUM = 8'h0d;
   localparam IPR_EXC_SUM = 8'h0f;
   localparam IPR_PAL_BASE = 8'h10;
   localparam IPR_I_CTL = 8'h11;
   localparam IPR_I_STAT = 8'h16;
   localparam IPR_MM_STAT = 8'h27;
   localparam IPR_DC_STAT = 8'h2a;
   localparam IPR_PCTX = 8'h40;
   localparam IPR_CC = 8'hc0;
   localparam IPR_VA_FORM = 8'hc3;
   localparam [63:0] PAL_BASE_MASK = 64'h00000fffffff8000;   /* [43:15] */
   localparam [63:0] CM_MASK = 64'h18;                       /* IER_CM[4:3] */
   localparam [63:0] IER_MASK = 64'h7fffffe000;              /* IER_CM[38:13] */
   localparam [7:0] CHIP_ID = 8'h21;                         /* I_CTL[29:24] : EV68CB */
   logic [63:0]	       r_ipr[255:0];
   logic	       r_palmode, n_palmode;
   logic	       r_pal_en;
   logic	       t_wr_ipr, t_hw_ret, t_call_pal;
   logic [63:0]	       t_ipr_rd;
   logic [63:0]	       t_ipr_wmask;
   logic [7:0]	       t_ipr_widx;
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
   /* rounding : the qualifier in imm[5:4] (0 chopped 1 minus 2 normal
    * 3 dynamic); dynamic takes FPCR<59:58> (0 chopped 1 minus 2 normal
    * 3 plus), so both use the alpha_fpu rm encoding */
   wire [1:0]	       w_fp_rm = (int_uop.imm[5:4] == 2'd3) ? r_fpcr[59:58] : int_uop.imm[5:4];
   wire [31:0]	       w_ftois = fp_sts_map(t_srcA);
   /* wide fields of int_uop/int_uop2, read from the ROB-indexed table (below) */
   logic [`M_WIDTH-1:0]  r_int_pc, r_int_rvimm, r_int2_pc, r_int2_rvimm;
   logic [`M_WIDTH-17:0] r_int_jmp_imm, r_int2_jmp_imm;
   uop_t t_uq, t_uq2;
   
   logic 			    r_start_int2;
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

   /* mem data queue */
   dq_t r_mem_dq[N_MEM_DQ_ENTRIES];
   dq_t t_dq0, t_dq1, t_mem_dq, mem_dq;
   mem_data_t t_core_store_data;
   
   logic 	      t_mem_dq_read, t_mem_dq_empty, t_mem_dq_full,
		      t_mem_dq_next_full;
   
   logic [`LG_MEM_DQ_ENTRIES:0]  r_mem_dq_head_ptr, n_mem_dq_head_ptr;
   logic [`LG_MEM_DQ_ENTRIES:0]  r_mem_dq_tail_ptr, n_mem_dq_tail_ptr;
   logic [`LG_MEM_DQ_ENTRIES:0] r_mem_dq_next_head_ptr, n_mem_dq_next_head_ptr;
   logic [`LG_MEM_DQ_ENTRIES:0] r_mem_dq_next_tail_ptr, n_mem_dq_next_tail_ptr;


   
   logic             t_push_two_mem,  t_push_two_int;
   logic             t_push_one_mem,  t_push_one_int;
   logic 	     t_push_two_dq, t_push_one_dq;
   
   logic 			t_flash_clear;
   always_comb
     begin
	t_flash_clear = ds_done;
     end

   always_comb
     begin
`ifdef R9999_MEM
	/* the LSU captures store data itself (store-data PRF port): no data queue */
	uq_full = t_uq_full | t_mem_uq_full;
	uq_next_full = t_uq_next_full | t_mem_uq_next_full;
`else
	uq_full = t_uq_full | t_mem_uq_full | t_mem_dq_full;
	uq_next_full = t_uq_next_full | t_mem_uq_next_full | t_mem_dq_next_full;
`endif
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
   
   always_ff@(posedge clk)
     begin
	if(reset | mem_dq_clr)
	  begin
	     r_mem_dq_head_ptr <= 'd0;
	     r_mem_dq_tail_ptr <= 'd0;
	     r_mem_dq_next_head_ptr <= 'd1;
	     r_mem_dq_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_mem_dq_head_ptr <= n_mem_dq_head_ptr;
	     r_mem_dq_tail_ptr <= n_mem_dq_tail_ptr;
	     r_mem_dq_next_head_ptr <= n_mem_dq_next_head_ptr;
	     r_mem_dq_next_tail_ptr <= n_mem_dq_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk// )
   

   always_comb
     begin
	n_mem_uq_head_ptr = r_mem_uq_head_ptr;
	n_mem_uq_tail_ptr = r_mem_uq_tail_ptr;
	n_mem_uq_next_head_ptr = r_mem_uq_next_head_ptr;
	n_mem_uq_next_tail_ptr = r_mem_uq_next_tail_ptr;
	
	n_mem_dq_head_ptr = r_mem_dq_head_ptr;
	n_mem_dq_tail_ptr = r_mem_dq_tail_ptr;
	n_mem_dq_next_head_ptr = r_mem_dq_next_head_ptr;
	n_mem_dq_next_tail_ptr = r_mem_dq_next_tail_ptr;


	
	t_mem_uq_empty = (r_mem_uq_head_ptr == r_mem_uq_tail_ptr);
	t_mem_uq_full = (r_mem_uq_head_ptr != r_mem_uq_tail_ptr) && (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

	t_mem_uq_next_full = (r_mem_uq_head_ptr != r_mem_uq_next_tail_ptr) && 
			     (r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0] == r_mem_uq_next_tail_ptr[`LG_MEM_UQ_ENTRIES-1:0]);

	t_mem_dq_empty = (r_mem_dq_head_ptr == r_mem_dq_tail_ptr);
	t_mem_dq_full = (r_mem_dq_head_ptr != r_mem_dq_tail_ptr) && (r_mem_dq_head_ptr[`LG_MEM_DQ_ENTRIES-1:0] == r_mem_dq_tail_ptr[`LG_MEM_DQ_ENTRIES-1:0]);

	t_mem_dq_next_full = (r_mem_dq_head_ptr != r_mem_dq_next_tail_ptr) && 
			     (r_mem_dq_head_ptr[`LG_MEM_DQ_ENTRIES-1:0] == r_mem_dq_next_tail_ptr[`LG_MEM_DQ_ENTRIES-1:0]);
		
	t_mem_uq = r_mem_uq[r_mem_uq_head_ptr[`LG_MEM_UQ_ENTRIES-1:0]];

	t_mem_dq = r_mem_dq[r_mem_dq_head_ptr[`LG_MEM_DQ_ENTRIES-1:0]];

	t_push_two_mem = uq_push && uq_push_two && uq_uop.is_mem && uq_uop_two.is_mem;
	t_push_one_mem = ((uq_push && uq_uop.is_mem) || (uq_push_two && uq_uop_two.is_mem)) && !t_push_two_mem;

	t_push_two_dq = uq_push && uq_push_two && 
			uq_uop.is_mem && uq_uop.srcB_valid && 
			uq_uop_two.is_mem && uq_uop_two.srcB_valid;
	
	t_push_one_dq = (uq_push_two && uq_uop_two.is_mem && uq_uop_two.srcB_valid) || 
			(uq_push && uq_uop.is_mem && uq_uop.srcB_valid);
`ifdef R9999_MEM
	t_push_two_dq = 1'b0;
	t_push_one_dq = 1'b0;
`endif
	
	
	if(t_push_two_dq)
	  begin
	     n_mem_dq_tail_ptr = r_mem_dq_tail_ptr + 'd2;
	     n_mem_dq_next_tail_ptr = r_mem_dq_next_tail_ptr + 'd2;	     
	  end
	else if(t_push_one_dq)
	  begin
	     n_mem_dq_tail_ptr = r_mem_dq_tail_ptr + 'd1;
	     n_mem_dq_next_tail_ptr = r_mem_dq_next_tail_ptr + 'd1;
	  end
	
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
	if(t_pop_mem_dq)
	  begin
	     n_mem_dq_head_ptr = r_mem_dq_head_ptr + 'd1;
	  end
     end // always_comb

   always_ff@(posedge clk)
     begin
	mem_dq <= t_mem_dq;
     end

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
`ifdef R9999_MEM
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
`else
	     if(r_mem_ready)
	       begin
		  //$display("clearing rob ptr %d, fetch cycle %d at cycle %d", mem_uop.rob_ptr, mem_uop.fetch_cycle, r_cycle);
		  r_mq_wait[mem_uop.rob_ptr] <= 1'b0;		  
	       end
`endif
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
	t_dq0.rob_ptr = uq_uop.rob_ptr;	
	t_dq0.src_ptr = uq_uop.srcB;
	t_dq0.is_sts = (uq_uop.op == STS);
	t_dq1.rob_ptr = uq_uop_two.rob_ptr;
	t_dq1.src_ptr = uq_uop_two.srcB;
	t_dq1.is_sts = (uq_uop_two.op == STS);
`ifdef ENABLE_CYCLE_ACCOUNTING
	t_dq0.fetch_cycle = uq_uop.fetch_cycle;
	t_dq1.fetch_cycle = uq_uop_two.fetch_cycle;
	t_dq0.pc = uq_uop.pc;
	t_dq1.pc = uq_uop_two.pc;
`endif
     end

       

   
   always_ff@(posedge clk)
     begin
	if(t_push_two_dq)
	  begin
	     r_mem_dq[r_mem_dq_next_tail_ptr[`LG_MEM_DQ_ENTRIES-1:0]] <= t_dq1;
	     r_mem_dq[r_mem_dq_tail_ptr[`LG_MEM_DQ_ENTRIES-1:0]] <= t_dq0;
	  end
	else if(t_push_one_dq)
	  begin
	     r_mem_dq[r_mem_dq_tail_ptr[`LG_MEM_DQ_ENTRIES-1:0]] <= uq_uop.is_mem && uq_uop.srcB_valid ? t_dq0 : t_dq1;
	  end	
     end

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
	
	if(t_start_mul&r_start_int)
	  begin
	     n_wb_bitvec[`MUL_LAT] = 1'b1;
	  end
	if(t_start_fdiv&r_start_int)
	  begin
	     /* the divider answers FDIV_LAT cycles after it starts */
	     n_wb_bitvec[`FDIV_LAT-1] = 1'b1;
	  end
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
   function logic alpha_cmov_cond(logic [3:0] c, logic [63:0] v);
      logic x;
      x = 1'b0;
      case(c)
	/* fcmov (fp register as a T value, the ISS's predicates) */
	4'd8:
	  begin
	     x = fp_fcmoveq(v);
	  end
	4'd9:
	  begin
	     x = !fp_fcmoveq(v);
	  end
	4'd10:
	  begin
	     x = fp_fcmovlt(v);
	  end
	4'd11:
	  begin
	     x = !fp_fcmovlt(v);
	  end
	4'd12:
	  begin
	     x = fp_fcmovle(v);
	  end
	4'd13:
	  begin
	     x = !fp_fcmovle(v);
	  end
	4'd0:
	  begin
	     x = (v == 'd0);
	  end
	4'd1:
	  begin
	     x = (v != 'd0);
	  end
	4'd2:
	  begin
	     x = v[63];
	  end
	4'd3:
	  begin
	     x = !v[63];
	  end
	4'd4:
	  begin
	     x = v[63] | (v == 'd0);
	  end
	4'd5:
	  begin
	     x = !v[63] & (v != 'd0);
	  end
	4'd6:
	  begin
	     x = v[0];
	  end
	4'd7:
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
   wire	w_cmov_pred = alpha_cmov_cond(int_uop.imm[3:0], t_srcA);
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
    * two pipes read independently (2 read ports = 2 LUTRAM copies, still far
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
				     ((r_alu_sched_uops[i].op == FDIV) ? (!r_wb_bitvec[`FDIV_LAT+1] & w_fdiv_free &
									  !(r_start_int & (int_uop.op == FDIV))) :
				      uses_mul(r_alu_sched_uops[i].op) ?  !r_wb_bitvec[`MUL_LAT+2] : !r_wb_bitvec[1])
				     ? (
					(t_alu_srcA_match[i] |r_alu_srcA_rdy[i]) & 
					(t_alu_srcB_match[i] |r_alu_srcB_rdy[i]) 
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
		
		t_alu_entry_rdy2[i] = r_alu_sched_valid2[i] 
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
	  FBEQ:
	    begin
	       t_take_br2 = fp_is_zero(t_srcA_2);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  FBNE:
	    begin
	       t_take_br2 = !fp_is_zero(t_srcA_2);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  FBLT:
	    begin
	       t_take_br2 = t_srcA_2[63] & !fp_is_zero(t_srcA_2);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  FBLE:
	    begin
	       t_take_br2 = t_srcA_2[63] | fp_is_zero(t_srcA_2);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  FBGE:
	    begin
	       t_take_br2 = !t_srcA_2[63] | fp_is_zero(t_srcA_2);
	       t_mispred_br2 = int_uop2.br_pred != t_take_br2;
	       t_pc_2 = t_take_br2 ? r_int2_rvimm : w_pc2_4;
	       t_alu_valid2 = 1'b1;
	    end
	  FBGT:
	    begin
	       t_take_br2 = !t_srcA_2[63] & !fp_is_zero(t_srcA_2);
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
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_fpcr <= 64'd0;
	  end
	else if(t_wr_fpcr)
	  begin
	     r_fpcr <= t_srcA;
	  end
     end // always_ff

   mul m
     (
      .clk(clk), 
      .reset(reset), 
      .is_signed(t_signed_mul),
      .is_high(int_uop.op == MULHU),
      .go(t_start_mul&r_start_int),
      .is_mulw(t_is_mulw),
      .is_fp(t_is_fp),
      .fp_op(int_uop.imm[3:0]),
      .fp_rm(w_fp_rm),
      .go_fdiv(t_start_fdiv&r_start_int),
      .fdiv_free(w_fdiv_free),
      .src_A(t_srcA),
      .src_B(w_opB),
      .rob_ptr_in(int_uop.rob_ptr),
      .prf_ptr_in(int_uop.dst),
      .y(t_mul_result),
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
   
`ifdef R9999_MEM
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
   always_comb
     begin
	n_mq_head_ptr = r_mq_head_ptr;
	n_mq_tail_ptr = r_mq_tail_ptr;
	n_mq_next_tail_ptr = r_mq_next_tail_ptr;
	if(r_mem_ready)
	  begin
	     n_mq_tail_ptr = r_mq_tail_ptr + 'd1;
	     n_mq_next_tail_ptr = r_mq_next_tail_ptr + 'd1;
	  end
	if(mem_req_ack)
	  begin
	     n_mq_head_ptr = r_mq_head_ptr + 'd1;
	  end
	mem_q_empty = (r_mq_head_ptr == r_mq_tail_ptr);
	mem_q_full = (r_mq_head_ptr != r_mq_tail_ptr) &&
		     (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]);
	mem_q_next_full = (r_mq_head_ptr != r_mq_next_tail_ptr) &&
			  (r_mq_head_ptr[`LG_MQ_ENTRIES-1:0] == r_mq_next_tail_ptr[`LG_MQ_ENTRIES-1:0]);
     end // always_comb
   always_ff@(posedge clk)
     begin
	if(r_mem_ready)
	  begin
	     r_mem_q[r_mq_tail_ptr[`LG_MQ_ENTRIES-1:0]] <= t_mem_tail;
	  end
     end
   assign mem_req = r_mem_q[r_mq_head_ptr[`LG_MQ_ENTRIES-1:0]];
   assign mem_req_valid = !mem_q_empty;
   /* the old store-data channel (nu_l1d) is unused : store data goes into the
    * l1d store buffer through lsu_sb */
   assign core_store_data_valid = 1'b0;
   assign core_store_data = '0;
`else
   mem_req_t r_mem_req,n_mem_req;
   logic [1:0] n_mem_st, r_mem_st;
   always_ff@(posedge clk)
     begin
        r_mem_req <= n_mem_req;
	r_mem_st <= reset ? 'd0 : n_mem_st;
     end
   wire w_mem_q_cap = (r_mem_st == 2'd0) & (n_mem_st == 2'd0);

   always_comb
     begin
        n_mem_req = r_mem_req;
	mem_req_valid = 1'b0;
        mem_req = t_mem_tail;
	n_mem_st = r_mem_st;
	if(r_mem_st == 2'd0)
          begin
             if(r_mem_ready)
	       begin
                  n_mem_req = t_mem_tail;
                  mem_req_valid = 1'b1;
                  n_mem_st = mem_req_ack ? 2'd0 : 2'd1;
               end
          end
        else if(r_mem_st == 2'd1)
          begin
             mem_req = r_mem_req;
             mem_req_valid = 1'b1;
             if(mem_req_ack)
               begin
                  n_mem_st = 2'd0;
               end
          end
     end // always_comb                                                                                                          

`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
        if(r_mem_st == 2'd1)
          begin
             if(r_mem_ready)
               begin
                  $stop();
               end
          end
     end
`endif


   
   always_comb
     begin
	n_mdq_head_ptr = r_mdq_head_ptr;
	n_mdq_tail_ptr = r_mdq_tail_ptr;
	n_mdq_next_tail_ptr = r_mdq_next_tail_ptr;
	
	if(r_dq_ready)
	  begin
	     n_mdq_tail_ptr = r_mdq_tail_ptr + 'd1;
	     n_mdq_next_tail_ptr = r_mdq_next_tail_ptr + 'd1;
	  end
	
	if(core_store_data_ack)
	  begin
	     n_mdq_head_ptr = r_mdq_head_ptr + 'd1;
	  end

	core_store_data = r_mdq[r_mdq_head_ptr[`LG_MDQ_ENTRIES-1:0]];
			       
	mem_mdq_empty = (r_mdq_head_ptr == r_mdq_tail_ptr);
	
	mem_mdq_full = (r_mdq_head_ptr != r_mdq_tail_ptr) &&
		     (r_mdq_head_ptr[`LG_MDQ_ENTRIES-1:0] == r_mdq_tail_ptr[`LG_MDQ_ENTRIES-1:0]);

	mem_mdq_next_full = (r_mdq_head_ptr != r_mdq_next_tail_ptr) &&
			    (r_mdq_head_ptr[`LG_MDQ_ENTRIES-1:0] == r_mdq_next_tail_ptr[`LG_MDQ_ENTRIES-1:0]);
     end // always_comb
   

   
`endif // R9999_MEM
   assign uq_wait = r_uq_wait;
   assign mq_wait = r_mq_wait;
`ifndef R9999_MEM
   assign core_store_data_valid = !mem_mdq_empty;
`endif
   assign paging_active = r_paging_active;
   
`ifndef R9999_MEM
   always_ff@(posedge clk)
     begin
	r_mdq_head_ptr <= (reset | mem_dq_clr) ? 'd0 : n_mdq_head_ptr;
	r_mdq_tail_ptr <= (reset | mem_dq_clr) ? 'd0 : n_mdq_tail_ptr;
	r_mdq_next_tail_ptr <= (reset | mem_dq_clr) ? 'd1 : n_mdq_next_tail_ptr;	
     end
`endif

   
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
		    32'd1,
		    32'd0,
		    t_uq_full ? 32'd1 : 32'd0,
		    t_mem_uq_full ? 32'd1 : 32'd0,
		    32'd0,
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
	t_is_fp = 1'b0;
	t_start_fdiv = 1'b0;
	t_wr_fpcr = 1'b0;
	t_wr_ipr = 1'b0;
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
	       t_result = alpha_cmov_cond(int_uop.imm[3:0], t_srcA) ? r_int_rvimm : t_srcB;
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
	  FBEQ:
	    begin
	       t_take_br = fp_is_zero(t_srcA);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  FBNE:
	    begin
	       t_take_br = !fp_is_zero(t_srcA);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  FBLT:
	    begin
	       t_take_br = t_srcA[63] & !fp_is_zero(t_srcA);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  FBLE:
	    begin
	       t_take_br = t_srcA[63] | fp_is_zero(t_srcA);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  FBGE:
	    begin
	       t_take_br = !t_srcA[63] | fp_is_zero(t_srcA);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  FBGT:
	    begin
	       t_take_br = !t_srcA[63] & !fp_is_zero(t_srcA);
	       t_mispred_br = int_uop.br_pred != t_take_br;
	       t_pc = t_take_br ? r_int_rvimm : w_pc4;
	       t_alu_valid = 1'b1;
	    end
	  FPU:
	    begin
	       /* pipelined fp op : rides the multiplier's pipe and writeback slot */
	       t_is_fp = 1'b1;
	       t_start_mul = r_start_int&!ds_done;
	    end
	  FDIV:
	    begin
	       t_start_fdiv = r_start_int&!ds_done;
	    end
	  FCMP:
	    begin
	       t_result = ((int_uop.imm[1:0] == 2'd0) ? fp_cmp_un(t_srcA, t_srcB) :
			   (int_uop.imm[1:0] == 2'd1) ? fp_cmp_eq(t_srcA, t_srcB) :
			   (int_uop.imm[1:0] == 2'd2) ? fp_cmp_lt(t_srcA, t_srcB) :
			   fp_cmp_le(t_srcA, t_srcB)) ? 64'h4000000000000000 : 64'd0;
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  FCPYS:
	    begin
	       t_result = {t_srcA[63], t_srcB[62:0]};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  FCPYSN:
	    begin
	       t_result = {!t_srcA[63], t_srcB[62:0]};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  FCPYSE:
	    begin
	       t_result = {t_srcA[63:52], t_srcB[51:0]};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  FCVTLQ:
	    begin
	       /* longword in the <63:62>,<58:29> register layout -> quadword */
	       t_result = {{32{t_srcB[63]}}, t_srcB[63:62], t_srcB[58:29]};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  FCVTQL:
	    begin
	       t_result = {t_srcB[31:30], 3'd0, t_srcB[29:0], 29'd0};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  ITOFS:
	    begin
	       t_result = fp_lds_map(t_srcA[31:0]);
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  FTOIS:
	    begin
	       t_result = {{32{w_ftois[31]}}, w_ftois};
	       t_wr_int_prf = 1'b1;
	       t_alu_valid = 1'b1;
	    end
	  MTFPCR:
	    begin
	       /* serializing : runs alone at the head, so later dynamic-rounding
		* ops all see the new value */
	       t_wr_fpcr = r_start_int;
	       t_alu_valid = 1'b1;
	       t_pc = w_pc4;
	    end
	  MFFPCR:
	    begin
	       t_result = r_fpcr;
	       t_wr_int_prf = 1'b1;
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
	       t_pc = (r_ipr[IPR_PAL_BASE] & PAL_BASE_MASK) | 64'h2000 |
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
	     exc_pc = (r_ipr[IPR_PAL_BASE] & PAL_BASE_MASK) |
		      ((cause == ILLEGAL_INSTRUCTION) ? 64'h400 :   /* OPCDEC */
		       (cause == FETCH_PAGE_FAULT) ? 64'h580 :      /* ITB_MISS */
		       (cause == FAULT_FETCH) ? 64'h480 :           /* IACV */
		       64'h780);
	  end
     end
   
   always_ff@(posedge clk)
     begin
	r_clear_tlb <= reset ? 1'b0 : t_clear_tlb;
     end

   /* ---- 21264 PAL substrate ---- */
   assign pal_en = r_pal_en;
   assign palmode = r_palmode;
   assign shadow_en = r_palmode & r_ipr[IPR_I_CTL][7];          /* SDE[1] */
   assign cm_kernel = ((r_ipr[IPR_IER_CM] & CM_MASK) == 64'd0);
   assign hw_ok = r_palmode | (r_ipr[IPR_I_CTL][12] & cm_kernel);  /* HWE */

   /* hw_mfpr (alpha_interp.cc ipr_read) */
   always_comb
     begin
	t_ipr_rd = r_ipr[int_uop.imm[7:0]];
	t_ipr_unimpl = 1'b0;
	if(int_uop.imm[7:6] == 2'b01)
	  begin
	     t_ipr_rd = r_ipr[IPR_PCTX];
	  end
	else if(int_uop.imm[7:2] == 6'b000010)
	  begin
	     t_ipr_rd = r_ipr[IPR_IER_CM];
	  end
	else if(int_uop.imm[7:0] == IPR_I_CTL)
	  begin
	     /* CHIP_ID [29:24] RO, BIST_FAIL / SL_RCV read 0, VPTB [47:30]
	      * sign-extended; SL_XMIT [13] reads back what was written */
	     t_ipr_rd = (r_ipr[IPR_I_CTL] & 64'h0000ffffc07fbfff) | {34'd0, CHIP_ID[5:0], 24'd0};
	     t_ipr_rd[63:48] = {16{t_ipr_rd[47]}};
	  end
	else if((int_uop.imm[7:0] == IPR_IVA_FORM) || (int_uop.imm[7:0] == IPR_ISUM) ||
		(int_uop.imm[7:0] == IPR_CC) || (int_uop.imm[7:0] == IPR_VA_FORM))
	  begin
	     t_ipr_unimpl = 1'b1;   /* computed IPRs : later phase 2 steps */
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
	else if((int_uop.imm[7:0] == IPR_EXC_ADDR) || (int_uop.imm[7:0] == IPR_EXC_SUM) ||
		(int_uop.imm[7:0] == IPR_MM_STAT))
	  begin
	     t_ipr_wmask = 64'd0;   /* hardware-written */
	  end
	else if(int_uop.imm[7:0] == IPR_SIRR)
	  begin
	     t_ipr_wval = t_srcA & 64'h1fffc000;   /* SIR[28:14] */
	  end
	else if((int_uop.imm[7:0] == IPR_I_STAT) || (int_uop.imm[7:0] == IPR_DC_STAT))
	  begin
	     t_ipr_wval = r_ipr[int_uop.imm[7:0]] & ~t_srcA;   /* W1C */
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
	       /* DTB fills / invalidates, cycle counter :
		* later phase 2 steps (alpha_interp.cc ipr_write) */
	       8'h20, 8'h21, 8'h24, 8'ha0, 8'ha1, 8'ha2, 8'ha3, 8'ha4,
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
	     for(integer i = 0; i < 256; i = i + 1)
	       begin
		  r_ipr[i] <= 64'd0;
	       end
`ifdef VERILATOR
	     r_pal_en <= (load_pal_en() != 0);
	     r_ipr[IPR_PAL_BASE] <= load_pal_base();
	     r_ipr[IPR_I_CTL] <= load_i_ctl();
`else
	     r_pal_en <= 1'b0;
`endif
	  end
	else if(update_csr_exc & r_pal_en)
	  begin
	     /* exception entry (HRM 6.8.2) : EXC_ADDR <- pc | old palmode;
	      * IACV clears EXC_SUM (alpha_interp.cc ev6_ixlate) */
	     r_ipr[IPR_EXC_ADDR] <= {epc[63:2], 1'b0, r_palmode};
	     if(cause == FAULT_FETCH)
	       begin
		  r_ipr[IPR_EXC_SUM] <= 64'd0;
	       end
	  end
	else if(t_wr_ipr)
	  begin
	     r_ipr[t_ipr_widx] <= (r_ipr[t_ipr_widx] & ~t_ipr_wmask) | (t_ipr_wval & t_ipr_wmask);
	  end
     end // always_ff@ (posedge clk)

   /* I-stream controls for l1i_2way (ev6_ixlate) : the ITB IPR writes
    * (HRM 5.2.1-5.2.5) as ev6_tb ops, registered.  ITB_IAP (idx 2) is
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
	itb_ctl.cm = r_ipr[IPR_IER_CM][4:3];
	itb_ctl.spe = r_ipr[IPR_I_CTL][5:3];
	itb_ctl.va48 = r_ipr[IPR_I_CTL][15];
	itb_ctl.asn = r_ipr[IPR_PCTX][46:39];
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
	r_palmode <= reset ? 1'b0 : n_palmode;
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

   


`ifdef R9999_MEM
   /* no data queue : the LSU reads store data itself (see the LSU block) */
   always_comb
     begin
	t_pop_mem_dq = 1'b0;
	/* store-data complete (the ROB's retire gate) : an LSU data capture */
	core_store_data_ptr = r_sd_rob;
	core_store_data_ptr_valid = r_sd_go;
     end
`else
   wire w_dq_ready = !r_prf_inflight[t_mem_dq.src_ptr] | t_fwd_int_mem_srcB | t_fwd_mem_mem_srcB | t_fwd_int2_mem_srcB;
   	
   always_comb
     begin
	t_pop_mem_dq = (t_mem_dq_empty==1'b0) &
		       (mem_dq_clr==1'b0) & 
		       w_dq_ready &
		       ((mem_mdq_next_full|mem_mdq_full)==1'b0) ;
     end


   //need another queue to hold store data
   
   always_comb
     begin
	t_core_store_data.rob_ptr = mem_dq.rob_ptr;
	t_core_store_data.data = mem_dq.is_sts ? {32'd0, fp_sts_map(t_mem_srcB)} : t_mem_srcB;
`ifdef ENABLE_CYCLE_ACCOUNTING
	t_core_store_data.fetch_cycle = mem_dq.fetch_cycle;
`endif
	core_store_data_ptr = mem_dq.rob_ptr;
	core_store_data_ptr_valid = r_dq_ready;
     end

   // always_ff@(negedge clk)
   //   begin
   //  	if(w_dq_ready & (t_mem_dq_empty == 1'b0))
   //  	  begin
   //  	     $display("dq rdy for src ptr %d rob ptr %d pc %x, fetch cycle %d cycle %d", 
   // 		      t_mem_dq.src_ptr, t_mem_dq.rob_ptr, t_mem_dq.pc, t_mem_dq.fetch_cycle, r_cycle);
   // 	  end
   //   end
   
   
   always_ff@(posedge clk)
     begin
	if(r_dq_ready)
	  begin
	     r_mdq[r_mdq_tail_ptr[`LG_MDQ_ENTRIES-1:0]] <= t_core_store_data;
	  end
     end
   
   
   always_ff@(posedge clk)
     begin
	r_dq_ready <= reset ? 1'b0 : t_pop_mem_dq;
     end // always_ff@ (posedge clk)

   
`endif // R9999_MEM
   //cases were address wraps the cacheline

`ifndef R9999_MEM
   always_comb
     begin
	t_picked_mem_uop = r_mem_sched_uops[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]];
     end
   

   

   logic [3:0] r_restart_counter;
   always_ff@(posedge clk)
     begin
	r_restart_counter <= reset ? 'd0 : 
			     (restart_complete ? r_restart_counter + 'd1 : r_restart_counter);
     end


   find_first_set#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_alloc( .in(~r_mem_sched_valid),
							       .y(t_mem_sched_alloc_ptr));


   wire w_mem_sched_avail = ((&r_mem_sched_valid) == 1'b0) & (!t_flash_clear);
   
   always_comb
     begin
	t_pop_mem_uq = (!t_mem_uq_empty) & w_mem_sched_avail;
     end


   always_comb
     begin
	//allocation forwarding
	t_mem_alloc_srcA_match = (
				  (mem_rsp_dst_valid & (mem_rsp_dst_ptr == t_mem_uq.srcA)) |
				  (t_mul_complete & (w_mul_prf_ptr == t_mem_uq.srcA)) |
				  (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == t_mem_uq.srcA)) |
				  (r_start_int & t_wr_int_prf & (int_uop.dst == t_mem_uq.srcA))
				  );
     end
   
   
   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin
	   always_comb
	     begin
		t_mem_srcA_match[i] = (
				       (mem_rsp_dst_valid & (mem_rsp_dst_ptr == r_mem_sched_uops[i].srcA)) |
				       (t_mul_complete & (w_mul_prf_ptr == r_mem_sched_uops[i].srcA)) |
				       (r_start_int2 & t_wr_int_prf2 & (int_uop2.dst == r_mem_sched_uops[i].srcA)) |			 
				       (r_start_int & t_wr_int_prf & (int_uop.dst == r_mem_sched_uops[i].srcA))
				       );		
		t_mem_entry_reg_rdy[i] = (r_mem_sched_valid[i] & w_mem_q_cap) ? (t_mem_srcA_match[i] |r_mem_srcA_rdy[i]) : 1'b0;
 	     end

	   always_ff@(posedge clk)
	     begin
		if(reset)
		  begin
		     r_mem_srcA_rdy[i] <= 1'b0;
		  end
		else
		  begin
		     if(t_mem_alloc_entry[i])
		       begin //allocating to this entry
			  r_mem_srcA_rdy[i] <= (!r_prf_inflight[t_mem_uq.srcA] | t_mem_alloc_srcA_match);
		       end
		     else if(t_mem_select_entry[i])
		       begin
			  r_mem_srcA_rdy[i] <= 1'b0;
		       end
		     else if(r_mem_sched_valid[i])
		       begin
			  r_mem_srcA_rdy[i] <= r_mem_srcA_rdy[i] | t_mem_srcA_match[i];
		       end // else: !if(t_pop_uq&&(t_mem_sched_alloc_ptr == i))
		  end // else: !if(reset)
	     end // always_ff@ (posedge clk)
	end
   endgenerate
   

   always_comb
     begin
	t_mem_alloc_entry = 'd0;
	t_mem_select_entry = 'd0;
	if(t_pop_mem_uq)
	  begin
	     t_mem_alloc_entry[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
	if(|w_mem_sched_oldest_ready)
	  begin
	     t_mem_select_entry[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] = 1'b1;
	  end
     end // always_comb

   logic t_is_load;
   always_comb
     begin
	t_is_load = (t_mem_uq.op == LW) | (t_mem_uq.op == LD) |
		    (t_mem_uq.op == LBU) | (t_mem_uq.op == LHU) |
		    (t_mem_uq.op == LDQU) | (t_mem_uq.op == PREFETCH_R);
	
     end
   
   always_ff@(posedge clk)
     begin
	if(reset | t_flash_clear)
	  begin
	     r_mem_sched_valid <= 'd0;
	     r_mem_sched_store <= 'd0;
	  end
	else
	  begin
	     if(t_pop_mem_uq)
	       begin
		  r_mem_sched_valid[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= 1'b1;
		  r_mem_sched_store[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= (t_is_load==1'b0);		  
		  r_mem_sched_uops[t_mem_sched_alloc_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= t_mem_uq;
	       end
	     if(|w_mem_sched_oldest_ready)
	       begin
		  r_mem_sched_valid[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= 1'b0;
		  r_mem_sched_store[t_mem_sched_select_ptr[`LG_MEM_SCHED_ENTRIES-1:0]] <= 1'b0;		  
	       end	     
	  end
     end // always_ff@ (posedge clk)


   always_comb
     begin
	t_mem_sched_mask_valid = r_mem_sched_valid & (~t_mem_select_entry);
     end

   
   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin
	   assign w_mem_sched_oldest_ready[i] = (|r_mem_sched_store) ? 
						t_mem_entry_reg_rdy[i] & ((|r_mem_sched_matrix[i]) == 1'b0) :
						t_mem_entry_reg_rdy[i] & (~(|(t_mem_entry_reg_rdy & r_mem_sched_matrix[i])));
						;
	   always_ff@(posedge clk)
	     begin
		if(reset | t_flash_clear)
		  begin
		     r_mem_sched_matrix[i] <= 'd0;
		  end
		else if(t_mem_alloc_entry[i])
		  begin
		     r_mem_sched_matrix[i] <= t_mem_sched_mask_valid;
		  end
		else if(|w_mem_sched_oldest_ready)
		  begin
		     r_mem_sched_matrix[i] <= r_mem_sched_matrix[i] & (~t_mem_select_entry);
		  end
	     end
	end // for (genvar i = 0; i < N_INT_SCHED_ENTRIES; i=i+1)
   endgenerate
 
   find_first_set#(`LG_MEM_SCHED_ENTRIES) ffs_mem_sched_select( .in(w_mem_sched_oldest_ready),
								 .y(t_mem_sched_select_ptr));


   uop_t mem_uop;
   
   always_ff@(posedge clk)
     begin
	r_mem_ready <= reset ? 1'b0 : ((|w_mem_sched_oldest_ready) & !ds_done);
	mem_uop <= t_picked_mem_uop;
     end // always_ff@ (posedge clk)
   

`else // R9999_MEM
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
    *   strict (everything else : ldx_l) : issues only when every older entry
    *     is gone and leaves at issue.
    * ordering : an entry may issue only when no older entry is pending (a
    * strict op, or a store whose address pass has not issued), so every older
    * store has its PA in the store buffer before a load reaches the l1d. */
   localparam logic [N_MEM_SCHED_ENTRIES-1:0] MEM_SCHED_USABLE = {N_MEM_SCHED_ENTRIES{1'b1}};

   /* source A (the address base) : axpcore's per-entry ready bit with the
    * same wakeup sources as the old scheduler.  it stays set once ready, so an
    * entry the l1d blocked re-issues without waiting on it again */
   always_comb
     begin
	t_mem_alloc_srcA_match = (
				  (mem_rsp_dst_valid & (mem_rsp_dst_ptr == t_mem_uq.srcA)) |
				  (t_mul_complete & (w_mul_prf_ptr == t_mem_uq.srcA)) |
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
				       (t_mul_complete & (w_mul_prf_ptr == r_mem_sched_uops[i].srcA)) |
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
		     r_mem_srcA_rdy[i] <= (!r_prf_inflight[t_mem_uq.srcA] | t_mem_alloc_srcA_match);
		  end
		else if(r_mem_sched_valid[i])
		  begin
		     r_mem_srcA_rdy[i] <= r_mem_srcA_rdy[i] | t_mem_srcA_match[i];
		  end
	     end // always_ff@ (posedge clk)
	end // block: mem_srcA
   endgenerate

   generate
      for(genvar i = 0; i < N_MEM_SCHED_ENTRIES; i=i+1)
	begin : mem_rdy
	   always_comb
	     begin
		t_mem_entry_rdy[i] = r_mem_sched_valid[i] && !r_mem_sched_issued[i] &&
				     (r_mem_sched_blk[i] == BLK_NONE) &&
				     !(mem_q_next_full || mem_q_full) && !t_flash_clear &&
				     (r_mem_srcA_rdy[i] | t_mem_srcA_match[i]);
		t_mem_elig[i] = t_mem_entry_rdy[i] &
				((t_mem_strict[i] | r_mem_sched_old1[i]) ? ((|r_mem_sched_matrix[i]) == 1'b0) :
				 ((|(r_mem_sched_matrix[i] & t_mem_pending)) == 1'b0));
		/* retired store, no older store still to commit, data in the l1d :
		 * commit it (commits stay in program order through the FIFO and the
		 * l1d MQ, so they pipeline back to back) */
		t_mem_cmt_rdy[i] = t_mem_st_live[i] && r_mem_sched_ret[i] && r_mem_sched_sd_ok[i] && !r_mem_sched_cmt[i] &&
				   ((|(r_mem_sched_matrix[i] & t_mem_st_live & ~r_mem_sched_cmt)) == 1'b0) &&
				   !(mem_q_next_full || mem_q_full);
		/* store data source ready : read through the store-data PRF port.
		 * the inflight bit clears as the producer writes the PRF, so the
		 * read a cycle later sees the value (no bypass needed) */
		t_mem_sd_rdy[i] = t_mem_st_live[i] && !r_mem_sched_sd_sel[i] && !t_flash_clear &&
				  (r_mem_sched_uops[i].srcB_valid ? !r_prf_inflight[r_mem_sched_uops[i].srcB] : 1'b1);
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
	t_pop_mem_uq = (!t_mem_uq_empty) & ((&r_mem_sched_valid) == 1'b0) & (!t_flash_clear);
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
	t_mem_strict = r_mem_sched_valid & ~r_mem_sched_ld & ~r_mem_sched_st;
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
	/* freed : a strict op at issue, a simple load at its data response, a
	 * plain store when the l1d has written it */
	t_mem_free_entry = t_mem_select_entry & t_mem_strict & {N_MEM_SCHED_ENTRIES{t_mem_issue_addr}};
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
     end // always_comb

   /* LSU state next-values */
   always_comb
     begin
	n_mem_sched_valid = r_mem_sched_valid;
	n_mem_sched_ld = r_mem_sched_ld;
	n_mem_sched_st = r_mem_sched_st;
	n_mem_sched_old1 = r_mem_sched_old1;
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
						   ~(r_mem_sched_ep ^ r_mem_sched_ep_snap[mem_rsp_lsu_idx]);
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
	lsu_sb.data = r_sd_sts ? {32'd0, fp_sts_map(t_mem_srcB)} : t_mem_srcB;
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
`endif // R9999_MEM
   wire [`M_WIDTH-1:0] w_agu_addr_raw;
   mwidth_add agu (.A(t_mem_srcA), .B(mem_uop.rvimm), .Y(w_agu_addr_raw));
   /* hw_ld / hw_st (decode imm[15], quad = imm[14]) take no alignment
    * trap : the address is forced aligned (HRM 6.4.1) */
   wire [`M_WIDTH-1:0] w_agu_addr = mem_uop.imm[15] ?
			{w_agu_addr_raw[`M_WIDTH-1:3], mem_uop.imm[14] ? 1'b0 : w_agu_addr_raw[2], 2'd0} :
			w_agu_addr_raw;
   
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
   
`ifdef R9999_MEM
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
	t_mem_tail.is_store = 1'b0;
	t_mem_tail.is_atomic = 1'b0;
	t_mem_tail.data = 'd0;
	t_mem_tail.bad_addr = 1'b0;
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
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.bad_addr = (w_agu_addr[1:0] != 2'd0);
	    end
	  LD:
	    begin
	       t_mem_tail.op = MEM_LD;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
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
	     t_mem_tail.cached = 1'b1;
	     t_mem_tail.addr = 'd0;
	  end
     end // always_comb
`else
   always_comb
     begin
	t_mem_tail.op = MEM_LW;
	t_mem_tail.addr = w_agu_addr;
`ifdef VERILATOR
	t_mem_tail.vaddr = w_agu_addr;
`endif	
	t_mem_tail.rob_ptr = mem_uop.rob_ptr;
	t_mem_tail.dst_valid = 1'b0;
	t_mem_tail.dst_ptr = mem_uop.dst;
	t_mem_tail.is_load = 1'b0;
	t_mem_tail.is_store = 1'b0;
	t_mem_tail.is_atomic = 1'b0;
	t_mem_tail.data = 'd0;
	t_mem_tail.spans_cacheline = 1'b0;
	t_mem_tail.unaligned = 1'b0;
	t_mem_tail.pc = mem_uop.pc;
	t_mem_tail.has_cause = 1'b0;
	t_mem_tail.cause = MISALIGNED_FETCH;
	t_mem_tail.uncachable = 1'b0;
	t_mem_tail.is_ll = 1'b0;
`ifdef ENABLE_CYCLE_ACCOUNTING
	t_mem_tail.fetch_cycle = mem_uop.fetch_cycle;
	t_mem_tail.restart_id = r_restart_counter;
	t_mem_tail.uuid = mem_uop.uuid;
`endif
	case(mem_uop.op)
	  SB:
	    begin
	       t_mem_tail.op = MEM_SB;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.dst_valid = 1'b0;
	    end // case: SB
	  SH:
	    begin
	       t_mem_tail.op = w_bad_16b_addr ? MEM_NOP : MEM_SH;
	       t_mem_tail.is_store = ~w_bad_16b_addr;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.spans_cacheline = w_bad_16b_addr;
	       t_mem_tail.unaligned = w_agu_addr[0];
	    end // case: SW
	  SW:
	    begin
	       t_mem_tail.op = w_bad_32b_addr ? MEM_NOP : MEM_SW;
	       t_mem_tail.is_store = ~w_bad_32b_addr;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.spans_cacheline = w_bad_32b_addr;
	       t_mem_tail.unaligned = |w_agu_addr[1:0];
	    end // case: SW
	  SD:
	    begin
	       t_mem_tail.op = w_bad_64b_addr ? MEM_NOP : MEM_SD;
	       t_mem_tail.is_store = ~w_bad_64b_addr;	       
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.spans_cacheline = w_bad_64b_addr;
	       t_mem_tail.unaligned = |w_agu_addr[2:0];
	    end // case: SW
	  LDQU:
	    begin
	       /* ldq_u : quad load with the low address bits cleared */
	       t_mem_tail.is_load = 1'b1;
	       t_mem_tail.op = MEM_LD;
	       t_mem_tail.addr = {w_agu_addr[`M_WIDTH-1:3], 3'd0};
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	    end
	  STQU:
	    begin
	       t_mem_tail.op = MEM_SD;
	       t_mem_tail.is_store = 1'b1;
	       t_mem_tail.addr = {w_agu_addr[`M_WIDTH-1:3], 3'd0};
	       t_mem_tail.dst_valid = 1'b0;
	    end
	  SCW:
	    begin
	       t_mem_tail.op = MEM_SCW;
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.dst_ptr = mem_uop.dst;
	       t_mem_tail.spans_cacheline = (w_agu_addr[1:0] != 2'd0);
	       t_mem_tail.unaligned = |w_agu_addr[1:0];
	    end // case: SW
	  SCD:
	    begin
	       t_mem_tail.op = MEM_SCD;
	       t_mem_tail.is_atomic = 1'b1;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.dst_ptr = mem_uop.dst;
	       t_mem_tail.spans_cacheline = (w_agu_addr[2:0] != 3'd0);
	       t_mem_tail.unaligned = |w_agu_addr[2:0];
	    end // case: SW
	  LRW:
	    begin
	       t_mem_tail.op = MEM_LW;
	       t_mem_tail.is_ll = 1'b1;	       
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.dst_ptr = mem_uop.dst;
	       t_mem_tail.spans_cacheline = (w_agu_addr[1:0] != 2'd0);
	       t_mem_tail.unaligned = |w_agu_addr[1:0];
	    end // case: SW
	 LRD:
	    begin
	       t_mem_tail.op = MEM_LD;
	       t_mem_tail.is_ll = 1'b1;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.dst_ptr = mem_uop.dst;
	       t_mem_tail.spans_cacheline = (w_agu_addr[2:0] != 3'd0);
	       t_mem_tail.unaligned = |w_agu_addr[2:0];
	    end // case: SW	  // 	  
	  LW:
	    begin
	       t_mem_tail.is_load = 1'b1;
	       t_mem_tail.op = w_bad_32b_addr ? MEM_NOP : MEM_LW;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.spans_cacheline = w_bad_32b_addr;
	       t_mem_tail.unaligned = |w_agu_addr[1:0];
	    end // case: LW
	  LDS:
	    begin
	       t_mem_tail.is_load = 1'b1;
	       t_mem_tail.op = w_bad_32b_addr ? MEM_NOP : MEM_LDS;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.spans_cacheline = w_bad_32b_addr;
	       t_mem_tail.unaligned = |w_agu_addr[1:0];
	    end
	  STS:
	    begin
	       /* the store data is narrowed to S memory format in the
		* store-data path (dq_t.is_sts) */
	       t_mem_tail.op = w_bad_32b_addr ? MEM_NOP : MEM_SW;
	       t_mem_tail.is_store = ~w_bad_32b_addr;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.spans_cacheline = w_bad_32b_addr;
	       t_mem_tail.unaligned = |w_agu_addr[1:0];
	    end
	  LD:
	    begin
	       t_mem_tail.is_load = 1'b1;
	       t_mem_tail.op = w_bad_64b_addr ? MEM_NOP : MEM_LD;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.spans_cacheline = w_bad_64b_addr;
	       t_mem_tail.unaligned = |w_agu_addr[2:0];
	    end // case: LW
	  LBU:
	    begin
	       t_mem_tail.is_load = 1'b1;	       
	       t_mem_tail.op = MEM_LBU;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	    end // case: LBU
	  LHU:
	    begin
	       t_mem_tail.is_load = 1'b1;
	       t_mem_tail.op = MEM_LHU;
	       t_mem_tail.dst_valid = mem_uop.dst_valid;
	       t_mem_tail.spans_cacheline = w_agu_addr[0];
	       t_mem_tail.unaligned = w_agu_addr[0];
	    end // case: LBU
	  PREFETCH_R:
	    begin
	       t_mem_tail.is_load = 1'b1;
	       t_mem_tail.op = MEM_PREFETCH;
	       t_mem_tail.dst_valid = 1'b0;
	       t_mem_tail.spans_cacheline = 1'b0;
	       t_mem_tail.unaligned = 1'b0;
	    end
	  default:
	    begin
	       
	    end
	endcase // case (mem_uop.op)

     end // always_comb
`endif // R9999_MEM

   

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
`ifdef R9999_MEM
	t_fwd_int_mem_srcB = r_start_int & t_wr_int_prf &&(t_sd_src == int_uop.dst);
`else
	t_fwd_int_mem_srcB = r_start_int & t_wr_int_prf &&(t_mem_dq.src_ptr == int_uop.dst);
`endif

	t_fwd_int2_mem_srcA = r_start_int2 & t_wr_int_prf2 &&(t_picked_mem_uop.srcA == int_uop2.dst);
`ifdef R9999_MEM
	t_fwd_int2_mem_srcB = r_start_int2 & t_wr_int_prf2 &&(t_sd_src == int_uop2.dst);
`else
	t_fwd_int2_mem_srcB = r_start_int2 & t_wr_int_prf2 &&(t_mem_dq.src_ptr == int_uop2.dst);
`endif
	
	t_fwd_mem_mem_srcA = mem_rsp_dst_valid & (t_picked_mem_uop.srcA == mem_rsp_dst_ptr);
`ifdef R9999_MEM
	t_fwd_mem_mem_srcB = mem_rsp_dst_valid & (t_sd_src == mem_rsp_dst_ptr);
`else
	t_fwd_mem_mem_srcB = mem_rsp_dst_valid & (t_mem_dq.src_ptr == mem_rsp_dst_ptr);
`endif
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
`ifdef R9999_MEM
	   .rdptr3(t_sd_src),
`else
	   .rdptr3(t_mem_dq.src_ptr),
`endif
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
  end
`endif
   
//`define FLOP_EXEC_COMPLETE
`ifdef FLOP_EXEC_COMPLETE
   always_ff@(posedge clk)
     begin
	complete_valid_1 <= reset ? 1'b0 :(r_start_int & t_alu_valid) | t_mul_complete;
	complete_valid_2 <= reset ? 1'b0 : r_start_int2;
     end

   always_ff@(posedge clk)
     begin
	complete_bundle_2.rob_ptr <= int_uop2.rob_ptr;
	complete_bundle_2.complete <= t_alu_valid2;
	complete_bundle_2.faulted <= t_mispred_br2;
	complete_bundle_2.restart_pc <= t_pc_2;
	complete_bundle_2.cause <= MISALIGNED_FETCH;
	complete_bundle_2.has_cause <= 1'b0;
	complete_bundle_2.take_br <= t_take_br2;
	complete_bundle_2.data <= t_result2;
	complete_bundle_2.rsb_ptr <= int_uop2.rsb_ptr;
	complete_bundle_2.rsb_ptr_valid <= t_call2;
     end
   
   always_ff@(posedge clk)
     begin
	complete_bundle_1.rsb_ptr <= int_uop.rsb_ptr;	
	if(t_mul_complete)
	  begin
	     complete_bundle_1.rob_ptr <= t_rob_ptr_out;
	     complete_bundle_1.complete <= 1'b1;
	     complete_bundle_1.faulted <= 1'b0;
	     complete_bundle_1.restart_pc <= 'd0;
	     complete_bundle_1.cause <= MISALIGNED_FETCH;
	     complete_bundle_1.has_cause <= 1'b0;	     
	     complete_bundle_1.take_br <= 1'b0;
	     complete_bundle_1.data <= t_mul_result;
	     complete_bundle_1.rsb_ptr_valid <= 1'b0;
	  end
	else
	  begin
	     complete_bundle_1.rob_ptr <= int_uop.rob_ptr;
	     complete_bundle_1.complete <= t_alu_valid;
	     complete_bundle_1.faulted <= t_mispred_br || t_has_cause;
	     complete_bundle_1.restart_pc <= t_pc;
	     complete_bundle_1.cause <= t_cause;
	     complete_bundle_1.has_cause <= t_has_cause;
	     complete_bundle_1.take_br <= t_take_br;
	     complete_bundle_1.data <= t_result;
	     complete_bundle_1.rsb_ptr_valid <= t_call;	     
	  end
     end // always_ff@ (posedge clk)
`else
   always_comb
     begin
	complete_valid_1 = (r_start_int & t_alu_valid) | t_mul_complete;
	complete_valid_2 = r_start_int2;
     end

   always_comb
     begin
	complete_bundle_2.rob_ptr = int_uop2.rob_ptr;
	complete_bundle_2.complete = t_alu_valid2;
	complete_bundle_2.faulted = t_mispred_br2;
	complete_bundle_2.restart_pc = t_pc_2;
	complete_bundle_2.cause = MISALIGNED_FETCH;
	complete_bundle_2.has_cause = 1'b0;
	complete_bundle_2.take_br = t_take_br2;
	complete_bundle_2.data = t_result2;
	complete_bundle_2.rsb_ptr = int_uop2.rsb_ptr;
	complete_bundle_2.rsb_ptr_valid = t_call2;	
     end
   
   always_comb
     begin
	complete_bundle_1.rsb_ptr = int_uop.rsb_ptr;		
	if(t_mul_complete)
	  begin
	     complete_bundle_1.rob_ptr = t_rob_ptr_out;
	     complete_bundle_1.complete = 1'b1;
	     complete_bundle_1.faulted = 1'b0;
	     complete_bundle_1.restart_pc = 'd0;
	     complete_bundle_1.cause = MISALIGNED_FETCH;
	     complete_bundle_1.has_cause = 1'b0;	     
	     complete_bundle_1.take_br = 1'b0;
	     complete_bundle_1.data = t_mul_result;
	     complete_bundle_1.rsb_ptr_valid = 1'b0;	     	     	     
	  end
	else
	  begin
	     complete_bundle_1.rob_ptr = int_uop.rob_ptr;
	     complete_bundle_1.complete = t_alu_valid;
	     complete_bundle_1.faulted = t_mispred_br || t_has_cause;
	     complete_bundle_1.restart_pc = t_pc;
	     complete_bundle_1.cause = t_cause;
	     complete_bundle_1.has_cause = t_has_cause;
	     complete_bundle_1.take_br = t_take_br;
	     complete_bundle_1.data = t_result;
	     complete_bundle_1.rsb_ptr_valid = t_call;	     	     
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

endmodule
