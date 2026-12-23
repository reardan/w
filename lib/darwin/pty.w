# lib/pty.w for macOS: /dev/ptmx with the BSD ioctls behind grantpt,
# unlockpt and ptsname (xnu bsd/sys/ttycom.h).
import lib.lib
import lib.pty_posix


int pty_setsid():
	return syscall(147, 0, 0, 0)


# O_RDWR | O_NOCTTY | O_CLOEXEC, in lib/linux.w's numbering.
int pty_open_flags():
	return 2 | 256 | 524288


int pty_open(int* master_out, int* slave_out):
	int master = open(c"/dev/ptmx", pty_open_flags(), 0)
	if (master < 0): return master
	char[128] name
	for i in range(128): name[i] = 0
	int err = sys_ioctl(master, 0x20007454, 0) /* TIOCPTYGRANT */
	if (err == 0): err = sys_ioctl(master, 0x20007452, 0) /* TIOCPTYUNLK */
	if (err == 0): err = sys_ioctl(master, 0x40807453, cast(int, &name[0])) /* TIOCPTYGNAME */
	int slave = err
	if (err == 0): slave = open(&name[0], pty_open_flags(), 0)
	if (slave < 0):
		close(master)
		return slave
	*master_out = master
	*slave_out = slave
	return 0


int pty_set_controlling(int slave):
	return sys_ioctl(slave, 0x20007461, 0) /* TIOCSCTTY */


int pty_set_winsize(int master, char* winsize):
	# TIOCSWINSZ, 0x80087467. xnu compares all 64 bits of the request, and
	# the literal would arrive sign-extended.
	return sys_ioctl(master, (0x8008 << 16) | 0x7467, cast(int, winsize))
