# expect_fail
# expect_stderr: error: operator '>' is derived from operator '<' and cannot be defined; define 'bool operator<' instead
# expect_stderr: operator_compare_derived_error_fixture.w:17:14
# '>', '<=' and '>=' on struct values always derive from operator<
# ('a > b' calls operator<(b, a)), so they have no definition of their
# own (docs/projects/operator_overloading.md, rust_gap_plan B5).


struct ocd_pt:
	int x


bool operator<(ocd_pt a, ocd_pt b):
	return a.x < b.x


bool operator>(ocd_pt a, ocd_pt b):
	return a.x > b.x


int main():
	return 0
# wbuild: fixture_group=operator_overload_error_test
