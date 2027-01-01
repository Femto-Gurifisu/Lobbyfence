/* The atomic operations zig's C library and curl ask for and that are missing for ARMv5, which has no
 * instructions for them. RouterOS's 32-bit ARM routers all have a newer processor (ARMv7 or
 * later; the programs are built for ARMv5 because some of them come without a floating point
 * unit), so ldrex / strex do. */
	.syntax unified
	.arch armv7-a
	.arm
	.text
	.global __sync_val_compare_and_swap_4
	.type __sync_val_compare_and_swap_4, %function
__sync_val_compare_and_swap_4:
	dmb ish
1:	ldrex r3, [r0]
	cmp r3, r1
	bne 2f
	strex ip, r2, [r0]
	cmp ip, #0
	bne 1b
2:	dmb ish
	mov r0, r3
	bx lr
	.size __sync_val_compare_and_swap_4, . - __sync_val_compare_and_swap_4

	.global __sync_val_compare_and_swap_1
	.type __sync_val_compare_and_swap_1, %function
__sync_val_compare_and_swap_1:
	uxtb r1, r1
	dmb ish
1:	ldrexb r3, [r0]
	cmp r3, r1
	bne 2f
	strexb ip, r2, [r0]
	cmp ip, #0
	bne 1b
2:	dmb ish
	mov r0, r3
	bx lr
	.size __sync_val_compare_and_swap_1, . - __sync_val_compare_and_swap_1

	.global __sync_lock_test_and_set_1
	.type __sync_lock_test_and_set_1, %function
__sync_lock_test_and_set_1:
	dmb ish
1:	ldrexb r3, [r0]
	strexb ip, r1, [r0]
	cmp ip, #0
	bne 1b
	dmb ish
	mov r0, r3
	bx lr
	.size __sync_lock_test_and_set_1, . - __sync_lock_test_and_set_1
	.global __sync_fetch_and_add_4
	.type __sync_fetch_and_add_4, %function
__sync_fetch_and_add_4:
	dmb ish
1:	ldrex r3, [r0]
	add r2, r3, r1
	strex ip, r2, [r0]
	cmp ip, #0
	bne 1b
	dmb ish
	mov r0, r3
	bx lr
	.size __sync_fetch_and_add_4, . - __sync_fetch_and_add_4

	.global __sync_fetch_and_sub_4
	.type __sync_fetch_and_sub_4, %function
__sync_fetch_and_sub_4:
	dmb ish
1:	ldrex r3, [r0]
	sub r2, r3, r1
	strex ip, r2, [r0]
	cmp ip, #0
	bne 1b
	dmb ish
	mov r0, r3
	bx lr
	.size __sync_fetch_and_sub_4, . - __sync_fetch_and_sub_4

	.global __sync_lock_test_and_set_4
	.type __sync_lock_test_and_set_4, %function
__sync_lock_test_and_set_4:
	dmb ish
1:	ldrex r3, [r0]
	strex ip, r1, [r0]
	cmp ip, #0
	bne 1b
	dmb ish
	mov r0, r3
	bx lr
	.size __sync_lock_test_and_set_4, . - __sync_lock_test_and_set_4
	.section .note.GNU-stack,"",%progbits
