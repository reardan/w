# A generic sum type's bound is resolved like a function's.
# expect_fail
# expect_stderr: unknown interface 'missing'
enum option[T: missing]:
	none
	some(T value)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
