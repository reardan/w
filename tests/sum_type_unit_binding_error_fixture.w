# A unit variant has no fields to bind.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: variant 'empty' of 'shape' has no fields to bind
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case empty(x): return x
		default: return 0
