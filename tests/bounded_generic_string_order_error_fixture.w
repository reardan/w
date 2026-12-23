# The same for string, through inference.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'string' does not satisfy 'ordered': '<' on 'string' compares addresses, not text; wrap the text in a struct with operator<, or use a comparator
interface ordered[T]:
	bool operator<(T a, T b)


T largest[T: ordered](T a, T b):
	if (a < b): return b
	return a


int main():
	string a = "pear"
	string b = "apple"
	string s = largest(a, b)
	return 0
# wbuild: fixture_group=interface_error_test
