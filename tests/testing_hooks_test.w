# wbuild: x64
# Per-file hooks of the test runner (lib/testing.w, synthesized by
# compiler/test_registry.w): testing_file_setup() runs once in the
# runner's process before the first test that is run, and
# testing_file_teardown() after the last. This file uses the hooks
# itself; the steps below drive tests/testing_hooks_fixture.w through
# both modes, selection, and a failing hook, on x86 and x64. The
# testing_wdbg_test target runs the fixture under bin/wdbg, which keeps
# a test file's tests in its own process so that breakpoints in them
# stop there (debugger/wdbg.w, wdbg_give_environment).
# wbuild: step="bin/wv2 x86 tests/testing_hooks_fixture.w -o bin/testing_hooks_fixture"
# wbuild: step="bin/testing_hooks_fixture --isolate=off" expect_stdout="File setup: 'testing_file_setup()'" expect_stdout="setup: done" expect_stdout="File teardown: 'testing_file_teardown()'" expect_stdout="teardown: value 43, setup runs 1" expect_stdout="Summary: 2 passed, 0 failed, 0 skipped" expect_stdout="All tests passed!" reject_stdout="Run: 'testing_file"
# wbuild: step="bin/testing_hooks_fixture --isolate=on" expect_stdout="File setup: 'testing_file_setup()'" expect_stdout="setup: done" expect_stdout="teardown: value 41, setup runs 1" expect_stdout="Summary: 2 passed, 0 failed, 0 skipped [isolated]" expect_stdout="All tests passed!"
# wbuild: step="bin/testing_hooks_fixture --isolate=on --filter=mode" expect_stdout="setup: done" expect_stdout="teardown: value 41, setup runs 1" expect_stdout="Summary: 1 passed, 0 failed, 1 skipped (filter 'mode') [isolated]"
# wbuild: step="bin/testing_hooks_fixture --isolate=off --shard=0/2" expect_stdout="setup: done" expect_stdout="teardown: value 42, setup runs 1" expect_stdout="Summary: 1 passed, 0 failed, 1 skipped [shard 0/2]"
# wbuild: step="bin/testing_hooks_fixture --list" expect_stdout="test_sees_what_setup_made" expect_stdout="test_runs_where_the_mode_says" reject_stdout="File setup" reject_stdout="setup: done" reject_stdout="teardown" reject_stdout="testing_file"
# wbuild: step="bin/testing_hooks_fixture --filter=nomatch" expect_fail expect_stdout="Tests FAILED: the filter matched no test." reject_stdout="File setup" reject_stdout="setup: done" reject_stdout="teardown"
# wbuild: step="bin/testing_hooks_fixture --isolate=off" env="W_TEST_LEAKS=1" expect_stdout="Summary: 2 passed, 0 failed, 0 skipped [leak check]" expect_stdout="All tests passed!"
# wbuild: step="bin/testing_hooks_fixture --isolate=off" env="W_HOOKS_FAIL=setup" expect_fail expect_stderr="Assertion failed.  wanted int(3) got int(4)" expect_stdout="Summary: 0 passed, 1 failed, 0 skipped" expect_stdout="Tests FAILED: assertion in 'testing_file_setup()'." reject_stdout="Run:" reject_stdout="teardown"
# wbuild: step="bin/testing_hooks_fixture --isolate=on" env="W_HOOKS_FAIL=setup" expect_fail expect_stdout="Summary: 0 passed, 1 failed, 0 skipped [isolated]" expect_stdout="Tests FAILED: assertion in 'testing_file_setup()'." reject_stdout="Run:"
# wbuild: step="bin/testing_hooks_fixture --isolate=off" env="W_HOOKS_FAIL=teardown" expect_fail expect_stderr="Assertion failed.  wanted int(1) got int(2)" expect_stdout="teardown: value 43, setup runs 1" expect_stdout="Summary: 2 passed, 1 failed, 0 skipped" expect_stdout="Tests FAILED: assertion in 'testing_file_teardown()'." reject_stdout="All tests passed!"
# wbuild: step="bin/testing_hooks_fixture --isolate=on" env="W_HOOKS_FAIL=teardown" expect_fail expect_stdout="Summary: 2 passed, 1 failed, 0 skipped [isolated]" expect_stdout="Tests FAILED: assertion in 'testing_file_teardown()'." reject_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 tests/testing_hooks_fixture.w -o bin/testing_hooks_fixture64"
# wbuild: step="bin/testing_hooks_fixture64 --isolate=off" expect_stdout="teardown: value 43, setup runs 1" expect_stdout="Summary: 2 passed, 0 failed, 0 skipped" expect_stdout="All tests passed!"
# wbuild: step="bin/testing_hooks_fixture64 --isolate=on" expect_stdout="teardown: value 41, setup runs 1" expect_stdout="Summary: 2 passed, 0 failed, 0 skipped [isolated]" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 --streaming tests/testing_hooks_fixture.w -o bin/testing_hooks_fixture_streaming"
# wbuild: step="bin/testing_hooks_fixture_streaming --isolate=on" expect_stdout="teardown: value 41, setup runs 1" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 tests/testing_hooks_bare_fixture.w -o bin/testing_hooks_bare_fixture"
# wbuild: step="bin/testing_hooks_bare_fixture" expect_stdout="test_only" expect_stdout="order 4" reject_stdout="testing_file"
# wbuild: target=testing_wdbg_test tag=tests dep=wdbg dep=wdbg_x64 input=tests/testing_hooks_fixture.w input=lib/testing.w input=compiler/test_registry.w
# wbuild: step="bin/wdbg tests/testing_hooks_fixture.w --break_start" env="W_TEST_ISOLATE=" stdin="b test_sees_what_setup_made\nc\np hooks_value\nc\nc\n" expect_stdout="hit breakpoint 1 at test_sees_what_setup_made" expect_stdout="hooks_value = 41" expect_stdout="teardown: value 43, setup runs 1" expect_stdout="Summary: 2 passed, 0 failed, 0 skipped" expect_stdout="wdbg: debuggee main returned 0" reject_stdout="[isolated]"
# wbuild: step="bin/wdbg64 tests/testing_hooks_fixture.w --break_start" env="W_TEST_ISOLATE=" stdin="b test_runs_where_the_mode_says\nc\np hooks_value\nc\nc\n" expect_stdout="hit breakpoint 1 at test_runs_where_the_mode_says" expect_stdout="hooks_value = 42" expect_stdout="teardown: value 43, setup runs 1" expect_stdout="wdbg: debuggee main returned 0" reject_stdout="[isolated]"
# wbuild: step="bin/wdbg64 tests/testing_hooks_fixture.w" env="W_TEST_ISOLATE=1" stdin="c\n" expect_stdout="teardown: value 41, setup runs 1" expect_stdout="Summary: 2 passed, 0 failed, 0 skipped [isolated]" expect_stdout="wdbg: debuggee main returned 0"
import lib.testing


int hooks_test_setup_runs
int hooks_test_setup_pid


void testing_file_setup():
	hooks_test_setup_runs = hooks_test_setup_runs + 1
	hooks_test_setup_pid = getpid()


# A hook takes no argument. This one is an ordinary function that the
# runner must leave alone: called as a hook it would end the run.
void testing_file_teardown(int status):
	exit(status)


void test_setup_ran_once_before_the_first_test():
	assert_equal(1, hooks_test_setup_runs)


void test_setup_ran_in_the_runner():
	assert_equal(1, hooks_test_setup_runs)
	if (testing_isolate): asserts(c"an isolated test is a child of the runner", getpid() != hooks_test_setup_pid)
	else: assert_equal(hooks_test_setup_pid, getpid())


void test_teardown_with_an_argument_is_not_a_hook():
	assert_equal(0, testing_setup_fn)
	if (hooks_test_setup_runs == 0): testing_file_teardown(9)
