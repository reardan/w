# A generic's body is compiled outside every namespace, so a private
# function does not satisfy a requirement: reported at the use instead
# of in the body.
# expect_fail
# expect_stderr: type 'geo.circle' does not satisfy 'shape': 'circle_area' is private to namespace 'geo'
# reject_stderr: in instantiation
interface shape[T]:
	int area(T* self)


int area_of[T: shape](T* value):
	return value.area()


namespace geo:
	struct circle:
		int r

	private int circle_area(circle* self):
		return self.r


int main():
	geo.circle c
	return area_of[geo.circle](&c)
# wbuild: fixture_group=interface_error_test
