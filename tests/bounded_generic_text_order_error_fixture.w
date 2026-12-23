# '<' on char* compares addresses: an ordering bound refuses it and
# says why.
# expect_fail
# expect_stderr: type 'char*' does not satisfy 'ordered': '<' on 'char*' compares addresses, not text; wrap the text in a struct with operator<, or use a comparator
interface ordered[T]:
	bool operator<(T a, T b)


T largest[T: ordered](T a, T b):
	if (a < b): return b
	return a


int main():
	char* s = largest[char*](c"pear", c"apple")
	return 0
# wbuild: fixture_group=interface_error_test
