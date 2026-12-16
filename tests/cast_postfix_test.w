# cast(T, x) takes the ordinary postfix suffixes: cast(T*, x)[i],
# cast(T*, x).f and a call through a cast function pointer
# (grammar/unary_expression.w -> postfix_suffixes in
# grammar/postfix_expr.w; ast_expression_postfix_suffixes in
# grammar/ast_expression.w). Before, the parser stopped after the
# closing ')' with "';' expected, found '['".
# wbuild: step="bin/wv2 --strict --streaming tests/cast_postfix_test.w -o bin/cast_postfix_streaming"
# wbuild: step="bin/cast_postfix_streaming"
# wbuild: x64
import lib.assert


struct cp_pair:
	int a
	int b


type cp_fn = fn(int) -> int


int cp_twice(int x):
	return x * 2


int main():
	int32[4] arr
	arr[0] = 0
	arr[1] = 0
	arr[2] = 42
	arr[3] = 0
	int raw = cast(int, &arr[0])
	assert_equal(42, cast(int32*, raw)[2])
	cast(int32*, raw)[1] = 7
	assert_equal(7, arr[1])
	cp_pair q
	q.a = 1
	q.b = 9
	int qa = cast(int, &q)
	assert_equal(9, cast(cp_pair*, qa).b)
	cast(cp_pair*, qa).a = 5
	assert_equal(5, q.a)
	int total = cast(int32*, raw)[2] + cast(cp_pair*, qa).b
	assert_equal(51, total)
	cp_fn* f = cp_twice
	int fa = cast(int, f)
	assert_equal(8, cast(cp_fn*, fa)(4))
	println(c"cast_postfix_test: ok")
	return 0
