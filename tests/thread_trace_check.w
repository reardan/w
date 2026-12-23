/*
Checker for thread and task tracing (docs/projects/threads.md,
"Tracing"); tests/thread_trace_fixture.w declares the targets that run
it (thread_trace_test, thread_trace_64_test).

Usage (from the repository root, after bin/wexec and bin/wtrace exist):
  thread_trace_check FIXTURE TAG

FIXTURE is the compiled tests/thread_trace_fixture.w for one target and
TAG names its scratch directory, bin/thread_trace_TAG.d. Cases:

  unset      without W_TRACE_THREADS the clean run writes no file and
             prints what the traced run prints
  clean      the clean run's trace has as many locks as unlocks, nothing
             held or waiting at the end, and each thread's events in
             time order (read from bin/wtrace --json and --check)
  damaged    bin/wtrace leaves out an event that was half written when
             the file was made, and reads a file that was cut short
  deadlock   the two-thread deadlock, stopped by a timeout that first
             asks for the trace with SIGQUIT: bin/wtrace names the
             cycle, both mutexes and both functions
  tasks      the two-task deadlock on task mutexes
  trap       a failed assertion in a worker thread still leaves a trace
  crash      so does a fatal signal under the crash handler
  wexec      bin/wexec leaves the trace of a step it kills on timeout,
             as a nested run (the step is signaled) and as an outermost
             run (the step's process group is, so a program behind a
             relay process is reached)

Prints "thread_trace TAG: OK", or a FAIL line on stderr and exits 1.

The checker is also the relay of the wexec case: run as
`thread_trace_check --relay PROGRAM ARG` it starts PROGRAM and waits
for it. Every child is spawned through lib/process.w, no shell.
*/
import lib.lib
import lib.env
import lib.process
import lib.path
import lib.file
import lib.str
import lib.dir
import structures.json
import structures.string

char* self_path
char* fixture
char* tag
char* scratch
char* repo


void err(char* s):
	write(2, s, strlen(s))


void fail(char* what):
	err(c"thread_trace ")
	err(tag)
	err(c": FAIL: ")
	err(what)
	err(c"\n")
	exit(1)


void show(process_result* r):
	err(c"--- status ")
	err(itoa(r.status))
	err(c"\n--- stdout:\n")
	err(r.stdout_text)
	err(c"--- stderr:\n")
	err(r.stderr_text)


void fail_with(char* what, process_result* r):
	show(r)
	fail(what)


int has(char* text, char* needle):
	if (text == 0): return 0
	return index_of(text, needle) >= 0


void need(char* what, process_result* r, char* needle):
	if (has(r.stdout_text, needle) == 0): fail_with(strjoin(strjoin(what, c": stdout lacks: "), needle), r)


void need_err(char* what, process_result* r, char* needle):
	if (has(r.stderr_text, needle) == 0): fail_with(strjoin(strjoin(what, c": stderr lacks: "), needle), r)


# Copy of base without any "name=" entry.
char** env_without(char** base, char* name):
	int count = env_vector_count(base)
	char* vector = cast(char*, malloc((count + 1) * __word_size__))
	int out = 0
	for i in range(count):
		char* entry = env_entry_at(base, i)
		if (env_match_name(entry, name) < 0):
			save_word(vector + out * __word_size__, cast(int, entry))
			out = out + 1
	save_word(vector + out * __word_size__, 0)
	return cast(char**, vector)


# The environment of a traced run (trace != 0) or an untraced one.
char** trace_env(char* trace):
	char** env = env_without(env_without(env_current(), c"W_TRACE_THREADS"), c"W_TRACE_THREADS_EVENTS")
	if (trace != 0): env = env_copy_with(env, c"W_TRACE_THREADS", trace)
	return env


char* in_scratch(char* name):
	return path_join(scratch, name)


char** argv_of(char* a, char* b, char* c, char* d):
	int count = 1
	if (b != 0): count = 2
	if (c != 0): count = 3
	if (d != 0): count = 4
	char** argv = strv_new(count)
	strv_set(argv, 0, a)
	if (b != 0): strv_set(argv, 1, b)
	if (c != 0): strv_set(argv, 2, c)
	if (d != 0): strv_set(argv, 3, d)
	return argv


# SIGQUIT asks a traced program for its trace; half a second to write it.
int ask_for_trace(int pid):
	kill(pid, 3)
	return 500


# Run the fixture in one mode. timeout_ms > 0 is for a mode that hangs:
# the deadline asks for the trace, and the kill follows.
process_result* run_fixture(char* mode, char* trace, char* cwd, int timeout_ms):
	spawn_options* opts = spawn_options_new()
	opts.env = trace_env(trace)
	opts.cwd = cwd
	int limit = 60000
	if (timeout_ms > 0):
		opts.on_timeout = ask_for_trace
		limit = timeout_ms
	process_result* r = process_run(fixture, argv_of(fixture, mode, 0, 0), opts, 0, limit)
	if (r == 0): fail(strjoin(c"could not spawn the fixture for ", mode))
	if ((timeout_ms == 0) && (r.status == process_status_timeout)): fail_with(strjoin(c"the fixture hung in mode ", mode), r)
	return r


process_result* run_wtrace(char* option, char* value, char* trace):
	char** argv = argv_of(c"bin/wtrace", trace, 0, 0)
	if ((option != 0) && (value != 0)): argv = argv_of(c"bin/wtrace", option, value, trace)
	else if (option != 0): argv = argv_of(c"bin/wtrace", option, trace, 0)
	process_result* r = process_run(c"bin/wtrace", argv, 0, 0, 60000)
	if (r == 0): fail(c"could not spawn bin/wtrace")
	if (r.status == process_status_timeout): fail_with(c"bin/wtrace hung", r)
	return r


void need_file(char* what, char* path):
	if (path_exists(path) == 0): fail(strjoin(strjoin(what, c": no trace at "), path))


# The scratch directory must hold exactly the names in want (0 = none).
void need_names(char* what, char* want):
	list[char*] names = dir_names(scratch)
	int ok = 1
	if (want == 0):
		if (names.length != 0): ok = 0
	else:
		if (names.length != 1): ok = 0
		else if (strcmp(names[0], want) != 0): ok = 0
	if (ok == 0):
		err(c"--- scratch directory holds:\n")
		for char* name in names:
			err(name)
			err(c"\n")
		fail(what)


void forget(char* name):
	unlink(in_scratch(name))


char* clean_output():
	return c"clean: counter 400, tasks 55, task_run 0\n"


/* unset: the variable decides everything. Without it the program writes
nothing (it runs in the empty scratch directory, so a stray relative
file would show) and prints the same bytes as the traced run. */
void case_unset():
	process_result* plain = run_fixture(c"clean", 0, scratch, 0)
	if (plain.status != 0): fail_with(c"unset: the clean run failed", plain)
	if (strcmp(plain.stdout_text, clean_output()) != 0): fail_with(c"unset: unexpected stdout", plain)
	if (plain.stderr_length != 0): fail_with(c"unset: the untraced run wrote to stderr", plain)
	need_names(c"unset: the untraced run left a file behind", 0)

	process_result* empty = run_fixture(c"clean", c"", scratch, 0)
	if ((empty.status != 0) || (strcmp(empty.stdout_text, clean_output()) != 0) || (empty.stderr_length != 0)):
		fail_with(c"unset: an empty W_TRACE_THREADS changed the run", empty)
	need_names(c"unset: an empty W_TRACE_THREADS left a file behind", 0)

	process_result* traced = run_fixture(c"clean", in_scratch(c"clean.trace"), scratch, 0)
	if (traced.status != 0): fail_with(c"unset: the traced clean run failed", traced)
	if (strcmp(traced.stdout_text, plain.stdout_text) != 0): fail_with(c"unset: tracing changed stdout", traced)
	if (traced.stderr_length != 0): fail_with(c"unset: a normal exit with tracing wrote to stderr", traced)
	need_names(c"unset: the traced run should leave exactly clean.trace", c"clean.trace")
	process_result_free(plain)
	process_result_free(empty)
	process_result_free(traced)


int field_int(json_value* object, char* key):
	json_value* v = json_object_get(object, key)
	if ((v == 0) || (v.type != json_type_int())): fail(strjoin(c"clean: the --json report lacks the integer ", key))
	return v.int_value


char* field_text(json_value* object, char* key):
	json_value* v = json_object_get(object, key)
	if ((v == 0) || (v.type != json_type_string())): fail(strjoin(c"clean: the --json report lacks the string ", key))
	return v.string_value


json_value* field_list(json_value* object, char* key):
	json_value* v = json_object_get(object, key)
	if ((v == 0) || (v.type != json_type_array())): fail(strjoin(c"clean: the --json report lacks the list ", key))
	return v


/* clean: counted here from the --json timeline rather than taken from
wtrace's own --check line, which is asserted as well. */
void case_clean():
	char* trace = in_scratch(c"clean.trace")
	process_result* r = run_wtrace(c"--json", 0, trace)
	if (r.status != 0): fail_with(c"clean: bin/wtrace --json failed", r)
	json_value* report = json_parse(r.stdout_text)
	if ((report == 0) || (report.type != json_type_object())): fail_with(c"clean: --json did not print a JSON object", r)
	if (field_int(report, c"format_version") != 1): fail(c"clean: format_version is not 1")
	if (strcmp(field_text(report, c"written"), c"at exit") != 0): fail(c"clean: the trace was not written at exit")
	if (ends_with(field_text(report, c"program"), path_basename(fixture)) == 0): fail(c"clean: the trace does not name the fixture")
	if (field_int(report, c"events_torn") != 0): fail(c"clean: torn events in a trace written at exit")
	json_value* threads = field_list(report, c"threads")
	if (json_array_length(threads) != 5): fail_with(c"clean: expected 5 threads", r)
	int locks = 0
	int unlocks = 0
	int task_locks = 0
	int task_unlocks = 0
	int spawns = 0
	int exits = 0
	int finishes = 0
	for i in range(json_array_length(threads)):
		json_value* t = json_array_get(threads, i)
		json_value* timeline = field_list(t, c"timeline")
		if (json_array_length(timeline) != field_int(t, c"events_recorded")): fail(c"clean: --json without --limit left events out")
		if (json_array_length(field_list(t, c"holds")) != 0): fail(c"clean: a thread still holds a mutex")
		int before = -1
		int seq_before = 0
		for k in range(json_array_length(timeline)):
			json_value* e = json_array_get(timeline, k)
			int at = field_int(e, c"time_ns")
			int seq = field_int(e, c"seq")
			if ((at < before) || (seq != seq_before + 1)): fail(strjoin(c"clean: events out of order in thread ", itoa(i)))
			before = at
			seq_before = seq
			char* kind = field_text(e, c"kind")
			if (strcmp(kind, c"lock") == 0): locks = locks + 1
			if (strcmp(kind, c"unlock") == 0): unlocks = unlocks + 1
			if (strcmp(kind, c"task_lock") == 0): task_locks = task_locks + 1
			if (strcmp(kind, c"task_unlock") == 0): task_unlocks = task_unlocks + 1
			if (strcmp(kind, c"spawn") == 0): spawns = spawns + 1
			if (strcmp(kind, c"exit") == 0): exits = exits + 1
			if (strcmp(kind, c"task_finish") == 0): finishes = finishes + 1
	# 4 workers x (100 + 1) locks, the main thread's own, and one more
	# for each time its cond_wait returned.
	if ((locks != unlocks) || (locks < 405)): fail(strjoin(strjoin(strjoin(c"clean: ", itoa(locks)), c" locks but unlocks: "), itoa(unlocks)))
	if ((task_locks != 20) || (task_unlocks != 20)): fail(strjoin(c"clean: expected 20 task mutex locks and unlocks, locks: ", itoa(task_locks)))
	if ((spawns != 4) || (exits != 4) || (finishes != 2)): fail(c"clean: expected 4 spawns, 4 thread exits and 2 finished tasks")
	if (json_array_length(field_list(report, c"waiting")) != 0): fail(c"clean: something still waits at the end")
	if (json_array_length(field_list(report, c"deadlocks")) != 0): fail(c"clean: a deadlock in the clean run")
	process_result_free(r)

	r = run_wtrace(c"--check", 0, trace)
	if (r.status != 0): fail_with(c"clean: bin/wtrace --check failed", r)
	need(c"clean --check", r, c"trace check: ok (5 threads, ")
	need(c"clean --check", r, strjoin(strjoin(strjoin(strjoin(c" events in order, ", itoa(locks + task_locks)), c" locks, "), itoa(unlocks + task_unlocks)), c" unlocks)"))
	process_result_free(r)

	r = run_wtrace(c"--thread", c"1", trace)
	if (r.status != 0): fail_with(c"clean: bin/wtrace --thread 1 failed", r)
	need(c"clean --thread 1", r, c"thread 1 (tid ")
	need(c"clean --thread 1", r, c"spawned by thread 0, exited): ")
	need(c"clean --thread 1", r, c"unlock mutex counter_lock (0x")
	need(c"clean --thread 1", r, c"signal cond counter_changed (0x")
	if (has(r.stdout_text, c"thread 2 (tid ")): fail_with(c"clean: --thread 1 printed another thread", r)
	process_result_free(r)


void write_bytes(char* path, char* data, int length):
	int fd = open(path, 577, 420)
	if (fd < 0): fail(strjoin(c"cannot create ", path))
	if (write(fd, data, length) != length): fail(strjoin(c"short write to ", path))
	close(fd)


# The first bytes of the file at path (4 MiB at most), their number in
# *length.
char* read_bytes(char* path, int* length):
	int capacity = 4 * 1024 * 1024
	char* data = cast(char*, malloc(capacity))
	int fd = open(path, 0, 0)
	if (fd < 0): fail(strjoin(c"cannot open ", path))
	int n = 0
	while (n < capacity):
		int got = read(fd, data + n, capacity - n)
		if (got <= 0): break
		n = n + got
	close(fd)
	*length = n
	return data


# The little-endian word of `width` bytes at data[offset].
int word_at(char* data, int offset, int width):
	int v = 0
	for k in range(width): v = v * 256 + (data[offset + width - 1 - k] & 255)
	return v


/* damaged: the reader's side of a dump that raced a writer or was cut
short. An event whose two sequence tags differ was being written while
the dump copied it: it is left out and counted. A file that ends inside
a ring is read as far as it goes, and --check refuses it. */
void case_damaged():
	int length = 0
	char* data = read_bytes(in_scratch(c"clean.trace"), &length)
	int w = data[9]
	if (((w != 4) && (w != 8)) || (length < 8192)): fail(c"damaged: the clean trace has no sane header")
	if (word_at(data, 16, w) != 4096): fail(c"damaged: unexpected ring header size")
	if (word_at(data, 16 + w, w) != 12): fail(c"damaged: unexpected event size")
	int ring = 4096 + word_at(data, 16 + 7 * w, w) * w
	int slots = word_at(data, ring, w)
	if ((slots < 8) || (slots > 4096)): fail(c"damaged: unexpected slot count in the first ring")
	# The end tag of the main thread's last event, as if its first word
	# had been copied after the event was written and its last before.
	int last = ring + w + 4096 + (slots - 1) * 12 * w
	char[8] saved
	for k in range(w):
		saved[k] = data[last + 11 * w + k]
		data[last + 11 * w + k] = 0
	write_bytes(in_scratch(c"torn.trace"), data, length)
	for k in range(w): data[last + 11 * w + k] = saved[k]

	process_result* r = run_wtrace(c"--json", 0, in_scratch(c"torn.trace"))
	if (r.status != 0): fail_with(c"damaged: bin/wtrace failed on a torn event", r)
	json_value* report = json_parse(r.stdout_text)
	if ((report == 0) || (report.type != json_type_object())): fail_with(c"damaged: --json did not print a JSON object", r)
	if (field_int(report, c"events_torn") != 1): fail_with(c"damaged: expected one torn event", r)
	json_value* first = json_array_get(field_list(report, c"threads"), 0)
	if (field_int(first, c"events_recorded") != slots): fail(c"damaged: the first ring's event count changed")
	if (field_int(first, c"events_kept") != slots - 1): fail(c"damaged: the torn event was not left out")
	process_result_free(r)
	r = run_wtrace(0, 0, in_scratch(c"torn.trace"))
	if (r.status != 0): fail_with(c"damaged: bin/wtrace failed on a torn event", r)
	need(c"damaged", r, c"note: 1 events were being written during the dump and are left out")
	process_result_free(r)

	write_bytes(in_scratch(c"cut.trace"), data, length - 1000)
	r = run_wtrace(0, 0, in_scratch(c"cut.trace"))
	if (r.status != 0): fail_with(c"damaged: bin/wtrace failed on a truncated file", r)
	need(c"damaged", r, c"note: the file is truncated; some rings are missing")
	process_result_free(r)
	r = run_wtrace(c"--check", 0, in_scratch(c"cut.trace"))
	if (r.status != 1): fail_with(c"damaged: --check passed a truncated file", r)
	need(c"damaged", r, c"trace check: FAILED: the file is truncated")
	process_result_free(r)

	write_bytes(in_scratch(c"stub.trace"), data, 100)
	r = run_wtrace(0, 0, in_scratch(c"stub.trace"))
	if (r.status != 1): fail_with(c"damaged: bin/wtrace accepted a 100-byte file", r)
	need_err(c"damaged", r, c"wtrace: not a thread trace: the file is too short")
	process_result_free(r)
	free(data)
	forget(c"torn.trace")
	forget(c"cut.trace")
	forget(c"stub.trace")


/* The report of a deadlock between two holders, threads or tasks: the
one line, then where each holder took its lock and where it waits. */
void need_cycle(char* what, process_result* r, char* line, char* first_fn, char* second_fn):
	if (r.status != 0): fail_with(strjoin(what, c": bin/wtrace failed"), r)
	need(what, r, line)
	need(what, r, strjoin(strjoin(c"      at ", first_fn), c" ("))
	need(what, r, strjoin(strjoin(c"      at ", second_fn), c" ("))
	need(what, r, c"tests/thread_trace_fixture.w:")
	need(what, r, c" acquired ")
	need(what, r, c" waits at:")


# The address wtrace printed after `before`, as "0x..." up to `stop`.
char* address_after(process_result* r, char* before, int stop):
	int at = index_of(r.stdout_text, before)
	if (at < 0): fail_with(strjoin(c"no address after: ", before), r)
	int start = at + strlen(before)
	int end = start
	while ((r.stdout_text[end] != 0) && (r.stdout_text[end] != stop)): end = end + 1
	return substring(r.stdout_text, start, end)


void check_thread_deadlock(char* what, char* trace):
	process_result* r = run_wtrace(0, 0, trace)
	need_cycle(what, r, c"deadlock: thread 1 waits for mutex second_lock (0x", c"hold_first_then_second", c"hold_second_then_first")
	need(what, r, c") held by thread 2; thread 2 waits for mutex first_lock (0x")
	need(what, r, c") held by thread 1\n")
	need(what, r, c"thread 0 waits for thread 1 to exit")
	need(what, r, c"written: on SIGQUIT, ")
	need(what, r, c"  thread 1 acquired mutex first_lock (0x")
	need(what, r, c"  thread 2 acquired mutex second_lock (0x")
	process_result_free(r)

	r = run_wtrace(c"--check", 0, trace)
	if (r.status != 1): fail_with(strjoin(what, c": --check should fail on a deadlock"), r)
	need(what, r, c"trace check: FAILED: deadlock: thread 1 waits for mutex second_lock")
	process_result_free(r)


/* deadlock: the program never ends by itself, and main is blocked in
thread_join, so only the signal handler can write the trace. */
void case_deadlock():
	char* trace = in_scratch(c"deadlock.trace")
	process_result* r = run_fixture(c"deadlock", trace, 0, 1500)
	if (r.status != process_status_timeout): fail_with(c"deadlock: the fixture ended by itself", r)
	need_err(c"deadlock", r, strjoin(strjoin(c"thread trace written to ", trace), c" (read it with: bin/wtrace "))
	if (has(r.stdout_text, c"not reached")): fail_with(c"deadlock: the fixture got past its deadlock", r)
	process_result_free(r)
	need_file(c"deadlock", trace)
	check_thread_deadlock(c"deadlock", trace)

	# The JSON report carries the same cycle, with both stacks.
	r = run_wtrace(c"--json", 0, trace)
	json_value* report = json_parse(r.stdout_text)
	if ((report == 0) || (report.type != json_type_object())): fail_with(c"deadlock: --json did not print a JSON object", r)
	if (field_int(report, c"signal") != 3): fail(c"deadlock: the JSON report does not say SIGQUIT")
	json_value* cycles = field_list(report, c"deadlocks")
	if (json_array_length(cycles) != 1): fail_with(c"deadlock: expected one cycle in the JSON report", r)
	if (json_array_length(field_list(report, c"waiting")) != 3): fail_with(c"deadlock: expected three waiters in the JSON report", r)
	need(c"deadlock --json", r, c"\"function\":\"hold_first_then_second\"")
	need(c"deadlock --json", r, c"\"function\":\"hold_second_then_first\"")
	process_result_free(r)
	forget(c"deadlock.trace")


/* tasks: one scheduler, so task_run sees that nothing can run and
returns; the trace written at exit still shows who waits for whom. */
void case_tasks():
	char* trace = in_scratch(c"tasks.trace")
	process_result* r = run_fixture(c"task_deadlock", trace, 0, 0)
	if (r.status != 0): fail_with(c"tasks: the fixture failed", r)
	need(c"tasks", r, c"task_deadlock: task_run returned -35")
	process_result_free(r)
	need_file(c"tasks", trace)

	r = run_wtrace(0, 0, trace)
	need_cycle(c"tasks", r, c"deadlock: task 1 waits for task mutex 0x", c"task_first_then_second", c"task_second_then_first")
	# Task mutexes are heap objects without a name: the two addresses
	# must cross over between the two halves of the line.
	char* wanted_by_1 = address_after(r, c"deadlock: task 1 waits for task mutex ", ' ')
	char* wanted_by_2 = address_after(r, c" held by task 2; task 2 waits for task mutex ", ' ')
	if (strcmp(wanted_by_1, wanted_by_2) == 0): fail_with(c"tasks: both tasks wait for the same mutex", r)
	need(c"tasks", r, strjoin(strjoin(c"  task 1 acquired task mutex ", wanted_by_2), c" at:"))
	need(c"tasks", r, strjoin(strjoin(c"  task 2 acquired task mutex ", wanted_by_1), c" at:"))
	need(c"tasks", r, c" held by task 1\n")
	need(c"tasks", r, c"task 3 waits on channel 0x")
	need(c"tasks", r, c"written: at exit, ")
	process_result_free(r)
	forget(c"tasks.trace")


/* trap and crash: the worker dies holding first_lock, and the trace
says so. */
void check_died_holding(char* what, char* trace, char* written, char* function):
	need_file(what, trace)
	process_result* r = run_wtrace(c"--limit", c"0", trace)
	if (r.status != 0): fail_with(strjoin(what, c": bin/wtrace failed"), r)
	need(what, r, written)
	need(what, r, c"by thread 1\n")
	need(what, r, c"lock mutex first_lock (0x")
	need(what, r, c"thread 1 still holds mutex first_lock (0x")
	need(what, r, strjoin(strjoin(c"      at ", function), c" ("))
	process_result_free(r)


void case_trap():
	char* trace = in_scratch(c"trap.trace")
	process_result* r = run_fixture(c"trap", trace, 0, 0)
	if (r.status != 1): fail_with(c"trap: expected exit status 1", r)
	need_err(c"trap", r, c"trap: the worker's assertion failed")
	need_err(c"trap", r, c"at fail_holding_lock (")
	if (has(r.stdout_text, c"not reached")): fail_with(c"trap: the fixture got past the assertion", r)
	process_result_free(r)
	check_died_holding(c"trap", trace, c"written: at exit, ", c"fail_holding_lock")
	forget(c"trap.trace")


void case_crash():
	char* trace = in_scratch(c"crash.trace")
	process_result* r = run_fixture(c"crash", trace, 0, 0)
	if (r.status != 128 + 11): fail_with(c"crash: expected death by SIGSEGV", r)
	need_err(c"crash", r, c"fatal signal: SIGSEGV")
	need_err(c"crash", r, strjoin(c"thread trace written to ", trace))
	process_result_free(r)
	check_died_holding(c"crash", trace, c"written: on SIGSEGV, ", c"write_through_null")
	forget(c"crash.trace")


void write_file(char* path, char* text):
	if (file_write_text(path, text) == 0): fail(strjoin(c"cannot write ", path))


/* The manifest of the wexec case: `hung` runs the deadlock directly,
`relayed` behind this checker as a relay, `plain` is an untraced program
that hangs. The paths hold no character JSON would need escaped. */
char* hung_manifest():
	string_builder* sb = string_new()
	string_append(sb, c"{\"targets\": [\n")
	string_append(sb, c"{\"name\": \"hung\", \"steps\": [{\"cmd\": [\"")
	string_append(sb, fixture)
	string_append(sb, c"\", \"deadlock\"], \"env\": [\"W_TRACE_THREADS=")
	string_append(sb, in_scratch(c"hung.trace"))
	string_append(sb, c"\"], \"timeout_ms\": 1500}]},\n")
	string_append(sb, c"{\"name\": \"relayed\", \"steps\": [{\"cmd\": [\"")
	string_append(sb, self_path)
	string_append(sb, c"\", \"--relay\", \"")
	string_append(sb, fixture)
	string_append(sb, c"\", \"deadlock\"], \"env\": [\"W_TRACE_THREADS=")
	string_append(sb, in_scratch(c"relayed.trace"))
	string_append(sb, c"\"], \"timeout_ms\": 1500}]},\n")
	string_append(sb, c"{\"name\": \"plain\", \"steps\": [{\"cmd\": [\"sleep\", \"30\"], \"timeout_ms\": 400}]}\n")
	string_append(sb, c"]}\n")
	return sb.data


# bin/wexec on the scratch manifest. outermost == 0 runs it the way a
# test under ./wbuild does (WEXEC_LOCK_HELD set: no lock, no group of
# its own); outermost == 1 gives it a scratch lock file instead.
process_result* run_wexec(char* target, int outermost):
	char** env = env_without(trace_env(0), c"WEXEC_LOCK_HELD")
	if (outermost): env = env_copy_with(env, c"WEXEC_LOCK_FILE", in_scratch(c"wexec.lock"))
	else: env = env_copy_with(env, c"WEXEC_LOCK_HELD", c"1")
	spawn_options* opts = spawn_options_new()
	opts.env = env
	process_result* r = process_run(c"bin/wexec", argv_of(c"bin/wexec", c"-f", in_scratch(c"hung.json"), target), opts, 0, 60000)
	if (r == 0): fail(c"could not spawn bin/wexec")
	if (r.status == process_status_timeout): fail_with(strjoin(c"bin/wexec hung running ", target), r)
	return r


void check_wexec_trace(char* what, char* target, int outermost, char* trace_name):
	char* trace = in_scratch(trace_name)
	int started = process_monotonic_ms()
	process_result* r = run_wexec(target, outermost)
	int took = process_monotonic_ms() - started
	if (r.status == 0): fail_with(strjoin(what, c": bin/wexec passed a step that hangs"), r)
	need_err(what, r, strjoin(strjoin(c"target '", target), c"' step 1: command timed out after 1500 ms and was killed"))
	need_err(what, r, strjoin(strjoin(c"thread trace written to ", trace), c" (read it with: bin/wtrace "))
	# The limit, the half second for the trace, and slack for a busy host.
	if (took > 30000): fail_with(strjoin(what, c": the timeout took far longer than its limit"), r)
	process_result_free(r)
	need_file(what, trace)
	check_thread_deadlock(what, trace)
	forget(trace_name)


/* wexec: a step that hangs is asked for its trace before the kill, and
a step that has no trace to give times out as before. */
void case_wexec():
	write_file(in_scratch(c"hung.json"), hung_manifest())
	check_wexec_trace(c"wexec (nested)", c"hung", 0, c"hung.trace")
	check_wexec_trace(c"wexec (outermost)", c"hung", 1, c"hung.trace")
	check_wexec_trace(c"wexec (outermost, behind a relay)", c"relayed", 1, c"relayed.trace")

	for outermost in range(2):
		int started = process_monotonic_ms()
		process_result* r = run_wexec(c"plain", outermost)
		int took = process_monotonic_ms() - started
		if (r.status == 0): fail_with(c"wexec: bin/wexec passed an untraced step that hangs", r)
		need_err(c"wexec (untraced)", r, c"target 'plain' step 1: command timed out after 400 ms and was killed")
		if (has(r.stderr_text, c"thread trace")): fail_with(c"wexec: an untraced step reported a trace", r)
		if (took > 30000): fail_with(c"wexec: the untraced timeout took far longer than its limit", r)
		process_result_free(r)
	forget(c"hung.json")
	forget(c"wexec.lock")


# --relay PROGRAM ARG: run it and wait, as a test driver would.
int relay(char* program, char* arg):
	spawn_options* opts = spawn_options_new()
	process* p = process_spawn(program, argv_of(program, arg, 0, 0), opts)
	if (p == 0): return 1
	return process_wait(p)


int main(int argc, char** argv):
	if ((argc == 4) && (strcmp(argv[1], c"--relay") == 0)): return relay(argv[2], argv[3])
	if (argc != 3):
		err(c"usage: thread_trace_check FIXTURE TAG\n")
		return 2
	tag = argv[2]
	char* here = cast(char*, malloc(4096))
	if (getcwd(here, 4096) < 0): fail(c"cannot read the current directory")
	repo = here
	self_path = path_join(repo, argv[0])
	fixture = path_join(repo, argv[1])
	scratch = path_join(repo, strjoin(strjoin(c"bin/thread_trace_", tag), c".d"))
	dir_remove_all(scratch)
	if (mkdir(scratch, 493) < 0): fail(strjoin(c"cannot create ", scratch))

	case_unset()
	case_clean()
	case_damaged()
	forget(c"clean.trace")
	case_deadlock()
	case_tasks()
	case_trap()
	case_crash()
	case_wexec()
	need_names(c"a case left a file in the scratch directory", 0)
	dir_remove_all(scratch)
	print(c"thread_trace ")
	print(tag)
	println(c": OK")
	return 0
