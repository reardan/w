# A bound is an interface, not another generic.
# wfixture: --streaming
# expect_fail
# expect_stderr: 'pick' is not an interface
T pick[T](T a):
	return a


struct holder[T: pick]:
	T value


int main():
	return 0
# wbuild: fixture_group=interface_error_test
