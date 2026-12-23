# Clauses belong to the definition, never to a prototype (W0486).
# expect_fail
# expect_stderr: contract clauses belong at the head of a function body: an extern declaration or a prototype cannot carry them
# expect_stderr: contract_prototype_error_fixture.w:6:1
int f(int n);
requires n


int f(int n):
	return n


int main(int argc, int argv):
	return f(1)
# wbuild: fixture_group=contract_error_test
