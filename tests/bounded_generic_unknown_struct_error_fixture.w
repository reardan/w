# A generic struct's bound is resolved like a function's.
# wfixture: --streaming
# expect_fail
# expect_stderr: unknown interface 'nothing'
struct holder[T: nothing]:
	T value


int main():
	return 0
# wbuild: fixture_group=interface_error_test
