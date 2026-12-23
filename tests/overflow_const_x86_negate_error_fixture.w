# --overflow=trap (K2): the negation of a 32-bit word's minimum, folded.
# wfixture: x86 --overflow=trap
# expect_fail
# expect_stderr: error: integer overflow in a constant expression under --overflow=trap; use wrap_add(), wrap_sub() or wrap_mul() where wraparound is intended
int main():
	int low = -(0 - 2147483647 - 1)
	return low & 1
