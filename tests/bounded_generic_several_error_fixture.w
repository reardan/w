# One error per bound: the first requirement the type does not provide,
# the count of the others, and a note for each of them.
# expect_fail
# expect_stderr: type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)' (and 2 more requirements)
# expect_stderr: bounded_generic_several_error_fixture.w:9:2: 'shape' also requires 'char* label(T* self)': no function 'blob_label' for 'char* label(blob* self)'
# expect_stderr: bounded_generic_several_error_fixture.w:11:2: 'shape' also requires 'bool operator==(T a, T b)': no 'bool operator==(blob a, blob b)'
interface shape[T]:
	int area(T* self)
	char* label(T* self)
	int scaled(T* self, int by)
	bool operator==(T a, T b)


int area_of[T: shape](T* value):
	return value.area()


struct blob:
	int size


int blob_scaled(blob* self, int by):
	return self.size * by


int main():
	blob b
	return area_of[blob](&b)
# wbuild: fixture_group=interface_error_test
