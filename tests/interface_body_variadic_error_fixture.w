# ...and are not variadic.
# wfixture: --streaming
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int area(T* self, int... rest)')
interface shape[T]:
	int area(T* self, int... rest)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
