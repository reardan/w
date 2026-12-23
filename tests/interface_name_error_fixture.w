# 'interface' at the start of a declaration is followed by a name.
# expect_fail
# expect_stderr: interface name expected after 'interface'
interface 3[T]:
	pass


int main():
	return 0
# wbuild: fixture_group=interface_error_test
