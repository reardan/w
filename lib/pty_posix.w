# The POSIX half of lib/pty.w, over the calls each platform module
# provides: pty_open, pty_setsid, pty_set_controlling, pty_set_winsize.
import lib.lib
import lib.process
import lib.__arch__.socket_abi


const int pty_would_block = -11


int pty_open(int* master_out, int* slave_out);
int pty_setsid();
int pty_set_controlling(int slave);
int pty_set_winsize(int master, char* winsize);


struct pty_session:
	process* child   # session leader, so also its process group's id
	int master


# Returns 0 or the first negative errno; the caller normally exits on
# failure since it runs in a freshly forked child.
int pty_login_tty(int slave):
	int err = pty_setsid()
	if (err < 0): return err
	err = pty_set_controlling(slave)
	if (err < 0): return err
	dup2(slave, 0)
	dup2(slave, 1)
	dup2(slave, 2)
	if (slave > 2): close(slave)
	return 0


int pty_session_resize(pty_session* s, int rows, int cols):
	char[8] size /* struct winsize: rows, columns, two unused pixel sizes */
	for i in range(8): size[i] = 0
	size[0] = rows & 255
	size[1] = (rows >> 8) & 255
	size[2] = cols & 255
	size[3] = (cols >> 8) & 255
	return pty_set_winsize(s.master, &size[0])


pty_session* pty_session_start(char* path, char** argv, char** envp, char* cwd, int rows, int cols):
	int master = -1
	int slave = -1
	if (pty_open(&master, &slave) != 0): return 0
	pty_session* s = new pty_session()
	s.master = master
	pty_session_resize(s, rows, cols)
	int pid = fork()
	if (pid == 0):
		if (pty_login_tty(slave) < 0): exit(127)
		process_close_from(3)
		if ((cwd != 0) && (chdir(cwd) < 0)): exit(127)
		execve(path, argv, envp)
		exit(127)
	# The master only reports end of file once every slave is closed.
	close(slave)
	if (pid < 0):
		close(master)
		free(s)
		return 0
	int flags = sys_fcntl(master, 3, 0) /* F_GETFL, F_SETFL */
	sys_fcntl(master, 4, flags | socket_abi_o_nonblock())
	process* child = new process()
	child.pid = pid
	child.stdin_fd = -1
	child.stdout_fd = -1
	child.stderr_fd = -1
	s.child = child
	return s


int pty_session_read(pty_session* s, char* buf, int size):
	int n = read(s.master, buf, size)
	if (n == (0 - socket_abi_eagain())): return pty_would_block
	# Linux reports the last slave's close as EIO.
	if (n == -5): return 0
	return n


int pty_session_write(pty_session* s, char* buf, int size):
	int n = write(s.master, buf, size)
	if (n == (0 - socket_abi_eagain())): return pty_would_block
	return n


int pty_session_try_wait(pty_session* s):
	return process_try_wait(s.child)


void pty_session_free(pty_session* s):
	close(s.master)
	process_free(s.child)
	free(s)
