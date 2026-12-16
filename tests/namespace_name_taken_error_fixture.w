# A global cannot take the name of an existing namespace.
# expect_fail
# expect_stderr: 'geo' is already declared as a namespace
namespace geo:
	int f():
		return 1


int geo = 2
# wbuild: fixture_group=namespace_error_test
