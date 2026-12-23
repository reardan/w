# An interface is a declaration: it cannot take a namespace's name.
# expect_fail
# expect_stderr: 'geo' is already declared as a namespace
namespace geo:
	int one():
		return 1


interface geo[T]:
	int area(T* self)


int main():
	return geo.one() - 1
# wbuild: fixture_group=interface_error_test
