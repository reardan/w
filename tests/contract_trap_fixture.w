/*
Contract-clause fixture (K1, docs/projects/contracts.md): each case
breaks one clause, so the default --contracts=on build must stop in
__w_contract_trap with the clause's kind and source text, the function,
the file and the clause's line, then a stack trace, and exit status 1,
on every target. The case is argv[1]. The contract_trap_* targets below
run every case on x86, x64, arm64 (qemu) and wasm (which prints the
report without a trace), under both front ends, assert through 'inspect
--disasm' that the check is one compare and a cold call and that
--contracts=off leaves nothing, and run the off build, in which no case
stops. contract_trap_test also compiles the fixture for arm64, wasm,
arm64_darwin and win64 without running it, so every back end's emitter
is reached under the 'tests' umbrella, and compiles
tests/contract_freestanding_fixture.w as a --freestanding object, where
a failed clause is 'ud2'.
*/
# wbuild: target=contract_trap_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x86 tests/contract_trap_fixture.w -o bin/contract_trap_fixture"
# wbuild: step="bin/contract_trap_fixture requires" expect_status=1 expect_stderr="requires failed: n >= 0\n  in guarded_root (" expect_stderr="stack trace (most recent call first):\n  at __w_contract_trap (" expect_stderr="at guarded_root (" expect_stderr="at main ("
# wbuild: step="bin/contract_trap_fixture early" expect_status=1 expect_stderr="ensures failed: result > 0\n  in early_exit (" expect_stderr="at early_exit ("
# wbuild: step="bin/contract_trap_fixture late" expect_status=1 expect_stderr="ensures failed: result > 0\n  in late_exit (" expect_stderr="at late_exit ("
# wbuild: step="bin/contract_trap_fixture fall" expect_status=1 expect_stderr="ensures failed: trap_total > 100\n  in fall_through (" expect_stderr="at fall_through ("
# wbuild: step="bin/contract_trap_fixture second" expect_status=1 expect_stderr="ensures failed: result < 10\n  in second_clause (" expect_stderr="at second_clause ("
# wbuild: step="bin/contract_trap_fixture method" expect_status=1 expect_stderr="requires failed: amount <= c.value\n  in counter_take (" expect_stderr="at counter_take ("
# wbuild: step="bin/contract_trap_fixture generic" expect_status=1 expect_stderr="ensures failed: result != first\n  in other_of$int (" expect_stderr="at other_of$int ("
# wbuild: step="bin/contract_trap_fixture defer" expect_status=1 expect_stderr="deferred ran\nensures failed: trap_total == 0\n  in with_defer (" expect_stderr="at with_defer ("
# wbuild: step="bin/contract_trap_fixture lines" expect_status=1 expect_stderr="requires failed: (a > 0) && (b > 0)\n  in two_lines (" expect_stderr="at two_lines ("
# wbuild: step="bin/contract_trap_fixture inlined" expect_status=1 expect_stderr="requires failed: x != 0\n  in tiny ("
# wbuild: step="bin/contract_trap_fixture none" expect_stdout="no case ran"
# wbuild: step="bin/contract_trap_fixture requires" expect_status=1 expect_stderr="tests/contract_trap_fixture.w:135)\nstack trace"
# wbuild: step="bin/wv2 x86 --streaming tests/contract_trap_fixture.w -o bin/contract_trap_fixture_streaming"
# wbuild: step="bin/contract_trap_fixture_streaming requires" expect_status=1 expect_stderr="requires failed: n >= 0\n  in guarded_root (" expect_stderr="stack trace (most recent call first):\n  at __w_contract_trap (" expect_stderr="at guarded_root (" expect_stderr="at main ("
# wbuild: step="bin/contract_trap_fixture_streaming early" expect_status=1 expect_stderr="ensures failed: result > 0\n  in early_exit (" expect_stderr="at early_exit ("
# wbuild: step="bin/contract_trap_fixture_streaming late" expect_status=1 expect_stderr="ensures failed: result > 0\n  in late_exit (" expect_stderr="at late_exit ("
# wbuild: step="bin/contract_trap_fixture_streaming fall" expect_status=1 expect_stderr="ensures failed: trap_total > 100\n  in fall_through (" expect_stderr="at fall_through ("
# wbuild: step="bin/contract_trap_fixture_streaming second" expect_status=1 expect_stderr="ensures failed: result < 10\n  in second_clause (" expect_stderr="at second_clause ("
# wbuild: step="bin/contract_trap_fixture_streaming method" expect_status=1 expect_stderr="requires failed: amount <= c.value\n  in counter_take (" expect_stderr="at counter_take ("
# wbuild: step="bin/contract_trap_fixture_streaming generic" expect_status=1 expect_stderr="ensures failed: result != first\n  in other_of$int (" expect_stderr="at other_of$int ("
# wbuild: step="bin/contract_trap_fixture_streaming defer" expect_status=1 expect_stderr="deferred ran\nensures failed: trap_total == 0\n  in with_defer (" expect_stderr="at with_defer ("
# wbuild: step="bin/contract_trap_fixture_streaming lines" expect_status=1 expect_stderr="requires failed: (a > 0) && (b > 0)\n  in two_lines (" expect_stderr="at two_lines ("
# wbuild: step="bin/contract_trap_fixture_streaming inlined" expect_status=1 expect_stderr="requires failed: x != 0\n  in tiny ("
# wbuild: step="bin/contract_trap_fixture_streaming none" expect_stdout="no case ran"
# wbuild: step="bin/wv2 x86 --ast-required tests/contract_trap_fixture.w -o bin/contract_trap_fixture_required"
# wbuild: step="bin/contract_trap_fixture_required late" expect_status=1 expect_stderr="ensures failed: result > 0\n  in late_exit ("
# wbuild: step="bin/wv2 x86 --inline tests/contract_trap_fixture.w -o bin/contract_trap_fixture_inline"
# wbuild: step="bin/contract_trap_fixture_inline inlined" expect_status=1 expect_stderr="requires failed: x != 0\n  in tiny (" expect_stderr="at main (" reject_stderr="at tiny ("
# wbuild: step="bin/wv2 inspect bin/contract_trap_fixture --disasm guarded_add" expect_stdout="cmp " expect_stdout="call" expect_stdout="add "
# wbuild: step="bin/wv2 x86 --contracts=off tests/contract_trap_fixture.w -o bin/contract_trap_fixture_off"
# wbuild: step="bin/contract_trap_fixture_off requires" expect_stderr="no trap: " reject_stderr="requires failed"
# wbuild: step="bin/contract_trap_fixture_off late" expect_stderr="no trap: " reject_stderr="ensures failed"
# wbuild: step="bin/wv2 inspect bin/contract_trap_fixture_off --disasm guarded_add" expect_stdout="add " reject_stdout="call" reject_stdout="cmp " reject_stdout="test "
# wbuild: step="bin/wv2 --contracts=off x86 tests/contract_trap_fixture.w --contracts=on -o bin/contract_trap_fixture_last_on"
# wbuild: step="bin/contract_trap_fixture_last_on requires" expect_status=1 expect_stderr="requires failed: n >= 0"
# wbuild: step="bin/wv2 --contracts=maybe tests/contract_trap_fixture.w -o bin/contract_trap_fixture_bad" expect_fail expect_stderr="unrecognized option: '--contracts=maybe'"
# wbuild: step="bin/wv2 x64 tests/contract_trap_fixture.w -o bin/contract_trap_fixture_cc64"
# wbuild: step="bin/wv2 arm64 tests/contract_trap_fixture.w -o bin/contract_trap_fixture_cc_arm64"
# wbuild: step="bin/wv2 wasm tests/contract_trap_fixture.w -o bin/contract_trap_fixture_cc.wasm"
# wbuild: step="bin/wv2 arm64_darwin tests/contract_trap_fixture.w -o bin/contract_trap_fixture_cc_darwin"
# wbuild: step="bin/wv2 win64 tests/contract_trap_fixture.w -o bin/contract_trap_fixture_cc.exe"
# wbuild: step="bin/wv2 x86 symbols --json tests/contract_trap_fixture.w" expect_stdout="\"arch\": \"x86\", \"requires\": [\"n >= 0\"]" expect_stdout="\"ensures\": [\"result > 0\", \"result < 10\"]" expect_stdout="\"requires\": [\"amount > 0\", \"amount <= c.value\"]" expect_stdout="\"requires\": [\"(a > 0) && (b > 0)\"]" expect_stdout="\"name\": \"other_of$int\"" expect_stdout="\"ensures\": [\"result != first\"]" expect_stdout="\"column\": 6, \"arch\": \"x86\"}" reject_stdout="\"requires\": []" reject_stdout="\"ensures\": []"
# wbuild: step="bin/wv2 x86 --stats tests/contract_trap_fixture.w -o bin/contract_trap_fixture_stats" expect_stderr="contracts: checks emitted: "
# wbuild: step="bin/wv2 check --all-errors tests/contract_recovery_fixture.w" expect_fail expect_stderr="Cannot find symbol: 'missing_one'" expect_stderr="Cannot find symbol: 'missing_two'" expect_stderr="Cannot find symbol: 'missing_three'" reject_stderr="clause must" reject_stderr="is not available" reject_stderr="unexpected"
# wbuild: step="bin/wv2 x64 --emit=obj --freestanding tests/contract_freestanding_fixture.w -o bin/contract_freestanding_fixture.o"
# wbuild: step="bin/wv2 inspect bin/contract_freestanding_fixture.o --disasm guarded" expect_stdout="jge " expect_stdout="jg " reject_stdout="call"
# wbuild: target=contract_trap_x64_test tag=tests_x64 dep=wv2
# wbuild: step="bin/wv2 x64 tests/contract_trap_fixture.w -o bin/contract_trap_fixture64"
# wbuild: step="bin/contract_trap_fixture64 requires" expect_status=1 expect_stderr="requires failed: n >= 0\n  in guarded_root (" expect_stderr="stack trace (most recent call first):\n  at __w_contract_trap (" expect_stderr="at guarded_root (" expect_stderr="at main ("
# wbuild: step="bin/contract_trap_fixture64 early" expect_status=1 expect_stderr="ensures failed: result > 0\n  in early_exit (" expect_stderr="at early_exit ("
# wbuild: step="bin/contract_trap_fixture64 late" expect_status=1 expect_stderr="ensures failed: result > 0\n  in late_exit (" expect_stderr="at late_exit ("
# wbuild: step="bin/contract_trap_fixture64 fall" expect_status=1 expect_stderr="ensures failed: trap_total > 100\n  in fall_through (" expect_stderr="at fall_through ("
# wbuild: step="bin/contract_trap_fixture64 second" expect_status=1 expect_stderr="ensures failed: result < 10\n  in second_clause (" expect_stderr="at second_clause ("
# wbuild: step="bin/contract_trap_fixture64 method" expect_status=1 expect_stderr="requires failed: amount <= c.value\n  in counter_take (" expect_stderr="at counter_take ("
# wbuild: step="bin/contract_trap_fixture64 generic" expect_status=1 expect_stderr="ensures failed: result != first\n  in other_of$int (" expect_stderr="at other_of$int ("
# wbuild: step="bin/contract_trap_fixture64 defer" expect_status=1 expect_stderr="deferred ran\nensures failed: trap_total == 0\n  in with_defer (" expect_stderr="at with_defer ("
# wbuild: step="bin/contract_trap_fixture64 lines" expect_status=1 expect_stderr="requires failed: (a > 0) && (b > 0)\n  in two_lines (" expect_stderr="at two_lines ("
# wbuild: step="bin/contract_trap_fixture64 inlined" expect_status=1 expect_stderr="requires failed: x != 0\n  in tiny ("
# wbuild: step="bin/contract_trap_fixture64 none" expect_stdout="no case ran"
# wbuild: step="bin/wv2 x64 --streaming tests/contract_trap_fixture.w -o bin/contract_trap_fixture64_streaming"
# wbuild: step="bin/contract_trap_fixture64_streaming requires" expect_status=1 expect_stderr="requires failed: n >= 0\n  in guarded_root (" expect_stderr="stack trace (most recent call first):\n  at __w_contract_trap (" expect_stderr="at guarded_root (" expect_stderr="at main ("
# wbuild: step="bin/contract_trap_fixture64_streaming early" expect_status=1 expect_stderr="ensures failed: result > 0\n  in early_exit (" expect_stderr="at early_exit ("
# wbuild: step="bin/contract_trap_fixture64_streaming late" expect_status=1 expect_stderr="ensures failed: result > 0\n  in late_exit (" expect_stderr="at late_exit ("
# wbuild: step="bin/contract_trap_fixture64_streaming fall" expect_status=1 expect_stderr="ensures failed: trap_total > 100\n  in fall_through (" expect_stderr="at fall_through ("
# wbuild: step="bin/contract_trap_fixture64_streaming second" expect_status=1 expect_stderr="ensures failed: result < 10\n  in second_clause (" expect_stderr="at second_clause ("
# wbuild: step="bin/contract_trap_fixture64_streaming method" expect_status=1 expect_stderr="requires failed: amount <= c.value\n  in counter_take (" expect_stderr="at counter_take ("
# wbuild: step="bin/contract_trap_fixture64_streaming generic" expect_status=1 expect_stderr="ensures failed: result != first\n  in other_of$int (" expect_stderr="at other_of$int ("
# wbuild: step="bin/contract_trap_fixture64_streaming defer" expect_status=1 expect_stderr="deferred ran\nensures failed: trap_total == 0\n  in with_defer (" expect_stderr="at with_defer ("
# wbuild: step="bin/contract_trap_fixture64_streaming lines" expect_status=1 expect_stderr="requires failed: (a > 0) && (b > 0)\n  in two_lines (" expect_stderr="at two_lines ("
# wbuild: step="bin/contract_trap_fixture64_streaming inlined" expect_status=1 expect_stderr="requires failed: x != 0\n  in tiny ("
# wbuild: step="bin/contract_trap_fixture64_streaming none" expect_stdout="no case ran"
# wbuild: step="bin/wv2 inspect bin/contract_trap_fixture64 --disasm guarded_add" expect_stdout="call" expect_stdout="add "
# wbuild: step="bin/wv2 x64 --contracts=off tests/contract_trap_fixture.w -o bin/contract_trap_fixture64_off"
# wbuild: step="bin/contract_trap_fixture64_off requires" expect_stderr="no trap: " reject_stderr="requires failed"
# wbuild: step="bin/wv2 inspect bin/contract_trap_fixture64_off --disasm guarded_add" expect_stdout="add " reject_stdout="call" reject_stdout="cmp " reject_stdout="test "
# wbuild: target=contract_trap_arm64_test tag=tests_arm64 dep=wv2 dep=wrun
# wbuild: step="bin/wv2 arm64 tests/contract_trap_fixture.w -o bin/contract_trap_fixture_arm64"
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 requires" expect_status=1 expect_stderr="requires failed: n >= 0\n  in guarded_root (" expect_stderr="stack trace (most recent call first):\n  at __w_contract_trap (" expect_stderr="at guarded_root (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 early" expect_status=1 expect_stderr="ensures failed: result > 0\n  in early_exit (" expect_stderr="at early_exit ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 late" expect_status=1 expect_stderr="ensures failed: result > 0\n  in late_exit (" expect_stderr="at late_exit ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 fall" expect_status=1 expect_stderr="ensures failed: trap_total > 100\n  in fall_through (" expect_stderr="at fall_through ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 second" expect_status=1 expect_stderr="ensures failed: result < 10\n  in second_clause (" expect_stderr="at second_clause ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 method" expect_status=1 expect_stderr="requires failed: amount <= c.value\n  in counter_take (" expect_stderr="at counter_take ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 generic" expect_status=1 expect_stderr="ensures failed: result != first\n  in other_of$int (" expect_stderr="at other_of$int ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 defer" expect_status=1 expect_stderr="deferred ran\nensures failed: trap_total == 0\n  in with_defer (" expect_stderr="at with_defer ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 lines" expect_status=1 expect_stderr="requires failed: (a > 0) && (b > 0)\n  in two_lines (" expect_stderr="at two_lines ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 inlined" expect_status=1 expect_stderr="requires failed: x != 0\n  in tiny ("
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64 none" expect_stdout="no case ran"
# wbuild: step="bin/wv2 arm64 --contracts=off tests/contract_trap_fixture.w -o bin/contract_trap_fixture_arm64_off"
# wbuild: step="bin/wrun arm64 bin/contract_trap_fixture_arm64_off requires" expect_stderr="no trap: " reject_stderr="requires failed"
# wbuild: target=contract_trap_wasm_test tag=tests_wasm dep=wv2 dep=wrun
# wbuild: step="bin/wv2 wasm tests/contract_trap_fixture.w -o bin/contract_trap_fixture.wasm"
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm requires" expect_status=1 expect_stderr="requires failed: n >= 0\n  in guarded_root ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm early" expect_status=1 expect_stderr="ensures failed: result > 0\n  in early_exit ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm late" expect_status=1 expect_stderr="ensures failed: result > 0\n  in late_exit ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm fall" expect_status=1 expect_stderr="ensures failed: trap_total > 100\n  in fall_through ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm second" expect_status=1 expect_stderr="ensures failed: result < 10\n  in second_clause ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm method" expect_status=1 expect_stderr="requires failed: amount <= c.value\n  in counter_take ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm generic" expect_status=1 expect_stderr="ensures failed: result != first\n  in other_of$int ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm defer" expect_status=1 expect_stderr="deferred ran\nensures failed: trap_total == 0\n  in with_defer ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm lines" expect_status=1 expect_stderr="requires failed: (a > 0) && (b > 0)\n  in two_lines ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm inlined" expect_status=1 expect_stderr="requires failed: x != 0\n  in tiny ("
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture.wasm none" expect_stdout="no case ran"
# wbuild: step="bin/wv2 wasm --contracts=off tests/contract_trap_fixture.w -o bin/contract_trap_fixture_off.wasm"
# wbuild: step="bin/wrun wasm bin/contract_trap_fixture_off.wasm requires" expect_stderr="no trap: " reject_stderr="requires failed"
import lib.lib


int trap_total


struct counter:
	int value


int guarded_root(int n):
	requires n >= 0
	int r = 0
	while ((r + 1) * (r + 1) <= n): r = r + 1
	return r


int early_exit(int x):
	ensures result > 0
	if (x < 0): return x
	return x + 1


int late_exit(int x):
	ensures result > 0
	if (x > 100): return x
	int y = x - 1
	return y


void fall_through(int x):
	ensures trap_total > 100
	trap_total = trap_total + x


int second_clause(int x):
	ensures result > 0
	ensures result < 10
	return x


int counter_take(counter* c, int amount):
	requires amount > 0
	requires amount <= c.value
	c.value = c.value - amount
	return c.value


T other_of[T](T first, T second):
	ensures result != first
	return second


void deferred_note():
	trap_total = trap_total + 1
	println2(c"deferred ran")


# The deferred statement runs before the clause is checked, and the
# clause sees what it left behind.
int with_defer(int x):
	ensures trap_total == 0
	defer deferred_note()
	return x


int two_lines(int a, int b):
	requires (a > 0) &&
		(b > 0)
	return a + b


# Small enough to be emitted in place of its call: the check goes with it
int tiny(int x):
	requires x != 0
	return x + 1


# One compare and one cold call when the checks are on, nothing when off
# (the inspect --disasm steps above)
# wraps: the steps count the calls in this function; a checked sum would add one under --overflow=trap
@wrapping
int guarded_add(int a, int b):
	requires a != b
	return a + b


int main(int argc, int argv):
	char** args = cast(char**, argv)
	char* name = c"none"
	if (argc > 1): name = args[1]
	# argc - argc: a zero no fold can see
	int zero = argc - argc
	int result = guarded_add(argc, zero)
	if (strcmp(name, c"requires") == 0): result = guarded_root(zero - 4)
	else if (strcmp(name, c"early") == 0): result = early_exit(zero - 1)
	else if (strcmp(name, c"late") == 0): result = late_exit(zero)
	else if (strcmp(name, c"fall") == 0): fall_through(zero + 1)
	else if (strcmp(name, c"second") == 0): result = second_clause(zero + 10)
	else if (strcmp(name, c"method") == 0):
		counter* c = new counter
		c.value = 3
		result = c.take(zero + 4)
	else if (strcmp(name, c"generic") == 0): result = other_of(zero + 7, zero + 7)
	else if (strcmp(name, c"defer") == 0): result = with_defer(zero)
	else if (strcmp(name, c"lines") == 0): result = two_lines(zero + 1, zero)
	else if (strcmp(name, c"inlined") == 0): result = tiny(zero)
	else:
		println(c"no case ran")
		return 0
	print_int(c"no trap: ", result)
	return 0
