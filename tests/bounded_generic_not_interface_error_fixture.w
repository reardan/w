# A bound is an interface, not a type.
# expect_fail
# expect_stderr: 'point' is not an interface
struct point:
	int x


T largest[T: point](T a, T b):
	return a


int main():
	return 0
# wbuild: fixture_group=interface_error_test
