# '@must_use' on a global.
# expect_fail
# expect_stderr: error: '@must_use' on 'counter', which is not a function
# expect_stderr: must_use_global_error_fixture.w:8:2
import lib.lib


@must_use("a global has no result")
int counter


int main():
	return counter
