# --overflow=trap (K2, docs/projects/overflow_trap.md): arithmetic the
# compiler folds must not overflow the target word. On a 64-bit word a
# literal has at most 32 significant bits, so the operands are folded
# shifts.
# wfixture: x64 --overflow=trap
# expect_fail
# expect_stderr: error: integer overflow in a constant expression under --overflow=trap; use wrap_add(), wrap_sub() or wrap_mul() where wraparound is intended
int main():
	int top = (1 << 62) + (1 << 62)
	return top & 1
