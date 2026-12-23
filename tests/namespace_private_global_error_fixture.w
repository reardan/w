# A private global of a namespace, read from the global namespace.
# expect_fail
# expect_stderr: 'scale' is private to namespace 'geo'
namespace geo:
	private int scale = 3

	int api(int x):
		return x * scale


int main():
	return geo.api(1) + geo.scale
# wbuild: fixture_group=namespace_private_error_test
