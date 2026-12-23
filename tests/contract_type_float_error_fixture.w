# A float is not a condition either: compare it (W0484).
# expect_fail
# expect_stderr: 'ensures' clause must be an integer, bool or pointer expression, got 'float32 value'
# expect_stderr: contract_type_float_error_fixture.w:6:2
float half(float x):
	ensures result
	return x / 2.0


int main(int argc, int argv):
	half(1.0)
	return 0
# wbuild: fixture_group=contract_error_test
