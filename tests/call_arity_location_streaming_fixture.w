# A call with the wrong number of arguments is reported at the ')' that
# closes its argument list (rust_gap_plan W0.4): the --streaming
# twin of call_arity_location_fixture.w. The count is only known
# once that token has been consumed, and the diagnostic used to be
# issued at whatever token came next: for a call that ends its line,
# the first token of the following statement, one line too far down.
# Each needle pins the line and column of the call's own ')', for too
# few arguments, too many (a call spread over several lines), a nested
# call, a variadic callee, a generator call and 'new'.
# wfixture: --streaming
# expect_fail
# expect_stderr: error: function 'arity_add' expects 2 arguments, got 1
# expect_stderr: call_arity_location_streaming_fixture.w:49:23
# expect_stderr: 49 | 	int few = arity_add(1)
# expect_stderr:    | 	                     ^
# expect_stderr: error: function 'arity_add' expects 2 arguments, got 3
# expect_stderr: call_arity_location_streaming_fixture.w:54:2
# expect_stderr: 54 | 	)
# expect_stderr: error: function 'arity_add' expects 2 arguments, got 1
# expect_stderr: call_arity_location_streaming_fixture.w:55:36
# expect_stderr: error: function 'arity_total' expects at least 1 arguments, got 0
# expect_stderr: call_arity_location_streaming_fixture.w:56:25
# expect_stderr: error: new arity_pair expects 2 arguments, got 3
# expect_stderr: call_arity_location_streaming_fixture.w:57:43
# expect_stderr: error: function 'arity_upto' expects 1 arguments, got 0
# expect_stderr: call_arity_location_streaming_fixture.w:58:22
# reject_stderr: call_arity_location_streaming_fixture.w:50:
# reject_stderr: call_arity_location_streaming_fixture.w:59:
import lib.lib
import lib.generator


struct arity_pair:
	int a
	int b


int arity_add(int a, int b): return a + b


int arity_total(int first, int... rest): return first


generator int arity_upto(int n):
	for i in range(n): yield i


int main():
	int few = arity_add(1)
	int many = arity_add(
		1,
		2,
		3
	)
	int nested = arity_add(arity_add(1), 2)
	int none = arity_total()
	arity_pair* made = new arity_pair(1, 2, 3)
	for v in arity_upto(): few = few + v
	int after = 2
	return few + many + nested + none + made.a + after
# wbuild: fixture_group=error_caret_test
