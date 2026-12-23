# A requirement that never names the type parameter constrains nothing.
# expect_fail
# expect_stderr: requirement 'int count()' does not mention 'T'
interface counted[T]:
	int count()


int main():
	return 0
# wbuild: fixture_group=interface_error_test
