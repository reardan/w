# '&lvalue' is an untyped word (the constant pseudo-type), so an index on
# it used to stride single bytes: with 'int32[5] arr', (&arr[0])[4] read
# byte 4 (arr[1]'s low byte) instead of arr[4]. The address now keeps
# the lvalue's type for an index, and a conditional of two matching '&'
# arms keeps it too (grammar/type_check.w addr_note, grammar/postfix_expr.w,
# grammar/conditional_expr.w; ast_expression_address_pointee in
# grammar/ast_expression.w). print and f-strings render '&c' of a char
# as the char* it is, not as a decimal address.
# wbuild: step="bin/wv2 --strict --streaming tests/address_of_index_test.w -o bin/address_of_index_streaming"
# wbuild: step="bin/address_of_index_streaming" expect_stdout="llo|ello"
# wbuild: expect_stdout="llo|ello"
# wbuild: x64
import lib.assert


struct aoi_pair:
	int32 a
	int32 b


int aoi_max(int a, int b):
	return ((a > b) ? &a : &b)[0]


int aoi_pick32(int32* p, int32* q, int first):
	int32 x = p[0]
	int32 y = q[0]
	return (first ? &x : &y)[0]


int main():
	int32[5] arr
	for i in range(5): arr[i] = 10 + i
	assert_equal(10, (&arr[0])[0])
	assert_equal(11, (&arr[0])[1])
	assert_equal(14, (&arr[0])[4])
	assert_equal(13, (&arr[2])[1])
	int32* r = &arr[0]
	assert_equal(r[4], (&arr[0])[4])
	(&arr[0])[3] = 99
	assert_equal(99, arr[3])
	aoi_pair[2] pairs
	pairs[1].b = 77
	assert_equal(77, (&pairs[0])[1].b)
	# Word-sized ints whose low byte alone would mislead
	assert_equal(300, aoi_max(300, 2))
	assert_equal(1000, aoi_max(-5, 1000))
	assert_equal(10, aoi_pick32(&arr[0], &arr[1], 1))
	assert_equal(11, aoi_pick32(&arr[0], &arr[1], 0))
	char* e = c"hello"
	println(f"{&e[2]}|{&e[1]}")
	return 0
