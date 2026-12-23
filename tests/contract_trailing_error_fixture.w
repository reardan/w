# Tokens after the clause's expression (W0491).
# expect_fail
# expect_stderr: unexpected ',' after the expression of a 'requires' clause
# expect_stderr: contract_trailing_error_fixture.w:6:16
int f(int n):
	requires n > 0, n
	return n


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
