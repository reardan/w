# A loop over a 'list[T]' of records yields pointers, so the comparison
# below is between a 'T*' and a 'T' for a record type: the requirement is
# between two values. Indexing ('xs[i] < low') reads a value for every type.
# expect_fail
# expect_stderr: 'T' is bounded by 'ordered', which does not provide '<' for 'T*' and 'T'
interface ordered[T]:
	bool operator<(T a, T b)


int below[T: ordered](list[T] xs, T low):
	int n = 0
	for x in xs:
		if (x < low): n = n + 1
	return n


int main():
	return 0
# wbuild: fixture_group=interface_error_test
