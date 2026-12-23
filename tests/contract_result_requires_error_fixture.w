# 'result' names the returned value, which a 'requires' cannot see
# (W0481).
# expect_fail
# expect_stderr: 'result' is not available in a 'requires' clause: it names the value an 'ensures' clause checks
# expect_stderr: contract_result_requires_error_fixture.w:7:2
int f(int n):
	requires result > 0
	return n


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
