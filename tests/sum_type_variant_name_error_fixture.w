# Every line of a sum type's body starts with a variant name.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: variant name expected in enum 'e'
enum e:
	a(int x)
	5
