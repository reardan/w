# wbuild: x64
import lib.testing
import lib.format


# Pid-scoped temp path so the 32- and 64-bit twins can run in parallel
# without clobbering each other's file (O_TRUNC on open).
char* fmt_test_path_cache
char* fmt_test_path():
	if (fmt_test_path_cache == 0):
		char* pid = itoa(getpid())
		fmt_test_path_cache = strjoin(c"bin/format_test_", pid)
		free(pid)
	return fmt_test_path_cache


# The runner picks the path once, so every test (each its own process
# under isolation) uses one file, and removes it at the end.
void testing_file_setup():
	fmt_test_path()


void testing_file_teardown():
	unlink(fmt_test_path_cache)


void test_printf_smoke():
	printf(c"printf smoke test\n")
	printf2(c"%d plus %d", 1, 2)
	printf(c"\n")


void test_vfprintf_to_file():
	char* path = fmt_test_path()
	/* O_WRONLY|O_CREAT|O_TRUNC */
	int fd = open(path, 577, 493)
	asserts(c"could not create temp file", fd >= 0)
	int* args = cast(int*, malloc(3 * __word_size__))
	args[0] = 42
	args[1] = cast(int, c"abc")
	args[2] = 'z'
	vfprintf(fd, c"d=%d s=%s c=%c %%", args, 3)
	free(args)
	close(fd)

	fd = open(path, 0, 0)
	char* buf = cast(char*, malloc(100))
	int n = read(fd, buf, 99)
	buf[n] = 0
	close(fd)
	assert_strings_equal(c"d=42 s=abc c=z %", buf)
	free(buf)


void test_hex_verb():
	char* path = fmt_test_path()
	int fd = open(path, 577, 493)
	int* args = cast(int*, malloc(__word_size__))
	args[0] = 255
	vfprintf(fd, c"%x", args, 1)
	free(args)
	close(fd)

	fd = open(path, 0, 0)
	char* buf = cast(char*, malloc(100))
	int n = read(fd, buf, 99)
	buf[n] = 0
	close(fd)
	assert_strings_equal(c"0x000000ff", buf)
	free(buf)
	# Last user of the temp file: clean it up so no residue lands in bin/.
	unlink(path)


void test_ftoa():
	char* got = ftoa(-2.5)
	assert_strings_equal(c"-2.5", got)
	free(got)
