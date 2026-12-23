# Driven by tests/testing_hooks_test.w: a file with both per-file hooks
# (docs/testing.md, "Setup and teardown for a whole file"). The runner
# calls testing_file_setup once, in its own process, before the first
# test it runs, and testing_file_teardown after the last one.
# W_HOOKS_FAIL=setup|teardown makes that hook fail an assertion.
import lib.testing
import lib.env


int hooks_setup_runs
int hooks_setup_pid
int hooks_value


int hooks_must_fail(char* which):
	char* wanted = env_get(c"W_HOOKS_FAIL")
	if (wanted == 0): return 0
	return strcmp(wanted, which) == 0


# Defined before the setup hook and before any test on purpose: the
# hooks run first and last wherever they stand in the file.
void testing_file_teardown():
	print(c"teardown: value ")
	print(itoa(hooks_value))
	print(c", setup runs ")
	println(itoa(hooks_setup_runs))
	asserts(c"teardown runs in the process that ran the setup", getpid() == hooks_setup_pid)
	if (hooks_must_fail(c"teardown")): assert_equal(1, 2)


void test_sees_what_setup_made():
	assert_equal(1, hooks_setup_runs)
	assert_equal(41, hooks_value)
	# Visible to the next test in one process, lost with an isolated child.
	hooks_value = hooks_value + 1


void testing_file_setup():
	hooks_setup_runs = hooks_setup_runs + 1
	hooks_setup_pid = getpid()
	hooks_value = 41
	println(c"setup: done")
	if (hooks_must_fail(c"setup")): assert_equal(3, 4)


# Under isolation the test runs in a child of the process that ran the
# setup, and starts from the setup's state. In one process it is that
# process, and sees what the test above left.
void test_runs_where_the_mode_says():
	assert_equal(1, hooks_setup_runs)
	if (testing_isolate):
		asserts(c"an isolated test is not the runner", getpid() != hooks_setup_pid)
		assert_equal(41, hooks_value)
	else:
		assert_equal(hooks_setup_pid, getpid())
		assert_equal(42, hooks_value)
	hooks_value = hooks_value + 1
