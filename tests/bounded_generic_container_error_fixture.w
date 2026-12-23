# A container has '==' (identity) and nothing else.
# expect_fail
# expect_stderr: type 'list[int]' does not satisfy 'ordered': no built-in '<' on 'list[int]'
interface ordered[T]:
	bool operator<(T a, T b)


T largest[T: ordered](T a, T b):
	if (a < b): return b
	return a


int main():
	list[int] xs = new list[int]
	list[int] ys = largest[list[int]](xs, xs)
	return 0
# wbuild: fixture_group=interface_error_test
