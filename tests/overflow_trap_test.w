# wbuild: x64 arch=arm64 flags=--overflow=trap
# --overflow=trap (K2, docs/projects/overflow_trap.md): every check the
# mode adds, and every exemption that keeps wrapping, on x86, x64 and
# arm64 with the default AST front end and with --streaming. The wasm
# back end and the code shapes are covered by tests/overflow_trap_fixture.w.
# wbuild: step="bin/wv2 x86 --streaming --overflow=trap tests/overflow_trap_test.w -o bin/overflow_trap_test_streaming"
# wbuild: step="bin/overflow_trap_test_streaming" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x86 --ast-required --overflow=trap tests/overflow_trap_test.w -o bin/overflow_trap_test_ast"
# wbuild: step="bin/overflow_trap_test_ast" expect_stdout="All tests passed!"
# wbuild: step="bin/wv2 x86 -O0 --overflow=trap tests/overflow_trap_test.w -o bin/overflow_trap_test_o0"
# wbuild: step="bin/overflow_trap_test_o0" expect_stdout="All tests passed!"
import lib.testing
import lib.expect_trap
import lib.generator


int g_a
int g_b
int g_r
float g_f


struct narrow_fields:
	int8 small
	uint8 octet
	int16 half
	int word


int8[4] g_small_cells


int word_max():
	return ~(1 << (__word_size__ * 8 - 1))


int word_min():
	return 1 << (__word_size__ * 8 - 1)


# ---- item 1: signed + - * and unary minus ----

void t_add():
	g_r = g_a + g_b


void t_sub():
	g_r = g_a - g_b


void t_mul():
	g_r = g_a * g_b


void t_neg():
	g_r = -g_a


void t_add_assign():
	int x = g_a
	x += g_b
	g_r = x


void t_sub_assign():
	int x = g_a
	x -= g_b
	g_r = x


void t_mul_assign():
	int x = g_a
	x *= g_b
	g_r = x


void t_inc():
	int x = g_a
	x++
	g_r = x


void t_dec():
	int x = g_a
	x--
	g_r = x


void t_global_inc():
	g_a++


void t_global_add_assign():
	g_a += g_b


void t_field_add_assign():
	narrow_fields* f = new narrow_fields
	f.word = g_a
	f.word += g_b
	g_r = f.word
	free(f)


void t_loop_add():
	int x = g_a - 5
	int i = 0
	while (i < 10):
		x = x + 1
		i = i + 1
	g_r = x


void t_range_sum():
	int total = g_a - 3
	for i in range(10): total = total + i
	g_r = total


void t_add_constant():
	g_r = g_a + 1


void t_constant_sub():
	g_r = -2 - g_a


void t_mul_constant():
	g_r = g_a * 3


# Operands in locals, a parameter and a constant: the shapes whose
# right operand the back ends load into a scratch register.
void t_mul_locals():
	int a = g_a
	int b = g_b
	int c = a * b
	g_r = c


int mul_parameters(int a, int b, int c):
	int d = a * b
	return d * c


void t_mul_parameters():
	g_r = mul_parameters(g_a, g_b, 1)


void t_mul_wide_constant():
	int a = g_a
	g_r = a * 1000003


void t_add_locals():
	int a = g_a
	int b = g_b
	int c = a + b
	int d = a - b
	g_r = c + d


void t_sub_locals():
	int a = g_a
	int b = g_b
	int c = a - b
	g_r = c


void t_char_add():
	char c = 100
	g_r = g_a + c


# ---- item 2: a computed value stored into a narrower destination ----

void t_narrow_int8():
	int8 c = g_a
	g_r = c


void t_narrow_char():
	char c = g_a
	g_r = c


void t_narrow_byte():
	byte c = g_a
	g_r = c


void t_narrow_uint8():
	uint8 c = g_a
	g_r = c


void t_narrow_int16():
	int16 c = g_a
	g_r = c


void t_narrow_uint16():
	uint16 c = g_a
	g_r = c


void t_narrow_assign():
	int8 c = 0
	c = g_a
	g_r = c


void take_int8(int8 c):
	g_r = c


void t_narrow_argument():
	take_int8(g_a)


int8 return_int8():
	return g_a


void t_narrow_return():
	g_r = return_int8()


void t_narrow_field():
	narrow_fields* f = new narrow_fields
	f.small = g_a
	g_r = f.small
	free(f)


void t_narrow_field_octet():
	narrow_fields* f = new narrow_fields
	f.octet = g_a
	g_r = f.octet
	free(f)


void t_narrow_field_half():
	narrow_fields* f = new narrow_fields
	f.half = g_a
	g_r = f.half
	free(f)


void t_narrow_element():
	g_small_cells[1] = g_a
	g_r = g_small_cells[1]


void t_narrow_compound():
	int8 c = 100
	c += g_a
	g_r = c


void t_narrow_increment():
	int8 c = g_a
	c++
	g_r = c


void t_narrow_from_int16():
	int16 wide = g_a
	int8 c = wide
	g_r = c


void t_narrow_from_float():
	int8 c = g_f
	g_r = c


# The arms of a conditional are converted to a common type, which is not a
# store: only the store of the whole expression is checked.
void t_conditional_arms():
	int8 small = 5
	int wide = g_a
	int r = g_b != 0 ? small : wide
	int s = g_b != 0 ? wide : small
	g_r = r + s


void t_conditional_store():
	int8 small = 5
	int wide = g_a
	int8 c = g_b != 0 ? wide : small
	g_r = c


void t_narrow_int32():
	int32 c = g_a + g_b
	g_r = c


void t_narrow_constants():
	int8 a = 127
	int8 b = -128
	uint8 c = 255
	char d = 200
	int16 e = -32768
	uint16 f = 65535
	g_r = a + b + c + d + e + f


void t_narrow_same_width():
	int8 a = g_a
	int8 b = a
	int16 c = a
	uint8 d = 200
	uint16 e = d
	int16 f = d
	g_r = b + c + e + f


# char and byte are raw bytes: read back into another 1-byte type they
# are the same byte, whatever its sign.
void t_narrow_raw_bytes():
	char c = g_a
	uint8 octet = c
	int8 small = c
	byte b = octet
	char back = small
	g_r = octet + small + b + back


void t_narrow_int8_to_uint8():
	int8 small = g_a
	uint8 octet = small
	g_r = octet


# Container stores coerce to the element type where the store is
# written, so they trap there and not inside the runtime.
void t_narrow_list_push():
	list[int8] cells = new list[int8]
	cells.push(g_a)
	g_r = cells[0]
	cells.free()


void t_narrow_list_element():
	list[int16] cells = new list[int16]
	cells.push(1)
	cells[0] = g_a
	g_r = cells[0]
	cells.free()


void t_narrow_map_value():
	map[int, uint8] cells = new map[int, uint8]
	cells[7] = g_a
	g_r = cells[7]
	cells.free()


void t_float_list():
	list[float32] cells = new list[float32]
	cells.push(-1.0)
	cells.push(3.5)
	g_f = cells[0] + cells[1]
	cells.free()


# ---- item 3: shift counts ----

void t_shl():
	g_r = g_a << g_b


void t_sar():
	g_r = g_a >> g_b


void t_shr_unsigned():
	uint x = g_a
	x = x >> g_b
	g_r = cast(int, x)


void t_shl_assign():
	int x = g_a
	x <<= g_b
	g_r = x


# ---- item 4: the minimum value divided by -1 ----

void t_div():
	g_r = g_a / g_b


void t_mod():
	g_r = g_a % g_b


void t_div_assign():
	int x = g_a
	x /= g_b
	g_r = x


# ---- what keeps wrapping ----

void t_wrap_intrinsics():
	g_r = wrap_add(g_a, g_b)
	g_r = wrap_sub(g_r, g_b)
	g_r = wrap_mul(g_r, g_b)


void t_unsigned_word():
	uint a = g_a
	uint b = g_b
	uint c = a + b
	c = c * b
	c = c - a
	c += b
	c++
	g_r = cast(int, c)


void t_uint32():
	uint32 a = cast(uint32, g_a)
	uint32 b = cast(uint32, g_b)
	uint32 c = a + b
	c = c * b
	c = c * 1000003
	c = c - a
	g_r = cast(int, c & 0xffff)


void t_casts():
	g_r = cast(int8, g_a)
	g_r = cast(uint8, g_a)
	g_r = cast(int16, g_a)
	char c = cast(char, g_a)
	g_r = c


void t_pointer_arithmetic():
	char* p = cast(char*, g_a)
	p = p + g_b
	pointer q = cast(pointer, g_a)
	q = q + g_b
	g_r = cast(int, p) - cast(int, q)


@wrapping
int attribute_add(int a, int b):
	return a + b


@wrapping
int attribute_mix(int h, int c):
	int8 low = h * 31 + c
	h = (h << 5) - h + low
	h = -h
	return h * 16777619


void t_attribute():
	g_r = attribute_add(g_a, g_b)
	g_r = attribute_mix(g_a, g_b)


int comment_add(int a, int b): # overflow: wrap (test of the comment form)
	return a + b


int comment_after_blank(int a, int b):
	# overflow: wrap -- not on the definition line, so this one traps
	return a + b


void t_comment():
	g_r = comment_add(g_a, g_b)


void t_comment_misplaced():
	g_r = comment_after_blank(g_a, g_b)


# The mode belongs to the function whose source the arithmetic is in,
# wherever the inliner puts the code: a @wrapping callee wraps inside a
# trapping caller, a trapping callee traps inside a @wrapping caller.
int checked_add(int a, int b):
	return a + b


@wrapping
int wrapping_caller(int a, int b):
	int own = a + b
	return checked_add(a, b) + own


void t_checked_inside_wrapping():
	g_r = wrapping_caller(g_a, g_b)


void t_after_wrapping_function():
	# the definition above must not leave its mode on
	g_r = g_a + g_b


@wrapping
T generic_add[T](T a, T b):
	return a + b


T generic_checked_add[T](T a, T b):
	return a + b


void t_generic_wrapping():
	g_r = generic_add[int](g_a, g_b)


void t_generic_checked():
	g_r = generic_checked_add[int](g_a, g_b)


@wrapping
generator int attribute_counting(int start):
	int x = start
	for i in range(3):
		x = x + 1
		yield x


generator int comment_counting(int start): # overflow: wrap (the comment form on a generator)
	int x = start
	for i in range(3):
		x = x + 1
		yield x


generator int checked_counting(int start):
	int x = start
	for i in range(3):
		x = x + 1
		yield x


void t_generator_wrapping():
	int last = 0
	for v in attribute_counting(g_a): last = v
	for w in comment_counting(g_a): last = last ^ w
	g_r = last


void t_generator_checked():
	int last = 0
	for v in checked_counting(g_a): last = v
	g_r = last


enum trap_color:
	trap_red
	trap_green


void t_bool_and_enum_operands():
	bool flag = g_b == 1
	trap_color c = trap_green
	g_r = g_a + flag
	g_r = g_a + c


void test_signed_arithmetic_traps():
	g_a = word_max()
	g_b = 1
	expect_trap(t_add, c"integer overflow: add")
	expect_trap(t_add_assign, c"integer overflow: add")
	expect_trap(t_inc, c"integer overflow: add")
	expect_trap(t_field_add_assign, c"integer overflow: add")
	expect_trap(t_loop_add, c"integer overflow: add")
	expect_trap(t_range_sum, c"integer overflow: add")
	expect_trap(t_add_constant, c"integer overflow: add")
	expect_trap(t_char_add, c"integer overflow: add")
	expect_trap(t_global_inc, c"integer overflow: add")
	expect_trap(t_global_add_assign, c"integer overflow: add")
	expect_trap(t_constant_sub, c"integer overflow: subtract")
	g_a = word_min()
	expect_trap(t_sub, c"integer overflow: subtract")
	expect_trap(t_sub_assign, c"integer overflow: subtract")
	expect_trap(t_dec, c"integer overflow: subtract")
	expect_trap(t_neg, c"integer overflow: negate")
	g_b = 2
	expect_trap(t_mul, c"integer overflow: multiply")
	expect_trap(t_mul_assign, c"integer overflow: multiply")
	expect_trap(t_mul_constant, c"integer overflow: multiply")
	g_a = word_max() / 2 + 1
	expect_trap(t_mul, c"integer overflow: multiply")
	expect_trap(t_mul_locals, c"integer overflow: multiply")
	expect_trap(t_mul_parameters, c"integer overflow: multiply")
	expect_trap(t_mul_wide_constant, c"integer overflow: multiply")
	expect_trap(t_add_locals, c"integer overflow: add")
	g_a = word_min() + 1
	expect_trap(t_sub_locals, c"integer overflow: subtract")


void test_signed_arithmetic_in_range():
	g_a = 5
	g_b = 6
	t_add()
	assert_equal(11, g_r)
	t_mul()
	assert_equal(30, g_r)
	t_sub()
	assert_equal(-1, g_r)
	t_neg()
	assert_equal(-5, g_r)
	g_a = word_max() - 1
	g_b = 1
	t_add()
	assert_equal(word_max(), g_r)
	t_inc()
	assert_equal(word_max(), g_r)
	g_a = word_min() + 1
	t_sub()
	assert_equal(word_min(), g_r)
	t_neg()
	assert_equal(word_max(), g_r)
	g_a = word_max() / 2
	g_b = 2
	t_mul()
	assert_equal(word_max() - 1, g_r)
	g_a = word_min() / 2
	t_mul()
	assert_equal(word_min(), g_r)
	g_a = word_min()
	g_b = 1
	t_mul()
	assert_equal(word_min(), g_r)
	g_a = -1
	g_b = -1
	t_mul()
	assert_equal(1, g_r)
	g_a = 600
	g_b = -7
	t_mul_locals()
	assert_equal(-4200, g_r)
	t_mul_parameters()
	assert_equal(-4200, g_r)
	t_mul_wide_constant()
	assert_equal(600001800, g_r)
	t_add_locals()
	assert_equal(1200, g_r)
	t_sub_locals()
	assert_equal(607, g_r)
	g_a = 46341
	g_b = 46340
	t_mul_locals()
	assert_equal(2147441940, g_r)
	g_a = 20
	t_loop_add()
	assert_equal(25, g_r)
	t_range_sum()
	assert_equal(62, g_r)


void test_narrowing_store_traps():
	g_a = 200
	expect_trap(t_narrow_int8, c"integer overflow: value does not fit the destination type")
	expect_trap(t_narrow_assign, c"does not fit")
	expect_trap(t_narrow_argument, c"does not fit")
	expect_trap(t_narrow_return, c"does not fit")
	expect_trap(t_narrow_field, c"does not fit")
	expect_trap(t_narrow_element, c"does not fit")
	expect_trap(t_narrow_from_int16, c"does not fit")
	g_a = 100
	expect_trap(t_narrow_compound, c"does not fit")
	g_a = 127
	expect_trap(t_narrow_increment, c"does not fit")
	g_a = -129
	expect_trap(t_narrow_int8, c"does not fit")
	expect_trap(t_narrow_char, c"does not fit")
	expect_trap(t_narrow_byte, c"does not fit")
	g_a = 256
	expect_trap(t_narrow_char, c"does not fit")
	expect_trap(t_narrow_byte, c"does not fit")
	expect_trap(t_narrow_uint8, c"does not fit")
	expect_trap(t_narrow_field_octet, c"does not fit")
	g_a = -1
	expect_trap(t_narrow_uint8, c"does not fit")
	expect_trap(t_narrow_uint16, c"does not fit")
	g_a = 40000
	expect_trap(t_narrow_int16, c"does not fit")
	expect_trap(t_narrow_field_half, c"does not fit")
	g_a = 65536
	expect_trap(t_narrow_uint16, c"does not fit")
	g_f = 300.0
	expect_trap(t_narrow_from_float, c"does not fit")
	g_a = 300
	g_b = 1
	expect_trap(t_conditional_store, c"does not fit")
	g_a = -1
	expect_trap(t_narrow_int8_to_uint8, c"does not fit")
	g_a = 300
	expect_trap(t_narrow_list_push, c"does not fit")
	expect_trap(t_narrow_map_value, c"does not fit")
	g_a = 40000
	expect_trap(t_narrow_list_element, c"does not fit")
	# int32 arithmetic happens in the word: on a 64-bit word the sum is
	# exact and the store is what does not fit; on a 32-bit word int32 is
	# the word and the add itself overflows.
	g_a = 2147483647
	g_b = 1
	if (__word_size__ == 8): expect_trap(t_narrow_int32, c"does not fit")
	else: expect_trap(t_narrow_int32, c"integer overflow: add")


void test_narrowing_store_in_range():
	g_a = 127
	t_narrow_int8()
	assert_equal(127, g_r)
	t_narrow_argument()
	assert_equal(127, g_r)
	t_narrow_return()
	assert_equal(127, g_r)
	g_a = -128
	t_narrow_int8()
	assert_equal(-128, g_r)
	t_narrow_field()
	assert_equal(-128, g_r)
	t_narrow_element()
	assert_equal(-128, g_r)
	# char and byte are W's raw byte types: like their literals they
	# take -128..255
	g_a = 200
	t_narrow_char()
	assert_equal(-56, g_r)
	t_narrow_byte()
	assert_equal(-56, g_r)
	g_a = -128
	t_narrow_char()
	assert_equal(-128, g_r)
	g_a = 255
	t_narrow_uint8()
	assert_equal(255, g_r)
	t_narrow_field_octet()
	assert_equal(255, g_r)
	g_a = 0
	t_narrow_uint8()
	assert_equal(0, g_r)
	g_a = 32767
	t_narrow_int16()
	assert_equal(32767, g_r)
	g_a = -32768
	t_narrow_field_half()
	assert_equal(-32768, g_r)
	g_a = 65535
	t_narrow_uint16()
	assert_equal(65535, g_r)
	g_a = 27
	t_narrow_compound()
	assert_equal(127, g_r)
	g_a = 126
	t_narrow_increment()
	assert_equal(127, g_r)
	g_f = 100.0
	t_narrow_from_float()
	assert_equal(100, g_r)
	g_a = 300
	g_b = 1
	t_conditional_arms()
	assert_equal(305, g_r)
	g_b = 0
	t_conditional_arms()
	assert_equal(305, g_r)
	t_conditional_store()
	assert_equal(5, g_r)
	g_a = 2147483646
	g_b = 1
	t_narrow_int32()
	assert_equal(2147483647, g_r)
	t_narrow_constants()
	assert_equal(127 - 128 + 255 - 56 - 32768 + 65535, g_r)
	g_a = 200
	t_narrow_raw_bytes()
	assert_equal(200 - 56 - 56 - 56, g_r)
	g_a = 100
	t_narrow_int8_to_uint8()
	assert_equal(100, g_r)
	t_narrow_list_push()
	assert_equal(100, g_r)
	t_narrow_list_element()
	assert_equal(100, g_r)
	t_narrow_map_value()
	assert_equal(100, g_r)
	t_float_list()
	assert1(g_f == 2.5)
	g_a = -7
	t_narrow_same_width()
	assert_equal(-7 - 7 + 200 + 200, g_r)


void test_shift_count_traps():
	g_a = 1
	g_b = __word_size__ * 8
	expect_trap(t_shl, c"integer overflow: shift count out of range")
	expect_trap(t_sar, c"shift count out of range")
	expect_trap(t_shr_unsigned, c"shift count out of range")
	expect_trap(t_shl_assign, c"shift count out of range")
	g_b = -1
	expect_trap(t_shl, c"shift count out of range")
	expect_trap(t_sar, c"shift count out of range")
	g_b = __word_size__ * 8 - 1
	t_shl()
	assert_equal(word_min(), g_r)
	t_shl_assign()
	assert_equal(word_min(), g_r)
	g_a = word_min()
	t_sar()
	assert_equal(-1, g_r)
	t_shr_unsigned()
	assert_equal(1, g_r)
	g_b = 0
	g_a = 77
	t_shl()
	assert_equal(77, g_r)


void test_minimum_division_traps():
	g_a = word_min()
	g_b = -1
	expect_trap(t_div, c"integer overflow: division of the minimum value by -1")
	expect_trap(t_mod, c"integer overflow: division of the minimum value by -1")
	expect_trap(t_div_assign, c"division of the minimum value by -1")
	g_b = 0
	expect_trap(t_div, c"division by zero")
	g_a = word_min() + 1
	g_b = -1
	t_div()
	assert_equal(word_max(), g_r)
	t_mod()
	assert_equal(0, g_r)
	g_a = word_min()
	g_b = 1
	t_div()
	assert_equal(word_min(), g_r)


void test_exemptions_wrap():
	g_a = word_max()
	g_b = 3
	t_wrap_intrinsics()
	assert_equal(wrap_mul(word_max(), 3), g_r)
	assert_equal(word_min(), wrap_add(word_max(), 1))
	assert_equal(word_max(), wrap_sub(word_min(), 1))
	assert_equal(word_min(), wrap_mul(word_min(), -1))
	assert_equal(-2, wrap_mul(word_max(), 2))
	t_unsigned_word()
	t_uint32()
	g_a = 1000
	t_casts()
	assert_equal(-24, g_r)
	g_a = word_max()
	g_b = 100
	t_pointer_arithmetic()
	assert_equal(0, g_r)


void test_wrapping_functions():
	g_a = word_max()
	g_b = 1
	t_attribute()
	assert_equal(word_min(), attribute_add(g_a, g_b))
	t_comment()
	assert_equal(word_min(), g_r)
	expect_trap(t_comment_misplaced, c"integer overflow: add")
	expect_trap(t_after_wrapping_function, c"integer overflow: add")
	# both directions of the inliner rule
	expect_trap(t_checked_inside_wrapping, c"integer overflow: add")
	g_r = checked_add(1, 2) + attribute_add(g_a, g_b)
	assert_equal(word_min() + 3, g_r)
	t_generic_wrapping()
	assert_equal(word_min(), g_r)
	expect_trap(t_generic_checked, c"integer overflow: add")
	g_a = word_max() - 1
	# the last value is word_min() + 1; xor with the three values of the
	# second run leaves word_max() ^ word_min()
	t_generator_wrapping()
	assert_equal(-1, g_r)
	expect_trap(t_generator_checked, c"integer overflow: add")
	g_a = word_max()
	expect_trap(t_bool_and_enum_operands, c"integer overflow: add")
	g_a = 5
	t_bool_and_enum_operands()
	assert_equal(6, g_r)
	t_generator_checked()
	assert_equal(8, g_r)
