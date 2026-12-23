# wbuild: x64
# wbuild: timeout=600000
/*
--contracts=off emits exactly the bytes of the same source without its
clauses (K1, docs/projects/contracts.md, "Off").

The source is tests/contract_test.w, which has a clause on every shape of
function the feature supports. This test writes two files in turn to one
path -- the source as it is, and the source with every clause line
emptied -- compiles each with --contracts=off and compares the two
executables byte for byte: x86 and x64 under both front ends and with
--inline, and the arm64 and wasm images, which are compiled only.

A clause line is emptied, not removed: the executable records the line
of every statement (the line table a stack trace reads, the line an
assertion reports), so removing a line would move every later one and
change bytes that have nothing to do with contracts. Both files have one
path for the same reason: the path is in the image too.
*/
import lib.testing
import lib.process
import lib.file
import lib.utf8
import structures.string


char* off_work_path(char* suffix):
	return cstr(f"bin/contract_off_{__word_size__}_{getpid()}{suffix}")


int off_line_tabs(char* line):
	int tabs = 0
	while (line[tabs] == 9): tabs = tabs + 1
	return tabs


# 1 when the line's first word starts a clause.
int off_clause_line(char* line):
	char* word = line + off_line_tabs(line)
	return starts_with(word, c"requires ") || starts_with(word, c"ensures ")


# 1 when a clause line also closes a brace body ("requires x > 0 }"):
# the brace is not part of the clause and stays.
int off_closes_body(char* line):
	int end = strlen(line)
	while ((end > 0) && ((line[end - 1] == ' ') || (line[end - 1] == 9))): end = end - 1
	return (end > 0) && (line[end - 1] == '}')


# The source with every clause emptied: the clause's own line and the
# deeper-indented lines that continue it. *clauses counts them.
char* off_without_clauses(char* path, int* clauses):
	list[char*] lines = file_read_lines(path)
	string_builder* out = string_new()
	int continuing = -1
	for char* line in lines:
		int tabs = off_line_tabs(line)
		int drop = 0
		if ((continuing >= 0) && (line[tabs] != 0) && (tabs > continuing)): drop = 1
		else:
			continuing = -1
			if ((tabs > 0) && off_clause_line(line)):
				drop = 1
				continuing = tabs
				*clauses = *clauses + 1
		if (drop == 0): string_append(out, line)
		else if (off_closes_body(line)): string_append_char(out, '}')
		string_append_char(out, 10)
	char* text = out.data
	free(out)
	return text


# Compile source (already at same_path) into output. arch is the target
# word, flag an extra option or 0.
void off_compile(char* arch, char* flag, char* contracts, char* same_path, char* output):
	char** args = strv_new(8)
	int n = 0
	strv_set(args, n, c"bin/wv2")
	n = n + 1
	strv_set(args, n, arch)
	n = n + 1
	if (flag != 0):
		strv_set(args, n, flag)
		n = n + 1
	strv_set(args, n, contracts)
	n = n + 1
	strv_set(args, n, same_path)
	n = n + 1
	strv_set(args, n, c"-o")
	n = n + 1
	strv_set(args, n, output)
	process_result* result = process_run(args[0], args, 0, 0, 120000)
	free(cast(void*, args))
	assert1(result != 0)
	if (result.status != 0): println(result.stderr_text)
	assert_equal(0, result.status)
	process_result_free(result)


int off_same_bytes(char* a, char* b):
	char** args = strv_new(3)
	strv_set(args, 0, c"cmp")
	strv_set(args, 1, a)
	strv_set(args, 2, b)
	process_result* result = process_run(process_which(c"cmp"), args, 0, 0, 30000)
	free(cast(void*, args))
	assert1(result != 0)
	int same = result.status == 0
	process_result_free(result)
	return same


# One target and option set: off(with clauses) == off(without), and the
# default build differs from both, so the comparison is not vacuous.
void off_check(char* arch, char* flag):
	char* source = c"tests/contract_test.w"
	char* same_path = off_work_path(c".w")
	char* with_out = off_work_path(c"_with")
	char* without_out = off_work_path(c"_without")
	char* on_out = off_work_path(c"_on")
	char* original = file_read_text(source)
	assert1(original != 0)
	int clauses = 0
	char* stripped = off_without_clauses(source, &clauses)
	# The file has dozens of clauses
	assert1(clauses > 40)
	assert1(file_write_text(same_path, original))
	off_compile(arch, flag, c"--contracts=off", same_path, with_out)
	off_compile(arch, flag, c"--contracts=on", same_path, on_out)
	assert1(file_write_text(same_path, stripped))
	off_compile(arch, flag, c"--contracts=off", same_path, without_out)
	asserts(arch, off_same_bytes(with_out, without_out))
	asserts(arch, off_same_bytes(with_out, on_out) == 0)
	unlink(same_path)
	unlink(with_out)
	unlink(without_out)
	unlink(on_out)
	free(original)
	free(stripped)


void test_off_is_the_source_without_clauses_x86():
	off_check(c"x86", 0)


void test_off_is_the_source_without_clauses_x64():
	off_check(c"x64", 0)


void test_off_streaming_x86():
	off_check(c"x86", c"--streaming")


void test_off_streaming_x64():
	off_check(c"x64", c"--streaming")


void test_off_inline():
	off_check(c"x86", c"--inline")
	off_check(c"x64", c"--inline")


void test_off_without_register_promotion():
	off_check(c"x86", c"--no-regs")
	off_check(c"x64", c"-O0")


void test_off_other_images():
	off_check(c"arm64", 0)
	off_check(c"wasm", 0)
	off_check(c"arm64_darwin", 0)
	off_check(c"win64", 0)
