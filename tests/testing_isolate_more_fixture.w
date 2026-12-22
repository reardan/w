# Driven by tests/testing_isolate_test.w: the other ways a test can end
# under the runner's --isolate mode (leftover state, a leak, exit(0), a
# hang, a non-zero exit), selected by --filter in the owning steps.
import lib.testing


int isolate_fixture_state


void test_state_is_set():
	isolate_fixture_state = 7
	assert_equal(7, isolate_fixture_state)


# A child starts from the runner's state, not from what an earlier test
# left behind: test_state_is_set stored 7 in its own process only. In
# one process this assertion fails.
void test_state_is_fresh():
	assert_equal(0, isolate_fixture_state)


void test_leaks_one_block():
	char* kept = cast(char*, malloc(40))
	kept[0] = 'x'


# Ends the process itself: in one process the tests below never run.
void test_calls_exit_zero():
	exit(0)


void test_calls_exit_three():
	exit(3)


void test_hangs():
	while (1): isolate_fixture_state = isolate_fixture_state + 1


void test_runs_last():
	assert_equal(9, 4 + 5)
