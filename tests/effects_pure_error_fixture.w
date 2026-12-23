# @pure: no I/O, no allocation and no assignment whose target begins at a
# global variable (compiler/effects.w).
# expect_fail
# expect_stderr: function 'assigns' is marked @pure but writes global 'effects_counter'
# expect_stderr: function 'compound' is marked @pure but writes global 'effects_counter'
# expect_stderr: function 'increments' is marked @pure but writes global 'effects_counter'
# expect_stderr: function 'prefix_decrements' is marked @pure but writes global 'effects_counter'
# expect_stderr: function 'writes_field' is marked @pure but writes global 'effects_origin'
# expect_stderr: function 'writes_element' is marked @pure but writes global 'effects_table'
# expect_stderr: function 'writes_through' is marked @pure but writes global 'effects_cursor'
# expect_stderr: function 'writes_pointee_field' is marked @pure but writes global 'effects_cursor'
# expect_stderr: function 'parallel' is marked @pure but writes global 'effects_counter'
# expect_stderr: function 'parallel_second' is marked @pure but writes global 'effects_counter'
# expect_stderr: function 'map_store' is marked @pure but writes global 'effects_scores'
# expect_stderr: function 'map_compound' is marked @pure but writes global 'effects_scores'
# expect_stderr: function 'grid_store' is marked @pure but writes global 'effects_grid'
# expect_stderr: function 'through_callee' is marked @pure but calls 'bump', which writes global 'effects_counter'
# expect_stderr: function 'through_chain' is marked @pure but calls 'bump_twice', which writes a global through 'bump' (global 'effects_counter')
# expect_stderr: function 'declared_pure' is marked @pure but writes global 'effects_counter'
# expect_stderr: function 'declared_no_io' is marked @no_io but calls 'syscall', which performs I/O
# reject_stderr: function 'reads_only'
# reject_stderr: function 'writes_local'
# reject_stderr: function 'writes_parameter'
# reject_stderr: function 'uses_declared'
import lib.lib
import lib.ndarray


struct effects_pair:
	int x
	int y


int effects_counter
effects_pair effects_origin
int[4] effects_table
effects_pair* effects_cursor
map[int, int] effects_scores
ndi effects_grid


@pure
void assigns():
	effects_counter = 1


@pure
void compound():
	effects_counter += 2


@pure
void increments():
	effects_counter++


@pure
void prefix_decrements():
	--effects_counter


@pure
void writes_field():
	effects_origin.x = 3


@pure
void writes_element(int i):
	effects_table[i] = 4


@pure
void writes_through():
	*effects_cursor = effects_origin


@pure
void writes_pointee_field():
	effects_cursor.y = 5


@pure
int parallel():
	int a = 0
	effects_counter, a = 1, 2
	return a


@pure
int parallel_second():
	int a = 0
	a, effects_counter = 1, 2
	return a


# Element stores into a global container.
@pure
void map_store(int key):
	effects_scores[key] = 1


@pure
void map_compound(int key):
	effects_scores[key] += 1


@pure
void grid_store(int value):
	effects_grid[0, 1] = value


void bump():
	effects_counter = effects_counter + 1


@pure
void through_callee():
	bump()


void bump_twice():
	bump()
	bump()


@pure
void through_chain():
	bump_twice()


# A prototype's marks bind its definition, and are what callers before
# the definition are charged.
@pure int declared_pure(int x);
@no_io int declared_no_io(char* s);


@pure
int uses_declared(int x):
	return declared_pure(x)


int declared_pure(int x):
	effects_counter = x
	return x


int declared_no_io(char* s):
	return syscall(1, 1, s, 1)


# Reading a global, and writing a local or through a parameter, is not
# a global write.
@pure
int reads_only():
	return effects_counter + effects_origin.x + effects_table[1]


@pure
int writes_local(int n):
	int total = 0
	for i in range(n): total += i
	return total


@pure
void writes_parameter(effects_pair* p, int* out):
	p.x = 1
	out[0] = 2
	*out = 3


int main():
	return 0
# wbuild: fixture_group=effects_error_test
