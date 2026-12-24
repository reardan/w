# The same for a generic struct.
# expect_fail
# expect_stderr: a 'module private' file cannot hold an unexported generic declaration (write 'export' before it)
module private


struct pair[T]:
	T a
	T b
# wbuild: fixture_group=module_private_error_test
