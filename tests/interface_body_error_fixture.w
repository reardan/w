# An interface body line that is not a function prototype.
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int x')
interface shape[T]:
	int area(T* self)
	int x


int main():
	return 0
# wbuild: fixture_group=interface_error_test
