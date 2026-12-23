/*
Static test registry (issue #147). When the compiled program defines
__w_run_tests (lib/testing.w does), the driver synthesizes __w_test_main
at the final top-level boundary: one __w_run_tests(name, fn) call per
defined zero-argument test_* function, in definition order. Test
discovery therefore needs no binary-format introspection at runtime -
it works identically for ELF, Mach-O, and PE output and survives
stripped binaries, replacing the ELF section-header walk that aborted
on arm64_darwin with "No symbol table addr".

Test hygiene gate (Rattle-gap plan unit T4): a registered test whose
source file is neither a '*_test.w' file nor a fixture (a path with
"fixture" in it) gets a warning, because a zero-argument test_* function
in a library module is silently run as a test by every program that
imports the module and lib.testing. The words 'test-gate: allow' in a
comment on the function's definition line accept it where it stands.

Per-file hooks (Rattle-gap plan unit T1): a program's zero-argument
testing_file_setup and testing_file_teardown functions are handed to the
runner's __w_test_file_setup(name, fn) before the first test's call and
to __w_test_file_teardown(name, fn) after the last one's. They are not
tests: the names do not start with test_.

This file is compiled by the committed seed: only seed-understood
syntax here.
*/


# A discovered test: a defined zero-argument function. symbol is the
# table offset of the name's NUL terminator, like every sym_* accessor.
int test_registry_is_test(int symbol):
	if (table[symbol + 1] != 'D'): return 0
	if (load_int(table + symbol + 10) != 2): return 0
	return sym_num_args(symbol) == 0


# Emit runner(name, fn) with both operands materialized inline:
# callee first, then the arguments (the first at the highest stack
# offset), the same layout for_iter_call and the postfix call path use.
void test_registry_emit_runner_call(char* runner, char* name):
	sym_get_value(runner)
	push_eax()
	be_emit_inline_cstr(strlen(name), name)
	push_eax()
	sym_get_value(name)
	push_eax()
	mov_eax_esp_plus(2 << word_size_log2)
	call_eax()
	be_pop(3)


void test_registry_emit_call(char* name):
	test_registry_emit_runner_call(c"__w_run_tests", name)


# Per-file hooks (docs/testing.md, "Setup and teardown for a whole
# file"): when the program defines the zero-argument function hook and
# the runner defines the function that takes it, hand it over. A runner
# without that function (an older lib/testing.w, a program with its own
# __w_run_tests) gets the calls it always got.
void test_registry_emit_hook(char* runner, char* hook):
	int t = sym_lookup(hook)
	if (t < 0): return;
	if (test_registry_is_test(t) == 0): return;
	if (sym_lookup(runner) < 0): return;
	test_registry_emit_runner_call(runner, hook)


int test_registry_contains(char* text, int length, char* word):
	int word_length = strlen(word)
	int i = 0
	while (i + word_length <= length):
		int j = 0
		while ((j < word_length) && (text[i + j] == word[j])): j = j + 1
		if (j == word_length): return 1
		i = i + 1
	return 0


# May a registered test live in this source file?
int test_registry_file_allowed(char* path):
	if (ends_with(path, c"_test.w")): return 1
	return test_registry_contains(path, strlen(path), c"fixture")


# The hygiene gate for one registered test (symbol record t). The
# diagnostic is repositioned at the definition, reopening its file so
# the renderer can quote the line and the 'test-gate: allow' marker can
# be read from it.
void test_registry_check_file(char* name, int t):
	int file_index = sym_decl_file_index(t)
	if ((file_index < 0) || (sym_decl_line(t) < 1)): return;
	char* path = debug_file_name(file_index)
	if (test_registry_file_allowed(path)): return;
	filename = path
	file = open(filename, 0, 511)
	getchar_reset(file)
	line_number = sym_decl_line(t) - 1
	diag_token_line = sym_decl_line(t)
	diag_token_column = sym_decl_column(t)
	token = name
	int allowed = 0
	int length = diag_context_collect()
	if (length >= 0): allowed = test_registry_contains(diag_context_buffer, length, c"test-gate: allow")
	if (allowed == 0):
		diag_set_help(c"move it to a '_test.w' file, rename it, or mark the line '# test-gate: allow'")
		diag_part(c"test function '")
		diag_part(name)
		warning(c"' is defined outside a '_test.w' or fixture file [test-outside-test-file]")
	if (file >= 0): close(file)


# Run the gate over every registered test, then put the tokenizer's
# position back: the driver still reports from it after this.
void w_test_registry_check_files():
	char* saved_filename = filename
	int saved_file = file
	int saved_line_number = line_number
	int saved_token_line = diag_token_line
	int saved_token_column = diag_token_column
	char* saved_token = token
	int t = 0
	while (t <= table_pos - 1):
		char* name = table + t
		t = t + strlen(table + t)
		if (starts_with(name, c"test_")):
			if (test_registry_is_test(t)): test_registry_check_file(name, t)
		t = next_token(t)
	filename = saved_filename
	file = saved_file
	line_number = saved_line_number
	diag_token_line = saved_token_line
	diag_token_column = saved_token_column
	token = saved_token


# Called once per batch compilation, after every user file, runtime
# import, and queued generic instantiation has been compiled (the REPL
# does not run tests and skips this).
void w_test_registry_finish():
	if (sym_lookup(c"__w_run_tests") < 0): return;
	w_test_registry_check_files()
	be_function_define_declare(c"__w_test_main")
	be_function_prologue()
	int frame_words = be_frame_words()
	stack_pos = stack_pos + frame_words
	test_registry_emit_hook(c"__w_test_file_setup", c"testing_file_setup")
	int t = 0
	while (t <= table_pos - 1):
		char* name = table + t
		t = t + strlen(table + t)
		if (starts_with(name, c"test_")):
			if (test_registry_is_test(t)): test_registry_emit_call(name)
		t = next_token(t)
	test_registry_emit_hook(c"__w_test_file_teardown", c"testing_file_teardown")
	be_return_bare()
	be_function_epilogue()
	stack_pos = stack_pos - frame_words
