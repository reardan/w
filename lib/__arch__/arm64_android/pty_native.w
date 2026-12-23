import lib.pty_linux


int pty_setsid():
	return syscall(157, 0, 0, 0)
