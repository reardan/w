# Another namespace is outside too, and the token that follows a block
# is checked from outside the block.
# expect_fail
# expect_stderr: 'helper' is private to namespace 'geo'
namespace geo:
	private int helper(int x):
		return x * 2


namespace other:
	int f():
		return geo.helper(1)


int main():
	return other.f()
# wbuild: fixture_group=namespace_private_error_test
