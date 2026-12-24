# A private type reached through 'using', on the streaming front end.
# wfixture: --streaming
# expect_fail
# expect_stderr: 'node' is private to namespace 'geo'
namespace geo:
	private struct node:
		int v


using geo


int main():
	node n
	return 0
# wbuild: fixture_group=namespace_private_error_test
