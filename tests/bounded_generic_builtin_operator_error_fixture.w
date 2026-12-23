# The built-in operators of a type are a fixed table: float has no '%'.
# expect_fail
# expect_stderr: type 'float' does not satisfy 'modular': no built-in '%' on 'float'
# expect_stderr: 'modular' requires 'T operator%(T a, T b)'
interface modular[T]:
	T operator%(T a, T b)


T remainder[T: modular](T a, T b):
	return a % b


int main():
	float f = remainder[float](1.5, 2.5)
	return 0
# wbuild: fixture_group=interface_error_test
