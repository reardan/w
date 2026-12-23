# An import alias reaches the exported names only.
# expect_fail
# expect_stderr: 'helper' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes as shapes


int main():
	return shapes.shapes_total(1) + shapes.helper(1)
# wbuild: fixture_group=module_private_error_test
