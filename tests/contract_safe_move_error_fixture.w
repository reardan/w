# wfixture: --safe
# Under --safe a clause only reads (docs/projects/contracts.md, "--safe"):
# passing an owner to a function moves it.
# expect_fail
# expect_stderr: safe: a contract clause is read-only: it cannot move, write or mutably borrow
# expect_stderr: contract_safe_move_error_fixture.w:12:
int consume(own int* cell):
	return *cell


int total(own int* cell):
	requires consume(cell) >= 0
	return 1


int main():
	own int* cell = new int
	*cell = 5
	return total(cell) - 1
# wbuild: fixture_group=contract_error_test
