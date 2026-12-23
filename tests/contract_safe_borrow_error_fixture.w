# wfixture: --safe
# Under --safe a clause cannot take a mutable borrow: the callee could
# write through it.
# expect_fail
# expect_stderr: safe: a contract clause is read-only: it cannot move, write or mutably borrow
# expect_stderr: contract_safe_borrow_error_fixture.w:13:
int poke(refmut int* cell):
	*cell = *cell + 1
	return *cell


int total(refmut int* cell):
	ensures poke(cell) >= 0
	return 1


int main():
	own int* cell = new int
	*cell = 5
	return total(cell) - 1
# wbuild: fixture_group=contract_error_test
