# An unexported struct of a 'module private' file is not a type outside.
# expect_fail
# expect_stderr: 'cell' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes


int main():
	cell c
	return 0
# wbuild: fixture_group=module_private_error_test
