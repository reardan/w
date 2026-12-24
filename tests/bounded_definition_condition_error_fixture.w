# Truth is not something every type has.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: a condition needs a concrete type
interface ordered[T]:
	bool operator<(T a, T b)


int truth[T: ordered](T value):
	if (value): return 1
	return 0


int main():
	return 0
# wbuild: fixture_group=interface_error_test
