# A constructor naming a variant the sum type does not have, with a
# did-you-mean over its variants.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: 'shape' has no variant 'cirle'
# expect_stderr: did you mean 'circle'?
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

shape g():
	return shape.cirle(1)
