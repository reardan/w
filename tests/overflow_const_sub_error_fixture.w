# --overflow=trap (K2): a folded subtraction below the 64-bit word's
# minimum. The first difference is the minimum itself and fits.
# wfixture: x64 --overflow=trap
# expect_fail
# expect_stderr: error: integer overflow in a constant expression under --overflow=trap; use wrap_add(), wrap_sub() or wrap_mul() where wraparound is intended
int main():
	int low = (0 - (1 << 62)) - (1 << 62) - 1
	return low & 1
