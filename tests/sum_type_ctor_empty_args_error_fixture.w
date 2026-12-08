# A variant with fields needs its arguments (streaming front end).
# wbuild: fixture_group=sum_type_error_test
# wfixture: --streaming
# expect_fail
# expect_stderr: variant 'rect' of 'shape' takes 2 field(s), got 0
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

shape g():
	return shape.rect()
