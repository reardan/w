# 'private' applies to declarations, not to a 'using' line.
# expect_fail
# expect_stderr: 'private' is not supported on 'using'
namespace geo:
	int f():
		return 1


namespace app:
	private using geo
# wbuild: fixture_group=namespace_private_error_test
