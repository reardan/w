# wbuild: binary=unused_result_sweep
# wbuild: target=unused_result_compiler_check tag=tests dep=wv2 dep=unused_result_sweep data=tools/unused_result_baseline.txt
# wbuild: step="bin/unused_result_sweep --baseline=tools/unused_result_baseline.txt w.w"
# wbuild: target=unused_result_sweep_check dep=wv2 dep=unused_result_sweep data=tools/unused_result_baseline.txt
# wbuild: step="git ls-files *.w" stdout_file="bin/unused_result_sweep_files.txt"
# wbuild: step="bin/unused_result_sweep --closure-root=w.w --files-from=bin/unused_result_sweep_files.txt --baseline=tools/unused_result_baseline.txt" timeout=7200000
/*
unused_result_sweep: count the 'unused-result' findings of a set of W
files (docs/projects/unused_result.md, "The sweep").

	bin/unused_result_sweep [options] file.w...
	--files-from=list      also take the file names in list, one per line
	--closure-root=root.w  check root.w once and skip every other file of
	                       its import closure: a compiler-internal file is
	                       checked by compiling w.w in its place, so naming
	                       each of them costs one compile of the compiler
	--baseline=file        fail when a file has more findings than the
	                       baseline allows ('<path> <count>' lines, '#'
	                       comments; a file not listed is allowed none)
	--compiler=path        the compiler to run (default bin/wv2)

Each file is checked as a root with 'check --lint-closure --json
--quiet', so a library file is covered through every program that
imports it, including a file that does not compile on its own. A
finding is counted once however many roots reach it. A root that fails
to compile still contributes the findings printed before its error;
the report says how many roots failed.

The report: findings by directory, the most frequent callees, then one
line per finding. Exit status 1 when the baseline is exceeded.
*/
import lib.lib
import lib.file
import lib.process
import lib.stream
import structures.string
import lib.str


list[char*] sweep_files
set[char*] sweep_skip
char* sweep_compiler
char* sweep_baseline
char* sweep_closure_root
char* sweep_cwd

# One entry per distinct finding, keyed "<file>:<line>:<column>"
set[char*] sweep_seen
list[char*] sweep_hit_files
list[char*] sweep_hit_lines
list[char*] sweep_hit_callees
int sweep_roots
int sweep_failed_roots


void sweep_say(char* a, char* b):
	wstream* out = stdout_writer()
	stream_write_cstr(out, a)
	stream_write_line(out, b)
	stream_flush(out)


# The lines of text, without blank ones.
list[char*] sweep_lines(char* text):
	list[char*] lines = new list[char*]
	int i = 0
	while text[i] != 0:
		int start = i
		while (text[i] != 0) && (text[i] != 10):
			i = i + 1
		int size = i - start
		if text[i] == 10: i = i + 1
		if size > 0:
			char* line = cast(char*, malloc(size + 1))
			strncpy(line, text + start, size)
			line[size] = 0
			lines.push(line)
	return lines


# The text between the first 'open' in line and the next 'close' after
# it, or 0.
char* sweep_between(char* line, char* open, char* close):
	int at = index_of(line, open)
	if at < 0: return 0
	char* start = line + at + strlen(open)
	int end = index_of(start, close)
	if end < 0: return 0
	char* value = cast(char*, malloc(end + 1))
	strncpy(value, start, end)
	value[end] = 0
	return value


# A path below the working directory, as the tree spells it.
char* sweep_relative(char* path):
	int n = strlen(sweep_cwd)
	if starts_with(path, sweep_cwd) && (path[n] == '/'): return path + n + 1
	while starts_with(path, c"./"): path = path + 2
	return path


# One NDJSON record of the compiler: remember an unused-result finding.
void sweep_record(char* line):
	if contains(line, c"[unused-result]") == 0: return
	char* file = sweep_between(line, c"\"file\": \"", c"\"")
	char* number = sweep_between(line, c"\"line\": ", c",")
	char* column = sweep_between(line, c"\"column\": ", c",")
	if (file == 0) || (number == 0) || (column == 0):
		return
	char* callee = sweep_between(line, c"\"message\": \"result of '", c"'")
	if callee == 0: callee = strclone(c"(call through a pointer)")
	string_builder* key = string_new()
	string_append(key, sweep_relative(file))
	string_append(key, c":")
	string_append(key, number)
	string_append(key, c":")
	string_append(key, column)
	if (key.data in sweep_seen) == 0:
		sweep_seen.add(strclone(key.data))
		sweep_hit_files.push(strclone(sweep_relative(file)))
		sweep_hit_lines.push(number)
		sweep_hit_callees.push(callee)
	string_free(key)


void sweep_root(char* path):
	char** argv = strv_new(6)
	strv_set(argv, 0, sweep_compiler)
	strv_set(argv, 1, c"check")
	strv_set(argv, 2, c"--lint-closure")
	strv_set(argv, 3, c"--json")
	strv_set(argv, 4, c"--quiet")
	strv_set(argv, 5, path)
	process_result* result = process_run(sweep_compiler, argv, 0, 0, 600000)
	free(cast(char*, argv))
	sweep_roots = sweep_roots + 1
	if result == 0:
		sweep_failed_roots = sweep_failed_roots + 1
		return
	if result.status != 0: sweep_failed_roots = sweep_failed_roots + 1
	for char* line in sweep_lines(result.stdout_text):
		sweep_record(line)
		free(line)
	process_result_free(result)


# The files 'deps root' lists are covered by checking root alone.
void sweep_skip_closure(char* root):
	char** argv = strv_new(3)
	strv_set(argv, 0, sweep_compiler)
	strv_set(argv, 1, c"deps")
	strv_set(argv, 2, root)
	process_result* result = process_run(sweep_compiler, argv, 0, 0, 600000)
	free(cast(char*, argv))
	if (result == 0) || (result.status != 0):
		sweep_say(c"unused_result_sweep: cannot list the imports of ", root)
		exit(2)
	for char* line in sweep_lines(result.stdout_text): sweep_skip.add(line)
	process_result_free(result)


# The top directory of a path ('lib', 'tests'); '.' for a file at the root.
char* sweep_directory(char* path):
	int slash = index_of(path, c"/")
	if slash < 0: return strclone(c".")
	char* directory = strclone(path)
	directory[slash] = 0
	return directory


# Print the counts of names, largest first, at most limit of them.
void sweep_print_counts(list[char*] names, int limit):
	map[char*, int] counts = new map[char*, int]
	list[char*] order = new list[char*]
	for char* name in names:
		if (name in counts) == 0:
			counts[name] = 0
			order.push(name)
		counts[name] = counts[name] + 1
	int printed = 0
	while (printed < limit) && (order.length > 0):
		int best = 0
		for i in range(order.length):
			if counts[order[i]] > counts[order[best]]: best = i
		string_builder* row = string_new()
		string_append(row, c"  ")
		string_append_int(row, counts[order[best]])
		string_append(row, c"  ")
		sweep_say(row.data, order[best])
		string_free(row)
		order.remove(best)
		printed = printed + 1


# Compare each file's count with the baseline's; returns the number of
# files over their allowance.
int sweep_check_baseline():
	char* text = file_read_text(sweep_baseline)
	if text == 0:
		sweep_say(c"unused_result_sweep: cannot read ", sweep_baseline)
		exit(2)
	map[char*, int] allowed = new map[char*, int]
	for char* line in sweep_lines(text):
		if line[0] != '#':
			int space = index_of(line, c" ")
			if space > 0:
				line[space] = 0
				allowed[line] = atoi(line + space + 1)
	map[char*, int] found = new map[char*, int]
	list[char*] order = new list[char*]
	for char* file in sweep_hit_files:
		if (file in found) == 0:
			found[file] = 0
			order.push(file)
		found[file] = found[file] + 1
	int over = 0
	for char* file in order:
		int limit = 0
		if file in allowed: limit = allowed[file]
		if found[file] > limit:
			string_builder* row = string_new()
			string_append(row, file)
			string_append(row, c": ")
			string_append_int(row, found[file])
			string_append(row, c" finding(s), the baseline allows ")
			string_append_int(row, limit)
			sweep_say(c"unused_result_sweep: ", row.data)
			string_free(row)
			over = over + 1
	return over


int main(int argc, int argv):
	sweep_files = new list[char*]
	sweep_skip = new set[char*]
	sweep_seen = new set[char*]
	sweep_hit_files = new list[char*]
	sweep_hit_lines = new list[char*]
	sweep_hit_callees = new list[char*]
	sweep_compiler = c"bin/wv2"
	sweep_cwd = cast(char*, malloc(4096))
	sweep_cwd[0] = 0
	_ := getcwd(sweep_cwd, 4096)
	for i in range(1, argc):
		char** slot = argv + i * __word_size__
		char* arg = *slot
		if starts_with(arg, c"--files-from="):
			char* text = file_read_text(arg + 13)
			if text == 0:
				sweep_say(c"unused_result_sweep: cannot read ", arg + 13)
				return 2
			for char* line in sweep_lines(text): sweep_files.push(line)
		else if starts_with(arg, c"--closure-root="): sweep_closure_root = arg + 15
		else if starts_with(arg, c"--baseline="): sweep_baseline = arg + 11
		else if starts_with(arg, c"--compiler="): sweep_compiler = arg + 11
		else if starts_with(arg, c"--"):
			sweep_say(c"unused_result_sweep: unknown option ", arg)
			return 2
		else: sweep_files.push(arg)
	if (sweep_files.length == 0) && (sweep_closure_root == 0):
		sweep_say(c"usage: unused_result_sweep [--files-from=list] [--closure-root=root.w]", c"")
		sweep_say(c"       [--baseline=file] [--compiler=path] file.w...", c"")
		return 2
	if sweep_closure_root != 0:
		sweep_skip_closure(sweep_closure_root)
		sweep_root(sweep_closure_root)
	for char* path in sweep_files:
		if (sweep_relative(path) in sweep_skip) == 0:
			sweep_root(path)

	string_builder* head = string_new()
	string_append_int(head, sweep_hit_files.length)
	string_append(head, c" unused-result finding(s) from ")
	string_append_int(head, sweep_roots)
	string_append(head, c" root(s), ")
	string_append_int(head, sweep_failed_roots)
	string_append(head, c" of which did not compile on their own")
	sweep_say(c"unused_result_sweep: ", head.data)
	string_free(head)
	if sweep_hit_files.length > 0:
		list[char*] directories = new list[char*]
		for char* file in sweep_hit_files: directories.push(sweep_directory(file))
		sweep_say(c"by directory:", c"")
		sweep_print_counts(directories, 1000)
		sweep_say(c"most frequent callees:", c"")
		sweep_print_counts(sweep_hit_callees, 20)
		sweep_say(c"findings:", c"")
		for i in range(sweep_hit_files.length):
			string_builder* row = string_new()
			string_append(row, c"  ")
			string_append(row, sweep_hit_files[i])
			string_append(row, c":")
			string_append(row, sweep_hit_lines[i])
			string_append(row, c"  ")
			sweep_say(row.data, sweep_hit_callees[i])
			string_free(row)
	if sweep_baseline != 0:
		if sweep_check_baseline() > 0: return 1
	return 0
