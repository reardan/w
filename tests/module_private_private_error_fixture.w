# Everything in a 'module private' file is private already; the marker
# belongs to namespace blocks.
# expect_fail
# expect_stderr: a 'module private' file cannot hold a 'private' declaration (every declaration without 'export' is private already)
module private


private int helper():
	return 1
# wbuild: fixture_group=module_private_error_test
