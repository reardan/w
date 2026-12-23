# wbuild: x64
# wbuild: arch=arm64
# wbuild: arch=wasm
# Contract clauses (docs/projects/contracts.md, unit K1): 'requires' is
# checked at entry, 'ensures' at every exit with 'result' naming the
# value being returned. Passing contracts are ordinary assertions here;
# the failing side uses expect_trap, which forks (wasm skips those and
# tests/contract_trap_fixture.w covers them there). The same source is
# also compiled by the streaming front end, under --ast-required, with
# --contracts=off and under --safe.
# wbuild: step="bin/wv2 x86 --streaming tests/contract_test.w -o bin/contract_test_streaming"
# wbuild: step="bin/contract_test_streaming" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 --streaming tests/contract_test.w -o bin/contract_test_streaming64"
# wbuild: step="bin/contract_test_streaming64" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x86 --ast-required tests/contract_test.w -o bin/contract_test_required"
# wbuild: step="bin/contract_test_required" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 --inline tests/contract_test.w -o bin/contract_test_inline64"
# wbuild: step="bin/contract_test_inline64" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x86 --no-regs --no-inline tests/contract_test.w -o bin/contract_test_plain"
# wbuild: step="bin/contract_test_plain" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x64 --contracts=off tests/contract_test.w -o bin/contract_test_off64"
# wbuild: step="bin/contract_test_off64 --filter=off_build" expect_stdout="1 passed"
# wbuild: step="bin/wv2 arm64_darwin tests/contract_test.w -o bin/contract_test_darwin"
# wbuild: step="bin/wv2 win64 tests/contract_test.w -o bin/contract_test_win64.exe"
import lib.testing
import lib.result


struct span:
	int low
	int high


struct account:
	int balance
	int limit


int contract_events
int contract_floor
int contract_argument
span* contract_span


# --- requires ---

int isqrt(int n):
	requires n >= 0
	ensures result * result <= n
	ensures (result + 1) * (result + 1) > n
	int r = 0
	while ((r + 1) * (r + 1) <= n): r = r + 1
	return r


# Several clauses, a global and a call in one
int floor_of(int x):
	return contract_floor


int clamp_low(int value, int low, int high):
	requires low <= high
	requires value >= floor_of(value)
	if (value < low): return low
	if (value > high): return high
	return value


# A pointer is a condition too, and '&&' short-circuits
int span_width(span* s):
	requires s
	requires (s != 0) && (s.low <= s.high)
	return s.high - s.low


# A clause continued on deeper-indented lines, and a comment after one
int in_range(int value, int low, int high):
	requires low <= high   # an empty range has no members
	requires (value >= low) &&
		(value <= high)
	return value - low


# --- ensures ---

# Every return and the early exit check the same clause
int sign_of(int x):
	ensures (result >= -1) && (result <= 1)
	ensures (x == 0) || (result != 0)
	if (x < 0): return -1
	if (x == 0): return 0
	return 1


# The fall-through end of a void function, reading a global
void count_event(int amount):
	requires amount > 0
	ensures contract_events > 0
	contract_events = contract_events + amount


# A local named 'result' is hidden while the clause is compiled: the
# clause's 'result' is the returned value
int double_of(int x):
	ensures result == x + x
	int result = 1
	result = x * 2
	return result


# The body's locals are not in scope at an exit: 'limit' is the global
int limit = 100


int capped(int x):
	ensures result <= limit
	int limit = 5
	if (x > limit * 20): return limit * 20
	return x


# Narrow integers, bools, chars, floats and pointers as 'result'
int8 small_sum(int8 a, int8 b):
	ensures result == a + b
	return a + b


uint16 wide_low(int x):
	ensures result < 65536
	return x & 65535


bool is_even(int x):
	ensures result == ((x & 1) == 0)
	return (x & 1) == 0


char upper_of(char c):
	requires (c >= 'a') && (c <= 'z')
	ensures (result >= 'A') && (result <= 'Z')
	return c - 32


float half_of(float x):
	ensures result + result == x
	return x / 2.0


char* skip_blanks(char* text):
	requires text != 0
	ensures result != 0
	ensures result[0] != ' '
	int i = 0
	while (text[i] == ' '): i = i + 1
	return &text[i]


span* span_new(int low, int high):
	requires low <= high
	ensures result.low == low
	ensures result.high - result.low >= 0
	span* s = new span
	s.low = low
	s.high = high
	return s


# A struct returned by value: 'result' is a copy of what the caller gets
span span_of(int a, int b):
	ensures result.low <= result.high
	ensures result.high - result.low == (a > b ? a - b : b - a)
	span s
	s.low = a
	s.high = b
	if (a > b):
		s.low = b
		s.high = a
	return s


# Methods are plain functions with a receiver
int account_withdraw(account* a, int amount):
	requires amount > 0
	requires a.balance - amount >= 0 - a.limit
	ensures result == a.balance
	a.balance = a.balance - amount
	return a.balance


# Generic functions check per instantiation
T largest[T](T a, T b):
	ensures (result >= a) && (result >= b)
	if (a > b): return a
	return b


T checked_first[T](T* items, int count):
	requires count > 0
	return items[0]


# Deferred statements run first: 'ensures' sees the state they left
int contract_depth


int balanced_work(int x):
	ensures contract_depth == 0
	ensures result == x + 1
	contract_depth = contract_depth + 1
	defer contract_depth = contract_depth - 1
	if (x < 0): return x + 1
	return x + contract_depth


# A loop with promoted registers, a return inside it, a parameter that
# the loop steps
int find_first(int* items, int count, int wanted):
	requires count >= 0
	ensures (result == -1) || ((result >= 0) && (result < count))
	ensures (result == -1) || (items[result] == wanted)
	for i in range(count):
		if (items[i] == wanted): return i
	return -1


int count_down(int n):
	requires n >= 0
	ensures result >= 0
	ensures n >= 0
	int steps = 0
	while (n > 0):
		if (steps > 1000): return steps
		n = n - 1
		steps = steps + 1
	return steps


# A small leaf that the inliner takes in a loop: the clause is checked
# at the call site
int bump(int x):
	requires x >= 0
	ensures result > x
	return x + 1


int bump_many(int n):
	int total = 0
	for i in range(n): total = total + bump(i)
	return total


# '?' propagates an error result out of the function: an exit like any
wresult[int]* parse_digit(int c):
	if ((c < '0') || (c > '9')): return result_new_error[int](22)
	return result_new_ok[int](c - '0')


wresult[int]* two_digits(int a, int b):
	ensures result != 0
	ensures contract_events >= 0
	int high = parse_digit(a)?
	int low = parse_digit(b)?
	return result_new_ok[int](high * 10 + low)


# A brace body
int brace_abs(int x) {
	requires x > -1000000
	ensures result >= 0
	if (x < 0) { return 0 - x; }
	return x
}


# Layout around clauses: comments, blank lines, quoted text and block
# comments, which the register scan steps over as the parser does.
int layout_gap(int x):
	requires x >= 0  # a trailing comment
	# a comment line between the clauses

	ensures result == x + 1
	# and one before the body

	int y = x + 1
	return y


int layout_text(char* s, int n):
	requires (s[0] != '"') && (s[0] != 39)
	requires strcmp(s, c"it's # not a comment") != 0
	ensures result /* the sum */ == n + 1
	int total = n + 1
	return total


# In a brace body a ';' or the closing '}' ends a clause
int brace_semi(int x) {
	requires x > 0;
	ensures result > x;
	int y = x + x;
	return y;
}


# Small enough to be emitted in place of its call
int brace_tiny(int x) {
	requires x > 0;
	return x + 1;
}


void brace_close(int x) {
	requires x > 0 }


# --- tests ---

void test_requires_passes():
	contract_floor = 0 - 100
	assert_equal(4, isqrt(17))
	assert_equal(0, isqrt(0))
	assert_equal(5, clamp_low(5, 1, 9))
	assert_equal(1, clamp_low(-3, 1, 9))
	span s
	s.low = 3
	s.high = 10
	assert_equal(7, span_width(&s))
	assert_equal(2, in_range(5, 3, 8))


void test_ensures_passes():
	assert_equal(-1, sign_of(-9))
	assert_equal(0, sign_of(0))
	assert_equal(1, sign_of(4))
	contract_events = 0
	count_event(3)
	assert_equal(3, contract_events)
	assert_equal(14, double_of(7))
	assert_equal(7, capped(7))


void test_result_types():
	assert_equal(-3, small_sum(-5, 2))
	assert_equal(1, wide_low(65537))
	asserts(c"is_even", is_even(4))
	asserts(c"is_even odd", is_even(5) == 0)
	assert_equal('Q', upper_of('q'))
	asserts(c"half_of", half_of(5.0) == 2.5)
	char* rest = skip_blanks(c"   word")
	assert_equal('w', rest[0])
	span* s = span_new(2, 9)
	assert_equal(9, s.high)
	free(s)
	span v = span_of(8, 3)
	assert_equal(3, v.low)
	assert_equal(8, v.high)


void test_method_and_generic():
	account a
	a.balance = 50
	a.limit = 20
	assert_equal(40, a.withdraw(10))
	assert_equal(-20, a.withdraw(60))
	assert_equal(9, largest[int](4, 9))
	asserts(c"largest float", largest[float](2.5, 1.5) == 2.5)
	int[3] cells
	cells[0] = 6
	assert_equal(6, checked_first[int](&cells[0], 3))


void test_defer_runs_before_ensures():
	contract_depth = 0
	assert_equal(4, balanced_work(3))
	assert_equal(-1, balanced_work(-2))
	assert_equal(0, contract_depth)


void test_loops_and_inlining():
	int[5] items
	for i in range(5): items[i] = i * 3
	assert_equal(2, find_first(&items[0], 5, 6))
	assert_equal(-1, find_first(&items[0], 5, 7))
	assert_equal(9, count_down(9))
	assert_equal(55, bump_many(10))


void test_propagation():
	wresult[int]* good = two_digits('4', '2')
	asserts(c"two_digits ok", good.ok)
	assert_equal(42, good.value)
	wresult[int]* bad = two_digits('4', 'x')
	asserts(c"two_digits error", bad.ok == 0)
	assert_equal(7, brace_abs(-7))


# The failing side: each helper breaks exactly one clause.
void fail_requires():
	isqrt(contract_argument)


void fail_requires_second_clause():
	clamp_low(5, 9, 1)


void fail_requires_call():
	contract_floor = 50
	clamp_low(5, 1, 9)


void fail_requires_null():
	span_width(contract_span)


void fail_requires_continued():
	in_range(9, 3, 8)


int broken_sign(int x):
	ensures (result >= -1) && (result <= 1)
	if (x < 0): return -2
	if (x == 0): return 0
	return 2


void fail_ensures_early_return():
	broken_sign(contract_argument)


void fail_ensures_late_return():
	broken_sign(5)


void broken_event(int amount):
	ensures contract_events > 100
	contract_events = amount


void fail_ensures_fall_through():
	broken_event(3)


void fail_ensures_method():
	account a
	a.balance = 10
	a.limit = 0
	a.withdraw(11)


T broken_largest[T](T a, T b):
	ensures (result >= a) && (result >= b)
	if (a > b): return b
	return a


void fail_ensures_generic():
	broken_largest[int](3, 8)


void fail_requires_generic():
	int[2] cells
	checked_first[int](&cells[0], contract_argument)


int unbalanced_work(int x):
	ensures contract_depth == 0
	contract_depth = contract_depth + 1
	defer contract_depth = contract_depth + x
	return x


void fail_ensures_after_defer():
	contract_depth = 0
	unbalanced_work(4)


span broken_span(int a, int b):
	ensures result.low <= result.high
	span s
	s.low = a
	s.high = b
	return s


void fail_ensures_struct():
	broken_span(9, 2)


float broken_half(float x):
	ensures result + result == x
	return x / 3.0


void fail_ensures_float():
	broken_half(5.0)


void fail_ensures_inlined():
	int total = 0
	int i = 0 - 3
	while (i < 3):
		total = total + bump(i)
		i = i + 1


wresult[int]* broken_digits(int a):
	ensures result.ok
	int digit = parse_digit(a)?
	return result_new_ok[int](digit)


void fail_ensures_propagated():
	# called for its trap: the postcondition fails before a result exists
	_ := broken_digits('x')


void fail_requires_brace():
	brace_abs(-2000000)


void test_requires_fails():
	contract_argument = 0 - 4
	expect_trap(fail_requires, c"requires failed: n >= 0\n  in isqrt (")
	expect_trap(fail_requires, c"tests/contract_test.w:")
	expect_trap(fail_requires, c"stack trace (most recent call first):")
	expect_trap(fail_requires_second_clause, c"requires failed: low <= high\n  in clamp_low (")
	expect_trap(fail_requires_call, c"requires failed: value >= floor_of(value)\n")
	contract_span = 0
	expect_trap(fail_requires_null, c"requires failed: s\n  in span_width (")
	expect_trap(fail_requires_continued, c"requires failed: (value >= low) && (value <= high)\n  in in_range (")
	expect_trap(fail_requires_brace, c"requires failed: x > -1000000\n")


void test_ensures_fails():
	contract_argument = 0 - 4
	expect_trap(fail_ensures_early_return, c"ensures failed: (result >= -1) && (result <= 1)\n  in broken_sign (")
	expect_trap(fail_ensures_late_return, c"ensures failed: (result >= -1) && (result <= 1)\n  in broken_sign (")
	expect_trap(fail_ensures_fall_through, c"ensures failed: contract_events > 100\n  in broken_event (")
	expect_trap(fail_ensures_method, c"requires failed: a.balance - amount >= 0 - a.limit\n  in account_withdraw (")
	expect_trap(fail_ensures_after_defer, c"ensures failed: contract_depth == 0\n  in unbalanced_work (")
	expect_trap(fail_ensures_struct, c"ensures failed: result.low <= result.high\n  in broken_span (")
	expect_trap(fail_ensures_float, c"ensures failed: result + result == x\n  in broken_half (")
	expect_trap(fail_ensures_propagated, c"ensures failed: result.ok\n  in broken_digits (")


void test_generic_and_inlined_fail():
	expect_trap(fail_ensures_generic, c"ensures failed: (result >= a) && (result >= b)\n  in broken_largest")
	contract_argument = 0
	expect_trap(fail_requires_generic, c"requires failed: count > 0\n  in checked_first")
	expect_trap(fail_ensures_inlined, c"requires failed: x >= 0\n  in bump (")


void fail_layout_gap():
	layout_gap(0 - 1)


void fail_layout_text():
	layout_text(c"it's # not a comment", 1)


void fail_brace_semi():
	brace_semi(0)


void fail_brace_tiny():
	contract_events = brace_tiny(contract_argument)


void fail_brace_close():
	brace_close(0)


# The reported text is the expression: no trailing comment, no ';', no '}'
void test_clause_layout():
	assert_equal(4, layout_gap(3))
	assert_equal(8, layout_text(c"abc", 7))
	assert_equal(10, brace_semi(5))
	int total = 0
	for i in range(1, 4): total = total + brace_tiny(i)
	assert_equal(9, total)
	brace_close(1)
	expect_trap(fail_layout_gap, c"requires failed: x >= 0\n  in layout_gap (")
	expect_trap(fail_layout_text, c"requires failed: strcmp(s, c\"it's # not a comment\") != 0\n  in layout_text (")
	expect_trap(fail_brace_semi, c"requires failed: x > 0\n  in brace_semi (")
	contract_argument = 0
	expect_trap(fail_brace_tiny, c"requires failed: x > 0\n  in brace_tiny (")
	expect_trap(fail_brace_close, c"requires failed: x > 0\n  in brace_close (")


# Whether the checks are compiled in: a clause that counts its own runs.
int contract_probe_runs


int contract_probe():
	contract_probe_runs = contract_probe_runs + 1
	return 1


int probed(int x):
	requires contract_probe()
	ensures contract_probe()
	return x


# Built with --contracts=off the clauses are not there: no clause runs
# and nothing traps.
void test_off_build():
	contract_probe_runs = 0
	assert_equal(3, probed(3))
	if (contract_probe_runs == 0):
		assert_equal(0, isqrt(0 - 4))
		assert_equal(-2, broken_sign(-1))
		assert_equal(2, broken_sign(9))
	else: assert_equal(2, contract_probe_runs)
