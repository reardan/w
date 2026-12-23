# wbuild: x64
# wbuild: step="bin/wv2 --streaming tests/effects_marks_test.w -o bin/effects_marks_streaming_test"
# wbuild: step="bin/effects_marks_streaming_test"
# wbuild: step="bin/wv2 --ast-required tests/effects_marks_test.w -o bin/effects_marks_required_test"
# wbuild: step="bin/effects_marks_required_test"
# wbuild: step="bin/wv2 arm64 tests/effects_marks_test.w -o bin/effects_marks_arm64_build"
# wbuild: step="bin/wv2 wasm tests/effects_marks_test.w -o bin/effects_marks_build.wasm"
/*
Effect marks that hold (compiler/effects.w, docs/projects/effect_marks.md):
every function here carries '@no_io', '@no_alloc', '@pure' or
'@assume_pure' and compiles, under both front ends and on the other
targets, and the marks change nothing about what the program computes.
The violations live in the tests/effects_*_error_fixture.w group and
the computed sets are asserted by tests/effects_test.w.
*/
import lib.assert


struct marks_point:
	int x
	int y


int marks_calls
int[8] marks_table


# --- @pure -------------------------------------------------------------------
@pure
int marks_add(int a, int b):
	return a + b


# An index and a division may trap; a trap is not an effect.
@pure
int marks_scaled(int* values, int i, int by):
	return values[i] / by


@pure
int marks_fib(int n):
	if (n < 2): return n
	return marks_fib(n - 1) + marks_fib(n - 2)


# A prototype's marks are what callers ahead of the definition see, and
# the definition is checked against them.
@pure int marks_is_odd(int n);


@pure
int marks_is_even(int n):
	if (n == 0): return 1
	return marks_is_odd(n - 1)


int marks_is_odd(int n):
	if (n == 0): return 0
	return marks_is_even(n - 1)


# Reads of globals and writes through parameters are not global writes.
@pure
int marks_sum_table(marks_point* out):
	int total = 0
	for i in range(8): total += marks_table[i]
	out.x = total
	out.y = marks_calls
	return total


# The failure path: a call that never returns is not an effect.
void marks_die(char* why):
	asserts(why, 0)
	exit(1)


@pure
int marks_positive(int x):
	if (x <= 0): marks_die(c"marks_positive: not positive")
	return x


@pure
int marks_min3(int a, int b, int c):
	return min(a, min(b, c))


@pure
T marks_pick[T](T a, T b, int first):
	if (first): return a
	return b


@pure
int marks_uses_generic(int a, int b):
	return marks_pick(a, b, 1) + marks_pick(a, b, 0)


# --- @no_io and @no_alloc ----------------------------------------------------
@no_io
marks_point* marks_make(int x, int y):
	marks_point* p = new marks_point()
	p.x = x
	p.y = y
	return p


@no_io
int marks_fill(list[int] xs, int n):
	for i in range(n): xs.push(i * i)
	return xs.length


# 'seen[key]' as a read may run a default factory, a function-pointer
# call; get() with a default and 'in' do not.
@no_io
int marks_count(map[int, int] seen, int key):
	seen[key] = seen.get(key, 0) + 1
	return seen.get(key, 0)


# Building a map or a set is alloc, not I/O: the one-time draw of the
# hash seed is a trusted root (compiler/effects.w).
@no_io
int marks_distinct(list[int] xs):
	set[int] members = new set[int]
	map[int, int] first = new map[int, int]
	for i in range(xs.length):
		if ((xs[i] in members) == 0): first[xs[i]] = i
		members.add(xs[i])
	return members.length + first.length


@pure
int marks_known(map[int, int] seen, set[int] members, int key):
	return (key in seen) + (key in members) + seen.length


@no_alloc
int marks_tick():
	marks_calls = marks_calls + 1
	return marks_calls


@no_io
@no_alloc
void marks_store(int i, int v):
	marks_table[i] = v


# --- @assume_pure ------------------------------------------------------------
# A memo table: a global write its caller cannot observe. The mark is
# the author's word; the body is not checked.
int[32] marks_memo


@assume_pure
int marks_square(int n):
	if (marks_memo[n] == 0): marks_memo[n] = n * n
	return marks_memo[n]


@pure
int marks_square_sum(int n):
	int total = 0
	for i in range(n): total += marks_square(i)
	return total


int main():
	assert_equal(5, marks_add(2, 3))
	int[4] values
	values[2] = 12
	assert_equal(4, marks_scaled(values, 2, 3))
	assert_equal(55, marks_fib(10))
	assert_equal(1, marks_is_even(10))
	assert_equal(0, marks_is_even(7))
	assert_equal(1, marks_is_odd(7))
	assert_equal(7, marks_positive(7))
	assert_equal(1, marks_min3(3, 1, 2))
	assert_equal(9, marks_uses_generic(4, 5))

	marks_point* p = marks_make(3, 4)
	assert_equal(7, p.x + p.y)
	list[int] xs = new list[int]
	assert_equal(5, marks_fill(xs, 5))
	assert_equal(16, xs[4])
	map[int, int] seen = new map[int, int]
	assert_equal(1, marks_count(seen, 9))
	assert_equal(2, marks_count(seen, 9))
	set[int] members = new set[int]
	members.add(9)
	assert_equal(3, marks_known(seen, members, 9))
	assert_equal(1, marks_known(seen, members, 4))
	assert_equal(10, marks_distinct(xs))

	assert_equal(1, marks_tick())
	assert_equal(2, marks_tick())
	for i in range(8): marks_store(i, i + 1)
	marks_point total
	assert_equal(36, marks_sum_table(&total))
	assert_equal(36, total.x)
	assert_equal(2, total.y)

	assert_equal(30, marks_square_sum(5))
	assert_equal(30, marks_square_sum(5))
	free(p)
	return 0
