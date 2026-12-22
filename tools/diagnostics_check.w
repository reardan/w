# wbuild: binary=diagnostics_check
/*
diagnostics_check: keeps the diagnostic explanations honest
(docs/projects/diagnostics_explain.md).

	bin/diagnostics_check               check every entry and the ratchets
	bin/diagnostics_check W0005 ...     check only the named entries
	bin/diagnostics_check --write-todo  rewrite the two ratchet files

'w explain CODE' prints docs/diagnostics/<CODE>.md. This tool is what
makes those files worth trusting. For each one it checks:

  - the name is a code of compiler/diagnostics.w's table (W0005.md), or
    an entry of a code that covers several messages
    (W0413-use-after-move.md), which that code's file must list;
  - the first line is '# <CODE>: <message shape>', the shape being a
    row of the code for a code file and the listed shape for an entry;
  - the sections '## What it means', '## Example' and '## Fix' are
    there, in that order ('## Notes' and '## Entries' are optional);
  - the Example's ```w block, written to bin/diagnostics_check_work/ and
    run through 'bin/wv2 check --json --quiet' with the words of the
    section's optional 'flags:' line, reports a diagnostic with that
    code whose message matches the shape (for W0000, any message), and
    the section's optional 'Reports: `severity: message` (line N)'
    line quotes such a diagnostic exactly, on that line when it names
    one;
  - the Fix's ```w block, when it has one (a whole program; a fragment
    goes in a block of another language), reports neither that code
    nor any error.

The ratchets say what is still unwritten, and may only shrink:

  docs/diagnostics/TODO.txt        every code with no file, sorted
  docs/diagnostics/TODO-W0413.txt  every 'safe: ...' message literal in
                                   compiler/ and grammar/ that no W0413
                                   entry's shape matches, sorted

A code that is in neither a file nor TODO.txt fails, and so does a code
in TODO.txt that has a file; the same goes for the messages. After
adding a diagnostic or an entry, run --write-todo and commit the result.

The code table is read from 'bin/wv2 explain --list', not from the
source, so this tool and 'w explain' cannot disagree about it.

Prints "diagnostics_check: OK" and exits 0; otherwise one FAIL: line
per problem and exit status 1.
*/
import lib.lib
import lib.file
import lib.dir
import lib.process
import lib.str
import structures.string
import compiler.diagnostics
import structures.json


char* DOCS = c"docs/diagnostics"
char* SCRATCH = c"bin/diagnostics_check_work"
char* WV2 = c"bin/wv2"
char* FAMILY = c"W0413"
char* FAMILY_LITERAL = c"\"safe: "
int FAILED = 0

# The rows of 'w explain --list': name, file or "-", shape
list[char*] ROW_NAMES
list[char*] ROW_FILES
list[char*] ROW_SHAPES


void out(char* s):
	write(1, s, strlen(s))


void fail(char* where, char* what):
	out(c"FAIL: ")
	out(where)
	out(c": ")
	out(what)
	out(c"\n")
	FAILED = FAILED + 1


char* join3(char* a, char* b, char* c):
	char* ab = strjoin(a, b)
	char* abc = strjoin(ab, c)
	free(ab)
	return abc


list[char*] lines_of(char* text):
	list[char*] lines = new list[char*]
	int start = 0
	int i = 0
	while (1):
		if ((text[i] == 10) || (text[i] == 0)):
			if ((text[i] == 10) || (i > start)): lines.push(str_copy_range(text, start, i))
			if (text[i] == 0): break
			start = i + 1
		i = i + 1
	return lines


int list_has(list[char*] items, char* item):
	for char* each in items:
		if (strcmp(each, item) == 0): return 1
	return 0


list[char*] words_of(char* line):
	list[char*] words = new list[char*]
	int i = 0
	while (line[i] != 0):
		while (line[i] == ' '): i = i + 1
		int start = i
		while ((line[i] != 0) && (line[i] != ' ')): i = i + 1
		if (i > start): words.push(str_copy_range(line, start, i))
	return words


process_result* run(list[char*] words):
	char** argv = strv_new(words.length)
	for i in range(words.length): strv_set(argv, i, words[i])
	process_result* r = process_run(words[0], argv, 0, 0, 120000)
	free(cast(void*, argv))
	if (r == 0):
		fail(words[0], c"could not be run")
		exit(1)
	return r


void load_rows():
	ROW_NAMES = new list[char*]
	ROW_FILES = new list[char*]
	ROW_SHAPES = new list[char*]
	list[char*] words = new list[char*]
	words.push(WV2)
	words.push(c"explain")
	words.push(c"--list")
	process_result* r = run(words)
	if (r.status != 0):
		out(r.stderr_text)
		fail(c"bin/wv2 explain --list", c"failed")
		exit(1)
	for char* line in lines_of(r.stdout_text):
		int first = index_of(line, c"\t")
		if (first < 0): continue
		int second = first + 1 + index_of(line + first + 1, c"\t")
		if (second <= first): continue
		ROW_NAMES.push(str_copy_range(line, 0, first))
		ROW_FILES.push(str_copy_range(line, first + 1, second))
		ROW_SHAPES.push(strclone(line + second + 1))
	if (ROW_NAMES.length < 2):
		fail(c"bin/wv2 explain --list", c"printed no code rows")
		exit(1)


int is_entry_name(char* name):
	return index_of(name, c"-") >= 0


# "W0413" for "W0413-use-after-move" (and for "W0413")
char* code_of(char* name):
	int dash = index_of(name, c"-")
	if (dash < 0): return strclone(name)
	return str_copy_range(name, 0, dash)


int code_is_known(char* code):
	for i in range(ROW_NAMES.length):
		if (strcmp(ROW_NAMES[i], code) == 0): return 1
	return 0


# One parsed docs/diagnostics/<name>.md
struct diag_doc:
	char* name
	char* code
	char* shape
	int sections        # bit 0 What it means, 1 Example, 2 Fix
	int order_ok
	char* example       # the Example's ```w block, or 0
	char* example_flags
	char* reports       # the Example's "Reports: `...`" text, or 0
	int reports_line    # the "(line N)" after it, or 0
	char* fix           # the Fix's ```w block, or 0
	char* fix_flags     # 0: the Example's flags


diag_doc* doc_parse(char* name, char* text):
	diag_doc* d = new diag_doc()
	d.name = name
	d.code = code_of(name)
	d.shape = 0
	d.sections = 0
	d.order_ok = 1
	d.example = 0
	d.example_flags = c""
	d.reports = 0
	d.reports_line = 0
	d.fix = 0
	d.fix_flags = 0
	list[char*] lines = lines_of(text)
	if (lines.length > 0):
		char* head = join3(c"# ", d.code, c": ")
		if (starts_with(lines[0], head)): d.shape = strclone(lines[0] + strlen(head))
	int section = 0
	int in_block = 0
	int block_is_w = 0
	string_builder* block = string_new()
	for char* line in lines:
		if (in_block):
			if (starts_with(line, c"```")):
				if (block_is_w && (section == 2) && (d.example == 0)): d.example = strclone(block.data)
				if (block_is_w && (section == 3) && (d.fix == 0)): d.fix = strclone(block.data)
				in_block = 0
			else:
				string_append(block, line)
				string_append_char(block, 10)
		else if (starts_with(line, c"```")):
			in_block = 1
			block_is_w = strcmp(line, c"```w") == 0
			string_clear(block)
		else if (starts_with(line, c"## ")):
			int next = 4
			if (strcmp(line, c"## What it means") == 0): next = 1
			if (strcmp(line, c"## Example") == 0): next = 2
			if (strcmp(line, c"## Fix") == 0): next = 3
			if (next < 4):
				if (next != section + 1): d.order_ok = 0
				d.sections = d.sections | (1 << (next - 1))
			section = next
		else if (starts_with(line, c"flags: ")):
			if (section == 2): d.example_flags = strclone(line + 7)
			if (section == 3): d.fix_flags = strclone(line + 7)
		else if (starts_with(line, c"Reports: `") && (section == 2)):
			int close = rindex_of(line, c"`")
			if (close > 10):
				d.reports = str_copy_range(line, 10, close)
				if (starts_with(line + close, c"` (line ")): d.reports_line = atoi(line + close + 8)
	if (in_block): d.order_ok = 0
	return d


# The table shape an entry file's first line must carry: a row of the
# code for a code file, the shape its code's file lists for an entry.
int shape_is_listed(diag_doc* d):
	for i in range(ROW_NAMES.length):
		if ((strcmp(ROW_NAMES[i], d.name) == 0) && (strcmp(ROW_SHAPES[i], d.shape) == 0)): return 1
	return 0


# An entry narrows a row of its code: the row's pattern must match it.
int shape_fits_code(diag_doc* d):
	for i in range(ROW_NAMES.length):
		if (strcmp(ROW_NAMES[i], d.code) == 0):
			if (diag_pattern_match(ROW_SHAPES[i], d.shape)): return 1
	return 0


# Writes source to bin/diagnostics_check_work/<name>_<kind>.w, runs
# 'bin/wv2 check --json --quiet <flags> <file>' and returns the parsed
# records (0 when the output is not NDJSON).
list[json_value*] check_program(diag_doc* d, char* kind, char* source, char* flags):
	char* file_name = join3(d.name, c"_", kind)
	for i in range(strlen(file_name)):
		if (file_name[i] == '-'): file_name[i] = '_'
	char* path = join3(join3(SCRATCH, c"/", file_name), c".w", c"")
	if (file_write_text(path, source) == 0):
		fail(path, c"cannot write")
		exit(1)
	list[char*] words = new list[char*]
	words.push(WV2)
	words.push(c"check")
	words.push(c"--json")
	words.push(c"--quiet")
	for char* word in words_of(flags): words.push(word)
	words.push(path)
	process_result* r = run(words)
	list[json_value*] records = new list[json_value*]
	for char* line in lines_of(r.stdout_text):
		if (line[0] == 0): continue
		json_value* record = json_parse(line)
		if (record == 0):
			fail(d.name, join3(c"'check --json' printed a line that is not JSON: ", line, c""))
			return 0
		records.push(record)
	process_result_free(r)
	return records


char* record_text(json_value* record, char* key):
	json_value* v = json_object_get(record, key)
	if ((v == 0) || (v.type != json_type_string())): return c""
	return v.string_value


int record_int(json_value* record, char* key):
	json_value* v = json_object_get(record, key)
	if ((v == 0) || (v.type != json_type_int())): return 0
	return v.int_value


char* records_summary(list[json_value*] records):
	string_builder* s = string_new()
	if (records.length == 0): string_append(s, c" (no diagnostics)")
	for json_value* record in records:
		string_append(s, c"\n    ")
		string_append(s, record_text(record, c"code"))
		string_append(s, c" ")
		string_append(s, record_text(record, c"severity"))
		string_append(s, c": ")
		string_append(s, record_text(record, c"message"))
		string_append(s, c" (line ")
		string_append(s, itoa(record_int(record, c"line")))
		string_append(s, c")")
	return s.data


void doc_check(char* name):
	char* path = join3(join3(DOCS, c"/", name), c".md", c"")
	char* text = file_read_text(path)
	if (text == 0):
		fail(path, c"cannot read")
		return
	diag_doc* d = doc_parse(name, text)
	if (code_is_known(d.code) == 0):
		fail(path, join3(c"'", d.code, c"' is not a code of compiler/diagnostics.w"))
		return
	if (d.shape == 0):
		fail(path, join3(c"the first line must be '# ", d.code, c": <message shape>'"))
		return
	if (shape_is_listed(d) == 0):
		if (is_entry_name(name)): fail(path, join3(join3(c"docs/diagnostics/", d.code, c".md must list this entry as '- "), name, join3(c": ", d.shape, c"'")))
		else: fail(path, join3(c"the first line's shape is not a row of ", d.code, c" in 'bin/wv2 explain --list'"))
		return
	if (shape_fits_code(d) == 0): fail(path, join3(c"the shape does not match any row of ", d.code, c""))
	if ((d.sections != 7) || (d.order_ok == 0)): fail(path, c"needs '## What it means', '## Example' and '## Fix', in that order, with every ``` block closed")
	if (d.example == 0):
		fail(path, c"the Example section has no ```w block")
		return
	list[json_value*] records = check_program(d, c"example", d.example, d.example_flags)
	if (records == 0): return
	int produced = 0
	int quoted = 0
	for json_value* record in records:
		if (strcmp(record_text(record, c"code"), d.code) != 0): continue
		char* message = record_text(record, c"message")
		if ((strcmp(d.code, c"W0000") != 0) && (diag_pattern_match(d.shape, message) == 0)): continue
		produced = 1
		if (d.reports != 0):
			int same_line = (d.reports_line == 0) || (d.reports_line == record_int(record, c"line"))
			if (same_line && (strcmp(d.reports, join3(record_text(record, c"severity"), c": ", message)) == 0)): quoted = 1
	if (produced && (d.reports != 0) && (quoted == 0)): fail(path, join3(join3(c"the 'Reports:' line quotes `", d.reports, c"`, which the Example does not report (or not on the line it names); it reports:"), records_summary(records), c""))
	if (produced == 0): fail(path, join3(join3(c"the Example does not report ", d.code, c" with a message of the shape '"), d.shape, join3(c"'; it reports:", records_summary(records), c"")))
	if (d.fix == 0): return
	char* fix_flags = d.fix_flags
	if (fix_flags == 0): fix_flags = d.example_flags
	list[json_value*] after = check_program(d, c"fix", d.fix, fix_flags)
	if (after == 0): return
	int clean = 1
	for json_value* record in after:
		if (strcmp(record_text(record, c"code"), d.code) == 0): clean = 0
		if (strcmp(record_text(record, c"severity"), c"error") == 0): clean = 0
	if (clean == 0): fail(path, join3(join3(c"the Fix still reports ", d.code, c" or an error:"), records_summary(after), c""))


# The entry names with a file: every docs/diagnostics/*.md but README.md
list[char*] doc_names():
	list[char*] names = new list[char*]
	list[char*] files = dir_names(DOCS)
	if (files == 0):
		fail(DOCS, c"cannot list the directory")
		exit(1)
	for char* file in files:
		if (ends_with(file, c".md") && (strcmp(file, c"README.md") != 0)): names.push(str_copy_range(file, 0, strlen(file) - 3))
	return names


# Every entry a code's file lists needs its file.
void check_listed_entries():
	for i in range(ROW_NAMES.length):
		if (is_entry_name(ROW_NAMES[i]) && (strcmp(ROW_FILES[i], c"-") == 0)):
			fail(join3(join3(DOCS, c"/", code_of(ROW_NAMES[i])), c".md", c""), join3(c"lists the entry '", ROW_NAMES[i], c"', which has no file"))


# The codes with no file, sorted: what TODO.txt must hold.
list[char*] codes_without_file():
	list[char*] missing = new list[char*]
	for i in range(ROW_NAMES.length):
		if (is_entry_name(ROW_NAMES[i])): continue
		if ((strcmp(ROW_FILES[i], c"-") == 0) && (list_has(missing, ROW_NAMES[i]) == 0)): missing.push(ROW_NAMES[i])
	missing.sort()
	return missing


# Every "safe: ..." literal of the compiler's sources, as written
# (escapes are not decoded).
list[char*] family_literals():
	list[char*] found = new list[char*]
	list[char*] dirs = new list[char*]
	dirs.push(c"compiler")
	dirs.push(c"grammar")
	for char* directory in dirs:
		list[char*] files = dir_names(directory)
		if (files == 0):
			fail(directory, c"cannot list the directory")
			exit(1)
		for char* file in files:
			if (ends_with(file, c".w") == 0): continue
			char* text = file_read_text(join3(directory, c"/", file))
			if (text == 0): continue
			int at = 0
			while (1):
				int hit = index_of(text + at, FAMILY_LITERAL)
				if (hit < 0): break
				int start = at + hit + 1
				int end = start
				while ((text[end] != 0) && (text[end] != 10) && (text[end] != '"')):
					if ((text[end] == 92) && (text[end + 1] != 0)): end = end + 1
					end = end + 1
				char* literal = str_copy_range(text, start, end)
				# "safe: @" is the family's own row in the code table
				if ((strcmp(literal, c"safe: @") != 0) && (list_has(found, literal) == 0)): found.push(literal)
				at = end
			free(text)
	return found


# A literal is covered when an entry's shape matches it, or continues
# it (a message built in pieces: "safe: thread payload " + a name).
int family_literal_covered(char* literal):
	int n = strlen(literal)
	for i in range(ROW_NAMES.length):
		if (is_entry_name(ROW_NAMES[i]) == 0): continue
		if (starts_with(ROW_NAMES[i], FAMILY) == 0): continue
		if (diag_pattern_match(ROW_SHAPES[i], literal)): return 1
		if ((n > 0) && (literal[n - 1] == ' ') && starts_with(ROW_SHAPES[i], literal)): return 1
	return 0


list[char*] family_without_entry():
	list[char*] missing = new list[char*]
	for char* literal in family_literals():
		if (family_literal_covered(literal) == 0): missing.push(literal)
	missing.sort()
	return missing


# The ratchet: file must hold exactly the wanted lines, in order.
void check_ratchet(char* file, list[char*] wanted, char* what):
	char* path = join3(DOCS, c"/", file)
	char* text = file_read_text(path)
	if (text == 0):
		fail(path, c"cannot read (run 'bin/diagnostics_check --write-todo')")
		return
	list[char*] listed = lines_of(text)
	for char* line in listed:
		if (list_has(wanted, line) == 0): fail(path, join3(join3(c"lists '", line, c"', which has "), what, c" now or no longer exists: remove the line"))
	for char* want in wanted:
		if (list_has(listed, want) == 0): fail(path, join3(join3(c"'", want, c"' has no "), what, c" and is not listed: write one, or add the line"))
	if (FAILED == 0):
		for i in range(listed.length):
			if ((i >= wanted.length) || (strcmp(listed[i], wanted[i]) != 0)):
				fail(path, c"is not sorted, or repeats a line (run 'bin/diagnostics_check --write-todo')")
				return


void write_ratchet(char* file, list[char*] wanted):
	char* path = join3(DOCS, c"/", file)
	string_builder* s = string_new()
	for char* line in wanted:
		string_append(s, line)
		string_append_char(s, 10)
	if (file_write_text(path, s.data) == 0):
		fail(path, c"cannot write")
		exit(1)
	out(path)
	out(c": ")
	out(itoa(wanted.length))
	out(c" lines\n")


int main(int argc, int argv):
	int write_todo = 0
	list[char*] only = new list[char*]
	for a in range(1, argc):
		char** arg = argv + a * __word_size__
		if (strcmp(*arg, c"--write-todo") == 0): write_todo = 1
		else if ((*arg)[0] == '-'):
			println2(c"usage: diagnostics_check [--write-todo] [entry...]")
			return 1
		else: only.push(*arg)
	mkdir(c"bin", 493)
	mkdir(SCRATCH, 493)
	load_rows()
	if (write_todo):
		write_ratchet(c"TODO.txt", codes_without_file())
		write_ratchet(c"TODO-W0413.txt", family_without_entry())
		return 0
	list[char*] names = doc_names()
	int checked = 0
	for char* name in names:
		if ((only.length > 0) && (list_has(only, name) == 0)): continue
		doc_check(name)
		checked = checked + 1
	for char* wanted in only:
		if (list_has(names, wanted) == 0): fail(wanted, c"no such file in docs/diagnostics/")
	if (only.length == 0):
		if (file_read_text(join3(DOCS, c"/", c"README.md")) == 0): fail(c"docs/diagnostics/README.md", c"missing: 'w explain' finds the directory by it")
		check_listed_entries()
		check_ratchet(c"TODO.txt", codes_without_file(), c"file")
		check_ratchet(c"TODO-W0413.txt", family_without_entry(), c"entry")
	if (FAILED > 0):
		out(c"diagnostics_check: FAIL (")
		out(itoa(FAILED))
		out(c")\n")
		return 1
	out(c"diagnostics_check: OK (")
	out(itoa(checked))
	out(c" entries)\n")
	return 0
# wbuild: target=diagnostics_test tag=tests dep=wv2 dep=diagnostics_check data=docs/diagnostics/ data=compiler/ data=grammar/
# wbuild: step="bin/diagnostics_check" expect_stdout="diagnostics_check: OK"
