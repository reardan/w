# wbuild: arch=arm64_darwin x64 arch=arm64 arch=wasm
/*
Integer division under --div-check=on, the default (K3,
docs/projects/division_check.md): the results every target must agree
on. INT_MIN / -1 is the wrapped INT_MIN and INT_MIN % -1 is 0, where
x86 and x64 raised SIGFPE and wasm trapped; every other quotient and
remainder is what the bare instruction computes, with the guards in
place (a divisor only known at run time) and without them (a constant
divisor other than 0 and -1). The trap for a zero divisor is
tests/div_trap_fixture.w's.

Operands go through opaque() so no fold sees them: a division of two
constants is folded at compile time and never reaches the emitters.
*/
import lib.testing


int word_min():
	return 1 << (__word_size__ * 8 - 1)


int word_max():
	return ~word_min()


int opaque(int v):
	return v


# wraps: the helper also divides the minimum by -1, which wraps by definition
@wrapping
int sdiv(int a, int b):
	return a / b


# wraps: the helper also takes the minimum modulo -1
@wrapping
int smod(int a, int b):
	return a % b


uint udiv(uint a, uint b):
	return a / b


uint umod(uint a, uint b):
	return a % b


# Small enough to be inlined at a call site in a loop.
# wraps: the minimum divided by -1 is asserted to wrap
@wrapping
int ratio(int a, int b):
	return a / b


# wraps: the minimum modulo -1 is asserted to give 0 without a trap
@wrapping
int bucket(int a, int b):
	return a % b


# wraps: asserts that the minimum divided by -1 wraps
@wrapping
void test_int_min_by_minus_one_wraps():
	int m = word_min()
	int minus = opaque(0 - 1)
	assert_equal(m, sdiv(m, minus))
	assert_equal(0, smod(m, minus))
	assert_equal(m, m / minus)
	assert_equal(0, m % minus)
	# a literal -1 divisor takes the same guard
	assert_equal(m, m / -1)
	assert_equal(0, m % -1)
	assert_equal(m, opaque(m) / -1)
	assert_equal(0, opaque(m) % -1)


# wraps: asserts that the minimum divided by -1 wraps
@wrapping
void test_int_min_by_minus_one_compound():
	int m = word_min()
	int minus = opaque(0 - 1)
	int q = m
	q /= minus
	assert_equal(m, q)
	int r = m
	r %= minus
	assert_equal(0, r)
	q = m
	q /= -1
	assert_equal(m, q)
	r = m
	r %= -1
	assert_equal(0, r)


void test_minus_one_divisor_negates():
	int minus = opaque(0 - 1)
	assert_equal(0 - 7, sdiv(7, minus))
	assert_equal(7, sdiv(0 - 7, minus))
	assert_equal(0, sdiv(0, minus))
	assert_equal(0, smod(7, minus))
	assert_equal(0, smod(0 - 7, minus))
	assert_equal(word_min() + 1, sdiv(word_max(), minus))
	assert_equal(word_max(), sdiv(word_min() + 1, minus))
	assert_equal(0 - 7, opaque(7) / -1)
	assert_equal(0, opaque(7) % -1)


# A sub-word operand is widened to the word, divided there and truncated
# on store, so int32's extreme wraps on a 64-bit word exactly as the
# word's own does on a 32-bit one.
# wraps: asserts that the minimum divided by -1 wraps
@wrapping
void test_int32_min_by_minus_one():
	int32 a = 0 - 2147483647 - 1
	int32 b = opaque(0 - 1)
	int32 q = a / b
	int32 r = a % b
	assert_equal(0 - 2147483647 - 1, q)
	assert_equal(0, r)
	int32 c = a
	c /= b
	assert_equal(0 - 2147483647 - 1, c)
	c = a
	c %= b
	assert_equal(0, c)
	int16 s = 0 - 32768
	int16 t = opaque(0 - 1)
	int16 u = s / t
	assert_equal(0 - 32768, u)
	assert_equal(32768, s / t)
	assert_equal(0, s % t)


void test_truncation_toward_zero():
	assert_equal(0 - 3, sdiv(0 - 7, 2))
	assert_equal(0 - 1, smod(0 - 7, 2))
	assert_equal(0 - 3, sdiv(7, 0 - 2))
	assert_equal(1, smod(7, 0 - 2))
	assert_equal(3, sdiv(0 - 7, 0 - 2))
	assert_equal(0 - 1, smod(0 - 7, 0 - 2))
	assert_equal(0, sdiv(0, 5))
	assert_equal(0, smod(0, 5))
	assert_equal(1, sdiv(word_min(), word_min()))
	assert_equal(0, smod(word_min(), word_min()))
	assert_equal(0, sdiv(word_max(), word_min()))
	assert_equal(word_max(), smod(word_max(), word_min()))


# Constant divisors carry no check: the results must match the checked
# run-time divisor's for the same values.
void test_constant_divisors_agree():
	int v = 0 - 60
	while (v <= 60):
		int x = opaque(v)
		assert_equal(sdiv(x, 10), x / 10)
		assert_equal(smod(x, 10), x % 10)
		assert_equal(sdiv(x, 0 - 7), x / -7)
		assert_equal(smod(x, 0 - 7), x % -7)
		assert_equal(sdiv(x, __word_size__), x / sizeof(int))
		assert_equal(sdiv(x, 6), x / (2 * 3))
		assert_equal(sdiv(x, 0 - 1), x / -1)
		assert_equal(smod(x, 0 - 1), x % -1)
		v = v + 1


# A divisor outside int32 (x64, arm64) is a constant like any other: no
# check, and the quotient of the plain instruction.
void test_wide_constant_divisor():
	if (__word_size__ != 8): return;
	int big = opaque(1) << 40
	int x = opaque(7) << 42
	assert_equal(28, x / (1 << 40))
	assert_equal(sdiv(x + 5, big), (x + 5) / (1 << 40))
	assert_equal(5, (x + 5) % (1 << 40))
	assert_equal(0 - 28, (0 - x) / (1 << 40))


void test_unsigned_division():
	uint umax = cast(uint, 0 - 1)
	uint high = cast(uint, word_min())
	# all ones is the largest divisor, not -1: no wrapped negation
	assert_equal(0, cast(int, udiv(5, umax)))
	assert_equal(5, cast(int, umod(5, umax)))
	assert_equal(1, cast(int, udiv(umax, umax)))
	assert_equal(0, cast(int, umod(umax, umax)))
	assert_equal(word_max(), cast(int, udiv(umax, 2)))
	assert_equal(1, cast(int, umod(umax, 2)))
	assert_equal(1, cast(int, udiv(umax, high)))
	assert_equal(word_max(), cast(int, umod(umax, high)))
	uint q = umax
	q /= opaque(2)
	assert_equal(word_max(), cast(int, q))
	uint r = umax
	r %= high
	assert_equal(word_max(), cast(int, r))
	assert_equal(word_max(), cast(int, umax / 2))


# i, total and d live in registers across the loop on x86 and x64; the
# guards sit inside it.
int loop_sum(int n, int d):
	int total = 0
	for i in range(n):
		total = total + (i * 7 + 3) / d + (i % d)
	return total


void test_division_in_a_promoted_loop():
	assert_equal(1167166, loop_sum(1000, opaque(3)))
	assert_equal(0 - 3499500, loop_sum(1000, opaque(0 - 1)))
	assert_equal(3499500, loop_sum(1000, opaque(1)))
	int[8] values
	int total = 0
	for i in range(8):
		values[i] = (100 + i) / (i + 1)
		total = total + values[i] % (i + 2)
	assert_equal(100, values[0])
	assert_equal(13, values[7])
	assert_equal(20, total)


void test_inlined_callee_in_a_loop():
	int d = opaque(7)
	int total = 0
	for i in range(100):
		total = total + ratio(i * 5, d) + bucket(i, d)
	assert_equal(3788, total)
	int m = word_min()
	int minus = opaque(0 - 1)
	total = 0
	for j in range(3):
		total = total + bucket(m, minus)
		assert_equal(m, ratio(m, minus))
	assert_equal(0, total)
