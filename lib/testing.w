/*
Test runner for `test_*` functions (docs/testing.md).

A program that imports lib.testing gets this file's main(): the
compiler synthesizes __w_test_main, which calls __w_run_tests(name, fn)
once per zero-argument test_* function in definition order, and
__w_run_tests runs each one. A failing assertion (lib/assert.w) prints
its message and a stack trace, reports the completed tests in a
summary, and exits 1 at once.

Controls, all optional (output with isolation off and no other control
is the historical format, plus one "Summary:" line before "All tests
passed!"):

  W_TEST_FILTER=sub[,sub...]   run only tests whose name contains one of
  --filter sub[,sub...]        the comma-separated substrings; the others
  --filter=sub[,sub...]        are counted as skipped. A filter that
                               matches no test fails the run (a typo
                               must not pass silently). The argv form
                               wins over the environment.
  --shard I/N                  run definition indices congruent to I modulo N
  --shard=I/N                  (zero-based, before filtering). Empty shards fail.
  --list                       print the test names (after filtering),
                               one per line, and run nothing.
  W_TEST_LEAKS=1               leak check: run under the guard-page debug
                               allocator (lib/memory_debug.w) and fail a
                               test that returns with heap blocks it
                               allocated still live. The remaining tests
                               still run; the summary names the leakers.
                               W_DEBUG_ALLOC=1 alone keeps its old meaning
                               (overflow/use-after-free trapping, no leak
                               verdict).
  W_TEST_ISOLATE=1|0           process per test: fork before each test, run
  --isolate                    it in the child and wait for it. A failed
  --isolate=on|off             assertion, a fatal signal or a timeout fails
                               that one test and the next still runs; the
                               summary names every failing test and how it
                               failed. This is the default on Linux
                               (testing_default_isolate below says exactly
                               when). --isolate=off or W_TEST_ISOLATE=0
                               selects the single-process mode, which
                               exits at the first failed assertion: use it
                               to step through a test under a debugger.
                               The argv form wins over the environment.
                               Asked for where there is no fork (Windows,
                               wasm), one line says so and the tests run
                               in one process.
  W_TEST_TIMEOUT_MS=MS         per-test deadline under isolation (default
  --test-timeout MS            300000; 0 = none). The child is killed and
  --test-timeout=MS            the test recorded as timed out.

Per-file hooks: when the program defines the zero-argument functions
testing_file_setup() and testing_file_teardown(), the runner calls the
first once before the first test it runs and the second once after the
last, both in its own process. What the setup establishes is inherited
by every isolated child, and is simply there in the single-process
mode. They are not tests and are not counted.

expect_trap(function, text) and expect_exit(function, status) (lib/expect_trap.w)
run one function in a forked child and assert that it trapped with that
text or exited with that status; both work in either mode.

With isolation off the output is the historical format, byte for byte.

Arguments other than --filter/--shard/--list/--isolate/--test-timeout are
left alone, so tests that read their own argv (x25519_test's
--iterated-1000) keep working.
*/
import lib.lib
import lib.assert
import lib.crash
import lib.format
import lib.env
import lib.ci_skip
import lib.forked_child
import lib.expect_trap


# Floats within 0.0001 of each other.
void assert_near(float want, float got):
	float diff = want - got
	if (diff < 0.0): diff = 0.0 - diff
	if (diff > 0.0001):
		print2(c"Assertion failed. wanted float(")
		print2(ftoa(want))
		print2(c") got float(")
		print2(ftoa(got))
		println2(c")")
		print_stack_trace()
		assert_failure_exit()


# Synthesized by the compiler at the end of every batch compilation that
# defines __w_run_tests below: one __w_run_tests(name, fn) call per
# defined zero-argument test_* function, in definition order
# (compiler/test_registry.w, issue #147). No binary introspection is
# involved, so discovery works identically on ELF, Mach-O, and PE
# output and survives stripped binaries.
void __w_test_main();


char* testing_filter        # comma-separated substrings, 0 = run all
int testing_shard_count     # 0 = unsharded; positive N from --shard I/N
int testing_shard_index     # zero-based I
int testing_test_index      # definition ordinal, including filtered tests
int testing_list_only       # --list: print names, run nothing
int testing_leak_check      # W_TEST_LEAKS: per-test leak verdicts
int testing_passed
int testing_skipped
int testing_leaked          # tests that failed the leak check
int testing_assert_failed
char* testing_current_test
char* testing_leakers       # their names, ", "-joined (0 when none)
int testing_isolate         # a forked process per test (--isolate / W_TEST_ISOLATE, or the default)
int testing_isolate_asked   # 1 when argv or the environment chose the mode, 0 when the default did
int testing_timeout_ms      # per-test deadline under isolation (0 = none)
int testing_isolate_failed  # isolated tests that failed other than by leaking
char* testing_failures      # one "  name: how" line per such test (0 when none)
char* testing_report_buffer # what an isolated child wrote to its report pipe
int testing_report_fd       # in an isolated child: the report pipe's write end
int testing_capability_skipped # tests that called test_skip (lib/ci_skip.w) and carried on
char* testing_setup_name    # the program's testing_file_setup, when it defines one
int testing_setup_fn        # its address; 0 once it has run (or when there is none)
int testing_started         # tests that were run (not filtered out, not just listed)


# Does name contain needle[0..needle_len)?
int testing_contains(char* name, char* needle, int needle_len):
	if (needle_len == 0): return 1
	int i = 0
	while (name[i] != 0):
		int j = 0
		while ((j < needle_len) && (name[i + j] != 0) && (name[i + j] == needle[j])): j = j + 1
		if (j == needle_len): return 1
		i = i + 1
	return 0


int testing_has_prefix(char* s, char* prefix):
	int i = 0
	while (prefix[i] != 0):
		if (s[i] != prefix[i]): return 0
		i = i + 1
	return 1


# Parse strictly, with the same limit on every target. Do not let overflowing
# shard counts wrap into a valid selection on 32-bit hosts.
int testing_parse_shard(char* value):
	int[2] parts
	int pos = 0
	for part in range(2):
		int start = pos
		int number = 0
		while (value[pos] >= '0' && value[pos] <= '9'):
			int digit = value[pos] - '0'
			if (number > 214748364 || (number == 214748364 && digit > 7)): return 0
			number = number * 10 + digit
			pos = pos + 1
		if (pos == start): return 0
		parts[part] = number
		if (part == 0):
			if (value[pos] != '/'): return 0
			pos = pos + 1
	if (value[pos] != 0 || parts[1] == 0 || parts[0] >= parts[1]): return 0
	testing_shard_index = parts[0]
	testing_shard_count = parts[1]
	return 1


# Does name match the filter (any comma-separated piece; empty pieces
# are ignored, so "a,,b" and a trailing comma are harmless)?
int testing_selected(char* name):
	if (testing_filter == 0): return 1
	char* f = testing_filter
	int start = 0
	int i = 0
	int any_piece = 0
	while (1):
		if ((f[i] == ',') || (f[i] == 0)):
			int len = i - start
			if (len > 0):
				any_piece = 1
				if (testing_contains(name, &f[start], len)): return 1
			if (f[i] == 0):
				# A filter made only of commas selects everything.
				return any_piece == 0
			start = i + 1
		i = i + 1
	return 0


/* Leak checks use allocation sequence numbers, not table positions: the
allocator reuses metadata slots after quarantine reclamation. The interval
(first, last] identifies allocations made during the test even when a
new allocation occupies a slot that predates the test. */

int testing_leak_in_range(int i, int first, int last):
	return (debug_tbl_freed[i] == 0) && (debug_tbl_sequence[i] > first) && (debug_tbl_sequence[i] <= last)


int testing_live_between(int first, int last):
	int n = 0
	for i in range(debug_tbl_count):
		if (testing_leak_in_range(i, first, last)): n = n + 1
	return n


# last is the allocation sequence when the test returned: printing
# below allocates (itoa), and those blocks are not the test's.
void testing_report_leaks(char* name, int first, int last):
	int blocks = 0
	int bytes = 0
	for i in range(debug_tbl_count):
		if (testing_leak_in_range(i, first, last)):
			blocks = blocks + 1
			bytes = bytes + debug_tbl_size[i]
	print(c"LEAK: '")
	print(name)
	print(c"()' returned with ")
	print(itoa(blocks))
	print(c" heap block(s), ")
	print(itoa(bytes))
	println(c" byte(s) still allocated:")
	int shown = 0
	for i in range(debug_tbl_count):
		if (testing_leak_in_range(i, first, last) && (shown < 10)):
			print(c"  ")
			print(itoa(debug_tbl_size[i]))
			print(c" byte(s) at ")
			println(hex(debug_tbl_ptr[i]))
			shown = shown + 1
	if (blocks > shown): println(c"  ...")


void testing_note_leaker(char* name):
	testing_leaked = testing_leaked + 1
	if (testing_leakers == 0):
		testing_leakers = name
		return
	char* a = strjoin(testing_leakers, c", ")
	testing_leakers = strjoin(a, name)


void testing_print_passed(char* name):
	print(c"Test '")
	print(name)
	println(c"()' passed!")


# In an isolated child, on its first test_skip: tell the parent at once,
# since the test may go on to exit(0) without returning.
void testing_child_skipped():
	if (capability_skip_count == 1): write(testing_report_fd, c"S", 1)


# The isolated child. It reports to the parent through its exit status
# and through single bytes on the report pipe: 'S' when the test skipped
# by capability, 'L' for a failed leak check (the verdict needs this
# process's heap, so it is computed here) and 'D' when the test
# returned, which tells a test that returned from one that called
# exit(0) itself.
void testing_isolated_child(char* name, int fn):
	# The parent prints the summary; a failed assertion here only exits.
	assert_failure_hook = 0
	capability_skip_count = 0
	capability_skip_hook = testing_child_skipped
	int first = debug_alloc_sequence
	int* test_func = cast(int*, fn)
	testing_current_test = name
	test_func()
	testing_current_test = 0
	int last = debug_alloc_sequence
	if (testing_leak_check && (testing_live_between(first, last) > 0)):
		testing_report_leaks(name, first, last)
		write(testing_report_fd, c"L", 1)
		exit(1)
	write(testing_report_fd, c"D", 1)
	exit(0)


void testing_note_failure(char* name, char* how):
	testing_isolate_failed = testing_isolate_failed + 1
	print(c"Test '")
	print(name)
	print(c"()' FAILED: ")
	print(how)
	println(c".")
	char* line = strjoin(c"  ", name)
	char* with_colon = strjoin(line, c": ")
	char* entry = strjoin(with_colon, how)
	char* terminated = strjoin(entry, c"\n")
	if (testing_failures == 0): testing_failures = terminated
	else: testing_failures = strjoin(testing_failures, terminated)


int testing_report_has(int length, int marker):
	for i in range(length):
		if (testing_report_buffer[i] == marker): return 1
	return 0


# Process per test: fork, run the test in the child, wait for it with
# the per-test deadline and record how it ended. The child shares this
# process's stdout and stderr, so its output lands in order between the
# "Run:" header above and the verdict line below.
int testing_run_isolated(char* name, int fn):
	char* ends = testing_report_buffer
	int read_fd = -1
	int write_fd = -1
	if (pipe2(cast(int*, ends), o_cloexec) == 0):
		# the kernel writes two 32-bit descriptors on every target
		read_fd = load_int32(ends)
		write_fd = load_int32(ends + 4)
	int pid = -1
	if (read_fd >= 0): pid = fork()
	if (pid < 0):
		if (read_fd >= 0):
			close(read_fd)
			close(write_fd)
		if (testing_isolate_asked == 0):
			# Nobody asked for isolation, so a host that refuses fork (a
			# sandbox, a process limit) must not fail the run: this test
			# and the ones after it run in this process.
			print2(c"test isolation is off from '")
			print2(name)
			print2(c"()' on: could not fork, error ")
			println2(itoa(pid))
			testing_isolate = 0
			return 0
		testing_note_failure(name, strjoin(c"could not fork, error ", itoa(pid)))
		return 1
	if (pid == 0):
		close(read_fd)
		testing_report_fd = write_fd
		testing_isolated_child(name, fn)
	close(write_fd)
	int length = forked_child_supervise(pid, read_fd, testing_timeout_ms, testing_report_buffer, 255)
	close(read_fd)
	int status = forked_child_status
	if (testing_report_has(length, 'S')): testing_capability_skipped = testing_capability_skipped + 1
	if (testing_report_has(length, 'L')):
		testing_note_leaker(name)
		return 1
	if (forked_child_timed_out):
		char* limit = strjoin(c"timed out after ", itoa(testing_timeout_ms))
		testing_note_failure(name, strjoin(limit, c" ms"))
		return 1
	if (forked_child_wait_error != 0):
		testing_note_failure(name, strjoin(c"wait4 failed with ", itoa(forked_child_wait_error)))
		return 1
	if (forked_child_signaled(status)):
		int sig = forked_child_signal(status)
		char* killed = strjoin(c"killed by signal ", itoa(sig))
		char* opened = strjoin(killed, c" (")
		char* named = strjoin(opened, forked_child_signal_name(sig))
		testing_note_failure(name, strjoin(named, c")"))
		return 1
	if (forked_child_exit_code(status) != 0):
		testing_note_failure(name, strjoin(c"exit status ", itoa(forked_child_exit_code(status))))
		return 1
	testing_passed = testing_passed + 1
	if (testing_report_has(length, 'D')):
		testing_print_passed(name)
		return 1
	# Exit status 0 without the 'D' byte: the test ended the process
	# itself. In one process that would have ended the whole run early.
	print(c"Test '")
	print(name)
	println(c"()' passed! (it called exit(0) before returning)")
	return 1


# One per-file hook, in this process. A failed assertion in it is
# reported like a test's and ends the run.
void testing_run_hook(char* what, char* name, int fn):
	println(c"")
	print(what)
	print(c": '")
	print(name)
	println(c"()'")
	int* hook = cast(int*, fn)
	testing_current_test = name
	hook()
	testing_current_test = 0


# Called by the synthesized __w_test_main before the first test, when
# the program defines testing_file_setup(). The hook itself runs later,
# just before the first test that is really run, so --list and a run
# whose filter or shard selects nothing do not pay for it.
void __w_test_file_setup(char* name, int fn):
	testing_setup_name = name
	testing_setup_fn = fn


# Called by the synthesized __w_test_main after the last test, when the
# program defines testing_file_teardown(). An isolated child never gets
# here: it exits in testing_isolated_child.
void __w_test_file_teardown(char* name, int fn):
	if (testing_started == 0): return
	testing_run_hook(c"File teardown", name, fn)


# Called by the synthesized __w_test_main for each discovered test.
void __w_run_tests(char* name, int fn):
	int index = testing_test_index
	testing_test_index = testing_test_index + 1
	if (testing_shard_count > 0 && index % testing_shard_count != testing_shard_index):
		testing_skipped = testing_skipped + 1
		return
	if (testing_selected(name) == 0):
		testing_skipped = testing_skipped + 1
		return
	if (testing_list_only):
		println(name)
		testing_passed = testing_passed + 1
		return
	testing_started = testing_started + 1
	if (testing_setup_fn != 0):
		# Before any fork, so every isolated child inherits what it set up.
		int setup = testing_setup_fn
		testing_setup_fn = 0
		testing_run_hook(c"File setup", testing_setup_name, setup)
	println(c"")
	print(c"Run: '")
	print(name)
	print(c"()' -> ")
	print(hex(fn))
	println(c"")
	print_hex(c"test_func: ", fn)

	if (testing_isolate):
		if (testing_run_isolated(name, fn)): return
	int first = debug_alloc_sequence
	int skips = capability_skip_count
	int* test_func = cast(int*, fn)
	testing_current_test = name
	test_func()
	testing_current_test = 0

	int last = debug_alloc_sequence
	if (capability_skip_count > skips): testing_capability_skipped = testing_capability_skipped + 1
	if (testing_leak_check && (testing_live_between(first, last) > 0)):
		testing_report_leaks(name, first, last)
		testing_note_leaker(name)
		return
	testing_passed = testing_passed + 1
	testing_print_passed(name)


void execute_tests():
	if (testing_list_only == 0): println(c"Running 'test_*' functions.")
	__w_test_main()


# A decimal count of milliseconds up to 2147483647, or -1.
int testing_parse_ms(char* value):
	int number = 0
	int pos = 0
	while (value[pos] >= '0' && value[pos] <= '9'):
		int digit = value[pos] - '0'
		if (number > 214748364 || (number == 214748364 && digit > 7)): return -1
		number = number * 10 + digit
		pos = pos + 1
	if (pos == 0 || value[pos] != 0): return -1
	return number


void testing_set_timeout(char* value, char* what):
	testing_timeout_ms = testing_parse_ms(value)
	if (testing_timeout_ms < 0):
		print2(what)
		println2(c" requires a number of milliseconds (0 = no timeout)")
		exit(2)


# The pid after "TracerPid:" in /proc/self/status text, or -1 when the
# field is not there.
int testing_tracer_pid(char* status):
	char* field = c"TracerPid:"
	int i = 0
	while (status[i] != 0):
		if (((i == 0) || (status[i - 1] == '\n')) && testing_has_prefix(&status[i], field)):
			i = i + strlen(field)
			while ((status[i] == ' ') || (status[i] == '\t')): i = i + 1
			int pid = 0
			int digits = 0
			while ((status[i] >= '0') && (status[i] <= '9') && (digits < 9)):
				pid = pid * 10 + status[i] - '0'
				digits = digits + 1
				i = i + 1
			if (digits == 0): return -1
			return pid
		i = i + 1
	return -1


# Is process per test the mode when neither argv nor the environment
# chose one? Yes where fork exists and /proc/self/status says that no
# tracer is attached, which in practice is Linux outside a debugger:
#
# - a debugger that holds this process under ptrace follows the runner,
#   not its children, and a breakpoint it planted in a test would kill
#   the child with SIGTRAP. One line on stderr says the mode changed;
# - macOS has fork but no /proc, and the suite has not been run under
#   isolation there, so it keeps the single-process default;
# - a sandbox without /proc cannot be asked, and gets the same.
int testing_default_isolate():
	if (forked_child_can_fork() == 0): return 0
	int fd = open(c"/proc/self/status", 0, 0)
	if (fd < 0): return 0
	# The field is in the first two hundred bytes; no heap use here, so
	# the allocator backend is still open to choice.
	char[1025] status
	int length = 0
	int n = 1
	while ((n > 0) && (length < 1024)):
		n = read(fd, &status[length], 1024 - length)
		if (n > 0): length = length + n
	close(fd)
	status[length] = 0
	int tracer = testing_tracer_pid(status)
	if (tracer > 0):
		println2(c"test isolation is off: this process is being traced (--isolate turns it on)")
		return 0
	return tracer == 0


# Reads --filter/--shard/--list/--isolate/--test-timeout from argv and
# W_TEST_FILTER/W_TEST_LEAKS/W_TEST_ISOLATE/W_TEST_TIMEOUT_MS from the
# environment. argv is the kernel's word-sized char* vector.
void testing_configure(int argc, int argv):
	char* env_filter = env_get(c"W_TEST_FILTER")
	if ((env_filter != 0) && (env_filter[0] != 0)): testing_filter = env_filter
	# -1: neither the environment nor argv says, so the default decides
	int isolate = -1
	char* env_isolate = env_get(c"W_TEST_ISOLATE")
	if ((env_isolate != 0) && (env_isolate[0] != 0)): isolate = strcmp(env_isolate, c"0") != 0
	testing_timeout_ms = 300000
	char* env_timeout = env_get(c"W_TEST_TIMEOUT_MS")
	if ((env_timeout != 0) && (env_timeout[0] != 0)): testing_set_timeout(env_timeout, c"W_TEST_TIMEOUT_MS")
	char** args = cast(char**, argv)
	int i = 1
	while ((args != 0) && (i < argc)):
		char* a = env_entry_at(args, i)
		if (strcmp(a, c"--list") == 0): testing_list_only = 1
		elif (strcmp(a, c"--filter") == 0):
			if (i + 1 >= argc):
				println2(c"--filter requires a value")
				exit(2)
			i = i + 1
			testing_filter = env_entry_at(args, i)
		elif (testing_has_prefix(a, c"--filter=")): testing_filter = &a[9]
		elif (strcmp(a, c"--shard") == 0 || testing_has_prefix(a, c"--shard=")):
			char* value = &a[8]
			if (strcmp(a, c"--shard") == 0):
				if (i + 1 >= argc):
					println2(c"--shard requires I/N (zero-based index, positive count)")
					exit(2)
				i = i + 1
				value = env_entry_at(args, i)
			if (testing_parse_shard(value) == 0):
				println2(c"--shard requires I/N with 0 <= I < N <= 2147483647")
				exit(2)
		elif (strcmp(a, c"--isolate") == 0 || strcmp(a, c"--isolate=on") == 0): isolate = 1
		elif (strcmp(a, c"--isolate=off") == 0): isolate = 0
		elif (testing_has_prefix(a, c"--isolate=")):
			println2(c"--isolate takes on or off")
			exit(2)
		elif (strcmp(a, c"--test-timeout") == 0):
			if (i + 1 >= argc):
				println2(c"--test-timeout requires a number of milliseconds (0 = no timeout)")
				exit(2)
			i = i + 1
			testing_set_timeout(env_entry_at(args, i), c"--test-timeout")
		elif (testing_has_prefix(a, c"--test-timeout=")): testing_set_timeout(&a[15], c"--test-timeout")
		i = i + 1
	char* leaks = env_get(c"W_TEST_LEAKS")
	if ((leaks != 0) && (leaks[0] != 0) && (strcmp(leaks, c"0") != 0)):
		# The backend is fixed on the first allocation; before it, the
		# runner can still pick the debug one itself.
		if (malloc_mode_determined == 0): malloc_force_debug_mode()
		if (malloc_debug_mode == 0):
			println2(c"W_TEST_LEAKS: the heap was already in use before main(); also set W_DEBUG_ALLOC=1")
			exit(2)
		testing_leak_check = 1
	testing_isolate_asked = isolate >= 0
	if (isolate < 0):
		# --list forks nothing either way: do not look at /proc for it
		if (testing_list_only == 0): isolate = testing_default_isolate()
		else: isolate = 0
	testing_isolate = isolate
	if (testing_isolate && (forked_child_can_fork() == 0)):
		println2(c"test isolation is not supported on this target (no fork): running the tests in one process")
		testing_isolate = 0
	# Holds the report pipe's two descriptors, then a child's report.
	if (testing_isolate): testing_report_buffer = cast(char*, malloc(256))


void testing_print_summary():
	print(c"Summary: ")
	print(itoa(testing_passed))
	print(c" passed, ")
	print(itoa(testing_leaked + testing_assert_failed + testing_isolate_failed))
	print(c" failed, ")
	print(itoa(testing_skipped))
	print(c" skipped")
	if (testing_filter != 0):
		print(c" (filter '")
		print(testing_filter)
		print(c"')")
	if (testing_shard_count > 0):
		print(c" [shard ")
		print(itoa(testing_shard_index))
		print(c"/")
		print(itoa(testing_shard_count))
		print(c"]")
	if (testing_leak_check): print(c" [leak check]")
	if (testing_isolate): print(c" [isolated]")
	if (testing_capability_skipped > 0):
		print(c" [skipped by capability: ")
		print(itoa(testing_capability_skipped))
		print(c"]")
	println(c"")
	if (testing_leakers != 0):
		print(c"Leaked: ")
		println(testing_leakers)
	if (testing_failures != 0):
		println(c"Failed tests:")
		print(testing_failures)


# Called after the assertion's normal stderr diagnostic. Later tests
# remain unrun (not mislabeled as filtered/skipped); fail-fast is unchanged.
void testing_assertion_failed():
	if (testing_current_test == 0): return
	testing_assert_failed = testing_assert_failed + 1
	println(c"")
	testing_print_summary()
	print(c"Tests FAILED: assertion in '")
	print(testing_current_test)
	println(c"()'.")


int main(int argc, int argv):
	# First, so W_TEST_LEAKS can still choose the allocator backend.
	testing_configure(argc, argv)
	# A test that dies of SIGSEGV/SIGBUS/SIGFPE/SIGILL reports a
	# symbolized stack trace before the unchanged signal death
	# (lib/crash.w; no-op off Linux x86/x64).
	crash_handler_install()
	assert_failure_hook = testing_assertion_failed
	execute_tests()
	if (testing_list_only):
		if (testing_shard_count > 0 && testing_passed == 0):
			println2(c"Tests FAILED: the shard selected no test (after filtering).")
			return 1
		if ((testing_filter != 0) && (testing_passed == 0)):
			println2(c"Tests FAILED: the filter matched no test.")
			return 1
		return 0
	println(c"")
	testing_print_summary()
	if (testing_leaked > 0): println(c"Tests FAILED: leak check.")
	if (testing_isolate_failed > 0):
		print(c"Tests FAILED: ")
		print(itoa(testing_isolate_failed))
		println(c" test(s) failed under isolation.")
	if (testing_leaked + testing_isolate_failed > 0): return 1
	if (testing_shard_count > 0 && testing_passed == 0):
		println(c"Tests FAILED: the shard selected no test (after filtering).")
		return 1
	if ((testing_filter != 0) && (testing_passed == 0)):
		println(c"Tests FAILED: the filter matched no test.")
		return 1
	println(c"All tests passed!")
	return 0
