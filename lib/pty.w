/*
Pseudo-terminals: programs run as if in a terminal window.

Sessions, on Linux, macOS and Windows 10 1809 or later (ConPTY):

	pty_session_start(path, argv, envp, cwd, rows, cols)
	                      start a program on a new terminal of that size.
	                      envp is explicit; cwd may be 0. Returns 0 when
	                      no terminal or process could be created. On
	                      Linux and macOS a failed exec is exit status
	                      127; Windows fails here.
	pty_session_read(s, buf, size)
	pty_session_write(s, buf, size)
	                      never block: a byte count, pty_would_block, 0 at
	                      the end of the output, or a negative errno
	pty_session_resize(s, rows, cols)
	pty_session_try_wait(s)
	                      process_status_running, or the exit status
	pty_session_free(s)   kill what still runs in the session; close it

The end of the output is not a reliable signal that the program ended (a
background job can hold the terminal, and ConPTY never reports one), so
poll pty_session_try_wait as well and read what is left once it reports
an exit status.

The parts, Linux and macOS only, for callers that fork themselves
(tools/pty_drive.w):

	pty_open(&master, &slave)  allocate a pty pair; both fds are
	                           O_RDWR | O_NOCTTY | O_CLOEXEC. Returns 0 or
	                           a negative errno.
	pty_login_tty(slave)       child-side, after fork: start a new session
	                           (setsid), make slave its controlling
	                           terminal and dup2 it onto fds 0, 1 and 2
	                           -- what login_tty(3) does.
	pty_setsid()               the setsid syscall.

The parent must close its copy of the slave after forking: reads on the
master only report the end once every slave fd is closed.
*/
import lib.lib
import lib.__arch__.pty_native
