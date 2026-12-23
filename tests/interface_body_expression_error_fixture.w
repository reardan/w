# A body line that does not start with a type.
# expect_fail
# expect_stderr: an interface body holds function prototypes (found '3 + 4')
interface shape[T]:
	3 + 4


int main():
	return 0
# wbuild: fixture_group=interface_error_test
