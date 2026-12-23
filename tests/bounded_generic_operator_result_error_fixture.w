# A user operator with another result type than the requirement's.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'money' does not satisfy 'additive': 'operator+' is 'int operator+(money, money)', required 'money operator+(money a, money b)'
# expect_stderr: 'operator+' is declared here
interface additive[T]:
	T operator+(T a, T b)


T sum[T: additive](T a, T b):
	return a + b


struct money:
	int cents


int operator+(money a, money b):
	return a.cents + b.cents


int main():
	money m
	money n = sum[money](m, m)
	return n.cents
# wbuild: fixture_group=interface_error_test
