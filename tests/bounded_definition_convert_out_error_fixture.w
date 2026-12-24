# A value of the parameter type converts to no other type.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: it does not convert to 'int'
interface ordered[T]:
	bool operator<(T a, T b)


int out[T: ordered](T value):
	int n = value
	return n


int main():
	return 0
# wbuild: fixture_group=interface_error_test
