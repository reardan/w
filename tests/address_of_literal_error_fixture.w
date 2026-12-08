# '&7' used to compile to the literal's value used as an address, so
# the store through it segfaulted at run time (grammar/unary_expression.w).
# expect_fail
# expect_stderr: error: cannot take the address of a literal
int main():
	int32* c = &7
	c[0] = 1
	return 0
