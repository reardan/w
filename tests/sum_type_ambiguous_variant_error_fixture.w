# A bare variant name shared by two sum types must be qualified.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: variant 'none' is ambiguous: qualify it as 'b.none' or 'a.none'
enum a:
	one(int x)
	none

enum b:
	two(int y)
	none

a g():
	return none
