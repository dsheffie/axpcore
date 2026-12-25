/* crt for shim-based binaries (csmith) : gp, own stack, argc=0, call
 * main, then exit(main's return) through the htif path in shim.c.
 * registers unaligned_trap (shim.c) for UNALIGN faults, so it needs
 * pal/toy_pal (--palcode) */
	.set noat
	.text
	.globl _start
	.ent _start
_start:
	br	$29, 1f
1:	ldgp	$29, 0($29)
	ldq	$30, stack_end($29)!literal
	ldq	$16, unaligned_trap($29)!literal
	call_pal 0x9e			/* toy_pal : pal_set_una */
	bis	$31, $31, $16
	bis	$31, $31, $17
	ldq	$27, main($29)!literal
	jsr	$26, ($27), main
	bis	$0, $31, $16
	ldq	$27, exit($29)!literal
	jsr	$26, ($27), exit
2:	br	2b
	.end _start
