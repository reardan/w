# --overflow=trap (K2): the folds of '+', '-' and '*' that overflow a
# 32-bit word. Each line is reported; the first is what stops the build.
# wfixture: x86 --overflow=trap
# expect_fail
# expect_stderr: error: integer overflow in a constant expression under --overflow=trap; use wrap_add(), wrap_sub() or wrap_mul() where wraparound is intended
# expect_stderr: overflow_const_x86_error_fixture.w:
int main():
	int a = 2147483647 + 1
	int b = (0 - 2147483647 - 1) - 1
	int c = 65536 * 32768
	return (a ^ b ^ c) & 1
