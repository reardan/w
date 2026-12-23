# Driven by tests/expect_trap_test.w: every test but the first states an
# expectation that does not hold, so expect_trap / expect_exit must fail
# it and show what the function printed.
import lib.testing


int trap_fixture_index
int trap_fixture_zero


void fixture_index_out_of_range():
	int[4] cells
	cells[trap_fixture_index] = 1


void fixture_returns():
	println(c"nothing went wrong")


void fixture_null_dereference():
	int* p = cast(int*, trap_fixture_zero)
	p[0] = 1


void fixture_hangs():
	while (1): trap_fixture_zero = trap_fixture_zero + 1 - 1


void fixture_exits_three():
	exit(3)


void test_trap_passes():
	trap_fixture_index = 7
	expect_trap(fixture_index_out_of_range, c"index out of range")


void test_trap_returns_normally():
	expect_trap(fixture_returns, c"index out of range")


void test_trap_wrong_text():
	trap_fixture_index = 7
	expect_trap(fixture_index_out_of_range, c"map key not found")


void test_trap_wrong_signal_text():
	expect_trap(fixture_null_dereference, c"index out of range")


void test_trap_hangs():
	expect_trap_timeout_ms = 300
	expect_trap(fixture_hangs, c"anything")


void test_exit_wrong_status():
	expect_exit(fixture_exits_three, 4)


void test_exit_but_signal():
	expect_exit(fixture_null_dereference, 1)
