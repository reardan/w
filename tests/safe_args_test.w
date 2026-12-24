# wbuild: x64
# wbuild: deps=lib/safe_args.w deps=tests/safe_args_tool.w deps=lib/framing_checked.w deps=lib/framing_scan.w deps=structures/json_checked.w deps=structures/json_scan.w
# Arguments for checked programs (lib/safe_args.w; issue #933, unit A3).
# The checked command-line tool tests/safe_args_tool.w is
# compiled with --safe and run with arguments; the entry contract is then
# checked case by case, with and without --safe: a rejection must prevent
# publication of an executable.
import lib.testing
import lib.process
import lib.file
import lib.env
import lib.str


int args_case_number


char* args_arch():
	if (__word_size__ == 8): return c"x64"
	return c"x86"


char* args_tool_path():
	if (__word_size__ == 8): return c"bin/safe_args_driver_tool64"
	return c"bin/safe_args_driver_tool32"


# Runs the tool under the debug allocator, so a leak or a double release
# of the argument copies fails the run.
process_result* args_tool(char** argv, char* stdin_text):
	char** env = env_copy_with(env_current(), c"W_DEBUG_ALLOC", c"1")
	spawn_options* options = spawn_options_new()
	options.env = env
	strv_set(argv, 0, args_tool_path())
	process_result* result = process_run(argv[0], argv, options, stdin_text, 30000)
	assert1(result != 0)
	free(options)
	return result


void args_expect(char** argv, char* stdin_text, int status, char* output):
	process_result* result = args_tool(argv, stdin_text)
	if ((result.status != status) || (strcmp(result.stdout_text, output) != 0)):
		print(result.stdout_text)
		print(result.stderr_text)
	assert_equal(status, result.status)
	assert_strings_equal(output, result.stdout_text)
	assert_strings_equal(c"", result.stderr_text)
	process_result_free(result)
	free(cast(void*, argv))


char** args_vector(char* a, char* b, char* c, char* d):
	int count = 1
	if (a != 0): count = 2
	if (b != 0): count = 3
	if (c != 0): count = 4
	if (d != 0): count = 5
	char** argv = strv_new(count)
	if (a != 0): strv_set(argv, 1, a)
	if (b != 0): strv_set(argv, 2, b)
	if (c != 0): strv_set(argv, 3, c)
	if (d != 0): strv_set(argv, 4, d)
	return argv


void test_tool_source_has_no_unsafe():
	char* text = file_read_text(c"tests/safe_args_tool.w")
	assert1(text != 0)
	# An unsafe block opens a line; an attested import ends one with
	# `unsafe "<digest>"`. Comments may mention the word.
	int line_start = 1
	int comment = 0
	int i = 0
	while (text[i] != 0):
		if (line_start && ((text[i] == '\t') || (text[i] == ' '))):
			i = i + 1
			continue
		if (line_start): comment = text[i] == '#'
		line_start = text[i] == '\n'
		if ((comment == 0) && starts_with(text + i, c"unsafe")):
			print(c"tests/safe_args_tool.w uses unsafe\n")
			assert1(0)
		i = i + 1
	free(text)


void test_tool_compiles_under_safe_and_reads_arguments():
	unlink(args_tool_path())
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, args_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_args_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, args_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))

	args_expect(args_vector(0, 0, 0, 0), 0, 2, c"")
	args_expect(args_vector(c"nope", 0, 0, 0), 0, 2, c"")
	args_expect(args_vector(c"sum", c"1", c"2", c"39"), 0, 0, c"42\n")
	args_expect(args_vector(c"sum", c"-5", c"2", 0), 0, 0, c"-3\n")
	args_expect(args_vector(c"sum", 0, 0, 0), 0, 0, c"0\n")
	args_expect(args_vector(c"sum", c"1", c"x", 0), 0, 2, c"")
	args_expect(args_vector(c"sum", c"", 0, 0), 0, 2, c"")
	# Arguments arrive byte for byte: spaces, an empty one, bytes above 127.
	args_expect(args_vector(c"echo", c"two words", c"", c"caf\xc3\xa9\ttab"), 0, 0, c"two words  caf\xc3\xa9\ttab\n")
	args_expect(args_vector(c"echo", 0, 0, 0), 0, 0, c"\n")
	args_expect(args_vector(c"json", c"{\"a\":[1,2,{\"b\":null}]}", c"[1,", c"\"x\""), 0, 1, c"1\n0\n1\n")
	args_expect(args_vector(c"json", c"", c"nul", 0), 0, 2, c"0\n0\n")
	args_expect(args_vector(c"frames", 0, 0, 0), c"Content-Length: 2\r\n\r\n{}Content-Length: 5\r\n\r\nhelloContent-Length: 7\r\nX-Other: 1\r\n\r\n[1,2,3]", 0, c"2 1\n5 0\n7 1\n3\n")
	args_expect(args_vector(c"frames", 0, 0, 0), c"", 0, c"0\n")
	args_expect(args_vector(c"frames", 0, 0, 0), c"Content-Length: x\r\n\r\n{}", 3, c"")
	unlink(args_tool_path())


# Compiles `source` with and without --safe. diagnostic == 0: both must
# compile, and the program must exit with `status` when run with three
# extra arguments. Otherwise both modes must fail with `diagnostic`
# (safe_only: only --safe must) and publish no executable.
void args_case(char* source, char* diagnostic, int status, int safe_only):
	args_case_number = args_case_number + 1
	char* number = itoa(args_case_number)
	char* prefix = c"bin/safe_args_case32_"
	if (__word_size__ == 8): prefix = c"bin/safe_args_case64_"
	char* path = strjoin(prefix, number)
	free(number)
	char* full = strjoin(path, c".w")
	char* output = strjoin(path, c".out")
	free(path)
	assert1(file_write_text(full, source))
	for mode in range(2):
		char* expected = diagnostic
		if (safe_only && (mode == 0)): expected = 0
		unlink(output)
		char** compiling = strv_new(6 + mode)
		strv_set(compiling, 0, c"bin/wv2")
		strv_set(compiling, 1, args_arch())
		strv_set(compiling, 2, c"--strict")
		strv_set(compiling, 3, full)
		strv_set(compiling, 4, c"-o")
		strv_set(compiling, 5, output)
		if (mode): strv_set(compiling, 6, c"--safe")
		process_result* compiled = process_run(compiling[0], compiling, 0, 0, 60000)
		assert1(compiled != 0)
		if (expected == 0):
			if (compiled.status):
				print(full)
				print(compiled.stderr_text)
			assert_equal(0, compiled.status)
			char** run = strv_new(4)
			strv_set(run, 0, output)
			strv_set(run, 1, c"one")
			strv_set(run, 2, c"")
			strv_set(run, 3, c"three")
			process_result* executed = process_run(output, run, 0, 0, 30000)
			assert1(executed != 0)
			assert_equal(status, executed.status)
			process_result_free(executed)
			free(cast(void*, run))
		else:
			if ((compiled.status != 1) || (assert_has(compiled.stderr_text, expected) == 0)):
				print(full)
				print(compiled.stderr_text)
			assert_equal(1, compiled.status)
			assert_contains(compiled.stderr_text, expected)
			assert1(open(output, 0, 0) < 0)
		process_result_free(compiled)
		free(cast(void*, compiling))
		unlink(output)
	unlink(full)
	free(output)
	free(full)


char* args_header():
	return c"import lib.safe_args\nimport lib.safe_buffer\nimport lib.safe_owned_vector\n\n\n"


void args_entry_case(char* body, char* diagnostic, int status):
	char* source = strjoin(args_header(), body)
	args_case(source, diagnostic, status, 0)
	free(source)


void test_safe_main_receives_every_argument():
	# Four entries: the program name and the three arguments.
	args_entry_case(c"int safe_main(ref WArgs* args):\n\treturn owned_buffer_length(args)\n", 0, 4)
	# The alias and the type it names are one contract.
	args_entry_case(c"int safe_main(ref WOwnedBuffer[WByteString]* args):\n\treturn owned_buffer_length(args)\n", 0, 4)
	# "one" + "" + "three": eight bytes after the program name.
	args_entry_case(c"int safe_main(ref WArgs* args):\n\tint total = 0\n\tfor i in range(1, owned_buffer_length(args)):\n\t\ttotal = total + byte_string_length(owned_buffer_get(args, i))\n\treturn total\n", 0, 8)
	args_entry_case(c"int safe_main(ref WArgs* args):\n\tref byte[] third = byte_string_view(owned_buffer_get(args, 3))\n\treturn third[4]\n", 0, 'e')


void test_safe_main_must_match_the_audited_declaration():
	char* disagrees = c"safe: definition disagrees with its audited declaration"
	# Taking ownership of the borrowed arguments would release them twice.
	args_entry_case(c"int safe_main(own WArgs* args):\n\treturn owned_buffer_length(args)\n", disagrees, 0)
	args_entry_case(c"int safe_main(refmut WArgs* args):\n\treturn 0\n", disagrees, 0)
	args_entry_case(c"int safe_main(optref WArgs* args):\n\treturn 0\n", disagrees, 0)
	args_entry_case(c"int safe_main(ref WByteString* args):\n\treturn 0\n", disagrees, 0)
	args_entry_case(c"int safe_main(ref WOwnedBuffer[WIntBuffer]* args):\n\treturn 0\n", disagrees, 0)
	args_entry_case(c"int safe_main(int count):\n\treturn 0\n", disagrees, 0)
	args_entry_case(c"int safe_main():\n\treturn 0\n", disagrees, 0)
	args_entry_case(c"ref[a] WByteString* safe_main(ref[a] WArgs* args):\n\treturn owned_buffer_get(args, 0)\n", disagrees, 0)
	# The import's position does not matter.
	args_case(c"import lib.safe_buffer\nimport lib.safe_owned_vector\n\n\nint safe_main(own WOwnedBuffer[WByteString]* args):\n\treturn owned_buffer_length(args)\n\n\nimport lib.safe_args\n", disagrees, 0, 0)


void test_arguments_are_borrowed_and_the_entry_is_not_callable():
	args_entry_case(c"int safe_main(ref WArgs* args):\n\town WByteString* extra = byte_string_new()\n\towned_buffer_push(args, extra)\n\treturn 0\n", c"safe: cannot make a mutable borrow from a shared reference", 0)
	args_entry_case(c"int safe_main(ref WArgs* args):\n\tif (owned_buffer_length(args) > 100): return main(0, 0)\n\treturn 0\n", c"safe: runtime call has no audited ownership contract", 0)
	args_entry_case(c"int safe_main(ref WArgs* args):\n\treturn 0\n\n\nint main():\n\treturn 1\n", c"symbol redefined: 'main'", 0)
	args_entry_case(c"int helper(ref WArgs* args):\n\treturn owned_buffer_length(args)\n", c"function 'safe_main' is declared but never defined", 0)


void test_main_cannot_take_checked_pointers():
	char* entry = c"safe: main cannot take or return checked pointers"
	args_case(c"import lib.safe_buffer\n\n\nint main(own WByteString* text):\n\treturn 0\n", entry, 0, 0)
	args_case(c"import lib.safe_buffer\n\n\nint main(int argc, ref WByteString* text):\n\treturn argc\n", entry, 0, 0)
	args_case(c"import lib.lib\nimport lib.safe_buffer\n\n\nint main(own WByteString* text):\n\treturn 0\n", entry, 0, 0)
	args_case(c"import lib.safe_buffer\n\n\nown WByteString* main():\n\treturn byte_string_new()\n", entry, 0, 0)
	# Integers are what the startup code passes; argv stays an address the
	# checked program cannot read.
	args_case(c"int main(int argc, int argv):\n\treturn argc\n", 0, 4, 0)
	args_case(c"int main(int argc, char** argv):\n\treturn argc\n", c"safe: unsupported type or reference-bearing aggregate", 4, 1)


void test_changed_entry_module_is_not_trusted():
	char* root = c"bin/safe_args_pin32"
	if (__word_size__ == 8): root = c"bin/safe_args_pin64"
	mkdir(root, 493)
	char* directory = strjoin(root, c"/lib")
	mkdir(directory, 493)
	char* path = strjoin(directory, c"/safe_args.w")
	char* source = strjoin(root, c".w")
	char* output = strjoin(root, c".out")
	char* original = file_read_text(c"lib/safe_args.w")
	assert1(original != 0)
	char* changed = strjoin(original, c"\n# a changed entry module cannot inherit the audit\n")
	assert1(file_write_text(path, changed))
	char* program = strjoin(args_header(), c"int safe_main(ref WArgs* args):\n\treturn 0\n")
	assert1(file_write_text(source, program))
	unlink(output)
	char** compiling = strv_new(8)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, args_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--import-root")
	strv_set(compiling, 4, root)
	strv_set(compiling, 5, source)
	strv_set(compiling, 6, c"-o")
	strv_set(compiling, 7, output)
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 60000)
	assert1(compiled != 0)
	assert_equal(1, compiled.status)
	assert_contains(compiled.stderr_text, c"safe: runtime implementation differs from its audited contract")
	assert1(open(output, 0, 0) < 0)
	process_result_free(compiled)
	free(cast(void*, compiling))
	unlink(path)
	unlink(source)
	free(program)
	free(changed)
	free(original)
	free(output)
	free(source)
	free(path)
	free(directory)
