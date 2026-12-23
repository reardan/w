# wfixture: --safe
# Under --safe 'result' must be a plain value: an owner or a reference
# has been handed to the caller when the clause runs.
# expect_fail
# expect_stderr: safe: 'result' in an 'ensures' clause must be a plain value, not an owner or a reference
# expect_stderr: contract_safe_result_error_fixture.w:8:
own int* make(int v):
	ensures *result == v
	own int* cell = new int
	*cell = v
	return cell


int main():
	own int* cell = make(5)
	return *cell - 5
# wbuild: fixture_group=contract_error_test
