# @no_io: every way I/O reaches a marked function is an error that names
# the call that brought it in (compiler/effects.w, docs/projects/effect_marks.md).
# expect_fail
# expect_stderr: function 'direct' is marked @no_io but calls 'syscall', which performs I/O
# expect_stderr: function 'one_hop' is marked @no_io but calls 'writer', which performs I/O through 'syscall'
# expect_stderr: function 'two_hops' is marked @no_io but calls 'relay', which performs I/O through 'writer' -> 'syscall'
# expect_stderr: function 'three_hops' is marked @no_io but calls 'relay2', which performs I/O through 'relay' -> 'writer' -> 'syscall'
# expect_stderr: function 'through_pointer' is marked @no_io but calls through a function pointer, which is treated as every effect
# expect_stderr: function 'calls_indirect' is marked @no_io but calls 'apply', which performs I/O (function-pointer call)
# expect_stderr: function 'before_definition' is marked @no_io but calls 'later', which is declared but not yet defined and carries no mark that rules this out
# expect_stderr: function 'through_forward' is marked @no_io but calls 'uses_later', which performs I/O through 'later' (declared, not yet defined)
# expect_stderr: function 'prints' is marked @no_io but calls the runtime helper '__w_print_str', which performs I/O
# expect_stderr: function 'library_print' is marked @no_io but calls 'print2', which performs I/O through 'print_write' -> 'print_write_checked' -> 'print_write_using' (function-pointer call)
# expect_stderr: function 'takes_address' is marked @no_io but calls 'writer', which performs I/O through 'syscall'
# expect_stderr: function 'pure_reaches_io' is marked @pure but calls 'writer', which performs I/O through 'syscall'
# expect_stderr: function 'through_printer' is marked @no_io but calls 'printer', which performs I/O through '__w_print_str'
# expect_stderr: function 'through_reader' is marked @no_io but calls 'reader', which performs I/O through 'input'
import lib.lib


@no_io
int direct(char* s):
	return syscall(1, 1, s, 1)


int writer(char* s):
	return syscall(1, 1, s, 1)


@no_io
int one_hop(char* s):
	return writer(s)


int relay(char* s):
	return writer(s)


@no_io
int two_hops(char* s):
	return relay(s)


int relay2(char* s):
	return relay(s)


@no_io
int three_hops(char* s):
	return relay2(s)


type effects_callback = fn(int) -> int


@no_io
int through_pointer(effects_callback* f):
	return f(1)


int apply(effects_callback* f, int x):
	return f(x)


@no_io
int calls_indirect(effects_callback* f):
	return apply(f, 2)


int later(int x);


@no_io
int before_definition(int x):
	return later(x)


int uses_later(int x):
	return later(x) + 1


@no_io
int through_forward(int x):
	return uses_later(x)


int later(int x):
	return x + 1


@no_io
void prints():
	println("hello")


@no_io
void library_print():
	print2(c"hello")


# Naming a function without calling it adds its set: the address escapes.
type effects_writer = fn(char*) -> int


@no_io
effects_writer* takes_address():
	return writer


@pure
int pure_reaches_io(char* s):
	return writer(s)


# A chain that ends at a runtime helper compiled after its callers.
void printer():
	println("x")


string reader():
	return input()


@no_io
void through_printer():
	printer()


@no_io
int through_reader():
	string line = reader()
	return line.length


int main():
	return 0
# wbuild: fixture_group=effects_error_test
