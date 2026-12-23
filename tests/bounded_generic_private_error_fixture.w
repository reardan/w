# A generic is a global name, so it cannot be bounded by a private
# member of a namespace.
# expect_fail
# expect_stderr: 'hidden' is private to namespace 'geo'
namespace geo:
	private interface hidden[T]:
		int area(T* self)


int total[T: geo.hidden](T* a):
	return 1


int main():
	return 0
# wbuild: fixture_group=interface_error_test
