# A match without 'default' must name every variant of the sum type.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: match on 'shape' is not exhaustive: missing 'rect', 'empty'
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case circle(r): return r
	return 1
