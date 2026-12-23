# Bounds in generic headers (docs/projects/bounded_generics.md, rust_gap_plan
# B3): '[T: ordered]' names an interface a type parameter must satisfy,
# '+' combines several, and function, struct and sum type headers take
# the same form. A bound names its interface as any declaration would
# (qualified, through 'using', declared later in the file, exported by a
# 'module private' file), and a bounded generic instantiates, infers and
# runs exactly like an unbounded one. The rejections are the
# bounded_generic_*_error_fixture.w files. Both front ends, both word
# sizes.
# wbuild: x64
# wbuild: step="bin/wv2 x86 --strict --streaming tests/bounded_generic_test.w -o bin/bounded_generic_streaming_test"
# wbuild: step="bin/bounded_generic_streaming_test"
# wbuild: step="bin/wv2 x64 --strict --streaming tests/bounded_generic_test.w -o bin/bounded_generic_streaming_64_test"
# wbuild: step="bin/bounded_generic_streaming_64_test"
# wbuild: step="bin/wv2 x86 --strict --ast-required tests/bounded_generic_test.w -o bin/bounded_generic_ast_required_test"
# wbuild: step="bin/bounded_generic_ast_required_test"
# wbuild: step="bin/wv2 check --json tests/bounded_generic_test.w" reject_stdout="severity"
import lib.testing
import tests.interface_module


# The interface is declared after the generic that names it: a bound is
# resolved once the whole program has been read.
T bg_largest[T: bg_ordered](T a, T b):
	if (a < b): return b
	return a


interface bg_ordered[T]:
	bool operator<(T a, T b)


interface bg_equatable[T]:
	bool operator==(T a, T b)


interface bg_additive[T]:
	T operator+(T a, T b)


namespace bg_geo:
	interface sized[T]:
		int size(T* self)


namespace bg_late_user:
	int marker


struct bg_money:
	int cents


bool operator<(bg_money a, bg_money b):
	return a.cents < b.cents


bool operator==(bg_money a, bg_money b):
	return a.cents == b.cents


bg_money operator+(bg_money a, bg_money b):
	bg_money sum
	sum.cents = a.cents + b.cents
	return sum


struct bg_crate:
	int items


int bg_crate_size(bg_crate* self):
	return self.items


int bg_crate_weight(bg_crate* self):
	return self.items * 3


# Several bounds on one parameter, and a bound on each of two.
int bg_count_equal[K: bg_equatable + bg_ordered, V: bg_additive](K a, K b, V extra):
	if (a == b): return 1
	if (a < b): return 2
	return 3


# A qualified bound, and one that is a member of a namespace declared
# further down the file.
int bg_size_of[T: bg_geo.sized](T* value):
	return value.size()


int bg_span_of[T: bg_later.spanned](T* value):
	return value.size() + 1


namespace bg_later:
	interface spanned[T]:
		int size(T* self)


# An interface a 'module private' file exports is a global name.
int bg_weight_of[T: im_exported](T* value):
	return value.weight()


struct bg_pair[T: bg_ordered + bg_equatable, U]:
	T first
	U second


enum bg_option[T: bg_equatable]:
	nothing
	just(T value)


using bg_geo


# A bound found through 'using'.
int bg_double_size[T: sized](T* value):
	return value.size() * 2


void test_bounded_function_instantiates_explicitly():
	assert_equal(9, bg_largest[int](3, 9))
	bg_money small
	small.cents = 5
	bg_money large
	large.cents = 70
	assert_equal(70, bg_largest[bg_money](small, large).cents)


void test_bounded_function_infers():
	assert_equal(8, bg_largest(8, 2))
	assert_equal(1, bg_count_equal(4, 4, 1))
	assert_equal(2, bg_count_equal(4, 5, 1))
	assert_equal(3, bg_count_equal(6, 5, 1))


void test_bound_names_resolve_like_declarations():
	bg_crate crate
	crate.items = 4
	assert_equal(4, bg_size_of[bg_crate](&crate))
	assert_equal(5, bg_span_of[bg_crate](&crate))
	assert_equal(8, bg_double_size[bg_crate](&crate))
	assert_equal(12, bg_weight_of[bg_crate](&crate))
	assert_equal(11, im_value())


void test_bounded_struct_and_sum_type():
	bg_pair[int, char*] pair
	pair.first = 6
	pair.second = c"six"
	assert_equal(6, pair.first)
	assert_strings_equal(c"six", pair.second)
	bg_option[int] some = bg_option[int].just(4)
	int seen = 0
	match some:
		case just(v): seen = v
		case nothing: seen = 0 - 1
	assert_equal(4, seen)
