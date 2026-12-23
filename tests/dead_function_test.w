# wbuild: x64
# wbuild: step="bin/wv2 x86 --no-dce tests/dead_function_test.w -o bin/dead_function_kept"
# wbuild: step="bin/dead_function_kept keep-all" expect_stdout="dead_function_test OK (every function kept)"
# wbuild: step="bin/wv2 x64 --no-dce tests/dead_function_test.w -o bin/dead_function_kept_64"
# wbuild: step="bin/dead_function_kept_64 keep-all" expect_stdout="dead_function_test OK (every function kept)"
# wbuild: step="bin/wv2 x64 -O0 tests/dead_function_test.w -o bin/dead_function_o0_64"
# wbuild: step="bin/dead_function_o0_64 keep-all" expect_stdout="dead_function_test OK (every function kept)"
# wbuild: step="bin/wv2 x64 --no-pie --stats tests/dead_function_test.w -o bin/dead_function_nopie" expect_stderr="Functions laid out: kept "
# wbuild: step="bin/dead_function_nopie" expect_stdout="dead_function_test OK (unreached functions dropped)"
# wbuild: step="bin/wv2 x86 --coverage tests/dead_function_test.w -o bin/dead_function_coverage"
# wbuild: step="bin/dead_function_coverage keep-all" expect_stdout="dead_function_test OK (every function kept)"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_function_test.w -o bin/dead_function_report" expect_stderr=" called <- main"
# wbuild: step="bin/wv2 x86 --dce-report tests/dead_function_test.w -o bin/dead_function_report" expect_stderr=" main <- (the entry point)"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_function_test.w -o bin/dead_function_report" expect_stderr=" through_global <- (an address held in data)"
# wbuild: step="bin/wv2 x86 --dce-report tests/dead_function_test.w -o bin/dead_function_report" expect_stderr=" kept_by_used <- (export or @used)"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_function_test.w -o bin/dead_function_report" expect_stderr=" only_called_by_export <- kept_by_export"
# wbuild: step="bin/wv2 x64 --dce-report --reloc-selfcheck tests/dead_function_test.w -o bin/dead_function_report" expect_stderr=" dead_cycle_a"
# wbuild: step="bin/wv2 x64 --no-dce --dce-report tests/dead_function_test.w -o bin/dead_function_report" expect_fail expect_stderr="--dce-report requires a compile that drops unreached functions"
/*
Dead-function elimination (docs/projects/dead_functions.md, unit C3;
compiler/relocate.w): an x86 or x64 Linux executable holds only the
functions something reaches.

The program looks itself up in its own symbol table (lib/stack_trace.w
reads the image's .symtab), so every claim below is checked against the
image that is running:

  dropped  a function nothing calls; one only a dropped function calls;
           a cycle nothing enters; one whose address only a dropped
           function takes; one that owns a string literal (on x64 the
           literal's descriptor in the data segment points into it,
           which must not keep it)
  kept     what main calls; a function reached only through a pointer in
           a local, in a struct field or in a global initialiser; a
           generator's body; '@used' and 'export' functions nothing
           refers to, and the functions only those two call

and the kept functions still run (the '@used' and 'export' ones through
the address the symbol table gives for their name, which is the only way
to reach them), the generator still yields, and the symbol and line of a
live frame still resolve after everything moved.

The steps above build the program again with --no-dce, with -O0 and
with --coverage (which describes every compiled function, so nothing
is dropped) and run it with an argument: then every function must be
present. They also read --dce-report, which says for each kept function
what kept it.
*/
import lib.lib
import lib.assert
import lib.generator
import lib.stack_trace

type unary = fn(int) -> int


struct holder:
	unary* run


int never_called(int x): return x + 1001


int only_called_by_dead(int x): return x + 1002


int dead_caller(int x): return only_called_by_dead(x) + 1


int dead_cycle_b(int n);


int dead_cycle_a(int n):
	if (n <= 0): return 0
	return dead_cycle_b(n - 1)


int dead_cycle_b(int n):
	if (n <= 0): return 1
	return dead_cycle_a(n - 1)


int only_addressed_by_dead(int x): return x + 1003


unary* dead_address_taker(): return only_addressed_by_dead


char* dead_with_c_string(): return c"a literal nothing reads"


int dead_with_string():
	string s = "another literal nothing reads"
	return s.length


generator int dead_generator(int n):
	for i in range(n): yield i


int called(int x): return x + 1


int through_local(int x): return x + 2


int through_field(int x): return x + 3


int through_global(int x): return x + 4


unary* global_op = through_global


generator int live_generator(int n):
	for i in range(n): yield i + 10


int only_called_by_used(int x): return x + 5


int only_called_by_export(int x): return x + 6


@used
int kept_by_used(int x): return only_called_by_used(x)


export int kept_by_export(int x): return only_called_by_export(x)


char* frames


# The line of collect_here's statement below: update it when lines move.
const int collect_here_line = 140


int collect_here(): return stack_trace_collect(frames, 8)


int present(char* name): return st_symbol_address(name) != 0


void check(char* name, int expected):
	if (present(name) != expected):
		print(c"dead_function_test: '")
		print(name)
		if (expected): println(c"' is missing from the image")
		else: println(c"' is still in the image")
		exit(1)


int main(int argc, int argv):
	# stack_trace_collect reads the image's own symbol table
	frames = cast(char*, malloc(8 * __word_size__))
	asserts(c"own frames", collect_here() >= 2)
	int keep_all = argc > 1
	int dropped = keep_all

	check(c"never_called", dropped)
	check(c"only_called_by_dead", dropped)
	check(c"dead_caller", dropped)
	check(c"dead_cycle_a", dropped)
	check(c"dead_cycle_b", dropped)
	check(c"only_addressed_by_dead", dropped)
	check(c"dead_address_taker", dropped)
	check(c"dead_with_c_string", dropped)
	check(c"dead_with_string", dropped)
	check(c"dead_generator", dropped)

	check(c"main", 1)
	check(c"called", 1)
	check(c"through_local", 1)
	check(c"through_field", 1)
	check(c"through_global", 1)
	check(c"live_generator", 1)
	check(c"kept_by_used", 1)
	check(c"kept_by_export", 1)
	check(c"only_called_by_used", 1)
	check(c"only_called_by_export", 1)
	check(c"collect_here", 1)

	asserts(c"direct call", called(1) == 2)
	unary* local = through_local
	asserts(c"pointer in a local", local(1) == 3)
	holder h
	h.run = through_field
	asserts(c"pointer in a field", h.run(1) == 4)
	asserts(c"pointer in a global initialiser", global_op(1) == 5)
	int total = 0
	generator* g = live_generator(3)
	while (gen_next(g)): total = total + gen_value(g)
	gen_free(g)
	asserts(c"generator", total == 33)
	# Nothing in the program refers to these two: the image's symbol table
	# is the way in, and what they call must have stayed with them.
	unary* by_name = cast(unary*, st_symbol_address(c"kept_by_used"))
	asserts(c"@used function, found by name", by_name(1) == 6)
	by_name = cast(unary*, st_symbol_address(c"kept_by_export"))
	asserts(c"export function, found by name", by_name(1) == 7)

	# A live frame still resolves to its function and line after the
	# functions before it were dropped and it moved.
	int pc = cast(int, load_word(frames))
	asserts(c"frame symbol", strcmp(stack_trace_symbol(pc), c"collect_here") == 0)
	asserts(c"frame line", stack_trace_line(pc) == collect_here_line)

	if (keep_all): println(c"dead_function_test OK (every function kept)")
	else: println(c"dead_function_test OK (unreached functions dropped)")
	return 0
