# An operator requirement is about two values of the parameter's type.
# expect_fail
# expect_stderr: an operator requirement takes two parameters of type 'T': 'T operator*(T a, int k)'
interface scalable[T]:
	T operator*(T a, int k)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
