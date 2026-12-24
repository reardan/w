# The message names every bound of the parameter.
# expect_fail
# expect_stderr: 'T' is bounded by 'ordered + shape', which does not provide '*'
# expect_stderr: 'T: ordered + shape' is declared here; add a requirement to 'ordered + shape' or another bound to 'T'
interface ordered[T]:
	bool operator<(T a, T b)


interface shape[T]:
	int area(T* self)


T scaled[T: ordered + shape](T a, T b):
	return a * b


int main():
	return 0
# wbuild: fixture_group=interface_error_test
