# Spelling the module's namespace out does not get around the privacy.
# expect_fail
# expect_stderr: 'helper' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes


namespace tests:
	int marker = 1


int main():
	return tests.module_private_shapes.helper(1)
# wbuild: fixture_group=module_private_error_test
