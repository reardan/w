# write() to a pipe; a closed read end is a -32 (EPIPE) result, never a
# SIGPIPE (lib/pipe_write_linux.w). Linux x86-64: rt_sigprocmask is 14,
# rt_sigtimedwait is 128.
import lib.pipe_write_linux


int pipe_write_quiet(int fd, char* data, int length):
	return pipe_write_masked(14, 128, fd, data, length)
