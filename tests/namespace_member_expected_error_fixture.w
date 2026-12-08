# A namespace name followed by '.' needs a member name.
# expect_fail
# expect_stderr: identifier expected after namespace 'geo'
namespace geo:
	int f():
		return 1


int main():
	return geo. f()
# wbuild: fixture_group=namespace_error_test
