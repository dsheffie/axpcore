/* toy PAL image, 21264 substrate : exercises CALL_PAL -> hw_* ->
 * hw_ret and OPCDEC vectoring.  linked at PAL_BASE (0x10000, 32 KB
 * aligned : PAL_BASE holds [43:15]) with handlers at their 21264
 * offsets via .org.
 *
 * PALshadow is on (the loader sets I_CTL[SDE1], as reset PAL would) :
 * in PAL r4-r7 / r20-r23 are the shadow registers, free scratch, and
 * CALL_PAL leaves the return pc (| old palmode in bit0) in shadow r23.
 * guest registers outside that set must be preserved.
 *
 *   unpriv 0x91 pal_add     : v0 <- a0 + a1, a0 routed through shadow r4
 *   unpriv 0x92 pal_memtest : phys[a0] <- a1 ; v0 <- phys[a0]
 *   unpriv 0x93 pal_pctx    : PCTX field-select writes, v0 <- PCTX
 *   OPCDEC                  : skip the faulting instruction
 */
#include "pal_macros.h"
	.arch	ev6

#ifdef ES40_BARE
	/* linked into the program as the ES40 reset image (electric-vlasic tests/es40_bare.sh) */
	.section .startvec,"aw",@progbits
	.quad	_start
	.section .paltext,"ax",@progbits
	.globl _pal_entry
_pal_entry:
	br	$31, bare_init
#else
	.text
#endif

	.org	PAL_FEN
fen:
	br	$31, fen_body

	.org	PAL_UNALIGN
unalign:
	br	$31, unalign_body

	.org	PAL_DTBM_SINGLE
dtbm_single:
	br	$31, dtbm_body

	.org	PAL_DFAULT
dfault:
	br	$31, dfault_body

	.org	PAL_OPCDEC
opcdec:
	/* EXC_ADDR = faulting pc | old palmode.  step past it and return
	 * through a shadow register, so no guest register is touched. */
	hw_mfpr	4, EV6_EXC_ADDR
	lda	$4, 4($4)
	hw_ret	4

	.org	PAL_IACV
iacv:
	/* instruction access violation (itb_test reaches the no-read alias
	 * with a jsr) : count it at phys 0x17f08 and return to the guest's
	 * ra - r26 is not a PALshadow register */
	ldah	$5, 1($31)
	lda	$5, 0x7f00($5)		/* 0x17f00 : the counters */
	hw_ldq_p 6, 8, 5
	addq	$6, 1, $6
	hw_stq_p 6, 8, 5
	hw_ret	26

	.org	PAL_ITB_MISS
itb_miss:
	/* ITB miss (HRM 5.2.1) : EXC_ADDR is the missing pc.  identity map
	 * 8 KB pages, except two aliases for itb_test :
	 *   0x3xxxxxxx -> pa - 0x10000000, read-enabled in every mode
	 *   0x4xxxxxxx -> pa - 0x20000000, no read enables (IACV)
	 * count the miss at phys 0x17f00 */
	hw_mfpr	4, EV6_EXC_ADDR
	srl	$4, 13, $5
	sll	$5, 13, $5		/* page va */
	srl	$5, 28, $6		/* region */
	lda	$7, 0xf00($31)		/* KRE | ERE | SRE | URE */
	cmpeq	$6, 3, $6
	beq	$6, 1f
	ldah	$6, 0x1000($31)
	subq	$5, $6, $5
	br	$31, 2f
1:	srl	$5, 28, $6
	cmpeq	$6, 4, $6
	beq	$6, 2f
	ldah	$6, 0x2000($31)
	subq	$5, $6, $5
	bis	$31, $31, $7
2:	bis	$5, $7, $5		/* PTE : PFN in [43:13] | read enables */
	hw_mtpr	4, EV6_ITB_TAG
	hw_mtpr	5, EV6_ITB_PTE
	ldah	$6, 1($31)
	lda	$6, 0x7f00($6)
	hw_ldq_p 7, 0, 6
	addq	$7, 1, $7
	hw_stq_p 7, 0, 6
	hw_ret	4

	.org	PAL_ARITH
arith:
	br	$31, arith_body

	.org	PAL_INTERRUPT
interrupt:
	br	$31, interrupt_body

	.org	PAL_RESET
reset:
	br	$31, reset		/* not exercised : the loader plays reset */

	/* ---- handler bodies (free space below the CALL_PAL entries) ----
	 * counters / records at phys 0x17f00 : +0 ITB misses, +8 IACV,
	 * +0x10 DTB misses, +0x18 DFAULT, +0x20 UNALIGN, +0x28 last MM_STAT,
	 * +0x30 last VA, +0x68 the guest's UNALIGN handler (0 = none) */
	.org	0x0800
dtbm_body:
	/* DTB miss (HRM 5.3.8) : VA holds the address.  identity map 8 KB
	 * pages, except three aliases :
	 *   0x5xxxxxxx -> pa - 0x30000000, read / write in every mode
	 *   0x6xxxxxxx -> pa - 0x40000000, no read or write enables (DFAULT)
	 *   0x7xxxxxxx -> I/O space, pa (1 << 43) + (va - 0x70000000) (uc_test)
	 *   0x8xxxxxxx -> pa - 0x5fffe000, read / write in every mode : one 8 KB
	 *                 page off, so VA<15:13> != PA<15:13> (a 64 KB L1D line at
	 *                 another colour than its PA's, dma_snoop_test)
	 * the PTE has PFN in [62:32], read enables [11:8], write [15:12] */
	hw_mfpr	4, EV6_VA
	srl	$4, 13, $5
	sll	$5, 13, $5		/* page va */
	lda	$7, 0xff($31)
	sll	$7, 8, $7		/* KRE..URE | KWE..UWE */
	srl	$5, 28, $6
	cmpeq	$6, 5, $6
	beq	$6, 1f
	ldah	$6, 0x3000($31)
	subq	$5, $6, $5
	br	$31, 2f
1:	srl	$5, 28, $6
	cmpeq	$6, 6, $6
	beq	$6, 3f
	ldah	$6, 0x4000($31)
	subq	$5, $6, $5
	bis	$31, $31, $7
	br	$31, 2f
3:	srl	$5, 28, $6
	cmpeq	$6, 7, $6
	beq	$6, 4f
	ldah	$6, 0x7000($31)
	subq	$5, $6, $5
	lda	$6, 1($31)
	sll	$6, 43, $6
	bis	$5, $6, $5
	br	$31, 2f
4:	srl	$5, 28, $6
	cmpeq	$6, 8, $6
	beq	$6, 2f
	ldah	$6, 0x6000($31)
	lda	$6, -0x2000($6)
	subq	$5, $6, $5
2:	srl	$5, 13, $5
	sll	$5, 32, $5		/* PFN -> [62:32] */
	bis	$5, $7, $5
	hw_mtpr	4, EV6_DTB_TAG0
	hw_mtpr	5, EV6_DTB_PTE0
	ldah	$6, 1($31)
	lda	$6, 0x7f00($6)
	hw_ldq_p 7, 0x10, 6
	addq	$7, 1, $7
	hw_stq_p 7, 0x10, 6
	hw_mfpr	4, EV6_EXC_ADDR
	hw_ret	4			/* re-run the access */

dfault_body:
	/* access violation : count, record MM_STAT / VA, skip the access */
	ldah	$6, 1($31)
	lda	$6, 0x7f00($6)
	hw_ldq_p 7, 0x18, 6
	addq	$7, 1, $7
	hw_stq_p 7, 0x18, 6
	br	$31, record_skip

unalign_body:
	ldah	$6, 1($31)
	lda	$6, 0x7f00($6)
	hw_ldq_p 7, 0x20, 6
	addq	$7, 1, $7
	hw_stq_p 7, 0x20, 6
	/* a guest handler (pal_set_una) : go there with a0 = the faulting pc,
	 * a1 = VA, pv = the handler (its ldgp needs it).  it must not return -
	 * those registers are lost */
	hw_ldq_p 7, 0x68, 6
	beq	$7, record_skip
	hw_mfpr	16, EV6_EXC_ADDR
	hw_mfpr	17, EV6_VA
	bis	$7, $7, $27
	hw_ret	7
record_skip:
	hw_mfpr	5, EV6_MM_STAT
	hw_stq_p 5, 0x28, 6
	hw_mfpr	5, EV6_VA
	hw_stq_p 5, 0x30, 6
	hw_mfpr	4, EV6_EXC_ADDR
	lda	$4, 4($4)
	hw_ret	4

fen_body:
	/* FP disabled : count, enable FP (PCTX[FPE]) and re-run the instruction */
	ldah	$6, 1($31)
	lda	$6, 0x7f00($6)
	hw_ldq_p 7, 0x38, 6
	addq	$7, 1, $7
	hw_stq_p 7, 0x38, 6
	lda	$5, -1($31)
	hw_mtpr	5, EV6_PCTX | 0x10
	hw_mfpr	4, EV6_EXC_ADDR
	hw_ret	4

arith_body:
	/* count, record EXC_SUM, set the FPCR status bits of the exceptions
	 * seen (SET_x <47:42> -> FPCR <57:52>; the 21264 leaves that to PAL)
	 * and return past the instruction - its result is already written.
	 * uses $f30 (pal/arith_test keeps out of it) */
	ldah	$6, 1($31)
	lda	$6, 0x7f00($6)
	hw_ldq_p 7, 0x58, 6
	addq	$7, 1, $7
	hw_stq_p 7, 0x58, 6
	hw_mfpr	5, EV6_EXC_SUM
	hw_stq_p 5, 0x60, 6
	srl	$5, 42, $7
	and	$7, 0x3f, $7
	/* an integer /V trap reports no SET_x : leave FPCR alone - FP may be
	 * disabled, and a FEN taken here would reuse these shadow registers */
	beq	$7, arith_ret
	sll	$7, 52, $7
	mf_fpcr	$f30
	ftoit	$f30, $5
	bis	$5, $7, $5
	itoft	$5, $f30
	mt_fpcr	$f30
arith_ret:
	hw_mfpr	4, EV6_EXC_ADDR
	lda	$4, 4($4)
	hw_ret	4

interrupt_body:
	/* count, record ISUM and EXC_ADDR, clear the sources this test uses :
	 * the software interrupts (SIRR) and the AST requests (PCTX ASTRR).
	 * the board's irq_h lines are levels the PAL cannot clear : mask the
	 * ones in ISUM EI<38:33> in IER, the test clears the source and
	 * re-enables them (es40_irq_test) */
	ldah	$6, 1($31)
	lda	$6, 0x7f00($6)
	hw_ldq_p 7, 0x40, 6
	addq	$7, 1, $7
	hw_stq_p 7, 0x40, 6
	hw_mfpr	5, EV6_ISUM
	hw_stq_p 5, 0x48, 6
	srl	$5, 33, $7
	and	$7, 0x3f, $7
	sll	$7, 33, $7
	hw_mfpr	20, EV6_IER_CM
	bic	$20, $7, $20
	hw_mtpr	20, EV6_IER_CM | 0x02
	hw_mfpr	4, EV6_EXC_ADDR
	hw_stq_p 4, 0x50, 6
	hw_mtpr	31, EV6_SIRR
	hw_mtpr	31, EV6_PCTX | 0x04
	hw_ret	4

#ifdef ES40_BARE
bare_init:
	/* from reset (PALmode, PAL_BASE and I_CTL from the straps) : FP on, D-stream
	 * superpage for the I/O ports, then the program's _start in kernel mode */
	lda	$5, 4($31)
	hw_mtpr	5, EV6_PCTX | 0x10
	lda	$5, 4($31)
	hw_mtpr	5, EV6_M_CTL
	ldah	$7, 0x200($31)
	hw_ldq_p 7, 0, 7		/* .startvec at 0x2000000 : &_start */
	hw_ret	7

#endif
	.org	PAL_CALLPAL_UNPRIV + (0x06 << 6)
pal_imb:
	/* imb : the Icache is not coherent with stores - flush it */
	hw_mtpr	31, EV6_IC_FLUSH
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x11 << 6)
pal_add:
	bis	$16, $16, $4		/* shadow r4 <- a0 (guest r4 untouched) */
	addq	$4, $17, $0		/* v0 <- a0 + a1 */
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x12 << 6)
pal_memtest:
	hw_stq_p 17, 0, 16		/* phys[a0] <- a1 */
	hw_ldq_p 0, 0, 16		/* v0 <- phys[a0] */
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x13 << 6)
pal_pctx:
	/* write ASN only from a0, then FPE only from all-ones : every
	 * other PCTX field must keep its old value (0 after reset) */
	hw_mtpr	16, EV6_PCTX | 0x01	/* ASN[46:39] <- a0[46:39] */
	lda	$5, -1($31)
	hw_mtpr	5, EV6_PCTX | 0x10	/* FPE[2] <- 1 */
	hw_mfpr	0, EV6_PCTX
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x14 << 6)
pal_itbcnt:
	/* v0 <- ITB misses taken so far */
	ldah	$5, 1($31)
	lda	$5, 0x7f00($5)
	hw_ldq_p 0, 0, 5
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x15 << 6)
pal_itbia:
	/* invalidate the whole ITB */
	hw_mtpr	31, EV6_ITB_IA
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x16 << 6)
pal_iacvcnt:
	/* v0 <- IACV faults taken so far */
	ldah	$5, 1($31)
	lda	$5, 0x7f00($5)
	hw_ldq_p 0, 8, 5
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x17 << 6)
pal_dtbinfo:
	/* v0 <- the record at phys 0x17f00 + a0 (a0 = byte offset) */
	ldah	$5, 1($31)
	lda	$5, 0x7f00($5)
	addq	$5, $16, $5
	hw_ldq_p 0, 0, 5
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x18 << 6)
pal_dtbia:
	/* invalidate the whole DTB */
	hw_mtpr	31, EV6_DTB_IA
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x19 << 6)
pal_set_ier:
	/* IER <- a0 (the IER field of IER_CM) */
	hw_mtpr	16, EV6_IER_CM | 0x02
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x1a << 6)
pal_set_sirr:
	/* SIRR <- a0 */
	hw_mtpr	16, EV6_SIRR
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x1b << 6)
pal_set_fpe:
	/* PCTX[FPE] <- a0 */
	hw_mtpr	16, EV6_PCTX | 0x10
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x1c << 6)
pal_set_ast:
	/* ASTER and ASTRR <- a0 (both fields, PCTX index | 0x06) */
	hw_mtpr	16, EV6_PCTX | 0x06
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x1d << 6)
pal_set_mctl:
	/* M_CTL <- a0 (SPE<3:1> : D-stream superpages, es40_test) */
	hw_mtpr	16, EV6_M_CTL
	hw_ret	23

	.org	PAL_CALLPAL_UNPRIV + (0x1e << 6)
pal_set_una:
	/* UNALIGN handler <- a0 : see unalign_body */
	ldah	$5, 1($31)
	lda	$5, 0x7f00($5)
	hw_stq_p 16, 0x68, 5
	hw_ret	23
