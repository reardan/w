# ...and exactly two of them.
# wfixture: --streaming
# expect_fail
# expect_stderr: an operator requirement takes two parameters of type 'T': 'T operator-(T a)'
interface negatable[T]:
	T operator-(T a)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
