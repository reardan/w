# Sum types (docs/projects/sum_types.md, grammar/sum_type.w): enums with
# payload variants, their construction, and the 'match' statement, on
# both front ends: the default AST front end, --ast-required (no
# expression may fall back to the streaming grammar) and --streaming.
# The strict steps fail on any warning.
# wbuild: x64
# wbuild: step="bin/wv2 x86 --strict --streaming tests/sum_types_test.w -o bin/sum_types_streaming_test"
# wbuild: step="bin/sum_types_streaming_test"
# wbuild: step="bin/wv2 x86 --strict --ast-required tests/sum_types_test.w -o bin/sum_types_ast_required_test"
# wbuild: step="bin/sum_types_ast_required_test"
# wbuild: step="bin/wv2 x64 --strict --streaming tests/sum_types_test.w -o bin/sum_types_streaming_64_test"
# wbuild: step="bin/sum_types_streaming_64_test"
import lib.testing


enum shape:
	circle(int r)
	rect(int w, int h)
	empty


struct st_point:
	int x
	int y


enum st_value:
	num(float f)
	text(char* s)
	pt(st_point p)
	pair(int, int)
	small(char c, int16 h)
	nothing


enum option[T]:
	some(T value)
	none


enum outcome[T, E]:
	ok(T value)
	err(E error)


# Recursion goes through pointers
enum st_expr:
	lit(int v)
	add(st_expr* l, st_expr* r)
	neg(st_expr* e)


# A plain enum next to the sum types keeps its integer meaning
enum st_color:
	st_red
	st_green = 4


int area(shape s):
	match s:
		case circle(r): return 3 * r * r
		case rect(w, h): return w * h
		case empty: return 0


int eval(st_expr* e):
	match e:
		case lit(v): return v
		case add(l, r): return eval(l) + eval(r)
		case neg(inner): return 0 - eval(inner)


st_value make_value(int k):
	if (k == 0): return st_value.num(2.5)
	if (k == 1): return st_value.text(c"hi")
	if (k == 2): return st_value.pt(st_point(7, 8))
	if (k == 3): return st_value.pair(1, 2)
	if (k == 4): return st_value.small('z', 300)
	return st_value.nothing


int describe(st_value v):
	match v:
		case num(f): return cast(int, f * 2.0)
		case text(s): return strlen(s)
		case pt(p): return p.x * 10 + p.y
		case pair(a, b): return a * 10 + b
		case small(c, h): return c + h
		case nothing: return -1


T unwrap_or[T](option[T] o, T fallback):
	match o:
		case some(v): return v
		case none: return fallback


outcome[int, char*] parse_digit(char c):
	if ((c >= '0') && (c <= '9')): return outcome[int, char*].ok(c - '0')
	return outcome[int, char*].err(c"not a digit")


void test_layout():
	# the tag word, then the payload rounded up to whole words
	assert_equal(__word_size__ + 2 * __word_size__, sizeof(shape))
	shape s = shape.rect(3, 4)
	assert_equal(1, s.tag)
	assert_equal(3, s.payload.rect.w)
	assert_equal(4, s.payload.rect.h)
	int* words = cast(int*, &s)
	assert_equal(1, words[0])
	assert_equal(2, shape.empty.tag)
	assert_equal(2, shape.empty().tag)
	assert_equal(0, shape.circle(9).tag)


void test_construct_and_match():
	assert_equal(12, area(shape.circle(2)))
	assert_equal(12, area(shape.rect(3, 4)))
	assert_equal(0, area(shape.empty))


void test_named_and_bare_constructors():
	assert_equal(30, area(shape.rect(h: 6, w: 5)))
	assert_equal(30, area(rect(5, 6)))
	assert_equal(3, area(circle(1)))
	shape e = empty
	assert_equal(0, area(e))


void test_payload_kinds():
	assert_equal(5, describe(make_value(0)))
	assert_equal(2, describe(make_value(1)))
	assert_equal(78, describe(make_value(2)))
	assert_equal(12, describe(make_value(3)))
	assert_equal(422, describe(make_value(4)))
	assert_equal(-1, describe(make_value(5)))


void test_pointer_scrutinee_and_copies():
	shape s = shape.circle(4)
	shape* p = &s
	match p:
		case circle(r):
			# bindings are copies; the payload is reached in place
			r = 100
			p.payload.circle.r = r + 1
		default: asserts(c"wrong variant", 0)
	assert_equal(101, s.payload.circle.r)


void test_multi_variant_case_and_default():
	int hits = 0
	for i in range(6):
		match make_value(i):
			case num, text: hits = hits + 1
			case nothing: hits = hits + 10
			default: hits = hits + 100
	assert_equal(312, hits)


void test_wildcard_and_shadowing():
	int x = 5
	match st_value.pair(9, 1):
		case pair(x, _): assert_equal(9, x)
		default: asserts(c"wrong variant", 0)
	assert_equal(5, x)


void test_break_and_continue_reach_the_loop():
	int total = 0
	for j in range(10):
		st_value v = make_value(j % 6)
		match v:
			case nothing: continue
			case pair(_, y):
				total = total + y
				if (j > 6): break
			default: total = total + 100
	# j = 0, 1, 2, 4, 6, 7, 8 add 100; j = 5 continues; j = 3 adds 2;
	# j = 9 adds 2 and breaks
	assert_equal(704, total)


void test_match_inside_switch():
	int r = 0
	switch (2):
		case 2:
			match shape.empty:
				case empty: r = 7
				default: r = 1
			r = r + 1
		default: r = 99
	assert_equal(8, r)


void test_nested_match():
	shape a = shape.rect(2, 3)
	option[shape] o = option[shape].some(a)
	int got = 0
	match o:
		case some(inner):
			match inner:
				case rect(w, h): got = w * 10 + h
				default: got = -1
		case none: got = -2
	assert_equal(23, got)


void test_generic_option():
	option[int] o = option[int].some(42)
	option[int] n = option[int].none
	assert_equal(42, unwrap_or(o, 1))
	assert_equal(1, unwrap_or(n, 1))
	option[char*] os = option[char*].some(c"str")
	match os:
		case some(s): assert_equal(3, strlen(s))
		case none: asserts(c"none", 0)
	assert_equal(__word_size__ * 2, sizeof(option[int]))


void test_generic_outcome():
	int sum = 0
	int errors = 0
	char* text = c"4x2"
	for i in range(3):
		match parse_digit(text[i]):
			case ok(d): sum = sum + d
			case err(message):
				if (strlen(message) > 0): errors = errors + 1
	assert_equal(6, sum)
	assert_equal(1, errors)


void test_recursive_through_pointers():
	st_expr a = st_expr.lit(3)
	st_expr b = st_expr.lit(4)
	st_expr c = st_expr.add(&a, &b)
	st_expr d = st_expr.neg(&c)
	assert_equal(-7, eval(&d))


void test_plain_enum_unchanged():
	st_color c = st_green
	assert_equal(4, cast(int, c))
	assert_equal(0, cast(int, st_red))


void test_assignment_and_struct_fields():
	shape s = shape.empty
	s = shape.circle(5)
	assert_equal(75, area(s))
	option[shape] o = option[shape].none
	o = option[shape].some(s)
	match o:
		case some(inner): assert_equal(75, area(inner))
		case none: asserts(c"none", 0)
