# write() to a pipe without the SIGPIPE that would kill the process when
# nothing holds the read end any more (lib/process.w feeds a child's
# stdin with it). The signal is blocked for the calling thread around
# the write, and one that the write raised is taken off the thread
# before the mask is put back, so a failed write is only its -32 (EPIPE)
# result. Other threads and the signal's disposition are untouched.
#
# The Linux implementation behind lib/__arch__/<target>/pipe_write.w:
# each target passes its numbers for rt_sigprocmask and rt_sigtimedwait.
# Compiled by the pinned seed (lib/process.w imports it).
import lib.lib


int pipe_write_masked(int sigprocmask_number, int sigtimedwait_number, int fd, char* data, int length):
	# [0..8): a mask of SIGPIPE (13) alone; [8..16): the thread's mask
	# before; [16..32): a zero timespec
	char[32] masks
	int i = 0
	while (i < 32):
		masks[i] = 0
		i = i + 1
	masks[1] = 16
	# SIG_BLOCK; the kernel's sigset is 8 bytes on every Linux target
	int blocked = syscall7(sigprocmask_number, 0, cast(int, &masks[0]), cast(int, &masks[8]), 8, 0, 0) == 0
	int written = write(fd, data, length)
	if (blocked):
		if (written == 0 - 32): syscall7(sigtimedwait_number, cast(int, &masks[0]), 0, cast(int, &masks[16]), 8, 0, 0)
		# SIG_SETMASK
		syscall7(sigprocmask_number, 2, cast(int, &masks[8]), 0, 8, 0, 0)
	return written
