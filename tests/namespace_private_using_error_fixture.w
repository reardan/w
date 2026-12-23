# 'using' does not open a namespace's private members: a name that
# resolves to one through 'using' is the same error.
# expect_fail
# expect_stderr: 'helper' is private to namespace 'geo'
namespace geo:
	private int helper(int x):
		return x * 2

	int api(int x):
		return helper(x)


using geo


int main():
	return api(1) + helper(1)
# wbuild: fixture_group=namespace_private_error_test
