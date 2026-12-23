# A bound lists an interface once.
# wfixture: --streaming
# expect_fail
# expect_stderr: the bound of 'T' repeats 'ordered'
interface ordered[T]:
	bool operator<(T a, T b)


T largest[T: ordered + ordered](T a, T b):
	return a


int main():
	return 0
# wbuild: fixture_group=interface_error_test
