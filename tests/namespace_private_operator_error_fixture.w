# Operator definitions are found by their operand types, never by a
# name, so they cannot be private.
# expect_fail
# expect_stderr: 'private' is not supported on 'operator'
struct P:
	int x


namespace geo:
	private bool operator<(P a, P b):
		return a.x < b.x
# wbuild: fixture_group=namespace_private_error_test
