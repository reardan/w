# The unprefixed form satisfies a requirement for the one type its
# first parameter points to, not for another.
# expect_fail
# expect_stderr: type 'crate' does not satisfy 'shape': no function 'crate_area' for 'int area(crate* self)'
interface shape[T]:
	int area(T* self)


int area_of[T: shape](T* value):
	return value.area()


struct blob:
	int size


struct crate:
	int size


int area(blob* self):
	return self.size


int main():
	blob b
	crate c
	return area_of[blob](&b) + area_of[crate](&c)
# wbuild: fixture_group=interface_error_test
