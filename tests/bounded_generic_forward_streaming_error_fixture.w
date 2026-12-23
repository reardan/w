# The same under the streaming front end.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'money' does not satisfy 'shape': no function 'money_area' for 'int area(money* self)'
# expect_stderr: bounded_generic_forward_streaming_error_fixture.w:15:9
struct money:
	int cents


interface shape[T]:
	int area(T* self)


int early(money* m):
	return area_of[money](m)


int area_of[T: shape](T* value):
	return value.area()


int main():
	money m
	return early(&m)
# wbuild: fixture_group=interface_error_test
