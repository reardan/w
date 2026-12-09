# A line that starts with '(' at its statement's own indentation is a
# statement of its own, not a call tail of the previous line's
# expression (grammar/postfix_expr.w, grammar/ast_expression.w;
# compiler/tokenizer.w newline_starts_statement). '(*p).x = 1' after any
# line used to merge into it ('&q(*p).x = 1') and fail with "member 'x'
# on non-struct type 'constant'". A DEEPER-indented '(' line still
# continues the call (tests/cross_line_call_warning_fixture.w).
# wbuild: step="bin/wv2 --strict --streaming tests/expression_statement_paren_test.w -o bin/expression_statement_paren_streaming"
# wbuild: step="bin/expression_statement_paren_streaming"
# wbuild: x64
import lib.assert


struct sps_point:
	int x
	int y


int sps_get(sps_point* p):
	return (*p).x


int sps_add(int a, int b):
	return a + b


int main():
	sps_point q
	q.x = 0
	q.y = 0
	sps_point* p = &q
	(*p).x = 1
	assert_equal(1, q.x)
	assert_equal(1, sps_get(p))
	int n = sps_add(1, 2)
	(*p).y = n
	assert_equal(3, q.y)
	if (q.y == 3):
		(*p).x = 5
	assert_equal(5, (*p).x)
	# A deeper-indented '(' line after an open argument list is unaffected
	int m = sps_add(1,
		(2))
	assert_equal(3, m)
	println(c"expression_statement_paren_test: ok")
	return 0
