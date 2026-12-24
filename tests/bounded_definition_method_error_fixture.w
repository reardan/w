# A method the bounds do not require.
# expect_fail
# expect_stderr: 'T' is bounded by 'ordered', which does not provide a method 'area'
# expect_stderr: 'T: ordered' is declared here; add a requirement to 'ordered' or another bound to 'T'
interface ordered[T]:
	bool operator<(T a, T b)


int area_of[T: ordered](T* value):
	return value.area()


int main():
	return 0
# wbuild: fixture_group=interface_error_test
