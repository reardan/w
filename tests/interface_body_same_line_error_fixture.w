# The body starts on the line after the header.
# expect_fail
# expect_stderr: an interface body starts on a new, indented line
interface shape[T]: pass


int main():
	return 0
# wbuild: fixture_group=interface_error_test
