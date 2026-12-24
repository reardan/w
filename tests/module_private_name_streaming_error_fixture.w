# The same rejection on the streaming front end.
# wfixture: --streaming
# expect_fail
# expect_stderr: 'scale' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes


int main():
	return shapes_total(1) + scale
# wbuild: fixture_group=module_private_error_test
