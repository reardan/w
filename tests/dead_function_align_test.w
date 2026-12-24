# wbuild: arch_only=x64
/*
Dead-function elimination keeps what a function aligned
(docs/projects/dead_functions.md; compiler/relocate.w, rlc_layout).

An asm_native template may align a label with .balign / .p2align
(grammar/inline_asm_template.w). The padding is counted from the
position the function was emitted at, so a function that holds one may
only move by a multiple of 16 bytes when the functions before it are
dropped. The three functions below each return the address of a label
aligned to 16; the unreached functions between them have different
sizes, so without that rule at most one of the three could still be
aligned after the layout.
*/
import lib.lib
import lib.assert


int dead_before(int x): return x + 1001


int aligned_a():
	int at = 0
	asm_native:
		output rax:8 = &at
		"jmp 2f"
		".p2align 4"
		"1: nop"
		"2: leaq 1b(%rip), %rax"
	return at


int dead_between_a(int x, int y): return x * 3 + y + 1002


int aligned_b():
	int at = 0
	asm_native:
		output rax:8 = &at
		"jmp 2f"
		".balign 16"
		"1: nop"
		"2: leaq 1b(%rip), %rax"
	return at


int dead_between_b(int x, int y, int z):
	if (x > y): return z
	return x + y + z + 1003


int aligned_c():
	int at = 0
	asm_native:
		output rax:8 = &at
		"jmp 2f"
		".p2align 4, 0x90"
		"1: nop"
		"2: leaq 1b(%rip), %rax"
	return at


int main():
	asserts(c"first aligned label", (aligned_a() & 15) == 0)
	asserts(c"second aligned label", (aligned_b() & 15) == 0)
	asserts(c"third aligned label", (aligned_c() & 15) == 0)
	asserts(c"three different functions", (aligned_a() != aligned_b()) && (aligned_b() != aligned_c()))
	println(c"dead_function_align_test OK")
	return 0
