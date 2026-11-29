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

	.text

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

	.org	PAL_RESET
reset:
	br	$31, reset		/* not exercised : the loader plays reset */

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
