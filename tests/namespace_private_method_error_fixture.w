# A private method of a namespaced struct cannot be called from outside
# the namespace, although the struct itself is public.
# expect_fail
# expect_stderr: 'rect_secret' is private to namespace 'geo'
namespace geo:
	struct rect:
		int w

	private int rect_secret(rect* r):
		return r.w

	int rect_open(rect* r):
		return r.secret()


int main():
	geo.rect r
	r.w = 1
	return r.open() + r.secret()
# wbuild: fixture_group=namespace_private_error_test
