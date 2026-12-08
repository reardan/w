# A match body holds only 'case' and 'default' clauses.
# wbuild: fixture_group=sum_type_error_test
# expect_fail
# expect_stderr: 'case' or 'default' expected in match body
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		pass
	return 0
