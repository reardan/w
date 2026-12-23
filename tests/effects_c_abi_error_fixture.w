# Effect marks in the C ABI object mode (--emit=obj --freestanding
# --c-abi): an extern C function is I/O, called directly, through a
# variadic call or by taking a W function's address
# (code_generator/c_abi.w, compiler/effects.w).
# wfixture: x64 --emit=obj --freestanding --c-abi
# expect_fail
# expect_stderr: function 'takes_address' is marked @no_io but calls 'writer', which performs I/O through 'puts'
# expect_stderr: function 'formats' is marked @no_io but calls 'printf', which performs I/O
# expect_stderr: function 'calls_c' is marked @no_io but calls 'puts', which performs I/O
# reject_stderr: function 'add'
extern int puts(char* text)
extern int printf(char* format, ...)


type effects_c_callback = fn(char*) -> int


int writer(char* text):
	return puts(text)


@no_io
effects_c_callback* takes_address():
	return writer


@no_io
int formats(int value):
	return printf(c"%d\n", value)


@no_io
int calls_c(char* text):
	return puts(text)


@pure
int add(int a, int b):
	return a + b
# wbuild: fixture_group=effects_error_test
