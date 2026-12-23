# expect_fail
# expect_stderr: error: operator '!=' is derived from operator '==' and cannot be defined; define 'bool operator==' instead
# '!=' on struct values is always !operator==(a, b), so it has no
# definition of its own (docs/projects/operator_overloading.md).


struct ocn_pt:
	int x


bool operator!=(ocn_pt a, ocn_pt b):
	return a.x != b.x


int main():
	return 0
# wbuild: fixture_group=operator_overload_error_test
