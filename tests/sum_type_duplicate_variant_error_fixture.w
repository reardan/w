# Variant names are unique within an enum.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: duplicate variant 'a' in enum 'e'
enum e:
	a(int x)
	a
