# Machine code the compiler cannot read counts as every effect: an asm
# body chosen for the target, raw_asm and asm_native (compiler/effects.w).
# expect_fail
# expect_stderr: function 'asm_one' is marked @no_io but has an asm body, which is treated as every effect
# expect_stderr: function 'raw' is marked @no_alloc but contains raw_asm, which is treated as every effect
# expect_stderr: function 'calls_asm' is marked @pure but calls 'plain_asm', which performs I/O (asm body)
# expect_stderr: function 'calls_raw' is marked @no_alloc but calls 'plain_raw', which allocates (raw_asm)
# reject_stderr: function 'other_target'
import lib.lib


@no_io
int asm_one():
	asm x86:
		"mov eax,1; ret"
	asm x64:
		"mov eax,1; ret"
	return 0


@no_alloc
int raw(int n):
	raw_asm(c"\x90")
	return n


int plain_asm():
	asm x86:
		"mov eax,1; ret"
	asm x64:
		"mov eax,1; ret"
	return 0


@pure
int calls_asm():
	return plain_asm()


int plain_raw(int n):
	raw_asm(c"\x90")
	return n


@no_alloc
int calls_raw():
	return plain_raw(2)


# An asm block for another target is not this build's body.
@pure
int other_target():
	asm arm64:
		"movz x0,#1; ret"
	return 1


int main():
	return asm_one() + raw(1) + calls_asm() + calls_raw() + other_target()
# wbuild: fixture_group=effects_error_test
