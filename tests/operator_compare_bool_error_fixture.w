# expect_fail
# expect_stderr: error: operator '<' must return bool
# expect_stderr: operator_compare_bool_error_fixture.w:13:13
# A comparison definition returns bool: the derived forms invert its
# result, and a condition or a sort reads it as a truth value
# (docs/projects/operator_overloading.md).


struct ocb_pt:
	int x


int operator<(ocb_pt a, ocb_pt b):
	return a.x - b.x


int main():
	return 0
# wbuild: fixture_group=operator_overload_error_test
