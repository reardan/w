# A function that returns nothing has no 'result' (W0482).
# expect_fail
# expect_stderr: function 'f' returns nothing: 'result' is not available in its 'ensures' clause
# expect_stderr: contract_result_void_error_fixture.w:6:2
void f(int n):
	ensures result > 0
	return;


int main(int argc, int argv):
	f(1)
	return 0
# wbuild: fixture_group=contract_error_test
