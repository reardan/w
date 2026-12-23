# --overflow=trap (K2): the negation of the word's minimum value, folded.
# wfixture: x64 --overflow=trap
# expect_fail
# expect_stderr: error: integer overflow in a constant expression under --overflow=trap; use wrap_add(), wrap_sub() or wrap_mul() where wraparound is intended
int main():
	int low = -(1 << 63)
	return low & 1
