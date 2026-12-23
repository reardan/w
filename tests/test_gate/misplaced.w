# A helper module for tests/test_gate_warning_fixture.w. It is not a
# '*_test.w' file and not a fixture, so the zero-argument test_*
# function below is what the test hygiene gate reports: any program
# that imports this module and lib.testing would run it as a test.
import lib.assert


void test_misplaced():
	assert_equal(1, 1)


void test_allowed_by_marker(): # test-gate: allow
	assert_equal(2, 2)


# Takes an argument, so the runner never registers it.
void test_with_an_argument(int n):
	assert_equal(n, n)
