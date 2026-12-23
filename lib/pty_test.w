# wbuild: x64 arch=arm64_darwin arch=win64 timeout=120000
# lib/pty.w sessions: a shell on a pseudo-terminal answers, sees the
# window size, and reports its exit status. Wine's console host does not
# connect a child to a pseudoconsole the way Windows does, so there only
# starting and freeing a session is tested.
import lib.testing
import lib.pty
import lib.env
import lib.process
import lib.str


int pty_test_on_wine():
	return os_windows() && (GetProcAddress(LoadLibraryA(c"ntdll.dll"), c"wine_get_version") != 0)


pty_session* pty_test_shell():
	char*[3] argv
	argv[1] = 0
	argv[2] = 0
	char* shell = c"/bin/sh"
	if (os_windows()): shell = c"C:/Windows/System32/cmd.exe"
	argv[0] = shell
	pty_session* s = pty_session_start(shell, &argv[0], env_current(), 0, 31, 97)
	asserts(c"session starts", s != 0)
	return s


void pty_test_send(pty_session* s, char* text):
	int length = strlen(text)
	int at = 0
	while (at < length):
		int n = pty_session_write(s, text + at, length - at)
		if (n == pty_would_block): process_sleep_ms(5)
		else:
			asserts(c"write", n > 0)
			at = at + n


# Reads until the output holds text; 0 after timeout_ms.
int pty_test_expect(pty_session* s, string_builder* seen, char* text, int timeout_ms):
	int start = process_monotonic_ms()
	char[512] block
	while (process_monotonic_ms() - start < timeout_ms):
		int n = pty_session_read(s, &block[0], 512)
		if (n > 0):
			for i in range(n):
				if (block[i] != 0): string_append_char(seen, block[i])
		if (index_of(seen.data, text) >= 0): return 1
		if (n <= 0): process_sleep_ms(10)
	print_error(seen.data)
	return 0


void test_pty_session_runs_a_shell():
	if (pty_test_on_wine()): return
	pty_session* s = pty_test_shell()
	assert_equal(process_status_running, pty_session_try_wait(s))
	string_builder* seen = string_new()
	# The command as echoed does not contain the text its output does.
	if (os_windows()): pty_test_send(s, c"echo pty^-works\r")
	else: pty_test_send(s, c"echo pty'-'works; stty size\r")
	asserts(c"output arrives", pty_test_expect(s, seen, c"pty-works", 30000))
	if (os_windows() == 0): asserts(c"window size", pty_test_expect(s, seen, c"31 97", 30000))
	assert_equal(0, pty_session_resize(s, 20, 60))
	if (os_windows() == 0):
		pty_test_send(s, c"stty size\r")
		asserts(c"new window size", pty_test_expect(s, seen, c"20 60", 30000))
	pty_test_send(s, c"exit 7\r")
	int start = process_monotonic_ms()
	int status = pty_session_try_wait(s)
	char[512] block
	while ((status == process_status_running) && (process_monotonic_ms() - start < 30000)):
		pty_session_read(s, &block[0], 512)
		process_sleep_ms(10)
		status = pty_session_try_wait(s)
	assert_equal(7, status)
	string_free(seen)
	pty_session_free(s)


void test_pty_session_free_kills_the_shell():
	pty_session* s = pty_test_shell()
	int start = process_monotonic_ms()
	pty_session_free(s)
	asserts(c"free does not wait for the shell", process_monotonic_ms() - start < 10000)
