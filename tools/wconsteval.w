# wbuild: target=const_eval_test tag=tests dep=wv2 dep=build input=tools/wconsteval.w input=tools/const_eval_core.w input=tests/const_eval/tables.w input=tests/const_eval/table_dump.w input=tests/const_eval/errors.w
# wbuild: step="bin/wv2 x64 tests/const_eval/table_dump.w -o bin/const_eval_dump_x64_wv2"
# wbuild: step="bin/wv2 x86 tests/const_eval/table_dump.w -o bin/const_eval_dump_x86_wv2"
# wbuild: step="bin/wv3 x64 tests/const_eval/table_dump.w -o bin/const_eval_dump_x64_wv3"
# wbuild: step="bin/wv3 x86 tests/const_eval/table_dump.w -o bin/const_eval_dump_x86_wv3"
# wbuild: step="bin/const_eval_dump_x64_wv2" stdout_file="bin/const_eval_run_x64_wv2.txt"
# wbuild: step="bin/const_eval_dump_x86_wv2" stdout_file="bin/const_eval_run_x86_wv2.txt"
# wbuild: step="bin/const_eval_dump_x64_wv3" stdout_file="bin/const_eval_run_x64_wv3.txt"
# wbuild: step="bin/const_eval_dump_x86_wv3" stdout_file="bin/const_eval_run_x86_wv3.txt"
# wbuild: step="cmp bin/const_eval_run_x64_wv2.txt bin/const_eval_run_x64_wv3.txt"
# wbuild: step="cmp bin/const_eval_run_x86_wv2.txt bin/const_eval_run_x86_wv3.txt"
# wbuild: step="cmp -s bin/const_eval_run_x86_wv2.txt bin/const_eval_run_x64_wv2.txt" expect_fail
# wbuild: step="bin/wv2 x64 tools/wconsteval.w -o bin/wconsteval_64"
# wbuild: step="bin/wv3 x86 tools/wconsteval.w -o bin/wconsteval_32"
# wbuild: step="bin/wconsteval_64 --word=8 tests/const_eval/tables.w" stdout_file="bin/const_eval_host64_x64.txt"
# wbuild: step="bin/wconsteval_64 --word=4 tests/const_eval/tables.w" stdout_file="bin/const_eval_host64_x86.txt"
# wbuild: step="bin/wconsteval_32 --word=8 tests/const_eval/tables.w" stdout_file="bin/const_eval_host32_x64.txt"
# wbuild: step="bin/wconsteval_32 --word=4 tests/const_eval/tables.w" stdout_file="bin/const_eval_host32_x86.txt"
# wbuild: step="cmp bin/const_eval_host64_x64.txt bin/const_eval_run_x64_wv2.txt"
# wbuild: step="cmp bin/const_eval_host64_x86.txt bin/const_eval_run_x86_wv2.txt"
# wbuild: step="cmp bin/const_eval_host32_x64.txt bin/const_eval_run_x64_wv2.txt"
# wbuild: step="cmp bin/const_eval_host32_x86.txt bin/const_eval_run_x86_wv2.txt"
# wbuild: step="bin/wconsteval_64 --word=4 --overflow=trap tests/const_eval/tables.w" expect_fail expect_stderr="tests/const_eval/tables.w:60: error: integer overflow in '*' while evaluating lcg_entry(0) for a 4-byte word"
# wbuild: step="bin/wconsteval_32 --word=8 --overflow=trap tests/const_eval/tables.w" expect_fail expect_stderr="tests/const_eval/tables.w:60: error: integer overflow in '*' while evaluating lcg_entry(0) for a 8-byte word"
# wbuild: step="bin/wconsteval_64 --word=8 --call=divide_by:3 tests/const_eval/errors.w" expect_fail expect_stderr="tests/const_eval/errors.w:11: error: division by zero while evaluating divide_by(3)"
# wbuild: step="bin/wconsteval_32 --word=4 --call=divide_by:5 tests/const_eval/errors.w" expect_stdout="divide_by 5 00000032"
# wbuild: step="bin/wconsteval_32 --word=4 --steps=100000 --call=spin:1 tests/const_eval/errors.w" expect_fail expect_stderr="tests/const_eval/errors.w:16: error: step limit exceeded while evaluating spin(1) for a 4-byte word (100000 steps)"
# wbuild: step="bin/wconsteval_64 --word=4 --call=most_negative_over:1 tests/const_eval/errors.w" expect_stdout="most_negative_over 1 80000000"
# wbuild: step="bin/wconsteval_64 --word=8 --call=most_negative_over:1 tests/const_eval/errors.w" expect_stdout="most_negative_over 1 0000000080000000"
# wbuild: step="bin/wconsteval_32 --word=4 --overflow=trap --call=most_negative_over:1 tests/const_eval/errors.w" expect_fail expect_stderr="tests/const_eval/errors.w:26: error: integer overflow in '/' while evaluating most_negative_over(1) for a 4-byte word"
/*
wconsteval: the driver of the compile-time evaluation prototype
(docs/projects/compile_time_evaluation.md, unit S1 of
docs/projects/rattle_gap_plan.md).

	bin/wconsteval --word=4|8 [--overflow=trap] [--steps=N] file.w
	bin/wconsteval --word=4|8 ... --call=name:argument file.w

It is not part of the compiler and no compile reaches it. It parses
functions of file.w with the compiler's own front end, into the
whole-function tree of grammar/ast_function_record.w (the start of
checkpoint B of docs/projects/ast_completion_plan.md), and interprets
that tree with tools/const_eval_core.w for the target word size named by
--word, whatever the word size of this program is.

Without --call it prints the three tables of tests/const_eval/tables.w in
the format of tests/const_eval/table_dump.w, which prints the same tables
by running the functions. The const_eval_test target above builds that
program for x86 and x64 with both the 64-bit hosted compiler (bin/wv2)
and the 32-bit hosted one (bin/wv3), builds this program as a 64-bit and
as a 32-bit binary, and requires every (host, target) evaluation to equal
the run-time table of that target byte for byte. The lcg and mix tables
differ between the two targets (the cmp with expect_fail), so an
evaluator that followed its host's word would fail one of the
comparisons.

A failed evaluation is reported as file:line: error: ... on stderr with
exit status 1, the way a compile error would be.
*/
import lib.lib
import lib.file
import lib.process
import structures.string
import repl.core
import tools.const_eval_core


char* wce_path
char* wce_text
int wce_word
int wce_trap
int wce_steps
int wce_steps_used


void wce_die(char* message, char* detail):
	string_builder* text = string_new()
	string_append(text, c"wconsteval: ")
	string_append(text, message)
	string_append(text, detail)
	string_append(text, c"\n")
	_ := write(2, text.data, text.length)
	exit(2)


# The byte offset of the top-level definition 'int name(' in the file's
# text, or -1; *line receives its 0-based line.
int wce_find(char* name, int* line):
	string_builder* header = string_new()
	string_append(header, c"int ")
	string_append(header, name)
	string_append(header, c"(")
	int at = 0
	int row = 0
	while (wce_text[at] != 0):
		if (starts_with(wce_text + at, header.data)):
			*line = row
			return at
		while ((wce_text[at] != 0) && (wce_text[at] != '\n')): at = at + 1
		if (wce_text[at] == '\n'): at = at + 1
		row = row + 1
	return -1


# The end of the definition that starts at start: the next line that is
# neither indented nor blank.
int wce_end(int start):
	int at = start
	while (wce_text[at] != 0):
		while ((wce_text[at] != 0) && (wce_text[at] != '\n')): at = at + 1
		if (wce_text[at] == 0): break
		at = at + 1
		int c = wce_text[at]
		if ((c != '\t') && (c != '\n') && (c != 0)): break
	return at


# Record one function as a tree with the compiler's front end. Nothing is
# lowered: the parse declares no symbol and emits no byte
# (tests/ast_function_record_test.w asserts that of this entry point).
function_ast* wce_record(char* name, int* first_line):
	int start = wce_find(name, first_line)
	if (start < 0): wce_die(c"no function named ", name)
	int end = wce_end(start)
	char* saved = generic_reparse_save()
	int serial = token_serial
	int reader
	int writer
	if (process_make_pipe(&reader, &writer) != 0): wce_die(c"pipe failed", c"")
	getchar_reset(reader)
	if (write(writer, wce_text + start, end - start) != end - start): wce_die(c"function too long for a pipe: ", name)
	close(writer)
	file = reader
	filename = wce_path
	retained_source_begin(filename)
	byte_offset = 0
	line_number = 0
	column_number = 0
	tab_level = 0
	token_newline = 0
	nextc = 0
	nextc = get_character()
	get_token()
	function_ast* function = ast_record_scalar_function()
	close(reader)
	generic_reparse_restore(saved)
	token_serial = serial
	return function


void wce_hex_byte(string_builder* out, int b):
	char* digits = c"0123456789abcdef"
	string_append_char(out, digits[(b >> 4) & 15])
	string_append_char(out, digits[b & 15])


# The low `bytes` bytes of a value, most significant first
void wce_hex(string_builder* out, int* value, int bytes):
	int i = bytes - 1
	while (i >= 0):
		wce_hex_byte(out, value[i])
		i = i - 1


# Evaluate function(first, second) into result; a failure is reported and
# ends the program.
void wce_evaluate(function_ast* function, int first_line, int first, int second, int* result):
	ce_state* state = new ce_state()
	state.word = wce_word
	state.trap = wce_trap
	state.steps = wce_steps
	int[16] arguments
	ce_set_int(&arguments[0], first)
	ce_set_int(&arguments[8], second)
	int failure = ce_call(state, function.owned_body, &arguments[0], 2, result)
	wce_steps_used = wce_steps_used + state.steps_used
	if (failure == ce_ok): return
	string_builder* text = string_new()
	string_append(text, wce_path)
	string_append(text, c":")
	string_append_int(text, first_line + state.fail_line)
	string_append(text, c": error: ")
	string_append(text, ce_failure_text(failure))
	if ((failure == ce_fail_overflow) && (state.fail_op > 0) && (state.fail_op < 128)):
		string_append(text, c" in '")
		string_append_char(text, state.fail_op)
		string_append(text, c"'")
	string_append(text, c" while evaluating ")
	string_append(text, function.name)
	string_append(text, c"(")
	string_append_int(text, first)
	string_append(text, c")")
	if (failure != ce_fail_divide):
		string_append(text, c" for a ")
		string_append_int(text, wce_word)
		string_append(text, c"-byte word")
	if (failure == ce_fail_steps):
		string_append(text, c" (")
		string_append_int(text, wce_steps)
		string_append(text, c" steps)")
	string_append(text, c"\n")
	_ := write(2, text.data, text.length)
	exit(1)


void wce_row(string_builder* out, char* name, int index):
	string_append(out, name)
	string_append_char(out, ' ')
	string_append_int(out, index)
	string_append_char(out, ' ')


void wce_table(string_builder* out, char* label, char* name, int count):
	int line = 0
	function_ast* function = wce_record(name, &line)
	int[8] value
	for i in range(count):
		wce_evaluate(function, line, i, 0, &value[0])
		wce_row(out, label, i)
		wce_hex(out, &value[0], wce_word)
		string_append_char(out, '\n')


int main(int argc, int argv):
	char* call = 0
	int report = 0
	wce_word = 0
	wce_steps = 10000000
	for i in range(1, argc):
		char** slot = argv + i * __word_size__
		char* arg = *slot
		if (starts_with(arg, c"--word=")): wce_word = atoi(arg + 7)
		else if (strcmp(arg, c"--overflow=trap") == 0): wce_trap = 1
		else if (starts_with(arg, c"--steps=")): wce_steps = atoi(arg + 8)
		else if (starts_with(arg, c"--call=")): call = arg + 7
		else if (strcmp(arg, c"--report") == 0): report = 1
		else: wce_path = arg
	if (((wce_word != 4) && (wce_word != 8)) || (wce_path == 0)):
		println(c"usage: wconsteval --word=4|8 [--overflow=trap] [--steps=N] [--call=name:argument] [--report] file.w")
		return 2
	wce_text = file_read_text(wce_path)
	if (wce_text == 0): wce_die(c"cannot read ", wce_path)
	repl_init()
	ast_expressions_mode = 2
	ast_retain_mode = 1
	ast_emit_retained_mode = 1

	string_builder* out = string_new()
	int[8] value
	if (call != 0):
		int colon = 0
		while ((call[colon] != 0) && (call[colon] != ':')): colon = colon + 1
		if (call[colon] == 0): wce_die(c"--call needs name:argument, got ", call)
		char* name = strclone(call)
		name[colon] = 0
		int argument = atoi(call + colon + 1)
		int line = 0
		function_ast* function = wce_record(name, &line)
		wce_evaluate(function, line, argument, 0, &value[0])
		wce_row(out, name, argument)
		wce_hex(out, &value[0], wce_word)
		string_append_char(out, '\n')
	else:
		# the CRC table: each entry from its two 16-bit halves
		int line = 0
		function_ast* crc = wce_record(c"crc32_half", &line)
		for i in range(256):
			wce_row(out, c"crc32", i)
			wce_evaluate(crc, line, i, 1, &value[0])
			wce_hex(out, &value[0], 2)
			wce_evaluate(crc, line, i, 0, &value[0])
			wce_hex(out, &value[0], 2)
			string_append_char(out, '\n')
		wce_table(out, c"lcg", c"lcg_entry", 64)
		wce_table(out, c"mix", c"mix_entry", 64)
	_ := write(1, out.data, out.length)
	if (report):
		string_builder* text = string_new()
		string_append(text, c"wconsteval: ")
		string_append_int(text, wce_steps_used)
		string_append(text, c" steps\n")
		_ := write(2, text.data, text.length)
	return 0
