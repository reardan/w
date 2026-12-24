# A literal is of a concrete type.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: a literal needs a concrete type
interface ordered[T]:
	bool operator<(T a, T b)


T zero[T: ordered](T value):
	T z = 0
	return z


int main():
	return 0
# wbuild: fixture_group=interface_error_test
