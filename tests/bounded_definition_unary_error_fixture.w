# A unary operator is not a requirement an interface can state, so no
# bound provides it.
# expect_fail
# expect_stderr: 'T' is bounded by 'ordered', which does not provide '-'
interface ordered[T]:
	bool operator<(T a, T b)


T negated[T: ordered](T a):
	return -a


int main():
	return 0
# wbuild: fixture_group=interface_error_test
