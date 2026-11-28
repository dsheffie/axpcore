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

	.org	PAL_RESET
reset:
	br	$31, reset		/* not exercised : the loader plays reset */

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
