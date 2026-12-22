/*
'w explain CODE': the long explanation of a diagnostic code
(docs/projects/diagnostics_explain.md).

The explanations are not in this binary. Each is a markdown file,
docs/diagnostics/<CODE>.md, so the seed-compiled tree carries only this
lookup and an agent can read an entry without building anything. The
directory is found the way an import is: the first docs/diagnostics/
(recognized by its README.md) in the working directory or one of its
parents, then in the compiler binary's directory or one of its parents.

A code with no file still prints something useful: its message shapes
from the code table (compiler/diagnostics.w). An argument may be a code
('W0005', 'w0005', '5'), an entry name ('W0413-use-after-move'), or the
text of a message, which is classified exactly as 'check --json' would.

One code can cover several messages: W0413 is every 'safe:' message.
Such a code's file lists its per-message entries, one line each, as

	- W0413-use-after-move: safe: use of uninitialized or moved value

where the text after the name is a message shape with '@' wildcards. A
message is matched against those lines and the most specific match
names the entry file. tools/diagnostics_check.w keeps the lines and the
files in step.

explain_path_for is also the "explain" field of a 'check --json'
record: compiler_main installs it as diag_explain_hook.
*/
import compiler.compiler
import lib.file


char* explain_root_text
int explain_root_searched


# The directory that holds docs/diagnostics/, with its trailing '/', or
# 0 when neither search finds one. Looked up once per process.
char* explain_root():
	if (explain_root_searched): return explain_root_text
	explain_root_searched = 1
	char* marker = c"docs/diagnostics/README.md"
	int max_path_size = 4096
	char* cwd = cast(char*, malloc(max_path_size))
	getcwd(cwd, max_path_size)
	path_normalize_sep(cwd)
	char* found = import_probe_upward(cwd, marker)
	free(cwd)
	if (found == 0):
		char* bin_dir = compiler_binary_dir()
		if (bin_dir != 0):
			found = import_probe_upward(bin_dir, marker)
			free(bin_dir)
	if (found == 0): return 0
	found[strlen(found) - strlen(marker)] = 0
	explain_root_text = found
	return found


# "docs/diagnostics/<name>.md": the path an "explain" field carries. A
# fresh allocation.
char* explain_relative(char* name):
	char* with_dir = strjoin(c"docs/diagnostics/", name)
	char* path = strjoin(with_dir, c".md")
	free(with_dir)
	return path


# The text of docs/diagnostics/<name>.md, or 0 when there is none.
char* explain_read(char* name):
	char* root = explain_root()
	if (root == 0): return 0
	char* relative = explain_relative(name)
	char* full = strjoin(root, relative)
	free(relative)
	char* text = file_read_text(full)
	free(full)
	return text


int explain_exists(char* name):
	char* root = explain_root()
	if (root == 0): return 0
	char* relative = explain_relative(name)
	char* full = strjoin(root, relative)
	free(relative)
	int found = import_path_opens(full)
	free(full)
	return found


# The last code file read, kept so a run of records with one code reads
# its file once.
char* explain_cached_code
char* explain_cached_text


char* explain_code_text(char* code):
	if (explain_cached_code != 0):
		if (strcmp(explain_cached_code, code) == 0): return explain_cached_text
		free(explain_cached_code)
		if (explain_cached_text != 0): free(explain_cached_text)
	explain_cached_code = strclone(code)
	explain_cached_text = explain_read(code)
	return explain_cached_text


# One entry line of a code's file, starting at text[at]:
# "- <code>-<slug>: <shape>". Returns the offset just past the line, with
# the name and the shape in explain_entry_name / explain_entry_shape, or
# 0 when the line at 'at' is not an entry line of this code.
char* explain_entry_name
char* explain_entry_shape


int explain_entry_at(char* text, int at, char* code):
	if ((text[at] != '-') || (text[at + 1] != ' ')): return 0
	int start = at + 2
	int n = strlen(code)
	for k in range(n):
		if (text[start + k] != code[k]): return 0
	if (text[start + n] != '-'): return 0
	int i = start + n + 1
	while ((text[i] != 0) && (text[i] != 10) && (text[i] != ':')): i = i + 1
	if ((text[i] != ':') || (text[i + 1] != ' ')): return 0
	int name_end = i
	int shape_start = i + 2
	i = shape_start
	while ((text[i] != 0) && (text[i] != 10)): i = i + 1
	if (explain_entry_name != 0): free(explain_entry_name)
	if (explain_entry_shape != 0): free(explain_entry_shape)
	explain_entry_name = cast(char*, malloc(name_end - start + 1))
	for a in range(name_end - start): explain_entry_name[a] = text[start + a]
	explain_entry_name[name_end - start] = 0
	explain_entry_shape = cast(char*, malloc(i - shape_start + 1))
	for b in range(i - shape_start): explain_entry_shape[b] = text[shape_start + b]
	explain_entry_shape[i - shape_start] = 0
	return i


int explain_next_line(char* text, int at):
	while ((text[at] != 0) && (text[at] != 10)): at = at + 1
	if (text[at] == 10): at = at + 1
	return at


# The entry of 'code' whose shape matches the message most specifically
# (the same rule as diag_code_for), as a fresh name, or 0 when the
# code's file lists none that matches.
char* explain_entry_for(char* code, char* message):
	char* text = explain_code_text(code)
	if ((text == 0) || (message == 0)): return 0
	char* best = 0
	int best_score = -1
	int at = 0
	while (text[at] != 0):
		if (explain_entry_at(text, at, code)):
			int score = 0
			int i = 0
			while (explain_entry_shape[i] != 0):
				if (explain_entry_shape[i] != '@'): score = score + 1
				i = i + 1
			if ((score > best_score) && diag_pattern_match(explain_entry_shape, message)):
				if (best != 0): free(best)
				best = strclone(explain_entry_name)
				best_score = score
		at = explain_next_line(text, at)
	return best


# The repo-relative path of the explanation of a diagnostic with this
# code and message, or 0 when none has been written. The result stays
# valid until the next call. This is diag_explain_hook.
char* explain_path_text


char* explain_path_for(char* code, char* message):
	if (explain_code_text(code) == 0): return 0
	if (explain_path_text != 0): free(explain_path_text)
	char* entry = explain_entry_for(code, message)
	# An entry the code's file lists but nobody has written yet falls
	# back to the code's own file
	if ((entry != 0) && explain_exists(entry)): explain_path_text = explain_relative(entry)
	else: explain_path_text = explain_relative(code)
	if (entry != 0): free(entry)
	return explain_path_text


# 'W0005' for "W0005", "w0005", "5" or "0005": a fresh allocation, with
# the offset just past the number in explain_code_end; 0 when the text
# does not start with a code.
int explain_code_end


char* explain_code_parse(char* text):
	int i = 0
	if ((text[0] == 'W') || (text[0] == 'w')): i = 1
	int digits = 0
	int value = 0
	while ((text[i] >= '0') && (text[i] <= '9') && (digits < 5)):
		value = value * 10 + (text[i] - '0')
		digits = digits + 1
		i = i + 1
	if ((digits == 0) || (digits > 4)): return 0
	explain_code_end = i
	char* code = strclone(c"W0000")
	int place = 4
	while (place >= 1):
		code[place] = '0' + (value % 10)
		value = value / 10
		place = place - 1
	return code


# W0000 is the code of a message that matches no row, so it has no row
# of its own.
char* explain_unclassified_shape():
	return c"(unclassified: the message matches no row of the code table)"


int explain_code_known(char* code):
	if (strcmp(code, c"W0000") == 0): return 1
	for i in range(diag_code_count):
		if (strcmp(diag_code_ids[i], code) == 0): return 1
	return 0


void explain_print_text(char* text):
	int n = strlen(text)
	write(1, text, n)
	if ((n == 0) || (text[n - 1] != 10)): println(c"")


# The fallback for a code with no file: every message shape it covers.
void explain_print_shapes(char* code):
	if (strcmp(code, c"W0000") == 0):
		print(c"# W0000: ")
		println(explain_unclassified_shape())
	for i in range(diag_code_count):
		if (strcmp(diag_code_ids[i], code) == 0):
			print(c"# ")
			print(code)
			print(c": ")
			println(diag_code_patterns[i])
	println(c"")
	print(c"No long explanation has been written for ")
	print(code)
	println(c" yet. '@' in the line above stands for the")
	println(c"parts of the message that vary (names, types, counts).")
	print(c"To add one, write docs/diagnostics/")
	print(code)
	println(c".md (docs/projects/diagnostics_explain.md).")


void explain_error(char* before, char* arg, char* after):
	print2(c"w explain: ")
	print2(before)
	print2(arg)
	println2(after)


int explain_has_space(char* text):
	int i = 0
	while (text[i] != 0):
		if (text[i] == ' '): return 1
		i = i + 1
	return 0


# Explain one argument; 0 when it names no code or entry.
int explain_one(char* arg):
	char* code = explain_code_parse(arg)
	char* entry = 0
	if (code != 0):
		char* rest = arg + explain_code_end
		if ((rest[0] != 0) && (rest[0] != '-')):
			free(code)
			code = 0
		else if (explain_code_known(code) == 0):
			explain_error(c"unknown diagnostic code '", arg, c"' (run 'w explain --list' for every code)")
			free(code)
			return 0
		else if (rest[0] == '-'):
			# An entry name, W0413-use-after-move: the file must exist
			entry = strjoin(code, rest)
			char* entry_text = explain_read(entry)
			free(entry)
			free(code)
			if (entry_text == 0):
				explain_error(c"no entry named '", arg, c"' (run 'w explain --list' for every entry)")
				return 0
			explain_print_text(entry_text)
			free(entry_text)
			return 1
	if (code == 0):
		# Not a code: the text of a message, when it has more than one
		# word. Classified as 'check --json' would.
		if (explain_has_space(arg) == 0):
			explain_error(c"unknown diagnostic code '", arg, c"' (codes look like W0005; run 'w explain --list' for every code)")
			return 0
		char* message = arg
		if (starts_with(message, c"error: ")): message = message + 7
		message = diag_strip_warning_prefix(message)
		code = strclone(diag_code_for(message))
		entry = explain_entry_for(code, message)
	char* text = 0
	if (entry != 0):
		text = explain_read(entry)
		free(entry)
	if (text == 0): text = explain_read(code)
	if (text == 0): explain_print_shapes(code)
	else:
		explain_print_text(text)
		free(text)
	free(code)
	return 1


void explain_list_row(char* name, char* shape):
	print(name)
	print(c"\x09")
	if (explain_exists(name) == 0): print(c"-")
	else:
		char* relative = explain_relative(name)
		print(relative)
		free(relative)
	print(c"\x09")
	println(shape)


# Every code in numeric order, one row per message shape, then the
# per-message entries its file lists: name, file or '-', shape.
void explain_list():
	explain_list_row(c"W0000", explain_unclassified_shape())
	int highest = 0
	for i in range(diag_code_count):
		int number = atoi(diag_code_ids[i] + 1)
		if (number > highest): highest = number
	char* code = strclone(c"W0000")
	for n in range(1, highest + 1):
		int value = n
		int place = 4
		while (place >= 1):
			code[place] = '0' + (value % 10)
			value = value / 10
			place = place - 1
		int rows = 0
		for j in range(diag_code_count):
			if (strcmp(diag_code_ids[j], code) == 0):
				explain_list_row(code, diag_code_patterns[j])
				rows = rows + 1
		char* text = 0
		if (rows > 0): text = explain_read(code)
		if (text != 0):
			int at = 0
			while (text[at] != 0):
				if (explain_entry_at(text, at, code)): explain_list_row(explain_entry_name, explain_entry_shape)
				at = explain_next_line(text, at)
			free(text)
	free(code)


char* explain_usage():
	return c"usage: w explain [--list] <CODE|entry|message>..."


void help_explain():
	println(explain_usage())
	println(c"")
	println(c"Print the explanation of a diagnostic code: what the message means, a")
	println(c"minimal program that produces it, and the fix. The explanations are the")
	println(c"files docs/diagnostics/<CODE>.md, found in the working directory or a")
	println(c"parent, then beside the compiler. A code with no file prints its message")
	println(c"shape from the code table, where '@' stands for the varying parts.")
	println(c"")
	println(c"arguments:")
	println(c"  W0005, w0005, 5       a code, as in the \"code\" field of 'w check --json'")
	println(c"  W0413-use-after-move  one entry of a code that covers several messages")
	println(c"  '<message text>'      a diagnostic's message; the code is looked up")
	println(c"")
	println(c"options:")
	println(c"  --list                print every code and entry: name, file or '-',")
	println(c"                        message shape (tab-separated)")
	println(c"  -h, --help            print this help and exit")
	println(c"")
	println(c"Exit status 1 when an argument names no code or entry.")


int explain_main(int argc, int argv):
	if (argc < 3):
		println2(explain_usage())
		return 1
	if (diag_code_count == 0): diag_code_table()
	for h in range(2, argc):
		char** help_arg = argv + h * __word_size__
		if (arg_is_help(*help_arg)):
			help_explain()
			return 0
	int status = 0
	int printed = 0
	for i in range(2, argc):
		char** arg = argv + i * __word_size__
		if (strcmp(*arg, c"--list") == 0): explain_list()
		else:
			if (printed): println(c"")
			if (explain_one(*arg) == 0): status = 1
			printed = 1
	return status
