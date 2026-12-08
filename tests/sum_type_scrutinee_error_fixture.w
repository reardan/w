# The scrutinee of a match is a sum type value or a pointer to one.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: match requires a sum type value, got 'int'
int f(int s):
	match s:
		default: return 0
