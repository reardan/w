# A parameter list that does not close on its line.
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int area(T* self,')
interface shape[T]:
	int area(T* self,
		int n)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
