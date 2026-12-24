# What stays legal now that an ordered comparison on a struct value is
# an error (rust_gap_plan W0.5; tests/struct_compare_error_fixture.w
# pins the error): pointers to structs still compare as addresses, a
# struct is ordered by comparing its fields, and a generic body that
# uses '>' still instantiates with scalar types.
# wbuild: x64
import lib.testing


struct sc_point:
	int x
	int y


T sc_largest[T](T a, T b):
	if a > b: return a
	return b


# The explicit ordering a struct needs: by x, then by y.
int sc_less(sc_point* a, sc_point* b):
	if a.x != b.x: return a.x < b.x
	return a.y < b.y


sc_point sc_largest_point(sc_point a, sc_point b):
	if sc_less(&a, &b): return b
	return a


void test_struct_pointers_compare_as_addresses():
	sc_point[4] points
	sc_point* first = &points[0]
	sc_point* third = &points[2]
	assert1(first < third)
	assert1(first <= third)
	assert1(third > first)
	assert1(third >= first)
	assert1(first != third)
	assert1(first == &points[0])
	assert1((third < first) == 0)


void test_fields_order_structs():
	sc_point a = sc_point(1, 9)
	sc_point b = sc_point(2, 0)
	sc_point c = sc_point(2, 5)
	assert1(sc_less(&a, &b))
	assert1(sc_less(&b, &c))
	assert1(sc_less(&c, &b) == 0)
	sc_point top = sc_largest_point(a, c)
	assert_equal(2, top.x)
	assert_equal(5, top.y)
	top = sc_largest_point(c, b)
	assert_equal(5, top.y)


void test_generic_comparison_on_scalars():
	assert_equal(7, sc_largest[int](3, 7))
	assert_equal(7, sc_largest[int](7, 3))
	assert_equal('z', sc_largest[char]('a', 'z'))
	sc_point[2] points
	sc_point* high = sc_largest[sc_point*](&points[0], &points[1])
	assert1(high == &points[1])
