# The function exists under the right name with another signature: no
# conversion is applied, and a note points at the function.
# expect_fail
# expect_stderr: type 'blob' does not satisfy 'shape': 'blob_area' is 'int blob_area(blob*, int)', required 'int area(blob* self)'
# expect_stderr: bounded_generic_signature_error_fixture.w:18:5: 'blob_area' is declared here
interface shape[T]:
	int area(T* self)


int area_of[T: shape](T* value):
	return 1


struct blob:
	int size


int blob_area(blob* self, int scale):
	return self.size * scale


int main():
	blob b
	return area_of[blob](&b)
# wbuild: fixture_group=interface_error_test
