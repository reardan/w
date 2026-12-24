# And no other type converts to it.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: a value of type 'int' does not convert to it
interface ordered[T]:
	bool operator<(T a, T b)


T into[T: ordered](T value, int n):
	value = n
	return value


int main():
	return 0
# wbuild: fixture_group=interface_error_test
