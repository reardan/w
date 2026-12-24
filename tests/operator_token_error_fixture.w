# expect_fail
# expect_stderr: operator '&' cannot be overloaded
# Only the binary arithmetic operators + - * / % and the comparisons
# '<' and '==' are definable; every other spelling after 'operator'
# that lexes as one operator token is rejected
# (docs/projects/operator_overloading.md).


struct optok_pt:
	int x
	int y


int operator&(optok_pt a, optok_pt b):
	return a.x & b.x


int main():
	return 0
# wbuild: fixture_group=operator_overload_error_test
