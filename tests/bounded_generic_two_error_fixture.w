# Two bounds on one parameter are two checks, each with its own error;
# one missing requirement more reads "1 more requirement".
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'blob' does not satisfy 'ordered': no 'bool operator<(blob a, blob b)'
# expect_stderr: type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)' (and 1 more requirement)
interface ordered[T]:
	bool operator<(T a, T b)


interface shape[T]:
	int area(T* self)
	int width(T* self)


int larger_area[T: ordered + shape](T* a, T* b):
	return a.area()


struct blob:
	int size


int main():
	blob b
	return larger_area[blob](&b, &b)
# wbuild: fixture_group=interface_error_test
