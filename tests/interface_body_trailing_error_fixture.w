# Nothing follows a prototype on its line but an optional ';'.
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int area(T* self) more')
interface shape[T]:
	int area(T* self) more


int main():
	return 0
# wbuild: fixture_group=interface_error_test
