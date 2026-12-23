/*
Probe for tests/effects_test.w: one function per rule of the effect
analysis (compiler/effects.w, docs/projects/effect_marks.md). The test runs
'bin/wv2 symbols --json' on this file under each front end and target
and asserts every function's "effects", "marks" and "effects_from".
It is queried, never linked or run (the extern below would need libc).
*/
import lib.lib
import lib.generator
import lib.ndarray


struct probe_point:
	int x
	int y


type probe_callback = fn(int) -> int


int probe_counter
probe_point probe_origin


c_lib "libc.so.6"
extern int abs(int x)
extern int printf(char* format, ...)
c_import "libc.so.6" c"tests/effects_probe.h"


map[int, int] probe_scores
ndi probe_grid


# --- no effect ---------------------------------------------------------------
int probe_add(int a, int b):
	return a + b


# An index or a division may trap; a trap is not an effect.
int probe_index(int* p, int i):
	return p[i] / i


int probe_recursive(int n):
	if (n < 2): return n
	return probe_recursive(n - 1) + probe_recursive(n - 2)


int probe_reads_global():
	return probe_counter + probe_origin.x


void probe_writes_parameter(probe_point* p):
	p.x = 1


# The documented hole: a store through a local pointer is not tracked.
void probe_local_pointer():
	int* p = &probe_counter
	*p = 1


int probe_larger(int a, int b):
	return max(a, b)


# --- io ----------------------------------------------------------------------
int probe_write(char* s):
	return syscall(1, 1, s, 1)


int probe_via(char* s):
	return probe_write(s)


int probe_chain(char* s):
	return probe_via(s)


int probe_calls_extern(int x):
	return abs(x)


int probe_calls_variadic(int x):
	return printf(c"%d", x)


int probe_calls_c_import(int x):
	return effects_probe_c_function(x)


# Naming a function is charged like calling it.
int probe_write_int(int x):
	return syscall(1, 1, &x, 1)


int probe_takes_address():
	probe_callback* f = probe_write_int
	return f != 0


# A prelude helper compiled after its callers: charged from a table.
string probe_input():
	return input()


# --- alloc -------------------------------------------------------------------
int* probe_malloc():
	return cast(int*, malloc(16))


probe_point* probe_new():
	return new probe_point()


int probe_push(list[int] xs):
	xs.push(3)
	return xs.length


void probe_insert(map[int, int] m):
	m[1] = 2


# Building a table draws the hash seed once (getrandom, cached in a
# global); that helper is a trusted root that is alloc and nothing else.
int probe_builds_tables():
	map[int, int] m = new map[int, int]
	set[int] s = new set[int]
	m[1] = 2
	s.add(3)
	return m.length + s.length


string probe_fstring(int n):
	return f"n={n}"


# --- global_write ------------------------------------------------------------
int probe_bump():
	probe_counter = probe_counter + 1
	return probe_counter


void probe_field():
	probe_origin.y = 2


int probe_calls_bump():
	return probe_bump()


# Element stores into a global container write the global too.
void probe_map_store(int key):
	probe_scores[key] = 1


void probe_map_compound(int key):
	probe_scores[key] += 1


void probe_nd_store(int value):
	probe_grid[0, 1] = value


# --- indirect and asm --------------------------------------------------------
int probe_through(probe_callback* f):
	return f(3)


void probe_hello():
	println("hi")


# Every effect where the block matches the target, none elsewhere.
int probe_asm():
	asm x86:
		"mov eax,1; ret"
	asm x64:
		"mov eax,1; ret"
	return 1


int probe_raw_asm(int n):
	raw_asm(c"\x90")
	return n


# --- declarations ------------------------------------------------------------
int probe_forward(int x);
@pure int probe_forward_pure(int x);
@no_io int probe_declared_only(int x);


# An unmarked prototype may do anything the base set names.
int probe_uses_forward(int x):
	return probe_forward(x)


int probe_uses_forward_pure(int x):
	return probe_forward_pure(x)


int probe_forward(int x):
	return x + 1


int probe_forward_pure(int x):
	return x + 2


# Mutual recursion: the prototype's mark is what the first caller sees.
@pure int probe_odd(int n);


@pure
int probe_even(int n):
	if (n == 0): return 1
	return probe_odd(n - 1)


int probe_odd(int n):
	if (n == 0): return 0
	return probe_even(n - 1)


# --- marks -------------------------------------------------------------------
@no_io
int* probe_marked_no_io():
	return cast(int*, malloc(8))


@no_alloc
int probe_marked_no_alloc(char* s):
	probe_counter = 1
	return syscall(1, 1, s, 1)


@pure
int probe_marked_pure(int a):
	return probe_add(a, a)


@no_io
@no_alloc
int probe_two_marks(int a):
	probe_counter = a
	return a


# The trust escape: the body is not looked at.
@assume_pure
int probe_assumed(char* s):
	probe_counter = probe_counter + 1
	return syscall(1, 1, s, 1)


@pure
int probe_uses_assumed(char* s):
	return probe_assumed(s)


# --- noreturn ----------------------------------------------------------------
void probe_die(char* why):
	syscall(1, 2, why, 1)
	exit(1)


# A call that never returns is the failure path, not an effect.
@pure
int probe_checked(int x):
	if (x < 0): probe_die(c"negative")
	return x


# --- generics ----------------------------------------------------------------
T probe_generic[T](T a, T b):
	if (a < b): return a
	return b


@pure
T probe_generic_pure[T](T a, T b):
	if (a < b): return a
	return b


# A call ahead of the generic's definition is charged the base set.
int probe_uses_late_generic():
	return probe_late[int](1, 2)


T probe_late[T](T a, T b):
	return a + b


# --- generators --------------------------------------------------------------
generator int probe_count(int n):
	for i in range(n): yield i


generator int probe_noisy(int n):
	for i in range(n):
		probe_counter = i
		yield i


int probe_uses_generic():
	return probe_generic(1, 2)


int probe_uses_generic_pure():
	return probe_generic_pure(1, 2)


int main():
	return 0
