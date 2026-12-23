# wbuild: x64
# lib/testing.w's process-per-test mode (the default on Linux, chosen
# with --isolate / W_TEST_ISOLATE) and the child supervision under it
# (lib/forked_child.w): unit tests below, plus the end-to-end verdicts
# on two fixture programs, x86 and x64. A step that must see the
# default sets W_TEST_ISOLATE to the empty string, so the mode the whole
# suite was started with does not reach it.
# wbuild: step="bin/wv2 x86 tests/testing_isolate_fixture.w -o bin/testing_isolate_fixture"
# wbuild: step="bin/testing_isolate_fixture --isolate" expect_fail expect_stdout="Test 'test_passes()' passed!" expect_stdout="Test 'test_fails_an_assertion()' FAILED: exit status 1." expect_stdout="Test 'test_dereferences_null()' FAILED: killed by signal 11 (SIGSEGV)." expect_stdout="Summary: 1 passed, 2 failed, 0 skipped [isolated]" expect_stdout="  test_fails_an_assertion: exit status 1" expect_stdout="  test_dereferences_null: killed by signal 11 (SIGSEGV)" expect_stdout="Tests FAILED: 2 test(s) failed under isolation." expect_stderr="Assertion failed.  wanted int(1) got int(2)" expect_stderr="fatal signal: SIGSEGV" reject_stdout="All tests passed!"
# wbuild: step="bin/testing_isolate_fixture" env="W_TEST_ISOLATE=1" expect_fail expect_stdout="Summary: 1 passed, 2 failed, 0 skipped [isolated]"
# wbuild: step="bin/testing_isolate_fixture" env="W_TEST_ISOLATE=" expect_fail expect_stdout="Test 'test_dereferences_null()' FAILED: killed by signal 11 (SIGSEGV)." expect_stdout="Summary: 1 passed, 2 failed, 0 skipped [isolated]" reject_stderr="test isolation is"
# wbuild: step="bin/testing_isolate_fixture --isolate=on --filter=passes" expect_stdout="Summary: 1 passed, 0 failed, 2 skipped (filter 'passes') [isolated]" expect_stdout="All tests passed!"
# wbuild: step="bin/testing_isolate_fixture --isolate --shard=1/3" expect_fail expect_stdout="Summary: 0 passed, 1 failed, 2 skipped [shard 1/3] [isolated]" expect_stdout="Tests FAILED: 1 test(s) failed under isolation." reject_stdout="the shard selected no test"
# wbuild: step="bin/testing_isolate_fixture --isolate --filter=null" expect_fail expect_stdout="Summary: 0 passed, 1 failed, 2 skipped (filter 'null') [isolated]" reject_stdout="the filter matched no test"
# wbuild: step="bin/testing_isolate_fixture --isolate --filter=nomatch" expect_fail expect_stdout="Tests FAILED: the filter matched no test."
# wbuild: step="bin/testing_isolate_fixture --isolate --list" expect_stdout="test_fails_an_assertion" reject_stdout="Run:" reject_stdout="Summary"
# wbuild: step="bin/testing_isolate_fixture --isolate=off" env="W_TEST_ISOLATE=1" expect_fail expect_stdout="Summary: 1 passed, 1 failed, 0 skipped" expect_stdout="Tests FAILED: assertion in 'test_fails_an_assertion()'." reject_stdout="[isolated]" reject_stdout="test_dereferences_null"
# wbuild: step="bin/testing_isolate_fixture" env="W_TEST_ISOLATE=0" expect_fail expect_stdout="Tests FAILED: assertion in 'test_fails_an_assertion()'." reject_stdout="[isolated]"
# wbuild: step="bin/testing_isolate_fixture --isolate=sometimes" expect_fail expect_stderr="--isolate takes on or off" reject_stdout="Run:"
# wbuild: step="bin/testing_isolate_fixture --test-timeout" expect_fail expect_stderr="--test-timeout requires a number of milliseconds" reject_stdout="Run:"
# wbuild: step="bin/testing_isolate_fixture --test-timeout=soon" expect_fail expect_stderr="--test-timeout requires a number of milliseconds" reject_stdout="Run:"
# wbuild: step="bin/testing_isolate_fixture" env="W_TEST_TIMEOUT_MS=1s" expect_fail expect_stderr="W_TEST_TIMEOUT_MS requires a number of milliseconds" reject_stdout="Run:"
# wbuild: step="bin/wv2 x86 tests/testing_isolate_more_fixture.w -o bin/testing_isolate_more_fixture"
# wbuild: step="bin/testing_isolate_more_fixture --isolate=off --filter=state" expect_fail expect_stdout="Tests FAILED: assertion in 'test_state_is_fresh()'."
# wbuild: step="bin/testing_isolate_more_fixture --isolate --filter=state" expect_stdout="Summary: 2 passed, 0 failed, 5 skipped (filter 'state') [isolated]" expect_stdout="All tests passed!"
# wbuild: step="bin/testing_isolate_more_fixture --isolate --filter=state,leaks,last" env="W_TEST_LEAKS=1" expect_fail expect_stdout="LEAK: 'test_leaks_one_block()' returned with 1 heap block(s), 40 byte(s) still allocated" expect_stdout="Test 'test_runs_last()' passed!" expect_stdout="Summary: 3 passed, 1 failed, 3 skipped (filter 'state,leaks,last') [leak check] [isolated]" expect_stdout="Leaked: test_leaks_one_block" expect_stdout="Tests FAILED: leak check." reject_stdout="All tests passed!"
# wbuild: step="bin/testing_isolate_more_fixture --isolate --filter=state,last" env="W_TEST_LEAKS=1" expect_stdout="Summary: 3 passed, 0 failed, 4 skipped (filter 'state,last') [leak check] [isolated]" expect_stdout="All tests passed!"
# wbuild: step="bin/testing_isolate_more_fixture --isolate --filter=exit,last" expect_fail expect_stdout="Test 'test_calls_exit_zero()' passed! (it called exit(0) before returning)" expect_stdout="Test 'test_calls_exit_three()' FAILED: exit status 3." expect_stdout="Test 'test_runs_last()' passed!" expect_stdout="Summary: 2 passed, 1 failed, 4 skipped (filter 'exit,last') [isolated]"
# wbuild: step="bin/testing_isolate_more_fixture --isolate --test-timeout=300 --filter=hangs,last" expect_fail expect_stdout="Test 'test_hangs()' FAILED: timed out after 300 ms." expect_stdout="Test 'test_runs_last()' passed!" expect_stdout="  test_hangs: timed out after 300 ms" expect_stdout="Summary: 1 passed, 1 failed, 5 skipped (filter 'hangs,last') [isolated]"
# wbuild: step="bin/testing_isolate_more_fixture --filter=hangs,last" env="W_TEST_ISOLATE=1" env="W_TEST_TIMEOUT_MS=300" expect_fail expect_stdout="Test 'test_hangs()' FAILED: timed out after 300 ms."
# wbuild: step="bin/wv2 x64 tests/testing_isolate_fixture.w -o bin/testing_isolate_fixture64"
# wbuild: step="bin/testing_isolate_fixture64 --isolate" expect_fail expect_stdout="Test 'test_fails_an_assertion()' FAILED: exit status 1." expect_stdout="Test 'test_dereferences_null()' FAILED: killed by signal 11 (SIGSEGV)." expect_stdout="Summary: 1 passed, 2 failed, 0 skipped [isolated]" expect_stdout="Tests FAILED: 2 test(s) failed under isolation." expect_stderr="fatal signal: SIGSEGV" reject_stdout="All tests passed!"
# wbuild: step="bin/testing_isolate_fixture64 --isolate=off" env="W_TEST_ISOLATE=1" expect_fail expect_stdout="Tests FAILED: assertion in 'test_fails_an_assertion()'." reject_stdout="[isolated]"
# wbuild: step="bin/wv2 x64 tests/testing_isolate_more_fixture.w -o bin/testing_isolate_more_fixture64"
# wbuild: step="bin/testing_isolate_more_fixture64 --isolate --filter=state,leaks,last" env="W_TEST_LEAKS=1" expect_fail expect_stdout="LEAK: 'test_leaks_one_block()' returned with 1 heap block(s), 40 byte(s) still allocated" expect_stdout="Summary: 3 passed, 1 failed, 3 skipped (filter 'state,leaks,last') [leak check] [isolated]" expect_stdout="Leaked: test_leaks_one_block"
# wbuild: step="bin/testing_isolate_more_fixture64 --isolate --test-timeout 300 --filter=exit,hangs,last" expect_fail expect_stdout="Test 'test_calls_exit_three()' FAILED: exit status 3." expect_stdout="Test 'test_hangs()' FAILED: timed out after 300 ms." expect_stdout="Summary: 2 passed, 2 failed, 3 skipped (filter 'exit,hangs,last') [isolated]"
# wbuild: target=testing_isolate_arm64_test tag=tests_arm64 dep=wv2 dep=wrun input=tests/testing_isolate_fixture.w input=tests/testing_isolate_more_fixture.w input=lib/testing.w input=lib/forked_child.w
# wbuild: step="bin/wv2 arm64 tests/testing_isolate_fixture.w -o bin/testing_isolate_fixture_arm64"
# wbuild: step="bin/wrun arm64 bin/testing_isolate_fixture_arm64 --isolate" expect_fail expect_stdout="Test 'test_fails_an_assertion()' FAILED: exit status 1." expect_stdout="Test 'test_dereferences_null()' FAILED: killed by signal 11 (SIGSEGV)." expect_stdout="Summary: 1 passed, 2 failed, 0 skipped [isolated]"
# wbuild: step="bin/wv2 arm64 tests/testing_isolate_more_fixture.w -o bin/testing_isolate_more_fixture_arm64"
# wbuild: step="bin/wrun arm64 bin/testing_isolate_more_fixture_arm64 --isolate --test-timeout=3000 --filter=state,exit,hangs,last" expect_fail expect_stdout="Test 'test_state_is_fresh()' passed!" expect_stdout="Test 'test_calls_exit_three()' FAILED: exit status 3." expect_stdout="Test 'test_hangs()' FAILED: timed out after 3000 ms." expect_stdout="Summary: 4 passed, 2 failed, 1 skipped (filter 'state,exit,hangs,last') [isolated]"
# wbuild: target=testing_isolate_wasm_test tag=tests_wasm dep=wv2 dep=wrun input=tests/testing_runner_fixture.w input=lib/testing.w input=lib/forked_child.w
# wbuild: step="bin/wv2 wasm tests/testing_runner_fixture.w -o bin/testing_isolate_fallback.wasm"
# wbuild: step="bin/wrun wasm bin/testing_isolate_fallback.wasm" env="W_TEST_ISOLATE=" expect_stdout="Summary: 3 passed, 0 failed, 0 skipped" expect_stdout="All tests passed!" reject_stdout="[isolated]" reject_stderr="test isolation is"
# wbuild: step="bin/wrun wasm bin/testing_isolate_fallback.wasm --isolate" expect_stderr="test isolation is not supported on this target (no fork): running the tests in one process" expect_stdout="Summary: 3 passed, 0 failed, 0 skipped" expect_stdout="All tests passed!" reject_stdout="[isolated]"
import lib.testing
import lib.forked_child


void test_parse_ms_accepts_decimal_counts():
	assert_equal(0, testing_parse_ms(c"0"))
	assert_equal(60000, testing_parse_ms(c"60000"))
	assert_equal(2147483647, testing_parse_ms(c"2147483647"))


void test_parse_ms_rejects_everything_else():
	assert_equal(-1, testing_parse_ms(c""))
	assert_equal(-1, testing_parse_ms(c"-5"))
	assert_equal(-1, testing_parse_ms(c"12ms"))
	assert_equal(-1, testing_parse_ms(c"1.5"))
	assert_equal(-1, testing_parse_ms(c"2147483648"))
	assert_equal(-1, testing_parse_ms(c"99999999999"))


void test_tracer_pid_field():
	assert_equal(0, testing_tracer_pid(c"Name:\ttest\nUmask:\t0022\nTracerPid:\t0\nUid:\t1000\n"))
	assert_equal(4711, testing_tracer_pid(c"Name:\ttest\nTracerPid:\t4711\n"))
	assert_equal(12, testing_tracer_pid(c"TracerPid: 12"))
	# only at the start of a line, and only with a number
	assert_equal(-1, testing_tracer_pid(c"Name:\tTracerPid:\t5\n"))
	assert_equal(-1, testing_tracer_pid(c"TracerPid:\tnone\n"))
	assert_equal(-1, testing_tracer_pid(c"Name:\ttest\n"))
	assert_equal(-1, testing_tracer_pid(c""))


# Untraced, on a host with /proc and fork: process per test is the
# default. A process that a tracer holds keeps the single-process mode
# and says so; PTRACE_TRACEME (request 0) makes this test's own process
# the tracer of a forked child, which is enough for the kernel to name
# it in the child's TracerPid.
void test_default_is_isolation_unless_traced():
	if (forked_child_can_fork() == 0): return
	assert_equal(1, testing_default_isolate())
	char* ends = cast(char*, malloc(8))
	assert_equal(0, pipe2(cast(int*, ends), o_cloexec))
	int reader = load_int32(ends)
	int writer = load_int32(ends + 4)
	free(ends)
	int pid = fork()
	asserts(c"fork failed", pid >= 0)
	if (pid == 0):
		close(reader)
		dup2(writer, 2)
		if (sys_ptrace(0, 0, 0, 0) != 0): exit(50)
		exit(40 + testing_default_isolate())
	close(writer)
	char* buffer = cast(char*, malloc(257))
	forked_child_supervise(pid, reader, 10000, buffer, 256)
	close(reader)
	assert_equal(0, forked_child_signaled(forked_child_status))
	assert_equal(40, forked_child_exit_code(forked_child_status))
	assert_strings_equal(c"test isolation is off: this process is being traced (--isolate turns it on)\n", buffer)
	free(buffer)


void test_wait_status_decoding():
	# exit(3): the code is in the second byte, no signal in the first
	assert_equal(0, forked_child_signaled(3 << 8))
	assert_equal(3, forked_child_exit_code(3 << 8))
	# SIGSEGV, with and without the core-dump bit
	assert_equal(1, forked_child_signaled(11))
	assert_equal(11, forked_child_signal(11 | 128))
	assert_strings_equal(c"SIGSEGV", forked_child_signal_name(11))
	assert_strings_equal(c"SIGKILL", forked_child_signal_name(9))
	assert_strings_equal(c"SIGABRT", forked_child_signal_name(6))
	assert_strings_equal(c"unknown", forked_child_signal_name(63))


# Fork a child that writes text to a pipe and ends with exit(code), or
# spins forever when code is negative. Returns its pid; *read_fd is the
# pipe's read end.
int isolate_spawn(char* text, int repeats, int code, int* read_fd):
	char* ends = cast(char*, malloc(8))
	assert_equal(0, pipe2(cast(int*, ends), o_cloexec))
	int reader = load_int32(ends)
	int writer = load_int32(ends + 4)
	free(ends)
	int pid = fork()
	asserts(c"fork failed", pid >= 0)
	if (pid == 0):
		close(reader)
		for i in range(repeats): write(writer, text, strlen(text))
		while (code < 0): code = code - 1 + 1
		exit(code)
	close(writer)
	*read_fd = reader
	return pid


void test_supervise_collects_output_and_status():
	int reader = -1
	int pid = isolate_spawn(c"hello from the child\n", 2, 5, &reader)
	char* buffer = cast(char*, malloc(257))
	int length = forked_child_supervise(pid, reader, 10000, buffer, 256)
	close(reader)
	assert_equal(42, length)
	assert_strings_equal(c"hello from the child\nhello from the child\n", buffer)
	assert_equal(0, forked_child_timed_out)
	assert_equal(0, forked_child_wait_error)
	assert_equal(0, forked_child_signaled(forked_child_status))
	assert_equal(5, forked_child_exit_code(forked_child_status))
	free(buffer)


# More output than the buffer holds: the newest bytes are the ones kept.
void test_supervise_keeps_the_tail():
	int reader = -1
	int pid = isolate_spawn(c"0123456789abcdef", 64, 0, &reader)
	char* buffer = cast(char*, malloc(65))
	int length = forked_child_supervise(pid, reader, 10000, buffer, 64)
	close(reader)
	asserts(c"kept between half and all of the buffer", (length >= 32) && (length <= 64))
	assert_equal('f', buffer[length - 1])
	assert_equal(0, buffer[length])
	assert_equal(0, forked_child_exit_code(forked_child_status))
	free(buffer)


void test_supervise_kills_at_the_deadline():
	int reader = -1
	int pid = isolate_spawn(c"before the hang\n", 1, -1, &reader)
	char* buffer = cast(char*, malloc(257))
	int length = forked_child_supervise(pid, reader, 200, buffer, 256)
	close(reader)
	assert_equal(1, forked_child_timed_out)
	assert_equal(9, forked_child_signal(forked_child_status))
	assert_strings_equal(c"before the hang\n", buffer)
	assert_equal(16, length)
	free(buffer)


# No pipe at all: the status still arrives.
void test_supervise_without_a_pipe():
	int pid = fork()
	asserts(c"fork failed", pid >= 0)
	if (pid == 0): exit(7)
	char* buffer = cast(char*, malloc(9))
	assert_equal(0, forked_child_supervise(pid, -1, 10000, buffer, 8))
	assert_equal(7, forked_child_exit_code(forked_child_status))
	free(buffer)
