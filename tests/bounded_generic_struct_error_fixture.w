# A bounded generic struct checks its type argument when the instance
# is created.
# expect_fail
# expect_stderr: type 'point' does not satisfy 'ordered': no 'bool operator<(point a, point b)'
# expect_stderr: bounded_generic_struct_error_fixture.w:20:12
# expect_stderr: required by 'T: ordered' of generic struct 'heap'
interface ordered[T]:
	bool operator<(T a, T b)


struct heap[T: ordered]:
	T* items


struct point:
	int x


int main():
	heap[point] h
	return 0
# wbuild: fixture_group=interface_error_test
