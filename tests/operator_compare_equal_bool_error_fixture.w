# expect_fail
# expect_stderr: error: operator '==' must return bool
# The same rule as operator_compare_bool_error_fixture.w, for operator==.


struct oce_pt:
	int x


int operator==(oce_pt a, oce_pt b):
	return a.x == b.x


int main():
	return 0
# wbuild: fixture_group=operator_overload_error_test
