# wbuild: deps=docs/diagnostics/README.md
/*
'w explain' (compiler/explain.w, docs/projects/diagnostics_explain.md)
and the "explain" field of 'check --json' records.

The cases run bin/wv2 from a scratch directory that has its own
docs/diagnostics/, so they do not depend on which entries the real
directory holds: the working directory is searched before the compiler's
own tree. One case runs from the filesystem root to reach the compiler's
tree, and one runs a copy of the compiler placed outside any checkout,
where there are no explanations at all.
*/
import lib.testing
import lib.process
import lib.file
import lib.dir
import lib.str


char* explain_repo
char* explain_scratch


char* explain_join(char* a, char* b):
	return strjoin(strjoin(a, c"/"), b)


void explain_write(char* name, char* text):
	assert1(file_write_text(explain_join(explain_scratch, name), text))


# Runs the compiler at binary with the given arguments from cwd.
process_result* explain_run_binary(char* binary, char* cwd, list[char*] words):
	char** argv = strv_new(words.length + 1)
	strv_set(argv, 0, binary)
	for i in range(words.length): strv_set(argv, i + 1, words[i])
	spawn_options* options = spawn_options_new()
	options.cwd = cwd
	process_result* result = process_run(binary, argv, options, 0, 60000)
	free(options)
	free(cast(void*, argv))
	assert1(result != 0)
	return result


# Runs the checkout's bin/wv2 from the scratch directory.
process_result* explain_run(list[char*] words):
	return explain_run_binary(explain_join(explain_repo, c"bin/wv2"), explain_scratch, words)


process_result* explain_one(char* argument):
	return explain_run(list[char*]{c"explain", argument})


# Every test builds the scratch tree and removes it again, so each one
# stands alone when tests run filtered or one per process.
void explain_setup():
	explain_repo = cast(char*, malloc(4096))
	getcwd(explain_repo, 4096)
	explain_scratch = strjoin(c"bin/explain_test_", itoa(getpid()))
	mkdir(c"bin", 493)
	mkdir(explain_scratch, 493)
	mkdir(explain_join(explain_scratch, c"docs"), 493)
	mkdir(explain_join(explain_scratch, c"docs/diagnostics"), 493)
	explain_write(c"docs/diagnostics/README.md", c"marker\n")
	explain_write(c"docs/diagnostics/W0005.md", c"# W0005: scratch arity entry\n\nbody of W0005\n")
	# No final newline: explain adds one
	explain_write(c"docs/diagnostics/W0002.md", c"# W0002: scratch redefinition entry")
	explain_write(c"docs/diagnostics/W0413.md", c"# W0413: safe: @\n\nfamily text\n\n## Entries\n\n- W0413-moved: safe: use of uninitialized or moved value\n- W0413-any-use: safe: use of @\n- W0413-unwritten: safe: conflicting access while a borrow is live\n- W0413 not an entry line\n- W0413-broken no colon\n")
	explain_write(c"docs/diagnostics/W0413-moved.md", c"# W0413: safe: use of uninitialized or moved value\n\nmoved text\n")
	explain_write(c"docs/diagnostics/W0413-any-use.md", c"# W0413: safe: use of @\n\nany use text\n")


void explain_cleanup():
	dir_remove_all(explain_scratch)


void test_code_spellings():
	explain_setup()
	process_result* upper = explain_one(c"W0005")
	assert_equal(0, upper.status)
	assert_strings_equal(c"# W0005: scratch arity entry\n\nbody of W0005\n", upper.stdout_text)
	assert_strings_equal(c"", upper.stderr_text)
	process_result* lower = explain_one(c"w0005")
	assert_strings_equal(upper.stdout_text, lower.stdout_text)
	process_result* bare = explain_one(c"5")
	assert_strings_equal(upper.stdout_text, bare.stdout_text)
	process_result* padded = explain_one(c"0005")
	assert_strings_equal(upper.stdout_text, padded.stdout_text)
	process_result* unterminated = explain_one(c"W0002")
	assert_strings_equal(c"# W0002: scratch redefinition entry\n", unterminated.stdout_text)
	explain_cleanup()


void test_code_without_file():
	explain_setup()
	process_result* r = explain_one(c"W0001")
	assert_equal(0, r.status)
	assert_contains(r.stdout_text, c"# W0001: Cannot find symbol: '@\n")
	assert_contains(r.stdout_text, c"No long explanation has been written for W0001 yet.")
	assert_contains(r.stdout_text, c"docs/diagnostics/W0001.md")
	# The reserved code of a message no row matches
	process_result* zero = explain_one(c"W0000")
	assert_equal(0, zero.status)
	assert_contains(zero.stdout_text, c"# W0000: (unclassified: the message matches no row of the code table)\n")
	explain_cleanup()


void test_unknown_code():
	explain_setup()
	process_result* r = explain_one(c"W9999")
	assert_equal(1, r.status)
	assert_strings_equal(c"", r.stdout_text)
	assert_contains(r.stderr_text, c"w explain: unknown diagnostic code 'W9999'")
	process_result* word = explain_one(c"bogus")
	assert_equal(1, word.status)
	assert_contains(word.stderr_text, c"unknown diagnostic code 'bogus' (codes look like W0005")
	process_result* long_number = explain_one(c"12345")
	assert_equal(1, long_number.status)
	assert_contains(long_number.stderr_text, c"unknown diagnostic code '12345'")
	process_result* suffix = explain_one(c"W0005x")
	assert_equal(1, suffix.status)
	# A known code beside an unknown one: both are handled, status 1
	process_result* mixed = explain_run(list[char*]{c"explain", c"W0005", c"W9999"})
	assert_equal(1, mixed.status)
	assert_contains(mixed.stdout_text, c"body of W0005")
	assert_contains(mixed.stderr_text, c"'W9999'")
	explain_cleanup()


void test_entries():
	explain_setup()
	process_result* named = explain_one(c"W0413-moved")
	assert_equal(0, named.status)
	assert_strings_equal(c"# W0413: safe: use of uninitialized or moved value\n\nmoved text\n", named.stdout_text)
	process_result* missing = explain_one(c"W0413-nowhere")
	assert_equal(1, missing.status)
	assert_contains(missing.stderr_text, c"w explain: no entry named 'W0413-nowhere'")
	process_result* family = explain_one(c"W0413")
	assert_contains(family.stdout_text, c"family text")
	explain_cleanup()


void test_message_text():
	explain_setup()
	# The most specific entry shape wins over 'safe: use of @'
	process_result* moved = explain_one(c"safe: use of uninitialized or moved value")
	assert_equal(0, moved.status)
	assert_contains(moved.stdout_text, c"moved text")
	process_result* other_use = explain_one(c"error: safe: use of something else")
	assert_contains(other_use.stdout_text, c"any use text")
	# A listed entry with no file, and a message no entry matches, fall
	# back to the code's own file
	process_result* unwritten = explain_one(c"safe: conflicting access while a borrow is live")
	assert_contains(unwritten.stdout_text, c"family text")
	process_result* unlisted = explain_one(c"warning: safe: write through a shared reference")
	assert_contains(unlisted.stdout_text, c"family text")
	process_result* arity = explain_one(c"function 'add' expects 2 arguments, got 1")
	assert_contains(arity.stdout_text, c"body of W0005")
	process_result* symbol = explain_one(c"error: Cannot find symbol: 'countr'")
	assert_equal(0, symbol.status)
	assert_contains(symbol.stdout_text, c"# W0001: Cannot find symbol: '@\n")
	process_result* unclassified = explain_one(c"no row has this text")
	assert_equal(0, unclassified.status)
	assert_contains(unclassified.stdout_text, c"# W0000: ")
	# Several arguments are separated by a blank line
	process_result* two = explain_run(list[char*]{c"explain", c"W0005", c"W0413-moved"})
	assert_equal(0, two.status)
	assert_contains(two.stdout_text, c"body of W0005\n\n# W0413: safe: use of uninitialized or moved value")
	explain_cleanup()


void test_list():
	explain_setup()
	process_result* r = explain_run(list[char*]{c"explain", c"--list"})
	assert_equal(0, r.status)
	assert1(starts_with(r.stdout_text, c"W0000\t-\t(unclassified"))
	assert1(has_line(r.stdout_text, c"W0001\t-\tCannot find symbol: '@"))
	assert1(has_line(r.stdout_text, c"W0005\tdocs/diagnostics/W0005.md\tfunction '@' expects @ arguments, got @"))
	# Both rows of W0413, then the entries its file lists
	assert1(has_line(r.stdout_text, c"W0413\tdocs/diagnostics/W0413.md\tsafe: @"))
	assert1(has_line(r.stdout_text, c"W0413\tdocs/diagnostics/W0413.md\tunnecessary parentheses around a single condition [condition-parens]"))
	assert1(has_line(r.stdout_text, c"W0413-moved\tdocs/diagnostics/W0413-moved.md\tsafe: use of uninitialized or moved value"))
	assert1(has_line(r.stdout_text, c"W0413-unwritten\t-\tsafe: conflicting access while a borrow is live"))
	assert_lacks(r.stdout_text, c"W0413-broken")
	# Codes come out in numeric order
	assert1(index_of(r.stdout_text, c"\nW0412\t") < index_of(r.stdout_text, c"\nW0413\t"))
	assert1(index_of(r.stdout_text, c"\nW0413-moved\t") < index_of(r.stdout_text, c"\nW0414\t"))
	explain_cleanup()


void test_usage():
	explain_setup()
	process_result* bare = explain_run(list[char*]{c"explain"})
	assert_equal(1, bare.status)
	assert_contains(bare.stderr_text, c"usage: w explain [--list] <CODE|entry|message>...")
	process_result* help = explain_run(list[char*]{c"explain", c"W0005", c"--help"})
	assert_equal(0, help.status)
	assert_contains(help.stdout_text, c"usage: w explain [--list] <CODE|entry|message>...")
	assert_contains(help.stdout_text, c"--list")
	assert_lacks(help.stdout_text, c"body of W0005")
	process_result* top = explain_run(list[char*]{c"--help"})
	assert_contains(top.stdout_text, c"  explain       explain a diagnostic code")
	explain_cleanup()


# The "explain" field: present with the entry's path when the code (or
# the message's entry) has a file, absent otherwise.
void test_json_field():
	explain_setup()
	explain_write(c"arity.w", c"int add(int a, int b):\n\treturn a + b\n\n\nint main():\n\treturn add(1)\n")
	process_result* arity = explain_run(list[char*]{c"check", c"--json", c"--quiet", c"arity.w"})
	assert_equal(1, arity.status)
	assert_contains(arity.stdout_text, c"\"code\": \"W0005\"")
	assert_contains(arity.stdout_text, c", \"explain\": \"docs/diagnostics/W0005.md\", \"related\": [")
	explain_write(c"moved.w", c"int main():\n\town int* p = new int\n\town int* q = p\n\treturn *p\n")
	process_result* moved = explain_run(list[char*]{c"check", c"--json", c"--quiet", c"--safe", c"moved.w"})
	assert_equal(1, moved.status)
	assert_contains(moved.stdout_text, c"\"explain\": \"docs/diagnostics/W0413-moved.md\"")
	# A listed entry that has no file yet: the code's own file
	explain_write(c"borrowed.w", c"int main():\n\town int* p = new int\n\tref int* r = p\n\t*p = 4\n\treturn *r\n")
	process_result* borrowed = explain_run(list[char*]{c"check", c"--json", c"--quiet", c"--safe", c"borrowed.w"})
	assert_contains(borrowed.stdout_text, c"\"explain\": \"docs/diagnostics/W0413.md\"")
	explain_write(c"missing.w", c"int main():\n\treturn countr\n")
	process_result* missing = explain_run(list[char*]{c"check", c"--json", c"--quiet", c"missing.w"})
	assert_equal(1, missing.status)
	assert_contains(missing.stdout_text, c"\"code\": \"W0001\"")
	assert_lacks(missing.stdout_text, c"\"explain\"")
	# Human-readable output is unchanged
	process_result* human = explain_run(list[char*]{c"check", c"--quiet", c"arity.w"})
	assert_lacks(human.stderr_text, c"w explain")
	assert_lacks(human.stderr_text, c"docs/diagnostics")
	assert_lacks(human.stderr_text, c"W0005")
	explain_cleanup()


# From a directory with no docs/diagnostics/ above it, the compiler's own
# tree is used: this checkout's.
void test_compiler_tree():
	explain_setup()
	process_result* r = explain_run_binary(explain_join(explain_repo, c"bin/wv2"), c"/", list[char*]{c"explain", c"W0005"})
	assert_equal(0, r.status)
	assert1(starts_with(r.stdout_text, c"# W0005: function '@' expects @ arguments, got @\n"))
	assert_lacks(r.stdout_text, c"scratch arity entry")
	explain_cleanup()


# A compiler outside any checkout has no explanations: every code still
# prints its shape, and records carry no "explain" field.
void test_no_directory():
	explain_setup()
	char* outside = strjoin(c"/tmp/w_explain_test_", itoa(getpid()))
	mkdir(outside, 493)
	char* copy = explain_join(outside, c"wv2")
	char** cp = strv_new(3)
	strv_set(cp, 0, c"cp")
	strv_set(cp, 1, explain_join(explain_repo, c"bin/wv2"))
	strv_set(cp, 2, copy)
	process_result* copied = process_run(process_which(c"cp"), cp, 0, 0, 60000)
	assert1(copied != 0)
	assert_equal(0, copied.status)
	process_result* r = explain_run_binary(copy, outside, list[char*]{c"explain", c"W0005"})
	assert_equal(0, r.status)
	assert_contains(r.stdout_text, c"# W0005: function '@' expects @ arguments, got @\n")
	assert_contains(r.stdout_text, c"No long explanation has been written for W0005 yet.")
	process_result* listed = explain_run_binary(copy, outside, list[char*]{c"explain", c"--list"})
	assert1(has_line(listed.stdout_text, c"W0005\t-\tfunction '@' expects @ arguments, got @"))
	process_result* entry = explain_run_binary(copy, outside, list[char*]{c"explain", c"W0413-moved"})
	assert_equal(1, entry.status)
	dir_remove_all(outside)
	explain_cleanup()
