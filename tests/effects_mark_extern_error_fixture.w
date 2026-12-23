# An extern declaration has no body to check, so it cannot carry an
# effect mark: a call to foreign code is I/O (grammar/object_attributes.w).
# expect_fail
# expect_stderr: effect marks ('@no_io', '@no_alloc', '@pure', '@assume_pure') apply to a function, not to an extern declaration
@no_io
extern int abs(int x)


int main():
	return abs(-1)
# wbuild: fixture_group=effects_error_test
