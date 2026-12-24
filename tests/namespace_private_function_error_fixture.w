# A private namespace member cannot be named from outside the namespace.
# expect_fail
# expect_stderr: 'helper' is private to namespace 'geo'
namespace geo:
	private int helper(int x):
		return x * 2

	int api(int x):
		return helper(x)


int main():
	return geo.helper(1)
# wbuild: fixture_group=namespace_private_error_test
