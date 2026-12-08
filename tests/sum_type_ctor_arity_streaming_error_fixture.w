# A constructor passes exactly the variant's fields (streaming front end).
# wbuild: fixture_group=sum_type_error_test
# wfixture: --streaming
# expect_fail
# expect_stderr: variant 'circle' of 'shape' takes 1 field(s), got 0
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

shape g():
	return shape.circle
