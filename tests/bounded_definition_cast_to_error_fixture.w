# Nor can a value be cast to the parameter type.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: 'cast' needs a concrete type
interface ordered[T]:
	bool operator<(T a, T b)


T made[T: ordered](int value):
	return cast(T, value)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
