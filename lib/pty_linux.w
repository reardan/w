# lib/pty.w for Linux and Android: /dev/ptmx and /dev/pts. The numbers
# are the same on every architecture.
import lib.lib
import lib.pty_posix


# O_RDWR | O_NOCTTY | O_CLOEXEC, in lib/linux.w's numbering.
int pty_open_flags():
	return 2 | 256 | 524288


int pty_open(int* master_out, int* slave_out):
	int master = open(c"/dev/ptmx", pty_open_flags(), 0)
	if (master < 0):
		return master
	# Both ioctls take a pointer to a 32-bit int; the word is pre-zeroed,
	# so TIOCSPTLCK reads 0 (unlock).
	char* word = cast(char*, malloc(8))
	save_word(word, 0)
	# TIOCSPTLCK = _IOW('T', 0x31, int)
	int err = sys_ioctl(master, 0x40045431, cast(int, word))
	if (err == 0):
		# TIOCGPTN = _IOR('T', 0x30, unsigned int); bit 31 sign-extends
		# on x86-64, which the kernel's unsigned int cmd truncates away.
		err = sys_ioctl(master, cast(int, 0x80045430), cast(int, word))
	int number = load_int32(word)
	free(word)
	if (err != 0):
		close(master)
		return err
	char* digits = itoa(number)
	char* name = strjoin(c"/dev/pts/", digits)
	int slave = open(name, pty_open_flags(), 0)
	free(name)
	if (slave < 0):
		close(master)
		return slave
	*master_out = master
	*slave_out = slave
	return 0


# TIOCSCTTY, arg 0: do not steal a terminal owned elsewhere.
int pty_set_controlling(int slave):
	return sys_ioctl(slave, 0x540e, 0)


# TIOCSWINSZ
int pty_set_winsize(int master, char* winsize):
	return sys_ioctl(master, 0x5414, cast(int, winsize))
