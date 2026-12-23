# A clause needs an expression (W0489).
# expect_fail
# expect_stderr: 'requires' clause needs an expression
# expect_stderr: contract_empty_error_fixture.w:6:2
int f(int n):
	requires
	return n


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
