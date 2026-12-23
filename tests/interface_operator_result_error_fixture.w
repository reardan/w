# The comparison operators return bool, as their definitions must.
# expect_fail
# expect_stderr: operator '<' must return bool
interface ordered[T]:
	int operator<(T a, T b)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
