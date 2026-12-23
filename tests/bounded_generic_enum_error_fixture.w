# A bounded generic sum type does too.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'point' does not satisfy 'equatable': no 'bool operator==(point a, point b)'
# expect_stderr: required by 'T: equatable' of generic struct 'option'
interface equatable[T]:
	bool operator==(T a, T b)


enum option[T: equatable]:
	none
	some(T value)


struct point:
	int x


int main():
	point p
	option[point] o = option[point].some(p)
	return 0
# wbuild: fixture_group=interface_error_test
