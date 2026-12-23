import lib.pty_linux


int pty_setsid():
	return syscall(112, 0, 0, 0)
