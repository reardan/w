# Built-in arithmetic gives the operand's own type.
# expect_fail
# expect_stderr: type 'float' does not satisfy 'counted': 'operator+' on 'float' is 'float', required 'int operator+(float a, float b)'
interface counted[T]:
	int operator+(T a, T b)


int both[T: counted](T a, T b):
	return a + b


int main():
	return both[float](1.5, 2.5)
# wbuild: fixture_group=interface_error_test
