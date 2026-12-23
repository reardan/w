# An extern declaration has no body to hold a clause (W0486).
# expect_fail
# expect_stderr: contract clauses belong at the head of a function body: an extern declaration or a prototype cannot carry them
# expect_stderr: contract_extern_error_fixture.w:6:1
extern int getppid()
requires 1


int main(int argc, int argv):
	return 0
# wbuild: fixture_group=contract_error_test
