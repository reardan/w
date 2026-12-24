# A private namespace hides everything in it from outside its parent.
# expect_fail
# expect_stderr: 'hidden.depth' is private to namespace 'geo'
namespace geo:
	private namespace hidden:
		int depth():
			return 7

	int api():
		return hidden.depth()


int main():
	return geo.api() + geo.hidden.depth()
# wbuild: fixture_group=namespace_private_error_test
