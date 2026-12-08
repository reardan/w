# A variant cannot embed its own enum by value (only through a pointer).
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: recursive sum type: a variant field embeds the enum by value
enum e:
	a(e inner)
	b
