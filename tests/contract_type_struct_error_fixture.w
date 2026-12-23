# A clause is a condition: a struct value is not one (W0484).
# expect_fail
# expect_stderr: 'requires' clause must be an integer, bool or pointer expression, got 'pair'
# expect_stderr: contract_type_struct_error_fixture.w:11:2
struct pair:
	int a
	int b


int f(pair p):
	requires p
	return p.a


int main(int argc, int argv):
	pair q
	q.a = 1
	q.b = 2
	return f(q)
# wbuild: fixture_group=contract_error_test
