# Namespaces (docs/projects/namespaces.md, compiler/namespace.w):
# 'namespace' blocks, qualified names, nested namespaces, 'using', and
# same-named declarations in different namespaces, on both front ends.
# The strict steps fail on any warning.
# wbuild: x64
# wbuild: step="bin/wv2 x86 --strict --streaming tests/namespaces_test.w -o bin/namespaces_streaming_test"
# wbuild: step="bin/namespaces_streaming_test"
# wbuild: step="bin/wv2 x86 --strict --ast-required tests/namespaces_test.w -o bin/namespaces_ast_required_test"
# wbuild: step="bin/namespaces_ast_required_test"
# wbuild: step="bin/wv2 x64 --strict --streaming tests/namespaces_test.w -o bin/namespaces_streaming_64_test"
# wbuild: step="bin/namespaces_streaming_64_test"
# wbuild: step="bin/wv2 x64 --strict --inline tests/namespaces_test.w -o bin/namespaces_inline_64_test"
# wbuild: step="bin/namespaces_inline_64_test"
import lib.testing
import tests.namespaces_module


struct box:
	int v


int k = 1


int getk():
	return k


int box_size():
	return sizeof(box)


namespace geo:
	struct rect:
		int w
		int h

	int scale = 2

	const int LIMIT = 40

	type meters = int

	union num:
		int i
		char c

	enum color:
		red
		green = 4
		blue

	enum shape:
		circle(int r)
		rect_shape(int w, int h)
		empty

	int area(rect* r):
		return r.w * r.h * scale

	# A struct method: 'r.perimeter()' finds 'geo.rect_perimeter'
	int rect_perimeter(rect* r):
		return 2 * (r.w + r.h)

	rect* new_rect(int w, int h):
		rect* r = new rect
		r.w = w
		r.h = h
		return r

	int shape_area(shape s):
		match s:
			case circle(r):
				return 3 * r * r
			case rect_shape(w, h):
				return w * h
			case empty:
				return 0
		return -1

	shape unit():
		return shape.rect_shape(1, 1)

	meters twice(meters m):
		list[int] xs = new list[int]
		xs.push(m)
		xs.push(m)
		int total = 0
		for x in xs:
			total = total + x
		return total

	# Shadows the global 'k' and 'box' inside the namespace
	int k = 2

	struct box:
		int a
		int b
		int c

	int getk2():
		return k

	int callers():
		return getk() * 10 + getk2()

	int sizes():
		return box_size() * 100 + sizeof(box)

	namespace inner:
		int depth():
			return 3

		# Enclosing namespaces resolve innermost first
		int twice_depth():
			return depth() * scale

	int via_inner():
		return inner.depth()


namespace alt:
	int new_rect(int w, int h):
		return w + h

	int init():
		return 2

	int run():
		return init() * 100


namespace ns_lib:
	# Reopened from tests/namespaces_module.w
	int extra():
		return init() + base


namespace uses:
	using geo.inner

	int deep():
		return depth() + 1


int area(int x):
	return x


void test_qualified_access():
	geo.rect* r = geo.new_rect(3, 4)
	assert_equal(24, geo.area(r))
	assert_equal(14, r.perimeter())
	geo.scale = 3
	assert_equal(36, geo.area(r))
	geo.scale = 2
	assert_equal(40, geo.LIMIT)
	geo.meters m = 21
	assert_equal(42, geo.twice(m))
	geo.num n
	n.i = 65
	assert_equal(65, n.i)


void test_same_names_do_not_collide():
	assert_equal(7, alt.new_rect(3, 4))
	assert_equal(7, area(7))
	assert_equal(200, alt.run())
	assert_equal(7, init())
	assert_equal(101, ns_lib.init())
	assert_equal(201, ns_lib.extra())


void test_enums_and_sum_types():
	assert_equal(5, cast(int, geo.blue))
	geo.color c = geo.green
	assert_equal(4, cast(int, c))
	geo.shape s = geo.shape.circle(2)
	assert_equal(12, geo.shape_area(s))
	assert_equal(1, geo.shape_area(geo.unit()))
	assert_equal(10, geo.shape_area(geo.shape.rect_shape(w: 2, h: 5)))
	assert_equal(0, geo.shape_area(geo.shape.empty))


void test_nested_namespaces():
	assert_equal(3, geo.inner.depth())
	assert_equal(6, geo.inner.twice_depth())
	assert_equal(3, geo.via_inner())
	assert_equal(4, uses.deep())


void test_namespace_shadows_globals():
	assert_equal(12, geo.callers())
	assert_equal(sizeof(box) * 100 + sizeof(geo.box), geo.sizes())
	assert_equal(3 * __word_size__, sizeof(geo.box))
	assert_equal(3, geo.getk2() + getk())


void test_struct_from_other_module():
	ns_lib.counter* c = new ns_lib.counter
	c.n = 0
	c.bump()
	c.bump()
	assert_equal(4, c.n)


void test_locals_and_fields_shadow_namespaces():
	# A local named like a namespace keeps its member meaning
	box* geo = new box
	geo.v = 9
	assert_equal(9, geo.v)


using alt


void test_using():
	# 'using alt' makes alt's names visible unqualified, ahead of the
	# global ones: 'init' is alt.init here, not the module's global
	assert_equal(2, init())
	assert_equal(200, run())
	assert_equal(7, new_rect(3, 4))
