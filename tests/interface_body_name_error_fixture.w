# A prototype needs a name before its parameter list.
# expect_fail
# expect_stderr: an interface body holds function prototypes (found 'int(T * self)')
interface shape[T]:
	int(T * self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
