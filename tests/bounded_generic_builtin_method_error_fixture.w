# A built-in type cannot satisfy a method requirement: the method sugar
# takes struct receivers only.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'int' does not satisfy 'shape': no method call on 'int' for 'int area(int* self)'
interface shape[T]:
	int area(T* self)


int area_of[T: shape](T* value):
	return value.area()


int int_area(int* self):
	return *self


int main():
	int x = 3
	return area_of[int](&x)
# wbuild: fixture_group=interface_error_test
