# wfixture: --safe
# An 'ensures' is checked at the exit, so a parameter the body moved
# away is gone by then: the checker reports the clause like any other
# use of a moved value.
# expect_fail
# expect_stderr: safe: use of uninitialized or moved value
# expect_stderr: contract_safe_moved_parameter_error_fixture.w:13:
int consume(own int* cell):
	return *cell


int total(own int* cell):
	ensures *cell >= 0
	return consume(cell)


int main():
	own int* cell = new int
	*cell = 5
	return total(cell) - 5
# wbuild: fixture_group=contract_error_test
