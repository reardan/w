# A unit variant takes no arguments.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: variant 'empty' of 'shape' takes 0 field(s), got 1
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

shape g():
	return shape.empty(3)
