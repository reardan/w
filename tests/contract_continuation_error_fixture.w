# A clause continues only onto lines indented deeper than it (W0492).
# expect_fail
# expect_stderr: 'requires' clause continues past its last line; indent continuation lines deeper than the clause
# expect_stderr: contract_continuation_error_fixture.w:6:2
int f(int a, int b):
	requires (a > 0) &&
	(b > 0)
	return a + b


int main(int argc, int argv):
	return f(1, 1) - 2
# wbuild: fixture_group=contract_error_test
