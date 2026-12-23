# The namespace is declared after the generic: the bound is still
# checked for privacy once it resolves.
# expect_fail
# expect_stderr: 'hidden' is private to namespace 'geo'
# expect_stderr: bounded_generic_private_later_error_fixture.w:6:14
int total[T: geo.hidden](T* a):
	return 1


namespace geo:
	private interface hidden[T]:
		int area(T* self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
