# The type parameter is not optional.
# expect_fail
# expect_stderr: interface 'shape' takes exactly one type parameter: 'interface NAME[T]:'
interface shape:
	int area(shape* self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
