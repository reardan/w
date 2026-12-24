# Script statements build the implicit main, which is a global name: a
# 'module private' file holds declarations only.
# expect_fail
# expect_stderr: a 'module private' file cannot hold statements (found 'print')
import lib.lib
module private


int helper():
	return 1


print(c"hello\x0a")
# wbuild: fixture_group=module_private_error_test
