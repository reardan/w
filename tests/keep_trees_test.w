# wbuild: target=keep_trees_test tag=tests dep=wv2
# wbuild: step="bin/wv2 x86 tests/keep_trees_test.w -o bin/keep_trees_test"
# wbuild: step="bin/keep_trees_test"
# wbuild: target=keep_trees_64_test tag=tests_x64 dep=build_x64
# wbuild: step="bin/wv2 x64 tests/keep_trees_test.w -o bin/keep_trees_64_test"
# wbuild: step="bin/keep_trees_64_test"
#
# A plain compile releases each function body's syntax tree once the body is
# lowered (docs/projects/compiler_performance.md §16). The one consumer that
# needs the bodies afterwards, the ownership checker, is only known to be
# needed at the program's first checked construct, where the compiler runs
# itself again keeping everything. These tests pin what a user can observe:
# the same image and the same diagnostics, each printed once, with or
# without the release, from a file or from a pipe.
import lib.testing
import lib.process
import lib.file
import lib.utf8


char* keep_trees_compiler():
	# Both host widths of the compiler, like tests/analysis_errors_test.w.
	if (__word_size__ == 8): return c"bin/wv2_64"
	return c"bin/wv2"


# Run the compiler on up to four arguments (0 ends the list early), with the
# ELF image on its stdout.
process_result* keep_trees_run(char* a, char* b, char* c, char* d, char* stdin_text):
	char** args = strv_new(5)
	strv_set(args, 0, keep_trees_compiler())
	int count = 1
	if (a != 0):
		strv_set(args, count, a)
		count = count + 1
	if (b != 0):
		strv_set(args, count, b)
		count = count + 1
	if (c != 0):
		strv_set(args, count, c)
		count = count + 1
	if (d != 0):
		strv_set(args, count, d)
		count = count + 1
	process_result* result = process_run(args[0], args, 0, stdin_text, 120000)
	free(cast(void*, args))
	assert1(result != 0)
	return result


int keep_trees_count(char* text, char* needle):
	int count = 0
	int length = strlen(needle)
	int i = 0
	while (text[i] != 0):
		if (starts_with(text + i, needle)):
			count = count + 1
			i = i + length
		else: i = i + 1
	return count


void keep_trees_same_image(process_result* a, process_result* b):
	assert1(a.stdout_length > 1000)
	assert_equal(a.stdout_length, b.stdout_length)
	for i in range(a.stdout_length): assert1(a.stdout_text[i] == b.stdout_text[i])


void test_plain_compile_releases_bodies():
	process_result* released = keep_trees_run(c"--stats", c"tests/hello.w", 0, 0, 0)
	assert_equal(0, released.status)
	assert_contains(released.stderr_text, c"Released function bodies: ")
	assert_contains(released.stderr_text, c" peak AST nodes: ")
	process_result* kept = keep_trees_run(c"--stats", c"--keep-trees", c"tests/hello.w", 0, 0)
	assert_equal(0, kept.status)
	assert_equal(0, keep_trees_count(kept.stderr_text, c"Released function bodies"))
	keep_trees_same_image(released, kept)
	process_result_free(released)
	process_result_free(kept)


void test_streaming_and_safe_release_nothing():
	process_result* streaming = keep_trees_run(c"--stats", c"--streaming", c"tests/hello.w", 0, 0)
	assert_equal(0, streaming.status)
	assert_equal(0, keep_trees_count(streaming.stderr_text, c"Released function bodies"))
	process_result_free(streaming)
	process_result* safe = keep_trees_run(c"--stats", c"--safe", c"tests/safe_cli_fixture.w", 0, 0)
	assert_equal(0, safe.status)
	assert_equal(0, keep_trees_count(safe.stderr_text, c"Released function bodies"))
	process_result_free(safe)


void test_checked_construct_restarts_once():
	process_result* restarted = keep_trees_run(c"--stats", c"tests/keep_trees_fixture.w", 0, 0, 0)
	assert_equal(0, restarted.status)
	# The run that finished kept its trees, and what the first run had
	# already printed is not printed again.
	assert_equal(0, keep_trees_count(restarted.stderr_text, c"Released function bodies"))
	assert_equal(1, keep_trees_count(restarted.stderr_text, c"compiling 'tests/keep_trees_fixture.w'"))
	assert_equal(1, keep_trees_count(restarted.stderr_text, c"warning: initialization type mismatch"))
	process_result* kept = keep_trees_run(c"--stats", c"--keep-trees", c"tests/keep_trees_fixture.w", 0, 0)
	assert_equal(0, kept.status)
	assert_equal(1, keep_trees_count(kept.stderr_text, c"warning: initialization type mismatch"))
	keep_trees_same_image(restarted, kept)
	process_result_free(restarted)
	process_result_free(kept)


void test_check_reports_each_diagnostic_once():
	process_result* check = keep_trees_run(c"check", c"--json", c"tests/keep_trees_fixture.w", 0, 0)
	assert_equal(0, check.status)
	assert_equal(1, keep_trees_count(check.stdout_text, c"\"severity\": \"warning\""))
	assert_equal(1, keep_trees_count(check.stdout_text, c"initialization type mismatch"))
	process_result_free(check)


void test_checker_still_rejects():
	# The restarted run is the one that reports what the checker finds.
	char* path = cstr(f"bin/keep_trees_rejected_{getpid()}.w")
	assert1(file_write_text(path, c"int late(own int* p):\n\tint value = *p\n\tfree(p)\n\treturn value\n\n\nint main():\n\town int* q = new int\n\t*q = 4\n\treturn late(q)\n"))
	process_result* rejected = keep_trees_run(path, 0, 0, 0, 0)
	assert_equal(1, rejected.status)
	assert_equal(1, keep_trees_count(rejected.stderr_text, c"error: safe: "))
	process_result* kept = keep_trees_run(c"--keep-trees", path, 0, 0, 0)
	assert_equal(1, kept.status)
	assert_strings_equal(kept.stderr_text, rejected.stderr_text)
	process_result_free(rejected)
	process_result_free(kept)
	unlink(path)
	free(path)


void test_piped_root_keeps_its_trees():
	# A pipe cannot be read by a second run, so a root that is one is
	# compiled keeping everything from the start.
	char* source = file_read_text(c"tests/keep_trees_fixture.w")
	assert1(source != 0)
	process_result* piped = keep_trees_run(c"--stats", c"/dev/stdin", 0, 0, source)
	assert_equal(0, piped.status)
	assert_equal(0, keep_trees_count(piped.stderr_text, c"Released function bodies"))
	assert_equal(1, keep_trees_count(piped.stderr_text, c"compiling '/dev/stdin'"))
	assert_equal(1, keep_trees_count(piped.stderr_text, c"warning: initialization type mismatch"))
	assert1(piped.stdout_length > 1000)
	process_result_free(piped)
	free(source)


void test_piped_later_root_restarts_before_reading_it():
	# Bodies of the first root are already released when the pipe is
	# opened: the compile restarts there, before a byte of it is read.
	char* first = cstr(f"bin/keep_trees_first_{getpid()}.w")
	assert1(file_write_text(first, c"import lib.lib\n\n\nint keep_first(char* text):\n\tint* words = text\n\treturn words[0]\n"))
	char* source = file_read_text(c"tests/keep_trees_fixture.w")
	assert1(source != 0)
	process_result* piped = keep_trees_run(c"--stats", first, c"/dev/stdin", 0, source)
	assert_equal(0, piped.status)
	assert_equal(0, keep_trees_count(piped.stderr_text, c"Released function bodies"))
	assert_equal(1, keep_trees_count(piped.stderr_text, c"compiling '/dev/stdin'"))
	assert_equal(2, keep_trees_count(piped.stderr_text, c"warning: initialization type mismatch"))
	process_result* kept = keep_trees_run(c"--stats", c"--keep-trees", first, c"/dev/stdin", source)
	assert_equal(0, kept.status)
	assert_equal(2, keep_trees_count(kept.stderr_text, c"warning: initialization type mismatch"))
	keep_trees_same_image(piped, kept)
	process_result_free(piped)
	process_result_free(kept)
	free(source)
	unlink(first)
	free(first)
