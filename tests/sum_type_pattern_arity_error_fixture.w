# A pattern binds exactly the variant's fields.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: variant 'rect' of 'shape' has 2 field(s), but the pattern binds 1
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case rect(w): return w
		default: return 0
