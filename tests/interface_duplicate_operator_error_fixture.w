# ...and one per operator.
# expect_fail
# expect_stderr: interface 'ordered' already requires 'operator<'
interface ordered[T]:
	bool operator<(T a, T b)
	bool operator<(T x, T y)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
