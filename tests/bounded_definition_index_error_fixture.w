# Indexing a value of the parameter type.
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: indexing needs a concrete type
interface ordered[T]:
	bool operator<(T a, T b)


int at[T: ordered](T value):
	return value[0]


int main():
	return 0
# wbuild: fixture_group=interface_error_test
