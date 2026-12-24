# A private member of a nested namespace is hidden from the enclosing
# namespace too: privacy opens inward, not outward.
# expect_fail
# expect_stderr: 'deep' is private to namespace 'geo.inner'
namespace geo:
	namespace inner:
		private int deep():
			return 1

	int peek():
		return inner.deep()


int main():
	return geo.peek()
# wbuild: fixture_group=namespace_private_error_test
