# A call argument whose type does not convert to the parameter's is an
# error (W0004; rust_gap_plan W0.6). Only an integer passed as a pointer
# was one before (#532); a pointer passed as an integer, a pointer to
# one type passed as a pointer to another and a function passed as a
# function pointer of another signature drew a warning and compiled.
# Pinned for every site that reports the code: an ordinary call, an
# element of a variadic call, a concrete parameter of an inferred
# generic call and a limb intrinsic. The casts in arg_explicit are how
# an intended conversion is written; the reject needles are its lines.
# The --streaming twin of call_argument_type_error_fixture.w.
# wfixture: --streaming
# expect_fail
# expect_stderr: error: function 'arg_takes_int' argument 1 type mismatch: expected 'int', got 'char*'
# expect_stderr: call_argument_type_streaming_error_fixture.w:60:
# expect_stderr: error: function 'arg_takes_text' argument 1 type mismatch: expected 'char*', got 'int*'
# expect_stderr:    = note:
# expect_stderr: call_argument_type_streaming_error_fixture.w:36:5: function 'arg_takes_text' is declared here
# expect_stderr: error: function 'arg_takes_text' argument 1 type mismatch: expected 'char*', got 'int'
# expect_stderr: error: function 'arg_apply' argument 1 type mismatch: expected 'arg_unary*', got 'function'
# expect_stderr: error: function 'arg_total' argument 2 type mismatch: expected 'int', got 'char*'
# expect_stderr: error: function 'arg_pick' argument 2 type mismatch: expected 'int', got 'char*'
# expect_stderr: error: function 'mul_hi' argument 2 type mismatch: expected 'int', got 'char*'
# reject_stderr: warning: function
# reject_stderr: call_argument_type_streaming_error_fixture.w:52:
# reject_stderr: call_argument_type_streaming_error_fixture.w:53:
# reject_stderr: call_argument_type_streaming_error_fixture.w:54:
import lib.lib


type arg_unary = fn(int) -> int


int arg_takes_int(int n): return n


int arg_takes_text(char* s): return s[0]


int arg_binary(int a, int b): return a + b


int arg_apply(arg_unary* f, int x): return f(x)


int arg_total(int first, int... rest): return first + rest.length


T arg_pick[T](T value, int count): return value


int arg_explicit(char* text, int* numbers):
	int a = arg_takes_int(cast(int, text))
	int b = arg_takes_text(cast(char*, numbers))
	return a + b + arg_apply(cast(arg_unary*, arg_binary), 1)


int main():
	char* text = c"text"
	int* numbers = cast(int*, malloc(8))
	int r = arg_takes_int(text)
	r = r + arg_takes_text(numbers)
	r = r + arg_takes_text(r)
	r = r + arg_apply(arg_binary, 1)
	r = r + arg_total(1, text)
	r = r + arg_pick(2, text)
	r = r + mul_hi(3, text)
	return r + arg_explicit(text, numbers)
# wbuild: fixture_group=type_system_error_test
