# A method requirement names the function the method sugar would call.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)'
# expect_stderr: 'shape' requires 'int area(T* self)'
# expect_stderr: required by 'T: shape' of generic 'area_of'
# reject_stderr: struct method
interface shape[T]:
	int area(T* self)


int area_of[T: shape](T* value):
	return value.area()


struct blob:
	int size


int main():
	blob b
	return area_of[blob](&b)
# wbuild: fixture_group=interface_error_test
