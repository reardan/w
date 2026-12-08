# A decimal literal from 2147483648 to 4294967295 wraps to a negative
# int on every target, like a hex literal with bit 31 set, and now warns
# the same way (grammar/int_literal.w); cast(int, ...) keeps the bit
# pattern quietly. The warning is the only diagnostic here.
# expect_stderr: warning: decimal integer literal is above 2147483647 and wraps to a negative int on every target; use cast(int, ...) if the bit pattern is intended
# reject_stderr: error:
int main():
	int fnv = 2166136261
	int quiet = cast(int, 2166136261)
	if (fnv != quiet): return 1
	return 0
