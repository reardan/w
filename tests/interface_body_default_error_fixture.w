# A requirement's parameters take no default values.
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int area(T* self, int scale = 3)')
interface shape[T]:
	int area(T* self, int scale = 3)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
