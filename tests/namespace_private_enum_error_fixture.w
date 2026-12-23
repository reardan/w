# The constants of a private enum are private with it.
# expect_fail
# expect_stderr: 'slow' is private to namespace 'geo'
namespace geo:
	private enum mode:
		fast
		slow

	int api():
		return slow


int main():
	return geo.slow
# wbuild: fixture_group=namespace_private_error_test
