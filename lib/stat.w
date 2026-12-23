/*
Portable file-metadata helpers on top of Linux statx(2) and the sibling
chmod / utimensat / fchownat / readlink / symlink wrappers in
lib/__arch__/syscalls.w.

struct statx (uapi/linux/stat.h) is 256 bytes with an identical field
layout on every Linux ABI the compiler targets; only the syscall NUMBER
differs (x86 383 / x64 332 / arm64 291). Parsing therefore lives once
here with explicit byte offsets. On i386, 64-bit fields are read via
load_word (low 32 bits) -- the same accepted limit lib/time.w documents
for time_now() and that libs/extras/vcs/index.w used for size/mtime.

Darwin translates stat64/lstat64 into this buffer layout and supports chmod.
Win64 / wasm metadata stubs return -1. Darwin's timestamp/ownership mutation
wrappers remain unsupported; callers see a negative errno-style failure.

Design notes: libs/standard/plans/05_filesystem.md (Phase 1 foundation),
docs/projects/unix_primitives.md (explicit utimens / chown).
*/
import lib.lib
import lib.__arch__.statfs


struct file_stat:
	int mode
	int size
	int blocks
	int mtime
	int atime
	int ctime
	int uid
	int gid
	int nlink
	int ino
	int dev


const int FILE_STATX_BUF_SIZE = 256
const int FILE_STATX_BASIC_STATS = 2047


# struct statx field offsets (verified against linux/stat.h).
const int FILE_STATX_NLINK_OFFSET = 16
const int FILE_STATX_UID_OFFSET = 20
const int FILE_STATX_GID_OFFSET = 24
const int FILE_STATX_MODE_OFFSET = 28
const int FILE_STATX_INO_OFFSET = 32
const int FILE_STATX_SIZE_OFFSET = 40


# stx_blocks: allocated 512-byte blocks (the figure du(1) sums), u64 at
# offset 48 -- read as the low word like size/ino, the same accepted
# 32-bit limit the module header documents.
const int FILE_STATX_BLOCKS_OFFSET = 48
const int FILE_STATX_ATIME_OFFSET = 64
const int FILE_STATX_CTIME_OFFSET = 96
const int FILE_STATX_MTIME_OFFSET = 112
const int FILE_STATX_DEV_MAJOR_OFFSET = 136
const int FILE_STATX_DEV_MINOR_OFFSET = 140


# S_IFMT / type bits from the st_mode word.
const int FILE_S_IFMT = 61440
const int FILE_S_IFREG = 32768
const int FILE_S_IFDIR = 16384
const int FILE_S_IFLNK = 40960
const int FILE_MODE_PERM_MASK = 511


# Pack major/minor into a single word (traditional low-8-minor makedev).
# Enough for comparing and printing; not a full 64-bit dev_t.
int file_stat_makedev(int major, int minor):
	return ((major & 4095) << 8) | (minor & 255)


# Fills `out` from a successful statx buffer. mode is u16 at offset 28;
# load_int then mask so the adjacent spare halfword is ignored.
void file_stat_from_statx(char* buf, file_stat* out):
	out.mode = load_int(buf + FILE_STATX_MODE_OFFSET) & 65535
	out.nlink = load_int(buf + FILE_STATX_NLINK_OFFSET)
	out.uid = load_int(buf + FILE_STATX_UID_OFFSET)
	out.gid = load_int(buf + FILE_STATX_GID_OFFSET)
	out.ino = load_word(buf + FILE_STATX_INO_OFFSET)
	out.size = load_word(buf + FILE_STATX_SIZE_OFFSET)
	out.blocks = load_word(buf + FILE_STATX_BLOCKS_OFFSET)
	out.atime = load_word(buf + FILE_STATX_ATIME_OFFSET)
	out.ctime = load_word(buf + FILE_STATX_CTIME_OFFSET)
	out.mtime = load_word(buf + FILE_STATX_MTIME_OFFSET)
	int major = load_int(buf + FILE_STATX_DEV_MAJOR_OFFSET)
	int minor = load_int(buf + FILE_STATX_DEV_MINOR_OFFSET)
	out.dev = file_stat_makedev(major, minor)


int file_statx_fill(char* path, int flags, file_stat* out):
	char* buf = cast(char*, malloc(FILE_STATX_BUF_SIZE))
	int err = statx(path, flags, FILE_STATX_BASIC_STATS, buf)
	if (err == 0): file_stat_from_statx(buf, out)
	free(buf)
	return err


# Follow symlinks (stat(2) behavior). Named file_stat_path rather than
# file_stat so it does not collide with the struct's constructor.
int file_stat_path(char* path, file_stat* out):
	return file_statx_fill(path, 0, out)


# Do not follow symlinks (lstat(2) behavior).
int file_lstat_path(char* path, file_stat* out):
	return file_statx_fill(path, at_symlink_nofollow, out)


int file_is_reg(file_stat* st):
	return (st.mode & FILE_S_IFMT) == FILE_S_IFREG


int file_is_dir(file_stat* st):
	return (st.mode & FILE_S_IFMT) == FILE_S_IFDIR


int file_is_lnk(file_stat* st):
	return (st.mode & FILE_S_IFMT) == FILE_S_IFLNK


int file_mode_perm(file_stat* st):
	return st.mode & FILE_MODE_PERM_MASK


# The permission bits of mode (low 12 bits: setuid/setgid/sticky and
# rwx) as four octal digits, e.g. "0644". Returns a malloc'd string.
char* file_mode_octal(int mode):
	char* digits = cast(char*, malloc(5))
	digits[4] = 0
	int i = 3
	int v = mode & 4095
	while (i >= 0):
		digits[i] = (v & 7) + '0'
		v = v / 8
		i = i - 1
	return digits


# Parse an octal mode string like "644" or "0644". Returns the value,
# or -1 for an empty string or any non-octal digit.
@must_use("a negative value means the text is not an octal mode")
int file_mode_parse_octal(char* s):
	if (s == 0): return -1
	if (s[0] == 0): return -1
	int result = 0
	int i = 0
	while (s[i]):
		int d = s[i] - '0'
		if ((d < 0) || (d > 7)): return -1
		result = result * 8 + d
		i = i + 1
	return result


# A short name for the file type: "regular file", "directory",
# "symbolic link" or "other".
char* file_type_name(file_stat* st):
	if (file_is_reg(st)): return c"regular file"
	if (file_is_dir(st)): return c"directory"
	if (file_is_lnk(st)): return c"symbolic link"
	return c"other"


@must_use("a negative value is the only sign that the mode was not set")
int file_chmod(char* path, int mode):
	return chmod(path, mode)


# Update atime/mtime to now. When create_if_missing is set and the path
# does not exist, create an empty regular file first (mode 0666 & ~umask
# via create_file's 420 = 0644 default used elsewhere in the tree).
int file_touch(char* path, int create_if_missing):
	int err = utimensat(path, 0, 0)
	if (err == 0): return 0
	if ((create_if_missing == 0) || (err != (0 - 2))):
		return err
	# ENOENT: create then stamp.
	int fd = create_file(path, 420)
	if (fd < 0):
		return fd
	close(fd)
	return utimensat(path, 0, 0)


# Set atime/mtime to the given whole-second stamps (nanoseconds = 0).
# `flags` is 0 to follow symlinks or at_symlink_nofollow() to not.
# Built as two word-sized timespecs so the layout matches every Linux
# ABI the compiler targets (see lib/time.w's timespec).
int file_utimens(char* path, int atime_sec, int mtime_sec, int flags):
	char* times = cast(char*, malloc(4 * __word_size__))
	save_word(times, atime_sec)
	save_word(times + __word_size__, 0)
	save_word(times + 2 * __word_size__, mtime_sec)
	save_word(times + 3 * __word_size__, 0)
	int err = utimensat(path, cast(int, times), flags)
	free(times)
	return err


# Follow symlinks. uid/gid of -1 leave that id unchanged (fchownat(2)).
int file_chown(char* path, int uid, int gid):
	return chown(path, uid, gid)


# Do not follow symlinks.
int file_lchown(char* path, int uid, int gid):
	return lchown(path, uid, gid)


# Copy the symlink target into buf (NUL-terminated when there is room).
# Returns the byte count of the target (excluding the NUL we may add),
# or a negative errno. When the kernel wrote exactly `size` bytes the
# buffer is not NUL-terminated -- match readlink(2).
int file_readlink(char* path, char* buf, int size):
	int n = readlink(path, buf, size)
	if (n < 0):
		return n
	if (n < size): buf[n] = 0
	return n


int file_symlink(char* target, char* linkpath):
	return symlink(target, linkpath)


# statfs(2) view of the filesystem containing a path (what df(1)
# reports). Unlike statx above, the raw struct layout differs between
# i386's statfs64 and the 64-bit generic statfs, so the parse lives in
# the per-arch lib/__arch__/statfs.w modules and this portable layer
# only names the normalized fields. Counts are in f_bsize-byte blocks;
# on i386 the kernel's 64-bit counters are read as their low word --
# the same accepted limit the module header documents. Darwin / win64 /
# wasm stub to -1 like the other wrappers.
struct file_fs_stat:
	int bsize
	int blocks
	int bfree
	int bavail
	int files
	int ffree


int file_statfs(char* path, file_fs_stat* out):
	char* buf = cast(char*, malloc(STATFS_BUF_SIZE))
	int* fields = cast(int*, malloc(6 * __word_size__))
	int err = statfs_fill(path, buf, fields)
	if (err == 0):
		out.bsize = fields[0]
		out.blocks = fields[1]
		out.bfree = fields[2]
		out.bavail = fields[3]
		out.files = fields[4]
		out.ffree = fields[5]
	free(buf)
	free(cast(char*, fields))
	return err
