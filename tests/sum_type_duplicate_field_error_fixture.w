# Fields are unique within a variant.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: duplicate field 'x' in variant 'p'
enum e:
	p(int x, int x)
	q
