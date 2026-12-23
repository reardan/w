# '!=' is derived from operator==.
# expect_fail
# expect_stderr: operator '!=' is derived from operator '=='; require 'bool operator==' instead
interface equatable[T]:
	bool operator!=(T a, T b)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
