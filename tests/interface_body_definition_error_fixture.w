# A requirement is a prototype: it has no body of its own.
# wfixture: --streaming
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int area(T* self):')
interface shape[T]:
	int area(T* self):
		return 1


int main():
	return 0
# wbuild: fixture_group=interface_error_test
