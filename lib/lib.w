/*
lib.w
Our library functions.

No dependencies except calls provided by the compiler.  May change.
This should only be functions that are highly common and every application requires.
*/
import lib.linux
import lib.memory
import lib.hex
import lib.page_size


void exit(int);
void *malloc(int);

# Words a repl_setjmp/setjmp buffer holds (lib/setjmp.w): resume address,
# stack pointer, frame pointer, then the callee-saved registers the
# compiler may keep locals in (x86 ebx esi edi; x64 rbx r12-r15; eight
# words on every target so a buffer is one size everywhere).
const int jmp_buf_words = 8


int verbosity;

# Address of the environment vector (envp) captured at startup. Linux puts
# envp immediately after argv's NULL terminator on the initial stack. Zero
# when the program supplies its own _main. Accessors live in lib/env.w.
int environ_ptr;


/*
The main Undefined declaration.
This will be provided by the importing program as an entry point to their code.
*/
int main(int argc, int argv);
/*
The _main() function is what will be called

ELF/PE -> Entry Point directly after main headers.
Entry Point: Setup argc and argv via assembly.
Then we call this _main() which passes the command line arguments to main().
The compiler writes the address of this function
from the symbol table to the call instruction at the entry point.
*/
int _main(int argc, int argv):
	environ_ptr = argv + (argc + 1) * __word_size__
	runtime_page_size_init(cast(int*, environ_ptr))
	exit(main(argc, argv))


int strlen(char *c):
	int length = 0
	while(c[length]): length = length + 1
	return length


void cstr_invalid_utf8():
	char* message = c"invalid UTF-8 c string\x0a"
	write(2, message, strlen(message))
	exit(1)


# The one strict UTF-8 decoder (lib/utf8.w, graphics/ui/font.w and the
# Cocoa text input build on it): decodes the sequence at s[0], reading
# at most avail bytes (NUL is never a continuation byte, so a
# NUL-terminated caller may pass 4). Stores the codepoint in *cp and
# returns the sequence length 1..4, or 0 for a malformed, overlong,
# surrogate, out-of-range or truncated sequence (*cp is then unset).
int utf8_scan(char* s, int avail, int* cp):
	int c = s[0] & 255
	if (c < 128):
		*cp = c
		return 1
	int need = 0
	int value = 0
	int min = 0
	if ((c >= 194) && (c <= 223)):
		need = 1
		value = c & 31
		min = 128
	else if ((c >= 224) && (c <= 239)):
		need = 2
		value = c & 15
		min = 2048
	else if ((c >= 240) && (c <= 244)):
		need = 3
		value = c & 7
		min = 65536
	else: return 0
	if (need >= avail): return 0
	for j in range(1, need + 1):
		int d = s[j] & 255
		if ((d < 128) || (d > 191)): return 0
		value = (value << 6) | (d & 63)
	if ((value < min) || (value > 1114111) || ((value >= 55296) && (value <= 57343))): return 0
	*cp = value
	return need + 1


int cstr_utf8_length_or_die(char* s):
	int i = 0
	int cp = 0
	while (s[i] != 0):
		int n = utf8_scan(s + i, 4, &cp)
		if (n == 0): cstr_invalid_utf8()
		i = i + n
	return i


void strncpy(char* dst, char* src, int n):
	int i = 0
	while ((i < n) && (src[i] != 0)):
		dst[i] = src[i]
		i = i + 1


# Note the return value is the final index, NOT the original dst
char* strcpy(char *dst, char *src):
	while (src[0]):
		dst[0] = src[0]
		src = src + 1
		dst = dst + 1
	dst[0] = 0
	return dst


char* strclone(char *c):
	char *clone = cast(char*, malloc(strlen(c) + 1))
	strcpy(clone, c)
	return clone


char* strjoin(char* s1, char* s2):
	int size = strlen(s1) + strlen(s2) + 1
	char* joined = cast(char*, malloc(size))
	strcpy(strcpy(joined, s1), s2)
	return joined


# Warning: DANGER!  Not recommended, use string instead.
# can easily bleed beyond s1 if not enough space is allocated
char* strappend(char* dst, char* src):
	dst = dst + strlen(dst)
	return strcpy(dst, src)


void reverse_n(char* s, int n):
	int i = 0
	int j = n-1
	int c
	while(i < j):
		c = s[i]
		s[i] = s[j]
		s[j] = c
		i = i + 1
		j = j -1


void reverse(char *s):
	reverse_n(s, strlen(s))


# Returns a malloc'd string the caller may free.
char* itoa(int n):
	# 24 bytes covers the longest possible result on either word size: a
	# 64-bit INT_MIN ("-9223372036854775808") is 20 characters plus the
	# trailing NUL.
	char *s = cast(char*, malloc(24))
	int i = 0
	int negative = 0
	if(n < 0): negative = 1
	if (n == 0):
		s[i] = '0'
		i = i + 1
	# Extract digits directly from n (which may still be negative)
	# instead of pre-negating with "0 - n": negating INT_MIN overflows
	# back to INT_MIN, which used to skip this loop entirely and print
	# just "-". Truncating division keeps n % 10 in -9..9 with the sign
	# of n, so a negative digit's magnitude fits in a single negation.
	while(n != 0):
		int digit = n % 10
		if (digit < 0): digit = 0 - digit
		s[i] = digit + '0'
		i = i + 1
		n = n / 10
	if(negative):
		s[i] = '-'
		i = i + 1
	s[i] = 0
	reverse(s)
	return s


int atoi(char* s):
	int result = 0
	int negative = 0
	if (s[0] == '-'):
		s = s + 1
		negative = 1
	while (s[0] >= '0' && s[0] <= '9'):
		result = result * 10 + (s[0] - '0')
		s = s + 1
	if (negative == 1): return 0-result
	return result


int intstrlen(int i):
	int len = 0
	if (i == 0): return 1
	if (i < 0):
		len = len + 1  /* for '-' */
	# Divide i directly (it may stay negative) instead of pre-negating
	# with "0 - i": negating INT_MIN overflows back to INT_MIN, which
	# used to skip this loop entirely. Truncating division walks a
	# negative i down to 0 in exactly as many steps as its positive
	# counterpart, so the digit count comes out the same either way.
	while (i != 0):
		i = i / 10
		len = len + 1
	return len


# Returns a malloc'd string the caller may free.
char* hex(int v):
	return hex_fixed(v, 8)


# Like hex() but shows all 16 digits on a 64-bit target, so addresses
# above 4GB (e.g. the process stack) display in full.
char* hex_word(int v):
	return hex_fixed(v, __word_size__ * 2)


int from_hex(char* s):
	int result = 0
	
	int i = 0
	int ch = s[i]
	while ((ch != 0) && (i < 18)):
		int d = hex_decode_char(ch)
		if (d >= 0): result = (result << 4) + d
		i = i + 1
		ch = s[i]
	return result


int ip4_from_string(char* ips):
	int ip4 = 0
	for i in range(4):
		int b = atoi(ips)
		ip4 = (ip4 << 8) + b
		ips = ips + intstrlen(b) + 1
	return ip4


# TODO: figure out why *(char*) is broken
# (it uses full int instead of zero extending)
# type is always 2, but needs to be reset to char
# based on the symbol table
int starts_with(char *s, char* prefix):
	while (prefix[0]):
		if (s[0] == 0): return 0
		if (s[0] != prefix[0]): return 0
		s = s + 1
		prefix = prefix + 1
	return 1


int ends_with(char *str, char* suffix):
	# Find end of string
	char* cur_str = str
	while (cur_str[0]): cur_str = cur_str + 1

	# Find end of suffix
	char* cur_suffix = suffix
	while (cur_suffix[0]): cur_suffix = cur_suffix + 1

	# Reverse backwards through both strings
	while (cur_str >= str && cur_suffix >= suffix):
		if (cur_str[0] != cur_suffix[0]): return 0
		cur_str = cur_str - 1
		cur_suffix = cur_suffix - 1

	# Return true if we processed the entire suffix
	if (cur_suffix < suffix): return 1
	return 0


int str_replace(char* str, int search, int replace):
	int replacement_count = 0
	while (str[0]):
		if (str[0] == search):
			str[0] = replace
			replacement_count = replacement_count + 1
		str = str + 1
	return replacement_count


int strcmp(char *dst, char *src):
	while (dst[0] & src[0]):
		if (dst[0] != src[0]): return dst[0] - src[0]
		dst = dst + 1
		src = src + 1
	return dst[0] - src[0]


int open_or_create(char *filename, int mode, int permissions):
	int file = open(filename, mode, permissions)
	if (file < 0): file = create_file(filename, permissions)
	return file



# A bit hacky, ideally this would be fstat:
int file_size(int file):
	int result = seek(file, 0, 2)  /* seek to end to get file size */
	seek(file, 0, 0) /* seek back to beginning */
	return result

# Whole-file reads that also work on sockets/pipes live in lib/file.w
# (file_read_text), built on the buffered streams in lib/stream.w.


int write_string(int file, string s):
	return write(file, s.data, s.length)


void save_word(char* p, int v):
	if (__word_size__ == 8): save_int64(p, v)
	else: save_int(p, v)


int load_word(char* p):
	if (__word_size__ == 8): return load_int64(p)
	return load_int(p)


string str_from_cstr(char* s):
	char* descriptor = cast(char*, malloc(2 * __word_size__))
	save_word(descriptor, cast(int, s))
	int length = strlen(s)
	save_word(descriptor + __word_size__, length)
	return cast(string, cast(int, descriptor))


# Buffered getchar (issue #113): read() one 8KB chunk per syscall instead of
# one byte. State is per-fd so nested opens (imports) stay independent; fds
# at or above GETCHAR_MAX_FD fall back to the unbuffered path. Buffers are
# malloc'd lazily on first use and kept for the process lifetime so a reused
# fd number reuses its buffer. Callers that open() a possibly-recycled fd
# must call getchar_reset(fd) right after open() to drop stale buffered
# bytes; callers that reposition a buffered fd must go through
# getchar_seek() (a raw seek() would silently desync the buffer).
const int GETCHAR_BUF_CAPACITY = 8192
const int GETCHAR_MAX_FD = 256


int[256] getchar_buf_addr
int[256] getchar_pos
int[256] getchar_limit
# Kernel file offset of the byte just past the buffered window, i.e. the
# offset the next read() will fill from. The buffered window therefore
# covers file offsets [kernel_pos - limit, kernel_pos).
int[256] getchar_kernel_pos
# Bumped every time the fd is bound to a new stream (getchar_reset after
# an open(), or a caller that replaces the window wholesale): a reader
# that keeps its own copy of the fd's bytes (the compiler's register
# pre-scan images the whole file once) compares it to know the copy is
# still of this stream, since a recycled fd number looks the same.
int[256] getchar_generation


# Invalidate the buffer for a freshly open()ed fd (kernel offset 0).
void getchar_reset(int file):
	if ((file >= 0) && (file < GETCHAR_MAX_FD)):
		getchar_pos[file] = 0
		getchar_limit[file] = 0
		getchar_kernel_pos[file] = 0
		getchar_generation[file] = getchar_generation[file] + 1


# Reposition a buffered fd to an absolute file offset (seek whence 0).
# When the target still lies inside the buffered window this is free: it
# just moves the read position, with no syscall.
void getchar_seek(int file, int offset):
	if ((file < 0) || (file >= GETCHAR_MAX_FD)):
		seek(file, offset, 0)
		return;
	int window_start = getchar_kernel_pos[file] - getchar_limit[file]
	if ((offset >= window_start) && (offset <= getchar_kernel_pos[file])):
		getchar_pos[file] = offset - window_start
		return;
	seek(file, offset, 0)
	getchar_pos[file] = 0
	getchar_limit[file] = 0
	getchar_kernel_pos[file] = offset


int getchar_unbuffered(int file):
	# Read one byte into a stack slot. The older form read into a c""
	# literal, which faults (read returns EFAULT) once the code segment is
	# read-only under the W^X text/data split, making every file look empty.
	int c = 0
	int result = read(file, cast(char*, &c), 1)
	if (result <= 0): return (-1)
	return c & 255


int getchar(int file):
	if ((file < 0) || (file >= GETCHAR_MAX_FD)): return getchar_unbuffered(file)
	if (getchar_pos[file] >= getchar_limit[file]):
		if (getchar_buf_addr[file] == 0):
			getchar_buf_addr[file] = cast(int, malloc(GETCHAR_BUF_CAPACITY))
		int count = read(file, cast(char*, getchar_buf_addr[file]), GETCHAR_BUF_CAPACITY)
		if (count <= 0): return (-1)
		getchar_pos[file] = 0
		getchar_limit[file] = count
		getchar_kernel_pos[file] = getchar_kernel_pos[file] + count
	char* buffer = cast(char*, getchar_buf_addr[file])
	int c = buffer[getchar_pos[file]] & 255
	getchar_pos[file] = getchar_pos[file] + 1
	return c


# EOF/error-distinguishing getchar variants
# (docs/projects/ai_tooling_next_steps.md): getchar() and
# getchar_unbuffered() collapse end-of-file and a failed read() into the
# same -1, so a mid-file I/O error looks like clean truncation. The
# _checked twins return the byte 0..255, GETCHAR_EOF() at end of file, or
# GETCHAR_READ_ERROR() when read() fails. The raw negative errno is not
# forwarded because -EPERM (-1) would collide with the EOF sentinel.
# getchar_checked shares the per-fd buffer state with getchar(), so calls
# may interleave freely with the legacy functions on the same fd (an
# error leaves that state untouched, exactly like getchar()).
int GETCHAR_EOF():
	return (-1)


int GETCHAR_READ_ERROR():
	return (-2)


int getchar_unbuffered_checked(int file):
	# Read one byte into a stack slot (see getchar_unbuffered on why not
	# a c"" literal).
	int c = 0
	int result = read(file, cast(char*, &c), 1)
	if (result == 0): return GETCHAR_EOF()
	if (result < 0): return GETCHAR_READ_ERROR()
	return c & 255


int getchar_checked(int file):
	if ((file < 0) || (file >= GETCHAR_MAX_FD)): return getchar_unbuffered_checked(file)
	if (getchar_pos[file] >= getchar_limit[file]):
		if (getchar_buf_addr[file] == 0):
			getchar_buf_addr[file] = cast(int, malloc(GETCHAR_BUF_CAPACITY))
		int count = read(file, cast(char*, getchar_buf_addr[file]), GETCHAR_BUF_CAPACITY)
		if (count == 0): return GETCHAR_EOF()
		if (count < 0): return GETCHAR_READ_ERROR()
		getchar_pos[file] = 0
		getchar_limit[file] = count
		getchar_kernel_pos[file] = getchar_kernel_pos[file] + count
	char* buffer = cast(char*, getchar_buf_addr[file])
	int c = buffer[getchar_pos[file]] & 255
	getchar_pos[file] = getchar_pos[file] + 1
	return c


# Allocation-free checked printing. error is the positive write-layer error;
# transferred is the confirmed prefix, including on failure. A writer
# returning zero with bytes left becomes EIO instead of spinning.
struct print_result:
	int transferred
	int error


type print_writer = fn(int, char*, int) -> int


# The explicit writer seam also supports redirected application sinks.
int print_write_using(print_writer* writer, int fd, char* data, int length, print_result* r):
	r.transferred = 0
	r.error = 0
	if (length < 0):
		r.error = 22
		return -22
	while (r.transferred < length):
		int n = writer(fd, data + r.transferred, length - r.transferred)
		# WASI has its own errno numbering (4 is EADDRNOTAVAIL, 27 is EINTR).
		if (__target_isa__ == 2):
			if (n == -27): continue
		else:
			if (n == -4): continue # POSIX EINTR
		if (n > length - r.transferred): n = -5 # invalid sink count
		if (n <= 0):
			if (n == 0): n = -5 # EIO: no progress
			r.error = 0 - n
			return n
		r.transferred = r.transferred + n
	return 0


int print_write_checked(int fd, char* data, int length, print_result* r):
	return print_write_using(write, fd, data, length, r)


int print_checked(string s, print_result* r):
	return print_write_checked(1, s.data, s.length, r)


int print_error_checked(string s, print_result* r):
	return print_write_checked(2, s.data, s.length, r)


# Legacy void print helpers preserve the first error until cleared.
# These process-local convenience records are for a single printing
# thread; concurrent producers use caller-owned print_result instead.
int print_stdout_error
int print_stderr_error


int print_last_error(int fd):
	if (fd == 1): return print_stdout_error
	if (fd == 2): return print_stderr_error
	return 0


void print_clear_error(int fd):
	if (fd == 1): print_stdout_error = 0
	if (fd == 2): print_stderr_error = 0


void print_write(int fd, char* data, int length):
	print_result r
	if (print_write_checked(fd, data, length, &r) < 0):
		if ((fd == 1) && (print_stdout_error == 0)): print_stdout_error = r.error
		if ((fd == 2) && (print_stderr_error == 0)): print_stderr_error = r.error


void putc(int file, int c):
	# Write the low byte of c straight from its stack slot. The older form
	# mutated a c"" literal in place, which faults once the code segment is
	# read-only (the W^X text/data split); both targets are little-endian so
	# the first byte at &c is the character.
	print_write(file, cast(char*, &c), 1)


void put_char(int c):
	putc(1, c)


void put_error(int c):
	putc(2, c)


void print(string s):
	print_write(1, s.data, s.length)


void print_error(string s):
	print_write(2, s.data, s.length)


void print2(string s):
	print_write(2, s.data, s.length)


void print_char0(string c, int v):
	print_error(c)
	put_error(v)


void print_int0(string c, int v):
	print_error(c)
	print_error(itoa(v))


void print_int(string c, int v):
	print_int0(c, v)
	print_error(c"\x0a")


void print_int_v1(string c, int v):
	if (verbosity >= 1): print_int(c, v)


void print_hex0(string c, int v):
	print_error(c)
	print_error(hex(v))


void print_hex(string c, int v):
	print_hex0(c, v)
	print_error(c"\x0a")


void print_string0(string s1, string s2):
	print_error(s1)
	print_error(s2)


void print_string(string s1, string s2):
	print_string0(s1, s2)
	print_error(c"\x0a")


void println(string s):
	print(s)
	put_char(10)


void println2(string s):
	print_error(s)
	put_error(10)


void print_color(string s, int color):
	print2(c"\x1b[")
	print2(itoa(color))
	print2(c"m")
	print2(s)
	print2(c"\x1b[0m")


void print_color_bg(string s, int color, int background):
	print2(c"\x1b[")
	print2(itoa(color))
	print2(c";")
	print2(itoa(background))
	print2(c"m")
	print2(s)
	print2(c"\x1b[0m")


void print_n(char *s, int n):
	print_write(1, s, n)


# Debugging:
void print_words(int addr, int count):
	for i in range(count):
		print(hex(addr))
		print(c": ")
		println(hex(*addr))
		addr = addr + __word_size__


# /usr/include/asm-generic/errno-base.h
int translate_syscall_failure(int err):
	if (err >= 0):
		return err

	err = 0 - err
	print2(itoa(err))
	print2(c": ")

	if(err == 1): println2(c"EPERM: Operation not permitted.")
	else if(err == 2): println2(c"ENOENT: No such file or directory.")
	else if(err == 3): println2(c"ESRCH: No such process.")
	else if(err == 4): println2(c"EINTR: Interrupted system call.")
	else if(err == 5): println2(c"EIO: I/O error.")
	else if(err == 6): println2(c"ENXIO: No such device or address.")
	else if(err == 7): println2(c"E2BIG: Argument list too long.")
	else if(err == 8): println2(c"ENOEXEC: Exec format error.")
	else if(err == 9): println2(c"EBADF: Bad file number.")
	else if(err == 10): println2(c"ECHILD: No child processes.")
	else if(err == 11): println2(c"EAGAIN: Try again.")
	else if(err == 12): println2(c"ENOMEM: Out of memory.")
	else if(err == 13): println2(c"EACCES: Permission denied.")
	else if(err == 14): println2(c"EFAULT: Bad address.")
	else if(err == 15): println2(c"ENOTBLK: Block device required.")
	else if(err == 16): println2(c"EBUSY: Device or resource busy.")
	else if(err == 17): println2(c"EEXIST: File exists.")
	else if(err == 18): println2(c"EXDEV: Cross-device link.")
	else if(err == 19): println2(c"ENODEV: No such device.")
	else if(err == 20): println2(c"ENOTDIR: Not a directory.")
	else if(err == 21): println2(c"EISDIR: Is a directory.")
	else if(err == 22): println2(c"EINVAL: Invalid argument.")
	else if(err == 23): println2(c"ENFILE: File table overflow.")
	else if(err == 24): println2(c"EMFILE: Too many open files.")
	else if(err == 25): println2(c"ENOTTY: Not a typewriter.")
	else if(err == 26): println2(c"ETXTBSY: Text file busy.")
	else if(err == 27): println2(c"EFBIG: File too large.")
	else if(err == 28): println2(c"ENOSPC: No space left on device.")
	else if(err == 29): println2(c"ESPIPE: Illegal seek.")
	else if(err == 30): println2(c"EROFS: Read-only file system.")
	else if(err == 31): println2(c"EMLINK: Too many links.")
	else if(err == 32): println2(c"EPIPE: Broken pipe.")
	else if(err == 33): println2(c"EDOM: Math argument out of domain of func.")
	else if(err == 34): println2(c"ERANGE: Math result not representable.")
	else if(err == 35): println2(c"EDEADLK: Resource deadlock would occur")
	else if(err == 36): println2(c"ENAMETOOLONG: File name too long")
	else if(err == 37): println2(c"ENOLCK: No record locks available")
	else if(err == 38): println2(c"ENOSYS: Invalid system call number")
	else if(err == 39): println2(c"ENOTEMPTY: Directory not empty")
	else if(err == 40): println2(c"ELOOP: Too many symbolic links encountered")
	else if(err == 41): println2(c"EWOULDBLOCK: Operation would block")
	else if(err == 42): println2(c"ENOMSG: No message of desired type")
	else if(err == 43): println2(c"EIDRM: Identifier removed")
	else if(err == 44): println2(c"ECHRNG: Channel number out of range")
	else if(err == 45): println2(c"EL2NSYNC: Level 2 not synchronized")
	else if(err == 46): println2(c"EL3HLT: Level 3 halted")
	else if(err == 47): println2(c"EL3RST: Level 3 reset")
	else if(err == 48): println2(c"ELNRNG: Link number out of range")
	else if(err == 49): println2(c"EUNATCH: Protocol driver not attached")
	else if(err == 50): println2(c"ENOCSI: No CSI structure available")
	else if(err == 51): println2(c"EL2HLT: Level 2 halted")
	else if(err == 52): println2(c"EBADE: Invalid exchange")
	else if(err == 53): println2(c"EBADR: Invalid request descriptor")
	else if(err == 54): println2(c"EXFULL: Exchange full")
	else if(err == 55): println2(c"ENOANO: No anode")
	else if(err == 56): println2(c"EBADRQC: Invalid request code")
	else if(err == 57): println2(c"EBADSLT: Invalid slot")
	else if(err == 58): println2(c"EDEADLOCK: EDEADLOCK")
	else if(err == 59): println2(c"EBFONT: Bad font file format")
	else if(err == 60): println2(c"ENOSTR: Device not a stream")
	else if(err == 61): println2(c"ENODATA: No data available")
	else if(err == 62): println2(c"ETIME: Timer expired")
	else if(err == 63): println2(c"ENOSR: Out of streams resources")
	else if(err == 64): println2(c"ENONET: Machine is not on the network")
	else if(err == 65): println2(c"ENOPKG: Package not installed")
	else if(err == 66): println2(c"EREMOTE: Object is remote")
	else if(err == 67): println2(c"ENOLINK: Link has been severed")
	else if(err == 68): println2(c"EADV: Advertise error")
	else if(err == 69): println2(c"ESRMNT: Srmount error")
	else if(err == 70): println2(c"ECOMM: Communication error on send")
	else if(err == 71): println2(c"EPROTO: Protocol error")
	else if(err == 72): println2(c"EMULTIHOP: Multihop attempted")
	else if(err == 73): println2(c"EDOTDOT: RFS specific error")
	else if(err == 74): println2(c"EBADMSG: Not a data message")
	else if(err == 75): println2(c"EOVERFLOW: Value too large for defined data type")
	else if(err == 76): println2(c"ENOTUNIQ: Name not unique on network")
	else if(err == 77): println2(c"EBADFD: File descriptor in bad state")
	else if(err == 78): println2(c"EREMCHG: Remote address changed")
	else if(err == 79): println2(c"ELIBACC: Can not access a needed shared library")
	else if(err == 80): println2(c"ELIBBAD: Accessing a corrupted shared library")
	else if(err == 81): println2(c"ELIBSCN: .lib section in a.out corrupted")
	else if(err == 82): println2(c"ELIBMAX: Attempting to link in too many shared libraries")
	else if(err == 83): println2(c"ELIBEXEC: Cannot exec a shared library directly")
	else if(err == 84): println2(c"EILSEQ: Illegal byte sequence")
	else if(err == 85): println2(c"ERESTART: Interrupted system call should be restarted")
	else if(err == 86): println2(c"ESTRPIPE: Streams pipe error")
	else if(err == 87): println2(c"EUSERS: Too many users")
	else if(err == 88): println2(c"ENOTSOCK: Socket operation on non-socket")
	else if(err == 89): println2(c"EDESTADDRREQ: Destination address required")
	else if(err == 90): println2(c"EMSGSIZE: Message too long")
	else if(err == 91): println2(c"EPROTOTYPE: Protocol wrong type for socket")
	else if(err == 92): println2(c"ENOPROTOOPT: Protocol not available")
	else if(err == 93): println2(c"EPROTONOSUPPORT: Protocol not supported")
	else if(err == 94): println2(c"ESOCKTNOSUPPORT: Socket type not supported")
	else if(err == 95): println2(c"EOPNOTSUPP: Operation not supported on transport endpoint")
	else if(err == 96): println2(c"EPFNOSUPPORT: Protocol family not supported")
	else if(err == 97): println2(c"EAFNOSUPPORT: Address family not supported by protocol")
	else if(err == 98): println2(c"EADDRINUSE: Address already in use")
	else if(err == 99): println2(c"EADDRNOTAVAIL: Cannot assign requested address")
	else if(err == 100): println2(c"ENETDOWN: Network is down")
	else if(err == 101): println2(c"ENETUNREACH: Network is unreachable")
	else if(err == 102): println2(c"ENETRESET: Network dropped connection because of reset")
	else if(err == 103): println2(c"ECONNABORTED: Software caused connection abort")
	else if(err == 104): println2(c"ECONNRESET: Connection reset by peer")
	else if(err == 105): println2(c"ENOBUFS: No buffer space available")
	else if(err == 106): println2(c"EISCONN: Transport endpoint is already connected")
	else if(err == 107): println2(c"ENOTCONN: Transport endpoint is not connected")
	else if(err == 108): println2(c"ESHUTDOWN: Cannot send after transport endpoint shutdown")
	else if(err == 109): println2(c"ETOOMANYREFS: Too many references: cannot splice")
	else if(err == 110): println2(c"ETIMEDOUT: Connection timed out")
	else if(err == 111): println2(c"ECONNREFUSED: Connection refused")
	else if(err == 112): println2(c"EHOSTDOWN: Host is down")
	else if(err == 113): println2(c"EHOSTUNREACH: No route to host")
	else if(err == 114): println2(c"EALREADY: Operation already in progress")
	else if(err == 115): println2(c"EINPROGRESS: Operation now in progress")
	else if(err == 116): println2(c"ESTALE: Stale file handle")
	else if(err == 117): println2(c"EUCLEAN: Structure needs cleaning")
	else if(err == 118): println2(c"ENOTNAM: Not a XENIX named type file")
	else if(err == 119): println2(c"ENAVAIL: No XENIX semaphores available")
	else if(err == 120): println2(c"EISNAM: Is a named type file")
	else if(err == 121): println2(c"EREMOTEIO: Remote I/O error")
	else if(err == 122): println2(c"EDQUOT: Quota exceeded")
	else if(err == 123): println2(c"ENOMEDIUM: No medium found")
	else if(err == 124): println2(c"EMEDIUMTYPE: Wrong medium type")
	else if(err == 125): println2(c"ECANCELED: Operation Canceled")
	else if(err == 126): println2(c"ENOKEY: Required key not available")
	else if(err == 127): println2(c"EKEYEXPIRED: Key has expired")
	else if(err == 128): println2(c"EKEYREVOKED: Key has been revoked")
	else if(err == 129): println2(c"EKEYREJECTED: Key was rejected by service")
	else if(err == 130): println2(c"EOWNERDEAD: Owner died")
	else if(err == 131): println2(c"ENOTRECOVERABLE: State not recoverable")
	else if(err == 132): println2(c"ERFKILL: Operation not possible due to RF-kill")
	else if(err == 133): println2(c"EHWPOISON: Memory page has hardware error")
	else: println2(c"Unknown error number")
	exit(1)


# Imported last so the arch modules can call the helpers defined above
# (the single-pass compiler needs callees declared before use).
import lib.__arch__.context

