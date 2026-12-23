# A contract clause after the first statement of the body (W0480,
# docs/projects/contracts.md): clauses are the head of the body, and a
# clause inside a nested block is the same mistake.
# expect_fail
# expect_stderr: 'requires' clause must come before the first statement of the function body
# expect_stderr: contract_after_statement_error_fixture.w:9:2
int f(int n):
	int x = n
	requires n > 0
	return x


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
