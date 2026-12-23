# The receiver is the first parameter, not a later one.
# wfixture: --streaming
# expect_fail
# expect_stderr: a method requirement takes 'S*' first: 'int scaled(int by, S* self)' (method calls pass the receiver's address)
interface shape[S]:
	int scaled(int by, S* self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
