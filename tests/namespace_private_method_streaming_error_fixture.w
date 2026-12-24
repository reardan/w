# The private method rejection on the streaming front end.
# wfixture: --streaming
# expect_fail
# expect_stderr: 'rect_secret' is private to namespace 'geo'
namespace geo:
	struct rect:
		int w

	private int rect_secret(rect* r):
		return r.w


int main():
	geo.rect r
	r.w = 1
	return r.secret()
# wbuild: fixture_group=namespace_private_error_test
