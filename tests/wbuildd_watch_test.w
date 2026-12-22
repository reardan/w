# wbuild: tool=tools/wbuildd.w
# wbuild: tool=tools/test_map.w
# wbuild: tool=tools/wexec_main.w
/*
bin/wbuildd watch end to end (docs/projects/wbuildd.md, "Watch mode";
unit V1 of docs/projects/rattle_gap_plan.md).

The test builds a miniature checkout in a pid-scoped scratch root,
bin/wbuildd_watch_<pid>/, and moves into it: its own bin/ holds links to
the real bin/wv2, bin/wtest, bin/wexec and bin/wbuildd, and lib/,
structures/ and code_generator/ are links to the real trees, so a
scratch source's import closure is made of plain relative paths as it
is in a real checkout. The daemon is the test's own (--socket in the
scratch bin/, --idle-timeout-ms so a failed run cannot leave it behind)
and watches only that root, so nothing another target of a parallel
'./wbuild tests' saves reaches it. Targets come from a throwaway
manifest (-f), the isolation trick tests/wbuildd_build_test.w uses.

Covered, each on a watch client whose stdout and stderr are read
through pipes:

  watch TARGET...   the first run; a save in the import closure reruns
                    within one second (measured, best of a few saves)
                    and reports the new result; an idle watch uses no
                    CPU (client and daemon, /proc/<pid>/stat); a save
                    outside the closure costs a probe and no run; a new
                    file under an input directory joins the closure;
                    SIGINT ends the client with status 0 and leaves the
                    daemon running.
  a save during a run  two saves while a run is in flight produce
                    exactly one more run, which sees the last save.
  watch --changed   a save runs what bin/wtest changed selects for it;
                    a save that selects nothing says so.
  watch --check     the first batch is clean; an error introduced in an
                    imported module appears as a diagnostic followed by
                    the terminator record; the fix gives a clean batch;
                    a save outside the closure gives none; --once-after
                    ends the client.
  bin/wbuildd stop  ends a watch: the client exits 1 and says why.
  a replaced bin/wexec  makes the daemon stop for a restart: the client
                    connects again (auto-starting the next daemon) and
                    the watch goes on with the next run number.

No step sleeps for a fixed time and then expects something to have
happened: every wait polls the client's output (or the daemon's status)
up to a generous limit. The only fixed waits are the quiet periods
after which nothing more may have run.
*/
import lib.testing
import lib.process
import lib.file
import lib.env
import lib.time
import structures.string
import structures.json
import lib.str


const int wwt_limit_ms = 120000


char* wwt_socket():
	return c"bin/d.sock"


void wwt_write(char* path, char* text):
	assert1(file_write_text(path, text))


# Saves the way most editors do: the new text goes to a backup-style
# name ('<path>~', which no watch reacts to) and is renamed into place,
# so the save is one event however the machine is loaded. An in-place
# wwt_write is a truncation and a write, which a stalled test process
# could spread over two debounce windows (two runs where one is counted).
void wwt_save(char* path, char* text):
	char* staged = strjoin(path, c"~")
	wwt_write(staged, text)
	assert_equal(0, rename(staged, path))


char** wwt_argv(list[char*] words):
	char** v = strv_new(words.length)
	int i = 0
	for char* word in words:
		strv_set(v, i, word)
		i = i + 1
	return v


list[char*] wwt_words(char* text):
	list[char*] words = new list[char*]
	for char* word in split(text, ' '):
		if (word[0] != 0): words.push(word)
	return words


# 'bin/wbuildd --socket bin/d.sock <args>', run to completion.
process_result* wwt_tool(char* args):
	list[char*] words = wwt_words(strjoin(strjoin(strjoin(c"bin/wbuildd --socket ", wwt_socket()), c" "), args))
	process_result* result = process_run(words[0], wwt_argv(words), 0, 0, wwt_limit_ms)
	assert1(result != 0)
	return result


int wwt_status_int(char* key):
	process_result* r = wwt_tool(c"status --json")
	if (r.status != 0): print(r.stderr_text)
	assert_equal(0, r.status)
	json_value* v = json_parse(r.stdout_text)
	assert1(v != 0)
	json_value* field = json_object_get(v, key)
	assert1(field != 0)
	int n = field.int_value
	json_free(v)
	process_result_free(r)
	return n


# Polls the daemon's status until key is at least want.
void wwt_status_reaches(char* key, int want):
	int waited = 0
	while (wwt_status_int(key) < want):
		if (waited > wwt_limit_ms):
			println(key)
			asserts(c"the daemon's status never reached the expected count", 0)
		process_sleep_ms(20)
		waited = waited + 20


# Polls until no watch child (run or probe) is in flight.
void wwt_settle():
	int waited = 0
	while (wwt_status_int(c"builds_active") != 0):
		asserts(c"a watch child never finished", waited < wwt_limit_ms)
		process_sleep_ms(20)
		waited = waited + 20


/* ---- a watch client whose output is read while it runs ---- */

struct wwt_client:
	process* p
	process_capture* out
	process_capture* err
	int out_open
	int err_open


# flags go before 'watch' (--no-autostart, or nothing); env 0 inherits.
wwt_client* wwt_watch_with(char* flags, char* args, char** env):
	string_builder* line = string_new()
	string_append(line, c"bin/wbuildd --socket ")
	string_append(line, wwt_socket())
	string_append_char(line, ' ')
	string_append(line, flags)
	string_append(line, c" watch ")
	string_append(line, args)
	list[char*] words = wwt_words(line.data)
	spawn_options* opts = spawn_options_new()
	opts.env = env
	opts.stdin_mode = process_null
	opts.stdout_mode = process_pipe
	opts.stderr_mode = process_pipe
	wwt_client* c = new wwt_client()
	c.p = process_spawn(words[0], wwt_argv(words), opts)
	assert1(c.p != 0)
	c.out = new process_capture()
	c.err = new process_capture()
	process_capture_init(c.out)
	process_capture_init(c.err)
	c.out_open = 1
	c.err_open = 1
	return c


wwt_client* wwt_watch(char* args):
	return wwt_watch_with(c"--no-autostart", args, 0)


# Reads whatever the client printed, waiting at most wait_ms for some.
void wwt_pump(wwt_client* c, int wait_ms):
	char* fds = cast(char*, malloc(2 * 8))
	int n = 0
	int out_slot = -1
	int err_slot = -1
	if (c.out_open):
		out_slot = n
		process_pollfd_set(fds, n, c.p.stdout_fd, 1)
		n = n + 1
	if (c.err_open):
		err_slot = n
		process_pollfd_set(fds, n, c.p.stderr_fd, 1)
		n = n + 1
	if (n == 0):
		process_sleep_ms(wait_ms)
		free(fds)
		return
	int ready = poll(cast(int*, fds), n, wait_ms)
	if (ready > 0):
		if (out_slot >= 0):
			if (process_pollfd_revents(fds, out_slot) != 0):
				if (process_capture_read(c.out, c.p.stdout_fd) <= 0): c.out_open = 0
		if (err_slot >= 0):
			if (process_pollfd_revents(fds, err_slot) != 0):
				if (process_capture_read(c.err, c.p.stderr_fd) <= 0): c.err_open = 0
	free(fds)


char* wwt_out(wwt_client* c):
	return process_capture_take(c.out)


char* wwt_err(wwt_client* c):
	return process_capture_take(c.err)


void wwt_dump(wwt_client* c):
	println(c"--- the watch client's stdout:")
	println(wwt_out(c))
	println(c"--- the watch client's stderr:")
	println(wwt_err(c))
	process_result* log = process_run(c"bin/wbuildd", wwt_argv(wwt_words(c"bin/wbuildd --socket bin/d.sock status --json")), 0, 0, 10000)
	if (log != 0): println(log.stdout_text)
	char* text = file_read_text(c"bin/d.log")
	if (text != 0): println(text)


# Waits until needle shows in the client's stdout (stream 1) or stderr
# (stream 2). Returns the milliseconds waited; fails the test at the limit.
int wwt_wait(wwt_client* c, int stream, char* needle):
	int started = time_monotonic_ms()
	while (1):
		char* text = wwt_out(c)
		if (stream == 2): text = wwt_err(c)
		if (contains(text, needle)): return time_monotonic_ms() - started
		if (time_monotonic_ms() - started > wwt_limit_ms):
			print(c"never printed: ")
			println(needle)
			wwt_dump(c)
			asserts(c"the watch client did not print what was expected", 0)
		wwt_pump(c, 5)


# Waits until needle shows in the client's stdout after marker (which
# is already there).
void wwt_wait_after(wwt_client* c, char* marker, char* needle):
	int started = time_monotonic_ms()
	while (1):
		char* text = wwt_out(c)
		int at = index_of(text, marker)
		assert1(at >= 0)
		if (contains(text + at, needle)): return
		if (time_monotonic_ms() - started > wwt_limit_ms):
			print(c"never printed: ")
			println(needle)
			wwt_dump(c)
			asserts(c"the watch client did not print what was expected", 0)
		wwt_pump(c, 5)


# Reads for quiet_ms, so that anything a spurious run prints is in.
void wwt_quiet(wwt_client* c, int quiet_ms):
	int started = time_monotonic_ms()
	while (time_monotonic_ms() - started < quiet_ms): wwt_pump(c, 20)


void wwt_expect(wwt_client* c, char* text, char* needle):
	if (contains(text, needle) == 0):
		print(c"missing: ")
		println(needle)
		wwt_dump(c)
		asserts(c"the watch client's output lacks an expected line", 0)


void wwt_reject(wwt_client* c, char* text, char* needle):
	if (contains(text, needle)):
		print(c"unexpected: ")
		println(needle)
		wwt_dump(c)
		asserts(c"the watch client printed a line it must not", 0)


# Ends the client with sig and returns its exit status.
int wwt_finish(wwt_client* c, int sig):
	process_kill(c.p, sig)
	int waited = 0
	int status = process_try_wait(c.p)
	while (status == process_status_running):
		if (waited > wwt_limit_ms):
			wwt_dump(c)
			asserts(c"the watch client did not exit", 0)
		wwt_pump(c, 10)
		waited = waited + 10
		status = process_try_wait(c.p)
	return status


# utime + stime of a process, in clock ticks (/proc/<pid>/stat fields 14
# and 15; the command name, field 2, may hold spaces, so count from the
# closing parenthesis).
int wwt_cpu_ticks(int pid):
	char* path = strjoin(strjoin(c"/proc/", itoa(pid)), c"/stat")
	int fd = open(path, 0, 0)
	assert1(fd >= 0)
	char* buf = cast(char*, malloc(4096))
	int n = read(fd, buf, 4095)
	close(fd)
	assert1(n > 0)
	buf[n] = 0
	int close_paren = rindex_of(buf, c")")
	assert1(close_paren > 0)
	list[char*] fields = wwt_words(buf + close_paren + 1)
	assert1(fields.length > 13)
	return atoi(fields[11]) + atoi(fields[12])


/* ---- the scratch checkout ---- */

char* wwt_root_cache
char* wwt_root():
	if (wwt_root_cache == 0): wwt_root_cache = strjoin(c"bin/wbuildd_watch_", itoa(getpid()))
	return wwt_root_cache


char* wwt_helper(char* text):
	return strjoin(strjoin(c"char* helper():\n\treturn c\"", text), c"\"\n")


char* wwt_manifest():
	string_builder* s = string_new()
	string_append(s, c"{\n\t\"dirs\": [\"bin\"],\n\t\"targets\": [\n")
	# a: compiles a.w (which imports helper.w) and runs it.
	string_append(s, c"\t\t{\"name\": \"a\", \"inputs\": [\"a.w\"], \"outputs\": [\"bin/a\"], \"steps\": [")
	string_append(s, c"{\"cmd\": [\"bin/wv2\", \"a.w\", \"-o\", \"bin/a\"]}, {\"cmd\": [\"bin/a\"]}]},\n")
	# data: lists an input directory, so a new file there changes its key.
	string_append(s, c"\t\t{\"name\": \"data\", \"inputs\": [\"data/\"], \"steps\": [{\"cmd\": [\"ls\", \"data\"]}]},\n")
	# slow: takes a second, so saves can land while it runs.
	string_append(s, c"\t\t{\"name\": \"slow\", \"inputs\": [\"slow.txt\"], \"steps\": [")
	string_append(s, c"{\"cmd\": [\"cat\", \"slow.txt\"]}, {\"cmd\": [\"sleep\", \"1\"]}]}\n")
	string_append(s, c"\t]\n}\n")
	char* text = s.data
	free(s)
	return text


void wwt_remove_root():
	process_result* gone = process_run(process_which(c"rm"), wwt_argv(wwt_words(strjoin(c"rm -rf ", wwt_root()))), 0, 0, 60000)
	assert1(gone != 0)
	process_result_free(gone)


# Builds the scratch root and moves into it; every later path is
# relative to it.
void wwt_enter_root():
	wwt_remove_root()
	assert_equal(0, mkdir(wwt_root(), 493))
	assert_equal(0, chdir(wwt_root()))
	assert_equal(0, mkdir(c"bin", 493))
	assert_equal(0, mkdir(c"data", 493))
	for char* tool in wwt_words(c"wv2 wtest wexec wbuildd"):
		assert_equal(0, symlink(strjoin(c"../../", tool), strjoin(c"bin/", tool)))
	for char* tree in wwt_words(c"lib structures code_generator"):
		assert_equal(0, symlink(strjoin(c"../../", tree), tree))
	wwt_write(c"a.w", c"import lib.lib\nimport helper\n\n\nint main():\n\tprintln(helper())\n\treturn 0\n")
	wwt_write(c"helper.w", wwt_helper(c"helped"))
	wwt_write(c"other.w", c"int other():\n\treturn 1\n")
	wwt_write(c"data/one.txt", c"one\n")
	wwt_write(c"slow.txt", c"slow 1\n")
	wwt_write(c"notes.txt", c"notes\n")
	wwt_write(c"manifest.json", wwt_manifest())


void wwt_start_daemon():
	process_result* started = wwt_tool(c"start --no-prewarm --log bin/d.log --idle-timeout-ms 300000")
	if (started.status != 0):
		print(started.stderr_text)
		print(file_read_text(c"bin/d.log"))
	assert_equal(0, started.status)
	process_result_free(started)


/* ---- the scenarios ---- */

# "wbuildd watch: run N: saved helper.w; started after 104 ms": the 104.
int wwt_started_after(wwt_client* c, char* run_note):
	char* text = wwt_err(c)
	int at = index_of(text, run_note)
	assert1(at >= 0)
	int after = index_of(text + at, c"started after ")
	assert1(after >= 0)
	return atoi(text + at + after + 14)


void wwt_targets():
	println(c"watch TARGET...")
	wwt_client* c = wwt_watch(c"-f manifest.json a data")
	wwt_wait(c, 1, c"wbuildd watch: run 1: passed, 2 targets (2 ran, 0 cached)")
	wwt_expect(c, wwt_out(c), c"helped\n")
	wwt_expect(c, wwt_out(c), c"one.txt\n")
	wwt_expect(c, wwt_err(c), c"wbuildd watch: run 1\n")
	assert_equal(1, wwt_status_int(c"watches"))

	# Idle: neither the client nor the daemon runs while nothing is saved.
	int daemon = wwt_status_int(c"pid")
	process_sleep_ms(300)
	int client_before = wwt_cpu_ticks(c.p.pid)
	int daemon_before = wwt_cpu_ticks(daemon)
	process_sleep_ms(1500)
	int client_idle = wwt_cpu_ticks(c.p.pid) - client_before
	int daemon_idle = wwt_cpu_ticks(daemon) - daemon_before
	print_int(c"idle for 1500 ms; client CPU ticks: ", client_idle)
	print_int(c"idle for 1500 ms; daemon CPU ticks: ", daemon_idle)
	assert_equal(0, client_idle)
	assert1(daemon_idle <= 1)

	# A save inside a's import closure: the rerun starts within a second.
	# A loaded machine can delay any single save, so a few are tried and
	# the best one counts; every one must still rerun and pass.
	int run = 1
	int best = wwt_limit_ms
	int best_daemon = wwt_limit_ms
	while ((run < 6) && (best >= 1000)):
		run = run + 1
		char* text = strjoin(c"helped again ", itoa(run))
		char* note = strjoin(strjoin(c"wbuildd watch: run ", itoa(run)), c": saved helper.w")
		int saved_at = time_monotonic_ms()
		wwt_save(c"helper.w", wwt_helper(text))
		wwt_wait(c, 2, note)
		int latency = time_monotonic_ms() - saved_at
		wwt_wait(c, 1, strjoin(strjoin(c"wbuildd watch: run ", itoa(run)), c": passed, 2 targets (1 ran, 1 cached)"))
		wwt_expect(c, wwt_out(c), strjoin(text, c"\n"))
		int inside = wwt_started_after(c, note)
		print_int(c"save to 'run started', as the test saw it (ms): ", latency)
		print_int(c"save to fork, as the daemon measured it (ms): ", inside)
		if (latency < best): best = latency
		if (inside < best_daemon): best_daemon = inside
	print_int(c"best save-to-rerun latency (ms): ", best)
	assert1(best < 1000)
	assert1(best_daemon < 1000)

	# A save outside every closure: a probe looks at the cache keys and
	# nothing runs.
	wwt_settle()
	int runs = wwt_status_int(c"watch_runs")
	int probes = wwt_status_int(c"watch_probes")
	wwt_save(c"notes.txt", c"more notes\n")
	wwt_status_reaches(c"watch_probes", probes + 1)
	wwt_settle()
	wwt_quiet(c, 300)
	assert_equal(runs, wwt_status_int(c"watch_runs"))
	wwt_reject(c, wwt_err(c), strjoin(strjoin(c"wbuildd watch: run ", itoa(run + 1)), c":"))

	# A new file under data's input directory joins the closure. (Written
	# in place: creation, write and close. Should a stall split them over
	# two bursts, the first of the two runs already lists the file.)
	wwt_write(c"data/two.txt", c"two\n")
	run = run + 1
	wwt_wait(c, 1, strjoin(strjoin(c"wbuildd watch: run ", itoa(run)), c": passed, 2 targets (1 ran, 1 cached)"))
	wwt_expect(c, wwt_out(c), c"two.txt\n")
	wwt_expect(c, wwt_err(c), strjoin(strjoin(c"wbuildd watch: run ", itoa(run)), c": saved data/two.txt"))

	# Ctrl-C: a clean exit, and the daemon stays.
	assert_equal(0, wwt_finish(c, sigint))
	int waited = 0
	while (wwt_status_int(c"watches") != 0):
		asserts(c"the daemon kept a watch whose client is gone", waited < wwt_limit_ms)
		process_sleep_ms(20)
		waited = waited + 20


void wwt_save_during_run():
	println(c"a save during a run")
	wwt_client* c = wwt_watch(c"-f manifest.json slow")
	wwt_wait(c, 1, c"wbuildd watch: run 1: passed, 1 target (1 ran, 0 cached)")
	wwt_save(c"slow.txt", c"slow 2\n")
	wwt_wait(c, 2, c"wbuildd watch: run 2: saved slow.txt")
	# Run 2 has read slow.txt (its cache key and its first step) once it
	# echoes the second step, which sleeps for a second: both saves land
	# while it runs, more than a debounce window apart.
	wwt_wait_after(c, c"wbuildd watch: run 1: passed", c"$ sleep 1\n")
	wwt_save(c"slow.txt", c"slow 3\n")
	process_sleep_ms(150)
	wwt_save(c"slow.txt", c"slow 4\n")
	wwt_wait(c, 1, c"wbuildd watch: run 2: passed")
	wwt_wait(c, 1, c"wbuildd watch: run 3: passed, 1 target (1 ran, 0 cached)")
	# ... and the one extra run saw the last of them.
	char* out = wwt_out(c)
	int third = index_of(out, c"wbuildd watch: run 2: passed")
	wwt_expect(c, out + third, c"slow 4\n")
	wwt_reject(c, out + third, c"slow 3\n")
	# Exactly one more: nothing else starts.
	wwt_settle()
	wwt_quiet(c, 1500)
	wwt_settle()
	wwt_reject(c, wwt_err(c), c"wbuildd watch: run 4")
	wwt_reject(c, wwt_out(c), c"wbuildd watch: run 4")
	assert_equal(143, wwt_finish(c, sigterm))


void wwt_changed():
	println(c"watch --changed")
	int watches = wwt_status_int(c"watches")
	wwt_client* c = wwt_watch(c"--changed -f manifest.json")
	wwt_wait(c, 2, c"wbuildd watch: watching")
	wwt_status_reaches(c"watches", watches + 1)
	# Nothing runs until something is saved.
	wwt_reject(c, wwt_err(c), c"wbuildd watch: run 1")
	wwt_save(c"helper.w", wwt_helper(c"helped by changed"))
	wwt_wait(c, 2, c"wbuildd watch: run 1: saved helper.w")
	wwt_wait(c, 1, c"wbuildd watch: run 1: passed, 1 target (1 ran, 0 cached)")
	wwt_expect(c, wwt_out(c), c"wexec: target a\n")
	wwt_expect(c, wwt_out(c), c"helped by changed\n")
	wwt_reject(c, wwt_out(c), c"wexec: target slow")
	# A file no target reads selects nothing.
	wwt_save(c"notes.txt", c"notes again\n")
	wwt_wait(c, 1, c"wbuildd watch: run 2: passed, 0 targets (nothing selected)")
	assert_equal(0, wwt_finish(c, sigint))


# The terminator record of batch run, parsed; fails when it is absent.
json_value* wwt_terminator(wwt_client* c, int run):
	char* needle = strjoin(strjoin(c"{\"watch\":\"done\",\"file\":\"a.w\",\"run\":", itoa(run)), c",")
	wwt_wait(c, 1, needle)
	char* out = wwt_out(c)
	int at = index_of(out, needle)
	int end = at
	while ((out[end] != 10) && (out[end] != 0)): end = end + 1
	# The record must be complete: the batch is one write.
	assert_equal(10, out[end])
	json_value* record = json_parse(substring(out, at, end))
	assert1(record != 0)
	return record


int wwt_field(json_value* record, char* key):
	json_value* field = json_object_get(record, key)
	assert1(field != 0)
	return field.int_value


void wwt_check():
	println(c"watch --check")
	wwt_save(c"helper.w", wwt_helper(c"helped"))
	wwt_client* c = wwt_watch(c"--check --once-after=5 a.w")
	json_value* first = wwt_terminator(c, 1)
	assert_equal(0, wwt_field(first, c"errors"))
	assert_equal(0, wwt_field(first, c"warnings"))
	assert_equal(0, wwt_field(first, c"status"))
	wwt_reject(c, wwt_out(c), c"\"severity\"")

	# An error introduced in the imported module: a diagnostic, then the
	# terminator that counts it.
	int saved_at = time_monotonic_ms()
	wwt_save(c"helper.w", c"char* helper():\n\treturn nope\n")
	json_value* broken = wwt_terminator(c, 2)
	print_int(c"save to diagnostics batch (ms): ", time_monotonic_ms() - saved_at)
	assert_equal(1, wwt_field(broken, c"errors"))
	assert_equal(1, wwt_field(broken, c"status"))
	char* out = wwt_out(c)
	int batch = index_of(out, c"\"run\":1,")
	int diagnostic = index_of(out + batch, c"\"severity\": \"error\"")
	int terminator = index_of(out + batch, c"\"run\":2,")
	assert1(diagnostic > 0)
	# The diagnostic comes before its batch's terminator.
	assert1(diagnostic < terminator)
	wwt_expect(c, out + batch, c"Cannot find symbol: 'nope'")
	wwt_expect(c, out + batch, c"helper.w")

	# The fix: a clean batch.
	wwt_save(c"helper.w", wwt_helper(c"helped"))
	json_value* fixed = wwt_terminator(c, 3)
	assert_equal(0, wwt_field(fixed, c"errors"))
	assert_equal(0, wwt_field(fixed, c"status"))
	out = wwt_out(c)
	wwt_reject(c, out + index_of(out, c"\"run\":2,"), c"\"severity\"")

	# A source outside a.w's closure: no batch.
	int runs = wwt_status_int(c"watch_runs")
	wwt_save(c"other.w", c"int other():\n\treturn 2\n")
	wwt_quiet(c, 700)
	assert_equal(runs, wwt_status_int(c"watch_runs"))
	wwt_reject(c, wwt_out(c), c"\"run\":4,")

	# The file itself, with a warning this time (spaces for a tab).
	wwt_save(c"a.w", c"import lib.lib\nimport helper\n\n\nint main():\n\tprintln(helper())\n    return 0\n")
	json_value* warned = wwt_terminator(c, 4)
	assert1(wwt_field(warned, c"warnings") >= 1)
	wwt_save(c"a.w", c"import lib.lib\nimport helper\n\n\nint main():\n\tprintln(helper())\n\treturn 0\n")
	json_value* last = wwt_terminator(c, 5)
	assert_equal(0, wwt_field(last, c"errors"))
	assert_equal(0, wwt_field(last, c"warnings"))

	# --once-after=5 (the test aid): the client leaves by itself.
	int waited = 0
	int status = process_try_wait(c.p)
	while (status == process_status_running):
		asserts(c"--once-after did not end the watch", waited < wwt_limit_ms)
		wwt_pump(c, 10)
		waited = waited + 10
		status = process_try_wait(c.p)
	assert_equal(0, status)


void wwt_stop_ends_watch():
	println(c"bin/wbuildd stop ends a watch")
	wwt_client* c = wwt_watch(c"--check a.w")
	wwt_terminator(c, 1)
	process_result* stopped = wwt_tool(c"stop")
	assert_equal(0, stopped.status)
	process_result_free(stopped)
	int waited = 0
	int status = process_try_wait(c.p)
	while (status == process_status_running):
		asserts(c"the watch outlived its daemon", waited < wwt_limit_ms)
		wwt_pump(c, 10)
		waited = waited + 10
		status = process_try_wait(c.p)
	wwt_quiet(c, 50)
	assert_equal(1, status)
	wwt_expect(c, wwt_err(c), c"wbuildd watch: the daemon stopped")


# The daemon stops when its executor (bin/wexec) or its own binary is
# rebuilt, which a watched run can do itself. The client then connects
# again -- here to a daemon it auto-starts -- and the watch goes on,
# counting its runs where it left off.
void wwt_reconnects():
	println(c"a replaced bin/wexec: the watch connects again")
	# Auto-start only happens in a checkout root.
	wwt_write(c"build.base.json", c"{\"targets\": []}\n")
	char** env = env_copy_with(env_current(), c"WBUILDD_PREWARM", c"0")
	env = env_copy_with(env, c"WBUILDD_IDLE_TIMEOUT_MS", c"300000")
	wwt_client* c = wwt_watch_with(c"", c"--check a.w", env)
	wwt_terminator(c, 1)
	int first = wwt_status_int(c"pid")
	assert_equal(0, unlink(c"bin/wexec"))
	assert_equal(0, symlink(c"../../wexec", c"bin/wexec"))
	wwt_wait(c, 2, c"wbuildd watch: the daemon's binary was replaced; connecting again")
	wwt_terminator(c, 2)
	assert1(wwt_status_int(c"pid") != first)
	assert_equal(1, wwt_status_int(c"watches"))
	assert_equal(0, wwt_finish(c, sigint))
	process_result* stopped = wwt_tool(c"stop")
	assert_equal(0, stopped.status)
	process_result_free(stopped)


void test_wbuildd_watch():
	wwt_enter_root()

	# A watch names what it watches; nothing is contacted for a usage error.
	process_result* usage = wwt_tool(c"--no-autostart watch")
	assert_equal(2, usage.status)
	assert_contains(usage.stderr_text, c"usage: wbuildd watch")
	process_result_free(usage)
	process_result* nothing = wwt_tool(c"--no-autostart watch -f manifest.json a")
	assert_equal(2, nothing.status)
	assert_contains(nothing.stderr_text, c"no daemon is listening")
	process_result_free(nothing)

	wwt_start_daemon()
	wwt_targets()
	wwt_save_during_run()
	wwt_changed()
	wwt_check()
	wwt_stop_ends_watch()
	wwt_reconnects()

	assert_equal(0, chdir(c"../.."))
	wwt_remove_root()
