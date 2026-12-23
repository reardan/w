/*
Tests that expect a trap (docs/testing.md, "Tests that expect a trap").

	void reads_past_the_end():
		int[4] cells
		int i = 7
		cells[i] = 1

	void test_index_is_checked():
		expect_trap(reads_past_the_end, c"index out of range: index 7, length 4")

expect_trap(fn, text) forks, points the child's stdout and stderr at a
pipe and runs fn there. It passes only when the child ended abnormally
(a non-zero exit status or a fatal signal) and what it printed contains
text. A W trap (bounds, missing map key, a failed assertion) prints its
message and exits 1; a crash prints lib/crash.w's report and dies of the
signal. If fn returns, the child exits 0 and the check fails, saying the
function was expected to trap. A failure prints the child's output, so
the reader sees what happened, then fails like any lib/assert.w
assertion.

expect_exit(fn, status) is the same check for a function that must end
the process with one exact exit status; a function that returns counts
as status 0.

Both work inside or outside the runner's --isolate mode and under
W_TEST_LEAKS (everything they allocate is freed before they return).
fn runs in a copy of the calling process, so nothing it changes is
visible to the test afterwards.

The child has expect_trap_timeout_ms to finish (10000 when the global is
0); after that it is killed and the check fails. The newest 65536 bytes
of output are kept.

Windows and wasm have no fork: there both print one SKIP line, count a
capability skip (lib/ci_skip.w) and return.
*/
import lib.lib
import lib.assert
import lib.ci_skip
import lib.forked_child


type expect_trap_callback = fn() -> void

const int expect_trap_capacity = 65536

int expect_trap_timeout_ms # deadline for fn's child; 0 means 10000


# 1 when text occurs in output[0..length), which may hold NUL bytes.
int expect_trap_output_has(char* output, int length, char* text):
	int text_length = strlen(text)
	int i = 0
	while (i + text_length <= length):
		int j = 0
		while ((j < text_length) && (output[i + j] == text[j])): j = j + 1
		if (j == text_length): return 1
		i = i + 1
	return 0


# Run fn in a forked child with its stdout and stderr captured. Returns
# the output (malloc'd, NUL-terminated, *length bytes) with the child's
# end state in lib/forked_child.w's globals, or 0 when this target
# cannot fork.
char* expect_trap_run(expect_trap_callback* body, int* length):
	if (forked_child_can_fork() == 0):
		println(c"SKIP: expect_trap and expect_exit need fork, which this target does not have")
		capability_skip_note()
		return 0
	char* ends = cast(char*, malloc(8))
	asserts(c"expect_trap: pipe failed", pipe2(cast(int*, ends), o_cloexec) == 0)
	# the kernel writes two 32-bit descriptors on every target
	int reader = load_int32(ends)
	int writer = load_int32(ends + 4)
	free(ends)
	int pid = fork()
	asserts(c"expect_trap: fork failed", pid >= 0)
	if (pid == 0):
		close(reader)
		dup2(writer, 1)
		dup2(writer, 2)
		close(writer)
		# Only the trap's own message belongs in the captured output,
		# not a runner's summary.
		assert_failure_hook = 0
		body()
		exit(0)
	close(writer)
	int timeout_ms = expect_trap_timeout_ms
	if (timeout_ms <= 0): timeout_ms = 10000
	char* output = cast(char*, malloc(expect_trap_capacity + 1))
	*length = forked_child_supervise(pid, reader, timeout_ms, output, expect_trap_capacity)
	close(reader)
	return output


# How the child ended, for a failure message.
void expect_trap_print_ending():
	if (forked_child_timed_out):
		print2(c"was killed at its deadline")
		return
	if (forked_child_signaled(forked_child_status)):
		int sig = forked_child_signal(forked_child_status)
		print2(c"was killed by signal ")
		print2(itoa(sig))
		print2(c" (")
		print2(forked_child_signal_name(sig))
		print2(c")")
		return
	print2(c"exited with status ")
	print2(itoa(forked_child_exit_code(forked_child_status)))


void expect_trap_fail(char* output, int length):
	println2(c"")
	print2(c"--- what the function printed (")
	print2(itoa(length))
	println2(c" bytes) ---")
	write(2, output, length)
	if ((length > 0) && (output[length - 1] != 10)): println2(c"")
	println2(c"--- end of its output ---")
	free(output)
	print_stack_trace()
	assert_failure_exit()


# fn must end abnormally and print text (a substring; c"" accepts any
# output).
void expect_trap(expect_trap_callback* body, char* text):
	int length = 0
	char* output = expect_trap_run(body, &length)
	if (output == 0): return
	int trapped = (forked_child_timed_out == 0) && (forked_child_signaled(forked_child_status) || (forked_child_exit_code(forked_child_status) != 0))
	if (trapped && expect_trap_output_has(output, length, text)):
		free(output)
		return
	print2(c"Assertion failed: expect_trap: the function was expected to trap with '")
	print2(text)
	print2(c"' but it ")
	if (forked_child_timed_out): print2(c"did not finish in time: it ")
	if (trapped):
		expect_trap_print_ending()
		print2(c" without printing that text")
	elif (forked_child_timed_out): expect_trap_print_ending()
	else: print2(c"returned normally")
	expect_trap_fail(output, length)


# fn must end the process with exactly this exit status (0 also when it
# simply returns).
void expect_exit(expect_trap_callback* body, int status):
	int length = 0
	char* output = expect_trap_run(body, &length)
	if (output == 0): return
	int exited = (forked_child_timed_out == 0) && (forked_child_signaled(forked_child_status) == 0)
	if (exited && (forked_child_exit_code(forked_child_status) == status)):
		free(output)
		return
	print2(c"Assertion failed: expect_exit: the function was expected to exit with status ")
	print2(itoa(status))
	print2(c" but it ")
	expect_trap_print_ending()
	expect_trap_fail(output, length)
