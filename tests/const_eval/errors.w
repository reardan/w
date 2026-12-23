/*
Compile-time evaluation prototype (docs/projects/compile_time_evaluation.md):
functions whose evaluation must fail, or must take the documented result
of an edge case. tools/wconsteval.w evaluates them one call at a time
(--call=name:argument); nothing runs them natively.
*/


# 100 / (n - 3): a zero divisor at n == 3
int divide_by(int n):
	return 100 / (n - 3)


# Never returns under wraparound: the step limit ends the evaluation.
int spin(int n):
	while (n == n):
		n = n + 1
	return n


# The most negative 32-bit value divided by -n: with n == 1 it wraps to
# itself on a 4-byte word (--div-check=on) and is an ordinary 2^31 on an
# 8-byte word.
int most_negative_over(int n):
	int low = -2147483647 - 1
	return low / (0 - n)
