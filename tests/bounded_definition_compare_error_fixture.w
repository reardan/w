# '==' is not derived from operator<: a body that compares for equality
# needs a bound that requires operator==.
# expect_fail
# expect_stderr: 'T' is bounded by 'ordered', which does not provide '=='
interface ordered[T]:
	bool operator<(T a, T b)


int same[T: ordered](T a, T b):
	if (a == b): return 1
	return 0


int main():
	return 0
# wbuild: fixture_group=interface_error_test
