# The clauses of a match start on the line after its header.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: match body must start on a new line
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s: return 0
