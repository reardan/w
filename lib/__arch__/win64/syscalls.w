# Windows x64 "syscall" layer. Windows has no stable raw-syscall ABI, so
# every primitive is implemented on kernel32.dll imports that arrive
# through the PE import table (code_generator/pe_64.w). The module keeps
# the same function surface as the Linux per-arch modules where a
# reasonable mapping exists, so lib/ code compiles unchanged; primitives
# with no Windows equivalent return -1 (see the bottom of the file).

c_lib "kernel32.dll"
extern void ExitProcess(int code)
extern int GetStdHandle(int which)
extern int WriteFile(int handle, char* buf, int len, int* written, int overlapped)
extern int ReadFile(int handle, char* buf, int len, int* nread, int overlapped)
extern int CreateFileA(char* path, int access, int share, int security, int creation, int flags, int template_file)
extern int CloseHandle(int handle)
extern int SetFilePointer(int handle, int distance, int* distance_high, int method)
extern int DeleteFileA(char* path)
extern int MoveFileA(char* oldpath, char* newpath)
extern int FlushFileBuffers(int handle)
extern int VirtualAlloc(int addr, int size, int alloc_type, int protect)
extern int VirtualFree(int addr, int size, int free_type)
extern int VirtualProtect(int addr, int size, int new_protect, int* old_protect)
extern char* GetCommandLineA()
extern int GetLastError()
extern void Sleep(int milliseconds)
extern void GetSystemTimeAsFileTime(int* filetime)
extern int QueryPerformanceCounter(int* count)
extern int QueryPerformanceFrequency(int* frequency)
extern int CreateDirectoryA(char* path, int security)
extern int RemoveDirectoryA(char* path)
extern int GetCurrentDirectoryA(int size, char* buf)
extern int SetCurrentDirectoryA(char* path)
extern int GetCurrentProcessId()
extern int CreateProcessA(char* app, char* cmdline, int proc_attr, int thread_attr, int inherit_handles, int flags, int env, char* dir, char* startup_info, char* proc_info)
extern int WaitForSingleObject(int handle, int milliseconds)
extern int GetExitCodeProcess(int handle, int* code)
extern int CreatePipe(int* read_end, int* write_end, int security, int size)
extern int TerminateProcess(int handle, int exit_code)
extern int SetHandleInformation(int handle, int mask, int flags)
extern int PeekNamedPipe(int handle, char* buf, int buf_size, int* bytes_read, int* bytes_avail, int* bytes_left)
extern int GetCurrentProcess()
extern int FindFirstFileA(char* pattern, char* find_data)
extern int FindNextFileA(int handle, char* find_data)
extern int FindClose(int handle)
extern int VirtualQuery(int addr, char* info, int length)
extern char* GetEnvironmentStringsA()
extern int AddVectoredExceptionHandler(int first, int handler)
extern int FlushInstructionCache(int process, int addr, int size)
extern int GetModuleHandleA(char* name)
extern int LoadLibraryA(char* name)
extern int GetProcAddress(int module, char* name)
extern int GetFileInformationByHandle(int handle, char* info)
extern int GetFileInformationByHandleEx(int handle, int kind, char* info, int size)
extern int GetFileAttributesW(char* path)
extern int SetFileAttributesW(char* path, int attributes)
extern int MoveFileExW(char* oldpath, char* newpath, int flags)
extern int GetFileType(int handle)
extern int LockFileEx(int handle, int flags, int reserved, int length_low, int length_high, char* overlapped)
extern int UnlockFileEx(int handle, int reserved, int length_low, int length_high, char* overlapped)
extern int CreateProcessW(char* app, char* cmdline, int proc_attr, int thread_attr, int inherit_handles, int flags, char* env, char* dir, char* startup_info, char* proc_info)
extern int ResumeThread(int thread)
extern int CreateJobObjectW(int security, char* name)
extern int AssignProcessToJobObject(int job, int process)
extern int TerminateJobObject(int job, int exit_code)
extern int GetConsoleCP()
extern int OpenProcess(int access, int inherit, int pid)
extern int SetNamedPipeHandleState(int pipe, int* mode, int max_collection, int collect_timeout)
extern int AttachConsole(int pid)
extern int SetStdHandle(int which, int handle)
# The wide (UTF-16) entry points behind the UTF-8 file, directory and
# startup wrappers below. W strings are UTF-8; the ANSI ("A") calls would
# read them in the system code page instead.
extern int CreateFileW(char* path, int access, int share, int security, int creation, int flags, int template_file)
extern int DeleteFileW(char* path)
extern int MoveFileW(char* oldpath, char* newpath)
extern int CreateDirectoryW(char* path, int security)
extern int RemoveDirectoryW(char* path)
extern int GetCurrentDirectoryW(int size, char* buf)
extern int SetCurrentDirectoryW(char* path)
extern int GetFullPathNameW(char* path, int size, char* buf, int file_part)
extern int FindFirstFileW(char* pattern, char* find_data)
extern int FindNextFileW(int handle, char* find_data)
extern char* GetCommandLineW()
extern char* GetEnvironmentStringsW()
extern int MultiByteToWideChar(int code_page, int flags, char* text, int length, char* out, int capacity)
extern int WideCharToMultiByte(int code_page, int flags, char* text, int length, char* out, int capacity, int default_char, int used_default)


/* UTF-8 <-> UTF-16 */

# Strings cross into Win32 as UTF-16 through kernel32's own converters
# (CP_UTF8 = 65001). Buffers come from mmap (VirtualAlloc), because this
# module cannot assume lib/memory.w's malloc is in the program; release
# them with win_wide_free. Win32 int results are 32-bit, so they are read
# through cast(int32, ...).
int mmap(int addr, int length, int prot, int flags);
int munmap(int addr, int length);

# Code units in a NUL-terminated UTF-16 string, without the NUL.
int win_wide_length(char* wide):
	int n = 0
	while (load_int16(wide + n * 2) != 0): n = n + 1
	return n


# A NUL-terminated UTF-16 copy of NUL-terminated UTF-8 text, or 0 when it
# does not convert or memory runs out.
char* win_wide(char* text):
	int units = cast(int32, MultiByteToWideChar(65001, 0, text, -1, cast(char*, 0), 0))
	if (units <= 0): return cast(char*, 0)
	int block = mmap(0, units * 2, 3, 34)
	if (block < 0): return cast(char*, 0)
	if (cast(int32, MultiByteToWideChar(65001, 0, text, -1, cast(char*, block), units)) != units):
		munmap(block, 0)
		return cast(char*, 0)
	return cast(char*, block)


void win_wide_free(char* wide):
	if (wide != 0): munmap(cast(int, wide), 0)


# A NUL-terminated UTF-8 copy of a NUL-terminated UTF-16 string in fresh
# pages (free with win_wide_free), or 0.
char* win_utf8(char* wide):
	int size = cast(int32, WideCharToMultiByte(65001, 0, wide, -1, cast(char*, 0), 0, 0, 0))
	if (size <= 0): return cast(char*, 0)
	int block = mmap(0, size, 3, 34)
	if (block < 0): return cast(char*, 0)
	WideCharToMultiByte(65001, 0, wide, -1, cast(char*, block), size, 0, 0)
	return cast(char*, block)


# Writes ASCII text as UTF-16 code units at out; returns the unit count.
int win_wide_put_ascii(char* out, char* text):
	int n = 0
	while (text[n] != 0):
		save_int16(out + n * 2, text[n])
		n = n + 1
	return n


# A UTF-16 path for the wide file calls, or 0. Paths of 248 code units or
# more (CreateDirectoryW's limit) take the extended form that lifts
# MAX_PATH: GetFullPathNameW makes them absolute (and turns '/' into a
# backslash), then "\\?\" is prefixed, or "\\?\UNC" in place of the first
# backslash of a \\server\share path. Shorter paths pass through as given.
char* win_wide_path(char* path):
	char* wide = win_wide(path)
	if ((wide == 0) || (win_wide_length(wide) < 248)): return wide
	if ((load_int16(wide) == 92) && (load_int16(wide + 2) == 92) && (load_int16(wide + 4) == 63)): return wide
	int full = cast(int32, GetFullPathNameW(wide, 0, cast(char*, 0), 0))
	if (full <= 0): return wide
	int absolute_block = mmap(0, full * 2, 3, 34)
	if (absolute_block < 0): return wide
	char* absolute = cast(char*, absolute_block)
	int got = cast(int32, GetFullPathNameW(wide, full, absolute, 0))
	win_wide_free(wide)
	if ((got <= 0) || (got >= full)):
		win_wide_free(absolute)
		return cast(char*, 0)
	int block = mmap(0, (got + 8) * 2, 3, 34)
	if (block < 0):
		win_wide_free(absolute)
		return cast(char*, 0)
	char* out = cast(char*, block)
	int skip = 0
	int n = 0
	if ((load_int16(absolute) == 92) && (load_int16(absolute + 2) == 92)):
		n = win_wide_put_ascii(out, c"\\\\?\\UNC")
		skip = 1
	else: n = win_wide_put_ascii(out, c"\\\\?\\")
	for i in range(skip, got):
		save_int16(out + n * 2, load_int16(absolute + i * 2))
		n = n + 1
	save_int16(out + n * 2, 0)
	win_wide_free(absolute)
	return out


/* File IO: */

# The negated errno (Linux numbering) for a Win32 error code: the result
# convention lib/ shares with the Linux wrappers. Codes without an
# equivalent become EIO. lib/fs.w's adapter keeps its own, finer table.
int win_errno(int code):
	if ((code == 2) || (code == 3) || (code == 15) || (code == 53) || (code == 67) || (code == 123) || (code == 161)): return -2
	if (code == 4): return -24
	if ((code == 5) || (code == 32) || (code == 1920)): return -13
	if (code == 6): return -9
	if ((code == 8) || (code == 14) || (code == 1450)): return -12
	if (code == 17): return -18
	if (code == 19): return -30
	if ((code == 33) || (code == 232)): return -11
	if ((code == 39) || (code == 112)): return -28
	if ((code == 80) || (code == 183)): return -17
	if (code == 87): return -22
	if (code == 109): return -32
	if (code == 145): return -39
	if (code == 206): return -36
	if (code == 267): return -20
	return -5


# Installed by the socket layer (lib/__arch__/win64/sockets.w) so that
# close, poll, fcntl, read and write also accept its descriptors. Each hook returns
# -4096 for a handle that is not a socket. Programs without sockets never
# link ws2_32.
type win_socket_fn = fn(int, int, int) -> int
win_socket_fn* win_socket_close
win_socket_fn* win_socket_fcntl
win_socket_fn* win_socket_ready
win_socket_fn* win_socket_read
win_socket_fn* win_socket_write
const int win_not_socket = -4096


# Standard descriptors 0/1/2 map to the console handles; anything else is
# already a Windows handle returned by open/create_file.
int win_handle_for_fd(int fd):
	if (fd == 0): return GetStdHandle(-10)
	if (fd == 1): return GetStdHandle(-11)
	if (fd == 2): return GetStdHandle(-12)
	return fd


# mode uses the Linux open(2) flag encoding the rest of lib/ passes in:
# low two bits select read/write, 0x40 is O_CREAT, 0x80 O_EXCL, 0x200
# O_TRUNC, 0x400 O_APPEND. Files are shared for deletion too, so an open
# file can be renamed over or unlinked as on POSIX. Returns -errno.
int open(char* filename, int mode, int permissions):
	int access = cast(int, 2147483648) /* GENERIC_READ */
	int rw = mode & 3
	if (rw == 1):
		access = 1073741824 /* GENERIC_WRITE */
	if (rw == 2): access = cast(int, 2147483648) + 1073741824
	# FILE_APPEND_DATA without FILE_WRITE_DATA: every write lands at the
	# end. The other rights are the rest of GENERIC_WRITE.
	if ((mode & 1024) && (rw != 0)):
		access = 1048576 + 131072 + 256 + 16 + 4
		if (rw == 2): access = access | cast(int, 2147483648)
	int creation = 3 /* OPEN_EXISTING */
	if (mode & 64):
		if (mode & 128): creation = 1 /* CREATE_NEW */
		else if (mode & 512):
			creation = 2 /* CREATE_ALWAYS */
		else:
			creation = 4 /* OPEN_ALWAYS */
	else if (mode & 512):
		creation = 5 /* TRUNCATE_EXISTING */
	/* no security attributes, normal attributes */
	int flags = 128
	if (rw == 0):
		# FILE_FLAG_BACKUP_SEMANTICS lets a read-only open succeed on a
		# directory, as open(dir, O_RDONLY) does on Linux (existence
		# probes rely on it); reads from such a handle simply fail.
		flags = flags + 33554432
	char* wide = win_wide_path(filename)
	if (wide == 0): return -2
	int handle = CreateFileW(wide, access, 7, 0, creation, flags, 0)
	int code = 0
	if (handle == -1): code = GetLastError()
	win_wide_free(wide)
	if (handle == -1): return win_errno(code)
	return handle


int create_file(char* filename, int permissions):
	char* wide = win_wide_path(filename)
	if (wide == 0): return -1
	int handle = CreateFileW(wide, 1073741824, 7, 0, 2, 128, 0)
	win_wide_free(wide)
	if (handle == -1): return -1
	return handle


int write(int file, char* s, int length):
	if (win_socket_write != 0):
		int sent = win_socket_write(file, cast(int, s), length)
		if (sent != win_not_socket): return sent
	int written = 0
	if (WriteFile(win_handle_for_fd(file), s, length, &written, 0) == 0):
		int code = GetLastError()
		if (code == 232): return -32 /* the reader is closing its end */
		return win_errno(code)
	return written


int read(int file, char* buf, int size):
	if (win_socket_read != 0):
		int received = win_socket_read(file, cast(int, buf), size)
		if (received != win_not_socket): return received
	int nread = 0
	if (ReadFile(win_handle_for_fd(file), buf, size, &nread, 0) == 0):
		# A pipe whose writers are gone is end of file, not an error.
		int code = GetLastError()
		if ((code == 109) || (code == 38)): return 0
		return win_errno(code)
	return nread


int close(int file):
	if (win_socket_close != 0):
		int closed = win_socket_close(file, 0, 0)
		if (closed != win_not_socket): return closed
	if (CloseHandle(file) == 0): return -1
	return 0


# reference: 0 - beginning, 1 - current position, 2 - end of file
# (FILE_BEGIN / FILE_CURRENT / FILE_END use the same values).
int seek(int file, int offset, int reference):
	return SetFilePointer(file, offset, 0, reference)


int unlink(char* path):
	char* wide = win_wide_path(path)
	if (wide == 0): return -1
	int ok = cast(int32, DeleteFileW(wide))
	int code = 0
	if (ok == 0): code = GetLastError()
	win_wide_free(wide)
	if (ok == 0): return win_errno(code)
	return 0


# Replaces an existing newpath, as rename(2) does (MOVEFILE_REPLACE_EXISTING).
int rename(char* oldpath, char* newpath):
	char* wide_old = win_wide_path(oldpath)
	char* wide_new = win_wide_path(newpath)
	int ok = 0
	int code = 2
	if ((wide_old != 0) && (wide_new != 0)):
		ok = cast(int32, MoveFileExW(wide_old, wide_new, 1))
		if (ok == 0): code = GetLastError()
	win_wide_free(wide_old)
	win_wide_free(wide_new)
	if (ok == 0): return win_errno(code)
	return 0


# Renames only while newpath does not exist (MoveFile never replaces), the
# atomic no-replace placement link(2) gives on POSIX. -17 (EEXIST) when it
# does.
int win_rename_new(char* oldpath, char* newpath):
	char* wide_old = win_wide_path(oldpath)
	char* wide_new = win_wide_path(newpath)
	int ok = 0
	int code = 2
	if ((wide_old != 0) && (wide_new != 0)):
		ok = cast(int32, MoveFileW(wide_old, wide_new))
		if (ok == 0): code = GetLastError()
	win_wide_free(wide_old)
	win_wide_free(wide_new)
	if (ok == 0): return win_errno(code)
	return 0


# FlushFileBuffers forces the file's buffered data to disk, the
# kernel32 equivalent of fsync(2).
int fsync(int file):
	if (FlushFileBuffers(win_handle_for_fd(file)) == 0): return -1
	return 0


# No separate data-only flush on kernel32; fsync's guarantee is a
# superset.
int fdatasync(int file):
	return fsync(file)


# Directory syscalls:
int mkdir(char* path, int mode):
	char* wide = win_wide_path(path)
	if (wide == 0): return -1
	int ok = cast(int32, CreateDirectoryW(wide, 0))
	int code = 0
	if (ok == 0): code = GetLastError()
	win_wide_free(wide)
	if (ok == 0): return win_errno(code)
	return 0


int rmdir(char* path):
	char* wide = win_wide_path(path)
	if (wide == 0): return -1
	int ok = cast(int32, RemoveDirectoryW(wide))
	int code = 0
	if (ok == 0): code = GetLastError()
	win_wide_free(wide)
	if (ok == 0): return win_errno(code)
	return 0


int chdir(char* path):
	char* wide = win_wide(path)
	if (wide == 0): return -1
	int ok = cast(int32, SetCurrentDirectoryW(wide))
	win_wide_free(wide)
	if (ok == 0): return -1
	return 0


# Linux getcwd returns the string length including the terminator.
int getcwd(char* buf, int size):
	int units = cast(int32, GetCurrentDirectoryW(0, cast(char*, 0)))
	if (units <= 0): return -1
	int block = mmap(0, units * 2, 3, 34)
	if (block < 0): return -1
	char* wide = cast(char*, block)
	int got = cast(int32, GetCurrentDirectoryW(units, wide))
	char* text = cast(char*, 0)
	if ((got > 0) && (got < units)): text = win_utf8(wide)
	win_wide_free(wide)
	if (text == 0): return -1
	int len = 0
	while (text[len] != 0): len = len + 1
	if (len + 1 > size):
		win_wide_free(text)
		return -1
	for i in range(len + 1): buf[i] = text[i]
	win_wide_free(text)
	return len + 1


/* Time */

# Seconds since the Unix epoch. FILETIME counts 100ns units since
# 1601-01-01; the offset between the epochs is 11644473600 seconds
# (134774 days). That value overflows the compiler's 32-bit literal
# decode (grammar/int_literal.w rejects it), so it is computed at
# runtime as days * seconds-per-day in the target's 64-bit registers —
# the bare literal used to silently wrap to a wrong constant here.
int linux_time(int* out):
	int filetime = 0
	GetSystemTimeAsFileTime(&filetime)
	int seconds = filetime / 10000000 - 134774 * 86400
	if (out != 0): *out = seconds
	return seconds


# clock_id 1 is CLOCK_MONOTONIC. out points at a timespec of two words
# (seconds, nanoseconds), matching the Linux x64 module.
int clock_gettime(int clock_id, int* out):
	int count = 0
	int frequency = 0
	QueryPerformanceCounter(&count)
	QueryPerformanceFrequency(&frequency)
	if (frequency == 0): return -1
	out[0] = count / frequency
	# The remainder is below the frequency (usually 10MHz), so the
	# multiplication by 1e9 stays far from overflowing 64 bits.
	out[1] = (count % frequency) * 1000000000 / frequency
	return 0


int sys_clock_gettime(int clock_id, int ts):
	return clock_gettime(clock_id, cast(int*, ts))


# req points at a timespec (seconds, nanoseconds); Windows sleeps in
# integer milliseconds, rounding up so short sleeps do not spin.
int nanosleep(int* req, int* rem):
	int ms = req[0] * 1000 + (req[1] + 999999) / 1000000
	Sleep(ms)
	return 0


int sys_nanosleep(int req, int rem):
	return nanosleep(cast(int*, req), cast(int*, rem))


/* memory and threading */

# brk emulation on VirtualAlloc: a 256MB region is reserved up front and
# committed as the break grows. lib/memory.w's allocator only ever moves
# the break upward; when the region runs out it falls back to mmap.
int win_brk_base
int win_brk_end
int win_brk_committed


int win_brk_reserve_size():
	return 268435456 /* 256MB */


int brk(char* addr):
	int target = cast(int, addr)
	if (win_brk_base == 0):
		win_brk_base = VirtualAlloc(0, win_brk_reserve_size(), 8192, 4) /* MEM_RESERVE, PAGE_READWRITE */
		win_brk_end = win_brk_base
		win_brk_committed = win_brk_base
	if (target == 0):
		return win_brk_end
	# Like Linux brk, failure returns the unchanged break.
	if (target < win_brk_base):
		return win_brk_end
	if (target > win_brk_base + win_brk_reserve_size()):
		return win_brk_end
	if (target > win_brk_committed):
		int grow = target - win_brk_committed
		grow = ((grow + 65535) >> 16) << 16
		if (VirtualAlloc(win_brk_committed, grow, 4096, 4) == 0): /* MEM_COMMIT */
			return win_brk_end
		win_brk_committed = win_brk_committed + grow
	win_brk_end = target
	return win_brk_end


# prot 3 (read+write) maps to PAGE_READWRITE, anything with execute to
# PAGE_EXECUTE_READWRITE. flags (MAP_PRIVATE|MAP_ANONYMOUS) are implied.
# Returns -ENOMEM on failure like the Linux wrappers.
int mmap(int addr, int length, int prot, int flags):
	int protect = 4 /* PAGE_READWRITE */
	if (prot & 4):
		protect = 64 /* PAGE_EXECUTE_READWRITE */
	int base = VirtualAlloc(0, length, 12288, protect) /* MEM_RESERVE|MEM_COMMIT */
	if (base == 0): return -12
	return base

# Linux snapshot-memory primitives are unsupported on this target.
# Keep anonymous mmap above available to the allocator; never emulate a
# file-backed clone with anonymous memory or issue Linux seal commands.
int mmap_fd(int addr, int length, int prot, int flags, int fd, int offset):
	return -1

int memfd_create(char* name, int flags):
	return -1

int madvise(int addr, int length, int advice):
	return -1


int munmap(int addr, int length):
	if (VirtualFree(addr, 0, 32768) == 0): /* MEM_RELEASE frees the whole allocation */
		return -1
	return 0


# prot 0 (PROT_NONE) maps to PAGE_NOACCESS, anything with execute to
# PAGE_EXECUTE_READWRITE, otherwise PAGE_READWRITE (mirrors mmap above).
# Returns -1 on failure like the Linux wrappers; the previous protection
# (which every caller here ignores) goes to a throwaway out-param.
int mprotect(int addr, int length, int prot):
	int protect = 1 /* PAGE_NOACCESS */
	if (prot != 0):
		protect = 4 /* PAGE_READWRITE */
		if (prot & 4):
			protect = 64 /* PAGE_EXECUTE_READWRITE */
	int old_protect = 0
	if (VirtualProtect(addr, length, protect, &old_protect) == 0): return -1
	return 0


/* Process management */

int getpid():
	return GetCurrentProcessId()


void exit(int error_code):
	ExitProcess(error_code)


# Windows threads are not wired up yet; a lone "thread" exiting ends the
# process, matching what a single-threaded Linux program observes.
void thread_exit(int error_code):
	ExitProcess(error_code)


# Primitives with no win64 implementation yet. They fail with -1 (the
# Linux wrappers' error convention) instead of being left undefined, so
# importing a module that merely mentions them still compiles; programs
# exercising them get a visible runtime error. Sockets are deliberately
# absent: lib/net.w does not compile on win64.

int getdents(int file, char* buf, int count):
	return -1


int at_fdcwd():
	return 0 - 100


const int at_symlink_nofollow = 256


# Unix seconds of a FILETIME (two 32-bit halves at p).
int win_filetime_seconds(char* p):
	return load_int64(p) / 10000000 - 134774 * 86400


# 1 when the UTF-16 path ends in an extension the shell runs.
int win_wide_runnable(char* wide):
	int n = win_wide_length(wide)
	if ((n < 5) || (load_int16(wide + (n - 4) * 2) != '.')): return 0
	int kind = 0
	for i in range(3):
		int c = load_int16(wide + (n - 3 + i) * 2) & 65535
		if ((c >= 'A') && (c <= 'Z')): c = c + 32
		kind = kind * 256 + c
	int exe = ('e' * 256 + 'x') * 256 + 'e'
	int cmd = ('c' * 256 + 'm') * 256 + 'd'
	int bat = ('b' * 256 + 'a') * 256 + 't'
	int com = ('c' * 256 + 'o') * 256 + 'm'
	return (kind == exe) || (kind == cmd) || (kind == bat) || (kind == com)


# lib/stat.w's metadata call: fills the struct statx fields it reads from
# GetFileInformationByHandle. Permission bits are synthesized (Windows
# has ACLs, not modes): the read-only attribute clears the write bits and
# runnable extensions get the execute bits. Owner and group are 0.
int statx(char* path, int flags, int mask, char* buf):
	char* wide = win_wide_path(path)
	if (wide == 0): return -2
	# FILE_FLAG_BACKUP_SEMANTICS opens directories, and
	# FILE_FLAG_OPEN_REPARSE_POINT the link itself.
	int options = 33554432
	if (flags & at_symlink_nofollow): options = options + 2097152
	int handle = CreateFileW(wide, 128, 7, 0, 3, options, 0)
	# ERROR_CANT_ACCESS_FILE: a reparse point nothing resolves, such as an
	# AF_UNIX socket. stat describes the socket itself.
	if ((handle == -1) && (GetLastError() == 1920)):
		flags = flags | at_symlink_nofollow
		handle = CreateFileW(wide, 128, 7, 0, 3, options | 2097152, 0)
	if (handle == -1):
		int code = GetLastError()
		win_wide_free(wide)
		return win_errno(code)
	char[56] info
	if (cast(int32, GetFileInformationByHandle(handle, &info[0])) == 0):
		int code = GetLastError()
		CloseHandle(handle)
		win_wide_free(wide)
		return win_errno(code)
	int attributes = load_int32(&info[0])
	int mode = 32768 + 420
	if (win_wide_runnable(wide)): mode = 32768 + 493
	if (attributes & 16): mode = 16384 + 493
	else if (attributes & 1): mode = mode & ~146
	if ((attributes & 1024) && (flags & at_symlink_nofollow)):
		# FileAttributeTagInfo: only symbolic links and junctions are
		# links; other reparse points (cloud files) are plain files.
		int tag_info = 0
		GetFileInformationByHandleEx(handle, 9, cast(char*, &tag_info), 8)
		int tag = (tag_info >> 32) & 0xffff
		int kind = (tag_info >> 48) & 0xffff
		if ((kind == 0xa000) && ((tag == 12) || (tag == 3))): mode = 40960 + 511
		if ((kind == 0x8000) && (tag == 35)): mode = 49152 + 511
	CloseHandle(handle)
	win_wide_free(wide)
	for i in range(256): buf[i] = 0
	int size = ((load_int32(&info[32]) & 0x7fffffff) << 32) + (load_int32(&info[36]) & (((1 << 31) << 1) - 1))
	int file_id = (load_int32(&info[44]) << 32) + (load_int32(&info[48]) & (((1 << 31) << 1) - 1))
	int serial = load_int32(&info[28])
	save_int32(buf + 16, load_int32(&info[40]))
	save_int32(buf + 28, mode)
	save_int64(buf + 32, file_id)
	save_int64(buf + 40, size)
	save_int64(buf + 48, (size + 511) / 512)
	save_int64(buf + 64, win_filetime_seconds(&info[12]))
	save_int64(buf + 96, win_filetime_seconds(&info[20]))
	save_int64(buf + 112, win_filetime_seconds(&info[20]))
	save_int32(buf + 136, (serial >> 8) & 4095)
	save_int32(buf + 140, serial & 255)
	return 0


# inotify is Linux-only (lib/inotify.w).
int sys_inotify_init1(int flags):
	return -1


int sys_inotify_add_watch(int fd, char* path, int mask):
	return -1


int sys_inotify_rm_watch(int fd, int wd):
	return -1


# Only the owner-write bit exists here, as the read-only attribute of a
# file. Access otherwise stays with the ACL inherited from the directory.
int chmod(char* path, int mode):
	char* wide = win_wide_path(path)
	if (wide == 0): return -2
	int attributes = cast(int32, GetFileAttributesW(wide))
	int result = 0
	if (attributes == -1): result = win_errno(GetLastError())
	else if ((attributes & 16) == 0):
		int wanted = attributes & ~1
		if ((mode & 128) == 0): wanted = attributes | 1
		if ((wanted != attributes) && (cast(int32, SetFileAttributesW(wide, wanted)) == 0)): result = win_errno(GetLastError())
	win_wide_free(wide)
	return result


int utimensat(char* path, int times, int flags):
	return -1


int fchownat(char* path, int uid, int gid, int flags):
	return -1


int chown(char* path, int uid, int gid):
	return -1


int lchown(char* path, int uid, int gid):
	return -1


int getuid():
	return -1


int getgid():
	return -1


int readlink(char* path, char* buf, int size):
	return -1


int symlink(char* target, char* linkpath):
	return -1


int fork():
	return -1


int execve(char* path, char** argv, char** envp):
	return -1


int wait4(int pid, int* status, int options, int rusage):
	return -1


# Create an anonymous pipe via CreatePipe. Returns 0 on success, -1 on failure.
# The two int32 fd values are stored at fds[0] (read end) and fds[1] (write end),
# matching the Linux pipe(2) layout that lib/process.w expects.
int pipe(int* fds):
	int read_end = 0
	int write_end = 0
	if (CreatePipe(&read_end, &write_end, 0, 0) == 0): return -1
	save_int32(cast(char*, fds), read_end)
	save_int32(cast(char*, fds) + 4, write_end)
	return 0


# Windows has no dup2; this stub keeps code that merely mentions it linkable.
int dup2(int oldfd, int newfd):
	return -1


# Signal 0 asks whether pid is running; every other signal ends it.
int kill(int pid, int sig):
	if (pid <= 0): return -1
	# SYNCHRONIZE to probe, PROCESS_TERMINATE to end it.
	int access = 1048576
	if (sig != 0): access = 1
	int handle = OpenProcess(access, 0, pid)
	if (handle == 0):
		int code = GetLastError()
		if (code == 5): return -1 /* exists, but not ours */
		return -3
	int result = 0
	if (sig != 0):
		if (cast(int32, TerminateProcess(handle, 1)) == 0): result = -1
	else if (cast(int32, WaitForSingleObject(handle, 0)) == 0): result = -3
	CloseHandle(handle)
	return result


# No Unix fd inheritance or process groups here: pipe2 ignores its flags,
# the other two report failure (lib/process.w treats both as optional).
int pipe2(int* fds, int flags):
	return pipe(fds)


int setpgid(int pid, int pgid):
	return -1


int close_range(int first, int last, int flags):
	return -1


# Returns 1 when running on Windows, 0 on all other platforms.
int os_windows():
	return 1


/* Child processes (lib/process.w) */

# CREATE_UNICODE_ENVIRONMENT environment block for a NULL-terminated
# char* vector: UTF-16 "NAME=value" entries, then an empty one.
char* win_environment_block(char** envp):
	int units = 1
	int i = 0
	while (envp[i] != 0):
		units = units + cast(int32, MultiByteToWideChar(65001, 0, envp[i], -1, cast(char*, 0), 0))
		i = i + 1
	int block = mmap(0, (units + 1) * 2, 3, 34)
	if (block < 0): return cast(char*, 0)
	int at = 0
	i = 0
	while (envp[i] != 0):
		at = at + cast(int32, MultiByteToWideChar(65001, 0, envp[i], -1, cast(char*, block + at * 2), units - at))
		i = i + 1
	save_int16(cast(char*, block + at * 2), 0)
	save_int16(cast(char*, block + at * 2 + 2), 0)
	return cast(char*, block)


# 0 for a GUI-subsystem or detached process, which has no console for its
# children to share.
int win_has_console():
	return cast(int32, GetConsoleCP()) != 0


# For a GUI-subsystem program about to print (--help, a startup error):
# sends stdout and stderr to the terminal it was started from. Streams
# that are already redirected are kept. Returns 0 when there is no such
# terminal.
int win_attach_parent_console():
	if (win_has_console()): return 1
	if (cast(int32, AttachConsole(-1)) == 0): return 0
	for which in range(-12, -10):
		if (GetStdHandle(which) > 0): continue
		int handle = CreateFileA(c"CONOUT$", cast(int, 0xc0000000), 3, 0, 3, 0, 0)
		if (handle != -1): SetStdHandle(which, handle)
	return 1


# CreateProcessW for a UTF-8 command line, environment vector (0 =
# inherit) and directory (0 = inherit). A parent without a console (a
# GUI-subsystem program) gives the child none either, instead of letting
# Windows open a console window for it. With job non-null the child
# starts inside a new job object, stored there, whose termination takes
# every descendant. extra_flags are further CREATE_* / STARTUPINFOEX
# bits; CREATE_NO_WINDOW among them asks for that behavior from a parent
# with a console too. Returns 1 on success.
int win_spawn(char* cmdline, char** envp, char* dir, int inherit, int extra_flags, char* startup_info, char* process_info, int* job):
	char* wide_cmd = win_wide(cmdline)
	if (wide_cmd == 0): return 0
	char* wide_dir = cast(char*, 0)
	if (dir != 0): wide_dir = win_wide(dir)
	char* block = cast(char*, 0)
	if (envp != 0): block = win_environment_block(envp)
	int flags = 1024 + extra_flags
	# A pseudoconsole child (EXTENDED_STARTUPINFO_PRESENT) brings its own.
	if ((win_has_console() == 0) && ((extra_flags & 524288) == 0)): flags = flags | 134217728 /* CREATE_NO_WINDOW */
	int job_handle = 0
	if (job != 0):
		job_handle = CreateJobObjectW(0, cast(char*, 0))
		if (job_handle != 0): flags = flags | 4 /* CREATE_SUSPENDED */
	int ok = cast(int32, CreateProcessW(cast(char*, 0), wide_cmd, 0, 0, inherit, flags, block, wide_dir, startup_info, process_info))
	win_wide_free(wide_cmd)
	win_wide_free(wide_dir)
	win_wide_free(block)
	if (job_handle != 0):
		if (ok):
			if (cast(int32, AssignProcessToJobObject(job_handle, load_int64(process_info))) == 0):
				CloseHandle(job_handle)
				job_handle = 0
			ResumeThread(load_int64(process_info + 8))
		else:
			CloseHandle(job_handle)
			job_handle = 0
	if (job != 0): *job = job_handle
	return ok


# Makes writes to a pipe return 0 bytes instead of waiting while it is full.
void win_pipe_nowait(int pipe):
	int mode = 1 /* PIPE_NOWAIT */
	SetNamedPipeHandleState(pipe, &mode, 0, 0)


int win_job_kill(int job):
	if (cast(int32, TerminateJobObject(job, 1)) == 0): return -1
	return 0


/* C -> W callbacks */

# Page of generated thunks and the fill position inside it.
int win_thunk_page
int win_thunk_used


void win_thunk_byte(char* p, int k, int v):
	p[k] = v


/*
Returns the address of a Microsoft-x64-ABI function that forwards its
first nargs arguments (up to 16, all word-sized integers or pointers) to
the W function at fn and returns fn's result in rax. This is how Win32
calls back into W: window procedures, exception filters, thread starts.

W functions take their arguments pushed on the stack in declaration
order (the caller pops them) and may clobber any register, so the thunk
saves every Win64 callee-saved general register, pushes rcx, rdx, r8,
r9 and then the caller's stack arguments (above the 32-byte shadow
space) in order, calls fn, and restores:

	push rbp ; mov rbp,rsp ; push rbx,rsi,rdi,r12..r15
	push rcx ; push rdx ; push r8 ; push r9          (first nargs of them)
	push qword [rbp+48+8k]                            (args 4..nargs-1)
	mov rax,fn ; call rax
	lea rsp,[rbp-56] ; pop r15..r12,rdi,rsi,rbx ; pop rbp ; ret

Float arguments/results and xmm6-xmm15 are not handled (W code never
touches the callee-saved xmm registers). Thunks live in read-execute
pages, flipped writable only while a new thunk is written. Returns 0
when fn is 0 or nargs is out of range.
*/
int win_callback(int fn, int nargs):
	if ((fn == 0) || (nargs < 0) || (nargs > 16)): return 0
	int size = 64 + nargs * 7
	if ((win_thunk_page == 0) || (win_thunk_used + size > 4096)):
		win_thunk_page = VirtualAlloc(0, 4096, 12288, 4) /* commit, PAGE_READWRITE */
		if (win_thunk_page == 0): return 0
		win_thunk_used = 0
	else:
		int old = 0
		VirtualProtect(win_thunk_page, 4096, 4, &old)
	int start = win_thunk_page + win_thunk_used
	char* p = cast(char*, start)
	int k = 0
	win_thunk_byte(p, 0, 85)        /* push rbp */
	win_thunk_byte(p, 1, 72)        /* mov rbp,rsp */
	win_thunk_byte(p, 2, 137)
	win_thunk_byte(p, 3, 229)
	win_thunk_byte(p, 4, 83)        /* push rbx */
	win_thunk_byte(p, 5, 86)        /* push rsi */
	win_thunk_byte(p, 6, 87)        /* push rdi */
	win_thunk_byte(p, 7, 65)        /* push r12 */
	win_thunk_byte(p, 8, 84)
	win_thunk_byte(p, 9, 65)        /* push r13 */
	win_thunk_byte(p, 10, 85)
	win_thunk_byte(p, 11, 65)       /* push r14 */
	win_thunk_byte(p, 12, 86)
	win_thunk_byte(p, 13, 65)       /* push r15 */
	win_thunk_byte(p, 14, 87)
	k = 15
	if (nargs > 0):
		win_thunk_byte(p, k, 81)    /* push rcx */
		k = k + 1
	if (nargs > 1):
		win_thunk_byte(p, k, 82)    /* push rdx */
		k = k + 1
	if (nargs > 2):
		win_thunk_byte(p, k, 65)    /* push r8 */
		win_thunk_byte(p, k + 1, 80)
		k = k + 2
	if (nargs > 3):
		win_thunk_byte(p, k, 65)    /* push r9 */
		win_thunk_byte(p, k + 1, 81)
		k = k + 2
	for i in range(4, nargs):
		win_thunk_byte(p, k, 255)   /* push qword [rbp+disp32] */
		win_thunk_byte(p, k + 1, 181)
		save_int32(p + k + 2, 48 + (i - 4) * 8)
		k = k + 6
	win_thunk_byte(p, k, 72)        /* mov rax,imm64 */
	win_thunk_byte(p, k + 1, 184)
	save_int64(p + k + 2, fn)
	k = k + 10
	win_thunk_byte(p, k, 255)       /* call rax */
	win_thunk_byte(p, k + 1, 208)
	k = k + 2
	win_thunk_byte(p, k, 72)        /* lea rsp,[rbp-56] */
	win_thunk_byte(p, k + 1, 141)
	win_thunk_byte(p, k + 2, 101)
	win_thunk_byte(p, k + 3, 200)
	k = k + 4
	win_thunk_byte(p, k, 65)        /* pop r15 */
	win_thunk_byte(p, k + 1, 95)
	win_thunk_byte(p, k + 2, 65)    /* pop r14 */
	win_thunk_byte(p, k + 3, 94)
	win_thunk_byte(p, k + 4, 65)    /* pop r13 */
	win_thunk_byte(p, k + 5, 93)
	win_thunk_byte(p, k + 6, 65)    /* pop r12 */
	win_thunk_byte(p, k + 7, 92)
	win_thunk_byte(p, k + 8, 95)    /* pop rdi */
	win_thunk_byte(p, k + 9, 94)    /* pop rsi */
	win_thunk_byte(p, k + 10, 91)   /* pop rbx */
	win_thunk_byte(p, k + 11, 93)   /* pop rbp */
	win_thunk_byte(p, k + 12, 195)  /* ret */
	k = k + 13
	win_thunk_used = win_thunk_used + ((k + 15) & -16)
	int prev = 0
	VirtualProtect(win_thunk_page, 4096, 32, &prev) /* PAGE_EXECUTE_READ */
	FlushInstructionCache(GetCurrentProcess(), start, k)
	return start


/*
The opposite direction: returns a W-callable address that forwards its
nargs word arguments (up to 16) to the Microsoft-x64-ABI function at sym
-- for C function pointers only known at run time (GetProcAddress,
wglGetProcAddress), which extern cannot bind. The Windows counterpart
of lib/dlcall.w's System V dl_trampoline:

	push rbp ; mov rbp,rsp ; and rsp,-16 ; sub rsp,frame
	mov rax,[rbp+off(i)] ; mov [rsp+32+8(i-4)],rax   (args 4..nargs-1)
	mov rcx/rdx/r8/r9,[rbp+off(i)] ; movq xmm_i,<same> (args 0..3)
	mov rax,sym ; call rax
	[movsxd rax,eax] ; leave ; ret

where off(i) = 16 + 8*(nargs-1-i) is W's slot for argument i. Every
register argument is loaded into both its GP and its xmm register (the
win64 convention is positional), so float32/float64 arguments work
when the W function-pointer type declares them as such: the callee
reads the low bits of the xmm register, as with emit_c_abi_call_win64.
ret32 = 1 sign-extends a 32-bit C int result (GLint -1 stays -1);
float results are not supported. Returns 0 when sym is 0 or nargs is
out of range.
*/
int win_c_function(int sym, int nargs, int ret32):
	if ((sym == 0) || (nargs < 0) || (nargs > 16)): return 0
	int size = 48 + nargs * 18
	if ((win_thunk_page == 0) || (win_thunk_used + size > 4096)):
		win_thunk_page = VirtualAlloc(0, 4096, 12288, 4) /* commit, PAGE_READWRITE */
		if (win_thunk_page == 0): return 0
		win_thunk_used = 0
	else:
		int old = 0
		VirtualProtect(win_thunk_page, 4096, 4, &old)
	int start = win_thunk_page + win_thunk_used
	char* p = cast(char*, start)
	int stack_args = 0
	if (nargs > 4): stack_args = nargs - 4
	int frame = 32 + stack_args * 8
	if ((frame & 15) != 0): frame = frame + 8
	win_thunk_byte(p, 0, 85)        /* push rbp */
	win_thunk_byte(p, 1, 72)        /* mov rbp,rsp */
	win_thunk_byte(p, 2, 137)
	win_thunk_byte(p, 3, 229)
	win_thunk_byte(p, 4, 72)        /* and rsp,-16 */
	win_thunk_byte(p, 5, 131)
	win_thunk_byte(p, 6, 228)
	win_thunk_byte(p, 7, 240)
	win_thunk_byte(p, 8, 72)        /* sub rsp,imm32 */
	win_thunk_byte(p, 9, 129)
	win_thunk_byte(p, 10, 236)
	save_int32(p + 11, frame)
	int k = 15
	int i = 4
	while (i < nargs):
		win_thunk_byte(p, k, 72)    /* mov rax,[rbp+disp32] */
		win_thunk_byte(p, k + 1, 139)
		win_thunk_byte(p, k + 2, 133)
		save_int32(p + k + 3, 16 + (nargs - 1 - i) * 8)
		win_thunk_byte(p, k + 7, 72)    /* mov [rsp+disp32],rax */
		win_thunk_byte(p, k + 8, 137)
		win_thunk_byte(p, k + 9, 132)
		win_thunk_byte(p, k + 10, 36)
		save_int32(p + k + 11, 32 + (i - 4) * 8)
		k = k + 15
		i = i + 1
	# REX prefix, ModRM of mov reg,[rbp+disp32] and of movq xmm_i,reg
	# for rcx/xmm0, rdx/xmm1, r8/xmm2, r9/xmm3.
	char* rex = c"\x48\x48\x4c\x4c"
	char* modrm = c"\x8d\x95\x85\x8d"
	char* movq_rex = c"\x48\x48\x49\x49"
	char* movq_modrm = c"\xc1\xca\xd0\xd9"
	i = 0
	while ((i < nargs) && (i < 4)):
		win_thunk_byte(p, k, rex[i])
		win_thunk_byte(p, k + 1, 139)
		win_thunk_byte(p, k + 2, modrm[i])
		save_int32(p + k + 3, 16 + (nargs - 1 - i) * 8)
		win_thunk_byte(p, k + 7, 102)   /* movq xmm_i,reg: 66 REX.W 0f 6e /r */
		win_thunk_byte(p, k + 8, movq_rex[i])
		win_thunk_byte(p, k + 9, 15)
		win_thunk_byte(p, k + 10, 110)
		win_thunk_byte(p, k + 11, movq_modrm[i])
		k = k + 12
		i = i + 1
	win_thunk_byte(p, k, 72)        /* mov rax,imm64 */
	win_thunk_byte(p, k + 1, 184)
	save_int64(p + k + 2, sym)
	k = k + 10
	win_thunk_byte(p, k, 255)       /* call rax */
	win_thunk_byte(p, k + 1, 208)
	k = k + 2
	if (ret32):
		win_thunk_byte(p, k, 72)    /* movsxd rax,eax */
		win_thunk_byte(p, k + 1, 99)
		win_thunk_byte(p, k + 2, 192)
		k = k + 3
	win_thunk_byte(p, k, 201)       /* leave */
	win_thunk_byte(p, k + 1, 195)   /* ret */
	k = k + 2
	win_thunk_used = win_thunk_used + ((k + 15) & -16)
	int prev = 0
	VirtualProtect(win_thunk_page, 4096, 32, &prev) /* PAGE_EXECUTE_READ */
	FlushInstructionCache(GetCurrentProcess(), start, k)
	return start

# Install handler (a W function taking the EXCEPTION_POINTERS address
# and returning an EXCEPTION_* disposition) as a first vectored
# exception handler. Returns 1 on success. lib/crash.w uses it for
# symbolized crash reports; the other targets' stubs return 0.
# SetUnhandledExceptionFilter would be the natural hook, but W code
# carries no .pdata unwind info, so the frame-based dispatcher cannot
# unwind through W frames to the thread's top-level filter and the
# process dies without calling it. Vectored handlers run before any
# unwinding, so they see every exception; the handler must pass the
# ones it does not own through (EXCEPTION_CONTINUE_SEARCH).
int win_crash_filter_install(int handler):
	int thunk = win_callback(handler, 1)
	if (thunk == 0): return 0
	if (AddVectoredExceptionHandler(1, thunk) == 0): return 0
	return 1


# ptrace has no win64 equivalent; the stub keeps the debugger's attach
# module linkable (attach mode is Linux x86/x86-64 only).
int sys_ptrace(int request, int pid, int addr, int data):
	return -1


int sys_clone(int flags, int child_stack):
	return -1


int sys_fcntl(int fd, int cmd, int arg):
	if (win_socket_fcntl != 0):
		int result = win_socket_fcntl(fd, cmd, arg)
		if (result != win_not_socket): return result
	return -1


int sys_ioctl(int fd, int request, int arg):
	return -1


# Readiness of one descriptor for the events asked: sockets through the
# socket layer, pipes by peeking. A disk file is always ready.
int win_poll_ready(int fd, int events):
	if (win_socket_ready != 0):
		int ready = win_socket_ready(fd, events, 0)
		if (ready != win_not_socket): return ready
	int handle = win_handle_for_fd(fd)
	int kind = cast(int32, GetFileType(handle))
	if (kind != 3): # FILE_TYPE_PIPE
		if (kind == 0): return 32
		return events & 5
	int revents = events & 4
	if (events & 1):
		int available = 0
		if (cast(int32, PeekNamedPipe(handle, cast(char*, 0), 0, cast(int*, 0), &available, cast(int*, 0))) == 0): revents = revents | 16
		else if (available > 0): revents = revents | 1
	return revents


# poll(2) over 8-byte pollfd records. Windows has no wait shared by
# sockets and anonymous pipes, so this scans, sleeping a millisecond
# between passes.
int sys_poll(int fds, int nfds, int timeout_ms):
	int count = 0
	int frequency = 0
	QueryPerformanceFrequency(&frequency)
	QueryPerformanceCounter(&count)
	int start = count
	while (1):
		int ready = 0
		for i in range(nfds):
			char* p = cast(char*, fds + i * 8)
			int fd = load_int32(p)
			int revents = 0
			if (fd >= 0): revents = win_poll_ready(fd, load_int16(p + 4) & 65535)
			save_int16(p + 6, revents)
			if (revents != 0): ready = ready + 1
		if ((ready > 0) || (timeout_ms == 0)): return ready
		if (timeout_ms > 0):
			QueryPerformanceCounter(&count)
			if ((count - start) * 1000 / frequency >= timeout_ms): return 0
		Sleep(1)


int poll(int* fds, int nfds, int timeout_ms):
	return sys_poll(cast(int, fds), nfds, timeout_ms)


# One MEMORY_BASIC_INFORMATION (48 bytes on x64) for sys_mincore, allocated
# up front (the crash path calls sys_mincore and must not allocate).
char* win_mbi_buffer


char* win_mbi_scratch():
	if (win_mbi_buffer == 0): win_mbi_buffer = cast(char*, mmap(0, 4096, 3, 34))
	return win_mbi_buffer


# mincore(2) stand-in over VirtualQuery: 0 when every page of
# [addr, addr + length) is committed and readable, -12 (-ENOMEM, what
# Linux returns for an unmapped range) otherwise. vec is not filled in:
# the callers (lib/stack_trace.w, debugger/memory.w) only use it as a
# fault-free "is this mapped?" probe.
int sys_mincore(int addr, int length, int vec):
	char* info = win_mbi_scratch()
	int p = addr - (addr & 4095)
	int end = addr + length
	while (p < end):
		if (VirtualQuery(p, info, 48) == 0): return -12
		int state = load_int32(info + 32)
		int protect = load_int32(info + 36)
		if (state != 4096): /* MEM_COMMIT */
			return -12
		# PAGE_NOACCESS (1) and PAGE_GUARD (0x100) pages fault on read.
		if ((protect & 1) || (protect & 256)): return -12
		int region_end = load_int64(info) + load_int64(info + 24)
		if (region_end <= p): return -12
		p = region_end
	return 0


int rt_sigaction(int signum, int* act, int* oldact):
	return -1


int sys_sigaltstack(int ss, int old_ss):
	return -1


/* Startup */

# The UTF-8 form of a GetEnvironmentStringsW block (NUL-separated entries
# ending in an empty one), in fresh pages; 0 when there is none.
char* win_utf8_environment(char* wide):
	if (wide == 0): return cast(char*, 0)
	int units = 0
	while ((load_int16(wide + units * 2) != 0) || (load_int16(wide + units * 2 + 2) != 0)): units = units + 1
	units = units + 2
	int size = cast(int32, WideCharToMultiByte(65001, 0, wide, units, cast(char*, 0), 0, 0, 0))
	if (size <= 0): return cast(char*, 0)
	int block = mmap(0, size, 3, 34)
	if (block < 0): return cast(char*, 0)
	WideCharToMultiByte(65001, 0, wide, units, cast(char*, block), size, 0, 0)
	return cast(char*, block)

# The PE entry stub calls _win_start (see code_generator/pe_64.w), which
# rebuilds the W (argc, argv) contract from the Windows command line and
# chains to _main. Memory comes from mmap directly because lib/memory.w's
# malloc is not necessarily part of the program.
int _main(int argc, int argv);


# Splits the command line with the CommandLineToArgvW rules: arguments are
# separated by spaces/tabs, double quotes group words, and backslashes
# are literal except before a quote, where each pair is one backslash and
# an odd one escapes the quote. The
# environment vector after argv's terminator points into the process
# environment block (NAME=value entries, each NUL-terminated, the block
# ending in an empty entry), skipping the hidden "=C:=C:\..." per-drive
# entries. Both are read through the wide calls and converted to UTF-8,
# so non-ASCII arguments and variables arrive intact whatever the system
# code page is.
int _win_start(int stub_argc, int stub_argv):
	char* cmd = win_utf8(GetCommandLineW())
	if (cmd == 0): cmd = c""
	int len = 0
	while (cmd[len] != 0): len = len + 1
	char* env = win_utf8_environment(GetEnvironmentStringsW())
	int env_count = 0
	if (env != 0):
		int e = 0
		while (env[e] != 0):
			if (env[e] != '='): env_count = env_count + 1
			while (env[e] != 0): e = e + 1
			e = e + 1
	# Worst case one argument per two characters; the block holds the
	# argv array, the environment vector, then the unquoted copy.
	int max_args = len / 2 + 2
	int slots = max_args + env_count + 2
	int block = mmap(0, slots * 8 + len + 1, 3, 34)
	if (block < 0): return _main(stub_argc, stub_argv)
	char** argv = cast(char**, block)
	char* buf = cast(char*, block + slots * 8)
	int argc = 0
	int i = 0
	int b = 0
	while (cmd[i] != 0):
		while ((cmd[i] == ' ') || (cmd[i] == 9)): i = i + 1
		if (cmd[i] == 0): break
		argv[argc] = buf + b
		argc = argc + 1
		int quoted = 0
		while (cmd[i] != 0):
			int slashes = 0
			while (cmd[i + slashes] == 92): slashes = slashes + 1
			if ((slashes > 0) && (cmd[i + slashes] == 34)):
				i = i + slashes
				for pair in range(slashes / 2):
					buf[b] = 92
					b = b + 1
				if (slashes & 1):
					buf[b] = 34
					b = b + 1
					i = i + 1
			else if (cmd[i] == 34): /* double quote toggles word grouping */
				quoted = 1 - quoted
				i = i + 1
			else if ((quoted == 0) && ((cmd[i] == ' ') || (cmd[i] == 9))): break
			else:
				buf[b] = cmd[i]
				b = b + 1
				i = i + 1
		buf[b] = 0
		b = b + 1
	argv[argc] = cast(char*, 0)
	int n = argc + 1
	if (env != 0):
		int e2 = 0
		while (env[e2] != 0):
			if (env[e2] != '='):
				argv[n] = env + e2
				n = n + 1
			while (env[e2] != 0): e2 = e2 + 1
			e2 = e2 + 1
	argv[n] = cast(char*, 0)
	return _main(argc, cast(int, argv))


/* No epoll or eventfd here: -ENOSYS makes lib/event_loop.w fall back to
   poll and lib/task_runtime.w to a pipe. */

int epoll_event_bytes():
	return 16


int epoll_event_data_offset():
	return 8


int epoll_create1(int flags):
	return -38


int epoll_ctl(int epfd, int op, int fd, int event):
	return -38


int epoll_wait(int epfd, int events, int maxevents, int timeout_ms):
	return -38


int eventfd2(int initval, int flags):
	return -38


# Positional I/O, truncate and openat live in lib/fs.w's win64 adapter
# (fs_native.w) only; these stubs keep other importers linkable.
int sys_pread(int fd, char* buf, int count, int offset):
	return -38


int sys_pwrite(int fd, char* buf, int count, int offset):
	return -38


int sys_ftruncate(int fd, int length):
	return -38


# flock(2) on one byte far beyond any file's data, so the lock (mandatory
# on Windows) never blocks reads or writes. A second handle in the same
# process contends like another process does. The same byte and rules as
# lib/fs.w's fs_native_flock, so both exclude each other.
int sys_flock(int fd, int operation):
	if (fd < 0): return -9
	int[4] overlapped
	overlapped[0] = 0
	overlapped[1] = 0
	overlapped[2] = 1 << 62
	overlapped[3] = 0
	int ok = 0
	if (operation & 8): ok = cast(int32, UnlockFileEx(fd, 0, 1, 0, cast(char*, &overlapped[0])))
	else:
		int flags = 0
		if (operation & 2): flags = flags + 2 /* LOCKFILE_EXCLUSIVE_LOCK */
		if (operation & 4): flags = flags + 1 /* LOCKFILE_FAIL_IMMEDIATELY */
		ok = cast(int32, LockFileEx(fd, flags, 0, 1, 0, cast(char*, &overlapped[0])))
	if (ok == 0): return win_errno(GetLastError())
	return 0


int sys_openat(int dirfd, char* path, int flags, int mode):
	return -38


# No getrandom here (WASI random_get / BCryptGenRandom are not wired
# up): ENOSYS, so the built-in map seed (structures/hash_table.w) falls
# back to address mixing and crypto/random.w to /dev/urandom.
int sys_getrandom(char* buf, int buflen, int flags):
	return -38
