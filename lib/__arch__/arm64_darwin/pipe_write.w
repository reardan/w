# write() to a pipe. On Linux this keeps a closed read end from raising
# SIGPIPE (lib/pipe_write_linux.w). Darwin has no sigtimedwait to take the pending signal off the thread, so
# here it is a plain write and callers avoid the write where they can
# (lib/process.w checks poll's verdict on the pipe first).
import lib.lib


int pipe_write_quiet(int fd, char* data, int length):
	return write(fd, data, length)
