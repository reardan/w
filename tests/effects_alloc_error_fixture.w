# @no_alloc: 'new', the allocator, growth of a built-in container and
# string building all allocate (compiler/effects.w).
# expect_fail
# expect_stderr: function 'by_new' is marked @no_alloc but calls '__w_new_object', which allocates through '__w_alloc' -> 'malloc'
# expect_stderr: function 'by_malloc' is marked @no_alloc but calls 'malloc', which allocates
# expect_stderr: function 'by_free' is marked @no_alloc but calls 'free', which allocates
# expect_stderr: function 'by_append' is marked @no_alloc but calls '__w_list_push', which allocates through '__w_list_ensure' -> '__w_realloc' -> 'realloc'
# expect_stderr: function 'by_insert' is marked @no_alloc but calls '__w_map_set', which allocates
# expect_stderr: function 'by_set_add' is marked @no_alloc but calls '__w_set_add', which allocates
# expect_stderr: function 'by_list_literal' is marked @no_alloc but calls '__w_list_new', which allocates
# expect_stderr: function 'by_template' is marked @no_alloc but calls the runtime helper '__w_template_new', which allocates
# expect_stderr: function 'by_strjoin' is marked @no_alloc but calls 'strjoin', which allocates through 'malloc'
# expect_stderr: function 'by_callee' is marked @no_alloc but calls 'make_point', which allocates through '__w_new_object' -> '__w_alloc' -> 'malloc'
# expect_stderr: function 'pure_allocates' is marked @pure but calls 'malloc', which allocates
# reject_stderr: function 'allocates_but_no_io'
import lib.lib


struct effects_point:
	int x
	int y


@no_alloc
effects_point* by_new():
	return new effects_point()


@no_alloc
char* by_malloc():
	return cast(char*, malloc(16))


@no_alloc
void by_free(char* p):
	free(p)


@no_alloc
void by_append(list[int] xs):
	xs.push(1)


@no_alloc
void by_insert(map[int, int] m):
	m[1] = 2


@no_alloc
void by_set_add(set[int] s):
	s.add(1)


@no_alloc
int by_list_literal():
	list[int] xs = new list[int]
	return xs.length


@no_alloc
char* by_template(int n):
	return f"n = {n}"


@no_alloc
char* by_strjoin(char* a, char* b):
	return strjoin(a, b)


effects_point* make_point():
	return new effects_point()


@no_alloc
int by_callee():
	effects_point* p = make_point()
	return p.x


@pure
char* pure_allocates():
	return cast(char*, malloc(8))


# @no_io says nothing about allocation.
@no_io
effects_point* allocates_but_no_io():
	return new effects_point()


int main():
	return 0
# wbuild: fixture_group=effects_error_test
