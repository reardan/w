# Sum type variants are numbered by position; '= value' is a plain enum's.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: sum type variants cannot have explicit values
enum e:
	a(int x)
	b = 3
