# A 'module private' file is one namespace already; namespace blocks do
# not nest in it.
# expect_fail
# expect_stderr: a 'module private' file cannot hold a namespace block
module private


namespace geo:
	int f():
		return 1
# wbuild: fixture_group=module_private_error_test
