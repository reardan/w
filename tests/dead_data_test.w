# wbuild: x64
# wbuild: step="bin/wv2 x86 --no-dce tests/dead_data_test.w -o bin/dead_data_kept"
# wbuild: step="bin/dead_data_kept keep-all" expect_stdout="dead_data_test OK (every global kept)"
# wbuild: step="bin/wv2 x64 -O0 tests/dead_data_test.w -o bin/dead_data_o0_64"
# wbuild: step="bin/dead_data_o0_64 keep-all" expect_stdout="dead_data_test OK (every global kept)"
# wbuild: step="bin/wv2 x64 --no-pie --stats tests/dead_data_test.w -o bin/dead_data_nopie" expect_stderr="Data objects laid out: kept "
# wbuild: step="bin/dead_data_nopie" expect_stdout="dead_data_test OK (unreached globals dropped)"
# wbuild: step="bin/wv2 x86 --coverage tests/dead_data_test.w -o bin/dead_data_coverage"
# wbuild: step="bin/dead_data_coverage keep-all" expect_stdout="dead_data_test OK (every global kept)"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: dropped data 8016 dead_table"
# wbuild: step="bin/wv2 x86 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: dropped data 4008 dead_table"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: kept data 8 live_counter <- main"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: kept data 8 pointed_to <- live_pointer"
# wbuild: step="bin/wv2 x86 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: kept data 4 kept_by_used_global <- (export or @used)"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr=" through_live_global <- (an address held in data)"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: kept data 8 anchor <- before_anchor"
# wbuild: step="bin/wv2 x86 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: kept data 24 quad <- quad_end"
# wbuild: step="bin/wv2 x64 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: dropped data 4 SHADE_DARK"
# wbuild: step="bin/wv2 x86 --dce-report tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: kept data 4 SHADE_MID <- (an address held in data)"
# wbuild: step="bin/wv2 x64 --dce-report --reloc-selfcheck tests/dead_data_test.w -o bin/dead_data_report" expect_stderr="dce: dropped data 8 dead_cycle_a"
# wbuild: step="bin/wv2 x86 tests/dead_data_test.w -o bin/dead_data_plain"
# wbuild: step="bin/wv2 x86 --reloc-selfcheck tests/dead_data_test.w -o bin/dead_data_moved"
# wbuild: step="cmp bin/dead_data_plain bin/dead_data_moved"
# wbuild: step="bin/dead_data_moved" expect_stdout="dead_data_test OK (unreached globals dropped)"
# wbuild: step="bin/wv2 x64 tests/dead_data_test.w -o bin/dead_data_plain_64"
# wbuild: step="bin/wv2 x64 --reloc-selfcheck tests/dead_data_test.w -o bin/dead_data_moved_64"
# wbuild: step="cmp bin/dead_data_plain_64 bin/dead_data_moved_64"
# wbuild: step="bin/dead_data_moved_64" expect_stdout="dead_data_test OK (unreached globals dropped)"
# wbuild: step="bin/wv2 x64 --no-dce tests/dead_data_test.w -o bin/dead_data_plain_kept_64"
# wbuild: step="bin/wv2 x64 --no-dce --reloc-selfcheck tests/dead_data_test.w -o bin/dead_data_moved_kept_64"
# wbuild: step="cmp bin/dead_data_plain_kept_64 bin/dead_data_moved_kept_64"
# wbuild: step="bin/dead_data_moved_kept_64 keep-all" expect_stdout="dead_data_test OK (every global kept)"
/*
Dead-data elimination (docs/projects/dead_functions.md, unit C3b;
compiler/relocate.w): an x86 or x64 Linux executable holds only the
globals something kept refers to, and the data segment is laid out
again without the others.

The program looks its globals up in its own symbol table (lib/stack_trace.w
reads the image's .symtab), so every claim is checked against the image
that is running:

  dropped  an enum value nothing takes the address of (its int32 lives
           in the code); a global nothing reads or writes; one only a dropped function
           uses (a table of 1,000 words among them); a pair that only
           point at each other; a pointer nothing uses and the global it
           points at; a function whose address only a dropped global
           holds
  kept     what main reads or writes; a table a called function fills; a
           global reached only through the pointer another kept global
           holds, and a function reached the same way; a record with an
           array in it; a global named only by a pointer one past its
           end or before its start ('&g + n' in an initialiser); an
           '@used' global nothing refers to

and the kept globals still hold their initial values and sit where the
symbol table says they do, after everything before them moved.

The steps above build the program again with --no-dce, with -O0 and
with --coverage (nothing is dropped then) and run it with an argument:
every global must be present. They read --dce-report, which says for
each kept global what kept it, and compare the image with the one
--reloc-selfcheck lays out from a data segment padded between every two
globals, which must be byte-identical.
*/
import lib.lib
import lib.assert
import lib.stack_trace

type unary = fn(int) -> int


struct record:
	int tag
	int[4] values
	int tail


# An enum value is an int32 in the code, read like a global. A read of
# its value is folded, so only a use of its address keeps the cell.
enum shade:
	SHADE_DARK
	SHADE_MID = 7
	SHADE_LIGHT


int32* shade_cell = &SHADE_MID


int never_used = 11


int[1000] dead_table


int only_in_dead_function = 12


int dead_reader():
	string s = "a literal only a dropped function owns"
	dead_table[3] = only_in_dead_function
	return dead_table[3] + s.length


void* dead_cycle_a = &dead_cycle_b
void* dead_cycle_b = &dead_cycle_a


int dead_target = 13
int* dead_pointer = &dead_target


int only_in_dead_global(int x): return x + 2001


unary* dead_op = only_in_dead_global


int first_kept = 21


int live_counter = 22


int written_only


int[16] live_table


int pointed_to = 23
int* live_pointer = &pointed_to


int through_live_global(int x): return x + 24


unary* live_op = through_live_global
unary** live_op_cell = &live_op


record live_record


# Reached only through a pointer cell that holds its address plus a
# constant: one past its last element, and one word before it. The
# globals around them are dropped.
int dead_before_quad = 14
int32[4] quad = {int32 1, int32 2, int32 3, int32 4}
int32* quad_end = &quad + 16
int dead_before_anchor = 15
int32 anchor = {int32 27}
int32* before_anchor = &anchor - 4
int dead_after_anchor = 16


@used
int kept_by_used_global = 25


int last_kept = 26


void fill_table():
	for i in range(16): live_table[i] = i * 3


int present(char* name): return st_symbol_address(name) != 0


void check(char* name, int expected):
	if (present(name) != expected):
		print(c"dead_data_test: '")
		print(name)
		if (expected): println(c"' is missing from the image")
		else: println(c"' is still in the image")
		exit(1)


void check_at(char* name, int address):
	if (st_symbol_address(name) != address):
		print(c"dead_data_test: the symbol table has '")
		print(name)
		println(c"' somewhere else")
		exit(1)


int main(int argc, int argv):
	# st_symbol_address reads the image's own symbol table
	char* frames = cast(char*, malloc(8 * __word_size__))
	asserts(c"own frames", stack_trace_collect(frames, 8) >= 1)
	int keep_all = argc > 1

	check(c"never_used", keep_all)
	check(c"dead_table", keep_all)
	check(c"only_in_dead_function", keep_all)
	check(c"dead_cycle_a", keep_all)
	check(c"dead_cycle_b", keep_all)
	check(c"dead_target", keep_all)
	check(c"dead_pointer", keep_all)
	check(c"dead_op", keep_all)
	check(c"only_in_dead_global", keep_all)
	check(c"dead_reader", keep_all)
	check(c"SHADE_DARK", keep_all)
	# 'record' names a type, 'shade' an enum: neither has an address
	check(c"shade", keep_all)
	check(c"dead_before_quad", keep_all)
	check(c"dead_before_anchor", keep_all)
	check(c"dead_after_anchor", keep_all)

	check(c"first_kept", 1)
	check(c"live_counter", 1)
	check(c"written_only", 1)
	check(c"live_table", 1)
	check(c"pointed_to", 1)
	check(c"live_pointer", 1)
	check(c"through_live_global", 1)
	check(c"live_op", 1)
	check(c"live_op_cell", 1)
	check(c"live_record", 1)
	check(c"SHADE_MID", 1)
	check(c"quad", 1)
	check(c"anchor", 1)
	check(c"kept_by_used_global", 1)
	check(c"last_kept", 1)

	# Initial values survive the move, and each symbol names the place
	# the code reads.
	asserts(c"first kept global", first_kept == 21)
	asserts(c"read and written", live_counter == 22)
	live_counter = live_counter + 1
	asserts(c"written", live_counter == 23)
	written_only = 5
	fill_table()
	asserts(c"table", live_table[15] == 45)
	asserts(c"table length", live_table.length == 16)
	asserts(c"through a pointer in a global", *live_pointer == 23)
	*live_pointer = 99
	asserts(c"written through the pointer", *live_pointer == 99)
	unary* op = *live_op_cell
	asserts(c"function through two globals", op(1) == 25)
	live_record.tag = 7
	live_record.values[3] = 8
	live_record.tail = 9
	asserts(c"record", live_record.tag + live_record.values[3] + live_record.tail == 24)
	asserts(c"array in a record", live_record.values.length == 4)
	asserts(c"enum value through its address", *shade_cell == 7)
	asserts(c"enum value", SHADE_LIGHT == 8)
	int32* last_of_quad = quad_end - 4
	asserts(c"a pointer one past a global's end", *last_of_quad == 4)
	int32* the_anchor = before_anchor + 4
	asserts(c"a pointer before a global", *the_anchor == 27)
	asserts(c"last kept global", last_kept == 26)
	check_at(c"first_kept", cast(int, &first_kept))
	check_at(c"live_counter", cast(int, &live_counter))
	check_at(c"pointed_to", cast(int, live_pointer))
	check_at(c"last_kept", cast(int, &last_kept))
	# Nothing in the program refers to this one: the symbol table is the
	# way in.
	int* by_name = cast(int*, st_symbol_address(c"kept_by_used_global"))
	asserts(c"@used global, found by name", *by_name == 25)

	if (keep_all): println(c"dead_data_test OK (every global kept)")
	else: println(c"dead_data_test OK (unreached globals dropped)")
	return 0
