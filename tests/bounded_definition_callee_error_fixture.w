# Passing a 'T' to another bounded generic: the bounds of 'T' must
# include the callee's.
# expect_fail
# expect_stderr: 'T' does not satisfy 'shape' required by 'S' of generic 'area_of'; add 'shape' to the bound of 'T'
# expect_stderr: 'S: shape' is declared here
# expect_stderr: 'T: ordered' is declared here
interface ordered[T]:
	bool operator<(T a, T b)


interface shape[T]:
	int area(T* self)


int area_of[S: shape](S* value):
	return value.area()


int larger_area[T: ordered](T* a, T* b):
	if (*a < *b): return area_of[T](b)
	return area_of[T](a)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
