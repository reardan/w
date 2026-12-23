# A bound names an interface; a near miss gets the usual suggestion, at
# the bound, whether or not anything instantiates the generic.
# expect_fail
# expect_stderr: unknown interface 'orderd'
# expect_stderr: bounded_generic_unknown_error_fixture.w:11:14
# expect_stderr: did you mean 'ordered'?
interface ordered[T]:
	bool operator<(T a, T b)


T largest[T: orderd](T a, T b):
	return a


int main():
	return 0
# wbuild: fixture_group=interface_error_test
