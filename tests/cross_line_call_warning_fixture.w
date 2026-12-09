# A line starting with '(' that is indented DEEPER than the statement
# before it is absorbed as a call tail of that statement's expression
# (grammar/postfix_expr.w; a '(' at the statement's own indentation
# starts the next statement instead, see
# tests/expression_statement_paren_test.w). The absorption still warns;
# calling the resulting integer is a type error (#532), so this fixture
# fails compilation. See docs/projects/ai_tooling_next_steps.md.
# expect_fail
# expect_stderr: error: called object of type 'constant' is not a function
# expect_stderr: warning: call arguments continue from the previous line
import lib.lib


int cross_line_call_is_absorbed():
	int x = 2
		(x)
	return 0


int main():
	return cross_line_call_is_absorbed()
# wbuild: fixture_group=warning_test
