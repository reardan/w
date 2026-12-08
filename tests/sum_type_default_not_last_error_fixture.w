# 'default' must be the last clause of a match.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: 'default' must be the last clause in a match
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		default: return 0
		case empty: return 1
