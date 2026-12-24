# A bounded generic's body is checked once, at its definition, against
# its bounds alone: nothing instantiates 'total', and 'ordered' has no
# operator+.
# expect_fail
# expect_stderr: 'T' is bounded by 'ordered', which does not provide '+'
# expect_stderr: 'T: ordered' is declared here; add a requirement to 'ordered' or another bound to 'T'
interface ordered[T]:
	bool operator<(T a, T b)


T total[T: ordered](T a, T b):
	return a + b


int main():
	return 0
# wbuild: fixture_group=interface_error_test
