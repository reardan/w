# Several variants may share an arm only when it binds nothing.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: a case with several variants cannot bind fields
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case circle, rect(a, b): return 1
		default: return 0
