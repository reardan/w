# A requirement's other types are ordinary type names.
# expect_fail
# expect_stderr: unknown type name: 'nope'
interface shape[T]:
	int area(T* self, nope scale)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
