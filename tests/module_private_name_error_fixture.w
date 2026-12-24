# A declaration a 'module private' file does not export is not visible
# to its importers: the unqualified name is reported as private rather
# than as an unknown symbol.
# expect_fail
# expect_stderr: 'helper' is private to module 'tests.module_private_shapes'
import tests.module_private_shapes


int main():
	return shapes_total(1) + helper(1)
# wbuild: fixture_group=module_private_error_test
