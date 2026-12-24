# Dereferencing a value of the parameter type (a 'T*' dereferences as
# usual).
# expect_fail
# expect_stderr: 'T' is a bounded type parameter: '*' needs a concrete type
interface ordered[T]:
	bool operator<(T a, T b)


int through[T: ordered](T value):
	int n = *value
	return n


int main():
	return 0
# wbuild: fixture_group=interface_error_test
