# A parameter starts with its type.
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int area(...)')
interface shape[T]:
	int area(...)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
