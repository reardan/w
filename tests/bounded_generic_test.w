# Bounds in generic headers (docs/projects/bounded_generics.md, rust_gap_plan
# B3): '[T: ordered]' names an interface a type parameter must satisfy,
# '+' combines several, and function, struct and sum type headers take
# the same form. A bound names its interface as any declaration would
# (qualified, through 'using', declared later in the file, exported by a
# 'module private' file), and a bounded generic instantiates, infers and
# runs exactly like an unbounded one. The rejections are the
# bounded_generic_*_error_fixture.w files. Both front ends, both word
# sizes.
#
# A type argument satisfies a bound by providing each requirement the
# way the generic's body will resolve it: a user operator for a struct,
# union or sum type value, the built-in operator table for everything
# else, and for a method the function the method sugar calls. The check
# runs once the program has been read, so the satisfying function may
# come after the use. 'w check' does not probe a bounded generic with
# 'int' unless 'int' satisfies its bounds (bg_unused_span below).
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
import tests.bounded_generic_methods_module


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


############################ satisfying a bound ############################

interface bg_numeric[T]:
	T operator+(T a, T b)
	T operator-(T a, T b)
	T operator*(T a, T b)
	T operator/(T a, T b)


interface bg_modular[T]:
	T operator%(T a, T b)


interface bg_shape[T]:
	int area(T* self)


interface bg_scalable[T]:
	int scaled(T* self, int by)
	T* bigger(T* self, T* other)


# Satisfied by every type; the bound still names what the generic means.
interface bg_anything[T]:
	pass


bool bg_before[T: bg_ordered](T a, T b):
	return a < b


bool bg_same[T: bg_equatable](T a, T b):
	return a == b


T bg_mix[T: bg_numeric](T a, T b):
	return (a + b) * (a - b) / b


T bg_rest[T: bg_modular](T a, T b):
	return a % b


int bg_area_of[T: bg_shape](T* value):
	return value.area()


int bg_scaled_twice[T: bg_scalable](T* value, T* other):
	T* chosen = value.bigger(other)
	return chosen.scaled(2)


int bg_size_in_bytes[T: bg_anything](T* value):
	return sizeof(T)


# An unbounded generic may pass its parameter on to a bounded one; the
# bound is checked for each type that reaches it.
int bg_through[T](T* value):
	return bg_area_of[T](value)


# Nothing instantiates this one, and 'int' has no methods: 'w check'
# must not report 'int' for it.
int bg_unused_span[T: bg_shape](T* value):
	return value.area() + 1


struct bg_heap[T: bg_ordered]:
	T* items
	int length


enum bg_color:
	bg_red
	bg_green
	bg_blue


enum bg_figure:
	bg_dot
	bg_square(int side)


# A sum type satisfies a method requirement like a struct.
int bg_figure_area(bg_figure* self):
	match *self:
		case bg_dot: return 1
		case bg_square(side): return side * side
	return 0


bool operator==(bg_figure a, bg_figure b):
	return bg_figure_area(&a) == bg_figure_area(&b)


union bg_cell:
	int whole
	char* text


# The unprefixed form: a function 'area' whose first parameter is a
# pointer to the type.
int area(bg_cell* self):
	return self.whole


namespace bg_plane:
	struct rect:
		int w
		int h

	int rect_area(rect* self):
		return self.w * self.h

	int rect_scaled(rect* self, int by):
		return self.w * self.h * by

	rect* rect_bigger(rect* self, rect* other):
		if (rect_area(self) < rect_area(other)): return other
		return self


# The call comes before the generic it names.
int bg_early_area(bg_crate* crate):
	return bg_late_area_of[bg_crate](crate)


int bg_late_area_of[T: bg_shape](T* value):
	return value.area() * 10


void test_struct_operators_satisfy():
	bg_money small
	small.cents = 5
	bg_money large
	large.cents = 70
	assert1(bg_before[bg_money](small, large))
	assert1(bg_before[bg_money](large, small) == 0)
	assert1(bg_same[bg_money](small, small))
	bg_heap[bg_money] heap
	heap.length = 0
	assert_equal(0, heap.length)


void test_builtin_operators_satisfy():
	assert1(bg_before[int](1, 2))
	assert1(bg_before[char]('a', 'b'))
	assert1(bg_before[bool](false, true))
	assert1(bg_before[bg_color](bg_red, bg_blue))
	assert1(bg_before[float](1.5, 2.5))
	assert1(bg_same[int](4, 4))
	assert_equal(2, bg_mix[int](3, 2))
	assert_equal(1, bg_rest[int](7, 3))
	assert_equal(2, bg_rest[char](8, 3))
	assert1(bg_mix[float](3.0, 2.0) == 2.5)
	int[2] cells
	# pointers other than char* order and compare by address
	assert1(bg_before[int*](&cells[0], &cells[1]))
	assert1(bg_same[int*](&cells[1], &cells[1]))
	# text and containers have '==' only
	char* text = c"same"
	assert1(bg_same[char*](text, text))
	string words = "same"
	assert1(bg_same[string](words, words))
	list[int] numbers = new list[int]
	assert1(bg_same[list[int]](numbers, numbers))
	bg_heap[int*] addresses
	addresses.length = 3
	assert_equal(3, addresses.length)


void test_methods_satisfy():
	bg_crate crate
	crate.items = 4
	assert_equal(40, bg_early_area(&crate))
	bg_figure square = bg_figure.bg_square(3)
	assert_equal(9, bg_area_of[bg_figure](&square))
	assert1(bg_same[bg_figure](square, square))
	bg_cell cell
	cell.whole = 12
	assert_equal(12, bg_area_of[bg_cell](&cell))
	bg_plane.rect small
	small.w = 2
	small.h = 3
	bg_plane.rect large
	large.w = 4
	large.h = 5
	assert_equal(6, bg_area_of[bg_plane.rect](&small))
	assert_equal(40, bg_scaled_twice[bg_plane.rect](&small, &large))
	assert_equal(6, bg_through[bg_plane.rect](&small))
	bx_box box
	box.side = 3
	assert_equal(9, bg_area_of[bx_box](&box))


# Defined after every use above: the check waits for the whole program.
int bg_crate_area(bg_crate* self):
	return self.items


void test_an_interface_without_requirements_takes_any_type():
	int number = 0
	assert_equal(sizeof(int), bg_size_in_bytes[int](&number))
	bg_money money
	assert_equal(sizeof(bg_money), bg_size_in_bytes[bg_money](&money))
	char* text = c"x"
	assert_equal(sizeof(char*), bg_size_in_bytes[char*](&text))
