# An 'ensures' inside a nested block is not at the head of the function
# body (W0480).
# expect_fail
# expect_stderr: 'ensures' clause must come before the first statement of the function body
# expect_stderr: contract_nested_block_error_fixture.w:9:3
int f(int n):
	requires n > 0
	if (n > 1):
		ensures result > 0
		return n
	return 1


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
