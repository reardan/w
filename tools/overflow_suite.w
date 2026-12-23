# wbuild: binary=overflow_suite
# wbuild: target=overflow_suite_check dep=wv2 dep=wexec dep=overflow_suite data=tools/overflow_suite_stops.txt
# wbuild: step="bin/overflow_suite --stops=tools/overflow_suite_stops.txt --out=bin/overflow_suite_stops.txt --log=bin/overflow_suite_wexec.log" timeout=14400000
# wbuild: target=overflow_suite_test tag=tests dep=overflow_suite data=tests/overflow_suite/known.txt data=tests/overflow_suite/found_more.txt data=tests/overflow_suite/found_fewer.txt data=tests/overflow_suite/ordinary.txt
# wbuild: step="bin/overflow_suite --list" expect_stdout="\nsha256_test\n" expect_stdout="\nchecked_64_test\n" expect_stdout="\noverflow_trap_test\n" expect_stdout="\nwarning_test\n" expect_stdout="\nmutate_test\n" reject_stdout="overflow_suite" reject_stdout="overflow_self_host_test" reject_stdout="\nverify\n" reject_stdout="\nverify_x64\n" reject_stdout="\nbuild\n" reject_stdout="\nasm_x64_test\n"
# wbuild: step="bin/overflow_suite --from=tests/overflow_suite/known.txt --stops=tests/overflow_suite/known.txt" expect_stdout="overflow_suite: 2 stops, as listed in tests/overflow_suite/known.txt"
# wbuild: step="bin/overflow_suite --from=tests/overflow_suite/found_more.txt --stops=tests/overflow_suite/known.txt" expect_fail expect_stdout="new stop: gamma_test" expect_stdout="overflow_suite: 3 stops, 1 not listed in tests/overflow_suite/known.txt, 0 listed there that no longer stop" reject_stdout="fixed:"
# wbuild: step="bin/overflow_suite --from=tests/overflow_suite/found_fewer.txt --stops=tests/overflow_suite/known.txt" expect_fail expect_stdout="fixed: beta_64_test (remove it from tests/overflow_suite/known.txt)" expect_stdout="overflow_suite: 1 stops, 0 not listed in tests/overflow_suite/known.txt, 1 listed there that no longer stop" reject_stdout="new stop:"
# wbuild: step="bin/overflow_suite --from=tests/overflow_suite/known.txt --stops=tests/overflow_suite/known.txt alpha_test" expect_stdout="overflow_suite: 1 stops, as listed in tests/overflow_suite/known.txt"
# wbuild: step="bin/overflow_suite --from=tests/overflow_suite/found_more.txt --ordinary-from=tests/overflow_suite/ordinary.txt --stops=tests/overflow_suite/known.txt" expect_stdout="stops in the ordinary mode too: gamma_test" expect_stdout="overflow_suite: 2 stops, as listed in tests/overflow_suite/known.txt" reject_stdout="new stop:"
# wbuild: step="bin/overflow_suite --bogus" expect_fail expect_stdout="overflow_suite: unknown option --bogus"
# wbuild: step="bin/overflow_suite --from=tests/overflow_suite/missing.txt" expect_fail expect_stdout="overflow_suite: cannot read tests/overflow_suite/missing.txt"
/*
overflow_suite: run the test suite's targets with
W_FLAGS=--overflow=trap and compare the targets that stop with a
committed list (docs/projects/overflow_trap.md, "The suite under the
flag").

	bin/overflow_suite [options] [target...]
	--list         print the targets the sweep covers and exit
	--stops=file   the committed list of known stops: one target a line,
	               '#' starts a comment. Exit status 1 when the stops
	               found differ from it in either direction
	--out=file     write the stops found there, one a line, sorted
	--log=file     write what every wexec run printed there: the place to
	               look for why a target stopped
	--from=file    take the stops from this file (a previous --out)
	               instead of running anything
	--flags=text   the value of W_FLAGS (default --overflow=trap); an
	               empty value runs the same targets in the ordinary mode
	--ordinary-from=file
	               with --from: the targets that stop in the ordinary mode,
	               instead of running the unlisted stops again to find out
	--jobs=N       wexec's -j (default 2)
	--batch=N      targets handed to one wexec run (default 100): a
	               restart loses one batch, wexec's cache keeps the rest
	target...      cover only these targets, and compare only them

A covered target is a member of the 'tests' or 'tests_x64' umbrella
that does not depend on a bootstrap stage: W_FLAGS would reach the
stage's own compile of w.w, and the compiler under the flag is the
business of overflow_self_host_test. overflow_suite_test is left out
too: its dependency is this program, which cannot be rebuilt while it
runs. The compiler reads W_FLAGS from
the environment, so the flag also reaches the compiles a tool makes
(bin/wfixture, bin/wmutate) and the tools themselves, which are built
by the same run. A target that asserts what the default mode emits (a
disassembly without a check, the bytes of the plain build) either
names --overflow=wrap on its own compile steps or is on the list of
known stops with the reason.

Each batch is one 'bin/wexec --keep-going' run, which shares this
run's lock on bin/ (tools/wexec.w, WEXEC_LOCK_HELD) and keys its cache
on W_FLAGS, so a build made here is never taken for an ordinary one. A
target wexec reports as failed or as skipped (a dependency failed) is a
stop.

A stop that the list does not name is checked twice before it counts.
It is run again under the flag, on its own batch: one that passes then
(a timeout on a loaded machine, a port that was busy) is reported as
"passed when run again" and dropped. What still stops is run once in
the ordinary mode: one that stops there too (a test this machine cannot
run, a test that is broken for another reason) is reported as such and
is not a stop of the flag. Neither kind joins the list or fails the
comparison.
*/
import lib.lib
import lib.env
import lib.file
import lib.process
import lib.stream
import lib.str
import structures.string
import structures.json
import tools.manifest_source
import tools.manifest_json


char* suite_flags
char* suite_stops_path
char* suite_out_path
char* suite_from_path
char* suite_log_path
string_builder* suite_log
char* suite_ordinary_path
int suite_jobs
int suite_batch
int suite_list_only
list[char*] suite_named


void suite_say(char* a, char* b):
	wstream* out = stdout_writer()
	stream_write_cstr(out, a)
	stream_write_line(out, b)
	stream_flush(out)


# 'head N tail', for the counted lines of the report.
char* suite_count_text(char* head, int n, char* tail):
	string_builder* s = string_new()
	string_append(s, head)
	string_append_int(s, n)
	string_append(s, tail)
	char* text = s.data
	free(s)
	return text


# Word i of a step's command, or 0.
char* suite_word(json_value* cmd, int i):
	if (i >= json_array_length(cmd)): return 0
	json_value* word = json_array_get(cmd, i)
	if (word.type != json_type_string()): return 0
	return word.string_value


# 1 when a step of target compiles w.w with a stage compiler (bin/wv2,
# bin/wv3, ...): a bootstrap stage. bin/wv2 itself is built by the seed,
# which does not read W_FLAGS.
int suite_is_bootstrap(json_value* target):
	json_value* steps = jfield_array(target, c"steps")
	if (steps == 0): return 0
	for i in range(json_array_length(steps)):
		json_value* cmd = jfield_array(json_array_get(steps, i), c"cmd")
		if (cmd == 0): continue
		char* tool = suite_word(cmd, 0)
		if ((tool == 0) || (starts_with(tool, c"bin/wv") == 0)): continue
		for k in range(1, json_array_length(cmd)):
			char* word = suite_word(cmd, k)
			if ((word != 0) && (strcmp(word, c"w.w") == 0)): return 1
	return 0


# 1 when target or anything it depends on is a bootstrap stage.
# verdicts caches the answer per target name (1 clean, 2 bootstrap).
int suite_reaches_bootstrap(manifest* m, char* name, map[char*, int] verdicts):
	if (name in verdicts): return verdicts[name] == 2
	verdicts[name] = 1
	if ((name in m.by_name) == 0): return 0
	json_value* target = m.by_name[name]
	# and this tool cannot be rebuilt while it runs
	int found = suite_is_bootstrap(target) || (strcmp(name, c"overflow_suite") == 0)
	json_value* deps = jfield_array(target, c"deps")
	if ((found == 0) && (deps != 0)):
		for i in range(json_array_length(deps)):
			json_value* dep = json_array_get(deps, i)
			if ((dep.type == json_type_string()) && suite_reaches_bootstrap(m, dep.string_value, verdicts)): found = 1
	if (found): verdicts[name] = 2
	return found


# The covered targets, in umbrella order.
list[char*] suite_select():
	char* text = manifest_source_text(0, 1)
	if (text == 0):
		suite_say(c"overflow_suite: cannot read the manifest ", manifest_source_label)
		exit(2)
	manifest* m = manifest_parse(text, manifest_source_label, 0)
	if (m == 0):
		suite_say(c"overflow_suite: ", manifest_parse_error)
		exit(2)
	list[char*] picked = new list[char*]
	set[char*] seen = new set[char*]
	map[char*, int] verdicts = new map[char*, int]
	list[char*] umbrellas = new list[char*]
	umbrellas.push(c"tests")
	umbrellas.push(c"tests_x64")
	for char* umbrella in umbrellas:
		if ((umbrella in m.by_name) == 0): continue
		json_value* members = jfield_array(m.by_name[umbrella], c"deps")
		if (members == 0): continue
		for i in range(json_array_length(members)):
			json_value* member = json_array_get(members, i)
			if (member.type != json_type_string()): continue
			char* name = member.string_value
			if ((name in seen) || ((name in m.by_name) == 0)): continue
			seen.add(name)
			if (suite_reaches_bootstrap(m, name, verdicts)): continue
			picked.push(name)
	return picked


# The names in a list file: one a line, '#' starts a comment, blank
# lines skipped. 0 when the file cannot be read.
list[char*] suite_read_names(char* path):
	char* text = file_read_text(path)
	if (text == 0): return 0
	list[char*] names = new list[char*]
	int i = 0
	while (text[i] != 0):
		int start = i
		while ((text[i] != 0) && (text[i] != 10)): i = i + 1
		int end = i
		if (text[i] == 10): i = i + 1
		for k in range(start, end):
			if (text[k] == '#'):
				end = k
				break
		while ((start < end) && ((text[start] == ' ') || (text[start] == 9))): start = start + 1
		while ((end > start) && ((text[end - 1] == ' ') || (text[end - 1] == 9) || (text[end - 1] == 13))): end = end - 1
		if (end > start):
			char* name = cast(char*, malloc(end - start + 1))
			strncpy(name, text + start, end - start)
			name[end - start] = 0
			names.push(name)
	return names


void suite_sort(list[char*] names):
	for i in range(1, names.length):
		char* held = names[i]
		int k = i
		while ((k > 0) && (strcmp(names[k - 1], held) > 0)):
			names[k] = names[k - 1]
			k = k - 1
		names[k] = held


# Remember the targets a wexec run reported as failed or skipped.
void suite_scan_report(char* text, set[char*] covered, set[char*] stops):
	int i = 0
	while (text[i] != 0):
		int start = i
		while ((text[i] != 0) && (text[i] != 10)): i = i + 1
		int end = i
		if (text[i] == 10): i = i + 1
		int skip = 0
		if (starts_with(text + start, c"wexec: failed: ")): skip = 15
		else if (starts_with(text + start, c"wexec: skipped: ")): skip = 16
		if (skip == 0): continue
		int from = start + skip
		int to = from
		while ((to < end) && (text[to] != ' ')): to = to + 1
		char* name = cast(char*, malloc(to - from + 1))
		strncpy(name, text + from, to - from)
		name[to - from] = 0
		# a dependency that failed is reported too: only covered targets count
		if ((name in covered) && ((name in stops) == 0)): stops.add(name)
		else: free(name)


# One 'bin/wexec --keep-going' run over targets[from, to).
void suite_run_batch(list[char*] targets, int from, int to, char* flags, set[char*] covered, set[char*] stops):
	char** argv = strv_new(to - from + 4)
	strv_set(argv, 0, c"bin/wexec")
	strv_set(argv, 1, c"-j")
	strv_set(argv, 2, itoa(suite_jobs))
	strv_set(argv, 3, c"--keep-going")
	for i in range(from, to): strv_set(argv, i - from + 4, targets[i])
	spawn_options* opts = spawn_options_new()
	opts.env = env_copy_with(env_current(), c"W_FLAGS", flags)
	process_result* result = process_run(c"bin/wexec", argv, opts, 0, 14400000)
	free(cast(char*, argv))
	free(opts)
	if (result == 0):
		suite_say(c"overflow_suite: cannot run ", c"bin/wexec")
		exit(2)
	if (suite_log != 0):
		string_append(suite_log, result.stdout_text)
		string_append(suite_log, result.stderr_text)
		# rewritten after every batch: a run that is cut short keeps its log
		file_write_text(suite_log_path, suite_log.data)
	int before = stops.length
	suite_scan_report(result.stdout_text, covered, stops)
	suite_scan_report(result.stderr_text, covered, stops)
	# A run that failed without naming a target (a bad manifest, a lock
	# it could not share) is not a sweep result
	if ((result.status != 0) && (stops.length == before) && (contains(result.stderr_text, c"wexec: failed: ") == 0)):
		suite_say(c"overflow_suite: bin/wexec failed without naming a target:\n", result.stderr_text)
		exit(2)
	string_builder* row = string_new()
	string_append(row, c"overflow_suite: targets ")
	string_append_int(row, from + 1)
	string_append(row, c"..")
	string_append_int(row, to)
	string_append(row, c" of ")
	string_append_int(row, targets.length)
	string_append(row, c": ")
	string_append_int(row, stops.length)
	suite_say(row.data, c" stops so far")
	string_free(row)
	process_result_free(result)


# found without the stops that known does not name and that are not
# stops of the flag: the ones that pass when run again under it, and the
# ones that stop in the ordinary mode too. The second kind is looked up
# in --ordinary-from's file, or found by running the targets again with
# an empty W_FLAGS. 0 when that file cannot be read.
list[char*] suite_drop_ordinary(list[char*] found, list[char*] known, set[char*] covered):
	set[char*] known_set = new set[char*]
	for char* name in known: known_set.add(name)
	list[char*] unlisted = new list[char*]
	for char* name in found:
		if ((name in known_set) == 0): unlisted.push(name)
	set[char*] ordinary = new set[char*]
	set[char*] again = new set[char*]
	int live = (suite_from_path == 0) && (suite_flags[0] != 0) && (unlisted.length > 0)
	if (live):
		suite_say(suite_count_text(c"overflow_suite: ", unlisted.length, c" stops are not listed: running them again"), c"")
		int from = 0
		while (from < unlisted.length):
			int to = from + suite_batch
			if (to > unlisted.length): to = unlisted.length
			suite_run_batch(unlisted, from, to, suite_flags, covered, again)
			from = to
		list[char*] still = new list[char*]
		for char* name in unlisted:
			if (name in again): still.push(name)
			else: suite_say(c"passed when run again: ", name)
		unlisted = still
	if (suite_ordinary_path != 0):
		list[char*] names = suite_read_names(suite_ordinary_path)
		if (names == 0):
			suite_say(c"overflow_suite: cannot read ", suite_ordinary_path)
			return 0
		for char* name in names: ordinary.add(name)
	else if (live && (unlisted.length > 0)):
		suite_say(suite_count_text(c"overflow_suite: ", unlisted.length, c" still stop: running them in the ordinary mode"), c"")
		int from = 0
		while (from < unlisted.length):
			int to = from + suite_batch
			if (to > unlisted.length): to = unlisted.length
			suite_run_batch(unlisted, from, to, c"", covered, ordinary)
			from = to
	list[char*] kept = new list[char*]
	for char* name in found:
		if (name in known_set): kept.push(name)
		else if (live && ((name in again) == 0)): continue
		else if (name in ordinary): suite_say(c"stops in the ordinary mode too: ", name)
		else: kept.push(name)
	return kept


int suite_option_int(char* text, char* option):
	int n = atoi(text)
	if (n < 1):
		suite_say(c"overflow_suite: a positive number is required for ", option)
		exit(2)
	return n


int main(int argc, char** argv):
	suite_flags = c"--overflow=trap"
	suite_jobs = 2
	suite_batch = 100
	suite_named = new list[char*]
	for i in range(1, argc):
		char* arg = argv[i]
		if (strcmp(arg, c"--list") == 0): suite_list_only = 1
		else if (starts_with(arg, c"--stops=")): suite_stops_path = arg + 8
		else if (starts_with(arg, c"--out=")): suite_out_path = arg + 6
		else if (starts_with(arg, c"--from=")): suite_from_path = arg + 7
		else if (starts_with(arg, c"--log=")):
			suite_log_path = arg + 6
			suite_log = string_new()
		else if (starts_with(arg, c"--ordinary-from=")): suite_ordinary_path = arg + 16
		else if (starts_with(arg, c"--flags=")): suite_flags = arg + 8
		else if (starts_with(arg, c"--jobs=")): suite_jobs = suite_option_int(arg + 7, c"--jobs")
		else if (starts_with(arg, c"--batch=")): suite_batch = suite_option_int(arg + 8, c"--batch")
		else if (starts_with(arg, c"--")):
			suite_say(c"overflow_suite: unknown option ", arg)
			suite_say(c"usage: overflow_suite [--list] [--stops=file] [--out=file] [--log=file] [--from=file]", c"")
			suite_say(c"       [--ordinary-from=file] [--flags=text] [--jobs=N] [--batch=N] [target...]", c"")
			return 2
		else: suite_named.push(arg)

	list[char*] found = 0
	set[char*] scope = new set[char*]
	set[char*] covered = new set[char*]
	if (suite_from_path != 0):
		found = suite_read_names(suite_from_path)
		if (found == 0):
			suite_say(c"overflow_suite: cannot read ", suite_from_path)
			return 2
		for char* name in suite_named: scope.add(name)
	else:
		list[char*] targets = suite_select()
		for char* name in targets: covered.add(name)
		if (suite_named.length > 0):
			targets = new list[char*]
			for char* name in suite_named:
				if ((name in covered) == 0):
					suite_say(c"overflow_suite: not a covered target: ", name)
					return 2
				targets.push(name)
				scope.add(name)
		if (suite_list_only):
			suite_say(suite_count_text(c"# ", targets.length, c" targets"), c"")
			for char* name in targets: suite_say(name, c"")
			return 0
		set[char*] stops = new set[char*]
		int from = 0
		while (from < targets.length):
			int to = from + suite_batch
			if (to > targets.length): to = targets.length
			suite_run_batch(targets, from, to, suite_flags, covered, stops)
			from = to
		found = new list[char*]
		for char* name in stops: found.push(name)
		suite_say(suite_count_text(c"overflow_suite: ", targets.length, c" targets run, "), suite_count_text(c"", targets.length - found.length, c" passed"))

	# With targets named, only they are compared
	if (suite_named.length > 0):
		list[char*] kept = new list[char*]
		for char* name in found:
			if (name in scope): kept.push(name)
		found = kept
	suite_sort(found)
	list[char*] known = new list[char*]
	if (suite_stops_path != 0):
		known = suite_read_names(suite_stops_path)
		if (known == 0):
			suite_say(c"overflow_suite: cannot read ", suite_stops_path)
			return 2
	found = suite_drop_ordinary(found, known, covered)
	if (found == 0): return 2
	if (suite_out_path != 0):
		string_builder* text = string_new()
		for char* name in found:
			string_append(text, name)
			string_append(text, c"\n")
		if (file_write_text(suite_out_path, text.data) == 0):
			suite_say(c"overflow_suite: cannot write ", suite_out_path)
			return 2
		string_free(text)
	if (suite_stops_path == 0):
		for char* name in found: suite_say(c"stop: ", name)
		suite_say(suite_count_text(c"overflow_suite: ", found.length, c" stops"), c"")
		return 0

	set[char*] known_set = new set[char*]
	for char* name in known:
		if ((suite_named.length == 0) || (name in scope)): known_set.add(name)
	set[char*] found_set = new set[char*]
	int added = 0
	for char* name in found:
		found_set.add(name)
		if ((name in known_set) == 0):
			suite_say(c"new stop: ", name)
			added = added + 1
	int fixed = 0
	suite_sort(known)
	for char* name in known:
		if ((name in known_set) && ((name in found_set) == 0)):
			string_builder* row = string_new()
			string_append(row, name)
			string_append(row, c" (remove it from ")
			string_append(row, suite_stops_path)
			string_append(row, c")")
			suite_say(c"fixed: ", row.data)
			string_free(row)
			fixed = fixed + 1
	if ((added == 0) && (fixed == 0)):
		suite_say(suite_count_text(c"overflow_suite: ", found.length, c" stops, as listed in "), suite_stops_path)
		return 0
	string_builder* summary = string_new()
	string_append(summary, c"overflow_suite: ")
	string_append_int(summary, found.length)
	string_append(summary, c" stops, ")
	string_append_int(summary, added)
	string_append(summary, c" not listed in ")
	string_append(summary, suite_stops_path)
	string_append(summary, c", ")
	string_append_int(summary, fixed)
	suite_say(summary.data, c" listed there that no longer stop")
	return 1
