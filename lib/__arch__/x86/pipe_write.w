# write() to a pipe; a closed read end is a -32 (EPIPE) result, never a
# SIGPIPE (lib/pipe_write_linux.w). Linux i386: rt_sigprocmask is 175,
# rt_sigtimedwait is 177.
import lib.pipe_write_linux


int pipe_write_quiet(int fd, char* data, int length):
	return pipe_write_masked(175, 177, fd, data, length)
