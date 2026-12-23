# '@must_use' on a function with no result to use.
# expect_fail
# expect_stderr: error: '@must_use' on 'nothing', which returns no value
# expect_stderr: must_use_void_error_fixture.w:8:2
import lib.lib


@must_use
void nothing():
	pass


int main():
	nothing()
	return 0
