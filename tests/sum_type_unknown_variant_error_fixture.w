# A case naming a variant the sum type does not have.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: 'shape' has no variant 'square'
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case square(w): return w
		default: return 0
