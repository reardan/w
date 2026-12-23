/*
Division-check fixture (K3, docs/projects/division_check.md): each case
divides by a zero the compiler cannot see, so the default --div-check=on
build must stop in __w_div_trap with 'division by zero', a stack trace
naming the case, and exit status 1, on every target. The case is argv[1].
The div_trap_* targets below run every case on x86, x64, arm64 (qemu)
and wasm, assert through 'inspect --disasm' where the check is and is
not emitted, and build the --div-check=off twin, which must keep the
hardware's behaviour (SIGFPE on the x86 family). div_trap_test also
compiles the fixture for x64, arm64 and wasm without running it, so the
other back ends' check emitters are reached under the 'tests' umbrella.
*/
# wbuild: target=div_trap_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x86 tests/div_trap_fixture.w -o bin/div_trap_fixture"
# wbuild: step="bin/div_trap_fixture div" expect_status=1 expect_stderr="division by zero\nstack trace (most recent call first):\n  at __w_div_trap (" expect_stderr="at case_div (" expect_stderr="tests/div_trap_fixture.w:92)" expect_stderr="at main ("
# wbuild: step="bin/div_trap_fixture mod" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod ("
# wbuild: step="bin/div_trap_fixture udiv" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_udiv ("
# wbuild: step="bin/div_trap_fixture umod" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_umod ("
# wbuild: step="bin/div_trap_fixture div_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_div_assign ("
# wbuild: step="bin/div_trap_fixture mod_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod_assign ("
# wbuild: step="bin/div_trap_fixture literal" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_literal ("
# wbuild: step="bin/div_trap_fixture inlined" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_inlined (" reject_stderr="at ratio ("
# wbuild: step="bin/div_trap_fixture loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="division by zero\nstack trace" expect_stderr="at case_loop ("
# wbuild: step="bin/div_trap_fixture none" expect_stdout="no case ran"
# wbuild: step="bin/wv2 x86 --streaming tests/div_trap_fixture.w -o bin/div_trap_fixture_streaming"
# wbuild: step="bin/div_trap_fixture_streaming div" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_div ("
# wbuild: step="bin/div_trap_fixture_streaming mod_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod_assign ("
# wbuild: step="bin/div_trap_fixture_streaming umod" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_umod ("
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture --disasm case_div" expect_stdout="test eax,eax" expect_stdout="call" expect_stdout="cmp ebx,-1" expect_stdout="idiv ebx"
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture --disasm case_udiv" expect_stdout="test eax,eax" expect_stdout="call" expect_stdout="div ebx" reject_stdout="cmp ebx,-1"
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture --disasm constant_divisors" expect_stdout="idiv ebx" reject_stdout="call" reject_stdout="test eax,eax" reject_stdout="cmp ebx,-1"
# wbuild: step="bin/wv2 x86 --div-check=off --overflow=wrap tests/div_trap_fixture.w -o bin/div_trap_fixture_off"
# wbuild: step="bin/div_trap_fixture_off div" expect_signal reject_stderr="division by zero"
# wbuild: step="bin/div_trap_fixture_off umod" expect_signal reject_stderr="division by zero"
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture_off --disasm case_div" expect_stdout="idiv ebx" reject_stdout="call" reject_stdout="test eax,eax" reject_stdout="cmp ebx,-1"
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture_off --disasm case_udiv" expect_stdout="div ebx" reject_stdout="call" reject_stdout="test eax,eax"
# wbuild: step="bin/wv2 --div-check=off x86 tests/div_trap_fixture.w --div-check=on -o bin/div_trap_fixture_last_on"
# wbuild: step="bin/div_trap_fixture_last_on div" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wv2 --div-check=maybe tests/div_trap_fixture.w -o bin/div_trap_fixture_bad" expect_fail expect_stderr="unrecognized option: '--div-check=maybe'"
# wbuild: step="bin/wv2 x64 tests/div_trap_fixture.w -o bin/div_trap_fixture_cc64"
# wbuild: step="bin/wv2 arm64 tests/div_trap_fixture.w -o bin/div_trap_fixture_cc_arm64"
# wbuild: step="bin/wv2 wasm tests/div_trap_fixture.w -o bin/div_trap_fixture_cc.wasm"
# wbuild: target=div_trap_x64_test tag=tests_x64 dep=wv2
# wbuild: step="bin/wv2 x64 tests/div_trap_fixture.w -o bin/div_trap_fixture64"
# wbuild: step="bin/div_trap_fixture64 div" expect_status=1 expect_stderr="division by zero\nstack trace (most recent call first):\n  at __w_div_trap (" expect_stderr="at case_div (" expect_stderr="tests/div_trap_fixture.w:92)" expect_stderr="at main ("
# wbuild: step="bin/div_trap_fixture64 mod" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod ("
# wbuild: step="bin/div_trap_fixture64 udiv" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_udiv ("
# wbuild: step="bin/div_trap_fixture64 umod" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_umod ("
# wbuild: step="bin/div_trap_fixture64 div_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_div_assign ("
# wbuild: step="bin/div_trap_fixture64 mod_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod_assign ("
# wbuild: step="bin/div_trap_fixture64 literal" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_literal ("
# wbuild: step="bin/div_trap_fixture64 inlined" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_inlined (" reject_stderr="at ratio ("
# wbuild: step="bin/div_trap_fixture64 loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="division by zero\nstack trace" expect_stderr="at case_loop ("
# wbuild: step="bin/wv2 x64 --streaming tests/div_trap_fixture.w -o bin/div_trap_fixture64_streaming"
# wbuild: step="bin/div_trap_fixture64_streaming div" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_div ("
# wbuild: step="bin/div_trap_fixture64_streaming mod_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod_assign ("
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture64 --disasm case_div" expect_stdout="test rax,rax" expect_stdout="call" expect_stdout="cmp rbx,-1" expect_stdout="idiv rbx"
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture64 --disasm case_inlined" expect_stdout="idiv rbx" expect_stdout="test rax,rax"
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture64 --disasm constant_divisors" expect_stdout="idiv rbx" reject_stdout="call" reject_stdout="test rax,rax" reject_stdout="cmp rbx,-1"
# wbuild: step="bin/wv2 x64 --div-check=off --overflow=wrap tests/div_trap_fixture.w -o bin/div_trap_fixture64_off"
# wbuild: step="bin/div_trap_fixture64_off div" expect_signal reject_stderr="division by zero"
# wbuild: step="bin/wv2 inspect bin/div_trap_fixture64_off --disasm case_div" expect_stdout="idiv rbx" reject_stdout="call" reject_stdout="test rax,rax" reject_stdout="cmp rbx,-1"
# wbuild: target=div_trap_arm64_test tag=tests_arm64 dep=wv2 dep=wrun
# wbuild: step="bin/wv2 arm64 tests/div_trap_fixture.w -o bin/div_trap_fixture_arm64"
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 div" expect_status=1 expect_stderr="division by zero\nstack trace (most recent call first):\n  at __w_div_trap (" expect_stderr="at case_div (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 mod" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod ("
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 udiv" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_udiv ("
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 umod" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_umod ("
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 div_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_div_assign ("
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 mod_assign" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_mod_assign ("
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 literal" expect_status=1 expect_stderr="division by zero\nstack trace" expect_stderr="at case_literal ("
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 inlined" expect_status=1 expect_stderr="division by zero\nstack trace"
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64 loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="division by zero\nstack trace" expect_stderr="at case_loop ("
# wbuild: step="bin/wv2 arm64 --div-check=off --overflow=wrap tests/div_trap_fixture.w -o bin/div_trap_fixture_arm64_off"
# wbuild: step="bin/wrun arm64 bin/div_trap_fixture_arm64_off div" expect_stderr="no trap: 0" reject_stderr="division by zero"
# wbuild: target=div_trap_wasm_test tag=tests_wasm dep=wv2 dep=wrun
# wbuild: step="bin/wv2 wasm tests/div_trap_fixture.w -o bin/div_trap_fixture.wasm"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm div" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm mod" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm udiv" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm umod" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm div_assign" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm mod_assign" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm literal" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm inlined" expect_status=1 expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="division by zero"
# wbuild: step="bin/wrun wasm bin/div_trap_fixture.wasm none" expect_stdout="no case ran"
import lib.lib


int case_div(int a, int b):
	return a / b


int case_mod(int a, int b):
	return a % b


uint case_udiv(uint a, uint b):
	return a / b


uint case_umod(uint a, uint b):
	return a % b


int case_div_assign(int a, int b):
	a /= b
	return a


int case_mod_assign(int a, int b):
	a %= b
	return a


# A literal zero divisor is not a compile error inside a function body;
# it reaches the same trap.
int case_literal(int a):
	return a / 0


# Small enough to be inlined at a call site in a loop: the trap is then
# reported in the caller's frame, with no frame for ratio.
int ratio(int a, int b):
	return a / b


int case_inlined(int a, int b):
	int total = 0
	for i in range(4):
		total = total + ratio(a + i, b)
	return total


# i, total and the divisor live in registers across the loop; the
# divisor reaches zero on the fourth iteration.
int case_loop(int n):
	int total = 0
	for i in range(n):
		int d = 3 - i
		if (d == 0): print_int(c"loop reached ", i)
		total = total + (100 + i) / d + (100 + i) % d
	return total


# Every divisor is a non-zero constant other than -1: no check at all.
# 1 << 40 is outside int32 on a 64-bit word and 256 on a 32-bit one.
# wraps: the shift by 40 passes a 32-bit word on purpose, and the disassembly steps assert that the function holds no call.
# (The --div-check=off builds above name --overflow=wrap for the same reason: --overflow=trap
# keeps the check of the minimum divided by -1, and their steps assert that no check is left.)
@wrapping
int constant_divisors(int a):
	return a / 10 + a % 10 + a / sizeof(int) + a % (2 * 3) + a / -7 + a / (1 << 40)


int main(int argc, int argv):
	char** args = cast(char**, argv)
	char* name = c"none"
	if (argc > 1): name = args[1]
	# argc - argc: a zero no fold can see
	int zero = argc - argc
	int result = constant_divisors(argc)
	if (strcmp(name, c"div") == 0): result = case_div(100, zero)
	else if (strcmp(name, c"mod") == 0): result = case_mod(100, zero)
	else if (strcmp(name, c"udiv") == 0): result = cast(int, case_udiv(100, zero))
	else if (strcmp(name, c"umod") == 0): result = cast(int, case_umod(100, zero))
	else if (strcmp(name, c"div_assign") == 0): result = case_div_assign(100, zero)
	else if (strcmp(name, c"mod_assign") == 0): result = case_mod_assign(100, zero)
	else if (strcmp(name, c"literal") == 0): result = case_literal(100)
	else if (strcmp(name, c"inlined") == 0): result = case_inlined(100, zero)
	else if (strcmp(name, c"loop") == 0): result = case_loop(10)
	else:
		println(c"no case ran")
		return 0
	print_int(c"no trap: ", result)
	return 0
