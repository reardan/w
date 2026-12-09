# A namespace cannot take the name of an existing global.
# expect_fail
# expect_stderr: namespace 'geo' conflicts with an existing declaration of the same name
int geo = 1


namespace geo:
	int f():
		return 1
# wbuild: fixture_group=namespace_error_test
