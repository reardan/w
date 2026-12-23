# The directive scopes a whole file; it cannot sit inside a block.
# expect_fail
# expect_stderr: 'module private' is a file-level directive; it cannot appear inside a namespace block
namespace geo:
	module private

	int f():
		return 1
# wbuild: fixture_group=module_private_error_test
