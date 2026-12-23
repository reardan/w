# wbuild: x64
# wbuild: arch=arm64
# expect_trap / expect_exit (lib/expect_trap.w): a test function states
# "this call must trap with this message". Also run under the runner's
# --isolate mode and under the leak check; tests/expect_trap_fixture.w
# proves the failing side.
# wbuild: step="bin/expect_trap_test --isolate" expect_stdout="0 failed, 0 skipped [isolated]" expect_stdout="All tests passed!"
# wbuild: step="bin/expect_trap_test" env="W_TEST_LEAKS=1" expect_stdout="0 failed, 0 skipped [leak check]"
# wbuild: step="bin/expect_trap_test --isolate" env="W_TEST_LEAKS=1" expect_stdout="0 failed, 0 skipped [leak check] [isolated]"
# wbuild: step="bin/wv2 x86 tests/expect_trap_fixture.w -o bin/expect_trap_fixture"
# wbuild: step="bin/expect_trap_fixture --isolate=off --filter=returns_normally" expect_fail expect_stderr="Assertion failed: expect_trap: the function was expected to trap with 'index out of range' but it returned normally" expect_stderr="--- what the function printed (19 bytes) ---" expect_stderr="nothing went wrong" expect_stdout="Tests FAILED: assertion in 'test_trap_returns_normally()'."
# wbuild: step="bin/expect_trap_fixture --isolate=off --filter=wrong_text" expect_fail expect_stderr="Assertion failed: expect_trap: the function was expected to trap with 'map key not found' but it exited with status 1 without printing that text" expect_stderr="index out of range: index 7, length 4" expect_stdout="Tests FAILED: assertion in 'test_trap_wrong_text()'."
# wbuild: step="bin/expect_trap_fixture --filter=wrong_signal_text" expect_fail expect_stderr="but it was killed by signal 11 (SIGSEGV) without printing that text" expect_stderr="fatal signal: SIGSEGV"
# wbuild: step="bin/expect_trap_fixture --filter=hangs" expect_fail expect_stderr="Assertion failed: expect_trap: the function was expected to trap with 'anything' but it did not finish in time: it was killed at its deadline"
# wbuild: step="bin/expect_trap_fixture --filter=exit_wrong_status" expect_fail expect_stderr="Assertion failed: expect_exit: the function was expected to exit with status 4 but it exited with status 3"
# wbuild: step="bin/expect_trap_fixture --filter=exit_but_signal" expect_fail expect_stderr="Assertion failed: expect_exit: the function was expected to exit with status 1 but it was killed by signal 11 (SIGSEGV)"
# wbuild: step="bin/expect_trap_fixture --isolate" expect_fail expect_stdout="Test 'test_trap_passes()' passed!" expect_stdout="Summary: 1 passed, 6 failed, 0 skipped [isolated]" expect_stdout="  test_trap_returns_normally: exit status 1" expect_stdout="  test_trap_wrong_text: exit status 1" expect_stdout="  test_exit_but_signal: exit status 1"
# wbuild: step="bin/wv2 x64 tests/expect_trap_fixture.w -o bin/expect_trap_fixture64"
# wbuild: step="bin/expect_trap_fixture64 --filter=returns_normally" expect_fail expect_stderr="Assertion failed: expect_trap: the function was expected to trap with 'index out of range' but it returned normally"
# wbuild: step="bin/expect_trap_fixture64 --filter=wrong_text" expect_fail expect_stderr="but it exited with status 1 without printing that text" expect_stderr="index out of range: index 7, length 4"
# wbuild: step="bin/expect_trap_fixture64 --isolate" expect_fail expect_stdout="Summary: 1 passed, 6 failed, 0 skipped [isolated]"
import lib.testing
import lib.expect_trap


int trap_test_index
int trap_test_marker


void trap_index_out_of_range():
	int[4] cells
	cells[trap_test_index] = 1


void trap_missing_map_key():
	map[int, int] squares = new map[int, int]
	squares[2] = 4
	trap_test_marker = squares[5]


void trap_failed_asserts():
	asserts(c"the deliberate failure", trap_test_marker == 99)


void trap_failed_assert_equal():
	assert_equal(1, 2)


void trap_null_dereference():
	int* p = cast(int*, trap_test_marker)
	p[0] = 1


void trap_prints_to_stdout_then_fails():
	println(c"about to fail on stdout")
	exit(1)


void trap_exits_three():
	exit(3)


void trap_returns():
	trap_test_marker = 5


# (a) the bounds trap of a fixed array
void test_out_of_range_index_traps():
	trap_test_index = 7
	expect_trap(trap_index_out_of_range, c"index out of range: index 7, length 4")
	trap_test_index = -1
	expect_trap(trap_index_out_of_range, c"index out of range: index -1, length 4")


# (b) a missing map key
void test_missing_map_key_traps():
	expect_trap(trap_missing_map_key, c"map key not found: 5")


# (c) a failed assertion, with its message and its stack trace
void test_failed_assertion_traps():
	trap_test_marker = 0
	expect_trap(trap_failed_asserts, c"the deliberate failure")
	expect_trap(trap_failed_asserts, c"trap_failed_asserts")
	expect_trap(trap_failed_assert_equal, c"Assertion failed.  wanted int(1) got int(2)")


# A fatal signal counts as a trap. The crash report needs the handler
# the runner installs (lib/crash.w: x86 and x64); elsewhere only the
# death by signal is checked.
void test_null_dereference_traps():
	trap_test_marker = 0
	if (__target_isa__ == 0): expect_trap(trap_null_dereference, c"fatal signal: SIGSEGV")
	expect_trap(trap_null_dereference, c"")


void test_stdout_is_captured_too():
	expect_trap(trap_prints_to_stdout_then_fails, c"about to fail on stdout")


# The function ran in a copy of this process: nothing it did shows here.
void test_the_caller_is_untouched():
	trap_test_marker = 1
	expect_exit(trap_returns, 0)
	assert_equal(1, trap_test_marker)
	trap_test_index = 9
	expect_trap(trap_index_out_of_range, c"index 9")
	assert_equal(9, trap_test_index)


void test_expect_exit_checks_the_status():
	expect_exit(trap_exits_three, 3)
	expect_exit(trap_returns, 0)
	expect_exit(trap_failed_assert_equal, 1)


void test_output_search_is_length_aware():
	assert_equal(1, expect_trap_output_has(c"abc\x00def", 7, c"def"))
	assert_equal(1, expect_trap_output_has(c"abc", 3, c""))
	assert_equal(0, expect_trap_output_has(c"abc", 2, c"bc"))
	assert_equal(0, expect_trap_output_has(c"", 0, c"a"))
