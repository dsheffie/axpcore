/* axpcore PAL assembler support : 21264 (EV6) substrate, PALCODE.md.
 *
 * this binutils gates the named hw_* mnemonics off, so the five
 * reserved PAL opcodes are emitted as .long with the 21264 encodings
 * (21264/EV67 HRM 6.4).  `objdump -m alpha:ev6` decodes them, which
 * is the encoding check.
 *
 * operands are register NUMBERS and integer IPR indices (not
 * $-prefixed) so the macros assemble on stock gas.
 *
 *   0x19 hw_mfpr  Ra <- IPR[index]        index = [15:8], scbd mask [7:0] = 0
 *   0x1d hw_mtpr  IPR[index] <- Rb        (source is Rb on EV6; Ra = r31)
 *   0x1b hw_ld    Ra <- mem[Rb + disp]    type [15:13], len [12], disp [11:0]
 *   0x1f hw_st    mem[Rb + disp] <- Ra
 *   0x1e hw_ret   pc <- Rb & ~3, PALmode <- Rb[0]; hint [15:14], stall [13]
 */

.macro	hw_mfpr ra, idx
	.long	0x64000000 | ((\ra) << 21) | (31 << 16) | (((\idx) & 0xff) << 8)
.endm

.macro	hw_mtpr rb, idx
	.long	0x74000000 | (31 << 21) | ((\rb) << 16) | (((\idx) & 0xff) << 8)
.endm

/* physical (type 000) quad / long */
.macro	hw_ldq_p ra, disp, rb
	.long	0x6c001000 | ((\ra) << 21) | ((\rb) << 16) | ((\disp) & 0xfff)
.endm

.macro	hw_ldl_p ra, disp, rb
	.long	0x6c000000 | ((\ra) << 21) | ((\rb) << 16) | ((\disp) & 0xfff)
.endm

.macro	hw_stq_p ra, disp, rb
	.long	0x7c001000 | ((\ra) << 21) | ((\rb) << 16) | ((\disp) & 0xfff)
.endm

.macro	hw_stl_p ra, disp, rb
	.long	0x7c000000 | ((\ra) << 21) | ((\rb) << 16) | ((\disp) & 0xfff)
.endm

/* hw_ret : hint 10 = pop the return stack (the normal CALL_PAL /
 * trap return); hw_ret_stall also sets STALL [13] */
.macro	hw_ret rb
	.long	0x78000000 | (31 << 21) | ((\rb) << 16) | (2 << 14)
.endm

.macro	hw_ret_stall rb
	.long	0x78000000 | (31 << 21) | ((\rb) << 16) | (2 << 14) | (1 << 13)
.endm

/* IPR indices (HRM Table 5-1) - must match the EV6_* enum in alpha_interp.hh */
.equ	EV6_ITB_TAG,   0x00
.equ	EV6_ITB_PTE,   0x01
.equ	EV6_ITB_IAP,   0x02
.equ	EV6_ITB_IA,    0x03
.equ	EV6_ITB_IS,    0x04
.equ	EV6_EXC_ADDR,  0x06
.equ	EV6_CM,        0x09
.equ	EV6_IER,       0x0a
.equ	EV6_IER_CM,    0x0b
.equ	EV6_SIRR,      0x0c
.equ	EV6_EXC_SUM,   0x0f
.equ	EV6_PAL_BASE,  0x10
.equ	EV6_IC_FLUSH_ASM, 0x12
.equ	EV6_IC_FLUSH,  0x13
.equ	EV6_I_CTL,     0x11
.equ	EV6_PCTX,      0x40	/* | field select : 1 ASN, 2 ASTER, 4 ASTRR, 8 PPCE, 0x10 FPE */
.equ	EV6_M_CTL,     0x28
.equ	EV6_DTB_TAG0,  0x20
.equ	EV6_DTB_PTE0,  0x21
.equ	EV6_DTB_IA,    0xa3
.equ	EV6_MM_STAT,   0x27
.equ	EV6_VA,        0xc2
.equ	EV6_ISUM,      0x0d

/* 21264 PAL entry offsets (HRM Table 6-8) - must match alpha_interp.hh */
.equ	PAL_DTBM_DOUBLE_3,  0x0100
.equ	PAL_DTBM_DOUBLE_4,  0x0180
.equ	PAL_FEN,            0x0200
.equ	PAL_UNALIGN,        0x0280
.equ	PAL_DTBM_SINGLE,    0x0300
.equ	PAL_DFAULT,         0x0380
.equ	PAL_OPCDEC,         0x0400
.equ	PAL_IACV,           0x0480
.equ	PAL_MCHK,           0x0500
.equ	PAL_ITB_MISS,       0x0580
.equ	PAL_ARITH,          0x0600
.equ	PAL_INTERRUPT,      0x0680
.equ	PAL_MT_FPCR,        0x0700
.equ	PAL_RESET,          0x0780
.equ	PAL_CALLPAL_PRIV,   0x2000
.equ	PAL_CALLPAL_UNPRIV, 0x3000
