# A qualified name must name a member of the namespace.
# expect_fail
# expect_stderr: 'missing' is not declared in namespace 'geo'
namespace geo:
	int f():
		return 1


int main():
	return geo.missing()
# wbuild: fixture_group=namespace_error_test
