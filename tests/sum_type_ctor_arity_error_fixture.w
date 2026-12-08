# A constructor passes exactly the variant's fields (AST front end).
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: variant 'rect' of 'shape' takes 2 field(s), got 1
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

shape g():
	return shape.rect(1)
