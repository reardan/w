# A 'module private' file's namespace is named after its module path;
# a namespace block that already has that name is a conflict.
# expect_fail
# expect_stderr: a 'module private' file cannot take the name of an existing namespace ('tests.module_private_shapes')
namespace tests:
	namespace module_private_shapes:
		int marker = 1


import tests.module_private_shapes
# wbuild: fixture_group=module_private_error_test
