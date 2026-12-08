# Each variant may be matched once.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: variant 'empty' is already matched
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case empty: return 1
		case circle, empty: return 2
		default: return 0
