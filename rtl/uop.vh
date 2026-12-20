`ifndef __uop_hdr__
`define __uop_hdr__

`include "machine.vh"

typedef enum logic [5:0]
{
 SSTATUS, //0
 SIE, //1
 STVEC, //2
 SSCRATCH, //3
 SEPC, //4
 SCAUSE, //5
 SCOUNTEREN, //6
 STVAL, //7
 SIP, //8
 SATP, //9
 MSTATUS, //10
 MIE, //11 
 MCAUSE, //12
 MCOUNTEREN, //13
 MISA, //14
 MEDELEG, //15
 MIDELEG, //16
 MTVEC, //17
 MEPC, //18
 MIP, //19
 MSCRATCH, //20
 PMPADDR0, //21
 PMPADDR1, //22
 PMPADDR2, //23
 PMPADDR3, //24
 PMPCFG0, //25
 RDCYCLE_CSR, //26
 RDTIME_CSR, //27
 RDINSTRET_CSR, //28
 RDBRANCH_CSR, //29
 RDFAULTEDBRANCH_CSR, //30
 RDFAULTEDIBRANCH_CSR, //30
 RDL1DTLBHIT_CSR,     //31
 RDL1DTLBACCESS_CSR,  //32
 RDL1ITLBHIT_CSR,     //33
 RDL1ITLBACCESS_CSR,  //34
 RDL1DHIT_CSR,
 RDL1DACCESS_CSR,
 RDL1IHIT_CSR,
 RDL1IACCESS_CSR,
 RDL2HIT_CSR,
 RDL2ACCESS_CSR,
 NU_RDBRANCH_CSR,
 MVENDORID,
 MARCHID,
 MIMPLID,
 MHARTID, 
 BADCSR
} csr_t;


typedef enum logic [7:0] 
  {
   SRL, //0
   SRA, //1
   SLT, //4
   SLTU, //5
   LRW, //7
   LRD, //8
   SCW, //9
   SCD, //10
   MONITOR, //13
   RDCYCLE, //14
   ECALL,
   EBREAK,
   MRET,
   SRET,
   CSRRW,
   CSRRS,
   CSRRC,
   CSRRWI,
   CSRRSI,
   CSRRCI,   
   SFENCEVMA,
   MUL,
   MULHU,
   ADDU,
   SUBU,
   ANDI,   
   SLL,
   LW,
   LD,
   LBU,
   LHU,
   SB,
   SH,
   SW,
   SD,
   J,
   JAL,
   JR,
   RET,
   JALR,
   BREAK,
   ADDI,
   NOP,
   AND,
   OR,
   XOR,
   ADDW,
   SUBW,
   MULW,
   SH2ADD,
   SH3ADD,
   ANDN,
   ORN,
   XNOR,
   SEXTB,
   SEXTH,   
   CLZ,
   CTZ,
   CPOP,
   FENCEI,
   WB_CACHES,
   FETCH_PF,
   FETCH_NOT_EXEC,
   PREFETCH_R,
   IRQ,
   CMOV_HI, //cracked cmov, second uop : select rs2 or passed-thru old rd
   /* alpha ops.  reg-or-lit8 second operand : the lit form clears
    * srcB_valid and carries the literal in rvimm, exec muxes
    * opB = srcB_valid ? srcB : rvimm.  where an alpha op is
    * semantically identical to an rv64 op above (addq=ADDU, bic=ANDN,
    * s4addq=SH2ADD, mulq=MUL, ...) decode_alpha reuses that enum. */
   S4ADDL, //sext32((a<<2)+b)
   S8ADDL,
   S4SUBL,
   S8SUBL,
   S4SUBQ,
   S8SUBQ,
   CMPEQ, //a == b -> 0/1
   CMPLE,
   CMPULE,
   CMPBGE, //per-byte unsigned >=, 8-bit result
   BEQZ, //alpha branches test one register against zero
   BNEZ,
   BLTZ,
   BGEZ,
   BLEZ,
   BGTZ,
   BLBC,
   BLBS,
   ZAP,
   ZAPNOT,
   EXTBL,
   EXTWL,
   EXTLL,
   EXTQL,
   EXTWH,
   EXTLH,
   EXTQH,
   INSBL,
   INSWL,
   INSLL,
   INSQL,
   INSWH,
   INSLH,
   INSQH,
   MSKBL,
   MSKWL,
   MSKLL,
   MSKQL,
   MSKWH,
   MSKLH,
   MSKQH,
   CMOV_LO, //alpha cmov marker/low uop, condition in imm[2:0]
   CMOV_LIT, //alpha cmov literal form, single uop : cond(srcA) ? rvimm : srcB(old rc)
   LDQU, //ldq_u : quad load, ea low 3 bits cleared at the agu
   STQU,
   /* alpha IEEE floating point.  fp registers have their own rename space
    * and register file (fp_srcA_valid ...; f31 reads zero). */
   FPU, //pipelined fp op (alpha_fpu) : imm[3:0] = FOP_*, imm[5:4] = rounding qualifier
   FDIV, //iterative divide / sqrt (alpha_fdiv) : imm[1:0] = FDOP_*, imm[5:4] = rounding qualifier
   FCMP, //cmpt{un,eq,lt,le} : imm[1:0] = 0 un 1 eq 2 lt 3 le, true = 2.0
   FCPYS,
   FCPYSN,
   FCPYSE,
   FCVTLQ,
   FCVTQL,
   ITOFS, //int reg<31:0> as an S memory single -> fp register format
   FTOIS, //fp register -> S memory single, sign-extended into an int reg
   MTFPCR,
   MFFPCR,
   LDS, //S memory single -> fp register format
   STS, //fp register format -> S memory single
   FBEQ,
   FBNE,
   FBLT,
   FBGE,
   FBLE,
   FBGT,
   HW_MFPR, //Ra <- IPR[imm[7:0]] (21264 HRM 6.4.4), serializing
   HW_MTPR, //IPR[imm[7:0]] <- Rb, serializing + restart
   HW_RET, //pc <- Rb & ~3, palmode <- Rb[0] (HRM 6.4.3)
   CALL_PAL, //enter PAL at PAL_BASE + imm offset, link -> PALshadow r23 (HRM 6.8.1)
   FEN, //FP instruction with PCTX[FPE] clear : FEN trap (HRM 6.8.2)
   II, //illegal instruction
   RCRS, //rc / rs : Ra <- intr_flag, intr_flag <- imm[0] (ARM 4.12), serializing
   MB, //mb : serializing, and waits for the l1d to go quiet (ARM 5.5.4)
   HW_MFTL, //Ra <- a trap-latched IPR (EXC_ADDR IVA_FORM EXC_SUM MM_STAT VA VA_FORM) : unordered
   ITOFT, //Ra -> Fc raw, through the mem pipe (MEM_MOV)
   FTOIT  //Fa -> Rc raw, through the mem pipe (MEM_MOV)
   } opcode_t;

function logic uses_mul(opcode_t op);
   logic     x;
   case(op)
     MUL:
       x = 1'b1;
     MULHU:
       x = 1'b1;
     MULW:
       x = 1'b1;
     default:
       x = 1'b0;
   endcase
   return x;
endfunction // is_mult





typedef struct packed {
   opcode_t op;
   
   logic [`LG_PRF_ENTRIES-1:0] srcA;
   logic		       srcA_valid;
   logic [`LG_PRF_ENTRIES-1:0] srcB;
   logic 		       srcB_valid;
   
   logic [`LG_PRF_ENTRIES-1:0] dst;
   logic 		       dst_valid;
   /* the same srcA / srcB / dst fields naming FP registers (f0-f31, and after
    * rename the FP register file).  a field is int or FP, never both */
   logic 		       fp_srcA_valid;
   logic 		       fp_srcB_valid;
   logic 		       fp_dst_valid;

   logic [`LG_RET_STACK_ENTRIES-1:0] rsb_ptr;

   logic [`M_WIDTH-1:0]        rvimm;
   logic [15:0]		       imm;
   logic [`M_WIDTH-17:0]       jmp_imm;
   
   logic [`M_WIDTH-1:0]        pc;
   logic [`LG_ROB_ENTRIES-1:0] rob_ptr;
   logic 		       serializing_op;
   logic 		       must_restart;
   logic 		       oldest_first;
   logic 		       br_pred;
   logic 		       is_int;
   logic 		       is_br;
   logic 		       is_mem;
   logic 		       is_store;
   logic [`LG_BPU_TBL_SZ-1:0]  bpu_idx;   
   logic 		       is_cheap_int;
   logic 		       is_fp_uq;   /* goes to the FP queue (is_int / is_mem : the other two) */
   logic 		       is_fp;   /* a 21264 FP instruction (alpha_interp ev6_is_fp) */
   /* FP trap qualifiers {/S, /I, /U-or-/V} = func<10:8> and Fc, for the
    * arithmetic trap decision at retire */
   logic [7:0]		       fpq;
   /* addl/v addq/v subl/v subq/v mull/v mulq/v : integer overflow traps */
   logic 		       ovf_trap;
   /* DTB fill ring (core.sv r_iprw_alloc_seq) : the DTB_TAG0/PTE0 writers
    * allocated before this uop.  a DTB writer's own slot; a memory op waits
    * in the mem uq until every older DTB write has committed */
   logic [2:0]		       iprw_seq;
`ifdef ENABLE_CYCLE_ACCOUNTING
   logic [63:0] 	    fetch_cycle;
   logic [63:0]		    uuid;
   logic [31:0]		    raw_insn;   
`endif   
} uop_t;



`endif
