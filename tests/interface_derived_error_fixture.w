# '>' is derived from operator<, at every use; it is never required.
# expect_fail
# expect_stderr: operator '>' is derived from operator '<'; require 'bool operator<' instead
interface ordered[T]:
	bool operator>(T a, T b)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
