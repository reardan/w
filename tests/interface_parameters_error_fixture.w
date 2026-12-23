# The first version has interfaces over one type.
# expect_fail
# expect_stderr: interface 'converts' takes exactly one type parameter: 'interface NAME[T]:'
interface converts[A, B]:
	B convert(A* self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
