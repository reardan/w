/*
The machinery of bin/wmutate (tools/wmutate.w is the command line;
docs/projects/mutation_testing.md is the manual). Three layers:

  - a scratch tree per mutant: a directory of symlinks to the real
    tree in which only the mutated file, and the directories on the
    way to it, are real. The real tree is never written. bin/ is a
    real, empty directory, so everything a check builds stays inside;
  - commands with the expectation fields of a build-manifest step
    (expect_status, expect_stdout, ...), run in a scratch tree with a
    deadline that kills the whole process group;
  - the two front ends over those: the curated variants file, and the
    operator table of the automatic mode with its token scan.
*/
import lib.lib
import lib.file
import lib.dir
import lib.path
import lib.str
import lib.env
import lib.process
import structures.string
import structures.json
import tools.manifest_source


char* wm_root = 0    # the tree being mutated (absolute)
char* wm_tools = 0   # where bin/wv2 and the other built tools are (absolute)
char* wm_work = 0    # where the scratch trees go (absolute)
int wm_keep = 0      # --keep: leave the scratch trees behind
int wm_verbose = 0   # -v: say which check noticed each variant
int wm_jobs = 2


void wm_out(char* s):
	write(1, s, strlen(s))


void wm_err(char* s):
	write(2, s, strlen(s))


char* wm_cat(char*... parts):
	string_builder* sb = string_new()
	for char* part in parts: string_append(sb, part)
	char* text = sb.data
	free(sb)
	return text


# A usage or setup problem: nothing was measured. Exit status 2, so a
# caller can tell it from "a variant survived" (1).
void wm_die(char* message):
	wm_err(c"wmutate: ")
	wm_err(message)
	wm_err(c"\n")
	exit(2)


char* wm_abspath(char* path):
	if (path_is_absolute(path)): return path_normalize(path)
	char* buf = cast(char*, malloc(4096))
	if (getcwd(buf, 4096) <= 0): wm_die(c"getcwd failed")
	char* joined = path_join(buf, path)
	free(buf)
	return path_normalize(joined)


int wm_list_has(list[char*] items, char* item):
	for char* each in items:
		if (strcmp(each, item) == 0): return 1
	return 0


# text split at newlines; a final line without one counts, an empty
# tail after the last newline does not.
list[char*] wm_lines(char* text):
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


# The first line of text, at most 200 bytes: enough of a compiler or
# test failure to recognise it in a one-line report.
char* wm_first_line(char* text):
	if (text == 0): return c""
	int start = 0
	while ((text[start] == 10) || (text[start] == ' ') || (text[start] == 9)): start = start + 1
	int end = start
	while ((text[end] != 0) && (text[end] != 10) && (end - start < 200)): end = end + 1
	return str_copy_range(text, start, end)


# What a failed command had to say, as ": text" for the end of a
# report line: its first line that mentions an error, else its first
# line that is not the compiler's banner. Empty when it said nothing.
char* wm_said(char* stderr_text, char* stdout_text):
	char* fallback = 0
	for pass in range(2):
		char* text = stderr_text
		if (pass == 1): text = stdout_text
		if (text == 0): continue
		for char* each in wm_lines(text):
			char* line = wm_first_line(each)
			if (line[0] == 0): continue
			if (starts_with(line, c"compiling '") || starts_with(line, c"Compiling in ")): continue
			if (contains(line, c"error") || contains(line, c"Error")): return wm_cat(c": ", line)
			if (fallback == 0): fallback = line
	if (fallback == 0): return c""
	return wm_cat(c": ", fallback)


/* ---- scratch trees ---- */


int wm_is_symlink(char* path):
	char* buf = cast(char*, malloc(4096))
	int n = readlink(path, buf, 4095)
	free(buf)
	return n >= 0


void wm_mkdirs(char* path):
	if (path_exists(path)): return
	char* parent = path_dirname(path)
	if ((strlen(parent) > 0) && (strcmp(parent, path) != 0)): wm_mkdirs(parent)
	mkdir(path, 493)


# One symlink in scratch_dir per entry of real_dir. At the top of the
# tree bin/ (build outputs, and the work directory itself) and .git are
# left out.
void wm_link_entries(char* real_dir, char* scratch_dir, int top):
	list[char*] names = dir_names(real_dir)
	if (names == 0): wm_die(wm_cat(c"cannot list ", real_dir))
	for char* name in names:
		if (top && ((strcmp(name, c"bin") == 0) || (strcmp(name, c".git") == 0))): continue
		if (symlink(path_join(real_dir, name), path_join(scratch_dir, name)) < 0):
			wm_die(wm_cat(c"cannot create a symlink in ", scratch_dir))


# A fresh scratch tree: symlinks to everything at the top of the real
# tree, and an empty bin/.
void wm_scratch_create(char* scratch):
	dir_remove_all(scratch)
	wm_mkdirs(scratch)
	if (path_exists(scratch) == 0): wm_die(wm_cat(c"cannot create ", scratch))
	wm_link_entries(wm_root, scratch, 1)
	mkdir(path_join(scratch, c"bin"), 493)


# Replace the scratch tree's view of rel with a real file holding text.
# Each directory on the way stops being a symlink and becomes a real
# directory of symlinks, so only rel itself differs from the real tree.
void wm_scratch_put(char* scratch, char* rel, char* text):
	list[char*] parts = split(rel, '/')
	char* real = strclone(wm_root)
	char* mine = strclone(scratch)
	for i in range(parts.length - 1):
		real = path_join(real, parts[i])
		mine = path_join(mine, parts[i])
		if (wm_is_symlink(mine)):
			unlink(mine)
			if (mkdir(mine, 493) < 0): wm_die(wm_cat(c"cannot create ", mine))
			wm_link_entries(real, mine, 0)
	mine = path_join(mine, parts[parts.length - 1])
	if (wm_is_symlink(mine) == 0): wm_die(wm_cat(c"scratch tree has no symlink to replace at ", mine))
	unlink(mine)
	if (file_write_text(mine, text) == 0): wm_die(wm_cat(c"cannot write ", mine))


# A built tool of the real tree, visible in the scratch tree's bin/.
# Never replaces something the scratch tree built itself.
void wm_scratch_tool(char* scratch, char* rel):
	if (starts_with(rel, c"bin/") == 0): return
	char* mine = path_join(scratch, rel)
	if (path_exists(mine)): return
	char* real = path_join(wm_tools, rel + 4)
	if (path_exists(real) == 0): return
	symlink(real, mine)


void wm_scratch_remove(char* scratch):
	if (wm_keep == 0): dir_remove_all(scratch)


/* ---- commands ---- */


struct wm_cmd:
	list[char*] argv
	list[char*] env             # NAME=VALUE entries for this command
	int setup                   # 1: must succeed everywhere; 0: a check
	int expect_status           # the status that passes; -1 any nonzero, -2 any signal
	list[char*] expect_stdout
	list[char*] expect_stderr
	list[char*] reject_stdout
	list[char*] reject_stderr
	char* stdin_text
	int timeout_ms              # 0: the caller's default
	char* text                  # as written, for reports


wm_cmd* wm_cmd_new(char* text):
	wm_cmd* c = new wm_cmd()
	c.argv = new list[char*]
	c.env = new list[char*]
	c.setup = 0
	c.expect_status = 0
	c.expect_stdout = new list[char*]
	c.expect_stderr = new list[char*]
	c.reject_stdout = new list[char*]
	c.reject_stderr = new list[char*]
	c.stdin_text = 0
	c.timeout_ms = 0
	c.text = text
	return c


# Words of a command line. Double and single quotes group; inside
# double quotes \" and \\ are the quoted character. There is no shell.
list[char*] wm_split_command(char* line):
	list[char*] words = new list[char*]
	int i = 0
	while (line[i] != 0):
		while ((line[i] == ' ') || (line[i] == 9)): i = i + 1
		if (line[i] == 0): break
		string_builder* word = string_new()
		while ((line[i] != 0) && (line[i] != ' ') && (line[i] != 9)):
			if ((line[i] == '"') || (line[i] == '\'')):
				int quote = line[i]
				i = i + 1
				while ((line[i] != 0) && (line[i] != quote)):
					if ((quote == '"') && (line[i] == '\\') && ((line[i + 1] == '"') || (line[i + 1] == '\\'))): i = i + 1
					string_append_char(word, line[i])
					i = i + 1
				if (line[i] != 0): i = i + 1
			else:
				string_append_char(word, line[i])
				i = i + 1
		words.push(word.data)
		free(word)
	return words


wm_cmd* wm_cmd_from_line(char* line, int setup):
	wm_cmd* c = wm_cmd_new(strclone(line))
	c.argv = wm_split_command(line)
	c.setup = setup
	return c


# What running a command came to.
struct wm_outcome:
	int ok              # it met its expectations
	int timed_out
	int status
	int elapsed_ms
	char* reason        # why not ok (one line)
	char* stdout_text
	char* stderr_text


# The environment of one command. Under 'wcoverage suite' every compiler,
# REPL, shell and debugger process re-executes as the instrumented build
# of the unedited tree (compiler/coverage_exec.w), which would run every
# mutant as the original and report it SURVIVED: an empty value turns
# that redirect off for the commands wmutate starts.
char** wm_env_vector(list[char*] entries, list[char*] more):
	char** env = env_current()
	for char* redirect in split(c"W_COVERAGE_COMPILER W_COVERAGE_REPL W_COVERAGE_WSH W_COVERAGE_WDBG", ' '):
		if (env_get(redirect) != 0): env = env_copy_with(env, redirect, c"")
		char* wide = strjoin(redirect, c"_64")
		if (env_get(wide) != 0): env = env_copy_with(env, wide, c"")
	list[char*] all = new list[char*]
	for char* e in entries: all.push(e)
	if (more != 0):
		for char* e in more: all.push(e)
	for char* entry in all:
		int eq = index_of(entry, c"=")
		if (eq <= 0): continue
		env = env_copy_with(env, str_copy_range(entry, 0, eq), entry + eq + 1)
	return env


char* wm_needle_problem(char* stream, char* text, list[char*] needles, int reject):
	for char* needle in needles:
		int found = contains(text, needle)
		if ((reject == 0) && (found == 0)): return wm_cat(stream, c" lacks '", needle, c"'")
		if (reject && found): return wm_cat(stream, c" contains '", needle, c"'")
	return 0


# Run c in the scratch tree (its working directory) under env plus the
# command's own entries. The child leads a process group; the deadline
# kills the group, so a test's own children die with it.
wm_outcome* wm_cmd_run(char* scratch, wm_cmd* c, list[char*] env, int default_timeout_ms):
	wm_outcome* o = new wm_outcome()
	o.ok = 0
	o.timed_out = 0
	o.status = 0
	o.elapsed_ms = 0
	o.reason = 0
	o.stdout_text = c""
	o.stderr_text = c""
	if (c.argv.length == 0):
		o.reason = c"empty command"
		return o
	char* program = c.argv[0]
	if (index_of(program, c"/") < 0):
		program = process_which(program)
		if (program == 0):
			o.reason = wm_cat(c"no '", c.argv[0], c"' on PATH")
			return o
	else: wm_scratch_tool(scratch, program)
	char** argv = strv_new(c.argv.length)
	for i in range(c.argv.length): strv_set(argv, i, c.argv[i])
	spawn_options* opts = spawn_options_new()
	opts.cwd = scratch
	opts.env = wm_env_vector(env, c.env)
	opts.new_group = 1
	int timeout = c.timeout_ms
	if (timeout <= 0): timeout = default_timeout_ms
	int started = process_monotonic_ms()
	process_result* r = process_run(program, argv, opts, c.stdin_text, timeout)
	o.elapsed_ms = process_monotonic_ms() - started
	free(opts)
	free(cast(void*, argv))
	if (r == 0):
		o.reason = c"could not be spawned"
		return o
	o.status = r.status
	o.stdout_text = r.stdout_text
	o.stderr_text = r.stderr_text
	if (r.status == process_status_timeout):
		o.timed_out = 1
		o.reason = wm_cat(c"timed out after ", itoa(timeout), c" ms")
		return o
	if (r.status < 0):
		o.reason = c"could not be waited on"
		return o
	if (c.expect_status == -1):
		if (r.status == 0): o.reason = c"exited 0, expected a failure"
	else if (c.expect_status == -2):
		if (r.status < 129): o.reason = wm_cat(c"exited ", itoa(r.status), c", expected death by a signal")
	else if (r.status != c.expect_status):
		o.reason = wm_cat(c"exited ", itoa(r.status), c", expected ", itoa(c.expect_status))
	if (o.reason == 0): o.reason = wm_needle_problem(c"stdout", r.stdout_text, c.expect_stdout, 0)
	if (o.reason == 0): o.reason = wm_needle_problem(c"stderr", r.stderr_text, c.expect_stderr, 0)
	if (o.reason == 0): o.reason = wm_needle_problem(c"stdout", r.stdout_text, c.reject_stdout, 1)
	if (o.reason == 0): o.reason = wm_needle_problem(c"stderr", r.stderr_text, c.reject_stderr, 1)
	o.ok = o.reason == 0
	return o


# Build the compiler from the scratch tree's sources into its bin/wv2,
# with the real tree's compiler. 0 on success, else the first line of
# what the build said.
char* wm_build_compiler(char* scratch, int coverage):
	char* line = c"wv2 x64 w.w -o bin/wv2"
	if (coverage): line = c"wv2 --coverage x64 w.w -o bin/wv2"
	wm_cmd* build = wm_cmd_from_line(line, 1)
	build.argv[0] = path_join(wm_tools, c"wv2")
	wm_outcome* o = wm_cmd_run(scratch, build, new list[char*], 600000)
	if (o.ok): return 0
	return wm_cat(o.reason, wm_said(o.stderr_text, o.stdout_text))


/* ---- the worker pool ---- */


type wm_job = fn(int) -> char*
type wm_done = fn(int, char*) -> int


/* Run job(0) .. job(count - 1), at most wm_jobs at a time, each in a
forked child whose result text comes back through a file in the work
directory. done(i, text) is called in index order as soon as every
earlier job has finished, so reports stream and still come out in a
fixed order. A child that dies without a result reports "CRASH". */
void wm_pool(int count, wm_job* job, wm_done* done):
	char* dir = path_join(wm_work, c"results")
	dir_remove_all(dir)
	wm_mkdirs(dir)
	list[char*] results = new list[char*]
	for i in range(count): results.push(0)
	map[int, int] active = new map[int, int]
	int next = 0
	int running = 0
	int reported = 0
	while ((next < count) || (running > 0)):
		while ((next < count) && (running < wm_jobs)):
			int pid = fork()
			if (pid < 0): wm_die(c"cannot fork a worker")
			if (pid == 0):
				char* text = job(next)
				file_write_text(path_join(dir, itoa(next)), text)
				exit(0)
			active[pid] = next
			next = next + 1
			running = running + 1
		int status = 0
		int reaped = wait4(0 - 1, &status, 0, 0)
		if (reaped == 0 - 4): continue
		if (reaped <= 0): wm_die(c"cannot wait for a worker")
		int index = active.get(reaped, 0 - 1)
		if (index < 0): continue
		running = running - 1
		char* text = file_read_text(path_join(dir, itoa(index)))
		if (text == 0): text = c"CRASH\nthe worker died without a result"
		results[index] = text
		while ((reported < count) && (results[reported] != 0)):
			done(reported, results[reported])
			reported = reported + 1
	dir_remove_all(dir)


char* wm_result(char* status, char* detail):
	return wm_cat(status, c"\n", detail)


char* wm_result_status(char* text):
	int nl = index_of(text, c"\n")
	if (nl < 0): return text
	return str_copy_range(text, 0, nl)


char* wm_result_detail(char* text):
	int nl = index_of(text, c"\n")
	if (nl < 0): return c""
	return text + nl + 1


/* ---- curated variants ---- */


struct wm_edit:
	char* file
	char* find
	char* replace
	int has_find
	int has_replace


struct wm_variant:
	char* name
	int line                    # where it starts in the variants file
	char* rule                  # one line: what the edit removes
	list[wm_edit*] edits
	int build_compiler          # build: compiler
	int build_failure_kills     # build_failure: killed
	list[char*] tools           # bin/<name> entries to link from the real tree
	list[char*] env
	int timeout_ms
	list[wm_cmd*] commands
	string_builder* signature   # tools, env and commands as written: the baseline key
	char* problem               # set when the variant cannot run (drift, bad edit)
	list[char*] files           # the edited files' mutated texts, parallel
	list[char*] texts


char* wm_variants_path = 0


void wm_parse_die(int line, char* message):
	wm_die(wm_cat(wm_variants_path, c":", itoa(line), c": ", message))


# "key: value" -> value, with the one space after the colon dropped.
# 0 when the line does not start with key and a colon.
char* wm_key_value(char* line, char* key):
	int n = strlen(key)
	if (starts_with(line, key) == 0): return 0
	if (line[n] != ':'): return 0
	if (line[n + 1] == ' '): return line + n + 2
	return line + n + 1


/* The variants file. A variant is a "variant NAME" line followed by
"key: value" lines; blank lines and lines starting with '#' are
skipped. Keys:

	rule: TEXT            what the edit removes (shown by --list)
	file: PATH            starts an edit; relative to the tree
	find: TEXT            text that must occur exactly once in the file
	replace: TEXT         what it becomes (may be empty)
	build: compiler       build the mutated compiler into bin/wv2 first
	build_failure: killed a compiler that no longer builds is the kill
	tool: bin/NAME        a built tool the commands need besides bin/wv2
	env: NAME=VALUE       for every command
	timeout: MS           per command (default 300000)
	setup: COMMAND        must succeed on both trees
	check: COMMAND        must pass on the real tree and fail on the edit
	expect_status: N, expect_fail, expect_signal,
	expect_stdout: TEXT, expect_stderr: TEXT,
	reject_stdout: TEXT, reject_stderr: TEXT
	                      what "pass" means for the command above them
	                      (default: exit status 0)

find and replace take the rest of their line. For text with leading
whitespace or several lines, leave the value empty and write the lines
below it, each after a '|':

	find:
	|	if (a):
	|		b()
*/
list[wm_variant*] wm_parse_variants(char* path):
	wm_variants_path = path
	char* text = file_read_text(path)
	if (text == 0): wm_die(wm_cat(c"cannot read ", path))
	list[wm_variant*] variants = new list[wm_variant*]
	wm_variant* v = 0
	wm_edit* edit = 0
	wm_cmd* cmd = 0
	int block = 0          # 1 find, 2 replace: '|' lines continue it
	int block_lines = 0
	int number = 0
	for char* line in wm_lines(text):
		number = number + 1
		int length = strlen(line)
		if ((length > 0) && (line[length - 1] == 13)): line[length - 1] = 0
		if (line[0] == '|'):
			if ((block == 0) || (edit == 0)): wm_parse_die(number, c"a '|' line must follow an empty 'find:' or 'replace:'")
			char* old = edit.find
			if (block == 2): old = edit.replace
			char* joined = strclone(line + 1)
			if (block_lines > 0): joined = wm_cat(old, c"\n", line + 1)
			if (block == 1): edit.find = joined
			else: edit.replace = joined
			block_lines = block_lines + 1
			continue
		block = 0
		if ((line[0] == 0) || (line[0] == '#')): continue
		if (starts_with(line, c"variant ")):
			v = new wm_variant()
			v.name = strip(line + 8)
			v.line = number
			v.rule = c""
			v.edits = new list[wm_edit*]
			v.build_compiler = 0
			v.build_failure_kills = 0
			v.tools = new list[char*]
			v.env = new list[char*]
			v.timeout_ms = 300000
			v.commands = new list[wm_cmd*]
			v.signature = string_new()
			v.problem = 0
			v.files = new list[char*]
			v.texts = new list[char*]
			if (v.name[0] == 0): wm_parse_die(number, c"a variant needs a name")
			for i in range(strlen(v.name)):
				int ch = v.name[i]
				if ((isalnum(ch) == 0) && (ch != '_') && (ch != '-') && (ch != '.')): wm_parse_die(number, c"a variant name is letters, digits, '_', '-' and '.'")
			for wm_variant* other in variants:
				if (strcmp(other.name, v.name) == 0): wm_parse_die(number, wm_cat(c"variant '", v.name, c"' is defined twice"))
			variants.push(v)
			edit = 0
			cmd = 0
			continue
		if (v == 0): wm_parse_die(number, c"expected 'variant NAME'")
		char* value = wm_key_value(line, c"rule")
		if (value != 0):
			v.rule = value
			continue
		value = wm_key_value(line, c"file")
		if (value != 0):
			edit = new wm_edit()
			edit.file = strip(value)
			edit.find = c""
			edit.replace = c""
			edit.has_find = 0
			edit.has_replace = 0
			v.edits.push(edit)
			continue
		value = wm_key_value(line, c"find")
		if (value != 0):
			if ((edit == 0) || edit.has_find): wm_parse_die(number, c"'find:' needs its own 'file:' line before it")
			edit.find = value
			edit.has_find = 1
			if (value[0] == 0):
				block = 1
				block_lines = 0
			continue
		value = wm_key_value(line, c"replace")
		if (value != 0):
			if ((edit == 0) || (edit.has_find == 0) || edit.has_replace): wm_parse_die(number, c"'replace:' must follow a 'find:'")
			edit.replace = value
			edit.has_replace = 1
			if (value[0] == 0):
				block = 2
				block_lines = 0
			continue
		value = wm_key_value(line, c"build")
		if (value != 0):
			if (strcmp(strip(value), c"compiler") != 0): wm_parse_die(number, c"'build:' takes 'compiler'")
			v.build_compiler = 1
			continue
		value = wm_key_value(line, c"build_failure")
		if (value != 0):
			if (strcmp(strip(value), c"killed") != 0): wm_parse_die(number, c"'build_failure:' takes 'killed'")
			v.build_failure_kills = 1
			continue
		# Everything below is part of what the baseline run repeats.
		string_append(v.signature, line)
		string_append(v.signature, c"\n")
		value = wm_key_value(line, c"tool")
		if (value != 0):
			if (starts_with(strip(value), c"bin/") == 0): wm_parse_die(number, c"'tool:' names a file under bin/")
			v.tools.push(strip(value))
			continue
		value = wm_key_value(line, c"env")
		if (value != 0):
			if (index_of(value, c"=") <= 0): wm_parse_die(number, c"'env:' takes NAME=VALUE")
			v.env.push(value)
			continue
		value = wm_key_value(line, c"timeout")
		if (value != 0):
			v.timeout_ms = atoi(strip(value))
			if (v.timeout_ms <= 0): wm_parse_die(number, c"'timeout:' takes milliseconds")
			continue
		value = wm_key_value(line, c"setup")
		if (value == 0): value = wm_key_value(line, c"check")
		if (value != 0):
			cmd = wm_cmd_from_line(value, starts_with(line, c"setup"))
			if (cmd.argv.length == 0): wm_parse_die(number, c"an empty command")
			v.commands.push(cmd)
			continue
		if (cmd == 0): wm_parse_die(number, wm_cat(c"unknown line: ", line))
		if (strcmp(strip(line), c"expect_fail") == 0):
			cmd.expect_status = 0 - 1
			continue
		if (strcmp(strip(line), c"expect_signal") == 0):
			cmd.expect_status = 0 - 2
			continue
		value = wm_key_value(line, c"expect_status")
		if (value != 0):
			cmd.expect_status = atoi(strip(value))
			continue
		value = wm_key_value(line, c"expect_stdout")
		if (value != 0):
			cmd.expect_stdout.push(value)
			continue
		value = wm_key_value(line, c"expect_stderr")
		if (value != 0):
			cmd.expect_stderr.push(value)
			continue
		value = wm_key_value(line, c"reject_stdout")
		if (value != 0):
			cmd.reject_stdout.push(value)
			continue
		value = wm_key_value(line, c"reject_stderr")
		if (value != 0):
			cmd.reject_stderr.push(value)
			continue
		wm_parse_die(number, wm_cat(c"unknown line: ", line))
	for wm_variant* each in variants:
		if (each.edits.length == 0): wm_parse_die(each.line, wm_cat(c"variant '", each.name, c"' has no 'file:' edit"))
		for wm_edit* e in each.edits:
			if ((e.has_find == 0) || (e.has_replace == 0) || (e.find[0] == 0)): wm_parse_die(each.line, wm_cat(c"variant '", each.name, c"': every 'file:' needs a non-empty 'find:' and a 'replace:'"))
			if (strcmp(e.find, e.replace) == 0): wm_parse_die(each.line, wm_cat(c"variant '", each.name, c"': 'replace:' equals 'find:'"))
		int checks = 0
		for wm_cmd* c in each.commands:
			if (c.setup == 0): checks = checks + 1
		if ((checks == 0) && (each.build_failure_kills == 0)): wm_parse_die(each.line, wm_cat(c"variant '", each.name, c"' has no 'check:'"))
	return variants


# Apply the variant's edits to the real tree's text, in memory. An edit
# whose text is not there exactly once sets v.problem: the code moved,
# and the variant has to follow it rather than be skipped.
void wm_variant_prepare(wm_variant* v):
	for wm_edit* e in v.edits:
		int slot = 0 - 1
		for i in range(v.files.length):
			if (strcmp(v.files[i], e.file) == 0): slot = i
		char* text = 0
		if (slot >= 0): text = v.texts[slot]
		else: text = file_read_text(path_join(wm_root, e.file))
		if (text == 0):
			v.problem = wm_cat(c"cannot read ", e.file, c": update the variant")
			return
		int times = count(text, e.find)
		if (times != 1):
			v.problem = wm_cat(c"the 'find:' text occurs ", itoa(times), c" times in ", e.file, c", expected exactly once: the code changed, update the variant")
			return
		int at = index_of(text, e.find)
		char* mutated = wm_cat(str_copy_range(text, 0, at), e.replace, text + at + strlen(e.find))
		if (slot >= 0): v.texts[slot] = mutated
		else:
			v.files.push(e.file)
			v.texts.push(mutated)


# The scratch tree's bin/wv2 and the variant's tools, from the real tree.
void wm_link_tools(char* scratch, list[char*] tools, int with_compiler):
	if (with_compiler): wm_scratch_tool(scratch, c"bin/wv2")
	for char* tool in tools:
		if (path_exists(path_join(wm_tools, tool + 4)) == 0): wm_die(wm_cat(tool, c" is not built in ", wm_tools))
		wm_scratch_tool(scratch, tool)


# The variant's commands on an unedited scratch tree: each must pass,
# or a later "the check failed" would say nothing about the edit.
char* wm_run_baseline(wm_variant* v, char* scratch):
	wm_scratch_create(scratch)
	wm_link_tools(scratch, v.tools, 1)
	for wm_cmd* c in v.commands:
		wm_outcome* o = wm_cmd_run(scratch, c, v.env, v.timeout_ms)
		if (o.ok == 0):
			return wm_result(c"BASE_FAIL", wm_cat(c"on the unedited tree '", c.text, c"' ", o.reason, wm_said(o.stderr_text, o.stdout_text)))
	wm_scratch_remove(scratch)
	return wm_result(c"BASE_OK", c"")


char* wm_run_variant(wm_variant* v, char* scratch):
	wm_scratch_create(scratch)
	for i in range(v.files.length): wm_scratch_put(scratch, v.files[i], v.texts[i])
	wm_link_tools(scratch, v.tools, v.build_compiler == 0)
	if (v.build_compiler):
		char* failed = wm_build_compiler(scratch, 0)
		if (failed != 0):
			if (v.build_failure_kills):
				wm_scratch_remove(scratch)
				return wm_result(c"KILLED", c"by the build: the edited compiler does not build")
			return wm_result(c"ERROR", wm_cat(c"the edited compiler does not build (", failed, c")"))
	int checks = 0
	for wm_cmd* c in v.commands:
		wm_outcome* o = wm_cmd_run(scratch, c, v.env, v.timeout_ms)
		if (o.timed_out): return wm_result(c"ERROR", wm_cat(c"'", c.text, c"' ", o.reason))
		if (o.ok == 0):
			if (c.setup):
				return wm_result(c"ERROR", wm_cat(c"setup '", c.text, c"' ", o.reason, c" on the edited tree", wm_said(o.stderr_text, o.stdout_text)))
			wm_scratch_remove(scratch)
			return wm_result(c"KILLED", wm_cat(c"by '", c.text, c"': ", o.reason))
		if (c.setup == 0): checks = checks + 1
	wm_scratch_remove(scratch)
	return wm_result(c"SURVIVED", wm_cat(c"all ", itoa(checks), c" checks still pass with the edit in ", v.files[0]))


# The curated run's jobs: the distinct baselines first, then one job
# per variant that can run.
list[wm_variant*] wm_curated_variants
list[int] wm_curated_baselines    # job -> the variant whose commands it runs
list[int] wm_curated_base_of      # variant -> its baseline job, or -1
list[char*] wm_curated_results
int wm_curated_no_baseline = 0


char* wm_curated_job(int job):
	if (job < wm_curated_baselines.length):
		return wm_run_baseline(wm_curated_variants[wm_curated_baselines[job]], path_join(wm_work, wm_cat(c"base_", itoa(job))))
	wm_variant* v = wm_curated_variants[job - wm_curated_baselines.length]
	if (v.problem != 0): return wm_result(c"ERROR", v.problem)
	return wm_run_variant(v, path_join(wm_work, wm_cat(c"v_", v.name)))


int wm_curated_killed = 0
int wm_curated_survived = 0
int wm_curated_errors = 0


int wm_curated_done(int job, char* text):
	wm_curated_results.push(text)
	if (job < wm_curated_baselines.length): return 0
	int index = job - wm_curated_baselines.length
	wm_variant* v = wm_curated_variants[index]
	char* status = wm_result_status(text)
	char* detail = wm_result_detail(text)
	if (strcmp(status, c"CRASH") == 0): status = c"ERROR"
	int base = wm_curated_base_of[index]
	if ((base >= 0) && (v.problem == 0)):
		char* base_text = wm_curated_results[base]
		if (strcmp(wm_result_status(base_text), c"BASE_OK") != 0):
			# Whatever the edited tree did, the check proves nothing.
			status = c"ERROR"
			detail = wm_result_detail(base_text)
	wm_out(status)
	wm_out(c" ")
	wm_out(v.name)
	if (strcmp(status, c"KILLED") == 0):
		wm_curated_killed = wm_curated_killed + 1
		if (wm_verbose):
			wm_out(c" ")
			wm_out(detail)
	else:
		if (strcmp(status, c"SURVIVED") == 0): wm_curated_survived = wm_curated_survived + 1
		else: wm_curated_errors = wm_curated_errors + 1
		wm_out(c": ")
		wm_out(detail)
	wm_out(c"\n")
	return 0


# Run the variants (already filtered); the exit status.
int wm_curated_run(list[wm_variant*] variants):
	wm_curated_variants = variants
	wm_curated_baselines = new list[int]
	wm_curated_base_of = new list[int]
	wm_curated_results = new list[char*]
	list[char*] signatures = new list[char*]
	for i in range(variants.length):
		wm_variant* v = variants[i]
		wm_variant_prepare(v)
		int base = 0 - 1
		if ((v.problem == 0) && (wm_curated_no_baseline == 0)):
			for k in range(signatures.length):
				if (strcmp(signatures[k], v.signature.data) == 0): base = k
			if (base < 0):
				base = signatures.length
				signatures.push(v.signature.data)
				wm_curated_baselines.push(i)
		wm_curated_base_of.push(base)
	int started = process_monotonic_ms()
	wm_pool(wm_curated_baselines.length + variants.length, wm_curated_job, wm_curated_done)
	int elapsed = process_monotonic_ms() - started
	wm_out(wm_cat(c"wmutate: ", itoa(variants.length), c" variants: ", itoa(wm_curated_killed), c" killed, ", itoa(wm_curated_survived), c" survived, ", itoa(wm_curated_errors), c" errors\n"))
	wm_err(wm_cat(c"wmutate: ", itoa(elapsed / 1000), c" s, ", itoa(wm_curated_baselines.length), c" baseline runs, -j ", itoa(wm_jobs), c"\n"))
	if (wm_curated_survived + wm_curated_errors > 0): return 1
	return 0


/* ---- the automatic mode: operator table ---- */


# 1 for each byte of text that is code, 0 inside a comment, a string or
# a character literal (quotes included).
char* wm_code_mask(char* text):
	int n = strlen(text)
	char* mask = cast(char*, malloc(n + 1))
	int i = 0
	while (i < n):
		int c = text[i]
		if ((c == '/') && (text[i + 1] == '*')):
			while ((i < n) && ((text[i] != '*') || (text[i + 1] != '/'))):
				mask[i] = 0
				i = i + 1
			if (i < n):
				mask[i] = 0
				mask[i + 1] = 0
				i = i + 2
		else if (c == '#'):
			while ((i < n) && (text[i] != 10)):
				mask[i] = 0
				i = i + 1
		else if ((c == '"') || (c == '\'')):
			mask[i] = 0
			i = i + 1
			while ((i < n) && (text[i] != c) && (text[i] != 10)):
				if ((text[i] == '\\') && (i + 1 < n) && (text[i + 1] != 10)):
					mask[i] = 0
					i = i + 1
				mask[i] = 0
				i = i + 1
			if ((i < n) && (text[i] == c)):
				mask[i] = 0
				i = i + 1
		else:
			mask[i] = 1
			i = i + 1
	mask[n] = 0
	return mask


# One possible edit: bytes [start, start + length) of the file become
# replacement.
struct wm_site:
	int line            # 1-based
	int start
	int length
	char* replacement
	char* op


int wm_word_char(int c):
	return isalnum(c) || (c == '_')


# The operators a run may use; 0 = all of them.
list[char*] wm_ops


void wm_site_add(list[wm_site*] sites, int line, int start, int length, char* replacement, char* op):
	if ((wm_ops != 0) && (wm_list_has(wm_ops, op) == 0)): return
	wm_site* s = new wm_site()
	s.line = line
	s.start = start
	s.length = length
	s.replacement = replacement
	s.op = op
	sites.push(s)


# Is the word ending just before text[end] one that starts an operand,
# so a following + or - is a sign and not an operator?
int wm_prefix_keyword(char* text, int end):
	int start = end
	while ((start > 0) && wm_word_char(text[start - 1])): start = start - 1
	char* word = str_copy_range(text, start, end)
	int hit = 0
	for char* each in split(c"return in if elif while case yield and or not", ' '):
		if (strcmp(each, word) == 0): hit = 1
	free(word)
	return hit


# The function that owns the line starting at byte at returns a plain
# integer: its header, the nearest line above that starts in column 0
# with code and has a '(', reads "<scalar type> name(".
int wm_scalar_function(char* text, char* mask, int at):
	int i = at
	while (i > 0):
		int line_start = i
		while ((line_start > 0) && (text[line_start - 1] != 10)): line_start = line_start - 1
		int c = text[line_start]
		if (mask[line_start] && (c != ' ') && (c != 9) && (c != 10) && (c != 0)):
			int paren = line_start
			while ((text[paren] != 0) && (text[paren] != 10) && (text[paren] != '(')): paren = paren + 1
			if (text[paren] == '('):
				list[char*] words = split(strip(str_copy_range(text, line_start, paren)), ' ')
				if (words.length != 2): return 0
				for char* each in split(c"int char bool int8 int16 int32 int64 uint uint8 uint16 uint32 uint64", ' '):
					if (strcmp(each, words[0]) == 0): return 1
				return 0
		if (line_start == 0): return 0
		i = line_start - 1
	return 0


# The first code word of the line starting at byte at, and its indent.
char* wm_line_head(char* text, char* mask, int at, int* indent):
	int i = at
	while ((text[i] == ' ') || (text[i] == 9)): i = i + 1
	*indent = i - at
	int end = i
	while (mask[end] && wm_word_char(text[end])): end = end + 1
	return str_copy_range(text, i, end)


/* Every edit the operator table offers on one line (bytes [ls, le) of
text, le at its newline). The table:

	eq       ==  <->  !=
	rel      <   <->  <=      >  <->  >=
	logic    &&  <->  ||
	arith    +   <->  -       (between operands only)
	literal  0   <->  1       (a whole integer literal)
	return   return EXPR  ->  return 0    (functions returning a scalar)
	guard    if (COND): return/continue/break/call(...)
	         ->  if (0): ...  (a one-line guard with no elif/else)

Only code is touched: mask rules out comments, strings and character
literals. */
void wm_line_sites(char* text, char* mask, int ls, int le, int line, list[wm_site*] sites):
	int i = ls
	while (i < le):
		if (mask[i] == 0):
			i = i + 1
			continue
		int c = text[i]
		int next = 0
		if ((i + 1 < le) && mask[i + 1]): next = text[i + 1]
		int after = 0
		if ((i + 2 < le) && mask[i + 2]): after = text[i + 2]
		int prev = 0
		if ((i > ls) && mask[i - 1]): prev = text[i - 1]
		if ((c == '=') && (next == '=')):
			if ((prev != '=') && (prev != '!') && (prev != '<') && (prev != '>') && (after != '=')): wm_site_add(sites, line, i, 2, c"!=", c"eq")
			i = i + 2
			continue
		if ((c == '!') && (next == '=')):
			if (after != '='): wm_site_add(sites, line, i, 2, c"==", c"eq")
			i = i + 2
			continue
		if ((c == '<') && (next == '=')):
			if ((prev != '<') && (after != '=')): wm_site_add(sites, line, i, 2, c"<", c"rel")
			i = i + 2
			continue
		if ((c == '>') && (next == '=')):
			if ((prev != '>') && (prev != '-') && (prev != '=') && (after != '=')): wm_site_add(sites, line, i, 2, c">", c"rel")
			i = i + 2
			continue
		if ((c == '&') && (next == '&')):
			wm_site_add(sites, line, i, 2, c"||", c"logic")
			i = i + 2
			continue
		if ((c == '|') && (next == '|')):
			wm_site_add(sites, line, i, 2, c"&&", c"logic")
			i = i + 2
			continue
		if ((c == '<') && (prev != '<') && (next != '<') && (next != '-')):
			wm_site_add(sites, line, i, 1, c"<=", c"rel")
		if ((c == '>') && (prev != '>') && (prev != '-') && (prev != '=') && (next != '>')):
			wm_site_add(sites, line, i, 1, c">=", c"rel")
		if (((c == '+') || (c == '-')) && (prev != c) && (next != c) && (next != '=') && (next != '>')):
			int before = i - 1
			while ((before >= ls) && ((text[before] == ' ') || (text[before] == 9))): before = before - 1
			int operand = 0
			if ((before >= ls) && mask[before]):
				int b = text[before]
				operand = wm_word_char(b) || (b == ')') || (b == ']')
				if (operand && wm_word_char(b) && wm_prefix_keyword(text, before + 1)): operand = 0
				# 1e-5: the sign of an exponent.
				if (operand && ((b == 'e') || (b == 'E')) && (before > ls) && isdigit(text[before - 1]) && (before + 1 == i)): operand = 0
			if (operand):
				if (c == '+'): wm_site_add(sites, line, i, 1, c"-", c"arith")
				else: wm_site_add(sites, line, i, 1, c"+", c"arith")
		if (((c == '0') || (c == '1')) && (wm_word_char(prev) == 0) && (prev != '.') && (wm_word_char(next) == 0) && (next != '.')):
			if (c == '0'): wm_site_add(sites, line, i, 1, c"1", c"literal")
			else: wm_site_add(sites, line, i, 1, c"0", c"literal")
		if ((c == 'r') && (wm_word_char(prev) == 0) && starts_with(text + i, c"return ") && mask[i + 6]):
			int from = i + 7
			int to = le
			while ((to > from) && ((mask[to - 1] == 0) || (text[to - 1] == ' ') || (text[to - 1] == 9))):
				# A string at the end of the expression is part of it;
				# only a trailing comment and blanks are not.
				if ((mask[to - 1] == 0) && (text[to - 1] == '"')): break
				to = to - 1
			# "return 0" has nothing to change, and "return 1" is the
			# literal operator's.
			if ((to > from) && ((to - from != 1) || ((text[from] != '0') && (text[from] != '1'))) && wm_scalar_function(text, mask, ls)):
				wm_site_add(sites, line, from, to - from, c"0", c"return")
		i = i + 1
	# The one-line guard.
	int indent = 0
	char* head = wm_line_head(text, mask, ls, &indent)
	if (strcmp(head, c"if") != 0): return
	int cond = ls + indent + 2
	while ((cond < le) && (text[cond] == ' ')): cond = cond + 1
	int depth = 0
	int colon = cond
	while (colon < le):
		if (mask[colon]):
			if ((text[colon] == '(') || (text[colon] == '[')): depth = depth + 1
			if ((text[colon] == ')') || (text[colon] == ']')): depth = depth - 1
			if ((text[colon] == ':') && (depth == 0)): break
		colon = colon + 1
	if ((colon >= le) || (colon == cond)): return
	int body = colon + 1
	while ((body < le) && (text[body] == ' ')): body = body + 1
	if ((body >= le) || (mask[body] == 0)): return
	int word_end = body
	while ((word_end < le) && wm_word_char(text[word_end])): word_end = word_end + 1
	char* word = str_copy_range(text, body, word_end)
	int simple = (strcmp(word, c"return") == 0) || (strcmp(word, c"continue") == 0) || (strcmp(word, c"break") == 0)
	if ((simple == 0) && (word_end > body) && (word_end < le) && (text[word_end] == '(')): simple = 1
	if (simple == 0): return
	# An elif or else on the next line would lose its if.
	int follow = le
	while (text[follow] == 10):
		int next_indent = 0
		char* next_head = wm_line_head(text, mask, follow + 1, &next_indent)
		if (next_head[0] != 0):
			if ((next_indent == indent) && ((strcmp(next_head, c"elif") == 0) || (strcmp(next_head, c"else") == 0))): return
			break
		follow = follow + 1
		while ((text[follow] != 0) && (text[follow] != 10)): follow = follow + 1
	if ((colon - cond == 3) && starts_with(text + cond, c"(0)")): return
	wm_site_add(sites, line, cond, colon - cond, c"(0)", c"guard")


# Every site in text, in file order.
list[wm_site*] wm_file_sites(char* text):
	list[wm_site*] sites = new list[wm_site*]
	char* mask = wm_code_mask(text)
	int ls = 0
	int line = 1
	while (text[ls] != 0):
		int le = ls
		while ((text[le] != 0) && (text[le] != 10)): le = le + 1
		wm_line_sites(text, mask, ls, le, line, sites)
		if (text[le] == 0): break
		ls = le + 1
		line = line + 1
	free(mask)
	return sites


char* wm_apply_site(char* text, wm_site* s):
	return wm_cat(str_copy_range(text, 0, s.start), s.replacement, text + s.start + s.length)


# Line number line of text, without its newline.
char* wm_line_text(char* text, int line):
	int i = 0
	int at = 1
	while ((text[i] != 0) && (at < line)):
		if (text[i] == 10): at = at + 1
		i = i + 1
	int end = i
	while ((text[end] != 0) && (text[end] != 10)): end = end + 1
	return str_copy_range(text, i, end)


/* A small generator with the same sequence on every host and word
size: every intermediate stays below 2^62, so nothing depends on how a
product wraps. The state is a 31-bit linear congruence; the output is
mixed, because that kind of state has weak low bits. */
int wm_rng_state = 1


void wm_rng_seed(int seed):
	wm_rng_state = (seed ^ 0x2545f491) & 0x7fffffff
	if (wm_rng_state == 0): wm_rng_state = 1


int wm_rng_below(int n):
	wm_rng_state = (wm_rng_state * 1103515245 + 12345) & 0x7fffffff
	int x = wm_rng_state
	x = x ^ (x >> 15)
	x = (x * 0x2c1b3c6d) & 0x7fffffff
	x = x ^ (x >> 12)
	x = (x * 0x297a2d39) & 0x7fffffff
	x = x ^ (x >> 15)
	return x % n


# 'wmutate sites': every edit the table offers in the file, one line
# each. The automatic mode picks among these.
void wm_print_sites(char* file):
	char* text = file_read_text(path_join(wm_root, file))
	if (text == 0): wm_die(wm_cat(c"cannot read ", file))
	for wm_site* s in wm_file_sites(text):
		wm_out(wm_cat(file, c":", itoa(s.line), c" [", s.op, c"] ", strip(wm_line_text(text, s.line)), c"  ->  ", strip(wm_line_text(wm_apply_site(text, s), s.line)), c"\n"))


/* ---- the automatic mode: the run ---- */


struct wm_mutant:
	char* file
	wm_site* site
	char* before        # the line as it is
	char* after         # the line with the edit
	char* mutated       # the whole file with the edit


list[char*] wm_auto_files          # relative paths, in the order given
list[wm_cmd*] wm_auto_commands
list[char*] wm_auto_env
int wm_auto_build_compiler = 0
int wm_auto_timeout_ms = 0         # --timeout; 0: from the baseline
list[int] wm_auto_timeouts         # per command, measured
list[wm_mutant*] wm_auto_mutants
list[char*] wm_auto_results


# "path:line" keys of every line some baseline command executed.
map[char*, int] wm_lcov_covered(char* lcov):
	map[char*, int] covered = new map[char*, int]
	char* file = c""
	for char* line in wm_lines(lcov):
		if (starts_with(line, c"SF:")): file = strclone(line + 3)
		else if (starts_with(line, c"DA:")):
			int comma = index_of(line, c",")
			if (comma < 0): continue
			if (atoi(line + comma + 1) <= 0): continue
			covered[wm_cat(file, c":", str_copy_range(line, 3, comma))] = 1
	return covered


# Is c a compile that --coverage can instrument: "bin/wv2 ... -o OUT",
# not one of the compiler's subcommands? Returns OUT or 0.
char* wm_compile_output(wm_cmd* c):
	if ((c.argv.length < 4) || (strcmp(c.argv[0], c"bin/wv2") != 0)): return 0
	for char* sub in split(c"check deps symbols explain", ' '):
		if (strcmp(c.argv[1], sub) == 0): return 0
	for i in range(c.argv.length - 1):
		if (strcmp(c.argv[i], c"-o") == 0): return c.argv[i + 1]
	return 0


# The baseline: every command on an unedited scratch tree, with
# coverage on when lcov_out is wanted. Any failure ends the run: a
# check that fails without an edit cannot notice one. Records each
# command's timeout, and returns the lcov text (0 when not wanted).
char* wm_auto_baseline(int want_coverage):
	char* scratch = path_join(wm_work, c"base")
	wm_scratch_create(scratch)
	list[char*] env = new list[char*]
	for char* e in wm_auto_env: env.push(e)
	list[char*] maps = new list[char*]    # instrumented binaries, scratch-relative
	if (wm_auto_build_compiler):
		wm_err(c"wmutate: building the baseline compiler\n")
		char* failed = wm_build_compiler(scratch, want_coverage)
		if (failed != 0): wm_die(wm_cat(c"the unedited compiler does not build: ", failed))
		if (want_coverage):
			# Every compiler process, however deep, appends to one dump.
			env.push(wm_cat(c"W_PROFILE_OUT=", path_join(scratch, c"bin/wv2.raw")))
			maps.push(c"bin/wv2")
	else: wm_scratch_tool(scratch, c"bin/wv2")
	wm_auto_timeouts = new list[int]
	for wm_cmd* c in wm_auto_commands:
		wm_cmd* run = c
		char* output = wm_compile_output(c)
		int instrument = want_coverage && (wm_auto_build_compiler == 0) && (output != 0)
		if (instrument):
			run = wm_cmd_new(c.text)
			run.env = c.env
			run.setup = c.setup
			run.expect_status = c.expect_status
			run.expect_stdout = c.expect_stdout
			run.expect_stderr = c.expect_stderr
			run.reject_stdout = c.reject_stdout
			run.reject_stderr = c.reject_stderr
			run.argv.push(c.argv[0])
			run.argv.push(c"--coverage")
			for i in range(1, c.argv.length): run.argv.push(c.argv[i])
		list[char*] cmd_env = new list[char*]
		for char* e in env: cmd_env.push(e)
		if ((wm_auto_build_compiler == 0) && wm_list_has(maps, c.argv[0])):
			cmd_env.push(wm_cat(c"W_PROFILE_OUT=", path_join(scratch, wm_cat(c.argv[0], c".raw"))))
		int limit = wm_auto_timeout_ms
		if (limit <= 0): limit = 900000
		wm_outcome* o = wm_cmd_run(scratch, run, cmd_env, limit)
		if ((o.ok == 0) && instrument):
			# A target --coverage does not support: measure it plain.
			o = wm_cmd_run(scratch, c, cmd_env, limit)
			instrument = 0
		if (o.ok == 0):
			wm_die(wm_cat(c"on the unedited tree '", c.text, c"' ", o.reason, wm_said(o.stderr_text, o.stdout_text)))
		if (instrument && path_exists(path_join(scratch, wm_cat(output, c".wprofmap")))): maps.push(output)
		int timeout = wm_auto_timeout_ms
		if (timeout <= 0): timeout = c.timeout_ms
		if (timeout <= 0):
			timeout = o.elapsed_ms * 10
			if (timeout < 60000): timeout = 60000
		wm_auto_timeouts.push(timeout)
	char* lcov = 0
	if (want_coverage):
		wm_cmd* report = wm_cmd_from_line(c"wcoverage lines --format lcov", 1)
		report.argv[0] = path_join(wm_tools, c"wcoverage")
		int pairs = 0
		for char* binary in maps:
			char* raw = wm_cat(binary, c".raw")
			if (path_exists(path_join(scratch, raw)) == 0): continue
			report.argv.push(wm_cat(binary, c".wprofmap"))
			report.argv.push(raw)
			pairs = pairs + 1
		if (pairs == 0): wm_die(c"the checks produced no coverage data: pass --lcov FILE or --all-lines")
		wm_outcome* o = wm_cmd_run(scratch, report, new list[char*], 600000)
		if (o.ok == 0): wm_die(wm_cat(c"bin/wcoverage lines failed", wm_said(o.stderr_text, o.stdout_text)))
		lcov = o.stdout_text
	wm_scratch_remove(scratch)
	return lcov


char* wm_auto_job(int index):
	wm_mutant* m = wm_auto_mutants[index]
	char* scratch = path_join(wm_work, wm_cat(c"m", itoa(index)))
	wm_scratch_create(scratch)
	wm_scratch_put(scratch, m.file, m.mutated)
	if (wm_auto_build_compiler):
		char* failed = wm_build_compiler(scratch, 0)
		if (failed != 0):
			wm_scratch_remove(scratch)
			return wm_result(c"NOBUILD", failed)
	else: wm_scratch_tool(scratch, c"bin/wv2")
	for i in range(wm_auto_commands.length):
		wm_cmd* c = wm_auto_commands[i]
		wm_outcome* o = wm_cmd_run(scratch, c, wm_auto_env, wm_auto_timeouts[i])
		if (o.ok == 0):
			wm_scratch_remove(scratch)
			if (o.timed_out): return wm_result(c"TIMEOUT", c.text)
			return wm_result(c"KILLED", c.text)
	wm_scratch_remove(scratch)
	return wm_result(c"SURVIVED", c"")


int wm_auto_done(int index, char* text):
	wm_auto_results.push(text)
	wm_mutant* m = wm_auto_mutants[index]
	wm_err(wm_cat(wm_result_status(text), c" ", m.file, c":", itoa(m.site.line), c" [", m.site.op, c"]\n"))
	return 0


/* Pick up to sample lines among the covered lines of the files that
have a site (all their lines with a site when covered is 0), and one
site on each. The order of the picks depends only on the seed, the
files and the coverage; the mutants come back in file and line order. */
list[wm_mutant*] wm_auto_pick(map[char*, int] covered, int sample, int seed):
	list[wm_mutant*] candidates = new list[wm_mutant*]
	list[int] choices = new list[int]     # sites on the candidate's line
	list[list[wm_site*]] line_sites = new list[list[wm_site*]]
	for char* file in wm_auto_files:
		char* text = file_read_text(path_join(wm_root, file))
		if (text == 0): wm_die(wm_cat(c"cannot read ", file))
		list[wm_site*] sites = wm_file_sites(text)
		int i = 0
		while (i < sites.length):
			int line = sites[i].line
			list[wm_site*] here = new list[wm_site*]
			while ((i < sites.length) && (sites[i].line == line)):
				here.push(sites[i])
				i = i + 1
			if ((covered != 0) && (covered.get(wm_cat(file, c":", itoa(line)), 0) == 0)): continue
			wm_mutant* m = new wm_mutant()
			m.file = file
			m.site = 0
			m.before = wm_line_text(text, line)
			m.after = 0
			m.mutated = text
			candidates.push(m)
			line_sites.push(here)
	wm_rng_seed(seed)
	# A partial Fisher-Yates shuffle: the first `sample` slots.
	int n = candidates.length
	int take = sample
	if (take > n): take = n
	list[int] order = new list[int]
	for i in range(n): order.push(i)
	for i in range(take):
		int j = i + wm_rng_below(n - i)
		int swap = order[i]
		order[i] = order[j]
		order[j] = swap
		choices.push(wm_rng_below(line_sites[order[i]].length))
	list[int] picked = new list[int]
	list[int] picked_choice = new list[int]
	for i in range(take):
		# Insertion sort by candidate index: file, then line.
		picked.push(order[i])
		picked_choice.push(choices[i])
		int k = picked.length - 1
		while ((k > 0) && (picked[k - 1] > picked[k])):
			int a = picked[k]
			picked[k] = picked[k - 1]
			picked[k - 1] = a
			int b = picked_choice[k]
			picked_choice[k] = picked_choice[k - 1]
			picked_choice[k - 1] = b
			k = k - 1
	list[wm_mutant*] mutants = new list[wm_mutant*]
	for i in range(take):
		wm_mutant* m = candidates[picked[i]]
		m.site = line_sites[picked[i]][picked_choice[i]]
		char* text = m.mutated
		m.mutated = wm_apply_site(text, m.site)
		m.after = wm_line_text(m.mutated, m.site.line)
		mutants.push(m)
	return mutants


# Commands from the steps of a build-manifest target.
void wm_auto_add_target(manifest* m, char* name):
	json_value* target = m.by_name.get(name, 0)
	if (target == 0): wm_die(wm_cat(c"no target '", name, c"' in the build manifest"))
	json_value* steps = jfield_array(target, c"steps")
	if (steps == 0): return
	for i in range(json_array_length(steps)):
		json_value* step = json_array_get(steps, i)
		json_value* argv = jfield_array(step, c"cmd")
		if (argv == 0): continue
		if (jfield_string(step, c"cwd") != 0): wm_die(wm_cat(c"target '", name, c"' has a step with its own cwd, which wmutate does not run"))
		string_builder* text = string_new()
		wm_cmd* c = wm_cmd_new(c"")
		for k in range(json_array_length(argv)):
			char* word = json_array_get(argv, k).string_value
			c.argv.push(word)
			if (k > 0): string_append(text, c" ")
			string_append(text, word)
		string_append(text, wm_cat(c"  (", name, c")"))
		c.text = text.data
		c.timeout_ms = jfield_int(step, c"timeout_ms", 0)
		c.stdin_text = jfield_string(step, c"stdin")
		json_value* wanted = json_object_get(step, c"expect_status")
		if (wanted != 0): c.expect_status = wanted.int_value
		else if (jfield_flag(step, c"expect_signal")): c.expect_status = 0 - 2
		else if (jfield_flag(step, c"expect_fail")): c.expect_status = 0 - 1
		for char* field in split(c"env expect_stdout expect_stderr reject_stdout reject_stderr", ' '):
			json_value* value = json_object_get(step, field)
			if (value == 0): continue
			list[char*] into = c.env
			if (strcmp(field, c"expect_stdout") == 0): into = c.expect_stdout
			if (strcmp(field, c"expect_stderr") == 0): into = c.expect_stderr
			if (strcmp(field, c"reject_stdout") == 0): into = c.reject_stdout
			if (strcmp(field, c"reject_stderr") == 0): into = c.reject_stderr
			if (value.type == json_type_string()): into.push(value.string_value)
			else if (value.type == json_type_array()):
				for k in range(json_array_length(value)): into.push(json_array_get(value, k).string_value)
		wm_auto_commands.push(c)


manifest* wm_manifest():
	char* text = manifest_source_text(0, 1)
	if (text == 0): wm_die(c"cannot generate the build manifest (run from the tree's root)")
	manifest* m = manifest_parse(text, manifest_source_label, 0)
	if (m == 0): wm_die(manifest_parse_error)
	return m


# Targets that cannot notice a one-file edit in a scratch tree in
# reasonable time: the bootstrap fixpoints and the whole-tree walkers
# that bin/wtest adds to every selection by rule.
int wm_target_skipped(char* name):
	if (starts_with(name, c"verify")): return 1
	if (ends_with(name, c"_test") == 0): return 1
	for char* each in split(c"parser_generator_w_test mutate_test wmutate_test", ' '):
		if (strcmp(each, name) == 0): return 1
	return 0


# The *_test targets 'bin/wtest changed' selects for the files, cut at
# limit; whole-tree gates (verify*, the *_check targets, the parser
# generator sweep) and this tool's own targets are left out. Says on
# stderr how many it dropped.
list[char*] wm_wtest_targets(int limit):
	string_builder* input = string_new()
	for char* file in wm_auto_files:
		string_append(input, file)
		string_append(input, c"\n")
	wm_cmd* c = wm_cmd_from_line(c"wtest changed", 1)
	c.argv[0] = path_join(wm_tools, c"wtest")
	c.stdin_text = input.data
	wm_err(c"wmutate: asking bin/wtest changed for targets\n")
	wm_outcome* o = wm_cmd_run(wm_root, c, new list[char*], 3600000)
	if (o.ok == 0): wm_die(wm_cat(c"bin/wtest changed failed", wm_said(o.stderr_text, o.stdout_text)))
	list[char*] names = new list[char*]
	int skipped = 0
	int over = 0
	for char* line in wm_lines(o.stdout_text):
		for char* word in split(line, ' '):
			if (word[0] == 0): continue
			if (wm_target_skipped(word)): skipped = skipped + 1
			else if (names.length >= limit): over = over + 1
			else: names.push(word)
	wm_err(wm_cat(c"wmutate: ", itoa(names.length), c" targets from bin/wtest changed; left out ", itoa(skipped), c" that are not single tests and ", itoa(over), c" over --max-targets\n"))
	return names


string_builder* wm_report = 0


void wm_say(char* text):
	string_append(wm_report, text)
	string_append(wm_report, c"\n")


/* The automatic run. Returns the report text; the caller prints it.
lcov_path names a coverage file to use instead of measuring (0), and
all_lines skips coverage altogether. */
char* wm_auto_run(int sample, int seed, char* lcov_path, int all_lines):
	wm_report = string_new()
	int started = process_monotonic_ms()
	char* lcov = 0
	if (lcov_path != 0):
		lcov = file_read_text(lcov_path)
		if (lcov == 0): wm_die(wm_cat(c"cannot read ", lcov_path))
	char* measured = wm_auto_baseline((lcov == 0) && (all_lines == 0))
	if (lcov == 0): lcov = measured
	map[char*, int] covered = 0
	if (all_lines == 0): covered = wm_lcov_covered(lcov)
	wm_auto_mutants = wm_auto_pick(covered, sample, seed)
	wm_auto_results = new list[char*]
	wm_err(wm_cat(c"wmutate: ", itoa(wm_auto_mutants.length), c" mutants, -j ", itoa(wm_jobs), c"\n"))
	wm_pool(wm_auto_mutants.length, wm_auto_job, wm_auto_done)
	int killed = 0
	int survived = 0
	int nobuild = 0
	int timeouts = 0
	for char* text in wm_auto_results:
		char* status = wm_result_status(text)
		if (strcmp(status, c"KILLED") == 0): killed = killed + 1
		else if (strcmp(status, c"SURVIVED") == 0): survived = survived + 1
		else if (strcmp(status, c"TIMEOUT") == 0): timeouts = timeouts + 1
		else: nobuild = nobuild + 1
	wm_say(c"wmutate auto report")
	wm_say(wm_cat(c"files: ", join(wm_auto_files, c" ")))
	char* lines = c"covered lines"
	if (all_lines): lines = c"all lines (no coverage)"
	wm_say(wm_cat(c"seed: ", itoa(seed), c", sample: ", itoa(sample), c", from: ", lines))
	if (wm_auto_build_compiler): wm_say(c"each mutant: the compiler rebuilt from the edited tree, then the checks")
	wm_say(c"checks:")
	for wm_cmd* c in wm_auto_commands: wm_say(wm_cat(c"  ", c.text))
	wm_say(wm_cat(c"mutants: ", itoa(wm_auto_mutants.length), c" (", itoa(killed), c" killed, ", itoa(survived), c" survived, ", itoa(timeouts), c" timed out, ", itoa(nobuild), c" did not build)"))
	wm_say(c"")
	wm_say(wm_cat(c"survivors: ", itoa(survived)))
	for i in range(wm_auto_mutants.length):
		if (strcmp(wm_result_status(wm_auto_results[i]), c"SURVIVED") != 0): continue
		wm_mutant* m = wm_auto_mutants[i]
		wm_say(wm_cat(c"SURVIVED ", m.file, c":", itoa(m.site.line), c" [", m.site.op, c"]"))
		wm_say(wm_cat(c"  - ", strip(m.before)))
		wm_say(wm_cat(c"  + ", strip(m.after)))
	wm_say(c"")
	wm_say(c"other outcomes:")
	for i in range(wm_auto_mutants.length):
		char* status = wm_result_status(wm_auto_results[i])
		if (strcmp(status, c"SURVIVED") == 0): continue
		wm_mutant* m = wm_auto_mutants[i]
		char* detail = wm_result_detail(wm_auto_results[i])
		char* by = c""
		if (strcmp(status, c"KILLED") == 0): by = wm_cat(c"  by ", detail)
		if (strcmp(status, c"TIMEOUT") == 0): by = wm_cat(c"  in ", detail)
		if (strcmp(status, c"CRASH") == 0): by = wm_cat(c"  ", detail)
		wm_say(wm_cat(status, c" ", m.file, c":", itoa(m.site.line), c" [", m.site.op, c"] ", strip(m.before), c"  ->  ", strip(m.after), by))
	wm_err(wm_cat(c"wmutate: ", itoa((process_monotonic_ms() - started) / 1000), c" s\n"))
	return wm_report.data
