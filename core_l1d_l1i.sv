`include "machine.vh"
`include "ev6.vh"
`include "rob.vh"
`include "uop.vh"

`ifdef VERILATOR
import "DPI-C" function void log_mem_begin(input int r, input int l, input longint c, input longint pc, input longint vaddr);
import "DPI-C" function void log_mem_end(input int r, input longint c);
`endif

//`define FPGA64_32

module
`ifndef FPGA64_32
   core_l1d_l1i
`else
  core_l1d_l1i_64
`endif
    (		   
		   clk, 
		   reset,
		   syscall_emu,
		   core_state,
		   l1i_state,
		   l1d_state,
		   l2_state,
		   mmu_state,
		   rob_ptr,
		   memq_empty,
		   putchar_fifo_out,
		   putchar_fifo_empty,
		   putchar_fifo_pop,
		   putchar_fifo_wptr,
		   putchar_fifo_rptr,
		   took_exc,
		   took_exc_cause,
		   paging_active,
		   page_table_root,
		   extern_irq,
		   in_flush_mode,
		   resume,
		   resume_pc,
		   ready_for_resume,
		   mem_req_valid, 
		   mem_req_addr,
		   mem_req_tag,
		   mem_req_store_data,
		   mem_req_opcode,
		   mem_req_mask,
		   mem_rsp_valid,
		   mem_req_gnt,
		   mem_rsp_tag,
		   mem_rsp_load_data,
		   alloc_valid,
		   alloc_two_valid,
		   iq_one_valid,
		   iq_none_valid,
		   in_branch_recovery,
		   retire_reg_ptr,
		   retire_reg_data,
		   retire_reg_valid,
		   retire_reg_two_ptr,
		   retire_reg_two_data,
		   retire_reg_two_valid,
		   retire_valid,
		   retire_two_valid,
		   rob_empty,
		   retire_pc,
		   retire_two_pc,
		   branch_pc,
		   branch_pc_valid,		    
		   branch_fault,
		   l1i_cache_accesses,
		   l1i_cache_hits,
		   l1d_cache_accesses,
		   l1d_cache_hits,
		   l2_cache_accesses,
		   l2_cache_hits,
		   pmu_sel,
		   pmu_value,
		   l1i_tlb_accesses,
		   l1i_tlb_hits,		   
		   l1d_tlb_accesses,
		   l1d_tlb_hits,		   		   
		   monitor_ack,
		   took_irq,
		   got_break,
		   got_ud,
		   got_bad_addr,
		   got_monitor,
		   inflight,
		   epc,
		   restart_ack,
		   priv,
		   pending_irq);

   localparam L1D_CL_LEN = 1 << `LG_L1D_CL_LEN;
   localparam L1D_CL_LEN_BITS = 1 << (`LG_L1D_CL_LEN + 3);
   
   input logic clk;
   input logic reset;
   input logic syscall_emu;
   output logic [4:0] core_state;
   output logic [3:0] l1i_state;
   output logic [3:0] l1d_state;
   output logic [4:0] l2_state;
   output logic [3:0] mmu_state;
   output logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   
   output logic       memq_empty;
   output logic [7:0] putchar_fifo_out;
   output logic       putchar_fifo_empty;
   input logic 	      putchar_fifo_pop;
   output logic [3:0] putchar_fifo_wptr;
   output logic [3:0] putchar_fifo_rptr;
      
   output logic	took_exc;
   output logic [4:0] took_exc_cause;
   output logic	paging_active;
   output logic	[63:0] page_table_root;
   
   input logic extern_irq;
   input logic resume;
   input logic [(`M_WIDTH-1):0] resume_pc;
   output logic 		in_flush_mode;
   output logic 		ready_for_resume;
   
   output logic [(`M_WIDTH-1):0] branch_pc;
   
   output logic 		 branch_pc_valid;
   output logic 		 branch_fault;

   output logic [63:0] 			l1i_cache_accesses;
   output logic [63:0] 			l1i_cache_hits;
   output logic [63:0] 			l1d_cache_accesses;
   output logic [63:0] 			l1d_cache_hits;
   output logic [63:0] 			l2_cache_accesses;
   output logic [63:0] 			l2_cache_hits;   
   /* HW_TOPDOWN counters: 0-15 the core's (core.sv), 16-21 the L1I/L1D/L2
    * access and hit counts; pmu_value follows pmu_sel two cycles later */
   input logic [4:0] 			pmu_sel;
   output logic [47:0] 			pmu_value;

   output logic [63:0] l1i_tlb_accesses;
   output logic [63:0] l1i_tlb_hits;
   output logic [63:0] l1d_tlb_accesses;
   output logic [63:0] l1d_tlb_hits;
   
   
   /* mem port */
   output logic 			mem_req_valid;
   output logic [`PA_WIDTH-1:0]		mem_req_addr;
   output logic [`LG_L2_REQ_TAGS-1:0]	mem_req_tag;
   output logic [(1 << (`LG_L2_CL_LEN+3)) - 1:0] mem_req_store_data;
   output logic [4:0] 				 mem_req_opcode;
   /* byte enables of a store beat (16 bytes); all ones for line traffic */
   output logic [15:0] 				 mem_req_mask;
   
   input logic 					 mem_rsp_valid;
   input logic					 mem_req_gnt;
   
   input logic [`LG_L2_REQ_TAGS-1:0]		 mem_rsp_tag;
   input logic [(1 << (`LG_L2_CL_LEN+3)) - 1:0]	 mem_rsp_load_data;
   
   output logic					 alloc_valid;
   output logic					 alloc_two_valid;
   
   output logic					 iq_one_valid;
   output logic					 iq_none_valid;
   output logic					 in_branch_recovery;
   output logic [6:0] 			  retire_reg_ptr;
   output logic [`M_WIDTH-1:0] 		  retire_reg_data;
   output logic 			  retire_reg_valid;
   output logic [6:0]			  retire_reg_two_ptr;
   output logic [`M_WIDTH-1:0] 		  retire_reg_two_data;
   output logic 			  retire_reg_two_valid;
   output logic 			  retire_valid;
   output logic 			  retire_two_valid;
   output logic				  rob_empty;   
   output logic [(`M_WIDTH-1):0] 	  retire_pc;
   output logic [(`M_WIDTH-1):0] 	  retire_two_pc;
   input logic 				  monitor_ack;
   output logic				  took_irq;
   output logic 			  got_break;
   output logic 			  got_ud;
   output logic 			  got_bad_addr;
   output logic 			  got_monitor;
   
   output logic [`LG_ROB_ENTRIES:0] 	  inflight;
   output logic [`M_WIDTH-1:0] 		  epc;
   output logic				  restart_ack;
   output logic [1:0]			  priv;
   output logic				  pending_irq;
   
   
   logic [(`M_WIDTH-1):0] 	restart_pc;
   logic [(`M_WIDTH-1):0] 	restart_src_pc;
   logic 			restart_src_is_indirect;
   logic 			restart_valid;

   logic [`LG_BPU_TBL_SZ-1:0]	bpu_idx;
   logic 			took_branch;

   logic [(`M_WIDTH-1):0] 	t_branch_pc, t_target_pc;
   logic 			t_branch_pc_valid;
   logic			t_branch_pc_is_indirect;
   logic 			t_branch_fault;
   
   assign branch_pc = t_branch_pc;
   assign branch_pc_valid = t_branch_pc_valid;   
   assign branch_fault = t_branch_fault;

   logic 				  retired_call;
   logic 				  retired_ret;
   logic [(`M_WIDTH-1):0]		  retired_call_ret_addr;
   
   logic 				  retired_rob_ptr_valid;
   logic 				  retired_rob_ptr_two_valid;
   logic [`LG_ROB_ENTRIES-1:0] 		  retired_rob_ptr;
   logic [`LG_ROB_ENTRIES-1:0] 		  retired_rob_ptr_two;
   

   logic				  head_of_rob_ptr_valid;   
   wire [`LG_ROB_ENTRIES-1:0]		  w_head_of_rob_ptr;
   
   assign rob_ptr = w_head_of_rob_ptr;


   wire 				  flush_req_l1i, flush_req_l1d;
   wire					  wb_no_inv;
   
   logic 				  flush_cl_req;
   logic [`M_WIDTH-1:0] 		  flush_cl_addr;
   wire 				  l1d_flush_complete;
   wire 				  l1i_flush_complete;

   
   mem_req_t core_mem_req;
   mem_rsp_t core_mem_rsp;
   mem_data_t core_store_data;
   
   logic 				  core_mem_req_valid;
   logic 				  core_mem_req_ack;
   logic 				  core_mem_rsp_valid;
   logic 				  core_store_data_valid;
   logic 				  core_store_data_ack;
`ifdef R9999_MEM
   /* r9999 l1d <-> core (exec LSU) */
   wire 				  w_core_mem_blk_valid, w_core_mem_wake_valid;
   wire 				  w_core_mem_st_done_valid;
   wire [`LG_MEM_SCHED_ENTRIES-1:0] 	  w_core_mem_st_done_idx;
   lsu_sb_t w_lsu_sb;
   wire 				  w_restart_color;
   wire [1:0] 				  w_mem_color_busy;
   wire 				  w_mem_quiet;
   wire 				  w_clr_link_reg;
`endif
   

   wire [63:0]				  w_mtimecmp;
   wire					  w_mtimecmp_val;
   
   
`ifdef R9999_MEM
   /* r9999's flush sequencer : flush_req_l1i/l1d and l1i/l1d_flush_complete
    * are SINGLE-CYCLE pulses, latched here so none is lost whatever state the
    * sequencer is in.  an L1I-only flush (GOT_L1D) is done once the L1I is
    * invalidated - the L1I is read-only and the L2 is its refill source, so no
    * L2 flush is chained (r9999 core_l1d_l1i.sv) */
   typedef enum logic [2:0] {
			     FLUSH_IDLE = 'd0,
			     WAIT_FOR_L1D_L1I = 'd1,
			     GOT_L1D = 'd2,
			     GOT_L1I = 'd3,
			     FLUSH_L2 = 'd4
   } flush_state_t;
   flush_state_t n_flush_state, r_flush_state;
   logic 	r_flush, n_flush;
   logic 	r_flush_l2, n_flush_l2;
   logic 	r_req_l1i_l, n_req_l1i_l;
   logic 	r_req_l1d_l, n_req_l1d_l;
   logic 	r_dn_l1i, n_dn_l1i;
   logic 	r_dn_l1d, n_dn_l1d;
   wire 	w_l2_flush_complete;
   assign in_flush_mode = r_flush;

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_flush_state <= FLUSH_IDLE;
	     r_flush <= 1'b0;
	     r_flush_l2 <= 1'b0;
	     r_req_l1i_l <= 1'b0;
	     r_req_l1d_l <= 1'b0;
	     r_dn_l1i <= 1'b0;
	     r_dn_l1d <= 1'b0;
	  end
	else
	  begin
	     r_flush_state <= n_flush_state;
	     r_flush <= n_flush;
	     r_flush_l2 <= n_flush_l2;
	     r_req_l1i_l <= n_req_l1i_l;
	     r_req_l1d_l <= n_req_l1d_l;
	     r_dn_l1i <= n_dn_l1i;
	     r_dn_l1d <= n_dn_l1d;
	  end
     end // always_ff@ (posedge clk)

   always_comb
     begin
	n_flush_state = r_flush_state;
	n_flush = r_flush;
	n_flush_l2 = 1'b0;
	n_req_l1i_l = r_req_l1i_l | flush_req_l1i;
	n_req_l1d_l = r_req_l1d_l | flush_req_l1d;
	n_dn_l1i = r_dn_l1i | l1i_flush_complete;
	n_dn_l1d = r_dn_l1d | l1d_flush_complete;
	case(r_flush_state)
	  FLUSH_IDLE:
	    begin
	       /* stale completes from a prior sequence must not pre-satisfy this one */
	       n_dn_l1i = 1'b0;
	       n_dn_l1d = 1'b0;
	       if(n_req_l1i_l && n_req_l1d_l)
		 begin
		    n_flush_state = WAIT_FOR_L1D_L1I;
		    n_flush = 1'b1;
		 end
	       else if(n_req_l1i_l && !n_req_l1d_l)
		 begin
		    n_flush_state = GOT_L1D;
		    n_flush = 1'b1;
		 end
	       else if(!n_req_l1i_l && n_req_l1d_l)
		 begin
		    n_flush_state = GOT_L1I;
		    n_flush = 1'b1;
		 end
	    end
	  WAIT_FOR_L1D_L1I:
	    begin
	       if(n_dn_l1d && !n_dn_l1i)
		 begin
		    n_flush_state = GOT_L1D;
		 end
	       else if(!n_dn_l1d && n_dn_l1i)
		 begin
		    n_flush_state = GOT_L1I;
		 end
	       else if(n_dn_l1d && n_dn_l1i)
		 begin
		    n_flush_state = FLUSH_L2;
		    n_flush_l2 = 1'b1;
		 end
	    end
	  GOT_L1D:
	    begin
	       if(n_dn_l1i)
		 begin
		    if(r_req_l1d_l)
		      begin
			 /* both were requested : the L1D finished first */
			 n_flush_state = FLUSH_L2;
			 n_flush_l2 = 1'b1;
		      end
		    else
		      begin
			 n_flush = 1'b0;
			 n_flush_state = FLUSH_IDLE;
			 n_req_l1i_l = 1'b0;
			 n_req_l1d_l = 1'b0;
			 n_dn_l1i = 1'b0;
			 n_dn_l1d = 1'b0;
		      end
		 end
	    end
	  GOT_L1I:
	    begin
	       if(n_dn_l1d)
		 begin
		    n_flush_state = FLUSH_L2;
		    n_flush_l2 = 1'b1;
		 end
	    end
	  FLUSH_L2:
	    begin
	       if(w_l2_flush_complete)
		 begin
		    n_flush = 1'b0;
		    n_flush_state = FLUSH_IDLE;
		    n_req_l1i_l = 1'b0;
		    n_req_l1d_l = 1'b0;
		    n_dn_l1i = 1'b0;
		    n_dn_l1d = 1'b0;
		 end
	    end
	  default:
	    begin
	    end
	endcase // case (r_flush_state)
     end // always_comb
`else
   typedef enum logic [2:0] {
			     FLUSH_IDLE = 'd0,
			     WAIT_FOR_L1D_L1I = 'd1,
			     GOT_L1D = 'd2,
			     GOT_L1I = 'd3,
			     FLUSH_L2 = 'd4
   } flush_state_t;
   flush_state_t n_flush_state, r_flush_state;
   logic 	r_flush, n_flush;
   logic 	r_flush_l2, n_flush_l2;
   wire 	w_l2_flush_complete;
   assign in_flush_mode = r_flush;


 
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_flush_state <= FLUSH_IDLE;
	     r_flush <= 1'b0;
	     r_flush_l2 <= 1'b0;
	  end
	else
	  begin
	     r_flush_state <= n_flush_state;
	     r_flush <= n_flush;
	     r_flush_l2 <= n_flush_l2;
	  end
     end // always_ff@ (posedge clk)

   always_comb
     begin
	n_flush_state = r_flush_state;
	n_flush = r_flush;
	n_flush_l2 = 1'b0;
	
	case(r_flush_state)
	  FLUSH_IDLE:
	    begin
	       if(flush_req_l1i && flush_req_l1d)
		 begin
		    n_flush_state = WAIT_FOR_L1D_L1I;
		    n_flush = 1'b1;
		 end
	       else if(flush_req_l1i && !flush_req_l1d)
		 begin
		    n_flush_state = GOT_L1D;
		    n_flush = 1'b1;
		 end
	       else if(!flush_req_l1i && flush_req_l1d)
		 begin
		    n_flush_state = GOT_L1I;
		    n_flush = 1'b1;
		 end
	    end
	  WAIT_FOR_L1D_L1I:
	    begin
	       if(l1d_flush_complete && !l1i_flush_complete)
		 begin
		    n_flush_state = GOT_L1D;		    
		 end
	       else if(!l1d_flush_complete && l1i_flush_complete)
		 begin
		    n_flush_state = GOT_L1I;
		 end
	       else if(l1d_flush_complete && l1i_flush_complete)
		 begin
		    $display("flush l2");
		    n_flush_state = FLUSH_L2;
		    n_flush_l2 = 1'b1;
		 end
	    end
	  GOT_L1D:
	    begin
	       if(l1i_flush_complete)
		 begin
		    $display("flush l2");
		    n_flush_state = FLUSH_L2;
		    n_flush_l2 = 1'b1;
		 end
	    end
	  GOT_L1I:
	    begin
	       if(l1d_flush_complete)
		 begin
		    $display("flush l2");
		    n_flush_state = FLUSH_L2;
		    n_flush_l2 = 1'b1;
		 end
	    end
	  FLUSH_L2:
	    begin
	       if(w_l2_flush_complete)
		 begin
		    $display("L2 FLUSH COMPLETE");
		    n_flush = 1'b0;
		    n_flush_state = FLUSH_IDLE;
		 end
	    end
	  default:
	    begin
	    end
	endcase // case (r_flush_state)
     end // always_comb
`endif // R9999_MEM
   

   wire 	l1d_mem_rsp_valid, l1i_mem_rsp_valid;
   
   
   logic 				  l1d_mem_req_ack;
   logic 				  l1d_mem_req_valid;
   logic				  l1d_mem_req_uc;

   l1d_req_t l1d_mem_req;

   wire [`LG_MRQ_ENTRIES:0] 		  w_l1d_mem_rsp_tag;
   wire					  w_l1d_mem_rsp_writeback;
   wire [`PA_WIDTH-1:0] 		  w_l1d_mem_rsp_addr;
   
   logic 				  l1i_mem_req_valid;
   logic [(`PA_WIDTH-1):0] 		  l1i_mem_req_addr;
   logic [4:0] 				  l1i_mem_req_opcode;


   logic 				  insn_valid,insn_valid2;
   logic 				  insn_ack, insn_ack2;
   insn_fetch_t insn, insn2;

   wire w_l1_mem_req_ack;
   
   wire [127:0] w_l1_mem_load_data;
   wire		w_mode64, w_paging_active;
   wire [1:0]	w_priv;
   wire [63:0]	w_page_table_root;
   assign priv = w_priv;
   
   wire				    w_mmu_req_valid;
   wire				    w_mmu_req_store;
   wire [`PA_WIDTH-1:0]		    w_mmu_req_addr;
   wire [63:0]			    w_mmu_req_data;
   wire [63:0]			    w_mmu_rsp_data;
   wire [127:0]			    w_mmu_rsp_cacheline;
   
   wire				    w_mmu_rsp_valid;
   wire 			    w_mmu_gnt_l1i, 
				    w_mmu_gnt_l1d;
   
   wire [63:0]			    w_l1d_page_walk_req_va;
   wire				    w_l1d_page_walk_req_valid;

   wire				    w_page_fault;
   wire	w_l1d_rsp_valid;
   wire	w_l1i_rsp_valid;

   wire	w_mem_mark_valid, w_mem_mark_accessed, w_mem_mark_dirty;
   wire [63:0] w_mem_mark_addr;
   wire	       w_mem_mark_rsp_valid;
   
   
   page_walk_rsp_t page_walk_rsp;
   
   wire	       w_restart_complete;
   wire	       w_l2_l1d_rdy;
   
   logic	drain_ds_complete;
   logic [(1<<`LG_ROB_ENTRIES)-1:0] dead_rob_mask;
   
   assign page_table_root = w_page_table_root;
   assign paging_active = w_paging_active;
   
   wire		w_clear_tlb;
   ev6_itb_ctl_t w_itb_ctl;   /* core (exec) -> l1i ev6_ixlate */

   wire 	w_l2_probe_val, w_l2_probe_ack;
   wire [(`PA_WIDTH-1):0] w_l2_probe_addr;
   
   wire [63:0]		 w_l1i_tlb_accesses,
			 w_l1i_tlb_hits, 
			 w_l1d_tlb_accesses, 
			 w_l1d_tlb_hits;

   assign l1i_tlb_accesses = w_l1i_tlb_accesses;
   assign l1i_tlb_hits = w_l1i_tlb_hits;   
   assign l1d_tlb_accesses = w_l1d_tlb_accesses;
   assign l1d_tlb_hits = w_l1d_tlb_hits;   
   
   
   counters_t t_counters;
   always_comb
     begin
	t_counters.itlb_hits = w_l1i_tlb_hits;
	t_counters.itlb_accesses = w_l1i_tlb_accesses;
	t_counters.dtlb_hits = w_l1d_tlb_hits;
	t_counters.dtlb_accesses = w_l1d_tlb_accesses;
	t_counters.l1d_hits = l1d_cache_hits;
	t_counters.l1d_accesses = l1d_cache_accesses;
	t_counters.l1i_hits = l1i_cache_hits;
	t_counters.l1i_accesses = l1i_cache_accesses;
	t_counters.l2_hits = l2_cache_hits;
	t_counters.l2_accesses = l2_cache_accesses;
     end


   typedef struct packed {
      logic [`PA_WIDTH-1:0] addr;
      logic [`LG_L2_REQ_TAGS-1:0] tag;
      logic [(1 << (`LG_L2_CL_LEN+3)) - 1:0] data;
      logic [4:0]			     opcode;
      logic [15:0]			     mask;
   } mem_fifo_t;
   
   
   
   wire 			w_mem_req_valid;
   wire [`PA_WIDTH-1:0]		w_mem_req_addr;
   wire [`LG_L2_REQ_TAGS-1:0]	w_mem_req_tag;
   wire [(1 << (`LG_L2_CL_LEN+3)) - 1:0] w_mem_req_store_data;
   wire [4:0]				  w_mem_req_opcode;
   wire [15:0]				  w_mem_req_mask;



   localparam				  LG_REQ_Q_SZ = `LG_L2_REQ_TAGS;
  
   mem_fifo_t mem_fifo[((1<<(LG_REQ_Q_SZ+1))-1):0];
   mem_fifo_t t_mem_fifo;
   
   logic [LG_REQ_Q_SZ+1:0] r_mem_head_ptr, n_mem_head_ptr;
   logic [LG_REQ_Q_SZ+1:0] r_mem_tail_ptr, n_mem_tail_ptr;
   
   wire [LG_REQ_Q_SZ:0] w_mem_head_ptr = r_mem_head_ptr[LG_REQ_Q_SZ:0];
   wire [LG_REQ_Q_SZ:0] w_mem_tail_ptr = r_mem_tail_ptr[LG_REQ_Q_SZ:0];
   
   wire			      w_mem_empty = r_mem_head_ptr == r_mem_tail_ptr;
   wire			      w_mem_full = (r_mem_head_ptr != r_mem_tail_ptr) &
			      (r_mem_head_ptr[LG_REQ_Q_SZ:0] == r_mem_tail_ptr[LG_REQ_Q_SZ:0]);

   logic [LG_REQ_Q_SZ:0]  r_inflight,n_inflight;
   always_ff@(posedge clk)
     begin
	r_inflight <= reset ? 'd0 : n_inflight;
     end
   always_comb
     begin
	n_inflight = r_inflight;
	if(w_mem_req_valid & !mem_rsp_valid)
	  begin
	     n_inflight = r_inflight + 'd1;
	  end
	else if(!w_mem_req_valid & mem_rsp_valid)
	  begin
	     n_inflight = r_inflight - 'd1;
	  end
     end // always_comb

   
   always_comb
     begin
	t_mem_fifo.addr = w_mem_req_addr;
	t_mem_fifo.tag = w_mem_req_tag;
	t_mem_fifo.data = w_mem_req_store_data;
	t_mem_fifo.opcode = w_mem_req_opcode;
	t_mem_fifo.mask = w_mem_req_mask;
	
	n_mem_tail_ptr = r_mem_tail_ptr;
	n_mem_head_ptr = r_mem_head_ptr;

	if(w_mem_req_valid)
	  begin
	     n_mem_tail_ptr = r_mem_tail_ptr + 'd1;
	  end
	if(mem_req_gnt)
	  begin
	     n_mem_head_ptr = r_mem_head_ptr + 'd1;
	  end
     end

   
   always_ff@(posedge clk)
     begin
	r_mem_tail_ptr <= reset ? 'd0 : n_mem_tail_ptr;
	r_mem_head_ptr <= reset ? 'd0 : n_mem_head_ptr;
	if(w_mem_req_valid)
	  begin
	     //$display("pushing address %x, tag %d",
	     //t_mem_fifo.addr,
	     //t_mem_fifo.tag);
	     mem_fifo[w_mem_tail_ptr] <= t_mem_fifo;
	  end
     end
   
   assign got_bad_addr = 1'b0;

   assign mem_req_valid = (w_mem_empty==1'b0);
   assign mem_req_addr = mem_fifo[w_mem_head_ptr].addr;
   assign mem_req_tag = mem_fifo[w_mem_head_ptr].tag;
   assign mem_req_store_data = mem_fifo[w_mem_head_ptr].data;
   assign mem_req_opcode = mem_fifo[w_mem_head_ptr].opcode;
   assign mem_req_mask = mem_fifo[w_mem_head_ptr].mask;
   
   wire w_l2_empty;
   
      
`ifdef R9999_MEM
   /* ---- r9999 memory system (PALCODE.md 2e) : L1D / L1I -> L2 arbiter ----
    * IDLE / GNT_L1D / GNT_L1I round robin; requests latched sticky; the L1D
    * passes straight through in the grant cycle (r9999 core_l1d_l1i.sv) */
   typedef enum logic [1:0] {
      ARB_IDLE = 'd0,
      GNT_L1D = 'd1,
      GNT_L1I = 'd2
   } arb_state_t;
   arb_state_t r_arb_state, n_arb_state;
   logic r_l1d_req, n_l1d_req;
   logic r_l1i_req, n_l1i_req;
   logic r_last_gnt, n_last_gnt;
   logic r_req, n_req;
   logic [`PA_WIDTH-1:0] t_l2_req_addr;
   logic [5:0] t_l2_req_opcode;
   logic t_l2_req_cacheable;
   logic [15:0] t_l2_req_mask;
   logic t_l2_passthru;
   logic l1d_mem_rsp_valid_t, l1i_mem_rsp_valid_t;
   assign l1d_mem_rsp_valid = l1d_mem_rsp_valid_t;
   assign l1i_mem_rsp_valid = l1i_mem_rsp_valid_t;
   wire w_l1_mem_rsp_valid, w_l1_mem_rsp_bad;
   wire [`L1D_N_COLOUR-1:0] w_l1d_mem_req_colour;
   wire [127:0] w_l1d_mem_req_store_data;
   wire [5:0] w_l1d_mem_req_opcode;
   wire w_l1d_mem_req_cacheable;
   wire [15:0] w_l1d_mem_req_mask;
   wire [`PA_WIDTH-1:0] w_l1d_mem_req_addr;
   wire w_probe_req, w_probe_ack, w_probe_dirty;
   wire [`PA_WIDTH-1:0] w_probe_addr;
   wire [`L1D_N_COLOUR-1:0] w_probe_colour;
   wire [127:0] w_probe_data;
   wire [3:0] w_l2_state, w_l2_rsp_state;
   assign l2_state = {1'b0, w_l2_state};

   always_comb
     begin
	n_arb_state = r_arb_state;
	n_last_gnt = r_last_gnt;
	n_l1i_req = r_l1i_req || l1i_mem_req_valid;
	n_l1d_req = r_l1d_req || l1d_mem_req_valid;
	n_req = r_req;
	t_l2_req_addr = (r_arb_state == GNT_L1I) ? l1i_mem_req_addr : w_l1d_mem_req_addr;
	t_l2_req_opcode = (r_arb_state == GNT_L1I) ? {1'b0, l1i_mem_req_opcode} : w_l1d_mem_req_opcode;
	t_l2_req_cacheable = (r_arb_state == GNT_L1I) ? 1'b1 : w_l1d_mem_req_cacheable;
	t_l2_req_mask = (r_arb_state == GNT_L1I) ? 16'hffff : w_l1d_mem_req_mask;
	l1d_mem_rsp_valid_t = 1'b0;
	l1i_mem_rsp_valid_t = 1'b0;
	case(r_arb_state)
	  ARB_IDLE:
	    begin
	       if(n_l1d_req && !n_l1i_req)
		 begin
		    n_arb_state = GNT_L1D;
		    n_req = 1'b1;
		 end
	       else if(!n_l1d_req && n_l1i_req)
		 begin
		    n_arb_state = GNT_L1I;
		    n_req = 1'b1;
		 end
	       else if(n_l1d_req && n_l1i_req)
		 begin
		    n_arb_state = r_last_gnt ? GNT_L1D : GNT_L1I;
		    n_req = 1'b1;
		 end
	    end
	  GNT_L1D:
	    begin
	       n_last_gnt = 1'b0;
	       n_l1d_req = 1'b0;
	       if(w_l1_mem_req_ack)
		 begin
		    n_req = 1'b0;
		 end
	       if(w_l1_mem_rsp_valid)
		 begin
		    n_req = 1'b0;
		    n_arb_state = ARB_IDLE;
		    l1d_mem_rsp_valid_t = 1'b1;
		 end
	    end
	  GNT_L1I:
	    begin
	       n_last_gnt = 1'b1;
	       n_l1i_req = 1'b0;
	       if(w_l1_mem_req_ack)
		 begin
		    n_req = 1'b0;
		 end
	       if(w_l1_mem_rsp_valid)
		 begin
		    n_req = 1'b0;
		    n_arb_state = ARB_IDLE;
		    l1i_mem_rsp_valid_t = 1'b1;
		 end
	    end
	  default:
	    begin
	    end
	endcase // case (r_arb_state)
	t_l2_passthru = (r_arb_state == ARB_IDLE) && (n_arb_state == GNT_L1D);
     end // always_comb

   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_arb_state <= ARB_IDLE;
	     r_last_gnt <= 1'b0;
	     r_l1d_req <= 1'b0;
	     r_l1i_req <= 1'b0;
	     r_req <= 1'b0;
	  end
	else
	  begin
	     r_arb_state <= n_arb_state;
	     r_last_gnt <= n_last_gnt;
	     r_l1d_req <= n_l1d_req;
	     r_l1i_req <= n_l1i_req;
	     r_req <= n_req;
	  end
     end // always_ff@ (posedge clk)

   /* L2 memory side : r9999's L2 holds ONE request (valid until its answer);
    * the harness port below is a tagged FIFO.  push each held request once,
    * hand the answer back, and ignore the valid for a cycle after the answer
    * while the L2 drops it */
   wire w_l2_mem_req_valid;
   wire [`PA_WIDTH-1:0] w_l2_mem_req_addr;
   wire [127:0] w_l2_mem_req_store_data;
   wire [4:0] w_l2_mem_req_opcode;
   wire [15:0] w_l2_mem_req_mask;
   wire w_l2_mem_req_uncached;
   logic r_l2_mem_pend, r_l2_mem_cool;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_l2_mem_pend <= 1'b0;
	     r_l2_mem_cool <= 1'b0;
	  end
	else
	  begin
	     r_l2_mem_pend <= (r_l2_mem_pend & !mem_rsp_valid) | w_mem_req_valid;
	     r_l2_mem_cool <= mem_rsp_valid;
	  end
     end // always_ff@ (posedge clk)
   assign w_mem_req_valid = w_l2_mem_req_valid & !r_l2_mem_pend & !r_l2_mem_cool;
   assign w_mem_req_addr = w_l2_mem_req_addr;
   assign w_mem_req_tag = 'd0;
   assign w_mem_req_store_data = w_l2_mem_req_store_data;
   assign w_mem_req_opcode = w_l2_mem_req_opcode;
   assign w_mem_req_mask = w_l2_mem_req_mask;
   assign w_l2_empty = 1'b1;

   l2 l2cache (
	       .clk(clk),
	       .reset(reset),
	       .state(w_l2_state),
	       .rsp_state(w_l2_rsp_state),
	       /* the L2 starts its own flush walk off these pulses too */
	       .l1i_flush_req(flush_req_l1i),
	       .l1d_flush_req(flush_req_l1d),
	       .l1i_flush_complete(l1i_flush_complete),
	       .l1d_flush_complete(l1d_flush_complete),
	       .flush_complete(w_l2_flush_complete),
	       .l1_mem_req_valid(r_req | t_l2_passthru),
	       .l1_mem_req_ack(w_l1_mem_req_ack),
	       .l1_mem_req_addr(t_l2_req_addr),
	       .l1_mem_req_cacheable(t_l2_req_cacheable),
	       .l1_mem_req_mask(t_l2_req_mask),
	       .l1_mem_req_store_data(w_l1d_mem_req_store_data),
	       .l1_mem_req_opcode(t_l2_req_opcode),
	       .l1_mem_req_from_d(r_arb_state != GNT_L1I),
	       .l1_mem_req_colour((r_arb_state != GNT_L1I) ? w_l1d_mem_req_colour : '0),
	       .l1_mem_rsp_valid(w_l1_mem_rsp_valid),
	       .l1_mem_rsp_bad(w_l1_mem_rsp_bad),
	       .l1_mem_load_data(w_l1_mem_load_data),
	       .mem_req_ack(1'b0),
	       .mem_req_valid(w_l2_mem_req_valid),
	       .mem_req_addr(w_l2_mem_req_addr),
	       .mem_req_store_data(w_l2_mem_req_store_data),
	       .mem_req_opcode(w_l2_mem_req_opcode),
	       .mem_req_mask(w_l2_mem_req_mask),
	       .mem_req_uncached(w_l2_mem_req_uncached),
	       .mem_rsp_valid(mem_rsp_valid),
	       .mem_rsp_bad(1'b0),
	       .mem_rsp_load_data(mem_rsp_load_data),
	       .cache_hits(l2_cache_hits),
	       .cache_accesses(l2_cache_accesses),
	       .snoop_req_valid(1'b0),
	       .snoop_req_addr('d0),
	       .snoop_req_ack(),
	       .snoop_req_wbinv(1'b0),
	       .snoop_done(),
	       .probe_req(w_probe_req),
	       .probe_addr(w_probe_addr),
	       .probe_colour(w_probe_colour),
	       .probe_ack(w_probe_ack),
	       .probe_dirty(w_probe_dirty),
	       .probe_data(w_probe_data)
	       );
`else
   assign w_mem_req_mask = 16'hffff;
   l2_2way l2cache (
	       .clk(clk),
	       .reset(reset),
	       .paging_active(w_paging_active),		    
	       .l2_state(l2_state),
	       .l2_probe_val(w_l2_probe_val),
	       .l2_probe_addr(w_l2_probe_addr),
	       .l2_probe_ack(w_l2_probe_ack),
	       .ext_probe_addr(32'h0),
	       .ext_probe_val(1'b0),
	       .ext_probe_ack(),
	       .l1d_rdy(w_l2_l1d_rdy),
	       .l1d_req_valid(l1d_mem_req_valid),
	       .l1d_req(l1d_mem_req),
	       .l1i_req(l1i_mem_req_valid),
	       .l1i_addr(l1i_mem_req_addr),

	       .l1d_rsp_valid(l1d_mem_rsp_valid),
	       .l1d_rsp_tag(w_l1d_mem_rsp_tag),
	       .l1d_rsp_writeback(w_l1d_mem_rsp_writeback),	       		    
	       .l1d_rsp_addr(w_l1d_mem_rsp_addr),
	       .l1i_rsp_valid(l1i_mem_rsp_valid),

	       .l1i_flush_req(flush_req_l1i),
	       .l1d_flush_req(flush_req_l1d),
	       .wb_no_inv(wb_no_inv),
	       .l1i_flush_complete(l1i_flush_complete),
	       .l1d_flush_complete(l1d_flush_complete),
	       
	       .flush_complete(w_l2_flush_complete),
	       
	       .l1_mem_req_ack(w_l1_mem_req_ack),
	       .l1_mem_load_data(w_l1_mem_load_data),
	       
	       .mem_req_valid(w_mem_req_valid),
	       .mem_req_addr(w_mem_req_addr),
	       .mem_req_tag(w_mem_req_tag),
	       .mem_req_store_data(w_mem_req_store_data),
	       .mem_req_opcode(w_mem_req_opcode),

	       .mem_rsp_valid(mem_rsp_valid),
	       .mem_rsp_tag(mem_rsp_tag),
	       .mem_rsp_load_data(mem_rsp_load_data),
		    
	       .mmu_req_valid(w_mmu_req_valid),
	       .mmu_req_addr(w_mmu_req_addr),
	       .mmu_req_data(w_mmu_req_data),
	       .mmu_req_store(w_mmu_req_store),
	       .mmu_rsp_valid(w_mmu_rsp_valid),
	       .mmu_rsp_data(w_mmu_rsp_data),
	       .mmu_rsp_cacheline(w_mmu_rsp_cacheline),
		    
	       .mem_mark_valid(w_mem_mark_valid),
	       .mem_mark_accessed(w_mem_mark_accessed),
	       .mem_mark_dirty(w_mem_mark_dirty),
	       .mem_mark_addr(w_mem_mark_addr),
	       .mem_mark_rsp_valid(w_mem_mark_rsp_valid),
	       
	       .cache_accesses(l2_cache_accesses),
	       .cache_hits(l2_cache_hits),
	       .l2_empty(w_l2_empty)
	       );
`endif // R9999_MEM
   



   
`ifdef R9999_MEM
   /* r9999 L1D (PALCODE.md 2e) : store buffer at the exec LSU's slots, block /
    * wake / st_done back to the LSU, back-invalidate probes from the L2 */
   l1d dcache (
	       .clk(clk),
	       .reset(reset),
	       .state(l1d_state),
	       .head_of_rob_ptr(w_head_of_rob_ptr),
	       .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	       .clr_link_reg(w_clr_link_reg),
	       .memq_empty(memq_empty),
	       .dbg_rob_inflight(),
	       .drain_ds_complete(drain_ds_complete),
	       .dead_rob_mask(dead_rob_mask),
	       .flush_req(flush_req_l1d),
	       .flush_complete(l1d_flush_complete),
	       .flush_cl_req(flush_cl_req),
	       .flush_cl_addr(flush_cl_addr),
	       .flush_cl_inval(1'b1),
	       .probe_req(w_probe_req),
	       .probe_addr(w_probe_addr),
	       .probe_colour(w_probe_colour),
	       .probe_ack(w_probe_ack),
	       .probe_dirty(w_probe_dirty),
	       .probe_data(w_probe_data),
	       .core_mem_req_valid(core_mem_req_valid),
	       .core_mem_req(core_mem_req),
	       .core_mem_req_ack(core_mem_req_ack),
	       .core_mem_rsp(core_mem_rsp),
	       .core_mem_rsp_valid(core_mem_rsp_valid),
	       .core_mem_blk_valid(w_core_mem_blk_valid),
	       .core_mem_wake_valid(w_core_mem_wake_valid),
	       .core_mem_st_done_valid(w_core_mem_st_done_valid),
	       .core_mem_st_done_idx(w_core_mem_st_done_idx),
	       .lsu_sb(w_lsu_sb),
	       .restart_color(w_restart_color),
	       .mem_color_busy(w_mem_color_busy),
	       .mem_quiet(w_mem_quiet),
	       .mem_req_ack(w_l1_mem_req_ack),
	       .mem_req_valid(l1d_mem_req_valid),
	       .mem_req_addr(w_l1d_mem_req_addr),
	       .mem_req_colour(w_l1d_mem_req_colour),
	       .mem_req_store_data(w_l1d_mem_req_store_data),
	       .mem_req_opcode(w_l1d_mem_req_opcode),
	       .mem_req_cacheable(w_l1d_mem_req_cacheable),
	       .mem_req_mask(w_l1d_mem_req_mask),
	       .mem_rsp_valid(l1d_mem_rsp_valid),
	       .mem_rsp_load_data(w_l1_mem_load_data),
	       .mem_rsp_bad(w_l1_mem_rsp_bad),
	       .cache_accesses(l1d_cache_accesses),
	       .cache_hits(l1d_cache_hits)
	       );
   assign core_store_data_ack = 1'b0;
   assign w_l1d_tlb_hits = 64'd0;
   assign w_l1d_tlb_accesses = 64'd0;
`ifdef VERILATOR
   /* PRESCHK (r9999 core_l1d_l1i.sv, sim only) : every 16K cycles walk the L1D
    * and look each valid line's PA up in the L2.
    *   not in the L2         -> an inclusion violation (unless the L1D has its own
    *                            fill outstanding to that set : a benign transient)
    *   pd clear / wrong pidx -> a presence-tracking bug
    *   the same PA twice     -> a duplicate (alias) copy
    * any count but the transient one is a failure */
   localparam CHK_L1D_SETS = 1 << `LG_L1D_NUM_SETS;
   localparam CHK_L1D_TAG_LSB = ((`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) < `LG_PG_SZ) ?
				(`LG_L1D_CL_LEN + `LG_L1D_NUM_SETS) : `LG_PG_SZ;
   localparam CHK_L2_IDX_STOP = `LG_L2_NUM_SETS + 4;
   localparam CHK_IDX_IN_PG = CHK_L1D_TAG_LSB - `LG_L1D_CL_LEN;   /* set bits below the colour */
   logic [13:0] r_preschk_cnt;
   logic [63:0] r_preschk_bad, r_preschk_incl, r_preschk_lines, r_preschk_infl, r_preschk_dup;
   always_ff@(posedge clk)
     begin
	if(reset)
	  begin
	     r_preschk_cnt <= 'd0;
	     r_preschk_bad <= 'd0;
	     r_preschk_incl <= 'd0;
	     r_preschk_lines <= 'd0;
	     r_preschk_infl <= 'd0;
	     r_preschk_dup <= 'd0;
	  end
	else
	  begin
	     r_preschk_cnt <= r_preschk_cnt + 'd1;
	     if(r_preschk_cnt == 'd0)
	       begin
		  logic [63:0] t_lines, t_bad, t_incl, t_infl, t_dup;
		  int seen[logic [63:0]];
		  t_lines = 'd0;
		  t_bad = 'd0;
		  t_incl = 'd0;
		  t_infl = 'd0;
		  t_dup = 'd0;
		  seen.delete();
		  for(integer i = 0; i < CHK_L1D_SETS; i = i + 1)
		    begin
		       if(dcache.dc_valid.b0.r_ram[i] != 'd0)
			 begin
			    logic [63:0] pa, l2i, l2t;
			    int l2w;
			    pa = ({{(64-$bits(dcache.dc_tag.b0.r_ram[i])){1'b0}}, dcache.dc_tag.b0.r_ram[i]} << CHK_L1D_TAG_LSB)
			       | ((64'(i) << `LG_L1D_CL_LEN) & ((64'd1 << CHK_L1D_TAG_LSB) - 64'd1));
			    l2i = (pa >> 4) & ((64'd1 << `LG_L2_NUM_SETS) - 64'd1);
			    l2t = pa >> CHK_L2_IDX_STOP;
			    t_lines = t_lines + 'd1;
			    if(seen.exists(pa) != 0)
			      begin
				 if((r_preschk_dup + t_dup) < 'd20)
				   begin
				      $display("[PRESCHK] DUPLICATE: pa %x in L1D sets %0d and %0d", pa, seen[pa], i);
				   end
				 t_dup = t_dup + 'd1;
			      end
			    seen[pa] = i;
			    l2w = -1;
			    for(integer k = 0; k < `L2_WAYS; k = k + 1)
			      begin
				 if(l2cache.dbg_valid[k][l2i[`LG_L2_NUM_SETS-1:0]] &&
				    (64'(l2cache.dbg_tag[k][l2i[`LG_L2_NUM_SETS-1:0]]) == l2t))
				   begin
				      l2w = k;
				   end
			      end
			    if(l2w < 0)
			      begin
				 if((dcache.r_state != dcache.ACTIVE) &&
				    (dcache.r_mem_req_idx == i[`LG_L1D_NUM_SETS-1:0]))
				   begin
				      t_infl = t_infl + 'd1;
				   end
				 else
				   begin
				      if((r_preschk_incl + t_incl) < 'd20)
					begin
					   $display("[PRESCHK] NOT-IN-L2: L1D set %0d pa %x | l1d state %0d | l2 state %0d",
						    i, pa, dcache.r_state, l2cache.r_state);
					end
				      t_incl = t_incl + 'd1;
				   end
			      end
			    else if(!l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]][l2cache.N_PIDX] ||
				    (64'(l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]][l2cache.N_PIDX-1:0]) !=
				     ((64'(i) >> CHK_IDX_IN_PG) & ((64'd1 << l2cache.N_PIDX) - 64'd1))))
			      begin
				 if((r_preschk_bad + t_bad) < 'd20)
				   begin
				      $display("[PRESCHK] L1D set %0d pa %x: L2 pres %b (want pd=1 pidx=%0d)",
					       i, pa, l2cache.dbg_pres[l2w][l2i[`LG_L2_NUM_SETS-1:0]],
					       (64'(i) >> CHK_IDX_IN_PG) & ((64'd1 << l2cache.N_PIDX) - 64'd1));
				   end
				 t_bad = t_bad + 'd1;
			      end
			 end
		    end
		  r_preschk_lines <= r_preschk_lines + t_lines;
		  r_preschk_bad <= r_preschk_bad + t_bad;
		  r_preschk_incl <= r_preschk_incl + t_incl;
		  r_preschk_infl <= r_preschk_infl + t_infl;
		  r_preschk_dup <= r_preschk_dup + t_dup;
	       end
	  end
     end // always_ff@ (posedge clk)
   final
     begin
	$display("[PRESCHK] scans: L1D lines checked %0d, tracking errors %0d, not-in-L2 (inclusion) %0d, not-in-L2 behind an own in-flight fill %0d, duplicate copies %0d",
		 r_preschk_lines, r_preschk_bad, r_preschk_incl, r_preschk_infl, r_preschk_dup);
     end
`endif
`else
`ifdef PERFECT_L1_CACHES
   perfect_l1d dcache (
`else
   nu_l1d dcache (
 `endif
	       .clk(clk),
	       .reset(reset),
	       .priv(w_priv),
	       .l2_empty(w_l2_empty),
	       .page_table_root(w_page_table_root),
	       .l2_probe_val(w_l2_probe_val),
	       .l2_probe_addr(w_l2_probe_addr),
	       .l2_probe_ack(w_l2_probe_ack),		 
	       .l1d_state(l1d_state),
	       .restart_complete(w_restart_complete),
	       .restart_valid(restart_valid),
	       .paging_active(w_paging_active),
	       .clear_tlb(w_clear_tlb),
	       .page_walk_req_va(w_l1d_page_walk_req_va),
	       .page_walk_req_valid(w_l1d_page_walk_req_valid),
	       .page_walk_rsp_gnt(w_mmu_gnt_l1d),
	       .page_walk_rsp_valid(w_l1d_rsp_valid),
	       .page_walk_rsp(page_walk_rsp),
		 
	       
	       .head_of_rob_ptr_valid(head_of_rob_ptr_valid),
	       .head_of_rob_ptr(w_head_of_rob_ptr),
	       .retired_rob_ptr_valid(retired_rob_ptr_valid),
	       .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	       .retired_rob_ptr(retired_rob_ptr),
	       .retired_rob_ptr_two(retired_rob_ptr_two),
	       .memq_empty(memq_empty),
	       .drain_ds_complete(drain_ds_complete),
	       .dead_rob_mask(dead_rob_mask),
	       .flush_req(flush_req_l1d),
	       .wb_no_inv(wb_no_inv),		  
	       .flush_cl_req(flush_cl_req),
	       .flush_cl_addr(flush_cl_addr),
	       .flush_complete(l1d_flush_complete),
	       .core_mem_va_req_valid(core_mem_req_valid),
	       .core_mem_va_req(core_mem_req),
	       .core_mem_va_req_ack(core_mem_req_ack),

	       .core_store_data_valid(core_store_data_valid),
	       .core_store_data(core_store_data),
	       .core_store_data_ack(core_store_data_ack),
	       
	       .core_mem_rsp_valid(core_mem_rsp_valid),
	       .core_mem_rsp(core_mem_rsp),
	       .mem_rdy(w_l2_l1d_rdy),
	       .mem_req_valid(l1d_mem_req_valid),
	       .mem_req(l1d_mem_req),
	       .l2_rsp_valid(l1d_mem_rsp_valid),
	       .l2_rsp_load_data(w_l1_mem_load_data),
	       .l2_rsp_tag(w_l1d_mem_rsp_tag),
	       .l2_rsp_addr(w_l1d_mem_rsp_addr),
	       .l2_rsp_writeback(w_l1d_mem_rsp_writeback),
		  
	        .mtimecmp(w_mtimecmp),
		.mtimecmp_val(w_mtimecmp_val),
		 
	       .cache_accesses(l1d_cache_accesses),
	       .cache_hits(l1d_cache_hits),
	       .tlb_hits(w_l1d_tlb_hits),
	       .tlb_accesses(w_l1d_tlb_accesses)
	       );
`endif // R9999_MEM

// `ifdef VERILATOR
//    logic [63:0] r_cycle;
//    always_ff@(posedge clk)
//      begin
// 	r_cycle <= reset ? 'd0 : r_cycle + 'd1;
//      end
//    always_ff@(negedge clk)
//      begin
// 	if(core_mem_req_valid)
// 	  begin
// 	     log_mem_begin( { {(32-`LG_ROB_ENTRIES){1'b0}}, core_mem_req.rob_ptr}, {31'd0, core_mem_req.is_load}, r_cycle, core_mem_req.pc, core_mem_req.addr);
// 	  end
// 	if(core_mem_rsp_valid)
// 	  begin
// 	     log_mem_end({ {(32-`LG_ROB_ENTRIES){1'b0}}, core_mem_rsp.rob_ptr}, r_cycle);
// 	  end
//      end
// `endif
   
   wire [63:0]			    w_l1i_page_walk_req_va;
   wire				    w_l1i_page_walk_req_valid;
   
   logic			    r_l1i_page_walk_rsp_valid;
   logic			    r_l1i_page_walk_rsp_fault;
   logic [63:0]			    r_l1i_page_walk_rsp_pa;
   logic [63:0]			    t_l1i_pa;


   wire				    w_core_mark_dirty_valid;
   wire [63:0]			    w_core_mark_dirty_addr;
   wire				    w_core_mark_dirty_rsp_valid;
	    
      
   
   /* no page walker : the 21264 TBs are refilled by PALcode (ev6_ixlate
    * on the I side; nu_l1d never pages - paging_active is always 0).
    * the old mmu.sv outputs are constant */
   assign w_mmu_req_valid = 1'b0;
   assign w_mmu_req_store = 1'b0;
   assign w_mmu_req_addr = 'd0;
   assign w_mmu_req_data = 64'd0;
   assign page_walk_rsp = '0;
   assign w_l1d_rsp_valid = 1'b0;
   assign w_l1i_rsp_valid = 1'b0;
   assign w_mmu_gnt_l1i = 1'b0;
   assign w_mmu_gnt_l1d = 1'b0;
   assign w_core_mark_dirty_rsp_valid = 1'b0;
   assign w_mem_mark_valid = 1'b0;
   assign w_mem_mark_accessed = 1'b0;
   assign w_mem_mark_dirty = 1'b0;
   assign w_mem_mark_addr = 64'd0;
   assign mmu_state = 4'd0;
   
   
 `ifdef PERFECT_L1_CACHES
   perfect_l1i icache (		       
 `else
   l1i_2way icache(
 `endif
	      .clk(clk),
	      .reset(reset),
	      .l1i_state(l1i_state),
	      .mode64(w_mode64),
	      .priv(w_priv),
	      .page_table_root(w_page_table_root),
	      .paging_active(w_paging_active),
	      .clear_tlb(w_clear_tlb),
	      .itb_ctl(w_itb_ctl),

	      .page_walk_req_va(w_l1i_page_walk_req_va),
	      .page_walk_req_valid(w_l1i_page_walk_req_valid),
	      .page_walk_rsp_valid(w_l1i_rsp_valid),
	      .page_walk_rsp(page_walk_rsp),
	      .flush_req(flush_req_l1i),
	      .wb_no_inv(wb_no_inv),		   
	      .flush_complete(l1i_flush_complete),
	      .restart_pc(restart_pc),
	      .restart_src_pc(restart_src_pc),
	      .restart_src_is_indirect(restart_src_is_indirect),
	      .restart_valid(restart_valid),
	      .restart_ack(restart_ack),
	      .retire_reg_data(retire_reg_data),
	      .retire_reg_valid(retire_reg_valid),	      
	      .branch_pc_valid(t_branch_pc_valid),
              .branch_pc_is_indirect(t_branch_pc_is_indirect),
	      .branch_pc(t_branch_pc),
              .target_pc(t_target_pc),
	      .took_branch(took_branch),
	      .branch_fault(t_branch_fault),
	      .bpu_idx(bpu_idx),
	      .retire_valid(retire_valid),
	      .retired_call(retired_call),
	      .retired_call_ret_addr(retired_call_ret_addr),
	      .retired_ret(retired_ret),
	      .insn(insn),
	      .insn_valid(insn_valid),
	      .insn_ack(insn_ack),
	      .insn_two(insn2),
	      .insn_valid_two(insn_valid2),
	      .insn_ack_two(insn_ack2),
	      .mem_req_valid(l1i_mem_req_valid),
	      .mem_req_addr(l1i_mem_req_addr),
	      .mem_req_opcode(l1i_mem_req_opcode),
	      .mem_rsp_valid(l1i_mem_rsp_valid),
	      .mem_rsp_load_data(w_l1_mem_load_data),
	      .cache_accesses(l1i_cache_accesses),
	      .cache_hits(l1i_cache_hits),
	      .tlb_hits(w_l1i_tlb_hits),
	      .tlb_accesses(w_l1i_tlb_accesses)	      
	      );
   	      
   /* two stages on both sides: the core registers its pick, this side registers
    * the cache counters' pick, then the final select (pmu_sel[4] a cycle late) */
   wire [47:0] w_core_pmu_value;
   logic [47:0] r_cache_pmu, r_pmu_value;
   logic 	r_pmu_sel4;
   assign pmu_value = r_pmu_value;
   always_ff@(posedge clk)
     begin
	r_pmu_sel4 <= pmu_sel[4];
	r_cache_pmu <= (pmu_sel[3:0] == 4'd0) ? l1i_cache_accesses[47:0] :
		       (pmu_sel[3:0] == 4'd1) ? l1i_cache_hits[47:0] :
		       (pmu_sel[3:0] == 4'd2) ? l1d_cache_accesses[47:0] :
		       (pmu_sel[3:0] == 4'd3) ? l1d_cache_hits[47:0] :
		       (pmu_sel[3:0] == 4'd4) ? l2_cache_accesses[47:0] :
		       (pmu_sel[3:0] == 4'd5) ? l2_cache_hits[47:0] : 48'd0;
	r_pmu_value <= r_pmu_sel4 ? r_cache_pmu : w_core_pmu_value;
     end // always_ff

   core cpu (
	     .clk(clk),
	     .reset(reset),
	     .putchar_fifo_out(putchar_fifo_out),
	     .putchar_fifo_empty(putchar_fifo_empty),
	     .putchar_fifo_pop(putchar_fifo_pop),
	     .putchar_fifo_wptr(putchar_fifo_wptr),
	     .putchar_fifo_rptr(putchar_fifo_rptr),
	     .restart_complete(w_restart_complete),
	     .syscall_emu(syscall_emu),
	     .core_state(core_state),
	     .took_exc(took_exc),
	     .took_exc_cause(took_exc_cause),
	     .priv(w_priv),
	     .clear_tlb(w_clear_tlb),
	     .itb_ctl(w_itb_ctl),
	     .paging_active(w_paging_active),
	     .page_table_root(w_page_table_root),
	     .pmu_sel(pmu_sel[3:0]),
	     .pmu_value(w_core_pmu_value),
	     .mode64(w_mode64),
	     .resume(resume),
	     .memq_empty(memq_empty),
	     .l2_empty(w_l2_empty),	     
	     .drain_ds_complete(drain_ds_complete),
	     .dead_rob_mask(dead_rob_mask),	     
	     .head_of_rob_ptr_valid(head_of_rob_ptr_valid),	     
	     .head_of_rob_ptr(w_head_of_rob_ptr),
	     .resume_pc(resume_pc),
	     .ready_for_resume(ready_for_resume),  
	     .flush_req_l1d(flush_req_l1d),
	     .flush_req_l1i(flush_req_l1i),
	     .wb_no_inv(wb_no_inv),
	     .flush_cl_req(flush_cl_req),
	     .flush_cl_addr(flush_cl_addr),	     
	     .l1d_flush_complete(l1d_flush_complete),
	     .l1i_flush_complete(l1i_flush_complete),
	     .l2_flush_complete(w_l2_flush_complete),
	     .insn(insn),
	     .insn_valid(insn_valid),
	     .insn_ack(insn_ack),
	     .insn_two(insn2),
	     .insn_valid_two(insn_valid2),
	     .insn_ack_two(insn_ack2),
	     .branch_pc(t_branch_pc),
             .target_pc(t_target_pc),	     
	     .branch_pc_valid(t_branch_pc_valid),
             .branch_pc_is_indirect(t_branch_pc_is_indirect),	     
	     .branch_fault(t_branch_fault),
	     .took_branch(took_branch),
	     .bpu_idx(bpu_idx),	     
	     .restart_pc(restart_pc),
	     .restart_src_pc(restart_src_pc),
	     .restart_src_is_indirect(restart_src_is_indirect),
	     .restart_valid(restart_valid),
	     .restart_ack(restart_ack),
	     
	     .core_mem_req_ack(core_mem_req_ack),
	     .core_mem_req_valid(core_mem_req_valid),
	     .core_mem_req(core_mem_req),
	     
	     .core_store_data_valid(core_store_data_valid),
	     .core_store_data(core_store_data),
	     .core_store_data_ack(core_store_data_ack),
	     
	     .core_mem_rsp_valid(core_mem_rsp_valid),
	     .core_mem_rsp(core_mem_rsp),
`ifdef R9999_MEM
	     .core_mem_blk_valid(w_core_mem_blk_valid),
	     .core_mem_wake_valid(w_core_mem_wake_valid),
	     .core_mem_st_done_valid(w_core_mem_st_done_valid),
	     .core_mem_st_done_idx(w_core_mem_st_done_idx),
	     .lsu_sb(w_lsu_sb),
	     .restart_color(w_restart_color),
	     .mem_color_busy(w_mem_color_busy),
	     .mem_quiet(w_mem_quiet),
	     .clr_link_reg(w_clr_link_reg),
`endif
	     .alloc_valid(alloc_valid),
	     .alloc_two_valid(alloc_two_valid),
	     .iq_one_valid(iq_one_valid),
	     .iq_none_valid(iq_none_valid),
	     .in_branch_recovery(in_branch_recovery),
	     .retire_reg_ptr(retire_reg_ptr),
	     .retire_reg_data(retire_reg_data),
	     .retire_reg_valid(retire_reg_valid),
	     .retire_reg_two_ptr(retire_reg_two_ptr),
	     .retire_reg_two_data(retire_reg_two_data),
	     .retire_reg_two_valid(retire_reg_two_valid),
	     .retire_valid(retire_valid),
	     .retire_two_valid(retire_two_valid),
	     .retire_pc(retire_pc),
	     .retire_two_pc(retire_two_pc),
	     .rob_empty(rob_empty),
	     .retired_call(retired_call),
	     .retired_call_ret_addr(retired_call_ret_addr),
	     .retired_ret(retired_ret),
	     .retired_rob_ptr_valid(retired_rob_ptr_valid),
	     .retired_rob_ptr_two_valid(retired_rob_ptr_two_valid),
	     .retired_rob_ptr(retired_rob_ptr),
	     .retired_rob_ptr_two(retired_rob_ptr_two),
	     .monitor_ack(monitor_ack),
	     .mtimecmp(w_mtimecmp),
	     .mtimecmp_val(w_mtimecmp_val),
	     .took_irq(took_irq),
	     .got_break(got_break),
	     .got_ud(got_ud),
	     .got_bad_addr(/*got_bad_addr*/),
	     .got_monitor(got_monitor),
	     .inflight(inflight),
	     .epc(epc),
	     .core_mark_dirty_valid(w_core_mark_dirty_valid),
	     .core_mark_dirty_addr(w_core_mark_dirty_addr),
	     .core_mark_dirty_rsp_valid(w_core_mark_dirty_rsp_valid),
	     .counters(t_counters),
	     .pending_irq(pending_irq)
	     );
   

endmodule // core_l1d_l1i


`ifdef FPGA64_32
module core_l1d_l1i(clk, 
		    reset,
		    syscall_emu,
		    core_state,
		    l1i_state,
		    l1d_state,
		    l2_state,		    
		    memq_empty,
		    putchar_fifo_out,
		    putchar_fifo_empty,
		    putchar_fifo_pop,
		    putchar_fifo_wptr,
		    putchar_fifo_rptr,
		    took_exc,
		    paging_active,
		    page_table_root,
		    extern_irq,
		    in_flush_mode,
		    resume,
		    resume_pc,
		    ready_for_resume,
		    
		    mem_req_valid, 
		    mem_req_addr, 
		    mem_req_store_data,
		    mem_req_opcode,
		    mem_rsp_valid,
		    mem_req_gnt,
		    mem_rsp_load_data,
		    mem_req_tag,
		    mem_rsp_tag,
		    alloc_valid,
		    alloc_two_valid,
		    iq_one_valid,
		    iq_none_valid,
		    in_branch_recovery,
		    retire_reg_ptr,
		    retire_reg_data,
		    retire_reg_valid,
		    retire_reg_two_ptr,
		    retire_reg_two_data,
		    retire_reg_two_valid,
		    retire_valid,
		    retire_two_valid,
		    rob_empty,
		    retire_pc,
		    retire_two_pc,
		    branch_pc,
		    branch_pc_valid,		    
		    branch_fault,
		    l1i_cache_accesses,
		    l1i_cache_hits,
		    l1d_cache_accesses,
		    l1d_cache_hits,
		    l2_cache_accesses,
		    l2_cache_hits,
		    monitor_ack,
		    took_irq,
		    got_break,
		    got_ud,
		    got_bad_addr,
		    got_monitor,
		    inflight,
		    epc,
		    restart_ack,
		    priv);

   localparam L1D_CL_LEN = 1 << `LG_L1D_CL_LEN;
   localparam L1D_CL_LEN_BITS = 1 << (`LG_L1D_CL_LEN + 3);
   
   input logic clk;
   input logic reset;
   input logic syscall_emu;
   output logic [4:0] core_state;
   output logic [3:0] l1i_state;
   output logic [3:0] l1d_state;
   output logic [4:0] l2_state;
   output logic       memq_empty;
   output logic [7:0] putchar_fifo_out;
   output logic       putchar_fifo_empty;
   input logic 	      putchar_fifo_pop;
   input logic [3:0]  putchar_fifo_wptr;
   input logic [3:0]  putchar_fifo_rptr;
   
   output logic	took_exc;
   output logic	paging_active;
   output logic	[63:0] page_table_root;
   input logic extern_irq;
   input logic resume;
   input logic [31:0] resume_pc;
   output logic 		in_flush_mode;
   output logic 		ready_for_resume;
   
   output logic [31:0] branch_pc;
   output logic 		 branch_pc_valid;
   output logic 		 branch_fault;

   output logic [63:0] 			l1i_cache_accesses;
   output logic [63:0] 			l1i_cache_hits;
   output logic [63:0] 			l1d_cache_accesses;
   output logic [63:0] 			l1d_cache_hits;
   output logic [63:0] 			l2_cache_accesses;
   output logic [63:0] 			l2_cache_hits;   

   /* mem port */
   output logic 			mem_req_valid;
   output logic [31:0] 		mem_req_addr;
   output logic [(1 << (`LG_L2_CL_LEN+3)) - 1:0] mem_req_store_data;
   output logic [3:0] 				 mem_req_opcode;

   input logic					 mem_req_gnt;
   input logic 					 mem_rsp_valid;
   input logic [(1 << (`LG_L2_CL_LEN+3)) - 1:0]  mem_rsp_load_data;

   output logic [`LG_L2_REQ_TAGS-1:0]		 mem_req_tag;
   input logic [`LG_L2_REQ_TAGS-1:0]		 mem_rsp_tag;
   
   output logic					 alloc_valid;
   output logic					 alloc_two_valid;
   output logic					 iq_one_valid;
   output logic					 iq_none_valid;
   output logic					 in_branch_recovery;
   output logic [4:0]				 retire_reg_ptr;
   output logic [31:0]				 retire_reg_data;
   output logic					 retire_reg_valid;
   output logic [4:0]				 retire_reg_two_ptr;
   output logic [31:0]				 retire_reg_two_data;
   output logic					 retire_reg_two_valid;
   output logic					 retire_valid;
   output logic					 retire_two_valid;
   output logic					 rob_empty;   
   output logic [31:0]				 retire_pc;
   output logic [31:0]				 retire_two_pc;
   input logic					 monitor_ack;
   output logic					 took_irq;
   output logic					 got_break;
   output logic					 got_ud;
   output logic					 got_bad_addr;
   output logic					 got_monitor;
   
   output logic [`LG_ROB_ENTRIES:0]		 inflight;
   output logic [31:0]				 epc;
   output logic 				 restart_ack;
   output logic [1:0]				 priv;
   
   wire [63:0]					 w_resume_pc64 = {32'd0, resume_pc};
   
   wire [63:0]					 w_mem_req_addr64;
   assign mem_req_addr = w_mem_req_addr64[31:0];
   
   wire [63:0]					 w_retire_reg_data64, w_retire_reg_two_data64;
   assign retire_reg_data = w_retire_reg_data64[31:0];
   assign retire_reg_two_data = w_retire_reg_two_data64[31:0];
   
   wire [63:0]					 w_retire_pc64, w_retire_two_pc64;
   assign retire_pc = w_retire_pc64[31:0];
   assign retire_two_pc = w_retire_two_pc64[31:0];
   
   
   wire [63:0]					 w_branch_pc64;
   assign branch_pc = w_branch_pc64[31:0];
   
   wire [63:0]					 w_epc64;
   assign epc = w_epc64[31:0];
   

   
   
   core_l1d_l1i_64 c(
		     .clk(clk),
                     .reset(reset),
		     .syscall_emu(syscall_emu),
		     .core_state(core_state),
		     .l1i_state(l1i_state),
		     .l1d_state(l1d_state),
		     .l2_state(l2_state),
		     .memq_empty(memq_empty),
		     .putchar_fifo_out(putchar_fifo_out),
		     .putchar_fifo_empty(putchar_fifo_empty),
		     .putchar_fifo_pop(putchar_fifo_pop),
		     .putchar_fifo_wptr(putchar_fifo_wptr),
		     .putchar_fifo_rptr(putchar_fifo_rptr),
		     .took_exc(took_exc),
		     .paging_active(paging_active),
		     .page_table_root(page_table_root),
                     .extern_irq(extern_irq),
                     .in_flush_mode(in_flush_mode),
                     .resume(resume),
                     .resume_pc(w_resume_pc64),
                     .ready_for_resume(ready_for_resume),
                     .mem_req_valid(mem_req_valid),
                     .mem_req_addr(w_mem_req_addr64),
                     .mem_req_store_data(mem_req_store_data),
                     .mem_req_opcode(mem_req_opcode),
                     .mem_rsp_valid(mem_rsp_valid),
		     .mem_req_gnt(mem_req_gnt),
                     .mem_rsp_load_data(mem_rsp_load_data),
		     .mem_rsp_tag(mem_rsp_tag),
		     .mem_req_tag(mem_req_tag),
                     .alloc_valid(alloc_valid),
                     .alloc_two_valid(alloc_two_valid),
                     .iq_one_valid(iq_one_valid),
                     .iq_none_valid(iq_none_valid),
                     .in_branch_recovery(in_branch_recovery),
                     .retire_reg_ptr(retire_reg_ptr),
                     .retire_reg_data(w_retire_reg_data64),
                     .retire_reg_valid(retire_reg_valid),
                     .retire_reg_two_ptr(retire_reg_two_ptr),
                     .retire_reg_two_data(w_retire_reg_two_data64),
                     .retire_reg_two_valid(retire_reg_two_valid),
                     .retire_valid(retire_valid),
                     .retire_two_valid(retire_two_valid),
		     .rob_empty(rob_empty),
                     .retire_pc(w_retire_pc64),
                     .retire_two_pc(w_retire_two_pc64),
                     .branch_pc(w_branch_pc64),
                     .branch_pc_valid(branch_pc_valid),		     
                     .branch_fault(branch_fault),
                     .l1i_cache_accesses(l1i_cache_accesses),
                     .l1i_cache_hits(l1i_cache_hits),
                     .l1d_cache_accesses(l1d_cache_accesses),
                     .l1d_cache_hits(l1d_cache_hits),
                     .l2_cache_accesses(l2_cache_accesses),
                     .l2_cache_hits(l2_cache_hits),
		     .l1i_tlb_accesses(),
		     .l1i_tlb_hits(),
		     .l1d_tlb_accesses(),
		     .l1d_tlb_hits(),		     		     
		     .pmu_sel(5'd0),
		     .pmu_value(),
                     .monitor_ack(monitor_ack),
		     .took_irq(took_irq),
                     .got_break(got_break),
                     .got_ud(got_ud),
                     .got_bad_addr(got_bad_addr),
                     .got_monitor(got_monitor),
                     .inflight(inflight),
                     .epc(w_epc64),
		     .restart_ack(restart_ack),
		     .priv(priv),
		     .pending_irq()
		     );

   
endmodule
`endif
