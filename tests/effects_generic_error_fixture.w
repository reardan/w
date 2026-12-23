# Generic functions: an instance is compiled after its callers, so a
# caller is charged from the definition's marks, and each instance is
# checked against them when it is compiled (compiler/effects.w).
# expect_fail
# expect_stderr: function 'calls_unmarked' is marked @pure but calls generic function 'effects_larger', whose instances are compiled later and which carries no mark that rules this out
# expect_stderr: function 'calls_no_io_only' is marked @no_alloc but calls generic function 'effects_first', whose instances are compiled later and which carries no mark that rules this out
# expect_stderr: function 'effects_logged$int' is marked @no_io but calls 'syscall', which performs I/O
# expect_stderr: function 'effects_boxed$int' is marked @no_alloc but calls 'malloc', which allocates
# expect_stderr: function 'calls_ahead' is marked @no_io but calls generic function 'effects_late', whose instances are compiled later and which carries no mark that rules this out
# reject_stderr: function 'calls_marked'
# reject_stderr: function 'effects_smaller$
import lib.lib


# A call ahead of the generic's definition cannot see its marks.
@no_io
int calls_ahead():
	return effects_late[int](1, 2)


@pure
T effects_late[T](T a, T b):
	return a + b


T effects_larger[T](T a, T b):
	if (a > b): return a
	return b


@pure
T effects_smaller[T](T a, T b):
	if (a < b): return a
	return b


@no_io
T effects_first[T](T a, T b):
	return a


@no_io
T effects_logged[T](T a):
	syscall(1, 1, c"x", 1)
	return a


@no_alloc
T* effects_boxed[T](T a):
	T* box = malloc(sizeof(T))
	return box


@pure
int calls_unmarked():
	return effects_larger(1, 2)


@pure
int calls_marked():
	return effects_smaller(1, 2) + effects_smaller(3, 4)


@no_alloc
int calls_no_io_only():
	return effects_first(1, 2)


int main():
	int* box = effects_boxed(3)
	return calls_unmarked() + calls_marked() + calls_no_io_only() + effects_logged(1) + box[0]
# wbuild: fixture_group=effects_error_test
