# wbuild: target=crash_default_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x86 tests/crash_default_null_fixture.w -o bin/crash_default_null"
# wbuild: step="bin/crash_default_null" expect_status=139 expect_stderr="fatal signal: SIGSEGV (invalid memory reference), pc=0x" expect_stderr=", faulting address 0x00000000\nstack trace (most recent call first):\n  at crash_deep (" expect_stderr="crash_default_null_fixture.w:43)\n  at crash_mid (" expect_stderr="crash_default_null_fixture.w:47)\n  at main (" expect_stderr="crash_default_null_fixture.w:51)\n" reject_stderr="registers:" reject_stderr="heuristic"
# wbuild: step="bin/crash_default_null" env="W_CRASH_TRACE=0" expect_status=139 reject_stderr="fatal signal" reject_stderr="stack trace"
# wbuild: step="bin/wv2 x86 --no-crash-handler tests/crash_default_null_fixture.w -o bin/crash_default_null_off"
# wbuild: step="bin/crash_default_null_off" expect_status=139 reject_stderr="fatal signal" reject_stderr="stack trace"
# wbuild: step="bin/wv2 x86 --no-asm tests/crash_default_null_fixture.w -o bin/crash_default_null_noasm"
# wbuild: step="bin/crash_default_null_noasm" expect_status=139 reject_stderr="fatal signal" reject_stderr="stack trace"
# wbuild: step="bin/wv2 x86 tests/crash_default_div_zero_fixture.w -o bin/crash_default_div_zero"
# wbuild: step="bin/crash_default_div_zero" expect_status=136 expect_stderr="fatal signal: SIGFPE (arithmetic exception), pc=0x" expect_stderr="\nstack trace (most recent call first):\n  at crash_divide (" expect_stderr="crash_default_div_zero_fixture.w:12)\n  at main (" expect_stderr="crash_default_div_zero_fixture.w:16)\n" reject_stderr="faulting address"
# wbuild: step="bin/wv2 x86 tests/crash_default_stack_overflow_fixture.w -o bin/crash_default_stack_overflow"
# wbuild: step="bin/crash_default_stack_overflow" expect_status=139 expect_stderr="fatal signal: SIGSEGV (invalid memory reference), pc=0x" expect_stderr="\nnote: the faulting address is next to the stack pointer: likely a stack overflow\nstack trace (most recent call first):\n  at crash_recurse (" expect_stderr="crash_default_stack_overflow_fixture.w:17)\n  ... 127 more at the same call site\n  ... trace truncated\n"
# wbuild: target=crash_default_x64_test tag=tests_x64 dep=wv2
# wbuild: step="bin/wv2 x64 tests/crash_default_null_fixture.w -o bin/crash_default_null64"
# wbuild: step="bin/crash_default_null64" expect_status=139 expect_stderr="fatal signal: SIGSEGV (invalid memory reference), pc=0x" expect_stderr=", faulting address 0x0000000000000000\nstack trace (most recent call first):\n  at crash_deep (" expect_stderr="crash_default_null_fixture.w:43)\n  at crash_mid (" expect_stderr="crash_default_null_fixture.w:47)\n  at main (" expect_stderr="crash_default_null_fixture.w:51)\n" reject_stderr="registers:" reject_stderr="heuristic"
# wbuild: step="bin/crash_default_null64" env="W_CRASH_TRACE=0" expect_status=139 reject_stderr="fatal signal" reject_stderr="stack trace"
# wbuild: step="bin/wv2 x64 --no-crash-handler tests/crash_default_null_fixture.w -o bin/crash_default_null_off64"
# wbuild: step="bin/crash_default_null_off64" expect_status=139 reject_stderr="fatal signal" reject_stderr="stack trace"
# wbuild: step="bin/wv2 x64 --no-asm tests/crash_default_null_fixture.w -o bin/crash_default_null_noasm64"
# wbuild: step="bin/crash_default_null_noasm64" expect_status=139 reject_stderr="fatal signal" reject_stderr="stack trace"
# wbuild: step="bin/wv2 x64 tests/crash_default_div_zero_fixture.w -o bin/crash_default_div_zero64"
# wbuild: step="bin/crash_default_div_zero64" expect_status=136 expect_stderr="fatal signal: SIGFPE (arithmetic exception), pc=0x" expect_stderr="\nstack trace (most recent call first):\n  at crash_divide (" expect_stderr="crash_default_div_zero_fixture.w:12)\n  at main (" expect_stderr="crash_default_div_zero_fixture.w:16)\n" reject_stderr="faulting address"
# wbuild: step="bin/wv2 x64 tests/crash_default_stack_overflow_fixture.w -o bin/crash_default_stack_overflow64"
# wbuild: step="bin/crash_default_stack_overflow64" expect_status=139 expect_stderr="fatal signal: SIGSEGV (invalid memory reference), pc=0x" expect_stderr="\nnote: the faulting address is next to the stack pointer: likely a stack overflow\nstack trace (most recent call first):\n  at crash_recurse (" expect_stderr="crash_default_stack_overflow_fixture.w:17)\n  ... 127 more at the same call site\n  ... trace truncated\n"
/*
The default crash report (lib/crash_default.w, docs/projects/
rust_gap_plan.md W0.2): a null-pointer read three calls deep in a
program that installs nothing itself. The targets above assert that the
default-mode binary prints the signal, the faulting address and an exact
stack trace and still dies of SIGSEGV (status 139), and that
W_CRASH_TRACE=0, --no-crash-handler and --no-asm each leave the bare
signal death. They also run the divide-by-zero and stack-overflow
fixtures (tests/crash_default_div_zero_fixture.w,
tests/crash_default_stack_overflow_fixture.w).

The line numbers of the three functions are part of the assertions.
*/
import lib.lib


int crash_deep(int depth):
	int* p = cast(int*, 0)
	return p[0] + depth


int crash_mid():
	return crash_deep(3)


int main(int argc, int argv):
	return crash_mid()
