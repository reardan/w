# Arithmetic on two addresses is refused for every pointer type, though
# an unbounded generic would compile it.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'int*' does not satisfy 'additive': no built-in '+' on 'int*'
interface additive[T]:
	T operator+(T a, T b)


T sum[T: additive](T a, T b):
	return a + b


int main():
	int x = 1
	int* p = sum[int*](&x, &x)
	return 0
# wbuild: fixture_group=interface_error_test
