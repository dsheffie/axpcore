/* SROM stand-in for the ES40 SRM boot on the RTL (PALCODE.md phase 2f, step 3).
 *
 * alpha_iss --srm sets the reset state ES40-Emu's LoadROM leaves
 * (Ev68Reset::initialize) directly; the RTL resets in PALmode at this stub
 * instead (axpcore --srm, load_reset_palmode), and the checker runs the
 * same instructions, so both reach the console with the same state :
 *   PAL_BASE = 0x900000, M_CTL SMC = 1, PCTX FPE = 1,
 *   DTB0 / DTB1 : VA 0 -> PA 0, GH 3 (4 MB), all modes RW (PTE 0xff61),
 *   pc = 0x900000 in PALmode.
 * I_CTL (0x502086) is a reset value (load_i_ctl), as on the ISS.  only the
 * PALshadow r4-r7 are used, and all but the r7 jump target are left 0
 * (both r22s = cpu 0, as at reset).
 *
 * linked at 0xff00000 (32KB aligned, the top of the board's 256MB, clear of
 * the console's load and its low-memory data) :
 *  alpha-linux-gnu-gcc-10 -c -x assembler-with-cpp -Ipal pal/srom_stub.S -o pal/srom_stub.o
 *  alpha-linux-gnu-ld -Ttext=0xff00000 pal/srom_stub.o -o pal/srom_stub
 */
#include "pal_macros.h"

.equ	EV6_DTB_TAG1,  0xa0
.equ	EV6_DTB_PTE1,  0xa1

	.text
	.globl	_start
_start:
	ldah	$4, 0x90($31)		/* 0x900000 */
	hw_mtpr	4, EV6_PAL_BASE
	lda	$5, 0x10($31)
	hw_mtpr	5, EV6_M_CTL		/* SMC = 1 */
	lda	$5, 4($31)
	hw_mtpr	5, EV6_PCTX | 0x10	/* FPE */
	ldah	$5, 1($31)
	lda	$5, -0x9f($5)		/* PTE 0xff61 */
	hw_mtpr	31, EV6_DTB_TAG0
	hw_mtpr	5, EV6_DTB_PTE0
	hw_mtpr	31, EV6_DTB_TAG1
	hw_mtpr	5, EV6_DTB_PTE1
	lda	$7, 1($4)		/* PALmode */
	bis	$31, $31, $4
	bis	$31, $31, $5
	hw_ret	7
