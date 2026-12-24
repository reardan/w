# A cast needs to know the type it converts.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: 'cast' needs a concrete type
interface ordered[T]:
	bool operator<(T a, T b)


int raw[T: ordered](T value):
	return cast(int, value)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
