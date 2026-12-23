# write() to a pipe; a closed read end is a -32 (EPIPE) result, never a
# SIGPIPE (lib/pipe_write_linux.w). Android arm64: rt_sigprocmask is 135,
# rt_sigtimedwait is 137.
import lib.pipe_write_linux


int pipe_write_quiet(int fd, char* data, int length):
	return pipe_write_masked(135, 137, fd, data, length)
