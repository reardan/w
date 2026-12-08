# A namespace block holds declarations, not imports.
# expect_fail
# expect_stderr: 'import' is not supported inside a namespace
namespace geo:
	import lib.lib
# wbuild: fixture_group=namespace_error_test
