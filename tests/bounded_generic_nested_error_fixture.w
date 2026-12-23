# An unbounded generic that passes its parameter to a bounded one: the
# error is at the call in its body, and a note names the instantiation
# that reached it.
# expect_fail
# expect_stderr: type 'money' does not satisfy 'shape': no function 'money_area' for 'int area(money* self)'
# expect_stderr: bounded_generic_nested_error_fixture.w:17:18
# expect_stderr: bounded_generic_nested_error_fixture.w:26:20: in instantiation 'outer[money]', first requested here
interface shape[T]:
	int area(T* self)


int area_of[T: shape](T* value):
	return value.area()


int outer[T](T* value):
	return area_of[T](value)


struct money:
	int cents


int main():
	money m
	return outer[money](&m)
# wbuild: fixture_group=interface_error_test
