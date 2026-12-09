# Generic declarations inside a namespace are not supported yet.
# expect_fail
# expect_stderr: generic declarations are not supported inside a namespace
namespace geo:
	struct pair[T]:
		T a
		T b
# wbuild: fixture_group=namespace_error_test
