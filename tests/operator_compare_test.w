# wbuild: x64
# wbuild: step="bin/wv2 --strict --streaming tests/operator_compare_test.w -o bin/operator_compare_streaming"
# wbuild: step="bin/operator_compare_streaming"
# wbuild: step="bin/wv2 --strict --streaming x86 tests/operator_compare_test.w -o bin/operator_compare_streaming_x86"
# wbuild: step="bin/operator_compare_streaming_x86"
import lib.testing

/*
Comparison operators for struct values (docs/projects/operator_overloading.md,
rust_gap_plan B5). 'bool operator<(T a, T b)' and 'bool operator==(T a, T b)'
are the two definable ones; '>', '<=', '>=' derive from operator< and '!='
from operator== at the use site. Covered here: all six spellings on struct
operands, mixed operand types in both orders, left-to-right evaluation of the
operands of a swapped comparison, one definition call per comparison, results
as ordinary bool values, forward declarations, unions, nested definitions,
float operands (an x64 float literal is float64 and folds to the 'float'
definition), pointers keeping address comparison, stack discipline in loop
conditions and short-circuit paths (struct-returning calls as operands
included), generic bodies ('largest[T]' with '>'),
and list.sort() / list.sorted() on struct elements. The extra steps run the
same file through the --streaming front end on both word sizes.
*/


struct oc_point:
	int x
	int y


struct oc_wide:
	int a
	int b
	int c
	char* name


struct oc_one:
	int v


struct oc_money:
	float amount


union oc_word:
	int i
	char* p


int oc_less_calls
int oc_equal_calls
int oc_trace


# Forward declaration: the definition follows the first use below.
bool operator<(oc_wide a, oc_wide b);


bool operator<(oc_point a, oc_point b):
	oc_less_calls = oc_less_calls + 1
	if (a.x != b.x): return a.x < b.x
	return a.y < b.y


bool operator==(oc_point a, oc_point b):
	oc_equal_calls = oc_equal_calls + 1
	return (a.x == b.x) && (a.y == b.y)


# Mixed operand types: the same spelling with distinct operand types,
# each order its own definition.
bool operator<(oc_point a, int b):
	return a.x < b


bool operator<(int a, oc_point b):
	return a < b.x


bool operator==(oc_point a, int b):
	return a.x == b


bool operator<(oc_one a, oc_one b):
	return a.v < b.v


bool operator==(oc_one a, oc_one b):
	return a.v == b.v


bool operator<(oc_money a, float b):
	return a.amount < b


bool operator<(float a, oc_money b):
	return a < b.amount


bool operator==(oc_word a, oc_word b):
	return a.i == b.i


bool operator<(oc_word a, oc_word b):
	return a.i < b.i


int oc_wide_before(oc_wide a, oc_wide b):
	if (a < b): return 1
	return 0


bool operator<(oc_wide a, oc_wide b):
	return strcmp(a.name, b.name) < 0


# A definition can use another type's operators in its body.
struct oc_segment:
	oc_point from
	oc_point to


bool operator==(oc_segment a, oc_segment b):
	return (a.from == b.from) && (a.to == b.to)


bool operator<(oc_segment a, oc_segment b):
	if (a.from != b.from): return a.from < b.from
	return a.to < b.to


oc_point oc_make(int x, int y):
	oc_trace = oc_trace * 10 + x
	return oc_point(x, y)


void test_six_spellings():
	oc_point a = oc_point(1, 2)
	oc_point b = oc_point(1, 3)
	assert_equal(1, a < b)
	assert_equal(0, b < a)
	assert_equal(0, a > b)
	assert_equal(1, b > a)
	assert_equal(1, a <= b)
	assert_equal(0, b <= a)
	assert_equal(0, a >= b)
	assert_equal(1, b >= a)
	assert_equal(0, a == b)
	assert_equal(1, a != b)
	assert_equal(0, a < a)
	assert_equal(0, a > a)
	assert_equal(1, a <= a)
	assert_equal(1, a >= a)
	assert_equal(1, a == a)
	assert_equal(0, a != a)


# Every use is exactly one call of its definition, derived or not.
void test_one_call_per_comparison():
	oc_point a = oc_point(1, 2)
	oc_point b = oc_point(2, 1)
	oc_less_calls = 0
	oc_equal_calls = 0
	int sum = (a < b) + (a > b) + (a <= b) + (a >= b)
	assert_equal(2, sum)
	assert_equal(4, oc_less_calls)
	assert_equal(0, oc_equal_calls)
	sum = (a == b) + (a != b)
	assert_equal(1, sum)
	assert_equal(4, oc_less_calls)
	assert_equal(2, oc_equal_calls)


# 'a > 5' calls operator<(int, oc_point) with the operands swapped,
# 'a >= 5' calls operator<(oc_point, int) and inverts it.
void test_mixed_operand_types():
	oc_point a = oc_point(4, 0)
	assert_equal(1, a < 5)
	assert_equal(0, a < 4)
	assert_equal(0, a > 5)
	assert_equal(1, a > 3)
	assert_equal(1, a <= 4)
	assert_equal(0, a <= 3)
	assert_equal(1, a >= 4)
	assert_equal(0, a >= 5)
	assert_equal(1, 3 < a)
	assert_equal(0, 4 < a)
	assert_equal(1, 5 > a)
	assert_equal(0, 4 > a)
	assert_equal(1, 4 <= a)
	assert_equal(0, 5 <= a)
	assert_equal(1, 4 >= a)
	assert_equal(0, 3 >= a)
	assert_equal(1, a == 4)
	assert_equal(1, a != 5)


# A swapped comparison still evaluates its left operand first: only the
# argument order of the call changes.
void test_evaluation_order():
	oc_trace = 0
	assert_equal(0, oc_make(1, 0) > oc_make(2, 0))
	assert_equal(12, oc_trace)
	oc_trace = 0
	assert_equal(1, oc_make(3, 0) <= oc_make(4, 0))
	assert_equal(34, oc_trace)
	oc_trace = 0
	assert_equal(1, oc_make(5, 0) < oc_make(6, 0))
	assert_equal(56, oc_trace)
	oc_trace = 0
	assert_equal(1, oc_make(7, 0) != oc_make(8, 0))
	assert_equal(78, oc_trace)


void test_bool_results():
	oc_point a = oc_point(1, 1)
	oc_point b = oc_point(2, 2)
	bool less = a < b
	bool same = a == b
	assert_equal(1, less)
	assert_equal(0, same)
	assert_equal(1, !same)
	assert_equal(1, !(a > b))
	int picked = 0
	if a < b: picked = 1
	assert_equal(1, picked)
	picked = (a > b) ? 10 : 20
	assert_equal(20, picked)
	# short-circuit: the right comparison must not run
	oc_less_calls = 0
	if ((a == b) && (a < b)): picked = 99
	assert_equal(0, oc_less_calls)
	if ((a != b) || (a < b)): picked = 30
	assert_equal(0, oc_less_calls)
	assert_equal(30, picked)


void test_forward_declared_and_wide():
	oc_wide apple = oc_wide(1, 2, 3, c"apple")
	oc_wide pear = oc_wide(1, 2, 3, c"pear")
	assert_equal(1, oc_wide_before(apple, pear))
	assert_equal(0, oc_wide_before(pear, apple))
	assert_equal(1, pear > apple)
	assert_equal(1, apple <= apple)


void test_nested_definitions():
	oc_segment s = oc_segment(oc_point(0, 0), oc_point(1, 1))
	oc_segment t = oc_segment(oc_point(0, 0), oc_point(1, 2))
	assert_equal(1, s < t)
	assert_equal(1, t > s)
	assert_equal(1, s != t)
	assert_equal(1, s == s)
	assert_equal(1, s >= s)


# An x64 float literal is float64: it resolves to the 'float' definition.
void test_float_operand():
	oc_money m = oc_money(2.5)
	float limit = 3.0
	assert_equal(1, m < limit)
	assert_equal(1, m < 3.0)
	assert_equal(0, m > 3.0)
	assert_equal(1, m > 2.0)
	assert_equal(1, m <= 2.5)
	assert_equal(1, 2.0 < m)
	assert_equal(1, 3.0 >= m)


void test_union_operands():
	oc_word a
	oc_word b
	a.i = 3
	b.i = 4
	assert_equal(1, a < b)
	assert_equal(1, b >= a)
	assert_equal(1, a != b)
	b.i = 3
	assert_equal(1, a == b)


# Pointers to structs are not struct values: they compare as addresses
# and never consult the definitions.
void test_pointers_compare_addresses():
	oc_point[2] pair
	pair[0] = oc_point(9, 9)
	pair[1] = oc_point(1, 1)
	oc_point* first = &pair[0]
	oc_point* second = &pair[1]
	oc_less_calls = 0
	oc_equal_calls = 0
	assert_equal(1, first < second)
	assert_equal(0, first == second)
	assert_equal(1, first != second)
	assert_equal(1, first == &pair[0])
	assert_equal(0, oc_less_calls)
	assert_equal(0, oc_equal_calls)
	assert_equal(0, *first < *second)
	assert_equal(1, oc_less_calls)


# A comparison is stack-neutral: a loop condition that runs it a million
# times must not drift, with a struct-returning call as an operand too.
void test_loop_conditions():
	oc_point i = oc_point(0, 0)
	oc_point limit = oc_point(1000000, 0)
	int steps = 0
	while (i < limit):
		i.x = i.x + 1
		steps = steps + 1
	assert_equal(1000000, steps)
	steps = 0
	i.x = 0
	while (limit > i):
		i.x = i.x + 1000
		steps = steps + 1
	assert_equal(1000, steps)
	steps = 0
	oc_trace = 0
	while (oc_make(steps, 0) != oc_make(500, 0)): steps = steps + 1
	assert_equal(500, steps)


oc_point operator+(oc_point a, oc_point b):
	return oc_point(a.x + b.x, a.y + b.y)


oc_point oc_quiet(int x):
	return oc_point(x, 0)


# A struct-returning call as the LEFT operand parks its return buffer
# on the stack below the operand word. The operator's call is that
# buffer's last reader and releases it, for arithmetic definitions too:
# three million iterations would overflow the stack otherwise.
void test_call_operands_do_not_leak():
	int steps = 0
	while (oc_quiet(steps) != oc_quiet(3000000)): steps = steps + 1
	assert_equal(3000000, steps)
	steps = 0
	oc_point one = oc_point(1, 0)
	while (oc_quiet(steps) + one + one < oc_quiet(3000000) + one): steps = steps + 1
	assert_equal(2999999, steps)
	steps = 0
	while ((oc_quiet(steps) + one).x <= 3000000): steps = steps + 1
	assert_equal(3000000, steps)
	oc_point sum = oc_quiet(1) + oc_quiet(2) + oc_quiet(3)
	assert_equal(6, sum.x)


T oc_largest[T](list[T] xs):
	T best = xs[0]
	for i in range(1, xs.length):
		if (xs[i] > best): best = xs[i]
	return best


T oc_smallest[T](list[T] xs):
	T best = xs[0]
	for i in range(1, xs.length):
		if (xs[i] < best): best = xs[i]
	return best


int oc_count_equal[T](list[T] xs, T want):
	int n = 0
	for i in range(xs.length):
		if (xs[i] == want): n = n + 1
	return n


int oc_count_other[T](list[T] xs, T want):
	int n = 0
	for i in range(xs.length):
		if (xs[i] != want): n = n + 1
	return n


T oc_clamp[T](T value, T low, T high):
	if (value <= low): return low
	if (value >= high): return high
	return value


# The same generic bodies serve a struct with the operators and int.
void test_generic_bodies():
	list[oc_point] points = new list[oc_point]
	points.push(oc_point(3, 1))
	points.push(oc_point(9, 2))
	points.push(oc_point(4, 3))
	points.push(oc_point(9, 1))
	oc_point top = oc_largest[oc_point](points)
	assert_equal(9, top.x)
	assert_equal(2, top.y)
	oc_point low = oc_smallest[oc_point](points)
	assert_equal(3, low.x)
	assert_equal(1, oc_count_equal[oc_point](points, oc_point(4, 3)))
	assert_equal(3, oc_count_other[oc_point](points, oc_point(4, 3)))
	oc_point clamped = oc_clamp[oc_point](oc_point(20, 0), oc_point(0, 0), oc_point(10, 0))
	assert_equal(10, clamped.x)
	list[int] ints = list[int]{5, 8, 2}
	assert_equal(8, oc_largest[int](ints))
	assert_equal(2, oc_smallest[int](ints))
	assert_equal(1, oc_count_equal[int](ints, 8))
	assert_equal(7, oc_clamp[int](7, 0, 10))
	points.free()
	ints.free()


# list.sort() orders struct elements with their operator<, in place and
# stably: elements that compare equal keep their order.
void test_list_sort():
	list[oc_point] points = new list[oc_point]
	points.push(oc_point(3, 1))
	points.push(oc_point(9, 2))
	points.push(oc_point(4, 3))
	points.push(oc_point(3, 0))
	points.push(oc_point(1, 5))
	points.sort()
	assert_equal(5, points.length)
	assert_equal(1, points[0].x)
	assert_equal(3, points[1].x)
	assert_equal(0, points[1].y)
	assert_equal(3, points[2].x)
	assert_equal(1, points[2].y)
	assert_equal(4, points[3].x)
	assert_equal(9, points[4].x)
	points.free()


void test_list_sort_is_stable():
	# operator<(oc_wide) orders by name only; field a records the push order
	list[oc_wide] wide = new list[oc_wide]
	wide.push(oc_wide(1, 0, 0, c"pear"))
	wide.push(oc_wide(2, 0, 0, c"apple"))
	wide.push(oc_wide(3, 0, 0, c"pear"))
	wide.push(oc_wide(4, 0, 0, c"apple"))
	wide.push(oc_wide(5, 0, 0, c"fig"))
	wide.sort()
	assert_equal(2, wide[0].a)
	assert_equal(4, wide[1].a)
	assert_equal(5, wide[2].a)
	assert_equal(1, wide[3].a)
	assert_equal(3, wide[4].a)
	wide.free()


# sorted() returns a new list and leaves the receiver alone.
void test_list_sorted():
	list[oc_wide] wide = new list[oc_wide]
	wide.push(oc_wide(1, 2, 3, c"pear"))
	wide.push(oc_wide(4, 5, 6, c"apple"))
	wide.push(oc_wide(7, 8, 9, c"fig"))
	list[oc_wide] ordered = wide.sorted()
	assert_strings_equal(c"apple", ordered[0].name)
	assert_equal(5, ordered[0].b)
	assert_strings_equal(c"fig", ordered[1].name)
	assert_strings_equal(c"pear", ordered[2].name)
	assert_equal(3, ordered[2].c)
	assert_strings_equal(c"pear", wide[0].name)
	assert_strings_equal(c"apple", wide[1].name)
	wide.free()
	ordered.free()


# A one-word struct, and enough elements to cross several merge passes.
void test_list_sort_many():
	list[oc_one] ones = new list[oc_one]
	int seed = 12345
	for i in range(2000):
		seed = (seed * 1103515245 + 12345) & 0x7fffffff
		ones.push(oc_one(seed % 1000))
	ones.sort()
	for i in range(1, ones.length): assert1(ones[i - 1] <= ones[i])
	list[oc_one] again = ones.sorted()
	assert_equal(2000, again.length)
	for i in range(ones.length): assert1(again[i] == ones[i])
	ones.free()
	again.free()
