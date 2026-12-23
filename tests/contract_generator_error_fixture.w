# A generator has no single entry and exit to check (W0488).
# expect_fail
# expect_stderr: contract clauses are not allowed on a generator function
# expect_stderr: contract_generator_error_fixture.w:9:2
import lib.generator


generator int counter(int n):
	requires n >= 0
	for i in range(n):
		yield i


int main(int argc, int argv):
	return 0
# wbuild: fixture_group=contract_error_test
