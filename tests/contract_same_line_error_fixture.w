# A body on the signature's line cannot hold a clause (W0490).
# expect_fail
# expect_stderr: 'requires' clause needs a line of its own at the head of an indented or braced function body
# expect_stderr: contract_same_line_error_fixture.w:5:15
int f(int n): requires n > 0


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
