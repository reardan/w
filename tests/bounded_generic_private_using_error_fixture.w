# 'using' does not make a private interface visible to a bound.
# wfixture: --streaming
# expect_fail
# expect_stderr: 'hidden' is private to namespace 'geo'
namespace geo:
	private interface hidden[T]:
		int area(T* self)


using geo


int total[T: hidden](T* a):
	return 1


int main():
	return 0
# wbuild: fixture_group=interface_error_test
