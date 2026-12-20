`include "machine.vh"
`include "ev6.vh"
`include "rob.vh"
`include "uop.vh"

`ifdef VERILATOR

import "DPI-C" function void pt_alloc(input longint pc,
				      input longint fetch_cycle,
				      input longint alloc_cycle,
				      input int	    rob_id);

import "DPI-C" function void pt_retire(input longint cycle,
				       input int     rob_id,
				       input int     paging_active,
				       input longint page_table_root);



import "DPI-C" function int checker_irq_enabled();

import "DPI-C" function void start_log(input int startlog);

import "DPI-C" function void alloc_uuid(input longint uuid);
import "DPI-C" function void retire_uuid(input longint uuid);


import "DPI-C" function void record_alloc(input int rob_full,
					  input int alloc_one, 
					  input int alloc_two,
					  input int dq_empty,
					  input int uq_full,
					  input int uq_next_full,
					  input int one_insn_avail,
					  input int two_insn_avail,
					  input int active);

import "DPI-C" function void record_retirement(input longint pc,
					       input longint fetch_cycle,
					       input longint alloc_cycle,
					       input longint complete_cycle,
					       input longint retire_cycle,
					       input int     retire_val,
					       input int     retire_ptr,
					       input longint retire_data,
					       input int     fault,
					       input int     br_mispredict,
					       input int     paging_active,
					       input longint page_table_root);

import "DPI-C" function void record_restart(input int restart_cycles, input longint cycle);
import "DPI-C" function void record_ds_restart(input int delay_cycles);
import "DPI-C" function int check_insn_bytes(input longint pc, input int data);


`endif

module core(clk,
	    reset,
	    putchar_fifo_out,
	    putchar_fifo_empty,
	    putchar_fifo_pop,
	    putchar_fifo_wptr,
	    putchar_fifo_rptr,
	    core_state,
	    restart_complete,
	    syscall_emu,
	    took_exc,
	    took_exc_cause,
	    priv,
	    clear_tlb,
	    itb_ctl,
	    dtb_ctl,
	    paging_active,
	    page_table_root,
	    pmu_sel,
	    pmu_value,
	    mode64,
	    head_of_rob_ptr_valid,
	    head_of_rob_ptr,
	    resume,
	    memq_empty,
	    l2_empty,
	    drain_ds_complete,
	    dead_rob_mask,
	    resume_pc,
	    ready_for_resume,
	    flush_req_l1d,
	    flush_req_l1i,
	    wb_no_inv,
	    flush_cl_req,
	    flush_cl_addr,
	    l1d_flush_complete,
	    l1i_flush_complete,
	    l2_flush_complete,
	    insn, 
	    insn_valid,
	    insn_ack,
	    insn_two, 
	    insn_valid_two,
	    
	    insn_ack_two,	    
	    branch_pc,
	    target_pc,
	    branch_pc_valid,
	    branch_pc_is_indirect,	    
	    branch_fault,
	    took_branch,
	    bpu_idx,
	    restart_pc,
	    restart_src_pc,
	    restart_src_is_indirect,
	    restart_valid,
	    restart_ack,	    
	    core_mem_req_ack,
	    core_mem_req,
	    core_mem_req_valid,

	    
	    core_mem_rsp,
	    core_mem_rsp_valid,
	    core_mem_blk_valid,
	    core_mem_wake_valid,
	    core_mem_st_done_valid,
	    core_mem_st_done_idx,
	    lsu_sb,
	    restart_color,
	    mem_color_busy,
	    mem_quiet,
	    clr_link_reg,
	    alloc_valid,
	    alloc_two_valid,
	    iq_none_valid,
	    iq_one_valid,
	    in_branch_recovery,
	    retire_reg_ptr,
	    retire_reg_data,
	    retire_reg_valid,
	    
	    retire_reg_two_ptr,
	    retire_reg_two_data,
	    retire_reg_two_valid,
	    retire_valid,
	    retire_two_valid,
	    retire_pc,
	    retire_two_pc,
	    rob_empty,
	    retired_call,
	    retired_call_ret_addr,
	    retired_ret,
	    retired_rob_ptr_valid,
	    retired_rob_ptr_two_valid,
	    retired_rob_ptr,
	    retired_rob_ptr_two,
	    monitor_ack,
	    mtimecmp,
	    mtimecmp_val,
	    took_irq,
	    got_break,
	    got_ud,
	    got_bad_addr,
	    got_monitor,
	    inflight,
	    epc,
	    core_mark_dirty_valid,
	    core_mark_dirty_addr,
	    core_mark_dirty_rsp_valid,
	    pending_irq,
	    alpha_eir,
	    reset_pal_en,
	    reset_palmode,
	    reset_pal_base,
	    reset_i_ctl,
	    counters
	    );
   input logic clk;
   input logic reset;
   output logic [7:0] putchar_fifo_out;
   output logic       putchar_fifo_empty;
   input logic 	      putchar_fifo_pop;
   output logic [3:0] putchar_fifo_wptr;
   output logic [3:0] putchar_fifo_rptr;
   
   output logic [4:0] core_state;
   output logic	restart_complete;
   input logic syscall_emu;
   output logic	took_exc;
   output logic [4:0] took_exc_cause;   /* cause_t of the took_exc entry (co-sim checker) */
   output logic [1:0] priv;
   output	      clear_tlb;
   output ev6_itb_ctl_t itb_ctl;   /* exec -> l1i_2way ev6_ixlate */
   output ev6_dtb_ctl_t dtb_ctl;   /* exec -> l1d ev6_dxlate */
   output logic	      paging_active;
   output logic [63:0] page_table_root;
   /* HW_TOPDOWN counter select / value (registered; see the counter bank) */
   input logic [3:0]  pmu_sel;
   output logic [47:0] pmu_value;
   
   output logic	mode64;
   output logic head_of_rob_ptr_valid;
   output logic [`LG_ROB_ENTRIES-1:0] head_of_rob_ptr;
   input logic resume;
   input logic memq_empty;
   input logic l2_empty;
   output logic drain_ds_complete;
   output logic [(1<<`LG_ROB_ENTRIES)-1:0] dead_rob_mask;
   
   input logic [(`M_WIDTH-1):0] resume_pc;
   output logic 		ready_for_resume;
   output logic 		flush_req_l1d;
   output logic 		flush_req_l1i;
   output logic			wb_no_inv;
   
   output logic flush_cl_req;
   output logic [(`M_WIDTH-1):0] flush_cl_addr;
   input logic 	l1d_flush_complete;
   input logic 	l1i_flush_complete;
   input logic 	l2_flush_complete;
	
   input 	insn_fetch_t insn;
   input logic 	insn_valid;
   output logic insn_ack;

   input 	insn_fetch_t insn_two;
   input logic 	insn_valid_two;
   output logic insn_ack_two;
   
   
   output logic [(`M_WIDTH-1):0] restart_pc;
   output logic [(`M_WIDTH-1):0] restart_src_pc;
   output logic 		 restart_src_is_indirect;
   output logic 		 restart_valid;
   input logic 			 restart_ack;
   
   output logic [(`M_WIDTH-1):0] branch_pc;
   output logic [(`M_WIDTH-1):0] target_pc;
   output logic 		 branch_pc_valid;
   output logic			 branch_pc_is_indirect;
   
   output logic 		 branch_fault;
   output logic 		 took_branch;
   output logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;
   
   /* mem port */
   input logic 	 core_mem_req_ack;
   
   output logic  core_mem_req_valid;
   output 	 mem_req_t core_mem_req;

  
   input 	 mem_rsp_t core_mem_rsp;
   input logic 	 core_mem_rsp_valid;
   /* r9999 l1d (PALCODE.md 2e) : block / wake / store-drained strobes for the
    * exec LSU (lsu_idx, rob_ptr, blk code ride in core_mem_rsp) */
   input logic 	 core_mem_blk_valid;
   input logic 	 core_mem_wake_valid;
   input logic 	 core_mem_st_done_valid;
   input logic [`LG_MEM_SCHED_ENTRIES-1:0] core_mem_st_done_idx;
   output 	 lsu_sb_t lsu_sb;
   output logic  restart_color;
   input logic [1:0] mem_color_busy;   /* l1d : a memory op of color c is in flight */
   input logic 	 mem_quiet;          /* l1d : nothing accepted is still in flight */
   /* clear the LDx_L lock : trap delivery, except the transparent TB-miss
    * flows (alpha_interp.cc enter_pal, HRM D.23) */
   output logic  clr_link_reg;

   		
   output logic [6:0] 			  retire_reg_ptr;
   output logic [`M_WIDTH-1:0] 		  retire_reg_data;
   output logic 			  retire_reg_valid;

   output logic [6:0] 			  retire_reg_two_ptr;
   output logic [`M_WIDTH-1:0] 		  retire_reg_two_data;
   output logic 			  retire_reg_two_valid;

   output logic 			  alloc_valid;
   output logic 			  alloc_two_valid;

   output logic 			  iq_one_valid;
   output logic 			  iq_none_valid;
      
   output logic 			  in_branch_recovery;
   
   output logic 			  retire_valid;
   output logic 			  retire_two_valid;
   
   output logic [(`M_WIDTH-1):0] 	  retire_pc;
   output logic [(`M_WIDTH-1):0] 	  retire_two_pc;
   output logic 			  retired_call;
   output logic [(`M_WIDTH-1):0]	  retired_call_ret_addr;
   
   output logic 			  retired_ret;

   output logic 			  retired_rob_ptr_valid;

   output logic retired_rob_ptr_two_valid;
   output logic [`LG_ROB_ENTRIES-1:0]	  retired_rob_ptr;
   output logic [`LG_ROB_ENTRIES-1:0] retired_rob_ptr_two;
   
   
   input logic 			      monitor_ack;
   output logic			      rob_empty;

   input logic [63:0]		      mtimecmp;
   input logic			      mtimecmp_val;
   
   output logic			      took_irq;
   output logic			      got_break;
   output logic			      got_ud;
   output logic			      got_bad_addr;
   output logic			      got_monitor;
   
   output logic [`LG_ROB_ENTRIES:0] 	  inflight;
   output logic [`M_WIDTH-1:0] 		  epc;

   output logic				  core_mark_dirty_valid;
   output [63:0]			  core_mark_dirty_addr;
   input logic				  core_mark_dirty_rsp_valid;   
   output logic				  pending_irq;
   /* the board's irq_h<5:0> -> ISUM EI<38:33> */
   input logic [5:0]			  alpha_eir;
   /* the PAL substrate's reset state (core_l1d_l1i) */
   input logic 				  reset_pal_en;
   input logic 				  reset_palmode;
   input logic [63:0]			  reset_pal_base;
   input logic [63:0]			  reset_i_ctl;
   
   
   input	      counters_t counters;
   /* declared ahead of first use (strict tools such as XSIM reject use before declaration) */
   logic [`LG_ROB_ENTRIES:0] r_rob_next_head_ptr, n_rob_next_head_ptr;
   logic [4:0] 		     n_cause, r_cause;
   logic 		     t_arch_fault;
   logic [`LG_ROB_ENTRIES:0] r_rob_head_ptr, n_rob_head_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_tail_ptr, n_rob_tail_ptr;
   logic [`LG_ROB_ENTRIES:0] r_rob_next_tail_ptr, n_rob_next_tail_ptr;
   logic 		     t_alloc, t_alloc_two, t_retire, t_retire_two, t_rat_copy, t_clr_rob;
   logic 		     t_complete_valid_1, t_complete_valid_2;
   logic 		     t_can_retire_rob_head;
   logic r_update_csr_exc, n_update_csr_exc;
   wire	w_dec_is_cmov;
   wire	w_dec2_is_cmov;

   typedef enum logic [4:0] {
			     FLUSH_FOR_HALT = 'd0,
			     HALT = 'd1, 
			     ACTIVE = 'd2,
			     DRAIN = 'd3, 
			     RAT = 'd4, 
			     ALLOC_FOR_SERIALIZE ='d5,
			     FLUSH_CACHE = 'd6,
			     HANDLE_MONITOR = 'd7,
			     ALLOC_FOR_MONITOR = 'd8,			    
			     WAIT_FOR_MONITOR = 'd9,
			     HALT_WAIT_FOR_RESTART = 'd10,
			     WAIT_FOR_SERIALIZE_AND_RESTART = 'd11,
			     WAIT_FOR_ACK = 'd12,
			     MONITOR_WAIT_FOR_ACK = 'd13,
			     ARCH_FAULT = 'd14,
			     WRITE_CSRS = 'd15,
			     WAIT_FOR_CSR_WRITE = 'd16,
			     WAIT_FOR_MMU = 'd17
			     } state_t;
   
   state_t r_state, n_state;
   
   
   localparam N_PRF_ENTRIES = (1<<`LG_PRF_ENTRIES);
   /* architectural integer registers : r0-r31 and the eight 21264
    * PALshadow registers (32-39, decode_alpha int_reg) */
   localparam N_ARCH_REGS = 40;
   localparam N_ROB_ENTRIES = (1<<`LG_ROB_ENTRIES);
   localparam N_UQ_ENTRIES = (1<<`LG_UQ_ENTRIES);
   
   localparam N_DQ_ENTRIES = (1<<`LG_DQ_ENTRIES);
   localparam HI_EBITS = `M_WIDTH-32;

   logic 				  t_push_dq_one, t_push_dq_two;
   
   uop_t r_dq[N_DQ_ENTRIES-1:0];

   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_head_ptr, n_dq_head_ptr;
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_next_head_ptr, n_dq_next_head_ptr;
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_next_tail_ptr, n_dq_next_tail_ptr;
   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_cnt, n_dq_cnt;
   
   logic [`LG_DQ_ENTRIES:0] 		  r_dq_tail_ptr, n_dq_tail_ptr;
   logic 				  t_dq_empty, t_dq_full, t_dq_next_empty, t_dq_next_full;
   
   logic 				  r_got_restart_ack, n_got_restart_ack;

   wire [63:0]				  w_exc_pc;
   /* 21264 PAL substrate state from exec, to decode */
   wire				  w_pal_en, w_palmode, w_shadow_en, w_hw_ok, w_cm_kernel;
   wire				  w_fen, w_alpha_irq;
   wire					  w_exec_clear_tlb;

   mrob_entry_t r_rob_even[(N_ROB_ENTRIES/2)-1:0];
   mrob_entry_t r_rob_odd[(N_ROB_ENTRIES/2)-1:0];
   mrob_entry_t t_mrob_tail, t_mrob_next_tail;
   mrob_entry_t t_mrob_head, t_mrob_next_head;
   /* the retire port's and the traces' register numbers (top.cc) : 0-31 int,
    * 32-63 FP, 64-71 PALshadow */
   wire [6:0] w_ext_ldst = t_mrob_head.valid_fp_dst ? {2'b01, t_mrob_head.ldst[4:0]} : {t_mrob_head.ldst[5], 1'b0, t_mrob_head.ldst[4:0]};
   wire [6:0] w_ext_next_ldst = t_mrob_next_head.valid_fp_dst ? {2'b01, t_mrob_next_head.ldst[4:0]} : {t_mrob_next_head.ldst[5], 1'b0, t_mrob_next_head.ldst[4:0]};
   
   mrob_entry_t t_mrob_even_head, t_mrob_odd_head;
   
   
   rob_entry_t r_rob[N_ROB_ENTRIES-1:0];   
   logic [63:0] r_rob_addr[N_ROB_ENTRIES-1:0];
   
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_complete;
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_sd_complete;

   logic 				  t_core_store_data_ptr_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  t_core_store_data_ptr;
 		  
   logic 				  t_rob_head_complete, t_rob_next_head_complete;
   
   
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_inflight, r_rob_dead_insns;
   /* memory ops in the ROB : a restart does not wait for them (r9999) */
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_is_mem;
   wire [1:0] 				  w_exec_color_pending;
   /* the color the next restart flips TO must have nothing left in flight
    * (r9999) : dead ops of the current color may still be in the LSU / l1d
    * after the restart - their answers are dropped as stale and a queued one
    * is dropped at the l1d's MQ head before it can touch memory or a device */
`ifdef RESTART_MEM_QUIET
   /* debug knob : restart only once the memory system is empty (S2-S3) */
   wire 				  w_next_color_busy = !mem_quiet | (w_exec_color_pending != 2'd0);
`else
   wire 				  w_next_color_busy = mem_color_busy[!restart_color] | w_exec_color_pending[!restart_color];
`endif
   /* 21264 D-stream trap info per ROB entry : decode's mem info (opcode, Ra,
    * hw type) at allocation, the l1d's {fo_w, fo_r, acv} at the answer;
    * latched for exec at ARCH_FAULT (the head moves on before WRITE_CSRS) */
   logic [15:0] 			  r_rob_mminfo[N_ROB_ENTRIES-1:0];
   logic [2:0] 				  r_rob_mmbits[N_ROB_ENTRIES-1:0];
   logic [15:0] 			  r_exc_mminfo;
   /* an FP instruction retired : EXC_SUM clears (alpha_interp clears it as
    * each enabled FP instruction starts; nothing reads it in between) */
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_is_fp;
   logic 				  r_fp_retired;
   /* FP arithmetic traps (alpha_interp ev6_fp_check), decided at retire :
    * the exceptions each entry completed with, its qualifiers and Fc */
   logic [6:0] 				  r_rob_fx[N_ROB_ENTRIES-1:0];
   logic [N_ROB_ENTRIES-1:0] 		  r_rob_iov;
   logic [7:0] 				  r_rob_fpq[N_ROB_ENTRIES-1:0];
   logic [63:0] 			  r_exc_fpsum;
   logic [63:0] 			  w_fpcr;
   logic 				  t_arith_trap;
   logic 				  t_take_arith;
   logic [63:0] 			  t_arith_sum;
   always_ff@(posedge clk)
     begin
	if(t_alloc)
	  begin
	     r_rob_fx[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 7'd0;
	     r_rob_iov[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	  end
	if(t_alloc_two)
	  begin
	     r_rob_fx[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 7'd0;
	     r_rob_iov[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	  end
	if(t_complete_valid_1)
	  begin
	     r_rob_iov[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_1.iov;
	  end
	if(t_complete_valid_2)
	  begin
	     r_rob_fx[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_2.fx;
	  end
	if(t_take_arith)
	  begin
	     r_exc_fpsum <= t_arith_sum;
	  end
     end // always_ff

   /* ev6_fp_check : exc = the exceptions (an unmasked INV folded in); the
    * enables are INV / DZE / OVF, + UNF / IOV for /U (/V), + INE for /I;
    * /S lets FPCR's disables suppress them; an unmasked INV always traps.
    * any exception whose FPCR status bit is clear also traps, so PAL can
    * set it (HRM 6.7.1).  EXC_SUM = SET_x <47:42> (sign-extended), the
    * trap bits <6:1>, SWC <0>, REG = Fc <12:8> */
   always_comb
     begin
	logic [6:0] t_fx;
	logic [7:0] t_q;
	logic [5:0] t_exc;
	logic [5:0] t_en;
	logic [5:0] t_dis;
	logic [5:0] t_trap;
	logic [5:0] t_fresh;
	t_fx = r_rob_fx[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	t_q = r_rob_fpq[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	/* bits {IOV, INE, UNF, OVF, DZE, INV} */
	t_exc = t_fx[5:0] | {5'd0, t_fx[6]};
	t_en = {t_q[5], t_q[6], t_q[5], 3'b111};
	t_dis = {1'b0, w_fpcr[62], w_fpcr[61], w_fpcr[51], w_fpcr[50], w_fpcr[49]};
	t_trap = t_exc & t_en & ~(t_q[7] ? t_dis : 6'd0);
	t_trap = t_trap | {5'd0, t_fx[6]};
	t_fresh = t_exc & ~w_fpcr[57:52];
	t_arith_trap = w_pal_en & ((t_trap | t_fresh) != 6'd0);
	t_arith_sum = {{16{t_fresh[5]}}, t_fresh, 29'd0, t_q[4:0], 1'b0, t_trap, t_q[7]};
	/* integer /V overflow (alpha_interp ev6_int_overflow, as ES40-Emu) :
	 * EXC_SUM = IOV <6> | integer destination <7> | REG = Rc */
	if(r_rob_iov[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]])
	  begin
	     t_arith_trap = w_pal_en;
	     t_arith_sum = {51'd0, t_q[4:0], 8'hc0};
	  end
     end
   always_ff@(posedge clk)
     begin
	r_fp_retired <= reset ? 1'b0 :
			((t_retire & r_rob_is_fp[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]]) |
			 (t_retire_two & r_rob_is_fp[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]]));
     end
   logic [2:0] 				  r_exc_mmbits;
   wire 				  w_rsp_dfault = core_mem_rsp.bad_addr | core_mem_rsp.dtb_miss |
							 core_mem_rsp.acv | core_mem_rsp.fo_r | core_mem_rsp.fo_w;
   always_ff@(posedge clk)
     begin
	if(core_mem_rsp_valid)
	  begin
	     r_rob_mmbits[core_mem_rsp.rob_ptr] <= {core_mem_rsp.fo_w, core_mem_rsp.fo_r, core_mem_rsp.acv};
	  end
	if((r_state == ACTIVE) && t_can_retire_rob_head && t_rob_head.faulted && t_arch_fault)
	  begin
	     r_exc_mminfo <= r_rob_mminfo[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	     r_exc_mmbits <= r_rob_mmbits[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	  end
     end // always_ff@ (posedge clk)
   /* trap delivery (exception entry), except an ITB miss (HRM D.23) */
   assign clr_link_reg = r_update_csr_exc & (r_cause != FETCH_PAGE_FAULT);
   logic [N_ROB_ENTRIES-1:0] 		  t_clr_mask;
   
   rob_entry_t t_rob_head, t_rob_next_head, t_rob_tail, t_rob_next_tail;

   logic [N_PRF_ENTRIES-1:0] n_prf_free, r_prf_free;
   wire [N_PRF_ENTRIES-1:0]  w_prf_free_even, w_prf_free_odd;
   wire  w_prf_free_even_full, w_prf_free_odd_full;
   logic r_bank_sel;
   
   
   logic [N_PRF_ENTRIES-1:0] n_retire_prf_free, r_retire_prf_free;
      
   
   logic [`LG_PRF_ENTRIES-1:0]  n_prf_entry, n_prf_entry2;

   //rob
   logic 		     t_rob_empty, t_rob_full, t_rob_next_full, t_rob_next_empty;

   logic [`LG_RET_STACK_ENTRIES:0] r_rsb_head_ptr, r_rsb_next_head_ptr;
   logic [`LG_RET_STACK_ENTRIES:0] r_rsb_tail_ptr, r_rsb_next_tail_ptr;
   logic [`LG_RET_STACK_ENTRIES:0] n_rsb_head_ptr, n_rsb_next_head_ptr;
   logic [`LG_RET_STACK_ENTRIES:0] n_rsb_tail_ptr, n_rsb_next_tail_ptr;         
   logic [63:0]			   w_rsb;
   logic [`LG_RET_STACK_ENTRIES-1:0] w_rsb_ptr;
   
   logic [63:0]			   r_rsb [(1<<`LG_RET_STACK_ENTRIES)-1:0];
   
   /* arch registers: 0-31 integer r0-r31, 32-63 floating f0-f31 */
   logic [`LG_PRF_ENTRIES-1:0] r_alloc_rat[N_ARCH_REGS-1:0];
   logic [`LG_PRF_ENTRIES-1:0] r_retire_rat[N_ARCH_REGS-1:0];

   /* FP rename domain (r9999) : f0-f31 have their own map and free list.  names
    * are banked by writer to match fp_regfile : bank 0 (MSB 0) the FP pipe,
    * bank 1 the mem pipe (loads, itofx).  one FP destination is allocated per
    * cycle */
   logic [N_PRF_ENTRIES-1:0] 	    n_fp_prf_free, r_fp_prf_free;
   logic [N_PRF_ENTRIES-1:0] 	    n_retire_fp_prf_free, r_retire_fp_prf_free;
   logic [`LG_PRF_ENTRIES-1:0] 	    r_fp_alloc_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0] 	    r_fp_retire_rat[31:0];
   logic [`LG_PRF_ENTRIES-1:0] 	    n_fp_prf_entry;
   logic 			    t_fp_dst_is_mem;
   wire [`LG_PRF_ENTRIES-1:0] 	    w_fp_ffs0, w_fp_ffs1;
   wire 			    w_fp_b0_full, w_fp_b1_full;
   logic 			    t_enough_fprfs, t_enough_next_fprfs;
   logic 			    t_free_fp_reg;
   logic [`LG_PRF_ENTRIES-1:0] 	    t_fp_retire_pdst, t_fp_retire_old_pdst;
   logic [4:0] 			    t_fp_retire_ldst;

   logic [N_ROB_ENTRIES-1:0] 	    uq_wait, mq_wait, fp_uq_wait;
   

   
   
   logic		     t_took_irq, r_took_irq;
   
   logic 		     t_possible_to_alloc;
   
   
   logic 		     t_fold_uop, t_fold_uop2;
   
   logic 		     t_clr_dq;
   logic 		     t_enough_iprfs;
   logic 		     t_enough_next_iprfs;
   
   
   
   logic 		     t_bump_rob_head;
   
   logic [(`M_WIDTH-1):0]    n_restart_pc, r_restart_pc;
   logic [(`M_WIDTH-1):0]    n_restart_src_pc, r_restart_src_pc;
   logic 		     n_restart_src_is_indirect, r_restart_src_is_indirect;
   
   logic [(`M_WIDTH-1):0]    n_branch_pc, r_branch_pc;
   logic [(`M_WIDTH-1):0]    n_target_pc, r_target_pc;   
   logic 		     n_took_branch, r_took_branch;
   logic 		     n_branch_valid, r_branch_valid;
   logic		     n_branch_pc_is_indirect, r_branch_pc_is_indirect;
   
   logic 		     n_branch_fault,r_branch_fault;
   logic [`LG_BPU_TBL_SZ-1:0] n_bpu_idx, r_bpu_idx;   
         
   logic 		     n_restart_valid,r_restart_valid;
   logic 		     n_take_br, r_take_br;

   logic 		     n_got_break, r_got_break;
   logic 		     n_pending_break, r_pending_break;
   logic 		     n_pending_badva, r_pending_badva;
   logic 		     n_pending_ii, r_pending_ii;
   logic 		     n_got_ud, r_got_ud;
   logic 		     n_got_monitor, r_got_monitor;
   logic 		     n_got_bad_addr, r_got_bad_addr;
   

   logic 		     n_l1i_flush_complete, r_l1i_flush_complete;
   logic 		     n_l1d_flush_complete, r_l1d_flush_complete;
   logic 		     n_l2_flush_complete, r_l2_flush_complete;
   
   
   logic [63:0]		     r_tval, n_tval;
   logic [63:0]		     r_epc, n_epc;
   
   
   
   complete_t t_complete_bundle_1, t_complete_bundle_2;
   
   logic 		     t_any_complete;
   

   logic 		     t_free_reg;
   logic [`LG_PRF_ENTRIES-1:0] t_free_reg_ptr;
   
   logic 		       t_free_reg_two;
   logic [`LG_PRF_ENTRIES-1:0] t_free_reg_two_ptr;
   

   
   logic [`LG_PRF_ENTRIES:0] 	    t_gpr_ffs, t_gpr_ffs2;
   logic 			    t_gpr_ffs_full, t_gpr_ffs2_full;
   wire [`LG_PRF_ENTRIES:0] 	    w_gpr_ffs_even, w_gpr_ffs_odd;
   
   logic 		     t_uq_full, t_uq_next_full;
   
   logic 		     n_ready_for_resume, r_ready_for_resume;
   
   
   mem_req_t t_mem_req;
   logic 		     t_mem_req_valid;

   logic 		     n_machine_clr, r_machine_clr;
   logic 		     n_flush_req_l1d, r_flush_req_l1d;
   logic 		     n_flush_req_l1i, r_flush_req_l1i;
   logic		     n_wb_no_inv, r_wb_no_inv;
   
   
   logic 		     n_flush_cl_req, r_flush_cl_req;
   logic [(`M_WIDTH-1):0]    n_flush_cl_addr, r_flush_cl_addr;
   logic 		     r_ds_done, n_ds_done;
   logic		     n_mmu_mark_dirty, r_mmu_mark_dirty;

   logic [63:0]		     r_dirty_addr;
   logic		     n_clear_tlb, r_clear_tlb;
   
   assign core_mark_dirty_valid = r_mmu_mark_dirty;
   assign core_mark_dirty_addr = r_dirty_addr;
   assign clear_tlb = w_exec_clear_tlb | r_clear_tlb;
   
   logic		     n_arch_fault, r_arch_fault;
   
   
   assign core_state = r_state;
   
   logic 	r_pending_fault, n_pending_fault;
   /* r9999 oldest_first (8e7080f) : an oldest_first uop is allocated, and
    * nothing younger is until it retires (it issues only at the ROB head) */
   logic 	r_oldest_first_pending, n_oldest_first_pending;
   logic [31:0] r_restart_cycles, n_restart_cycles;
   logic 	r_irq, n_irq;
   wire [1:0] 	w_priv;
   wire 	w_priv_update;
   assign priv = w_priv;

   
   wire [63:0] 	w_mip, w_mie, w_mideleg, w_mstatus;
   wire [63:0] 	w_pending_irq = w_mip & w_mie;

   wire 	w_mstatus_mie = w_mstatus[3];
   wire 	w_mstatus_sie = w_mstatus[1];
   
   wire [63:0] 	w_en_m_irqs = w_mstatus_mie ? (~w_mideleg) : 64'd0;
   wire [63:0] 	w_en_s_irqs = (~w_mideleg) | (w_mstatus_sie ? w_mideleg : 64'd0);
   
   wire [63:0] 	w_enabled_irqs = (
				  (w_priv == 2'd3) ? w_en_m_irqs : 
				  (w_priv == 2'd1 ? w_en_s_irqs : (~(64'd0) ))
				  ) & w_pending_irq;


`ifdef VERILATOR
   logic	w_any_irq;
   always_comb
     begin
	if(w_pal_en)
	  begin
	     /* 21264 : ISUM != 0 outside palmode (exec) */
	     w_any_irq = w_alpha_irq;
	  end
	else if(checker_irq_enabled()!=32'd0)
	  begin
	     w_any_irq = (|w_enabled_irqs[31:0]) & (|w_pending_irq[31:0]);	     
	  end
	else
	  begin
	     w_any_irq = 1'b0;
	  end
     end
`else
   wire 	w_any_irq = w_pal_en ? w_alpha_irq : ((|w_enabled_irqs[31:0]) & (|w_pending_irq[31:0]));
`endif

   
   wire [5:0] 	w_irq_id;
   find_first_set#(5) irq_ffs(.in(w_enabled_irqs[31:0]),
			      .y(w_irq_id));
   
   logic t_divide_ready;

   always_ff@(posedge clk)
     begin
	pending_irq <= reset ? 1'b0 : w_any_irq;
     end
      
   always_comb
     begin
	core_mem_req_valid = t_mem_req_valid;
	core_mem_req = t_mem_req;
     end // always_comb
   

   assign ready_for_resume = r_ready_for_resume;
   assign in_branch_recovery = (r_state == DRAIN) || (r_state == RAT);
`ifdef VERILATOR
   /* debug only (r9999) : a restart that waits a long time names what it is
    * waiting on */
   logic [31:0] r_dbg_drain_cyc;
   always_ff@(posedge clk)
     begin
	r_dbg_drain_cyc <= (reset || (r_state != DRAIN)) ? 32'd0 : (r_dbg_drain_cyc + 32'd1);
	if(r_dbg_drain_cyc == 32'd100000)
	  begin
	     $display("[DRAINWAIT] cyc=%0d nonmem_inflight=%x color=%b mem_color_busy=%b exec_color_pending=%b div_ready=%b",
		      r_cycle, (r_rob_inflight & ~r_rob_is_mem), restart_color,
		      mem_color_busy, w_exec_color_pending, t_divide_ready);
	     for(integer i = 0; i < N_ROB_ENTRIES; i = i + 1)
	       begin
		  if(r_rob_inflight[i] & !r_rob_is_mem[i])
		    begin
		       $display("[DRAINWAIT]   rob %0d pc %x", i, i[0] ? r_rob_odd[i >> 1].pc : r_rob_even[i >> 1].pc);
		    end
	       end
	  end
     end
`endif
      
   assign head_of_rob_ptr_valid = (r_state == ACTIVE);
   assign head_of_rob_ptr = r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
   wire [63:0]	w_rob_head_addr = r_rob_addr[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
   
   assign flush_req_l1d = r_flush_req_l1d;
   assign flush_req_l1i = r_flush_req_l1i;
   assign wb_no_inv = r_wb_no_inv;
   assign flush_cl_req = r_flush_cl_req;
   assign flush_cl_addr = r_flush_cl_addr;

   assign took_irq = r_took_irq;
   assign got_break = r_got_break;
   assign got_ud = r_got_ud;
   assign got_bad_addr = r_got_bad_addr;
   assign got_monitor = r_got_monitor;
   assign epc = r_epc;
   
   popcount #(`LG_ROB_ENTRIES) inflight0 (.in(r_rob_inflight), 
					  .out(inflight));

   
   uop_t t_uop, t_dec_uop, t_alloc_uop;
   uop_t t_uop2, t_dec_uop2, t_alloc_uop2;
   /* DTB fill ring (decode_alpha hw_mtpr DTB_TAG0/PTE0) : exec holds the
    * values; core counts writers allocated / retired (r9999's CP0 sequence).
    * one writer allocated and one retired per cycle; a flush drops every
    * un-retired writer, so alloc resyncs to retire */
   localparam N_IPRW = 4;
   wire 	w_uop_iprw = (t_uop.op == HW_MTPR) & (t_uop.imm[7:1] == 7'h10);
   wire 	w_uop2_iprw = (t_uop2.op == HW_MTPR) & (t_uop2.imm[7:1] == 7'h10);
   logic [2:0] 	r_iprw_alloc_seq, n_iprw_alloc_seq;
   logic [2:0] 	r_iprw_retire_seq, n_iprw_retire_seq;
   logic 	r_retire_iprw_valid;
   wire [2:0] 	w_iprw_inflight = r_iprw_alloc_seq - r_iprw_retire_seq;
   wire 	w_iprw_full = (w_iprw_inflight == N_IPRW);
      
   assign insn_ack = !t_dq_full && insn_valid && (r_state == ACTIVE) &&
		     (w_dec_is_cmov ? !t_dq_next_full : 1'b1);
   assign insn_ack_two = !t_dq_full &&
			 insn_valid &&
			 !w_dec_is_cmov &&
			 !t_dq_next_full &&
			 insn_valid_two &&
			 !w_dec2_is_cmov && (r_state == ACTIVE);
   
   assign restart_pc = r_restart_pc;
   assign restart_src_pc = r_restart_src_pc;
   assign restart_src_is_indirect = r_restart_src_is_indirect;

   assign dead_rob_mask = r_rob_dead_insns;   
   assign restart_valid = r_restart_valid;

   
   assign branch_pc = r_branch_pc;
   assign target_pc = r_target_pc;
   assign branch_pc_valid = r_branch_valid;
   assign branch_pc_is_indirect = r_branch_pc_is_indirect;
   
   assign branch_fault = r_branch_fault;
   assign bpu_idx = r_bpu_idx;
   

   assign took_branch = r_took_branch;
   
   logic r_mode64, n_mode64;
   assign mode64 = r_mode64;
   assign took_exc = r_update_csr_exc;
   assign took_exc_cause = r_cause;
   
   logic [63:0] r_cycle;
   always_ff@(posedge clk)
     begin
	r_cycle <= reset ? 'd0 : r_cycle + 'd1;
     end

   always_ff@(posedge clk)
     begin
	if(n_mmu_mark_dirty)
	  begin
	     r_dirty_addr <= w_rob_head_addr;
	  end
     end

`ifdef VERILATOR
   logic [31:0] r_clear_cnt;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_clear_cnt <= 'd0;
	  end
	else if(n_ds_done)
	  begin
	     r_clear_cnt <=  r_clear_cnt + 'd1;
	  end
     end
`endif


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_arch_fault <= 1'b0;
	     r_update_csr_exc <= 1'b0;
	     r_flush_req_l1i <= 1'b0;
	     r_flush_req_l1d <= 1'b0;
	     r_wb_no_inv <= 1'b0;
	     r_flush_cl_req <= 1'b0;
	     r_flush_cl_addr <= 'd0;
	     r_restart_pc <= 'd0;
	     r_restart_src_pc <= 'd0;
	     r_restart_src_is_indirect <= 1'b0;
	     r_branch_pc <= 'd0;
	     r_target_pc <= 'd0;
			    
	     r_took_branch <= 1'b0;
	     r_branch_valid <= 1'b0;
	     r_branch_pc_is_indirect <= 1'b0;
	     r_branch_fault <= 1'b0;
	     r_bpu_idx <= 'd0;
	     
	     r_restart_valid <= 1'b0;
	     r_take_br <= 1'b0;
	     r_got_break <= 1'b0;
	     r_pending_break <= 1'b0;
	     r_pending_badva <= 1'b0;
	     r_pending_ii <= 1'b0;
	     r_got_ud <= 1'b0;
	     r_got_bad_addr <= 1'b0;
	     r_got_monitor <= 1'b0;
	     r_ready_for_resume <= 1'b0;
	     r_l1i_flush_complete <= 1'b0;
	     r_l1d_flush_complete <= 1'b0;
	     r_l2_flush_complete <= 1'b0;
	     r_epc <= 'd0;
	     drain_ds_complete <= 1'b0;	     
	     r_ds_done <= 1'b0;
	     r_mmu_mark_dirty <= 1'b0;
	     r_clear_tlb <= 1'b0;
	  end
	else
	  begin
	     r_arch_fault <= n_arch_fault;
	     r_update_csr_exc <= n_update_csr_exc;
	     r_flush_req_l1d <= n_flush_req_l1d;
	     r_flush_req_l1i <= n_flush_req_l1i;
	     r_wb_no_inv <= n_wb_no_inv;
	     r_flush_cl_req <= n_flush_cl_req;
	     r_flush_cl_addr <= n_flush_cl_addr;
	     r_restart_pc <= n_restart_pc;
	     r_restart_src_pc <= n_restart_src_pc;
	     r_restart_src_is_indirect <= n_restart_src_is_indirect;
	     r_branch_pc <= n_branch_pc;
	     r_target_pc <= n_target_pc;
	     r_took_branch <= n_took_branch;
	     r_branch_valid <= n_branch_valid;
	     r_branch_pc_is_indirect <= n_branch_pc_is_indirect;
	     r_branch_fault <= n_branch_fault;
	     r_bpu_idx <= n_bpu_idx;
	     
	     r_restart_valid <= n_restart_valid;
	     r_take_br <= n_take_br;
	     r_got_break <= n_got_break;
	     r_pending_break <= n_pending_break;
	     r_pending_badva <= n_pending_badva;
	     r_pending_ii <= n_pending_ii;	     
	     r_got_ud <= n_got_ud;
	     r_got_bad_addr <= n_got_bad_addr;
	     r_got_monitor <= n_got_monitor;
	     r_ready_for_resume <= n_ready_for_resume;
	     r_l1i_flush_complete <= n_l1i_flush_complete;
	     r_l1d_flush_complete <= n_l1d_flush_complete;
	     r_l2_flush_complete <= n_l2_flush_complete;
	     r_epc <= n_epc;
	     drain_ds_complete <= r_ds_done;	     
	     r_ds_done <= n_ds_done;
	     r_mmu_mark_dirty <= n_mmu_mark_dirty;
	     r_clear_tlb <= n_clear_tlb;
	  end
     end // always_ff@ (posedge clk)

   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_mode64 <= 1'b1;	     
	     r_state <= FLUSH_FOR_HALT;
	     r_irq <= 1'b0;
	     r_restart_cycles <= 'd0;
	     r_machine_clr <= 1'b0;
	     r_got_restart_ack <= 1'b0;
	     r_cause <= MISALIGNED_FETCH;
	     r_tval <= 'd0;
	     r_pending_fault <= 1'b0;
	     r_oldest_first_pending <= 1'b0;
	     r_iprw_alloc_seq <= 3'd0;
	     r_iprw_retire_seq <= 3'd0;
	     r_retire_iprw_valid <= 1'b0;
	  end
	else
	  begin
	     r_iprw_alloc_seq <= n_iprw_alloc_seq;
	     r_iprw_retire_seq <= n_iprw_retire_seq;
	     r_retire_iprw_valid <= t_retire & t_mrob_head.is_iprw;
	     r_mode64 <= n_mode64;
	     r_state <= n_state;
	     r_irq <= n_irq;
	     r_restart_cycles <= n_restart_cycles;
	     r_machine_clr <= n_machine_clr;
	     r_got_restart_ack <= n_got_restart_ack;
	     r_cause <= n_cause;
	     r_tval <= n_tval;
	     r_pending_fault <= n_pending_fault;
	     r_oldest_first_pending <= n_oldest_first_pending;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_took_irq <= 1'b0;
	  end
	else
	  begin
	     if(t_retire)
	       begin
		  //if(r_took_irq)
		  //$display("clearing took irq at cycle %d, retire pc %x", r_cycle, t_rob_head.pc);
		  r_took_irq <= 1'b0;
	       end
	     else if(t_took_irq)
	       begin

		  //$display("setting took irq at cycle %d", r_cycle);
		  r_took_irq <= 1'b1;
	       end
	  end
     end

   always_ff@(posedge clk)
     begin
   	if(reset)
   	  begin
   	     retire_reg_ptr <= 'd0;
   	     retire_reg_data <= 'd0;
   	     retire_reg_valid <= 1'b0;
   	     retire_reg_two_ptr <= 'd0;
   	     retire_reg_two_data <= 'd0;
   	     retire_reg_two_valid <= 1'b0;
   	     retire_valid <= 1'b0;
	     retire_two_valid <= 1'b0;
	     alloc_valid <= 1'b0;
	     rob_empty <= 1'b0;
	     alloc_two_valid <= 1'b0;
	     iq_one_valid <= 1'b0;
	     iq_none_valid <= 1'b0;
   	     retire_pc <= 'd0;
	     retire_two_pc <= 'd0;
	     retired_call <= 1'b0;
	     retired_ret <= 1'b0;
	     retired_rob_ptr_valid <= 1'b0;
	     retired_call_ret_addr <= 64'd0;
	     retired_rob_ptr_two_valid <= 1'b0;
	     retired_rob_ptr <= 'd0;
	     retired_rob_ptr_two <= 'd0;
   	  end
   	else
   	  begin
   	     retire_reg_ptr <= w_ext_ldst;
   	     retire_reg_data <= t_rob_head.data;
   	     retire_reg_valid <= (t_mrob_head.valid_dst | t_mrob_head.valid_fp_dst) & t_retire & !t_mrob_head.is_crack_lo;
   	     retire_reg_two_ptr <= w_ext_next_ldst;
   	     retire_reg_two_data <= t_rob_next_head.data;
   	     retire_reg_two_valid <= (t_mrob_next_head.valid_dst | t_mrob_next_head.valid_fp_dst) & t_retire_two & !t_mrob_next_head.is_crack_lo;
	     retired_call_ret_addr <= r_rsb[w_rsb_ptr];
				     
   	     retire_valid <= t_retire & !t_mrob_head.is_crack_lo;
	     retire_two_valid <= t_retire_two & !t_mrob_next_head.is_crack_lo;
	     rob_empty <= t_rob_empty;
	     alloc_valid <= t_alloc;
	     alloc_two_valid <= t_alloc_two;
	     iq_one_valid <= !t_dq_empty && t_dq_next_empty;
	     iq_none_valid <= t_dq_empty;
   	     retire_pc <= t_mrob_head.pc;
	     retire_two_pc <= t_mrob_next_head.pc;
	     retired_ret <= (t_mrob_head.is_ret & t_retire) | (t_retire_two & t_mrob_next_head.is_ret);
	     retired_call <= (t_mrob_head.is_call & t_retire) | (t_retire_two & t_mrob_next_head.is_call);
	     
	     retired_rob_ptr_valid <= t_retire;
	     
	     retired_rob_ptr_two_valid <= t_retire_two;
	     retired_rob_ptr <= r_rob_head_ptr[`LG_ROB_ENTRIES-1:0];
	     retired_rob_ptr_two <= r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0];
   	  end
     end // always_ff@ (posedge clk)

   // always_ff@(negedge clk)
   //   begin
   // 	if( t_retire_two & t_mrob_next_head.is_ret)
   // 	  begin
   // 	     $display("retire ret on 2nd slot at cycle %d", r_cycle);
   // 	  end
   // 	if (t_retire_two & t_mrob_next_head.is_call)
   // 	  begin
   // 	     $display("retire call on 2nd slot at cycle %d", r_cycle);	     
   // 	  end
   //   end

   
`ifdef ENABLE_CYCLE_ACCOUNTING
   always_ff@(negedge clk)
     begin
	if(t_alloc)
	  begin
	     pt_alloc(t_uop.pc, t_uop.fetch_cycle, r_cycle, 
		      {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_alloc_uop.rob_ptr});
	  end
	
	if(t_alloc_two)
	  begin
	     pt_alloc(t_uop2.pc, t_uop2.fetch_cycle, r_cycle, 
		      {{ (32-`LG_ROB_ENTRIES){1'b0}}, t_alloc_uop2.rob_ptr});
	  end
	
	record_alloc(t_rob_full ? 32'd1 : 32'd0,
		     t_alloc ? 32'd1 : 32'd0,
		     t_alloc_two ? 32'd1 : 32'd0,
		     t_dq_empty ? 32'd1 : 32'd0,
		     
		     t_uq_full ? 32'd1 : 32'd0,
		     t_uq_next_full ? 32'd1 : 32'd0,
		     
		     t_dq_empty ? 32'd0 : 32'd1,
		     !t_dq_next_empty && !t_dq_empty ? 32'd1 : 32'd0,
		     t_possible_to_alloc ? 32'd1 : 32'd0);
			    
   	if(t_retire)
   	  begin
	     pt_retire(r_cycle, 
		       {{ (32-`LG_ROB_ENTRIES){1'b0}}, r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]}, 
		       paging_active ? 32'd1 : 32'd0,
		       page_table_root);
	     
	     record_retirement(
			       { {(64-`M_WIDTH){1'b0}},t_mrob_head.pc},
   			       t_rob_head.fetch_cycle,
   			       t_rob_head.alloc_cycle,
   			       t_rob_head.complete_cycle,
   			       r_cycle,
			       (t_mrob_head.valid_dst | t_mrob_head.valid_fp_dst) ? 32'd1 : 32'd0,
			       {25'd0, w_ext_ldst},
			       {{(64-`M_WIDTH){1'b0}},t_rob_head.data},
			       t_rob_head.faulted ? 32'd1 : 32'd0,
			       t_rob_head.faulted ? 32'd1 : 32'd0,
			       paging_active ? 32'd1 : 32'd0,
			       page_table_root
			       );
   	  end
   	if(t_retire_two)
   	  begin
	     pt_retire(r_cycle, 
		       {{ (32-`LG_ROB_ENTRIES){1'b0}}, r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]},
		       paging_active ? 32'd1 : 32'd0,
		       page_table_root);
	     
	     record_retirement(
			       { {(64-`M_WIDTH){1'b0}},t_mrob_next_head.pc},
   			       t_rob_next_head.fetch_cycle,
   			       t_rob_next_head.alloc_cycle,
   			       t_rob_next_head.complete_cycle,
   			       r_cycle,
			       (t_mrob_next_head.valid_dst | t_mrob_next_head.valid_fp_dst) ? 32'd1 : 32'd0,
			       {25'd0, w_ext_next_ldst},
			       {{(64-`M_WIDTH){1'b0}},t_rob_next_head.data},		   
			       t_rob_next_head.faulted ? 32'd1 : 32'd0,			       
			       32'd0,
			       paging_active ? 32'd1 : 32'd0,
			       page_table_root);	     
   	  end // if (t_retire_two)
	if(r_state == RAT && n_state == ACTIVE)
	  begin
	     record_restart(r_restart_cycles,r_cycle);
	  end
	if(r_state == DRAIN && n_state == RAT)
	  begin
	     record_ds_restart(r_restart_cycles);
	  end
	    
     end // always_ff@ (negedge clk)
`endif
   
   
   
//`define DUMP_ROB
`ifdef DUMP_ROB
   logic [63:0] r_watchdog;
   always_ff@(posedge clk)
     begin
	r_watchdog <= reset | t_retire ? 'd0 : (r_watchdog + 'd1);
     end
   
   always_ff@(negedge clk)
     begin
	if(r_watchdog > 64'd1000000)
	  begin 
	     $display("cycle %d : state = %d, alu complete %b, mem complete %b,head_ptr %d, complete %b,  can_retire_rob_head %b, head pc %x, empty %b, full %b", 
		      r_cycle,
		      r_state,
		      t_complete_valid_1,
		      core_mem_rsp_valid,
		      r_rob_head_ptr,
		      t_rob_head_complete && !t_rob_empty, 
		      t_can_retire_rob_head,
		      t_mrob_head.pc,
		      t_rob_empty, 
		      t_rob_full);
	     
	     for(logic [`LG_ROB_ENTRIES:0] i = r_rob_head_ptr; i != (r_rob_tail_ptr); i=i+1)
	       begin
		  $display("\trob entry %d, pc %x, insn %x addr %x complete %b, sd complete %b, faulted %b, cause %d, fetched at %d, done at %d",
			   i[`LG_ROB_ENTRIES-1:0], 
			   (((i & 'd1) == 'd0) ? r_rob_even[i[`LG_ROB_ENTRIES-1:0]/2].pc : r_rob_odd[i[`LG_ROB_ENTRIES-1:0]/2].pc),
			   r_rob[i[`LG_ROB_ENTRIES-1:0]].raw_insn,
			   r_rob_addr[i[`LG_ROB_ENTRIES-1:0]],
			   r_rob_complete[i[`LG_ROB_ENTRIES-1:0]],
			   r_rob_sd_complete[i[`LG_ROB_ENTRIES-1:0]],
			   r_rob[i[`LG_ROB_ENTRIES-1:0]].faulted,
			   r_rob[i[`LG_ROB_ENTRIES-1:0]].cause,
			   r_rob[i[`LG_ROB_ENTRIES-1:0]].fetch_cycle,
			   r_rob[i[`LG_ROB_ENTRIES-1:0]].complete_cycle
			   );
	       end // for (logic [`LG_ROB_ENTRIES:0] i = r_rob_head_ptr; i != (r_rob_tail_ptr); i=i+1)
	     $stop();
	  end // if (r_watchdog > 64'd1000000)
     end // always_ff@ (negedge clk)
`endif

   logic t_restart_complete;
   assign restart_complete = t_restart_complete;
   
   // always_ff@(negedge clk)
   //   begin
   // 	if(restart_valid & (n_got_restart_ack==1'b0))
   // 	  begin
   // 	     $display("send fe restart at cycle %d", r_cycle);
   // 	  end
   // 	if(n_got_restart_ack & (r_got_restart_ack == 1'b0))
   // 	  begin
   // 	     $display("restarted at cycle %d", r_cycle);
   // 	  end
   //   end
   always_comb
     begin
	n_mode64 = r_mode64;
	t_restart_complete = 1'b0;
	n_cause = r_cause;
	n_epc = r_epc;
	n_tval = r_tval;

	n_machine_clr = r_machine_clr;
	t_alloc = 1'b0;
	t_alloc_two = 1'b0;
	t_possible_to_alloc = 1'b0;
	
	t_retire = 1'b0;
	t_retire_two = 1'b0;
	t_rat_copy = 1'b0;
	t_clr_rob = 1'b0;
	t_clr_dq = 1'b0;
	n_state = r_state;
	n_irq = r_irq;
	
	n_restart_cycles = r_restart_cycles + 'd1;
	n_restart_pc = r_restart_pc;
	n_restart_src_pc = r_restart_src_pc;
	n_restart_src_is_indirect = r_restart_src_is_indirect;
	n_restart_valid = 1'b0;
	n_take_br = r_take_br;	
	t_bump_rob_head = 1'b0;
	n_pending_fault = r_pending_fault;
	n_oldest_first_pending = r_oldest_first_pending;
	n_pending_badva = r_pending_badva;
	n_pending_ii = r_pending_ii;
	
	t_enough_iprfs = !((t_uop.dst_valid) && t_gpr_ffs_full);

	
	t_enough_next_iprfs = !((t_uop2.dst_valid) && t_gpr_ffs2_full);

	t_enough_fprfs = !(t_uop.fp_dst_valid & (t_uop.is_mem ? w_fp_b1_full : w_fp_b0_full));
	t_enough_next_fprfs = !(t_uop2.fp_dst_valid &
				((t_uop2.is_mem ? w_fp_b1_full : w_fp_b0_full) | t_uop.fp_dst_valid));

	
	t_fold_uop = (t_uop.op == NOP | t_uop.op == MB | t_uop.op == II | t_uop.op == FETCH_PF | t_uop.op == IRQ | t_uop.op == J | t_uop.op == FETCH_NOT_EXEC | t_uop.op == FEN);
	t_fold_uop2 = (t_uop2.op == NOP | t_uop2.op == MB | t_uop2.op == II | t_uop2.op == FETCH_PF | t_uop2.op == IRQ | t_uop2.op == J | t_uop2.op == FETCH_NOT_EXEC | t_uop2.op == FEN);

	n_ds_done = r_ds_done;
	n_flush_req_l1d = 1'b0;
	n_flush_req_l1i = 1'b0;
	n_wb_no_inv = 1'b0;
	n_flush_cl_req = 1'b0;
	n_flush_cl_addr = r_flush_cl_addr;
	n_got_break = r_got_break;
	n_pending_break = r_pending_break;
	n_got_ud = r_got_ud;
	n_got_bad_addr = r_got_bad_addr;
	n_got_restart_ack = r_got_restart_ack;
	n_got_monitor = r_got_monitor;
	n_ready_for_resume = 1'b0;
	n_update_csr_exc = 1'b0;
	n_mmu_mark_dirty = 1'b0;
	n_clear_tlb = 1'b0;
	
	n_l1i_flush_complete = r_l1i_flush_complete || l1i_flush_complete;
	n_l1d_flush_complete = r_l1d_flush_complete || l1d_flush_complete;
	n_l2_flush_complete = r_l2_flush_complete || l2_flush_complete;
	t_took_irq = 1'b0;
	
	if(r_state == ACTIVE)
	  begin
	     n_got_restart_ack = 1'b0;
	  end
	else if(!r_got_restart_ack & restart_ack)
	  begin
	     n_got_restart_ack = 1;
	  end	
	
	t_can_retire_rob_head = t_rob_head_complete && !t_rob_empty;

	if(t_complete_valid_1 || t_complete_valid_2)
	  begin
	     n_pending_fault = r_pending_fault | 
			       (t_complete_valid_1 ? t_complete_bundle_1.faulted : 1'b0) |
			       (t_complete_valid_2 ? t_complete_bundle_2.faulted : 1'b0);
	  end
	
	t_arch_fault = (t_rob_head.faulted & t_rob_head.has_cause);
	t_take_arith = 1'b0;
	n_arch_fault = r_arch_fault;
	
	unique case (r_state)
	  ACTIVE:
	    begin
	       if(t_can_retire_rob_head)
		 begin
		    if(t_rob_head.faulted)
		      begin
			 if(t_arch_fault)
			   begin
			      n_arch_fault = 1'b1;
			      n_state = ARCH_FAULT;
			      n_cause = t_rob_head.cause;
			      n_epc = t_mrob_head.pc;
			      //$display("n_epc = %x, t_rob_head.pc = %x, t_arch_fault = %b, w_any_irq = %b, n_cause = %d, cycle %d", 
			      //n_epc, t_rob_head.pc, t_arch_fault, w_any_irq, n_cause, r_cycle);
 
			      n_tval = 'd0;
			      n_irq = t_mrob_head.is_irq;
//`ifdef VERILATOR
//			      start_log(w_any_irq ? 32'd1 : 32'd0);
//`endif
			   end
			 else
			   begin
			      n_state = DRAIN;
			      n_restart_cycles = 'd1;
			      n_restart_valid = 1'b1;
			      t_bump_rob_head = 1'b1;
			      //			      $display("mispredicted %x, direction %b, new target %x", 
			      //t_rob_head.pc, t_rob_head.take_br, t_rob_head.target_pc);
			   end // else: !if(t_rob_head.is_ii)
			 n_ds_done = 1'b1;
			 n_machine_clr = 1'b1;
			 n_restart_pc = t_rob_head.target_pc;
			 n_restart_src_pc = t_mrob_head.pc;
			 n_restart_src_is_indirect = t_mrob_head.is_indirect;
			 n_take_br = t_rob_head.take_br;
		      end // if (t_rob_head.faulted)
		    else if(t_arith_trap)
		      begin
			 /* the FP instruction retires (its result written), then
			  * PAL ARITH with EXC_ADDR at it - the exception path,
			  * as alpha_interp traps after writing Fc */
			 t_take_arith = 1'b1;
			 n_state = WRITE_CSRS;
			 n_cause = ALPHA_ARITH;
			 n_epc = t_mrob_head.pc;
			 n_tval = 'd0;
			 n_irq = 1'b0;
			 n_ds_done = 1'b1;
			 n_machine_clr = 1'b1;
		      end
		    else if(t_rob_head.mark_page_dirty)
		      begin
			 $display("retiring dirty page mark insn, pc %x, target %x, addr %x, entry %d", 
				  t_mrob_head.pc, t_rob_head.target_pc, w_rob_head_addr, r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]);
			 n_state = WAIT_FOR_MMU;
			 n_ds_done = 1'b1;
			 n_restart_pc = t_rob_head.target_pc;
			 n_mmu_mark_dirty = 1'b1;
		      end
		    else if(t_dq_empty ? 1'b0 : (t_uop.serializing_op==1'b0))
		      begin
			 t_possible_to_alloc = !t_rob_full
					       && !t_uq_full
					       && !t_dq_empty;
			 
			 t_alloc = !t_rob_full
				   & !r_pending_fault
				   & !r_oldest_first_pending
				   & !t_uq_full
				   & !t_dq_empty					
				   & t_enough_iprfs
				   & t_enough_fprfs
				   & !(w_uop_iprw & w_iprw_full);
			 
			 t_alloc_two = t_alloc
				       & !t_uop.oldest_first
				       & !t_uop2.oldest_first
				       & !w_uop2_iprw   /* one DTB fill writer per cycle */
				       & !t_uop2.serializing_op
				       & !t_dq_next_empty 
				       & !t_rob_next_full
				       & !t_uq_next_full
				       & t_enough_next_iprfs
				       & t_enough_next_fprfs;
		      end // if (!t_dq_empty)
		    t_retire = t_rob_head_complete & !t_arch_fault;
		    t_retire_two = !t_rob_next_empty &
		    		   & t_retire
				   & !t_arith_trap
				   & !t_rob_head.faulted
				   & !t_rob_head.mark_page_dirty
		    		   & !t_rob_next_head.faulted 				    
				   & !t_mrob_next_head.is_iprw   /* one DTB fill commit per cycle */
		    		   & t_rob_head_complete
		    		   & t_rob_next_head_complete
				   & (t_mrob_head.is_br   ? !t_mrob_next_head.is_br : 1'b1)
				   /* one FP destination per cycle, as at allocation */
				   & !(t_mrob_head.valid_fp_dst & t_mrob_next_head.valid_fp_dst)
				   /* the arch return stack (l1i) applies one call OR one ret
				    * per cycle (retired_call/retired_ret, one ret addr), so
				    * any call/ret pair -- incl. ret+call -- retires singly */
				   & ((t_mrob_head.is_ret | t_mrob_head.is_call) ?
				      !(t_mrob_next_head.is_ret | t_mrob_next_head.is_call) : 1'b1);

		 end // if (t_can_retire_rob_head)
	       else if(!t_dq_empty)
		 begin
		    if(t_uop.serializing_op & t_rob_empty)
		      begin
			 if(t_uop.op == MONITOR | t_uop.op == WB_CACHES)
			   begin
			      n_flush_req_l1i = 1'b1;
			      n_flush_req_l1d = 1'b1;
			      n_wb_no_inv = t_uop.op == WB_CACHES;
			      n_state = FLUSH_CACHE;
			   end // if (t_uop.op == MONITOR)
			 else if(t_uop.op == FENCEI |
				 ((t_uop.op == HW_MTPR) & (t_uop.imm[7:1] == 7'h09)))
			   begin
			      /* imb, hw_mtpr IC_FLUSH (0x13) / IC_FLUSH_ASM (0x12) :
			       * invalidate the L1I only, as the 21264 does (the L1I has
			       * no ASM bit, so both flush everything).  The L1D and L2
			       * stay put -- an L1I fill probes a dirty L1D copy out
			       * (L2_IFILL_PROBE), so the refetch sees new code; the L2
			       * skips its walk for an L1I-only flush. */
			      n_flush_req_l1i = 1'b1;
			      n_l1d_flush_complete = 1'b1;
			      n_state = FLUSH_CACHE;
			   end
			 else
			   begin
			      n_state =  ALLOC_FOR_SERIALIZE;
			   end
		      end // if (t_uop.serializing_op)
		    else if(!t_uop.serializing_op)
		      begin
			 t_possible_to_alloc = !t_rob_full
					       && !t_uq_full
					       && !t_dq_empty;
			 
			 t_alloc = !t_rob_full
				   && !r_oldest_first_pending
				   && !t_uq_full
				   && !t_dq_empty
				   && t_enough_iprfs
				   && t_enough_fprfs
				   && !(w_uop_iprw & w_iprw_full);
			 
			 
			 t_alloc_two = t_alloc
				       & !t_uop.oldest_first
				       & !t_uop2.oldest_first
				       & !w_uop2_iprw   /* one DTB fill writer per cycle */
				       & !t_uop2.serializing_op
				       & !t_dq_next_empty 
				       & !t_rob_next_full
				       & !t_uq_next_full
				       & t_enough_next_iprfs
				       & t_enough_next_fprfs;
		      end // if (!t_uop.serializing_op)
		 end // if (!t_dq_empty)
	    end // case: ACTIVE
	  DRAIN:	    
	    begin
	       /* r9999 : restart once the non-memory ops have drained and the
		* color the restart flips to is idle (w_next_color_busy); dead
		* memory ops of the current color stay in flight and are answered
		* and dropped by color */
	       if(((r_rob_inflight & ~r_rob_is_mem) == 'd0) & !w_next_color_busy & t_divide_ready)
		 begin
		    n_state = RAT;
		 end 
	    end // case: DRAIN
	  RAT:
	    begin
	       t_rat_copy = 1'b1;
	       t_clr_rob = 1'b1;
	       t_clr_dq = 1'b1;
	       n_machine_clr = 1'b0;
	       
	       if(n_got_restart_ack)
		 begin
		    n_state = ACTIVE;
		    n_ds_done = 1'b0;
		    n_pending_fault = 1'b0;
		    t_restart_complete = 1'b1;
		    n_arch_fault = 1'b0;
		 end
	    end
	  ALLOC_FOR_SERIALIZE:
	    begin
	       /* r9999 : no memq_empty wait - the r9999 l1d's memq_empty is a drain
		* signal (it includes drain_ds_complete) and would never assert here.
		* the ROB is already empty; atomics are admitted only with the l1d MQ
		* empty, and a flush waits for the l1d to drain in its own sequence */
	       /* mb also waits for the l1d to finish what it has accepted
		* (retired stores still draining) : the ROB-empty wait alone
		* orders loads, mem_quiet orders the stores (ARM 5.5.4) */
	       t_alloc = !t_rob_full 
			 & !t_uq_full 
			 & t_enough_iprfs
			 & ((t_uop.op == MB) ? mem_quiet : 1'b1)
			 & !t_dq_empty;
	       
	       if(t_alloc)
		 begin
		    n_state = WAIT_FOR_SERIALIZE_AND_RESTART;
		 end
	    end
	  WAIT_FOR_SERIALIZE_AND_RESTART:
	    begin
	       if(t_rob_head_complete)
		 begin
		    //$display("target pc %x, src pc %x at cycle %d", t_rob_head.target_pc, t_rob_head.pc, r_cycle);
		    n_restart_pc = t_rob_head.target_pc;
		    n_restart_src_pc = t_mrob_head.pc;
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_pending_fault = 1'b0;
		    n_state = WAIT_FOR_ACK;
		 end
	    end // case: WAIT_FOR_SERIALIZE_AND_RESTART
	  WAIT_FOR_ACK:
	    begin
	       t_clr_dq = 1'b1;
	       if(n_got_restart_ack)
		 begin
		    n_state = ACTIVE;			 
		 end
	    end
	  MONITOR_WAIT_FOR_ACK:
	    begin
	       t_clr_dq = 1'b1;
	       if(n_got_restart_ack)
		 begin
		    t_retire = 1'b1;
		    n_state = ACTIVE;
		 end	       
	    end
	  FLUSH_CACHE:
	    begin
	       //$display("monitor flush %b %b", n_l1d_flush_complete, n_l2_flush_complete);
	       if(n_l1i_flush_complete && n_l1d_flush_complete && n_l2_flush_complete)
		 begin
		    n_got_monitor = t_uop.op == MONITOR;
		    n_state = (t_uop.op == MONITOR) ? HANDLE_MONITOR : ALLOC_FOR_SERIALIZE;
		    n_l1i_flush_complete = 1'b0;
		    n_l1d_flush_complete = 1'b0;
		    n_l2_flush_complete = 1'b0;
		 end
	    end
	  HANDLE_MONITOR:
	    begin
	       if(monitor_ack)
		 begin
		    //$display("monitor ack");
		    n_got_monitor = 1'b0;
		    n_state = ALLOC_FOR_MONITOR;
		 end
	    end
	  ALLOC_FOR_MONITOR:
	    begin
	       t_alloc = !t_rob_full && !t_uq_full 
			 && (r_prf_free != 'd0) 
			   && !t_dq_empty;			 
	       n_state = WAIT_FOR_MONITOR;
	    end
	  WAIT_FOR_MONITOR:
	    begin
	       if(t_rob_head_complete)
		 begin
		    n_restart_pc = t_mrob_head.pc + 'd4;
		    n_restart_src_pc = t_mrob_head.pc;
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_pending_fault = 1'b0;
		    n_state = MONITOR_WAIT_FOR_ACK;
		 end
	    end // case: WAIT_FOR_MONITOR
	  FLUSH_FOR_HALT:
	    begin
	       //$display("%d : %b %b %b", r_cycle, n_l1i_flush_complete, n_l1d_flush_complete, n_l2_flush_complete);
	       if(n_l1i_flush_complete && n_l1d_flush_complete && n_l2_flush_complete)
		 begin
		    n_state = HALT;
		    n_ds_done = 1'b0;
		    n_got_break = r_pending_break;
		    n_got_ud = r_pending_ii;
		    n_got_bad_addr = r_pending_badva;
		    n_pending_break = 1'b0;
		    n_pending_badva = 1'b0;
		    n_pending_ii = 1'b0;
		    n_ready_for_resume = 1'b1;		    		    
		    n_l1i_flush_complete = 1'b0;
		    n_l1d_flush_complete = 1'b0;
		    n_l2_flush_complete = 1'b0;
		 end	       
	    end
	  HALT:
	    begin
	       //$display("HALTED");
	       if(resume)
		 begin
		    n_restart_pc = resume_pc;
		    n_restart_src_pc = t_mrob_head.pc;
		    n_restart_src_is_indirect = 1'b0;
		    n_restart_valid = 1'b1;
		    n_state = HALT_WAIT_FOR_RESTART;
		    n_got_break = 1'b0;
		    n_got_ud = 1'b0;
		    t_clr_dq = 1'b1;			    
		 end
	       else
		 begin
		    n_ready_for_resume = 1'b1;		    
		 end
	    end // case: HALT
	  HALT_WAIT_FOR_RESTART:
	    begin
	       n_pending_fault = 1'b0;
	       if(n_got_restart_ack)
		 begin
		    n_state = ACTIVE;
		 end
	    end
	  ARCH_FAULT:
	    begin
	       case(t_rob_head.cause)
		 BREAKPOINT:
		   begin
		      n_pending_break = 1'b1;
		   end
		 ILLEGAL_INSTRUCTION:
		   begin
		      n_pending_ii = 1'b1;
		      //$display("took fault for %x with cause %d at cycle %d, priv %d", 
		      //t_rob_head.pc, t_rob_head.cause, r_cycle, priv);
		   end
		 FETCH_PAGE_FAULT:
		   begin
		      n_tval = t_mrob_head.pc;
		   end
		 LOAD_PAGE_FAULT:
		   begin
		      n_tval = w_rob_head_addr;
		   end
		 ALPHA_UNALIGN, ALPHA_DTBM, ALPHA_DFAULT:
		   begin
		      n_tval = w_rob_head_addr;   /* the fault VA -> VA / VA_FORM */
		   end
		 STORE_PAGE_FAULT:
		   begin
		      n_tval = w_rob_head_addr;		      
		   end
		 MISALIGNED_STORE:
		   begin
		      n_tval = w_rob_head_addr;		      
		   end
		 MISALIGNED_LOAD:
		   begin
		      n_tval = w_rob_head_addr;		      
		   end		   
		 default:
		   begin
		     // $display("t_rob_head.cause = %d, ", t_rob_head.cause);
		   end
	       endcase // case (t_rob_head.cause)


	       
	       t_bump_rob_head = 1'b1;
	       if(w_pal_en && ((t_rob_head.cause == ILLEGAL_INSTRUCTION) ||
			       (t_rob_head.cause == FETCH_PAGE_FAULT) ||
			       (t_rob_head.cause == FAULT_FETCH) ||
			       (t_rob_head.cause == ALPHA_UNALIGN) ||
			       (t_rob_head.cause == ALPHA_DTBM) ||
			       (t_rob_head.cause == ALPHA_DFAULT) ||
			       (t_rob_head.cause == ALPHA_FEN) ||
			       (t_rob_head.cause == ALPHA_INTERRUPT)))
		 begin
		    /* a PAL image is loaded : the architected OPCDEC /
		     * ITB_MISS / IACV faults (exec forms PAL_BASE + vector
		     * and writes EXC_ADDR) */
		    n_state = WRITE_CSRS;
		 end
	       else if(syscall_emu)
		 begin
		    n_flush_req_l1i = 1'b1;
		    n_flush_req_l1d = 1'b1;
		    n_state = FLUSH_FOR_HALT;
		    n_pending_badva = t_rob_head.cause == MISALIGNED_FETCH;
		    n_pending_ii =  t_rob_head.cause == ILLEGAL_INSTRUCTION;
		 end
	       else
		 begin
		    n_state = WRITE_CSRS;
		 end
	    end
	  WRITE_CSRS:
	    begin
	       n_update_csr_exc = 1'b1;
	       //$display("exception handler pc %x. page root %x",
	       //w_exc_pc, page_table_root);
	       if(w_exc_pc == r_epc)
		 begin
		    $display("stuck in exception loop, w_exc_pc = %x, page_table_root = %x, cause %d",
			     w_exc_pc, page_table_root, r_cause);
		 end
	       n_state = WAIT_FOR_CSR_WRITE;
	    end // case: WRITE_CSRS
	  WAIT_FOR_CSR_WRITE:
	    begin
	       if(w_priv_update)
		 begin
		    n_restart_pc = w_exc_pc;
		    n_restart_valid = 1'b1;
		    t_took_irq = r_irq;
		    n_irq = 1'b0;
		    n_state = DRAIN;
		    //$display("restarting cycle %d, paging %b, priv %d, new pc %x", 
		    //r_cycle, paging_active, w_priv, w_exc_pc);
		 end
	    end // case: WAIT_FOR_CSR_WRITE
	  WAIT_FOR_MMU:
	    begin
	       if(core_mark_dirty_rsp_valid)
		 begin
		    n_clear_tlb = 1'b1;
		    n_restart_valid = 1'b1;
		    n_state = DRAIN;
		 end
	    end
	  default:
	    begin
	    end
	endcase // unique case (r_state)

	if(t_clr_rob)
	  begin
	     n_oldest_first_pending = 1'b0;
	  end
	else if((t_retire && t_mrob_head.oldest_first) ||
		(t_retire_two && t_mrob_next_head.oldest_first))
	  begin
	     n_oldest_first_pending = 1'b0;
	  end
	else if(t_alloc && t_uop.oldest_first)
	  begin
	     n_oldest_first_pending = 1'b1;
	  end
     end // always_comb

   always_comb
     begin
	n_iprw_retire_seq = r_iprw_retire_seq + ((t_retire & t_mrob_head.is_iprw) ? 3'd1 : 3'd0);
	n_iprw_alloc_seq = t_clr_rob ? n_iprw_retire_seq :
			   (r_iprw_alloc_seq + ((t_alloc & w_uop_iprw) ? 3'd1 : 3'd0));
     end // always_comb

      
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_rob_head_ptr <= 'd0;
	     r_rob_tail_ptr <= 'd0;
	     r_rob_next_head_ptr <= 'd1;
	     r_rob_next_tail_ptr <= 'd1;
	     r_rsb_head_ptr <= 'd0;
	     r_rsb_tail_ptr <= 'd0;
	     r_rsb_next_head_ptr <= 'd1;
	     r_rsb_next_tail_ptr <= 'd1;
	  end
	else
	  begin
	     r_rob_head_ptr <= n_rob_head_ptr;
	     r_rob_tail_ptr <= n_rob_tail_ptr;
	     r_rob_next_head_ptr <= n_rob_next_head_ptr;
	     r_rob_next_tail_ptr <= n_rob_next_tail_ptr;
	     r_rsb_head_ptr <= n_rsb_head_ptr;
	     r_rsb_tail_ptr <= n_rsb_tail_ptr;
	     r_rsb_next_head_ptr <= n_rsb_next_head_ptr;
	     r_rsb_next_tail_ptr <= n_rsb_next_tail_ptr;
	  end
     end // always_ff@ (posedge clk)


   wire [`LG_PRF_ENTRIES-1:0] w_rn_srcA_1 = r_alloc_rat[t_uop.srcA[5:0]];
   wire [`LG_PRF_ENTRIES-1:0] w_rn_srcB_1 = r_alloc_rat[t_uop.srcB[5:0]];
   wire [`LG_PRF_ENTRIES-1:0] w_rn_srcA_2_ = r_alloc_rat[t_uop2.srcA[5:0]];
   wire [`LG_PRF_ENTRIES-1:0] w_rn_srcB_2_ = r_alloc_rat[t_uop2.srcB[5:0]];
   wire 		      w_srcA_match = t_uop.dst_valid & (t_uop2.srcA[5:0] == t_uop.dst[5:0]);
   wire 		      w_srcB_match = t_uop.dst_valid & (t_uop2.srcB[5:0] == t_uop.dst[5:0]);
   wire [`LG_PRF_ENTRIES-1:0] w_rn_srcA_2 = w_srcA_match ? n_prf_entry : w_rn_srcA_2_;
   wire [`LG_PRF_ENTRIES-1:0] w_rn_srcB_2 = w_srcB_match ? n_prf_entry : w_rn_srcB_2_;

   wire [`LG_PRF_ENTRIES-1:0] w_fp_rn_srcA_1 = r_fp_alloc_rat[t_uop.srcA[4:0]];
   wire [`LG_PRF_ENTRIES-1:0] w_fp_rn_srcB_1 = r_fp_alloc_rat[t_uop.srcB[4:0]];
   wire 		      w_fp_srcA_match = t_uop.fp_dst_valid & (t_uop2.srcA[4:0] == t_uop.dst[4:0]);
   wire 		      w_fp_srcB_match = t_uop.fp_dst_valid & (t_uop2.srcB[4:0] == t_uop.dst[4:0]);
   wire [`LG_PRF_ENTRIES-1:0] w_fp_rn_srcA_2 = w_fp_srcA_match ? n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcA[4:0]];
   wire [`LG_PRF_ENTRIES-1:0] w_fp_rn_srcB_2 = w_fp_srcB_match ? n_fp_prf_entry : r_fp_alloc_rat[t_uop2.srcB[4:0]];
   
   

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(logic [`LG_PRF_ENTRIES-1:0] i_rat = 'd0; i_rat < N_ARCH_REGS; i_rat = i_rat + 'd1)
	       begin
		  /* the register file hardwires reads of phys 0 to
		   * zero.  alpha's zero register is r31, so map it to
		   * phys 0 (never renamed, never freed) and
		   * r0 -> phys 31 (renames normally).
		   * without this swap phys 0 eventually gets freed,
		   * reallocated, and reads back 0 - found by csmith. */
		  r_alloc_rat[i_rat[5:0]] <= (i_rat == 'd31) ? 'd0 :
					     (i_rat == 'd0) ? 'd31 : i_rat;
	       end
	  end
	else if(t_rat_copy)
	  begin
	     r_alloc_rat <= r_retire_rat;
	  end
	else
	  begin
	     if(t_alloc && t_uop.dst_valid)
	       begin
		  r_alloc_rat[t_uop.dst[5:0]] <= n_prf_entry;
		  //$display("dest reg %x for pc %x", t_uop.pc, n_prf_entry);
	       end
	     if(t_alloc_two &&t_uop2.dst_valid)
	       begin
		  r_alloc_rat[t_uop2.dst[5:0]] <= n_prf_entry2;
		  //$display("dest reg %x for pc %x", t_uop2.pc, n_prf_entry2);
	       end	     
	  end
     end // always_ff@ (posedge clk)
   
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(logic [`LG_PRF_ENTRIES-1:0] i_rat = 'd0; i_rat < N_ARCH_REGS; i_rat = i_rat + 'd1)
	       begin
		  r_retire_rat[i_rat[5:0]] <= (i_rat == 'd31) ? 'd0 :
					      (i_rat == 'd0) ? 'd31 : i_rat;
	       end
	  end
	else 
	  begin
	     if(t_free_reg)
	       begin
		  r_retire_rat[t_mrob_head.ldst] <= t_mrob_head.pdst;
	       end
	     if(t_free_reg_two)
	       begin
		  r_retire_rat[t_mrob_next_head.ldst] <= t_mrob_next_head.pdst;		  
	       end
	  end // always_ff@ (posedge clk)
     end // always_ff@ (posedge clk)

   /* FP map : the same reset trick, f31 -> phys 0 (reads as zero, never renamed
    * or freed) and f0 -> phys 31 */
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(logic [`LG_PRF_ENTRIES-1:0] i_rat = 'd0; i_rat < 'd32; i_rat = i_rat + 'd1)
	       begin
		  r_fp_alloc_rat[i_rat[4:0]] <= (i_rat == 'd31) ? 'd0 :
						(i_rat == 'd0) ? 'd31 : i_rat;
	       end
	  end
	else if(t_rat_copy)
	  begin
	     r_fp_alloc_rat <= r_fp_retire_rat;
	  end
	else if(t_alloc & t_uop.fp_dst_valid)
	  begin
	     r_fp_alloc_rat[t_uop.dst[4:0]] <= n_fp_prf_entry;
	  end
	else if(t_alloc_two & t_uop2.fp_dst_valid)
	  begin
	     r_fp_alloc_rat[t_uop2.dst[4:0]] <= n_fp_prf_entry;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(logic [`LG_PRF_ENTRIES-1:0] i_rat = 'd0; i_rat < 'd32; i_rat = i_rat + 'd1)
	       begin
		  r_fp_retire_rat[i_rat[4:0]] <= (i_rat == 'd31) ? 'd0 :
						 (i_rat == 'd0) ? 'd31 : i_rat;
	       end
	  end
	else
	  begin
	     if(t_free_fp_reg)
	       begin
		  r_fp_retire_rat[t_fp_retire_ldst] <= t_fp_retire_pdst;
	       end
	  end
     end // always_ff@ (posedge clk)
      
   always_comb
     begin
	t_alloc_uop = t_uop;
	t_alloc_uop2 = t_uop2;
	t_alloc_uop.rsb_ptr  = r_rsb_tail_ptr[`LG_RET_STACK_ENTRIES-1:0];
	t_alloc_uop2.rsb_ptr = ((t_uop.op == JAL) | (t_uop.op == JALR)) ? r_rsb_next_tail_ptr[`LG_RET_STACK_ENTRIES-1:0] :  r_rsb_tail_ptr[`LG_RET_STACK_ENTRIES-1:0];
	
	t_alloc_uop.srcA = t_uop.fp_srcA_valid ? w_fp_rn_srcA_1 : w_rn_srcA_1;
	t_alloc_uop.srcB = t_uop.fp_srcB_valid ? w_fp_rn_srcB_1 : w_rn_srcB_1;
	t_alloc_uop2.srcA = t_uop2.fp_srcA_valid ? w_fp_rn_srcA_2 : w_rn_srcA_2;
	t_alloc_uop2.srcB = t_uop2.fp_srcB_valid ? w_fp_rn_srcB_2 : w_rn_srcB_2;
	t_alloc_uop.iprw_seq = r_iprw_alloc_seq;
	t_alloc_uop2.iprw_seq = r_iprw_alloc_seq + (w_uop_iprw ? 3'd1 : 3'd0);
`ifdef ENABLE_CYCLE_ACCOUNTING	
	t_alloc_uop.uuid = r_uuid;
	t_alloc_uop2.uuid = r_uuid + 'd1;
`endif
	if(t_alloc)
	  begin
	     if(t_uop.dst_valid)
	       begin
		  t_alloc_uop.dst = n_prf_entry;
	       end
	     else if(t_uop.fp_dst_valid)
	       begin
		  t_alloc_uop.dst = n_fp_prf_entry;
	       end
	     
	     t_alloc_uop.rob_ptr = r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end // if (t_alloc)
	
	if(t_alloc_two)
	  begin
	     if(t_uop2.dst_valid)
	       begin
		  t_alloc_uop2.dst = n_prf_entry2;
	       end
	     else if(t_uop2.fp_dst_valid)
	       begin
		  t_alloc_uop2.dst = n_fp_prf_entry;
	       end
	     t_alloc_uop2.rob_ptr = r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0];
	  end
     end // always_comb


   logic t_next_head_br;
   always_comb
     begin
	t_free_reg = 1'b0;
	t_free_reg_ptr = 'd0;
	t_free_reg_two = 1'b0;
	t_free_reg_two_ptr = 'd0;
	
	n_retire_prf_free = r_retire_prf_free;
	n_retire_fp_prf_free = r_retire_fp_prf_free;
	t_free_fp_reg = 1'b0;
	t_fp_retire_pdst = t_mrob_head.valid_fp_dst ? t_mrob_head.pdst : t_mrob_next_head.pdst;
	t_fp_retire_old_pdst = t_mrob_head.valid_fp_dst ? t_mrob_head.old_pdst : t_mrob_next_head.old_pdst;
	t_fp_retire_ldst = t_mrob_head.valid_fp_dst ? t_mrob_head.ldst[4:0] : t_mrob_next_head.ldst[4:0];
	
	n_branch_pc = r_branch_pc;
	n_target_pc = r_target_pc;
	n_took_branch = 1'b0;
	n_branch_valid = 1'b0;
	n_branch_pc_is_indirect = 1'b0;
	n_branch_fault = 1'b0;
	n_bpu_idx = 'd0;
	
	t_next_head_br = t_mrob_next_head.is_br & t_retire_two;

	if(t_retire & t_mrob_head.valid_dst)
	  begin
	     t_free_reg = 1'b1;
	     t_free_reg_ptr = t_mrob_head.old_pdst;
	     n_retire_prf_free[{1'b0, t_mrob_head.pdst[`LG_PRF_ENTRIES-2:0]}] = 1'b0;
	     n_retire_prf_free[{1'b0, t_mrob_head.old_pdst[`LG_PRF_ENTRIES-2:0]}] = 1'b1;
	  end

	if(t_retire & t_retire_two & t_mrob_next_head.valid_dst)
	  begin
	     t_free_reg_two = 1'b1;
	     t_free_reg_two_ptr = t_mrob_next_head.old_pdst;
	     n_retire_prf_free[{1'b0, t_mrob_next_head.pdst[`LG_PRF_ENTRIES-2:0]}] = 1'b0;
	     n_retire_prf_free[{1'b0, t_mrob_next_head.old_pdst[`LG_PRF_ENTRIES-2:0]}] = 1'b1;
	  end

	if(t_retire & (t_mrob_head.valid_fp_dst | (t_retire_two & t_mrob_next_head.valid_fp_dst)))
	  begin
	     t_free_fp_reg = 1'b1;
	     n_retire_fp_prf_free[t_fp_retire_pdst] = 1'b0;
	     n_retire_fp_prf_free[t_fp_retire_old_pdst] = 1'b1;
	  end
	
	if(t_retire)
	  begin
	     n_branch_pc = t_next_head_br ? t_mrob_next_head.pc : t_mrob_head.pc;
	     n_target_pc = t_next_head_br ? t_rob_next_head.target_pc : t_rob_head.target_pc;
	     n_took_branch = t_next_head_br ? t_rob_next_head.take_br : t_rob_head.take_br;
	     n_branch_valid = t_next_head_br ? t_mrob_next_head.is_br :  t_mrob_head.is_br;
	     n_branch_fault = t_rob_head.faulted & (t_rob_head.has_cause==1'b0);
	     n_bpu_idx = t_next_head_br ? t_mrob_next_head.bpu_idx : t_mrob_head.bpu_idx;
	     
	     n_branch_pc_is_indirect = t_next_head_br ? 
				       t_mrob_next_head.is_indirect : 
				       t_mrob_head.is_indirect ;
	  end // if (t_retire)
	
     end // always_comb

`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] r_uuid;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_uuid <= 'd0;
	  end
	else if(t_alloc_two & t_alloc)
	  begin
	     r_uuid <= r_uuid + 'd2;
	  end
	else if(t_alloc)
	  begin
	     r_uuid <= r_uuid + 'd1;
	  end
     end
`endif

   // always_ff@(negedge clk)
   //   begin
   // 	if(t_alloc & !t_alloc_two & !t_dq_next_empty & (r_state == ACTIVE))
   // 	  begin
   // 	     $display("cant alloc %x because rob full %b uq full %b out of prf %b serializing %b at cycle %d",
   // 		      t_uop2.pc, t_rob_next_full, t_uq_next_full, !t_enough_next_iprfs,
   // 		      t_uop2.serializing_op, r_cycle
   // 		      );
   // 	     if(!(t_rob_next_full|t_uq_next_full| (!t_enough_next_iprfs) | t_uop2.serializing_op))
   // 	       $stop();
   // 	  end
   //   end
   
   
   always_comb
     begin
	t_rob_tail.faulted  = 1'b0;
	t_rob_tail.mark_page_dirty = 1'b0;
	/* where a fault restarts.  the int pipes write it again as they complete;
	 * an FP branch restarts only when mispredicted, so it holds the way it
	 * was not predicted */
	t_rob_tail.target_pc = (t_uop.is_fp_uq & t_uop.is_br & !t_uop.br_pred) ? t_uop.rvimm : (t_uop.pc + 'd4);
		
	t_rob_tail.has_cause = 1'b0;
	t_rob_tail.cause = MISALIGNED_FETCH;
	t_rob_tail.take_br = 1'b0;
	t_rob_tail.data= 'd0;
	
	t_rob_next_tail.faulted  = 1'b0;
	t_rob_next_tail.mark_page_dirty = 1'b0;

	t_rob_next_tail.target_pc = (t_uop2.is_fp_uq & t_uop2.is_br & !t_uop2.br_pred) ? t_uop2.rvimm : (t_uop2.pc + 'd4);

	
	t_rob_next_tail.cause = MISALIGNED_FETCH;
	t_rob_next_tail.has_cause = 1'b0;
	t_rob_next_tail.take_br = 1'b0;
	t_rob_next_tail.data = 'd0;

	if(t_alloc)
	  begin	     
`ifdef ENABLE_CYCLE_ACCOUNTING
	     t_rob_tail.fetch_cycle = t_alloc_uop.fetch_cycle;
	     t_rob_tail.alloc_cycle = r_cycle;
	     t_rob_tail.raw_insn = t_alloc_uop.raw_insn;
	     t_rob_tail.complete_cycle = 'd0;
	     t_rob_tail.uuid = r_uuid;
`endif	     
	     
	     if(t_fold_uop)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_tail.complete_cycle = r_cycle;
`endif
		  if(t_uop.op == II)
                   begin
                      t_rob_tail.faulted = 1'b1;
                      t_rob_tail.has_cause = 1'b1;
                      t_rob_tail.cause = ILLEGAL_INSTRUCTION;
                   end
		  else if(t_uop.op == FETCH_PF)
		    begin
                      t_rob_tail.faulted = 1'b1;
                      t_rob_tail.has_cause = 1'b1;
                      t_rob_tail.cause = FETCH_PAGE_FAULT;
		    end
		  else if(t_uop.op == FETCH_NOT_EXEC)
		    begin
                      t_rob_tail.faulted = 1'b1;
                      t_rob_tail.has_cause = 1'b1;
                      t_rob_tail.cause = FAULT_FETCH;
		    end
		  else if(t_uop.op == FEN)
		    begin
		      t_rob_tail.faulted = 1'b1;
		      t_rob_tail.has_cause = 1'b1;
		      t_rob_tail.cause = ALPHA_FEN;
		    end
		  else if(t_uop.op == IRQ)
		    begin
		      t_rob_tail.faulted = 1'b1;
		      t_rob_tail.has_cause = 1'b1;
		      t_rob_tail.cause = w_pal_en ? ALPHA_INTERRUPT : w_irq_id[4:0];
		    end
		  else if(t_uop.op == J)
		    begin
		       t_rob_tail.take_br = 1'b1;
		    end
	       end
	     
	  end // if (t_alloc)


	if(t_alloc_two)
	  begin

	     
`ifdef ENABLE_CYCLE_ACCOUNTING
	     t_rob_next_tail.fetch_cycle = t_alloc_uop2.fetch_cycle;
	     t_rob_next_tail.alloc_cycle = r_cycle;
	     t_rob_next_tail.raw_insn = t_alloc_uop2.raw_insn;
	     t_rob_next_tail.complete_cycle = 'd0;
	     t_rob_next_tail.uuid = r_uuid + 'd1;
`endif


	     if(t_fold_uop2)
	       begin
`ifdef ENABLE_CYCLE_ACCOUNTING
		  t_rob_next_tail.complete_cycle = r_cycle;
`endif
		  if(t_uop2.op == II)
                   begin
                      t_rob_next_tail.faulted = 1'b1;
                      t_rob_next_tail.has_cause = 1'b1;
                      t_rob_next_tail.cause = ILLEGAL_INSTRUCTION;
                   end
		  else if(t_uop2.op == FETCH_PF)
		    begin
                      t_rob_next_tail.faulted = 1'b1;
                      t_rob_next_tail.has_cause = 1'b1;
                      t_rob_next_tail.cause = FETCH_PAGE_FAULT;
		    end
		  else if(t_uop2.op == FETCH_NOT_EXEC)
		    begin
                       t_rob_next_tail.faulted = 1'b1;
                       t_rob_next_tail.has_cause = 1'b1;
                       t_rob_next_tail.cause = FAULT_FETCH;
		    end
		  else if(t_uop2.op == FEN)
		    begin
		      t_rob_next_tail.faulted = 1'b1;
		      t_rob_next_tail.has_cause = 1'b1;
		      t_rob_next_tail.cause = ALPHA_FEN;
		    end
		  else if(t_uop2.op == IRQ)
		    begin
		      t_rob_next_tail.faulted = 1'b1;
		      t_rob_next_tail.has_cause = 1'b1;
		      t_rob_next_tail.cause = w_pal_en ? ALPHA_INTERRUPT : w_irq_id[4:0];
		    end
		  else if(t_uop2.op == J)
		    begin
		       t_rob_next_tail.take_br = 1'b1;
		    end
	       end // if (t_fold_uop2)
	  end // if (t_alloc_two)
	
	

	

     end // always_comb
   


   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     r_rob_is_mem <= 'd0;
	  end
	else
	  begin
	     if(t_alloc)
	       begin
		  r_rob_is_mem[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop.is_mem;
		  r_rob_mminfo[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop.imm;
		  r_rob_is_fp[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop.is_fp & (t_uop.op != FEN);
		  r_rob_fpq[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop.fpq;
	       end
	     if(t_alloc_two)
	       begin
		  r_rob_is_mem[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop2.is_mem;
		  r_rob_mminfo[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop2.imm;
		  r_rob_is_fp[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop2.is_fp & (t_uop2.op != FEN);
		  r_rob_fpq[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_uop2.fpq;
	       end
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     r_rob_complete <= 'd0;
	     r_rob_sd_complete <= 'd0;
	  end
	else
	  begin
	     if(t_alloc)
	       begin
		  //if(r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0] == 'd5)
		  // begin
		  //$display("alloc 1 : marking entry 5 in flight at cycle %d for pc %x, dst %d, fetch cycle %d", 
		  //r_cycle, t_alloc_uop.pc, t_alloc_uop.dst, t_uop.fetch_cycle);
		  // end
		  r_rob_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop;
		  r_rob_sd_complete[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(t_uop.is_mem & (t_uop.srcB_valid | (t_uop.is_store & t_uop.fp_srcB_valid)));
	       end
	     if(t_alloc_two)
	       begin
		  //if(r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0] == 'd5)
		  // begin
		  //$display("alloc 2 : marking entry 5 in flight at cycle %d, fetch cycle %d", r_cycle, t_uop2.fetch_cycle);
		  //end		  
		  r_rob_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_fold_uop2;
		  r_rob_sd_complete[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= !(t_uop2.is_mem & (t_uop2.srcB_valid | (t_uop2.is_store & t_uop2.fp_srcB_valid)));
	       end
	     if(t_complete_valid_1)
	       begin
		  r_rob_complete[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_1.complete;
	       end
	     if(t_complete_valid_2)
	       begin
		  r_rob_complete[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]] <= t_complete_bundle_2.complete;
	       end
	     if(core_mem_rsp_valid)
	       begin
		  //$display("rob entry %d, dst ptr %x marked complete by mem port at cycle %d, fetch_cycle %d, dst valid %b",
		  //core_mem_rsp.rob_ptr, core_mem_rsp.dst_ptr, r_cycle, r_rob[core_mem_rsp.rob_ptr].fetch_cycle,
		  //core_mem_rsp.dst_valid);
		  r_rob_complete[core_mem_rsp.rob_ptr] <= 1'b1;
	       end

	     if(t_core_store_data_ptr_valid)
	       begin
		  r_rob_sd_complete[t_core_store_data_ptr] <= 1'b1;
		  //if(r_rob_complete[t_core_store_data_ptr] == 1'b0 && t_core_store_data_ptr == 'd5)
		  //begin
		  //$display("store data complete but rob isnt for entry %d at cycle %d, fetch cycle %d",
		  //t_core_store_data_ptr, r_cycle,  r_rob[t_core_store_data_ptr].fetch_cycle);
		  // end
	       end
	  end
     end // always_ff@ (posedge clk)


`ifdef VERILATOR
   always_ff@(negedge clk)
     begin
	if(core_mem_rsp_valid)
	  begin
	     pt_complete(r_cycle, 
			 {{ (32-`LG_ROB_ENTRIES){1'b0}}, core_mem_rsp.rob_ptr});
	     
	  end
     end
`endif
   

   always_ff@(posedge clk)
     begin
	if(core_mem_rsp_valid)
	  begin
	     r_rob_addr[core_mem_rsp.rob_ptr] <= core_mem_rsp.data;   /* the faulting VA */
	  end
     end

    wire w_alloc_rob_tail_odd = t_alloc & (r_rob_tail_ptr[0]==1'b1);
   wire w_alloc_rob_tail_even = t_alloc & (r_rob_tail_ptr[0]==1'b0);
   wire	w_alloc_rob_next_tail_odd  = t_alloc_two & (r_rob_next_tail_ptr[0]==1'b1);   
   wire	w_alloc_rob_next_tail_even = t_alloc_two & (r_rob_next_tail_ptr[0]==1'b0);      

   wire	w_retire_rob_head_odd = (r_rob_head_ptr[0]==1'b1);
   wire	w_retire_rob_head_even = (r_rob_head_ptr[0]==1'b0);
   wire	w_retire_rob_next_head_odd = (r_rob_next_head_ptr[0]==1'b1);
   wire	w_retire_rob_next_head_even =  (r_rob_next_head_ptr[0]==1'b0);   
   
   always_comb
     begin
	t_mrob_odd_head = r_rob_odd[w_retire_rob_head_odd ? r_rob_head_ptr[`LG_ROB_ENTRIES-1:1] : r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]];
	t_mrob_even_head = r_rob_even[w_retire_rob_head_even ? r_rob_head_ptr[`LG_ROB_ENTRIES-1:1] : r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:1]];
	t_mrob_head = w_retire_rob_head_odd ? t_mrob_odd_head : t_mrob_even_head;
	t_mrob_next_head = w_retire_rob_next_head_odd ? t_mrob_odd_head : t_mrob_even_head;
     end

    always_comb
     begin
	t_mrob_tail.pc = t_alloc_uop.pc;
	t_mrob_tail.is_br = t_alloc_uop.is_br;	
	t_mrob_tail.is_ret = (t_alloc_uop.op == RET);
	t_mrob_tail.is_call = (t_alloc_uop.op == JAL) | (t_alloc_uop.op == JALR);
	t_mrob_tail.is_irq = t_alloc_uop.op == IRQ;
	t_mrob_tail.is_indirect = (t_alloc_uop.op == JALR) | (t_alloc_uop.op == JR);
	t_mrob_tail.is_crack_lo = (t_alloc_uop.op == CMOV_LO);
	t_mrob_tail.bpu_idx = t_alloc_uop.bpu_idx;
	t_mrob_tail.oldest_first = t_alloc_uop.oldest_first;
	t_mrob_tail.is_iprw = w_uop_iprw;
	
	t_mrob_tail.valid_dst = t_uop.dst_valid & t_alloc;
	t_mrob_tail.valid_fp_dst = t_uop.fp_dst_valid & t_alloc;
	t_mrob_tail.ldst = (t_uop.dst_valid | t_uop.fp_dst_valid) ? t_uop.dst[5:0] : 'd0;
	t_mrob_tail.pdst = t_uop.dst_valid ? n_prf_entry : t_uop.fp_dst_valid ? n_fp_prf_entry : 'd0;
	t_mrob_tail.old_pdst = t_uop.dst_valid ? r_alloc_rat[t_uop.dst[5:0]] :
			       t_uop.fp_dst_valid ? r_fp_alloc_rat[t_uop.dst[4:0]] : 'd0;

	
	t_mrob_next_tail.pc = t_alloc_uop2.pc;
	t_mrob_next_tail.is_br = t_alloc_uop2.is_br;	
	t_mrob_next_tail.is_ret = (t_alloc_uop2.op == RET);
	t_mrob_next_tail.is_call = (t_alloc_uop2.op == JAL) | (t_alloc_uop2.op == JALR);
	t_mrob_next_tail.is_irq = t_alloc_uop2.op == IRQ;
	t_mrob_next_tail.is_indirect = (t_alloc_uop2.op == JALR) | (t_alloc_uop2.op == JR);
	t_mrob_next_tail.is_crack_lo = (t_alloc_uop2.op == CMOV_LO);
	t_mrob_next_tail.bpu_idx = t_alloc_uop2.bpu_idx;
	t_mrob_next_tail.oldest_first = t_alloc_uop2.oldest_first;
	t_mrob_next_tail.is_iprw = w_uop2_iprw;
	t_mrob_next_tail.valid_dst = t_uop2.dst_valid;
	t_mrob_next_tail.ldst = t_uop2.dst[5:0];
	t_mrob_next_tail.valid_fp_dst = t_uop2.fp_dst_valid;
	t_mrob_next_tail.pdst = t_uop2.fp_dst_valid ? n_fp_prf_entry : n_prf_entry2;
	/* (two FP destinations never allocate together, so no match for them) */
	t_mrob_next_tail.old_pdst = t_uop2.fp_dst_valid ? r_fp_alloc_rat[t_uop2.dst[4:0]] :
				    (t_uop.dst_valid & (t_uop.dst == t_uop2.dst)) ? t_mrob_tail.pdst : r_alloc_rat[t_uop2.dst[5:0]];
     end

   
   always_ff@(posedge clk)
     begin
	if(w_alloc_rob_tail_odd)
	  begin
	     r_rob_odd[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= t_mrob_tail;	     
	  end
	else if(w_alloc_rob_next_tail_odd)
	  begin
	     r_rob_odd[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= t_mrob_next_tail;	     	     
	  end
     end // always_ff@ (posedge clk)
   
   always_ff@(posedge clk)
     begin
	if(w_alloc_rob_tail_even)
	  begin
	     r_rob_even[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= t_mrob_tail;
	  end
	else if(w_alloc_rob_next_tail_even)
	  begin
	     r_rob_even[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:1]] <= t_mrob_next_tail;
	  end
     end // always_ff@ (posedge clk)


   always_ff@(posedge clk)
     begin
	if(t_complete_valid_1 & t_complete_bundle_1.rsb_ptr_valid)
	  begin
	     //$display("completed call, port 1 data %x, entry %d, cycle %d, rob ptr %d", 
	     //t_complete_bundle_1.data, t_complete_bundle_1.rsb_ptr, r_cycle,
	     //t_complete_bundle_1.rob_ptr);	     
	     r_rsb[t_complete_bundle_1.rsb_ptr] <= t_complete_bundle_1.data;
	  end
	
	if(t_complete_valid_2 & t_complete_bundle_2.rsb_ptr_valid)
	  begin
	     //$display("completed call, port 2 data %x, entry %d, cycle %d, rob ptr %d", 
	     //t_complete_bundle_2.data, t_complete_bundle_2.rsb_ptr, r_cycle,
	     //t_complete_bundle_2.rob_ptr);
	     r_rsb[t_complete_bundle_2.rsb_ptr] <= t_complete_bundle_2.data;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_alloc)
	  begin
	     r_rob[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_rob_tail;
	  end
	if(t_alloc_two)
	  begin
	     r_rob[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= t_rob_next_tail;
	  end
	if(t_complete_valid_1)
	  begin
	     r_rob[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]].faulted <= t_complete_bundle_1.faulted;
	     r_rob[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]].has_cause <= t_complete_bundle_1.has_cause;
	     r_rob[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]].cause <= t_complete_bundle_1.cause;		  
	     r_rob[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]].target_pc <= t_complete_bundle_1.restart_pc;
	     r_rob[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]].take_br <= t_complete_bundle_1.take_br;
	     r_rob[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]].data <= t_complete_bundle_1.data;
`ifdef ENABLE_CYCLE_ACCOUNTING
	     r_rob[t_complete_bundle_1.rob_ptr[`LG_ROB_ENTRIES-1:0]].complete_cycle <= r_cycle;
`endif
	  end // if (t_complete_valid_1)
	if(t_complete_valid_2)
	  begin
	     r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].faulted <= t_complete_bundle_2.faulted;
	     // r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].has_cause <= t_complete_bundle_2.has_cause;
	     // r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].cause <= t_complete_bundle_2.cause;
	     r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].take_br <= t_complete_bundle_2.take_br;
	     /* an FP op writes neither : a branch's target was set at
	      * allocation, and its result is in the FP register file.  the
	      * checker does want the result */
	     if(t_complete_bundle_2.is_int)
	       begin
		  r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].target_pc <= t_complete_bundle_2.restart_pc;
		  r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].data <= t_complete_bundle_2.data;
	       end
`ifdef VERILATOR
	     else
	       begin
		  r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].data <= t_complete_bundle_2.data;
	       end
`endif
`ifdef ENABLE_CYCLE_ACCOUNTING
	     r_rob[t_complete_bundle_2.rob_ptr[`LG_ROB_ENTRIES-1:0]].complete_cycle <= r_cycle;
`endif
	  end // if (t_complete_valid_2)
	if(core_mem_rsp_valid)
	  begin
	     //$display("mem write %x to rob ptr %d", core_mem_rsp.data, core_mem_rsp.rob_ptr);

	     r_rob[core_mem_rsp.rob_ptr].data <= core_mem_rsp.data;
	     /* 21264 D-stream traps, in the l1d's priority : misaligned
	      * (UNALIGN), DTB miss, access violation / fault-on (DFAULT).  the
	      * fault VA rides in .data.  (no machine check, by design) */
	     r_rob[core_mem_rsp.rob_ptr].faulted <= w_rsp_dfault;
	     r_rob[core_mem_rsp.rob_ptr].cause <= core_mem_rsp.bad_addr ? ALPHA_UNALIGN :
						 core_mem_rsp.dtb_miss ? ALPHA_DTBM : ALPHA_DFAULT;
	     r_rob[core_mem_rsp.rob_ptr].has_cause <= w_rsp_dfault;
	     r_rob[core_mem_rsp.rob_ptr].mark_page_dirty <= 1'b0;
`ifdef ENABLE_CYCLE_ACCOUNTING
	     r_rob[core_mem_rsp.rob_ptr].complete_cycle <= r_cycle;
`endif	    	     	     
	  end
     end // always_ff@ (posedge clk)

   

   
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin 
	     r_rob_dead_insns <= 'd0;
	  end
	else
	  begin
	     if(t_retire)
	       begin
		  r_rob_dead_insns[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;		  
	       end
	     if(t_retire_two)
	       begin
		  r_rob_dead_insns[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b0;
	       end
	     if(t_alloc)
	       begin
		  r_rob_dead_insns[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
	       end
	     if(t_alloc_two)
	       begin
		  r_rob_dead_insns[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
	       end
	  end // else: !if(reset || t_clr_rob)
     end // always_ff@ (posedge clk)


   always_comb
     begin
	t_clr_mask = uq_wait|mq_wait|fp_uq_wait;
	if(t_complete_valid_1)
	  begin
	     t_clr_mask[t_complete_bundle_1.rob_ptr] = 1'b1;
	  end
	if(t_complete_valid_2)
	  begin
	     t_clr_mask[t_complete_bundle_2.rob_ptr] = 1'b1;
	  end
	
	if(core_mem_rsp_valid)
	  begin
	     t_clr_mask[core_mem_rsp.rob_ptr] = 1'b1;
	  end
     end
    
   always_ff@(posedge clk)
     begin
	if(reset || t_clr_rob)
	  begin
	     /* at restart everything still in flight is dead (r9999 : memory ops
	      * keep going and are dropped by restart color, so they never clear
	      * their own bit) */
	     r_rob_inflight <= 'd0;
	  end
	else
	  begin
	     if(r_ds_done)
	       begin
		  r_rob_inflight <= r_rob_inflight & (~t_clr_mask);
	       end
	     else
	       begin
		  if(t_complete_valid_1)
		    begin
		       //$display("cycle %d, 1 rob ptr %d complete\n", r_cycle, t_complete_bundle_1.rob_ptr);		  
		       r_rob_inflight[t_complete_bundle_1.rob_ptr] <= 1'b0;		  
		    end
		  if(t_complete_valid_2)
		    begin
		       //$display("cycle %d, 1 rob ptr %d complete\n", r_cycle, t_complete_bundle_2.rob_ptr);		  
		       r_rob_inflight[t_complete_bundle_2.rob_ptr] <= 1'b0;		  
		    end
		  
		  if(core_mem_rsp_valid)
		    begin
		       //$display("cycle %d, M rob ptr %d complete\n", r_cycle, core_mem_rsp.rob_ptr);
		       r_rob_inflight[core_mem_rsp.rob_ptr] <= 1'b0;
		    end
		  if(t_alloc && !t_fold_uop)
		    begin
		       r_rob_inflight[r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;		  
		    end
		  if(t_alloc_two && !t_fold_uop2)
		    begin
		       r_rob_inflight[r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]] <= 1'b1;
		    end
	       end
	  end // else: !if(reset)
     end // always_ff@ (posedge clk)
	          

   always_comb
     begin
	n_rsb_head_ptr = r_rsb_head_ptr;
	n_rsb_tail_ptr = r_rsb_tail_ptr;
	n_rsb_next_head_ptr = r_rsb_next_head_ptr;
	n_rsb_next_tail_ptr = r_rsb_next_tail_ptr;
	
	//rob control 
	if(t_clr_rob)
	  begin
	     n_rsb_head_ptr = 'd0;
	     n_rsb_tail_ptr = 'd0;
	     n_rsb_next_head_ptr = 'd1;
	     n_rsb_next_tail_ptr = 'd1;
	     //$display("clear rsb");
	  end
	else
	  begin
	     if((t_alloc & t_mrob_tail.is_call & !t_alloc_two) | (t_alloc & t_mrob_tail.is_call & t_alloc_two & !t_mrob_next_tail.is_call) )
	       begin
		  //$display("--> a bump tail by 1 to %d for pc %x", r_rsb_tail_ptr + 'd1, t_uop.pc);
		  n_rsb_tail_ptr = r_rsb_tail_ptr + 'd1;
		  n_rsb_next_tail_ptr = r_rsb_next_tail_ptr + 'd1;
	       end
	     else if( (t_alloc & (!t_mrob_tail.is_call) & t_alloc_two & t_mrob_next_tail.is_call))
	       begin
		  //$display("--> b bump tail by 1 to %d for pc %x", r_rsb_tail_ptr + 'd1, t_uop2.pc);
		  n_rsb_tail_ptr = r_rsb_tail_ptr + 'd1;
		  n_rsb_next_tail_ptr = r_rsb_next_tail_ptr + 'd1;
	       end	     
	     else if(t_alloc & t_alloc_two & t_mrob_tail.is_call & t_mrob_next_tail.is_call)
	       begin
		  //$display("--> bump tail by 2 to %d", r_rsb_tail_ptr + 'd2);		  
		  n_rsb_tail_ptr = r_rsb_tail_ptr + 'd2;
		  n_rsb_next_tail_ptr = r_rsb_next_tail_ptr + 'd2;
	       end
	     
	     if( (t_retire & t_mrob_head.is_call)  |  (t_retire_two & t_mrob_next_head.is_call))
	       begin
		  //$display("--> bump head rsb at cycle %d, pc %x", r_cycle, t_mrob_head.pc);	     		  
		  n_rsb_head_ptr = r_rsb_head_ptr + 'd1;
		  n_rsb_next_head_ptr =  r_rsb_next_head_ptr + 'd1;
	       end
	     
	  end // else: !if(t_clr_rob)
     end // always_comb

   assign w_rsb_ptr = r_rsb_head_ptr[`LG_RET_STACK_ENTRIES-1:0];

   
   always_comb
     begin
	n_rob_head_ptr = r_rob_head_ptr;
	n_rob_tail_ptr = r_rob_tail_ptr;
	n_rob_next_head_ptr = r_rob_next_head_ptr;
	n_rob_next_tail_ptr = r_rob_next_tail_ptr;
	
	//rob control 
	if(t_clr_rob)
	  begin
	     n_rob_head_ptr = 'd0;
	     n_rob_tail_ptr = 'd0;
	     n_rob_next_head_ptr = 'd1;
	     n_rob_next_tail_ptr = 'd1;
	  end
	else
	  begin
	     if(t_alloc && !t_alloc_two)
	       begin
		  n_rob_tail_ptr = r_rob_tail_ptr + 'd1;
		  n_rob_next_tail_ptr = r_rob_next_tail_ptr + 'd1;
	       end
	     else if(t_alloc && t_alloc_two)
	       begin
		  n_rob_tail_ptr = r_rob_tail_ptr + 'd2;
		  n_rob_next_tail_ptr = r_rob_next_tail_ptr + 'd2;
	       end

	     
	     if(t_retire || t_bump_rob_head)
	       begin
		  n_rob_head_ptr = t_retire_two ? r_rob_head_ptr + 'd2 : 
				   r_rob_head_ptr + 'd1;
		  n_rob_next_head_ptr = t_retire_two ? r_rob_next_head_ptr + 'd2 : 
					r_rob_next_head_ptr + 'd1;
	       end
	  end // else: !if(t_clr_rob)

	
	t_rob_empty = (r_rob_head_ptr == r_rob_tail_ptr);
	t_rob_next_empty = (r_rob_next_head_ptr == r_rob_tail_ptr);
	t_rob_full = (r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] == r_rob_tail_ptr[`LG_ROB_ENTRIES-1:0]) && (r_rob_head_ptr != r_rob_tail_ptr);
	t_rob_next_full = (r_rob_head_ptr[`LG_ROB_ENTRIES-1:0] == r_rob_next_tail_ptr[`LG_ROB_ENTRIES-1:0]) && (r_rob_head_ptr != r_rob_next_tail_ptr);


     end // always_comb
   

   always_comb
     begin
	t_rob_head = r_rob[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	t_rob_next_head = r_rob[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
	
	t_rob_head_complete = r_rob_sd_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]] &
			      r_rob_complete[r_rob_head_ptr[`LG_ROB_ENTRIES-1:0]];
	
	t_rob_next_head_complete = r_rob_sd_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]] &
				   r_rob_complete[r_rob_next_head_ptr[`LG_ROB_ENTRIES-1:0]];
     end // always_comb

   

   
   
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i < N_PRF_ENTRIES; i = i + 1)
	       begin
		  /* phys 0-39 back the reset mapping (arch i -> phys i,
		   * r31 -> 0, r0 -> 31); the rest start free */
		  r_prf_free[i] <= (i >= N_ARCH_REGS) ? 1'b1 : 1'b0;
		  r_retire_prf_free[i] <= (i >= N_ARCH_REGS) ? 1'b1 : 1'b0;
	       end
	  end
	else
	  begin
	     r_prf_free <= t_rat_copy ? r_retire_prf_free : n_prf_free;
	     r_retire_prf_free <= n_retire_prf_free;
	  end
     end // always_ff@ (posedge clk)


   generate
      for(genvar i = 0; i < (N_PRF_ENTRIES/2); i=i+2)
	begin
	   assign w_prf_free_even[i] = r_prf_free[i];
	   assign w_prf_free_even[i+1] = 1'b0;
	   assign w_prf_free_odd[i] = 1'b0;	   
	   assign w_prf_free_odd[i+1] = r_prf_free[i+1];
	end
   endgenerate


   generate
      for(genvar i = (N_PRF_ENTRIES/2); i < N_PRF_ENTRIES; i=i+2)
	begin
	   assign w_prf_free_even[i] = 1'b0;
	   assign w_prf_free_even[i+1] = 1'b0;
	   assign w_prf_free_odd[i] = 1'b0;	   
	   assign w_prf_free_odd[i+1] = 1'b0;
	end
   endgenerate
   

   assign w_prf_free_even_full = (|w_prf_free_even) == 1'b0;
   assign w_prf_free_odd_full = (|w_prf_free_odd) == 1'b0;
   
   
   find_first_set#(`LG_PRF_ENTRIES) ffs_gpr(.in(w_prf_free_even),
					    .y(w_gpr_ffs_even));

   find_first_set#(`LG_PRF_ENTRIES) ffs_gpr2(.in(w_prf_free_odd),
					     .y(w_gpr_ffs_odd));


   always_ff@(posedge clk)
     begin
	r_bank_sel <= reset ? 1'b0 : ~r_bank_sel;
     end
   
   always_comb
     begin
	t_gpr_ffs  = r_bank_sel ? w_gpr_ffs_even : w_gpr_ffs_odd;
	t_gpr_ffs2 = r_bank_sel ? w_gpr_ffs_odd : w_gpr_ffs_even;

	t_gpr_ffs_full = r_bank_sel ? w_prf_free_even_full : w_prf_free_odd_full;
	t_gpr_ffs2_full = r_bank_sel ? w_prf_free_odd_full : w_prf_free_even_full;
     end
   
   always_comb
     begin
	n_prf_free = r_prf_free;
	n_prf_entry = {t_uop.is_mem, t_gpr_ffs[`LG_PRF_ENTRIES-2:0]};
	n_prf_entry2 = {t_uop2.is_mem, t_gpr_ffs2[`LG_PRF_ENTRIES-2:0]};
	
	if(t_alloc & t_uop.dst_valid)
	  begin
	     n_prf_free[{1'b0, t_gpr_ffs[`LG_PRF_ENTRIES-2:0]}] = 1'b0;
	  end
	if(t_alloc_two && t_uop2.dst_valid)
	  begin
	     n_prf_free[{1'b0, t_gpr_ffs2[`LG_PRF_ENTRIES-2:0]}] = 1'b0;
	  end
	if(t_free_reg)
	  begin
	     n_prf_free[{1'b0, t_free_reg_ptr[`LG_PRF_ENTRIES-2:0]}] = 1'b1;
	  end
	if(t_free_reg_two)
	  begin
	     n_prf_free[{1'b0, t_free_reg_two_ptr[`LG_PRF_ENTRIES-2:0]}] = 1'b1;
	  end
     end // always_comb


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     for(integer i = 0; i < N_PRF_ENTRIES; i = i + 1)
	       begin
		  r_fp_prf_free[i] <= (i < 32) ? 1'b0 : 1'b1;
		  r_retire_fp_prf_free[i] <= (i < 32) ? 1'b0 : 1'b1;
	       end
	  end
	else
	  begin
	     r_fp_prf_free <= t_rat_copy ? r_retire_fp_prf_free : n_fp_prf_free;
	     r_retire_fp_prf_free <= n_retire_fp_prf_free;
	  end
     end // always_ff@ (posedge clk)

   assign w_fp_b0_full = (r_fp_prf_free[(N_PRF_ENTRIES/2)-1:0] == 'd0);
   assign w_fp_b1_full = (r_fp_prf_free[N_PRF_ENTRIES-1:(N_PRF_ENTRIES/2)] == 'd0);

   find_first_set#(`LG_PRF_ENTRIES-1) ffs_fp0(.in(r_fp_prf_free[(N_PRF_ENTRIES/2)-1:0]),
					      .y(w_fp_ffs0));

   find_first_set#(`LG_PRF_ENTRIES-1) ffs_fp1(.in(r_fp_prf_free[N_PRF_ENTRIES-1:(N_PRF_ENTRIES/2)]),
					      .y(w_fp_ffs1));

   always_comb
     begin
	n_fp_prf_free = r_fp_prf_free;
	t_fp_dst_is_mem = t_uop.fp_dst_valid ? t_uop.is_mem : t_uop2.is_mem;
	n_fp_prf_entry = t_fp_dst_is_mem ? {1'b1, w_fp_ffs1[`LG_PRF_ENTRIES-2:0]} :
			 {1'b0, w_fp_ffs0[`LG_PRF_ENTRIES-2:0]};
	if((t_alloc & t_uop.fp_dst_valid) | (t_alloc_two & t_uop2.fp_dst_valid))
	  begin
	     n_fp_prf_free[n_fp_prf_entry] = 1'b0;
	  end
	if(t_free_fp_reg)
	  begin
	     n_fp_prf_free[t_fp_retire_old_pdst] = 1'b1;
	  end
     end // always_comb

   /*
   always_ff@(posedge clk)
     begin
	if(t_alloc & t_uop.dst_valid)
	  begin
	     if(t_gpr_ffs[`LG_PRF_ENTRIES-1]) $stop();
	     $display("allocating to prf entry %d (%d) for pc %x", n_prf_entry, t_uop.dst, t_uop.pc);
	  end
	if(t_alloc_two && t_uop2.dst_valid)
	  begin
	     if(t_gpr_ffs2[`LG_PRF_ENTRIES-1]) $stop();
	     $display("allocating to prf2 entry %d (%d) for pc %x", n_prf_entry2, t_uop2.dst, t_uop2.pc);	     
	  end
	if(t_alloc & t_uop.srcA_valid)
	  begin
	     $display("renamed source A = %d (%d) for pc %x", w_rn_srcA_1, t_uop.srcA, t_uop.pc);
	  end
	if(t_alloc & t_uop.srcB_valid)
	  begin
	     $display("renamed source B = %d (%d) for pc %x", w_rn_srcB_1, t_uop.srcB, t_uop.pc);
	  end	
	if(t_alloc_two & t_uop2.srcA_valid)
	  begin
	     $display("renamed source A = %d (%d) for pc %x", w_rn_srcA_2, t_uop2.srcA, t_uop2.pc);
	  end
	if(t_alloc_two & t_uop2.srcB_valid)
	  begin
    $display("renamed source B = %d (%d) for pc %x", w_rn_srcB_2, t_uop2.srcB, t_uop2.pc);
	  end	
     end
    */
      
   
   decode_alpha dec0
     (
      .insn(insn.insn_bytes),
      .page_fault(insn.page_fault),
      .bad_page_permissions(insn.bad_page_permissions),
      .irq(w_any_irq),
      .pc(insn.pc),
      .insn_pred(insn.pred),
      .bpu_idx(insn.bpu_idx),
      .insn_pred_target(insn.pred_target),
`ifdef ENABLE_CYCLE_ACCOUNTING
      .fetch_cycle(insn.fetch_cycle),
`endif
      .syscall_emu(syscall_emu),
      .pal_en(w_pal_en),
      .palmode(w_palmode),
      .shadow_en(w_shadow_en),
      .hw_ok(w_hw_ok),
      .cm_kernel(w_cm_kernel),
      .fen(w_fen),
      .uop(t_dec_uop)
      );

   decode_alpha dec1
     (
      .insn(insn_two.insn_bytes),
      .page_fault(insn_two.page_fault),
      .bad_page_permissions(insn_two.bad_page_permissions),
      .irq(w_any_irq),
      .pc(insn_two.pc),
      .insn_pred(insn_two.pred),
      .bpu_idx(insn_two.bpu_idx),
      .insn_pred_target(insn_two.pred_target),
`ifdef ENABLE_CYCLE_ACCOUNTING
      .fetch_cycle(insn_two.fetch_cycle),
`endif
      .syscall_emu(syscall_emu),
      .pal_en(w_pal_en),
      .palmode(w_palmode),
      .shadow_en(w_shadow_en),
      .hw_ok(w_hw_ok),
      .cm_kernel(w_cm_kernel),
      .fen(w_fen),
      .uop(t_dec_uop2)
      );

   /* cmov.eqz/cmov.nez read their own destination - crack into two
    * 2-source uops at dispatch.  the low uop tests rs1 and passes the
    * old value of rd through; the high uop selects rs2 or the
    * passed-thru value using the predicate bit computed by the low
    * uop.  both uops architecturally target rd so rename chains them
    * through the existing intra-bundle bypass with no special cases. */
   assign w_dec_is_cmov = (t_dec_uop.op == CMOV_LO);
   assign w_dec2_is_cmov = (t_dec_uop2.op == CMOV_LO);

   uop_t t_dec_uop_lo, t_dec_uop_hi;
   always_comb
     begin
	t_dec_uop_lo = t_dec_uop;
	t_dec_uop_lo.srcB = t_dec_uop.dst;
	t_dec_uop_hi = t_dec_uop;
	t_dec_uop_hi.op = CMOV_HI;
	t_dec_uop_hi.srcA = t_dec_uop.dst;
     end

   logic t_push_1, t_push_2;

   always_comb
     begin
	t_any_complete = t_complete_valid_1 | core_mem_rsp_valid | t_complete_valid_2;
	t_push_1 = t_alloc && !t_fold_uop;
	t_push_2 = t_alloc_two && !t_fold_uop2;
     end

   exec e (
	   .clk(clk), 
	   .reset(reset),
	   .putchar_fifo_out(putchar_fifo_out),
	   .putchar_fifo_empty(putchar_fifo_empty),
	   .putchar_fifo_pop(putchar_fifo_pop),
	   .putchar_fifo_wptr(putchar_fifo_wptr),
	   .putchar_fifo_rptr(putchar_fifo_rptr),
	   .priv(w_priv),
	   .priv_update(w_priv_update),
	   .paging_active(paging_active),
	   .pal_en(w_pal_en),
	   .palmode(w_palmode),
	   .shadow_en(w_shadow_en),
	   .hw_ok(w_hw_ok),
	   .cm_kernel(w_cm_kernel),
	   .itb_ctl(itb_ctl),
	   .dtb_ctl(dtb_ctl),
	   .fen(w_fen),
	   .alpha_irq(w_alpha_irq),
	   .alpha_eir(alpha_eir),
	   .reset_pal_en(reset_pal_en),
	   .reset_palmode(reset_palmode),
	   .reset_pal_base(reset_pal_base),
	   .reset_i_ctl(reset_i_ctl),
	   .fp_retired(r_fp_retired),
	   .fpcr(w_fpcr),
	   .exc_fpsum(r_exc_fpsum),
	   .exc_mminfo(r_exc_mminfo),
	   .exc_mmbits(r_exc_mmbits),
	   .page_table_root(page_table_root),
	   .update_csr_exc(r_update_csr_exc),
	   .cause(r_cause),
	   .epc(r_epc),
	   .tval(r_tval),
	   .irq(r_irq),
	   .mip(w_mip),
	   .mie(w_mie),
	   .mideleg(w_mideleg),
	   .mstatus(w_mstatus),
	   .exc_pc(w_exc_pc),
	   .clear_tlb(w_exec_clear_tlb),
	   .mode64(r_mode64),
	   .retire(t_retire & !t_mrob_head.is_crack_lo),
	   .retire_two(t_retire_two & !t_mrob_next_head.is_crack_lo),
	   .divide_ready(t_divide_ready),
`ifdef VERILATOR
	   .clear_cnt(r_clear_cnt),
`endif
	   .ds_done(r_ds_done),
	   .restart_complete(t_restart_complete),
	   .mq_wait(mq_wait),
	   .uq_wait(uq_wait),
	   .fp_uq_wait(fp_uq_wait),
	   .uq_full(t_uq_full),
	   .uq_next_full(t_uq_next_full),
	   .uq_uop(t_push_1 ? t_alloc_uop : t_alloc_uop2),
	   .uq_uop_two(t_alloc_uop2),	   
	   .uq_push(t_push_1 || (!t_push_1 && t_push_2)),
	   .uq_push_two(t_push_2 && t_push_1),
	   	   
	   .complete_bundle_1(t_complete_bundle_1),
	   .complete_valid_1(t_complete_valid_1),
	   .complete_bundle_2(t_complete_bundle_2),
	   .complete_valid_2(t_complete_valid_2),
	   
	   .mem_req(t_mem_req),
	   .mem_req_valid(t_mem_req_valid),
	   .mem_req_ack(core_mem_req_ack),
	   .core_store_data_ptr_valid(t_core_store_data_ptr_valid),
	   .core_store_data_ptr(t_core_store_data_ptr),
	   .mem_rsp_dst_ptr(core_mem_rsp.dst_ptr),
	   /* a stale-color answer is not core_mem_rsp_valid : never let it write */
	   .mem_rsp_dst_valid(core_mem_rsp_valid & core_mem_rsp.dst_valid & !core_mem_rsp.fp_dst),
	   .mem_rsp_fp_dst_valid(core_mem_rsp_valid & core_mem_rsp.dst_valid & core_mem_rsp.fp_dst),
	   .mem_rsp_load_data(core_mem_rsp.data),
	   .mem_rsp_valid(core_mem_rsp_valid),
	   .mem_rsp_rob_ptr(core_mem_rsp.rob_ptr),
	   .mem_rsp_lsu_hold(core_mem_rsp.lsu_hold),
	   .mem_rsp_lsu_idx(core_mem_rsp.lsu_idx),
	   .mem_blk_valid(core_mem_blk_valid),
	   .mem_blk_code(core_mem_rsp.blk),
	   .mem_blk_st(core_mem_rsp.blk_st),
	   .mem_wake_valid(core_mem_wake_valid),
	   .mem_st_done_valid(core_mem_st_done_valid),
	   .mem_st_done_idx(core_mem_st_done_idx),
	   .lsu_sb(lsu_sb),
	   .restart_color(restart_color),
	   .mem_color_pending(w_exec_color_pending),
	   .retired_rob_ptr_valid(retired_rob_ptr_valid),
	   .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	   .retired_rob_ptr(retired_rob_ptr),
	   .retired_rob_ptr_two(retired_rob_ptr_two),
	   .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	   .retire_iprw_valid(r_retire_iprw_valid),
	   .head_of_rob_ptr(head_of_rob_ptr),
	   .mtimecmp(mtimecmp),
	   .mtimecmp_val(mtimecmp_val),	     	   
	   .branch_valid(r_branch_valid),
	   .branch_fault(r_branch_fault),
	   .branch_indirect(r_branch_pc_is_indirect),
	   .counters(counters)
	   );


   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_dq_head_ptr <= 'd0;
	     r_dq_next_head_ptr <= 'd1;
	     r_dq_next_tail_ptr <= 'd1;
	     r_dq_tail_ptr <= 'd0;
	     r_dq_cnt <= 'd0;
	  end
	else
	  begin
	     r_dq_head_ptr <= t_clr_rob ? 'd0 :n_dq_head_ptr;
	     r_dq_tail_ptr <= t_clr_rob ? 'd0 :n_dq_tail_ptr;	     
	     r_dq_next_head_ptr <= t_clr_rob ? 'd1 : n_dq_next_head_ptr;
	     r_dq_next_tail_ptr <= t_clr_rob ? 'd1 : n_dq_next_tail_ptr;
	     r_dq_cnt <= t_clr_rob ? 'd0 : n_dq_cnt;
	  end
     end // always_ff@ (posedge clk)

   always_ff@(posedge clk)
     begin
	if(t_push_dq_one)
	  r_dq[r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0]] <= w_dec_is_cmov ? t_dec_uop_lo : t_dec_uop;
	if(t_push_dq_two)
	  r_dq[r_dq_next_tail_ptr[`LG_DQ_ENTRIES-1:0]] <= w_dec_is_cmov ? t_dec_uop_hi : t_dec_uop2;
     end

   always_ff@(negedge clk)
     begin
    	if(insn_ack && insn_ack_two && 1'b0)
    	  begin
    	     $display("ack two insns in cycle %d, valid %b, %b, pc %x %x", 
    		      r_cycle, insn_valid, insn_valid_two,
   		      insn.pc, insn_two.pc);
    	  end
    	else if(insn_ack && !insn_ack_two && 1'b0)
    	  begin
    	     $display("ack one insn in cycle %d, valid %b, pc %x ", 
    		      r_cycle, insn_valid, 
    		      insn.pc);
    	  end
     end
   
   always_comb
     begin
	t_push_dq_one = 1'b0;
	t_push_dq_two = 1'b0;
	n_dq_tail_ptr = r_dq_tail_ptr;
	n_dq_head_ptr = r_dq_head_ptr;
	n_dq_next_head_ptr = r_dq_next_head_ptr;
	n_dq_next_tail_ptr = r_dq_next_tail_ptr;
	
	t_dq_empty = (r_dq_tail_ptr == r_dq_head_ptr);
	t_dq_next_empty = (r_dq_tail_ptr == r_dq_next_head_ptr);
	
	t_dq_full = (r_dq_tail_ptr[`LG_DQ_ENTRIES-1:0] == r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]) && (r_dq_tail_ptr != r_dq_head_ptr);

	t_dq_next_full = (r_dq_next_tail_ptr[`LG_DQ_ENTRIES-1:0] == r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]) && (r_dq_next_tail_ptr != r_dq_head_ptr);
	
	n_dq_cnt = r_dq_cnt;
		
	t_uop = r_dq[r_dq_head_ptr[`LG_DQ_ENTRIES-1:0]];
	t_uop2 = r_dq[r_dq_next_head_ptr[`LG_DQ_ENTRIES-1:0]];
	
	if(t_clr_dq)
	  begin
	     n_dq_tail_ptr = 'd0;
	     n_dq_head_ptr = 'd0;
	     n_dq_next_head_ptr = 'd1;
	     n_dq_next_tail_ptr = 'd1;
	     n_dq_cnt = 'd0;
	  end
	else
	  begin
	     if(insn_valid && w_dec_is_cmov)
	       begin
		  //push both halves of a cracked cmov, ack one instruction
		  if(!t_dq_full && !t_dq_next_full)
		    begin
		       t_push_dq_one = 1'b1;
		       t_push_dq_two = 1'b1;
		       n_dq_tail_ptr = r_dq_tail_ptr + 'd2;
		       n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd2;
		       n_dq_cnt = n_dq_cnt + 'd2;
		    end
	       end
	     else if(insn_valid && !t_dq_full && !(!t_dq_next_full && insn_valid_two && !w_dec2_is_cmov))
	       begin
		  //push one instruction
		  t_push_dq_one = 1'b1;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd1;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd1;
		  n_dq_cnt = n_dq_cnt + 'd1;
	       end
	     else if(insn_valid && !t_dq_full && !t_dq_next_full && insn_valid_two && !w_dec2_is_cmov)
	       begin
		  //push two instructions
		  t_push_dq_one = 1'b1;
		  t_push_dq_two = 1'b1;
		  n_dq_tail_ptr = r_dq_tail_ptr + 'd2;
		  n_dq_next_tail_ptr = r_dq_next_tail_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt + 'd2;
	       end
	     
	     if(t_alloc && !t_alloc_two)
	       begin
		  n_dq_head_ptr = r_dq_head_ptr + 'd1;
		  n_dq_next_head_ptr = r_dq_next_head_ptr + 'd1;
		  n_dq_cnt = n_dq_cnt - 'd1;
	       end
	     else if(t_alloc && t_alloc_two)
	       begin
		  n_dq_head_ptr = r_dq_head_ptr + 'd2;
		  n_dq_next_head_ptr = r_dq_next_head_ptr + 'd2;
		  n_dq_cnt = n_dq_cnt - 'd2;
	       end
	  end
     end // always_comb

`ifdef ENABLE_CYCLE_ACCOUNTING
   always_ff@(negedge clk)
     begin
	if(t_retire_two)
	  begin
	     retire_uuid(t_rob_head.uuid);	     
	     retire_uuid(t_rob_next_head.uuid);
	  end
	else if(t_retire)
	  begin
	     retire_uuid(t_rob_head.uuid);
	  end

	if(t_alloc_two & t_alloc)
	  begin
	     alloc_uuid(r_uuid);
	     alloc_uuid(r_uuid+1);	     
	  end
	else if(t_alloc)
	  begin
	     alloc_uuid(r_uuid);
	  end
	   
     end
`endif
   
   
   /* top-down slot classification for the HW_TOPDOWN counters (r9999 6bab220).
    * Allocation is the dispatch point: 2 slots per cycle.  w_td_avail = how many
    * uops the decode queue offers; t_td_be0/1 = why an offered slot did not
    * allocate:
    *   1 ROB full  2 uop queue full  3 free list short  4 oldest-first pending
    *   (hw_mfpr, dtb-fill hw_mtpr)  5 pending fault  6 other  7 pairing rule
    *   (slot 1 only: serializing second uop) */
   wire [1:0] w_td_avail = t_dq_empty ? 2'd0 : (t_dq_next_empty ? 2'd1 : 2'd2);
   logic [2:0] t_td_be0, t_td_be1;
   always_comb
     begin
	t_td_be0 = 3'd0;
	t_td_be1 = 3'd0;
	if((w_td_avail != 2'd0) & !t_alloc)
	  begin
	     t_td_be0 = t_rob_full ? 3'd1 :
			t_uq_full ? 3'd2 :
			!(t_enough_iprfs & t_enough_fprfs) ? 3'd3 :
			r_oldest_first_pending ? 3'd4 :
			r_pending_fault ? 3'd5 : 3'd6;
	  end
	if((w_td_avail == 2'd2) & t_alloc & !t_alloc_two)
	  begin
	     t_td_be1 = t_rob_next_full ? 3'd1 :
			t_uq_next_full ? 3'd2 :
			!(t_enough_next_iprfs & t_enough_next_fprfs) ? 3'd3 :
			t_uop2.serializing_op ? 3'd7 : 3'd6;
	  end
     end // always_comb

`ifdef HW_TOPDOWN
   /* HW_TOPDOWN: synthesizable top-down counters.  pmu_sel picks one, pmu_value
    * is that counter one cycle later (core_l1d_l1i adds a stage).  The events
    * are flopped first (r_td_*) so each 48-bit adder sees only flops.
    *   0 cycles                     1 uops retired        2 uops allocated
    *   3 frontend-latency slots (ACTIVE, nothing offered: 2 per cycle)
    *   4 frontend-bandwidth slots (ACTIVE, one offered: 1 per cycle)
    *   5..11 offered-but-not-allocated slots by reason 1..7 (above)
    *   12 cycles outside ACTIVE (restart, drain, traps, serialization)
    *   13..15 read 0 */
   localparam N_PMU = 13;
   logic [47:0] r_pmu[N_PMU-1:0];
   logic [1:0] 	r_td_avail, r_td_nalloc, r_td_nret;
   logic [2:0] 	r_td_be0, r_td_be1;
   logic 	r_td_active;
   logic [1:0] 	t_pmu_inc[N_PMU-1:0];
   logic [47:0] r_pmu_value;
   assign pmu_value = r_pmu_value;
   always_ff@(posedge clk)
     begin
	r_td_active <= (r_state == ACTIVE);
	r_td_avail <= w_td_avail;
	r_td_nalloc <= t_alloc ? (t_alloc_two ? 2'd2 : 2'd1) : 2'd0;
	r_td_nret <= t_retire ? (t_retire_two ? 2'd2 : 2'd1) : 2'd0;
	r_td_be0 <= t_td_be0;
	r_td_be1 <= t_td_be1;
     end // always_ff
   always_comb
     begin
	t_pmu_inc[0] = 2'd1;
	t_pmu_inc[1] = r_td_nret;
	t_pmu_inc[2] = r_td_nalloc;
	t_pmu_inc[3] = (r_td_active & (r_td_avail == 2'd0)) ? 2'd2 : 2'd0;
	t_pmu_inc[4] = (r_td_active & (r_td_avail == 2'd1)) ? 2'd1 : 2'd0;
	for(integer k = 1; k < 8; k = k + 1)
	  begin
	     /* be0 is set only when nothing allocated, be1 only when one did: at
	      * most one of them names a reason in a cycle */
	     t_pmu_inc[4 + k] = !r_td_active ? 2'd0 :
				(r_td_be0 == k[2:0]) ? r_td_avail :
				(r_td_be1 == k[2:0]) ? 2'd1 : 2'd0;
	  end
	t_pmu_inc[12] = r_td_active ? 2'd0 : 2'd1;
     end // always_comb
   always_ff@(posedge clk)
     begin
	for(integer k = 0; k < N_PMU; k = k + 1)
	  begin
	     r_pmu[k] <= reset ? 48'd0 : (r_pmu[k] + {46'd0, t_pmu_inc[k]});
	  end
	r_pmu_value <= (pmu_sel < N_PMU) ? r_pmu[pmu_sel] : 48'd0;
     end // always_ff
`else
   assign pmu_value = 48'd0;
`endif

endmodule
