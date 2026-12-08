# Each variant of a sum type has its own line.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: one variant per line expected in enum 'e'
enum e:
	c(int x)
	a b
