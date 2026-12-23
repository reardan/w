# One requirement per method name: W has no overloading.
# expect_fail
# expect_stderr: interface 'shape' already requires 'area'
interface shape[T]:
	int area(T* self)
	char* area(T* self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
