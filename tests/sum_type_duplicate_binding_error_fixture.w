# A pattern binds each name once.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: duplicate binding 'w' in a match pattern
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case rect(w, w): return w
		default: return 0
