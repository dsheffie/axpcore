`include "machine.vh"
`include "rob.vh"
`include "uop.vh"

/* alpha (EV4 integer subset + BWX, plus CIX bit counts) decoder.
 * drop-in replacement for decode_riscv : same port shape, one uop out.
 *
 * conventions :
 *  - reg-or-lit8 operand B : the literal form clears srcB_valid and
 *    carries the zero-extended literal in rvimm.  exec computes
 *    opB = srcB_valid ? srcB : rvimm, so each alpha instruction is a
 *    single opcode_t for both forms.
 *  - r31 is the zero register : dst_valid = (rc != 31), operates and
 *    loads targeting r31 fold to NOP.  reads of r31 go through the
 *    rename path and return the never-written phys reg 31 (zero).
 *  - branches test one register against zero : srcB_valid = 0.
 *    branch targets are precomputed absolute (pc + 4 + disp*4) and
 *    ride in rvimm, matching the rv64 decoder's convention.
 *  - register-form CMOVxx emits the CMOV_LO marker (cracked into two
 *    uops at dispatch, exactly the rv64 proof-point machinery);
 *    literal-form emits single-uop CMOV_LIT with srcB = old rc.
 *    condition code lives in imm[2:0] :
 *    0=eq 1=ne 2=lt 3=ge 4=le 5=gt 6=lbs 7=lbc */

module decode_alpha(
		    insn,
		    page_fault,
		    bad_page_permissions,
		    irq,
		    pc,
		    insn_pred,
		    bpu_idx,
		    insn_pred_target,
`ifdef ENABLE_CYCLE_ACCOUNTING
		    fetch_cycle,
`endif
		    syscall_emu,
		    pal_en,
		    palmode,
		    shadow_en,
		    hw_ok,
		    cm_kernel,
		    fen,
		    uop);

   input logic [31:0] insn;
   input logic	      page_fault;
   input logic	      bad_page_permissions;
   input logic	      irq;
   input logic [`M_WIDTH-1:0] pc;
   input logic	      insn_pred;
   input logic [`LG_BPU_TBL_SZ-1:0] bpu_idx;

   input logic [`M_WIDTH-1:0]	insn_pred_target;
`ifdef ENABLE_CYCLE_ACCOUNTING
   input logic [63:0]		fetch_cycle;
`endif
   input logic			syscall_emu;
   /* 21264 PAL substrate (PALCODE.md phase 2) :
    *  pal_en    - a PAL image is loaded : CALL_PAL dispatches to PAL,
    *              illegal opcodes vector to OPCDEC
    *  palmode   - executing PALcode
    *  shadow_en - palmode && I_CTL[SDE1] : r4-r7 / r20-r23 name the
    *              PALshadow registers, arch 32-39 (HRM 6.6)
    *  hw_ok     - the hw_* opcodes are legal (palmode, or kernel with
    *              I_CTL[HWE])
    *  cm_kernel - IER_CM[4:3] == kernel (privileged CALL_PAL) */
   input logic			pal_en;
   input logic			palmode;
   input logic			shadow_en;
   input logic			hw_ok;
   input logic			cm_kernel;
   /* FP disabled : a PAL image is loaded and PCTX[FPE] is clear */
   input logic			fen;
   output	uop_t uop;

   /* 6'h01 is an unallocated alpha opcode - park faulted/irq slots
    * there so the case falls through with the default op (CALL_PAL is
    * opcode 0, so forcing 0 like the rv64 decoder would misdecode) */
   wire [5:0]	opc = (page_fault|irq|bad_page_permissions) ? 6'h01 : insn[31:26];

   localparam ZP = (`LG_PRF_ENTRIES-5);
   localparam SP = (`LG_PRF_ENTRIES-6);
   /* PALshadow : with shadow_en, r4-r7 -> arch 32-35 and r20-r23 ->
    * arch 36-39 ; every other register keeps its number */
   function automatic logic [`LG_PRF_ENTRIES-1:0] int_reg(input logic [4:0] r, input logic sh);
      logic t_is_sh;
      t_is_sh = sh & ((r[4:2] == 3'b001) | (r[4:2] == 3'b101));
      int_reg = t_is_sh ? {{SP{1'b0}}, 1'b1, 2'd0, r[4], r[1:0]} : {{ZP{1'b0}}, r};
   endfunction // int_reg
   wire [`LG_PRF_ENTRIES-1:0] ra = int_reg(insn[25:21], shadow_en);
   wire [`LG_PRF_ENTRIES-1:0] rb = int_reg(insn[20:16], shadow_en);
   wire [`LG_PRF_ENTRIES-1:0] rc = int_reg(insn[4:0], shadow_en);
   /* CALL_PAL's linkage register is PALshadow r23 whatever SDE says */
   wire [`LG_PRF_ENTRIES-1:0] w_shadow_r23 = {{SP{1'b0}}, 1'b1, 2'd0, 3'd7};
   wire [7:0]	w_pal_func = insn[7:0];
   /* hw_mfpr of a trap-latched IPR -> HW_MFTL */
   wire 	w_mfpr_trap_latched = (insn[15:8] == 8'h06) | (insn[15:8] == 8'h07) |
				      (insn[15:8] == 8'h0f) | (insn[15:8] == 8'h27) |
				      (insn[15:8] == 8'hc2) | (insn[15:8] == 8'hc3);
   /* the 21264 FP instructions (alpha_interp.cc ev6_is_fp) : FP operate
    * 0x14-0x17, FP loads / stores 0x20-0x27, FP branches 0x31-0x37 except
    * 0x34 (bsr), ftoit / ftois.  the fault / irq slot parks on opcode 0x01.
    * FNOP (cpys f31,f31,f31) takes no FEN trap : ARM A.4.4.1, and Linux
    * >= 6.x runs memmove's fnop padding with FEN clear in early boot */
   wire w_is_fp = !(page_fault | irq | bad_page_permissions) &&
		  (insn != 32'h5fff041f) &&
		  ((insn[31:28] == 4'b0101) ||
		   (insn[31:29] == 3'b100) ||
		   ((insn[31:29] == 3'b110) && (insn[28:26] != 3'b000) && (insn[28:26] != 3'b100)) ||
		   ((insn[31:26] == 6'h1c) && ((insn[11:5] == 7'h70) || (insn[11:5] == 7'h78))));
   /* HRM 6.8.1 : OPCDEC for 0x40-0x7f, > 0xbf, or privileged (< 0x40)
    * outside kernel mode.  the function field is insn[25:0]; only the
    * low 8 bits are architected, the rest must be zero */
   wire		w_pal_func_ok = (insn[25:8] == 18'd0) &
			(w_pal_func[7] ? (w_pal_func[6] == 1'b0) : ((w_pal_func[6] == 1'b0) & cm_kernel));

   wire		w_ra_is_z = (insn[25:21] == 5'd31);
   wire		w_rc_is_z = (insn[4:0] == 5'd31);

   /* fp registers : their own rename space, flagged by fp_srcA_valid /
    * fp_srcB_valid / fp_dst_valid (f31 is the fp zero) */
   wire [`LG_PRF_ENTRIES-1:0] fa = {{ZP{1'b0}}, insn[25:21]};
   wire [`LG_PRF_ENTRIES-1:0] fb = {{ZP{1'b0}}, insn[20:16]};
   wire [`LG_PRF_ENTRIES-1:0] fc = {{ZP{1'b0}}, insn[4:0]};
   /* fp operate : 11-bit function, low 6 bits pick the op, <7:6> the
    * rounding qualifier (0 chopped 1 minus 2 normal 3 dynamic) */
   wire [10:0]	w_ffunc = insn[15:5];
   wire [5:0]	w_ffn = insn[10:5];
   wire [1:0]	w_frq = insn[12:11];

   wire [6:0]	w_func = insn[11:5];
   wire		w_is_lit = insn[12];
   wire [7:0]	w_lit = insn[20:13];
   wire [1:0]	w_hint = insn[15:14];

   localparam PP = (`M_WIDTH-16);
   wire [`M_WIDTH-1:0]	w_disp16 = {{PP{insn[15]}}, insn[15:0]};
   wire [`M_WIDTH-1:0]	w_lit64 = {{(`M_WIDTH-8){1'b0}}, w_lit};
   /* ctpop of the literal, folded at decode.  a plain sum, not 4'($countones()) :
    * sv2v passes the size cast through, and the FPGA IP reads its netlist as Verilog */
   wire [3:0]		w_lit_pop = {3'd0, w_lit[0]} + {3'd0, w_lit[1]} + {3'd0, w_lit[2]} + {3'd0, w_lit[3]} +
			    {3'd0, w_lit[4]} + {3'd0, w_lit[5]} + {3'd0, w_lit[6]} + {3'd0, w_lit[7]};

   logic [`M_WIDTH-1:0]	t_imm;
   wire [`M_WIDTH-1:0]	w_pc_imm;

   /* branch displacement : signed insn count relative to the updated
    * pc, so target = pc + 4 + (sext(disp21) << 2).  the +4 folds into
    * the immediate. */
   always_comb
     begin
	t_imm = {{(`M_WIDTH-23){insn[20]}}, insn[20:0], 2'd0} + 'd4;
     end

   mwidth_add imm_add (.A(pc), .B(t_imm), .Y(w_pc_imm));

   always_comb
     begin
	uop.op = page_fault ? FETCH_PF :
		 bad_page_permissions ? FETCH_NOT_EXEC :
		 (irq ? IRQ : II);
	uop.rsb_ptr = 'd0;
	uop.srcA = 'd0;
	uop.srcB = 'd0;
	uop.dst = 'd0;
	uop.srcA_valid = 1'b0;
	uop.srcB_valid = 1'b0;

	uop.dst_valid = 1'b0;
	uop.fp_srcA_valid = 1'b0;
	uop.fp_srcB_valid = 1'b0;
	uop.fp_dst_valid = 1'b0;

	uop.imm = 16'd0;
	uop.jmp_imm = {(`M_WIDTH-16){1'b0}};
	uop.rvimm = 'd0;

	uop.pc = pc;
	uop.serializing_op = 1'b0;
	uop.must_restart = 1'b0;
	uop.oldest_first = 1'b0;
	uop.rob_ptr = 'd0;
	uop.br_pred = 1'b0;
	uop.is_br = 1'b0;
	uop.bpu_idx = bpu_idx;
	uop.is_mem = 1'b0;
	uop.is_int = 1'b0;
	uop.is_cheap_int = 1'b0;
	uop.is_fp_uq = 1'b0;
	uop.is_fp = w_is_fp;
	uop.fpq = {insn[15:13], insn[4:0]};
	uop.ovf_trap = 1'b0;
	uop.iprw_seq = 3'd0;
	uop.is_store = 1'b0;
`ifdef ENABLE_CYCLE_ACCOUNTING
	uop.fetch_cycle = fetch_cycle;
	uop.raw_insn = insn;
`endif
	case(opc)
	  6'h00: /* call_pal */
	    begin
	       if(pal_en && !(syscall_emu && (insn[25:0] == 26'hb0)))
		 begin
		    /* real dispatch (HRM 6.8.1).  0xb0 stays the co-sim
		     * transport.  exec forms the entry offset from the
		     * function (imm) and the link (next pc | palmode). */
		    if(w_pal_func_ok)
		      begin
			 uop.op = CALL_PAL;
			 uop.dst = w_shadow_r23;
			 uop.dst_valid = 1'b1;
			 uop.imm = {8'd0, w_pal_func};
			 uop.serializing_op = 1'b1;
			 uop.must_restart = 1'b1;
			 uop.is_int = 1'b1;
		      end
		 end
	       else if(syscall_emu && ((insn[25:0] == 26'h83) || (insn[25:0] == 26'hb0)))
		 begin
		    /* 0xb0 is our htif escape : magic-mem args via
		     * tohost, results written back to memory by the
		     * harness - same flow as the rv64 MONITOR.  0x83
		     * (callsys) also maps here for now. */
		    uop.op = MONITOR;
		    uop.serializing_op = 1'b1;
		    uop.must_restart = 1'b1;
		    uop.is_int = 1'b1;
		 end
	       else if(insn[25:0] == 26'h86)
		 begin
		    /* imb */
		    uop.op = FENCEI;
		    uop.serializing_op = 1'b1;
		    uop.must_restart = 1'b1;
		    uop.is_int = 1'b1;
		 end
	    end // case: 6'h00
	  6'h19: /* hw_mfpr (HRM 6.4.4) : Ra <- IPR[insn[15:8]] */
	    begin
	       if(hw_ok)
		 begin
		    /* the trap-latched IPRs (EXC_ADDR, IVA_FORM, EXC_SUM,
		     * MM_STAT, VA, VA_FORM : what the TB-miss handlers read) are
		     * constant for a whole PAL entry -- the hardware writes them
		     * only at a trap, which clears the ROB, and what they derive
		     * from (I_CTL, VA_CTL) only a serializing hw_mtpr writes --
		     * so they are their own uop, read with no ordering */
		    uop.op = w_mfpr_trap_latched ? HW_MFTL : HW_MFPR;
		    uop.dst = ra;
		    uop.dst_valid = !w_ra_is_z;
		    uop.imm = {8'd0, insn[15:8]};
		    /* r9999 oldest_first (8e7080f) : read at the ROB head, no
		     * drain before or restart after.  The IPRs the hardware
		     * writes (VA, MM_STAT, EXC_ADDR, EXC_SUM) change only at a
		     * trap, which clears the ROB; every hw_mtpr is serializing
		     * or a DTB fill ring write, and exec issues an oldest_first
		     * uop only a cycle after the ring has drained, so every
		     * older IPR write is done before this can issue */
		    uop.oldest_first = !w_mfpr_trap_latched;
		    uop.is_int = 1'b1;
		 end
	    end
	  6'h1d: /* hw_mtpr (HRM 6.4.4) : IPR[insn[15:8]] <- Rb (Rb on EV6) */
	    begin
	       if(hw_ok)
		 begin
		    uop.op = HW_MTPR;
		    uop.srcA = rb;
		    uop.srcA_valid = 1'b1;
		    uop.imm = {8'd0, insn[15:8]};
		    if((insn[15:8] == 8'h20) || (insn[15:8] == 8'h21))
		      begin
			 /* DTB_TAG0/PTE0 (the dtb-miss fill) : renamed into exec's
			  * DTB fill ring at execute, committed to the TB in order
			  * at retire (core.sv is_iprw).  nothing reads them back,
			  * and the only other consumer -- a younger D-stream
			  * translation -- waits on uop.iprw_seq in the mem uq */
		      end
		    else if((insn[15:8] == 8'ha0) || (insn[15:8] == 8'ha1))
		      begin
			 /* DTB_TAG1/PTE1 : array 1 is never looked up, so nothing
			  * can observe these writes */
			 uop.op = NOP;
			 uop.srcA_valid = 1'b0;
		      end
		    else
		      begin
			 uop.serializing_op = 1'b1;
			 uop.must_restart = 1'b1;
		      end
		    uop.is_int = 1'b1;
		 end
	    end
	  6'h1b: /* hw_ld (HRM 6.4.1) : type [15:13], len [12] (1 = quad),
		  * 12-bit signed disp.  no alignment traps : imm[15] tells the
		  * AGU to force the address aligned (imm[14] = quad).  no TB
		  * yet, so every type is a plain access; type 001 (physical
		  * load-locked) sets the lock.  011 is reserved */
	    begin
	       if(hw_ok && (insn[15:13] != 3'b011))
		 begin
		    uop.op = (insn[15:13] == 3'b001) ? (insn[12] ? LRD : LRW) : (insn[12] ? LD : LW);
		    uop.dst = ra;
		    uop.dst_valid = !w_ra_is_z;
		    uop.srcA = rb;
		    uop.srcA_valid = 1'b1;
		    uop.rvimm = {{(`M_WIDTH-12){insn[11]}}, insn[11:0]};
		    uop.imm = {1'b1, insn[12], insn[15:13], 11'd0};
		    uop.is_mem = 1'b1;
		    uop.serializing_op = (insn[15:13] == 3'b001);
		 end
	    end
	  6'h1f: /* hw_st (HRM 6.4.2) : same layout; type 001 = physical
		  * store-conditional, the lock flag back in Ra.  000 phys,
		  * 010 virt, 110 virt/alt; the rest are reserved */
	    begin
	       if(hw_ok && ((insn[15:13] == 3'b000) || (insn[15:13] == 3'b001) ||
			    (insn[15:13] == 3'b010) || (insn[15:13] == 3'b110)))
		 begin
		    uop.op = (insn[15:13] == 3'b001) ? (insn[12] ? SCD : SCW) : (insn[12] ? SD : SW);
		    uop.dst = ra;
		    uop.dst_valid = (insn[15:13] == 3'b001) & !w_ra_is_z;
		    uop.srcA = rb;
		    uop.srcA_valid = 1'b1;
		    uop.srcB = ra;
		    uop.srcB_valid = 1'b1;
		    uop.rvimm = {{(`M_WIDTH-12){insn[11]}}, insn[11:0]};
		    uop.imm = {1'b1, insn[12], insn[15:13], 11'd0};
		    uop.is_mem = 1'b1;
		    uop.is_store = (insn[15:13] != 3'b001);
		    uop.serializing_op = (insn[15:13] == 3'b001);
		 end
	    end
	  6'h1e: /* hw_ret (HRM 6.4.3) : pc <- Rb & ~3, palmode <- Rb[0] */
	    begin
	       if(hw_ok)
		 begin
		    uop.op = HW_RET;
		    uop.srcA = rb;
		    uop.srcA_valid = 1'b1;
		    uop.serializing_op = 1'b1;
		    uop.must_restart = 1'b1;
		    uop.is_int = 1'b1;
		 end
	    end
	  6'h08: /* lda */
	    begin
	       uop.op = w_ra_is_z ? NOP : ADDI;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	    end
	  6'h09: /* ldah */
	    begin
	       uop.op = w_ra_is_z ? NOP : ADDI;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = {{(PP-16){insn[15]}}, insn[15:0], 16'd0};
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	    end
	  6'h0a: /* ldbu */
	    begin
	       uop.op = w_ra_is_z ? NOP : LBU;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = !w_ra_is_z;
	    end
	  6'h0b: /* ldq_u */
	    begin
	       uop.op = w_ra_is_z ? NOP : LDQU;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = !w_ra_is_z;
	    end
	  6'h0c: /* ldwu */
	    begin
	       uop.op = w_ra_is_z ? NOP : LHU;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = !w_ra_is_z;
	    end
	  6'h0d: /* stw */
	    begin
	       uop.op = SH;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = ra;
	       uop.srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.is_store = 1'b1;
	    end
	  6'h0e: /* stb */
	    begin
	       uop.op = SB;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = ra;
	       uop.srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.is_store = 1'b1;
	    end
	  6'h0f: /* stq_u */
	    begin
	       uop.op = STQU;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = ra;
	       uop.srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.is_store = 1'b1;
	    end
	  6'h10: /* INTA : add/sub/scaled/compares */
	    begin
	       uop.dst = rc;
	       uop.dst_valid = !w_rc_is_z;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = rb;
	       uop.srcB_valid = !w_is_lit;
	       uop.rvimm = w_lit64;
	       uop.is_int = 1'b1;
`ifdef TWO_SRC_CHEAP
	       uop.is_cheap_int = 1'b1;
`else
	       uop.is_cheap_int = w_is_lit;
`endif
	       case(w_func)
		 7'h00: /* addl */
		   begin
		      uop.op = ADDW;
		   end
		 7'h02: /* s4addl */
		   begin
		      uop.op = S4ADDL;
		   end
		 7'h09: /* subl */
		   begin
		      uop.op = SUBW;
		   end
		 7'h0b: /* s4subl */
		   begin
		      uop.op = S4SUBL;
		   end
		 7'h0f: /* cmpbge */
		   begin
		      uop.op = CMPBGE;
		      uop.is_cheap_int = 1'b0;
		   end
		 7'h12: /* s8addl */
		   begin
		      uop.op = S8ADDL;
		   end
		 7'h1b: /* s8subl */
		   begin
		      uop.op = S8SUBL;
		   end
		 7'h1d: /* cmpult */
		   begin
		      uop.op = SLTU;
		   end
		 7'h20: /* addq */
		   begin
		      uop.op = ADDU;
		   end
		 7'h22: /* s4addq */
		   begin
		      uop.op = SH2ADD;
		   end
		 7'h29: /* subq */
		   begin
		      uop.op = SUBU;
		   end
		 7'h2b: /* s4subq */
		   begin
		      uop.op = S4SUBQ;
		   end
		 7'h2d: /* cmpeq */
		   begin
		      uop.op = CMPEQ;
		   end
		 7'h32: /* s8addq */
		   begin
		      uop.op = SH3ADD;
		   end
		 7'h3b: /* s8subq */
		   begin
		      uop.op = S8SUBQ;
		   end
		 7'h3d: /* cmpule */
		   begin
		      uop.op = CMPULE;
		   end
		 7'h40: /* addl/v */
		   begin
		      uop.op = ADDW;
		      uop.ovf_trap = 1'b1;
		   end
		 7'h49: /* subl/v */
		   begin
		      uop.op = SUBW;
		      uop.ovf_trap = 1'b1;
		   end
		 7'h4d: /* cmplt */
		   begin
		      uop.op = SLT;
		   end
		 7'h60: /* addq/v */
		   begin
		      uop.op = ADDU;
		      uop.ovf_trap = 1'b1;
		   end
		 7'h69: /* subq/v */
		   begin
		      uop.op = SUBU;
		      uop.ovf_trap = 1'b1;
		   end
		 7'h6d: /* cmple */
		   begin
		      uop.op = CMPLE;
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_func)
	       if(w_rc_is_z && (uop.op != II))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		 end
	    end // case: 6'h10
	  6'h11: /* INTL : logic + cmov */
	    begin
	       uop.dst = rc;
	       uop.dst_valid = !w_rc_is_z;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = rb;
	       uop.srcB_valid = !w_is_lit;
	       uop.rvimm = w_lit64;
	       uop.is_int = 1'b1;
`ifdef TWO_SRC_CHEAP
	       uop.is_cheap_int = 1'b1;
`else
	       uop.is_cheap_int = w_is_lit;
`endif
	       case(w_func)
		 7'h00: /* and */
		   begin
		      uop.op = AND;
		   end
		 7'h08: /* bic */
		   begin
		      uop.op = ANDN;
		   end
		 7'h14: /* cmovlbs */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd6;
		   end
		 7'h16: /* cmovlbc */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd7;
		   end
		 7'h20: /* bis */
		   begin
		      uop.op = OR;
		   end
		 7'h24: /* cmoveq */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd0;
		   end
		 7'h26: /* cmovne */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd1;
		   end
		 7'h28: /* ornot */
		   begin
		      uop.op = ORN;
		   end
		 7'h40: /* xor */
		   begin
		      uop.op = XOR;
		   end
		 7'h44: /* cmovlt */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd2;
		   end
		 7'h46: /* cmovge */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd3;
		   end
		 7'h48: /* eqv */
		   begin
		      uop.op = XNOR;
		   end
		 7'h61: /* amask : EV68 set minus MVI = BWX FIX CIX precise-trap prefetch-modify (0x1207) */
		   begin
		      if(w_is_lit)
			begin
			   uop.op = ADDI;
			   uop.srcA = {{ZP{1'b0}}, 5'd31};
			   uop.rvimm = w_lit64 & ~64'h1207;
			end
		      else
			begin
			   uop.op = ANDI;
			   uop.srcA = rb;
			   uop.rvimm = ~64'h1207;
			   uop.srcB_valid = 1'b0;
			end
		   end
		 7'h64: /* cmovle */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd4;
		   end
		 7'h66: /* cmovgt */
		   begin
		      uop.op = w_is_lit ? CMOV_LIT : CMOV_LO;
		      uop.imm = 16'd5;
		   end
		 7'h6c: /* implver : 2 = EV6 family */
		   begin
		      uop.op = ADDI;
		      uop.srcA = {{ZP{1'b0}}, 5'd31};
		      uop.srcA_valid = 1'b1;
		      uop.rvimm = 'd2;
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_func)
	       if((uop.op == CMOV_LIT) || (uop.op == CMOV_LO))
		 begin
		    /* literal form reads the old destination as srcB;
		     * register form is the crack marker (dispatch
		     * rewrites srcB), never cheap */
		    uop.is_cheap_int = 1'b0;
		    if(uop.op == CMOV_LIT)
		      begin
			 uop.srcB = rc;
			 uop.srcB_valid = 1'b1;
		      end
		 end
	       if(w_rc_is_z && (uop.op != II))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		 end
	    end // case: 6'h11
	  6'h12: /* INTS : shifts + byte zapper */
	    begin
	       uop.dst = rc;
	       uop.dst_valid = !w_rc_is_z;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = rb;
	       uop.srcB_valid = !w_is_lit;
	       uop.rvimm = w_lit64;
	       uop.is_int = 1'b1;
	       case(w_func)
		 7'h02: /* mskbl */
		   begin
		      uop.op = MSKBL;
		   end
		 7'h06: /* extbl */
		   begin
		      uop.op = EXTBL;
		   end
		 7'h0b: /* insbl */
		   begin
		      uop.op = INSBL;
		   end
		 7'h12: /* mskwl */
		   begin
		      uop.op = MSKWL;
		   end
		 7'h16: /* extwl */
		   begin
		      uop.op = EXTWL;
		   end
		 7'h1b: /* inswl */
		   begin
		      uop.op = INSWL;
		   end
		 7'h22: /* mskll */
		   begin
		      uop.op = MSKLL;
		   end
		 7'h26: /* extll */
		   begin
		      uop.op = EXTLL;
		   end
		 7'h2b: /* insll */
		   begin
		      uop.op = INSLL;
		   end
		 7'h30: /* zap */
		   begin
		      uop.op = ZAP;
		   end
		 7'h31: /* zapnot */
		   begin
		      uop.op = ZAPNOT;
		   end
		 7'h32: /* mskql */
		   begin
		      uop.op = MSKQL;
		   end
		 7'h34: /* srl */
		   begin
		      uop.op = SRL;
`ifdef TWO_SRC_CHEAP
		      uop.is_cheap_int = 1'b1;
`else
		      uop.is_cheap_int = w_is_lit;
`endif
		   end
		 7'h36: /* extql */
		   begin
		      uop.op = EXTQL;
		   end
		 7'h39: /* sll */
		   begin
		      uop.op = SLL;
`ifdef TWO_SRC_CHEAP
		      uop.is_cheap_int = 1'b1;
`else
		      uop.is_cheap_int = w_is_lit;
`endif
		   end
		 7'h3b: /* insql */
		   begin
		      uop.op = INSQL;
		   end
		 7'h3c: /* sra */
		   begin
		      uop.op = SRA;
`ifdef TWO_SRC_CHEAP
		      uop.is_cheap_int = 1'b1;
`else
		      uop.is_cheap_int = w_is_lit;
`endif
		   end
		 7'h52: /* mskwh */
		   begin
		      uop.op = MSKWH;
		   end
		 7'h57: /* inswh */
		   begin
		      uop.op = INSWH;
		   end
		 7'h5a: /* extwh */
		   begin
		      uop.op = EXTWH;
		   end
		 7'h62: /* msklh */
		   begin
		      uop.op = MSKLH;
		   end
		 7'h67: /* inslh */
		   begin
		      uop.op = INSLH;
		   end
		 7'h6a: /* extlh */
		   begin
		      uop.op = EXTLH;
		   end
		 7'h72: /* mskqh */
		   begin
		      uop.op = MSKQH;
		   end
		 7'h77: /* insqh */
		   begin
		      uop.op = INSQH;
		   end
		 7'h7a: /* extqh */
		   begin
		      uop.op = EXTQH;
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_func)
	       if(w_rc_is_z && (uop.op != II))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		 end
	    end // case: 6'h12
	  6'h13: /* INTM */
	    begin
	       uop.dst = rc;
	       uop.dst_valid = !w_rc_is_z;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = rb;
	       uop.srcB_valid = !w_is_lit;
	       uop.rvimm = w_lit64;
	       uop.is_int = 1'b1;
	       case(w_func)
		 7'h00: /* mull */
		   begin
		      uop.op = MULW;
		   end
		 7'h20: /* mulq */
		   begin
		      uop.op = MUL;
		   end
		 7'h30: /* umulh */
		   begin
		      uop.op = MULHU;
		   end
		 7'h40: /* mull/v */
		   begin
		      uop.op = MULW;
		      uop.ovf_trap = 1'b1;
		   end
		 7'h60: /* mulq/v */
		   begin
		      uop.op = MUL;
		      uop.ovf_trap = 1'b1;
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_func)
	       if(w_rc_is_z && (uop.op != II))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		 end
	    end // case: 6'h13
	  6'h14: /* ITFP : int -> fp moves (FIX) + sqrt */
	    begin
	       uop.dst = fc;
	       uop.fp_dst_valid = !w_rc_is_z;
	       uop.is_fp_uq = 1'b1;
	       case(w_ffn)
		 6'h04: /* itofs : Ra<31:0> as an S memory single */
		   begin
		      uop.op = ITOFS;
		      uop.srcA = ra;
		      uop.srcA_valid = 1'b1;
		      uop.is_fp_uq = 1'b0;
		      uop.is_mem = 1'b1;
		   end
		 6'h24: /* itoft : Ra raw */
		   begin
		      uop.op = ITOFT;
		      uop.srcA = ra;
		      uop.srcA_valid = 1'b1;
		      uop.is_fp_uq = 1'b0;
		      uop.is_mem = 1'b1;
		   end
		 6'h0b: /* sqrts */
		   begin
		      uop.op = FDIV;
		      uop.imm = {10'd0, w_frq, 4'd3};
		      uop.srcB = fb;
		      uop.fp_srcB_valid = 1'b1;
		   end
		 6'h2b: /* sqrtt */
		   begin
		      uop.op = FDIV;
		      uop.imm = {10'd0, w_frq, 4'd2};
		      uop.srcB = fb;
		      uop.fp_srcB_valid = 1'b1;
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_ffn)
	       if(w_rc_is_z && (uop.op != II))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		    uop.is_mem = 1'b0;
		    uop.is_fp_uq = 1'b0;
		 end
	    end // case: 6'h14
	  6'h16: /* FLTI : IEEE S/T arithmetic, compares, converts */
	    begin
	       uop.dst = fc;
	       uop.fp_dst_valid = !w_rc_is_z;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.srcB = fb;
	       uop.fp_srcB_valid = 1'b1;
	       uop.is_fp_uq = 1'b1;
	       uop.op = FPU;
	       case(w_ffn)
		 6'h00: /* adds */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd4};
		   end
		 6'h01: /* subs */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd5};
		   end
		 6'h02: /* muls */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd6};
		   end
		 6'h03: /* divs */
		   begin
		      uop.op = FDIV;
		      uop.imm = {10'd0, w_frq, 4'd1};
		   end
		 6'h20: /* addt */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd0};
		   end
		 6'h21: /* subt */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd1};
		   end
		 6'h22: /* mult */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd2};
		   end
		 6'h23: /* divt */
		   begin
		      uop.op = FDIV;
		      uop.imm = {10'd0, w_frq, 4'd0};
		   end
		 6'h24: /* cmptun */
		   begin
		      uop.op = FCMP;
		      uop.imm = 16'd0;
		   end
		 6'h25: /* cmpteq */
		   begin
		      uop.op = FCMP;
		      uop.imm = 16'd1;
		   end
		 6'h26: /* cmptlt */
		   begin
		      uop.op = FCMP;
		      uop.imm = 16'd2;
		   end
		 6'h27: /* cmptle */
		   begin
		      uop.op = FCMP;
		      uop.imm = 16'd3;
		   end
		 6'h2c: /* cvtts (and cvtst) */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd8};
		   end
		 6'h2f: /* cvttq */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd9};
		   end
		 6'h3c: /* cvtqs */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd11};
		   end
		 6'h3e: /* cvtqt */
		   begin
		      uop.imm = {10'd0, w_frq, 4'd10};
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_ffn)
	       if(w_rc_is_z && (uop.op != II))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		    uop.is_fp_uq = 1'b0;
		 end
	    end // case: 6'h16
	  6'h17: /* FLTL : copies, fp cmov, fpcr, longword converts */
	    begin
	       uop.dst = fc;
	       uop.fp_dst_valid = !w_rc_is_z;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.srcB = fb;
	       uop.fp_srcB_valid = 1'b1;
	       uop.is_fp_uq = 1'b1;
	       case(w_ffunc)
		 11'h010: /* cvtlq */
		   begin
		      uop.op = FCVTLQ;
		   end
		 11'h020: /* cpys */
		   begin
		      /* FNOP (cpys f31,f31,f31) is the integer NOP : folds at alloc */
		      uop.op = (insn == 32'h5fff041f) ? NOP : FCPYS;
		   end
		 11'h021: /* cpysn */
		   begin
		      uop.op = FCPYSN;
		   end
		 11'h022: /* cpyse */
		   begin
		      uop.op = FCPYSE;
		   end
		 11'h024: /* mt_fpcr : Fa -> FPCR */
		   begin
		      uop.op = MTFPCR;
		      uop.fp_dst_valid = 1'b0;
		      uop.fp_srcB_valid = 1'b0;
		      uop.serializing_op = 1'b1;
		   end
		 11'h025: /* mf_fpcr : FPCR -> Fa */
		   begin
		      uop.op = w_ra_is_z ? NOP : MFFPCR;
		      uop.dst = fa;
		      uop.fp_dst_valid = !w_ra_is_z;
		      uop.fp_srcA_valid = 1'b0;
		      uop.fp_srcB_valid = 1'b0;
		   end
		 11'h02a: /* fcmoveq : the int cmov crack, fp predicates (imm 8-13) */
		   begin
		      uop.op = CMOV_LO;
		      uop.imm = 16'd8;
		   end
		 11'h02b: /* fcmovne */
		   begin
		      uop.op = CMOV_LO;
		      uop.imm = 16'd9;
		   end
		 11'h02c: /* fcmovlt */
		   begin
		      uop.op = CMOV_LO;
		      uop.imm = 16'd10;
		   end
		 11'h02d: /* fcmovge */
		   begin
		      uop.op = CMOV_LO;
		      uop.imm = 16'd11;
		   end
		 11'h02e: /* fcmovle */
		   begin
		      uop.op = CMOV_LO;
		      uop.imm = 16'd12;
		   end
		 11'h02f: /* fcmovgt */
		   begin
		      uop.op = CMOV_LO;
		      uop.imm = 16'd13;
		   end
		 11'h030, 11'h130, 11'h530: /* cvtql (/v /sv) */
		   begin
		      uop.op = FCVTQL;
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_ffunc)
	       if(w_rc_is_z && (uop.op != II) && (uop.op != MTFPCR) && (uop.op != MFFPCR) && (uop.op != NOP))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		    uop.is_fp_uq = 1'b0;
		 end
	    end // case: 6'h17
	  6'h18: /* MISC : barriers + rpcc + rc/rs */
	    begin
	       case(insn[15:0])
		 16'h0000: /* trapb */
		   begin
		      uop.op = NOP;
		      uop.is_int = 1'b1;
		   end
		 16'h0400: /* excb */
		   begin
		      uop.op = NOP;
		      uop.is_int = 1'b1;
		   end
		 16'h4000: /* mb : orders every older load and store before every
			    * younger one (ARM 5.5.4).  serializing, so it waits for the
			    * ROB to empty and nothing younger issues before it retires
			    * (a cached load can no longer pass an older uncached
			    * device-status load), and core waits for the l1d to go quiet
			    * so retired stores are done too : rv64core's drain-before-
			    * serialize barrier.  wmb stays a nop : stores already drain
			    * in order. */
		   begin
		      uop.op = MB;
		      uop.is_int = 1'b1;
		      uop.serializing_op = 1'b1;
		   end
		 16'h4400: /* wmb */
		   begin
		      uop.op = NOP;
		      uop.is_int = 1'b1;
		   end
		 16'h8000: /* fetch */
		   begin
		      uop.op = NOP;
		      uop.is_int = 1'b1;
		   end
		 16'ha000: /* fetch_m */
		   begin
		      uop.op = NOP;
		      uop.is_int = 1'b1;
		   end
		 16'he800: /* ecb : evict hint */
		   begin
		      uop.op = NOP;
		      uop.is_int = 1'b1;
		   end
		 16'hf800: /* wh64 : write hint; the block becomes UNPREDICTABLE
			    * and software overwrites it, so a nop is legal */
		   begin
		      uop.op = NOP;
		      uop.is_int = 1'b1;
		   end
		 16'hc000: /* rpcc */
		   begin
		      uop.op = w_ra_is_z ? NOP : RDCYCLE;
		      uop.dst = ra;
		      uop.dst_valid = !w_ra_is_z;
		      uop.is_int = 1'b1;
		      uop.serializing_op = !w_ra_is_z;
		   end
		 16'he000, 16'hf000: /* rc, rs : Ra <- intr_flag, then
				      * intr_flag <- 0 (rc) / 1 (rs) (ARM 4.12).
				      * a read-modify-write of exec's flag, so
				      * serializing : it runs non-speculatively */
		   begin
		      uop.op = RCRS;
		      uop.dst = ra;
		      uop.dst_valid = !w_ra_is_z;
		      uop.imm = {15'd0, insn[12]};
		      uop.is_int = 1'b1;
		      uop.serializing_op = 1'b1;
		   end
		 default:
		   begin
		   end
	       endcase // case (insn[15:0])
	    end // case: 6'h18
	  6'h1a: /* jmp/jsr/ret/jsr_coroutine : semantics identical,
		  * hint bits steer the rsb in fetch */
	    begin
	       uop.op = !w_ra_is_z ? JALR :
			(w_hint == 2'd2) ? RET : JR;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = 'd0;
	       uop.imm = insn_pred_target[15:0];
	       uop.jmp_imm = insn_pred_target[`M_WIDTH-1:16];
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = 1'b1;
	    end
	  6'h1c: /* sextb/sextw (BWX) + cix bit counts.  the operand is
		  * B : register form rides in srcA so the existing exec
		  * arms work unchanged, literal form constant-folds
		  * right here into an ADDI */
	    begin
	       uop.dst = rc;
	       uop.dst_valid = !w_rc_is_z;
	       uop.srcA = w_is_lit ? {{ZP{1'b0}}, 5'd31} : rb;
	       uop.srcA_valid = 1'b1;
	       uop.is_int = 1'b1;
	       case(w_func)
		 7'h70: /* ftoit (FIX) : Fa -> Rc raw */
		   begin
		      uop.op = FTOIT;
		      uop.srcA_valid = 1'b0;
		      uop.srcB = fa;
		      uop.fp_srcB_valid = 1'b1;
		      uop.is_int = 1'b0;
		      uop.is_mem = 1'b1;
		   end
		 7'h78: /* ftois (FIX) : Fa -> Rc in S memory format, sign-extended */
		   begin
		      uop.op = FTOIS;
		      uop.srcA_valid = 1'b0;
		      uop.srcB = fa;
		      uop.fp_srcB_valid = 1'b1;
		      uop.is_int = 1'b0;
		      uop.is_mem = 1'b1;
		   end
		 7'h00: /* sextb */
		   begin
		      uop.op = w_is_lit ? ADDI : SEXTB;
		      uop.rvimm = {{(`M_WIDTH-8){w_lit[7]}}, w_lit};
		   end
		 7'h01: /* sextw */
		   begin
		      uop.op = w_is_lit ? ADDI : SEXTH;
		      uop.rvimm = w_lit64;
		   end
		 7'h30: /* ctpop */
		   begin
		      uop.op = w_is_lit ? ADDI : CPOP;
		      uop.rvimm = {{(`M_WIDTH-4){1'b0}}, w_lit_pop};
		   end
		 7'h32: /* ctlz */
		   begin
		      uop.op = w_is_lit ? ADDI : CLZ;
		      uop.rvimm = (w_lit == 8'd0) ? 'd64 :
				  (w_lit[7] == 1'b1) ? 'd56 :
				  (w_lit[6] == 1'b1) ? 'd57 :
				  (w_lit[5] == 1'b1) ? 'd58 :
				  (w_lit[4] == 1'b1) ? 'd59 :
				  (w_lit[3] == 1'b1) ? 'd60 :
				  (w_lit[2] == 1'b1) ? 'd61 :
				  (w_lit[1] == 1'b1) ? 'd62 : 'd63;
		   end
		 7'h33: /* cttz */
		   begin
		      uop.op = w_is_lit ? ADDI : CTZ;
		      uop.rvimm = (w_lit == 8'd0) ? 'd64 :
				  (w_lit[0] == 1'b1) ? 'd0 :
				  (w_lit[1] == 1'b1) ? 'd1 :
				  (w_lit[2] == 1'b1) ? 'd2 :
				  (w_lit[3] == 1'b1) ? 'd3 :
				  (w_lit[4] == 1'b1) ? 'd4 :
				  (w_lit[5] == 1'b1) ? 'd5 :
				  (w_lit[6] == 1'b1) ? 'd6 : 'd7;
		   end
		 default:
		   begin
		      uop.op = II;
		   end
	       endcase // case (w_func)
	       if(w_rc_is_z && (uop.op != II))
		 begin
		    uop.op = NOP;
		    uop.is_int = 1'b1;
		    uop.is_mem = 1'b0;
		 end
	    end // case: 6'h1c
	  6'h22: /* lds */
	    begin
	       uop.op = w_ra_is_z ? NOP : LDS;
	       uop.dst = fa;
	       uop.fp_dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = !w_ra_is_z;
	    end
	  6'h23: /* ldt */
	    begin
	       uop.op = w_ra_is_z ? NOP : LD;
	       uop.dst = fa;
	       uop.fp_dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = !w_ra_is_z;
	    end
	  6'h26: /* sts */
	    begin
	       uop.op = STS;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = fa;
	       uop.fp_srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.is_store = 1'b1;
	    end
	  6'h27: /* stt */
	    begin
	       uop.op = SD;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = fa;
	       uop.fp_srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.is_store = 1'b1;
	    end
	  6'h28: /* ldl */
	    begin
	       uop.op = w_ra_is_z ? NOP : LW;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = !w_ra_is_z;
	    end
	  6'h29: /* ldq */
	    begin
	       uop.op = w_ra_is_z ? NOP : LD;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = !w_ra_is_z;
	    end
	  6'h2a: /* ldl_l */
	    begin
	       uop.op = LRW;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.serializing_op = 1'b1;
	    end
	  6'h2b: /* ldq_l */
	    begin
	       uop.op = LRD;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.serializing_op = 1'b1;
	    end
	  6'h2c: /* stl */
	    begin
	       uop.op = SW;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = ra;
	       uop.srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.is_store = 1'b1;
	    end
	  6'h2d: /* stq */
	    begin
	       uop.op = SD;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = ra;
	       uop.srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.is_store = 1'b1;
	    end
	  6'h2e: /* stl_c : ra is both store data and the 0/1 result */
	    begin
	       uop.op = SCW;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = ra;
	       uop.srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.serializing_op = 1'b1;
	    end
	  6'h2f: /* stq_c */
	    begin
	       uop.op = SCD;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.srcA = rb;
	       uop.srcA_valid = 1'b1;
	       uop.srcB = ra;
	       uop.srcB_valid = 1'b1;
	       uop.rvimm = w_disp16;
	       uop.is_mem = 1'b1;
	       uop.serializing_op = 1'b1;
	    end
	  6'h30: /* br */
	    begin
	       uop.op = w_ra_is_z ? J : JAL;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = 1'b1;
	    end
	  6'h34: /* bsr */
	    begin
	       uop.op = w_ra_is_z ? J : JAL;
	       uop.dst = ra;
	       uop.dst_valid = !w_ra_is_z;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = 1'b1;
	    end
	  6'h31: /* fbeq : sign / zero bit test of Fa */
	    begin
	       uop.op = FBEQ;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_fp_uq = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h32: /* fblt : sign / zero bit test of Fa */
	    begin
	       uop.op = FBLT;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_fp_uq = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h33: /* fble : sign / zero bit test of Fa */
	    begin
	       uop.op = FBLE;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_fp_uq = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h35: /* fbne : sign / zero bit test of Fa */
	    begin
	       uop.op = FBNE;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_fp_uq = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h36: /* fbge : sign / zero bit test of Fa */
	    begin
	       uop.op = FBGE;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_fp_uq = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h37: /* fbgt : sign / zero bit test of Fa */
	    begin
	       uop.op = FBGT;
	       uop.srcA = fa;
	       uop.fp_srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_fp_uq = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h38: /* blbc */
	    begin
	       uop.op = BLBC;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h39: /* beq */
	    begin
	       uop.op = BEQZ;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h3a: /* blt */
	    begin
	       uop.op = BLTZ;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h3b: /* ble */
	    begin
	       uop.op = BLEZ;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h3c: /* blbs */
	    begin
	       uop.op = BLBS;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h3d: /* bne */
	    begin
	       uop.op = BNEZ;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h3e: /* bge */
	    begin
	       uop.op = BGEZ;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  6'h3f: /* bgt */
	    begin
	       uop.op = BGTZ;
	       uop.srcA = ra;
	       uop.srcA_valid = 1'b1;
	       uop.rvimm = w_pc_imm;
	       uop.is_int = 1'b1;
	       uop.is_cheap_int = 1'b1;
	       uop.is_br = 1'b1;
	       uop.br_pred = insn_pred;
	    end
	  default:
	    begin
	    end
	endcase // case (opc)
	/* memory ops carry {opcode, Ra} for the 21264 D-stream trap IPRs
	 * (MM_STAT / EXC_SUM, exec.sv); hw_ld / hw_st keep {hw, quad, type} in
	 * imm[15:11] */
	if(uop.is_mem)
	  begin
	     uop.imm[10:0] = {insn[31:26], insn[25:21]};
	  end
	/* the /V overflow check lives in the port-1 ALU and the multiplier */
	if(uop.ovf_trap)
	  begin
	     uop.is_cheap_int = 1'b0;
	  end
	/* FEN (HRM 6.8.2) : the whole instruction becomes the trap */
	if(w_is_fp && fen)
	  begin
	     uop.op = FEN;
	     uop.dst_valid = 1'b0;
	     uop.fp_dst_valid = 1'b0;
	     uop.is_mem = 1'b0;
	     uop.is_int = 1'b0;
	     uop.is_fp_uq = 1'b0;
	     uop.is_store = 1'b0;
	     uop.is_br = 1'b0;
	     uop.serializing_op = 1'b0;
	     uop.must_restart = 1'b0;
	  end
     end // always_comb

endmodule // decode_alpha
