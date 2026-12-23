# A generic is compiled where it is instantiated, outside the file, so a
# 'module private' file can only hold exported ones.
# expect_fail
# expect_stderr: a 'module private' file cannot hold an unexported generic declaration (write 'export' before it)
module private


T pick[T](T a, T b):
	return a
# wbuild: fixture_group=module_private_error_test
