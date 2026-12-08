# A sum type needs a variant with fields; 'a()' is a unit variant.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: enum 'e' has no variant with fields
enum e:
	a()
	b
