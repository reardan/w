# An asm_native block is machine code the compiler does not read: every
# effect (compiler/effects.w). The statement is x86-64 only.
# wfixture: x64
# expect_fail
# expect_stderr: function 'increments' is marked @pure but contains an asm_native block, which is treated as every effect
# expect_stderr: function 'calls_native' is marked @no_alloc but calls 'plain_native', which allocates (asm_native block)
import lib.lib


@pure
int increments(int v):
	int out = 0
	asm_native:
		input rax = v
		output rax:8 = &out
		"incq %rax"
	return out


int plain_native(int v):
	int out = 0
	asm_native:
		input rax = v
		output rax:8 = &out
		"incq %rax"
	return out


@no_alloc
int calls_native():
	return plain_native(1)


int main():
	return increments(1) + calls_native()
# wbuild: fixture_group=effects_error_test
