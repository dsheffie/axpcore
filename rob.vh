`ifndef __rob_hdr__
`define __rob_hdr__

`include "machine.vh"


typedef enum logic [4:0] {
   MISALIGNED_FETCH = 'd0,
   FAULT_FETCH = 'd1,
   ILLEGAL_INSTRUCTION = 'd2,			  
   BREAKPOINT = 'd3,
   MISALIGNED_LOAD = 'd4,
   FAULT_LOAD = 'd5,
   MISALIGNED_STORE = 'd6,
   FAULT_STORE = 'd7,
   USER_ECALL = 'd8,
   SUPERVISOR_ECALL = 'd9,
   HYPERVISOR_ECALL = 'd10,
   MACHINE_ECALL = 'd11,
   FETCH_PAGE_FAULT = 'd12,
   LOAD_PAGE_FAULT = 'd13,
/* note - 14 is reserved */			  
   STORE_PAGE_FAULT = 'd15			  
} cause_t;


typedef struct packed {
   logic       faulted;
   logic       has_cause;
   logic [4:0] cause;
   logic       mark_page_dirty;      
   logic [(`M_WIDTH-1):0] target_pc;
   logic		  take_br;
   logic [`M_WIDTH-1:0]	  data;
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
   logic [63:0] 	    alloc_cycle;
   logic [63:0] 	    complete_cycle;
   logic [31:0]		    raw_insn;
   logic [63:0]		    uuid;
`endif
   
} rob_entry_t;


/* banked and not touched except at alloc and retire */
typedef struct packed {
   logic [63:0]	pc;
   logic	is_br;   
   logic	is_ret;
   logic	is_call;
   logic	is_irq;
   logic	valid_dst;
   logic	is_indirect;
   /* first uop of a cracked cmov pair - retires without an
    * architectural retirement event (co-sim sees only the pair's
    * second uop) */
   logic	is_crack_lo;
   logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;
   
   logic [6:0] ldst;   /* arch 0-71 (PALshadow 64-71) */
   logic [(`LG_PRF_ENTRIES-1):0] pdst;
   logic [(`LG_PRF_ENTRIES-1):0] old_pdst;

} mrob_entry_t;


typedef struct packed {
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic 		       complete;
   logic 		       faulted;
   logic [`M_WIDTH-1:0]        restart_pc;
   logic 		       take_br;
   cause_t		       cause;
   logic		       has_cause;
   logic [`M_WIDTH-1:0]        data;
   logic		       rsb_ptr_valid;
   logic [`LG_RET_STACK_ENTRIES-1:0] rsb_ptr;   
} complete_t;

typedef struct packed {
   logic [31:0] insn_bytes;
   logic	page_fault;
   logic	bad_page_permissions;
   logic [(`M_WIDTH-1):0] pc;
   logic [(`M_WIDTH-1):0] pred_target;
   logic 		  pred;
   logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;   
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
`endif
} insn_fetch_t;

`ifndef R9999_MEM
typedef struct packed {
   logic [`M_WIDTH-1:0] addr;
   logic 	is_store;
   logic 	is_load;
   logic	is_atomic;
   logic	is_ll;
   mem_op_t op;
   logic 	spans_cacheline;
   logic 	unaligned;
   logic	has_cause;
   cause_t 	cause;
   logic	uncachable;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] dst_ptr;
   logic 		       dst_valid;
   logic [`M_WIDTH-1:0]        data;
   logic [`M_WIDTH-1:0]        pc;
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
   logic [63:0]		    uuid;   
`endif

`ifdef VERILATOR
   logic [63:0]		    vaddr;
`endif
   logic [3:0] 		    restart_id;   
} mem_req_t;
`endif // !R9999_MEM

typedef struct packed {
   logic       uncachable;
   logic [`PA_WIDTH-1:0] addr;
   logic [`LG_MRQ_ENTRIES:0] tag;
   logic [(1 << (`LG_L1D_CL_LEN + 3))-1:0] data;
   logic [4:0]				   opcode;
} l1d_req_t;


typedef struct packed {
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] src_ptr;
   logic 		       is_sts; /* alpha sts : narrow the data to S memory format */
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
   logic [63:0]		    pc;
`endif
} dq_t;

typedef struct packed {
   logic [`M_WIDTH-1:0]	    data;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
`endif      
} mem_data_t;

`ifndef R9999_MEM
typedef struct packed {
   logic [`M_WIDTH-1:0]	data;
   logic [`M_WIDTH-1:0]	addr;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] dst_ptr;
   logic 		       dst_valid;
   cause_t		       cause;
   logic		       has_cause;
   logic		       mark_page_dirty;
} mem_rsp_t;
`else
/* ---- R9999_MEM: the l1d.sv / l2.sv (r9999 memory system) interface types ---- */

/* LSU block codes: why a simple load could not complete on its port-2 pass.
 * It parks in its LSU entry until its wake condition, then re-issues.
 *   bit 2 clear: cache-owned -- the MQ entry fetches the line / waits out the
 *                store, then the l1d sends a wakeup with the lsu_idx.
 *   bit 2 set:   LSU-owned -- an older store still in the LSU overlaps the load
 *                (blk_st = which ones); the LSU wakes it itself. */
typedef enum logic [2:0] {
   BLK_NONE = 3'd0,
   BLK_MISS = 3'd1,         /* tag miss: the miss queue reloads the line */
   BLK_ST_CONFLICT = 3'd2,  /* same set + byte overlap with a store in the l1d MQ */
   BLK_SB_CONFLICT = 3'd4,  /* overlaps older LSU store(s), cannot forward: wait for them to drain */
   BLK_SB_DATA = 3'd5,      /* would forward, but the youngest overlapping store has no data yet */
   BLK_UNCACHEABLE = 3'd6   /* uncached (PA<43>) and not yet non-speculative:
			     * re-issue once at the ROB head */
} blk_code_t;

/* exec LSU -> l1d store-buffer view.  The LSU owns the stores (allocation, age,
 * retirement, drain); the l1d holds each store's translated PA / mask / data at
 * its LSU slot, where a load's PA is known, and compares loads against it. */
typedef struct packed {
   logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] live;     /* slot holds a plain store */
   logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] epoch;    /* toggles at each slot allocation */
   logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] data_ok;  /* store data has landed in the l1d */
   /* matrix[j*N+k] = slot k is older than slot j (the LSU age matrix) */
   logic [(1<<(2*`LG_MEM_SCHED_ENTRIES))-1:0] matrix;
   logic 				   retired_pending; /* a retired store has not drained */
   logic 				   data_valid;      /* store data write */
   logic [`LG_MEM_SCHED_ENTRIES-1:0] 	   data_idx;
   logic [63:0] 			   data;
} lsu_sb_t;

typedef struct packed {
   logic [(`M_WIDTH-1):0] addr;   /* VA (the l1d translates it) */
   logic 	is_store;
   logic	is_atomic;   /* ldx_l / stx_c: admitted only with the l1d MQ empty */
   mem_op_t op;
   logic 	bad_addr;    /* misaligned (exec's alignment check) */
   /* exec-side cacheability hint: 1 unless exec already knows the op is uncached.
    * The l1d ANDs in the translated PA's alpha_pa_cached (PA<43>); the hint only
    * matters for the admission-time ROB-head gate of non-lsu_hold ops */
   logic	cached;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] dst_ptr;
   logic 		       dst_valid;
   logic [(`M_WIDTH-1):0]      data;
   logic [(`M_WIDTH-1):0]      pc;
   /* simple load (LBU/LHU/LW/LD/LDS/LL/LLD) or plain store: its LSU entry stays
    * until the data returns / it commits, so the l1d may block it instead of
    * replaying it */
   logic 		       lsu_hold;
   logic [`LG_MEM_SCHED_ENTRIES-1:0] lsu_idx;
   /* plain store drain: write the store held at lsu_idx (PA/data from the l1d
    * store buffer); the store has retired, so rob_ptr is stale -- never use it */
   logic 		       commit;
   /* restart color (rv64core restart_id, 1 bit): flips at every restart; a
    * request/response of the other color belongs to a flushed era and is dropped
    * (commits are never dead and are exempt) */
   logic 		       restart_id;
   /* stx_c commit: the lock flag held at its address pass (write only if set) */
   logic 		       sc_ok;
   /* load: plain stores older than it at issue, with their slot epochs */
   logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] lsu_older_st;
   logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] lsu_older_ep;
`ifdef VERILATOR
   logic [(`M_WIDTH-1):0]      uuid;
`endif
} mem_req_t;

typedef struct packed {
   logic [(`M_WIDTH-1):0] data;   /* load data / stx_c status / the faulting VA */
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic [`LG_PRF_ENTRIES-1:0] dst_ptr;
   logic 		       dst_valid;
   logic 		       bad_addr;   /* misaligned access (echo of mem_req_t.bad_addr) */
   /* DTB faults, in priority order -- PLACEHOLDERS, constant 0 until the 21264 DTB
    * stage replaces the identity translation in l1d.sv and drives them */
   logic 		       dtb_miss;   /* no DTB entry: DTBM_SINGLE / DTBM_DOUBLE */
   logic 		       acv;        /* access violation (protection / KSEG / VA sign) */
   logic 		       fo_r;       /* fault-on-read  (load) */
   logic 		       fo_w;       /* fault-on-write (store) */
   logic 		       mchk;       /* uncached load answered with a bus error -> machine check */
   logic 		       lsu_hold;   /* echo of mem_req_t.lsu_hold */
   logic [`LG_MEM_SCHED_ENTRIES-1:0] lsu_idx;
   blk_code_t		       blk;        /* valid with core_mem_blk_valid */
   logic [(1<<`LG_MEM_SCHED_ENTRIES)-1:0] blk_st;  /* BLK_SB_*: the overlapping store slots */
   logic 		       restart_id; /* echo of the request's color */
} mem_rsp_t;
`endif // R9999_MEM

typedef struct packed {
   logic       valid;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
} bob_entry_t;

typedef struct packed {
   logic       fault;
   logic       dirty;
   logic       readable;
   logic       writable;
   logic       executable;
   logic       user;
   logic [63:0] paddr;
   logic [1:0]	pgsize;
} page_walk_rsp_t;

typedef struct packed {
   logic [63:0]	itlb_hits;
   logic [63:0]	itlb_accesses;
   logic [63:0]	dtlb_hits;
   logic [63:0]	dtlb_accesses;
   logic [63:0]	l1d_hits;
   logic [63:0]	l1d_accesses;
   logic [63:0]	l1i_hits;
   logic [63:0]	l1i_accesses;   
   logic [63:0]	l2_hits;
   logic [63:0]	l2_accesses;   
} counters_t;



`endif
