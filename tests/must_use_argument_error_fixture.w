# '@must_use(...)' takes a string: the reason shown to the caller.
# expect_fail
# expect_stderr: error: attribute '@must_use' expects a "string" argument
import lib.lib


@must_use(3)
int three():
	return 3


int main():
	return three()
