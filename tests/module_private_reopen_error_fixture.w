# A module's namespace cannot be reopened with a namespace block.
# expect_fail
# expect_stderr: a 'module private' file cannot be reopened with a namespace block ('tests.module_private_shapes')
import tests.module_private_shapes


namespace tests:
	namespace module_private_shapes:
		int peek():
			return helper(1)
# wbuild: fixture_group=module_private_error_test
