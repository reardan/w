# The constants of an unexported enum stay in the module.
# expect_fail
# expect_stderr: 'calm' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes


int main():
	return calm
# wbuild: fixture_group=module_private_error_test
