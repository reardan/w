# Method calls pass the receiver's address, so a method requirement
# takes a pointer to the parameter first.
# expect_fail
# expect_stderr: a method requirement takes 'T*' first: 'int area(T self)' (method calls pass the receiver's address)
interface shape[T]:
	int area(T self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
