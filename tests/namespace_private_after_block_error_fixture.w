# The declaration right after a namespace block starts with a token the
# tokenizer read while the block was still open; it is checked again
# from outside.
# expect_fail
# expect_stderr: 'node' is private to namespace 'geo'
namespace geo:
	private struct node:
		int v
geo.node* first = 0


int main():
	return 0
# wbuild: fixture_group=namespace_private_error_test
