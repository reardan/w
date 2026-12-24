# wbuild: binary=wllvm_oracle
# wbuild: target=wllvm_differential dep=wllvm_oracle dep=wllvm dep=wv2 dep=generated
# wbuild: step="bin/wllvm_oracle diff --out bin/wllvm_differential --known tools/wllvm_known_differences.txt --jobs 4 --timeout-ms 600000" timeout=7200000
# wbuild: target=wllvm_bench dep=wllvm_oracle dep=wllvm dep=wv2
# wbuild: step="bin/wllvm_oracle bench --out bin/wllvm_bench" timeout=3600000
# wbuild: target=wllvm_oracle_test tag=tests dep=wllvm_oracle dep=wv2
# wbuild: step="rm -rf bin/wllvm_oracle_test"
# wbuild: step="bin/wllvm_oracle diff --corpus tests/wllvm_oracle --out bin/wllvm_oracle_test/listed --known tests/wllvm_oracle/known.txt --oracle 'bin/wv2 x86' --jobs 2" expect_stdout="programs in tests/wllvm_oracle: 9" expect_stdout="not programs (no main, not built on lib/testing.w): 1" expect_stdout="rejected by the native compiler: 1" expect_stdout="listed as not comparable: 1" expect_stdout="built both ways and run: 6" expect_stdout="identical: 4" expect_stdout="known difference: word_size (stdout differs)" expect_stdout="known difference: exit_status (exit status 8, oracle 4)" expect_stdout="known differences: 2" expect_stdout="new differences: 0" expect_stdout="wllvm_oracle: no new difference"
# wbuild: step="bin/wllvm_oracle diff --corpus tests/wllvm_oracle --out bin/wllvm_oracle_test/unlisted --known tests/wllvm_oracle/known_short.txt --oracle 'bin/wv2 x86' --timeout-ms 2000" expect_status=1 expect_stdout="NEW DIFFERENCE: exit_status (exit status 8, oracle 4)" expect_stdout="NEW DIFFERENCE: spins (not comparable: the native run exceeded 2000 ms)" expect_stdout="no longer different: address (listed in tests/wllvm_oracle/known_short.txt)" expect_stdout="new differences: 2" expect_stdout="wllvm_oracle: 2 new difference(s)"
# wbuild: step="grep -c . bin/wllvm_oracle_test/unlisted/differences/exit_status.native.txt"
# wbuild: step="bin/wllvm_oracle diff --corpus tests/wllvm_oracle --out bin/wllvm_oracle_test/only --only word_size --oracle 'bin/wv2 x86'" expect_status=1 expect_stdout="programs in tests/wllvm_oracle: 1" expect_stdout="NEW DIFFERENCE: word_size (stdout differs)"
# wbuild: step="bin/wllvm_oracle diff --corpus tests/wllvm_oracle --out bin/wllvm_oracle_test/reject --only unbuildable --oracle 'bin/wv2 --safe'" expect_status=1 expect_stdout="NEW DIFFERENCE: unbuildable (the oracle compiler rejects it"
# wbuild: step="bin/wllvm_oracle diff --corpus tests/wllvm_oracle --out bin/wllvm_oracle_test/bad --known tests/wllvm_oracle/known_no_reason.txt --oracle 'bin/wv2 x86'" expect_status=2 expect_stderr="wllvm_oracle: tests/wllvm_oracle/known_no_reason.txt:2: an entry is '<program> differs|skip <reason>'"
# wbuild: step="mkdir -p bin/wllvm_oracle_test/resume/work"
# wbuild: step="cp tests/wllvm_oracle/resume_worker0.txt bin/wllvm_oracle_test/resume/work/worker0.txt"
# wbuild: step="bin/wllvm_oracle diff --corpus tests/wllvm_oracle --out bin/wllvm_oracle_test/resume --known tests/wllvm_oracle/known.txt --oracle 'bin/wv2 x86' --resume" expect_stdout="no longer different: exit_status (listed in tests/wllvm_oracle/known.txt) compares equal" expect_stdout="known differences: 1" expect_stdout="wllvm_oracle: no new difference"
# wbuild: step="bin/wllvm_oracle bench --corpus tests/wllvm_oracle/bench --out bin/wllvm_oracle_test/bench --oracle 'bin/wv2 x86' --runs 1 --no-valgrind" expect_stdout="| program | native x64 ms | oracle ms | native / oracle |" expect_stdout="| loop | " expect_stdout="instruction counts: not measured"
# wbuild: step="bin/wllvm_oracle" expect_status=2 expect_stderr="usage: wllvm_oracle diff"
/*
wllvm_oracle: the LLVM backend as a test oracle and a codegen yardstick
(issue #938, unit C1 of docs/projects/rust_gap_plan.md;
docs/projects/llvm.md, "Oracle and yardstick").

bin/wllvm compiles the same retained trees as the native backends, but
through an independent code generator (LLVM IR, clang -O2). A program
that behaves differently when built the two ways has found a bug in one
of the backends, or relies on something the language does not define.
This tool runs that comparison over the test corpus, and measures how
far the native x64 code is from LLVM's on the benchmark programs.
bin/wllvm is not a release mode: nothing here ships its output.

  wllvm_oracle diff [--corpus <dir>] [--known <file>] [--out <dir>]
                    [--jobs N] [--only <program>] [--timeout-ms N] [--resume]
                    [--native '<command>'] [--oracle '<command>']

Every <dir>/*.w (default tests) that defines main or imports
lib/testing.w is a program. Each one is built by the native command
(default 'bin/wv2 x64') and by the oracle command (default
'bin/wllvm'), each called as '<command> <file> -o <output>'. A program
the native compiler rejects is an expected-failure fixture and is
counted, not compared. Both executables then run from the working
directory under one path (a program may print its own name), with no
arguments and an empty standard input, and their standard output and
exit status are compared. Standard error is not:
a stack trace names files and addresses differently in the two builds.

What the comparison deliberately ignores, and nothing else:

  - '0x' followed by hexadecimal digits compares equal to any other
    such number. The native x64 executable is position independent and
    the LLVM one is not, and the two lay out code and data differently,
    so a printed address never matches.
  - A program whose native build does not print the same thing twice
    (its output depends on the time, its process id, or an address
    printed in decimal, which the PIE default re-randomises on every
    run) cannot be compared with anything. When the two builds differ,
    the native executable runs once more; if that run differs from its
    own first run, the program is reported as "not comparable" with
    that as the reason, rather than as a difference between backends.

A crash is compared like any other ending: both builds carry
lib/crash.w's handler, which reports a fatal signal on standard error
and exits with the same status under either backend.

--known names the checked-in list of expected results, one per line:

  <program> differs <reason>     the two builds are known to differ
  <program> skip <reason>        not built or run (a server, a sweep
                                 that outlasts any time limit)

The run fails (exit status 1) on a difference, a rejection by the
oracle compiler alone, a time-out or a "not comparable" program that is
not listed. A listed program that now compares equal is reported ("no
longer different") without failing the run, since several listed
programs differ only on some runs. --jobs N compares N programs at a
time. --only compares one program and ignores the rest of the corpus.
--resume continues an interrupted run: with the same --out and --jobs,
the programs its workers already compared are not compared again.

The report goes to standard output and <out>/report.txt. For every
difference, <out>/differences/<program>.native.txt and .oracle.txt hold
the exit status and the masked standard output of each build.

  wllvm_oracle bench [--corpus <dir>] [--out <dir>] [--runs N]
                     [--only <program>] [--no-valgrind]
                     [--native '<command>'] [--oracle '<command>']

Builds every program of <dir> (default tests/bench) both ways, checks
that the two builds print the same lines, and prints a markdown table
of the best wall time of --runs runs (default 3) and, when valgrind is
on PATH, the instruction counts of one run under callgrind. The counts
are exact and comparable between machines; the times are not. The
table is also written to <out>/table.md. A program whose builds print
different lines makes the run fail.
*/
import lib.lib
import lib.args
import lib.dir
import lib.file
import lib.path
import lib.process
import lib.str
import structures.string


struct wo_state:
	char* corpus
	char* out
	char* known_path
	list[char*] native
	list[char*] oracle
	int timeout_ms
	int compile_timeout_ms
	char* only
	int resume
	list[char*] known_names
	list[char*] known_kinds
	list[char*] known_reasons


void wo_fail(char* message):
	println2(f"wllvm_oracle: {message}")
	exit(2)


void wo_usage():
	println2(c"usage: wllvm_oracle diff [--corpus <dir>] [--known <file>] [--out <dir>] [--jobs N] [--only <program>] [--timeout-ms N] [--resume] [--native '<command>'] [--oracle '<command>']")
	println2(c"       wllvm_oracle bench [--corpus <dir>] [--out <dir>] [--runs N] [--only <program>] [--no-valgrind] [--native '<command>'] [--oracle '<command>']")
	exit(2)


void wo_mkdir(char* path):
	if (path_exists(path)): return
	char* parent = path_dirname(path)
	if ((strlen(parent) > 0) && (strcmp(parent, path) != 0) && (path_exists(parent) == 0)): wo_mkdir(parent)
	mkdir(path, 493)


list[char*] wo_words(char* text):
	list[char*] words = new list[char*]
	string_builder* word = string_new()
	int i = 0
	while (1):
		int c = text[i]
		if ((c == 0) || (c == ' ') || (c == 9)):
			if (word.length > 0):
				words.push(strclone(word.data))
				string_clear(word)
			if (c == 0): break
		else: string_append_char(word, c)
		i = i + 1
	string_free(word)
	return words


char* wo_join(list[char*] words):
	string_builder* b = string_new()
	for i in range(words.length):
		if (i > 0): string_append_char(b, ' ')
		string_append(b, words[i])
	char* result = b.data
	free(b)
	return result


process_result* wo_run(list[char*] argv, int timeout_ms):
	char** v = strv_new(argv.length + 1)
	for i in range(argv.length): strv_set(v, i, argv[i])
	spawn_options* opts = spawn_options_new()
	opts.new_group = 1
	process_result* r = process_run(argv[0], v, opts, c"", timeout_ms)
	free(opts)
	free(cast(void*, v))
	if (r == 0): wo_fail(f"cannot run {argv[0]}")
	return r


int wo_is_hex(int c):
	if ((c >= '0') && (c <= '9')): return 1
	if ((c >= 'a') && (c <= 'f')): return 1
	return (c >= 'A') && (c <= 'F')


# The text with every '0x<hex digits>' replaced by '0x?'.
char* wo_mask(char* text):
	string_builder* b = string_new()
	int i = 0
	while (text[i] != 0):
		if ((text[i] == '0') && (text[i + 1] == 'x') && wo_is_hex(text[i + 2])):
			string_append(b, c"0x?")
			i = i + 2
			while (wo_is_hex(text[i])): i = i + 1
		else:
			string_append_char(b, text[i])
			i = i + 1
	char* result = b.data
	free(b)
	return result


# Whether a source is a program: it defines main, or it is built on
# lib/testing.w (whose runner is the entry).
int wo_is_program(char* text):
	int i = 0
	while (text[i] != 0):
		char* line = text + i
		if (starts_with(line, c"int main(") || starts_with(line, c"void main(") || starts_with(line, c"main(")): return 1
		if (starts_with(line, c"import lib.testing")):
			int end = line[18]
			if ((end == 10) || (end == 13) || (end == 0) || (end == ' ')): return 1
		while ((text[i] != 0) && (text[i] != 10)): i = i + 1
		if (text[i] == 10): i = i + 1
	return 0


list[char*] wo_corpus(wo_state* st):
	list[char*] names = new list[char*]
	list[char*] entries = dir_names(st.corpus)
	if (entries == 0): wo_fail(f"cannot list {st.corpus}")
	for char* entry in entries:
		if (ends_with(entry, c".w") == 0): continue
		char* name = strclone(entry)
		name[strlen(name) - 2] = 0
		if ((st.only != 0) && (strcmp(st.only, name) != 0)): continue
		names.push(name)
	return names


void wo_read_known(wo_state* st):
	st.known_names = new list[char*]
	st.known_kinds = new list[char*]
	st.known_reasons = new list[char*]
	if (st.known_path == 0): return
	list[char*] lines = file_read_lines(st.known_path)
	if (lines == 0): wo_fail(f"cannot read {st.known_path}")
	for i in range(lines.length):
		char* line = lines[i]
		if ((strlen(line) == 0) || (line[0] == '#')): continue
		list[char*] words = wo_words(line)
		int ok = words.length >= 3
		if (ok): ok = (strcmp(words[1], c"differs") == 0) || (strcmp(words[1], c"skip") == 0)
		if (ok == 0): wo_fail(f"{st.known_path}:{i + 1}: an entry is '<program> differs|skip <reason>'")
		st.known_names.push(words[0])
		st.known_kinds.push(words[1])
		st.known_reasons.push(strclone(line + index_of(line, words[2])))


int wo_known(wo_state* st, char* name):
	for i in range(st.known_names.length):
		if (strcmp(st.known_names[i], name) == 0): return i
	return -1


list[char*] wo_compile_command(list[char*] compiler, char* source, char* output):
	list[char*] argv = new list[char*]
	for char* word in compiler: argv.push(word)
	argv.push(source)
	argv.push(c"-o")
	argv.push(output)
	return argv


char* wo_first_line(char* text):
	char* line = strclone(text)
	int i = 0
	while ((line[i] != 0) && (line[i] != 10)): i = i + 1
	line[i] = 0
	return line


# The first line of a compiler's output that says what is wrong: an
# error, else what bin/wllvm calls unsupported (a warning may come
# first), else the first line.
char* wo_error_line(char* text):
	int at = index_of(text, c"error")
	if (at < 0): at = index_of(text, c"unsupported")
	if (at < 0): return wo_first_line(text)
	while ((at > 0) && (text[at - 1] != 10)): at = at - 1
	return wo_first_line(text + at)


void wo_save(wo_state* st, char* name, char* side, int status, char* masked):
	wo_mkdir(f"{st.out}/differences")
	file_write_text(f"{st.out}/differences/{name}.{side}.txt", f"exit status {status}\n{masked}")


# Compares one program. The result is one line: '<class>\t<detail>',
# class one of not_program, rejected, skipped, identical, different,
# oracle_rejects, incomparable.
char* wo_compare(wo_state* st, char* name):
	char* source = f"{st.corpus}/{name}.w"
	char* text = file_read_text(source)
	if (text == 0): wo_fail(f"cannot read {source}")
	if (wo_is_program(text) == 0): return c"not_program\t"
	int listed = wo_known(st, name)
	if ((listed >= 0) && (strcmp(st.known_kinds[listed], c"skip") == 0)): return c"skipped\t"
	char* native_exe = f"{st.out}/work/{name}.native"
	char* oracle_exe = f"{st.out}/work/{name}.oracle"
	unlink(native_exe)
	unlink(oracle_exe)
	process_result* build = wo_run(wo_compile_command(st.native, source, native_exe), st.compile_timeout_ms)
	if ((build.status != 0) || (path_exists(native_exe) == 0)):
		unlink(native_exe)
		return c"rejected\t"
	process_result_free(build)
	build = wo_run(wo_compile_command(st.oracle, source, oracle_exe), st.compile_timeout_ms)
	if ((build.status != 0) || (path_exists(oracle_exe) == 0)):
		char* why = wo_error_line(f"{build.stdout_text}{build.stderr_text}")
		unlink(native_exe)
		unlink(oracle_exe)
		return f"oracle_rejects\tthe oracle compiler rejects it: {why}"
	process_result_free(build)
	# Both builds run from one path, so a program that prints its own
	# name prints the same one.
	wo_mkdir(f"{st.out}/work/run")
	char* run_path = f"{st.out}/work/run/{name}"
	list[char*] run_argv = new list[char*]
	run_argv.push(run_path)
	rename(native_exe, run_path)
	process_result* native = wo_run(run_argv, st.timeout_ms)
	rename(run_path, native_exe)
	rename(oracle_exe, run_path)
	process_result* oracle = wo_run(run_argv, st.timeout_ms)
	char* result = c"identical\t"
	if (native.status == process_status_timeout): result = f"incomparable\tnot comparable: the native run exceeded {st.timeout_ms} ms"
	else if (oracle.status == process_status_timeout): result = f"different\tthe oracle run exceeded {st.timeout_ms} ms, the native run ended with status {native.status}"
	else:
		char* native_out = wo_mask(native.stdout_text)
		char* oracle_out = wo_mask(oracle.stdout_text)
		int same = (native.status == oracle.status) && (strcmp(native_out, oracle_out) == 0)
		if (same == 0):
			# A program that does not agree with itself cannot disagree
			# with the other backend.
			rename(native_exe, run_path)
			process_result* again = wo_run(run_argv, st.timeout_ms)
			char* again_out = wo_mask(again.stdout_text)
			if ((again.status != native.status) || (strcmp(again_out, native_out) != 0)):
				result = c"incomparable\tnot comparable: two runs of the native build differ from each other"
			else if (native.status != oracle.status): result = f"different\texit status {native.status}, oracle {oracle.status}"
			else: result = c"different\tstdout differs"
			wo_save(st, name, c"native", native.status, native_out)
			wo_save(st, name, c"oracle", oracle.status, oracle_out)
			process_result_free(again)
	process_result_free(native)
	process_result_free(oracle)
	unlink(run_path)
	unlink(native_exe)
	unlink(oracle_exe)
	return result


int wo_count(list[char*] classes, char* wanted):
	int n = 0
	for char* c in classes:
		if (strcmp(c, wanted) == 0): n = n + 1
	return n


int wo_diff(wo_state* st, int jobs, int worker, char* self):
	wo_read_known(st)
	list[char*] names = wo_corpus(st)
	if (worker >= 0):
		string_builder* lines = string_new()
		map[char*, int] done = new map[char*, int]
		if (st.resume):
			list[char*] earlier = file_read_lines(f"{st.out}/work/worker{worker}.txt")
			if (earlier != 0):
				for char* line in earlier:
					int tab = index_of(line, c"\t")
					if (tab < 0): continue
					string_append(lines, f"{line}\n")
					char* finished = strclone(line)
					finished[tab] = 0
					done[finished] = 1
		for i in range(names.length):
			if ((i % jobs != worker) || (names[i] in done)): continue
			string_append(lines, f"{names[i]}\t{wo_compare(st, names[i])}\n")
			# Written after every program, so an interrupted run keeps
			# what it finished.
			file_write_text(f"{st.out}/work/worker{worker}.txt", lines.data)
		file_write_text(f"{st.out}/work/worker{worker}.done", c"done\n")
		return 0
	wo_mkdir(f"{st.out}/work")
	list[process*] kids = new list[process*]
	for k in range(jobs):
		if (st.resume == 0): unlink(f"{st.out}/work/worker{k}.txt")
		unlink(f"{st.out}/work/worker{k}.done")
		list[char*] command = new list[char*]
		for j in range(args_count()): command.push(args_get(j))
		command.push(c"--worker")
		command.push(itoa(k))
		char** vector = strv_new(command.length + 1)
		for j in range(command.length): strv_set(vector, j, command[j])
		process* kid = process_spawn(self, vector, spawn_options_new())
		if (kid == 0): wo_fail(c"cannot start a worker")
		kids.push(kid)
	for process* kid in kids: process_wait(kid)
	map[char*, char*] results = new map[char*, char*]
	for k in range(jobs):
		if (path_exists(f"{st.out}/work/worker{k}.done") == 0): wo_fail(f"worker {k} did not finish (see {st.out}/work/worker{k}.txt for the programs it compared)")
		list[char*] lines = file_read_lines(f"{st.out}/work/worker{k}.txt")
		if (lines == 0): continue
		for char* line in lines:
			int tab = index_of(line, c"\t")
			if (tab < 0): continue
			char* name = strclone(line)
			name[tab] = 0
			results[name] = strclone(line + tab + 1)
	list[char*] classes = new list[char*]
	string_builder* report = string_new()
	int known = 0
	int fresh = 0
	int stale = 0
	for char* name in names:
		if ((name in results) == 0): wo_fail(f"no result for {name}")
		char* line = results[name]
		int tab = index_of(line, c"\t")
		char* class = strclone(line)
		class[tab] = 0
		char* detail = line + tab + 1
		classes.push(class)
		int listed = wo_known(st, name)
		int is_difference = (strcmp(class, c"different") == 0) || (strcmp(class, c"oracle_rejects") == 0) || (strcmp(class, c"incomparable") == 0)
		if (is_difference && (listed >= 0)):
			known = known + 1
			string_append(report, f"known difference: {name} ({detail}): {st.known_reasons[listed]}\n")
		else if (is_difference):
			fresh = fresh + 1
			string_append(report, f"NEW DIFFERENCE: {name} ({detail})\n")
		else if ((listed >= 0) && (strcmp(class, c"skipped") != 0)):
			stale = stale + 1
			char* now = c"compares equal"
			if (strcmp(class, c"rejected") == 0): now = c"is rejected by the native compiler"
			if (strcmp(class, c"not_program") == 0): now = c"is not a program"
			string_append(report, f"no longer different: {name} (listed in {st.known_path}) {now}\n")
	for i in range(st.known_names.length):
		if ((st.only == 0) && ((st.known_names[i] in results) == 0)):
			stale = stale + 1
			string_append(report, f"no longer different: {st.known_names[i]} (listed in {st.known_path}) is not in {st.corpus}\n")
	int different = wo_count(classes, c"different") + wo_count(classes, c"oracle_rejects") + wo_count(classes, c"incomparable")
	int built = wo_count(classes, c"identical") + different
	string_builder* head = string_new()
	string_append(head, f"native: {wo_join(st.native)}\noracle: {wo_join(st.oracle)}\n")
	string_append(head, f"programs in {st.corpus}: {names.length}\n")
	string_append(head, f"not programs (no main, not built on lib/testing.w): {wo_count(classes, c"not_program")}\n")
	string_append(head, f"rejected by the native compiler: {wo_count(classes, c"rejected")}\n")
	string_append(head, f"listed as not comparable: {wo_count(classes, c"skipped")}\n")
	string_append(head, f"built both ways and run: {built}\n")
	string_append(head, f"identical: {wo_count(classes, c"identical")}\n")
	string_append(head, f"rejected by the oracle compiler alone: {wo_count(classes, c"oracle_rejects")}\n")
	string_append(head, f"known differences: {known}\nnew differences: {fresh}\nlisted but no longer different: {stale}\n")
	string_append(head, report.data)
	if (fresh == 0): string_append(head, c"wllvm_oracle: no new difference\n")
	else: string_append(head, f"wllvm_oracle: {fresh} new difference(s); fix them, or list each in the --known file with its reason\n")
	print(head.data)
	file_write_text(f"{st.out}/report.txt", head.data)
	return fresh > 0


# "Collected : 365706575" from callgrind's summary, or -1.
int wo_collected(char* text):
	int at = index_of(text, c"Collected : ")
	if (at < 0): return -1
	return atoi(text + at + 12)


# Thousands separators would need a wide table; millions with one
# decimal are enough to compare two builds.
char* wo_millions(int count):
	if (count < 0): return c"n/a"
	int tenths = (count + 50000) / 100000
	return f"{tenths / 10}.{tenths % 10}"


char* wo_ratio(int a, int b):
	if ((a < 0) || (b <= 0)): return c"n/a"
	int hundredths = (a * 100 + b / 2) / b
	char* fraction = itoa(hundredths % 100)
	if (hundredths % 100 < 10): fraction = f"0{fraction}"
	return f"{hundredths / 100}.{fraction}x"


int wo_best_ms(list[char*] argv, int runs, int timeout_ms, char** printed, int* status):
	int best = -1
	for i in range(runs):
		int started = process_monotonic_ms()
		process_result* r = wo_run(argv, timeout_ms)
		int elapsed = process_monotonic_ms() - started
		if ((best < 0) || (elapsed < best)): best = elapsed
		*status = r.status
		*printed = strclone(r.stdout_text)
		process_result_free(r)
	return best


int wo_instructions(char* exe, int timeout_ms):
	list[char*] argv = new list[char*]
	argv.push(process_which(c"valgrind"))
	argv.push(c"--tool=callgrind")
	argv.push(c"--callgrind-out-file=/dev/null")
	argv.push(exe)
	process_result* r = wo_run(argv, timeout_ms)
	int count = wo_collected(r.stderr_text)
	process_result_free(r)
	return count


int wo_bench(wo_state* st, int runs, int valgrind):
	list[char*] names = wo_corpus(st)
	wo_mkdir(f"{st.out}/work")
	if (valgrind && (process_which(c"valgrind") == 0)): valgrind = 0
	string_builder* table = string_new()
	string_append(table, f"native: {wo_join(st.native)}; oracle: {wo_join(st.oracle)}; best of {runs} run(s)\n\n")
	if (valgrind): string_append(table, c"| program | native x64 ms | oracle ms | native / oracle | native x64 Ir (millions) | oracle Ir (millions) | native / oracle |\n|---|---|---|---|---|---|---|\n")
	else: string_append(table, c"| program | native x64 ms | oracle ms | native / oracle |\n|---|---|---|---|\n")
	int failed = 0
	int measured = 0
	for char* name in names:
		char* source = f"{st.corpus}/{name}.w"
		char* text = file_read_text(source)
		if ((text == 0) || (wo_is_program(text) == 0)): continue
		char* native_exe = f"{st.out}/work/{name}.native"
		char* oracle_exe = f"{st.out}/work/{name}.oracle"
		process_result* build = wo_run(wo_compile_command(st.native, source, native_exe), st.compile_timeout_ms)
		if (build.status != 0):
			string_append(table, f"| {name} | FAIL: the native compiler rejects it |\n")
			failed = failed + 1
			continue
		build = wo_run(wo_compile_command(st.oracle, source, oracle_exe), st.compile_timeout_ms)
		if (build.status != 0):
			string_append(table, f"| {name} | FAIL: the oracle compiler rejects it: {wo_error_line(build.stderr_text)} |\n")
			failed = failed + 1
			continue
		list[char*] native_argv = new list[char*]
		native_argv.push(native_exe)
		list[char*] oracle_argv = new list[char*]
		oracle_argv.push(oracle_exe)
		char* native_out = c""
		char* oracle_out = c""
		int native_status = 0
		int oracle_status = 0
		int native_ms = wo_best_ms(native_argv, runs, st.timeout_ms, &native_out, &native_status)
		int oracle_ms = wo_best_ms(oracle_argv, runs, st.timeout_ms, &oracle_out, &oracle_status)
		if ((native_status != oracle_status) || (strcmp(native_out, oracle_out) != 0)):
			string_append(table, f"| {name} | FAIL: the two builds print different lines or end differently (status {native_status}, oracle {oracle_status}) |\n")
			failed = failed + 1
			continue
		measured = measured + 1
		string_append(table, f"| {name} | {native_ms} | {oracle_ms} | {wo_ratio(native_ms, oracle_ms)} |")
		if (valgrind):
			int native_ir = wo_instructions(native_exe, st.timeout_ms * 60)
			int oracle_ir = wo_instructions(oracle_exe, st.timeout_ms * 60)
			string_append(table, f" {wo_millions(native_ir)} | {wo_millions(oracle_ir)} | {wo_ratio(native_ir, oracle_ir)} |")
		string_append_char(table, 10)
	if (valgrind == 0): string_append(table, c"\ninstruction counts: not measured (valgrind is not on PATH, or --no-valgrind)\n")
	string_append(table, f"\nprograms measured: {measured}; failed: {failed}\n")
	print(table.data)
	file_write_text(f"{st.out}/table.md", table.data)
	return failed > 0


int main(int argc, int argv):
	args_init(argc, argv)
	if (args_count() < 2): wo_usage()
	char* mode = args_get(1)
	int is_diff = strcmp(mode, c"diff") == 0
	if ((is_diff == 0) && (strcmp(mode, c"bench") != 0)): wo_usage()
	wo_state* st = new wo_state()
	st.corpus = c"tests"
	if (is_diff == 0): st.corpus = c"tests/bench"
	st.out = c"bin/wllvm_oracle"
	st.known_path = 0
	st.native = wo_words(c"bin/wv2 x64")
	st.oracle = wo_words(c"bin/wllvm")
	st.timeout_ms = 120000
	st.compile_timeout_ms = 900000
	st.only = 0
	st.resume = 0
	int jobs = 1
	int worker = -1
	int runs = 3
	int valgrind = 1
	int i = 2
	while (i < args_count()):
		char* a = args_get(i)
		if (strcmp(a, c"--no-valgrind") == 0):
			valgrind = 0
			i = i + 1
			continue
		if (strcmp(a, c"--resume") == 0):
			st.resume = 1
			i = i + 1
			continue
		if (i + 1 >= args_count()): wo_fail(f"{a} needs a value (or is unknown)")
		char* v = args_get(i + 1)
		if (strcmp(a, c"--corpus") == 0): st.corpus = v
		elif (strcmp(a, c"--out") == 0): st.out = v
		elif (strcmp(a, c"--known") == 0): st.known_path = v
		elif (strcmp(a, c"--native") == 0): st.native = wo_words(v)
		elif (strcmp(a, c"--oracle") == 0): st.oracle = wo_words(v)
		elif (strcmp(a, c"--timeout-ms") == 0): st.timeout_ms = atoi(v)
		elif (strcmp(a, c"--only") == 0): st.only = v
		elif (strcmp(a, c"--jobs") == 0): jobs = atoi(v)
		elif (strcmp(a, c"--worker") == 0): worker = atoi(v)
		elif (strcmp(a, c"--runs") == 0): runs = atoi(v)
		else: wo_fail(f"unknown option {a}")
		i = i + 2
	if (jobs < 1): jobs = 1
	if (runs < 1): runs = 1
	if ((st.native.length == 0) || (st.oracle.length == 0)): wo_fail(c"--native and --oracle need a command")
	if (is_diff): return wo_diff(st, jobs, worker, args_get(0))
	return wo_bench(st, runs, valgrind)
