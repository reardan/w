/*
Supervision of one forked test child (docs/testing.md, "Process per
test"). Shared by the runner's --isolate mode (lib/testing.w) and by
expect_trap / expect_exit (lib/expect_trap.w).

The caller forks. The child keeps the write end of a pipe and the parent
hands the read end to forked_child_supervise, which

- collects what the child writes to the pipe into the caller's buffer
  (the newest bytes win when it overflows),
- returns as soon as the child has exited: the pipe reaching end of file
  wakes the parent at once, so a short test costs no polling delay,
- kills the child with SIGKILL when timeout_ms elapses first, and
- leaves the raw wait4 status in forked_child_status.

A grandchild that outlives the child and still holds the pipe keeps it
open, so end of file may never come. The wait therefore also checks the
child itself every 20 ms. Only the direct child is killed on a timeout:
the child stays in the caller's process group, because tools/wexec.w
sweeps that group when a step times out.

Targets: fork exists on Linux (x86, x64, arm64) and Darwin. Windows and
wasm have stubs that fail; forked_child_can_fork is 0 there and callers
fall back.
*/
import lib.lib
import lib.stack_trace


struct forked_child_timespec:
	int seconds
	int nanoseconds


# The kernel's 8-byte pollfd on every target.
struct forked_child_pollfd:
	int32 fd
	int16 events
	int16 revents


int forked_child_status     # raw wait4 status of the last supervised child
int forked_child_timed_out  # 1 when it was killed at the deadline
int forked_child_wait_error # negative errno when wait4 itself failed, else 0


# 1 where fork() works: not on Windows, not on wasm.
int forked_child_can_fork():
	if (__target_isa__ == 2): return 0
	return os_windows() == 0


void forked_child_clock(forked_child_timespec* out):
	out.seconds = 0
	out.nanoseconds = 0
	sys_clock_gettime(1, cast(int, out))


int forked_child_elapsed_ms(forked_child_timespec* start):
	forked_child_timespec now
	forked_child_clock(&now)
	return (now.seconds - start.seconds) * 1000 + (now.nanoseconds - start.nanoseconds) / 1000000


void forked_child_sleep_us(int microseconds):
	forked_child_timespec pause
	pause.seconds = 0
	pause.nanoseconds = microseconds * 1000
	sys_nanosleep(cast(int, &pause), 0)


# 1 when the child was killed by a signal.
int forked_child_signaled(int status):
	return (status & 127) != 0


# The signal that killed it (0 when it exited).
int forked_child_signal(int status):
	return status & 127


# Its exit status (meaningful when no signal killed it).
int forked_child_exit_code(int status):
	return (status >> 8) & 255


# A name for the signals a test usually dies of. 7 and 10 trade places
# between Linux (SIGBUS, SIGUSR1) and Darwin (SIGEMT, SIGBUS); st_macho
# is set once lib/stack_trace.w has read the running image.
char* forked_child_signal_name(int sig):
	if (sig == 1): return c"SIGHUP"
	if (sig == 2): return c"SIGINT"
	if (sig == 3): return c"SIGQUIT"
	if (sig == 4): return c"SIGILL"
	if (sig == 5): return c"SIGTRAP"
	if (sig == 6): return c"SIGABRT"
	if (sig == 8): return c"SIGFPE"
	if (sig == 9): return c"SIGKILL"
	if (sig == 11): return c"SIGSEGV"
	if (sig == 13): return c"SIGPIPE"
	if (sig == 14): return c"SIGALRM"
	if (sig == 15): return c"SIGTERM"
	if (st_macho):
		if (sig == 10): return c"SIGBUS"
	else:
		if (sig == 7): return c"SIGBUS"
		if (sig == 10): return c"SIGUSR1"
		if (sig == 12): return c"SIGUSR2"
	return c"unknown"


# Append up to one read from fd to buffer[0..length), which holds
# capacity bytes. A full buffer first drops its older half. Returns the
# new length, or -1 at end of file or on a read error.
int forked_child_read(int fd, char* buffer, int length, int capacity):
	if (length >= capacity):
		int keep = capacity / 2
		int from = length - keep
		for i in range(keep): buffer[i] = buffer[from + i]
		length = keep
	int n = read(fd, &buffer[length], capacity - length)
	if (n == -4): return length
	if (n <= 0): return -1
	return length + n


# Wait for child pid as described above. read_fd is the read end of the
# child's pipe, or -1 for none. buffer must hold capacity + 1 bytes; the
# collected bytes are NUL-terminated and their count is returned.
# timeout_ms <= 0 waits without a deadline.
int forked_child_supervise(int pid, int read_fd, int timeout_ms, char* buffer, int capacity):
	forked_child_timespec start
	forked_child_clock(&start)
	forked_child_status = 0
	forked_child_timed_out = 0
	forked_child_wait_error = 0
	forked_child_pollfd pfd
	int length = 0
	int open = read_fd >= 0
	int reaped = 0
	int pause_us = 50
	while (reaped == 0):
		int status = 0
		int r = wait4(pid, &status, 1, 0)
		if (r == pid):
			forked_child_status = status
			reaped = 1
		elif ((r < 0) && (r != -4)):
			forked_child_wait_error = r
			reaped = 1
		else:
			int remaining = 20
			if (timeout_ms > 0): remaining = timeout_ms - forked_child_elapsed_ms(&start)
			if (remaining <= 0):
				kill(pid, 9)
				wait4(pid, &status, 0, 0)
				forked_child_status = status
				# It may have finished on its own just before the kill.
				if (forked_child_signal(status) == 9): forked_child_timed_out = 1
				reaped = 1
			elif (open):
				if (remaining > 20): remaining = 20
				pfd.fd = read_fd
				pfd.events = 1
				pfd.revents = 0
				if (sys_poll(cast(int, &pfd), 1, remaining) > 0):
					int grown = forked_child_read(read_fd, buffer, length, capacity)
					if (grown < 0): open = 0
					else: length = grown
			else:
				# The pipe is closed, so the child is exiting (or closed
				# the descriptor itself): poll for it, backing off.
				forked_child_sleep_us(pause_us)
				if (pause_us < 2000): pause_us = pause_us * 2
	# What the child wrote just before it died, without blocking on a
	# pipe that a grandchild still holds open.
	int rounds = 0
	while (open && (rounds < 4096)):
		pfd.fd = read_fd
		pfd.events = 1
		pfd.revents = 0
		open = 0
		if (sys_poll(cast(int, &pfd), 1, 0) > 0):
			int more = forked_child_read(read_fd, buffer, length, capacity)
			if (more >= 0):
				length = more
				open = 1
		rounds = rounds + 1
	buffer[length] = 0
	return length
