# The same for a bounded generic struct.
# expect_fail
# expect_stderr: 'T' does not satisfy 'shape' required by 'S' of generic struct 'framed'; add 'shape' to the bound of 'T'
interface ordered[T]:
	bool operator<(T a, T b)


interface shape[T]:
	int area(T* self)


struct framed[S: shape]:
	S inner
	int border


int frame[T: ordered](T value):
	framed[T] f
	f.border = 1
	return f.border


int main():
	return 0
# wbuild: fixture_group=interface_error_test
