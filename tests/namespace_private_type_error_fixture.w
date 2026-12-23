# A private struct of a namespace cannot be named as a type from outside.
# expect_fail
# expect_stderr: 'node' is private to namespace 'geo'
namespace geo:
	private struct node:
		int v

	int api():
		node n
		n.v = 1
		return n.v


int main():
	geo.node n
	return 0
# wbuild: fixture_group=namespace_private_error_test
