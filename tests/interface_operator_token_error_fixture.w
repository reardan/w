# Only the operators a program can define can be required.
# expect_fail
# expect_stderr: operator '&' cannot be overloaded
interface masked[T]:
	T operator&(T a, T b)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
