# The absorption documented in ai_tooling_next_steps.md and hit while
# shaping the #103 rejection fixtures (2026-07-16): 'int b = 2' followed
# by a DEEPER-indented line starting with '(' merges into that
# statement's own call tail, so this parses as the call '2(a + b)' with
# a postfix '++' left dangling in expression position. The cross-line
# call warning fires first and names the actual cause; the downstream
# error is the generic '++' expression-position one. (At the statement's
# own indentation the '(' line is a statement of its own instead --
# tests/expression_statement_paren_test.w.)
# expect_fail
# expect_stderr: warning: call arguments continue from the previous line
# expect_stderr: '++' is a statement and cannot be used inside an expression
import lib.lib


int main():
	int a = 1
	int b = 2
		(a + b)++
	return 0
# wbuild: fixture_group=warning_test
