# A parameter named 'result' makes the word ambiguous in an 'ensures'
# clause (W0483); a 'requires' may still read the parameter.
# expect_fail
# expect_stderr: 'result' in an 'ensures' clause is ambiguous: function 'f' has a parameter named 'result'
# expect_stderr: contract_result_parameter_error_fixture.w:9:2
# reject_stderr: contract_result_parameter_error_fixture.w:8
int f(int result):
	requires result > 0
	ensures result > 0
	return result


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
