# The entry point is a global name: a 'module private' root file exports
# its main.
# expect_fail
# expect_stderr: 'main' is private to module 'tests.module_private_main_error_fixture'; the program's entry point needs 'export'
module private


int main():
	return 0
# wbuild: fixture_group=module_private_error_test
