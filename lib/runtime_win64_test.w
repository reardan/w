# wbuild: arch_only=win64 timeout=120000
# The Linux-shaped calls lib/ makes, on Windows x64: stat, chmod,
# rename, open flags, flock, poll, child processes and sockets. Runs under
# wine in tests_win64. Child processes are this same executable started
# with "--filter test_runtime_win64_child --role <role> ...".
import lib.testing
import lib.file
import lib.stat
import lib.process
import lib.net
import lib.env
import lib.str
import lib.path
import lib.self_exe


char* rt_path(char* name):
	return strjoin(c"bin/runtime_win64_", name)


int rt_write(char* path, char* text):
	int fd = open(path, 577, 420)
	asserts(c"open for writing", fd >= 0)
	assert_equal(strlen(text), write(fd, text, strlen(text)))
	return close(fd)


void rt_expect_text(char* path, char* expected):
	char* text = file_read_text(path)
	asserts(c"file is readable", text != 0)
	assert_strings_equal(expected, text)
	free(text)


process* rt_child(char* role, char* argument, char** envp, int new_group):
	char* self = self_exe_path()
	asserts(c"self path", self != 0)
	char** argv = strv_new(8)
	strv_set(argv, 0, self)
	strv_set(argv, 1, c"--filter")
	strv_set(argv, 2, c"test_runtime_win64_child")
	strv_set(argv, 3, c"--role")
	strv_set(argv, 4, role)
	strv_set(argv, 5, argument)
	spawn_options* opts = spawn_options_new()
	opts.env = envp
	opts.new_group = new_group
	opts.stdin_mode = process_pipe
	opts.stdout_mode = process_pipe
	process* p = process_spawn(self, argv, opts)
	free(opts)
	free(cast(char*, argv))
	asserts(c"child starts", p != 0)
	return p


# The text after "<key>=" up to the end of the line in a child's output.
char* rt_child_value(process* p, char* key):
	string_builder* out = string_new()
	char[256] chunk
	int n = read(p.stdout_fd, &chunk[0], 256)
	while (n > 0):
		for i in range(n): string_append_char(out, chunk[i])
		n = read(p.stdout_fd, &chunk[0], 256)
	asserts(c"end of a closed pipe reads as 0", n == 0)
	char* marker = strjoin(key, c"=")
	int at = index_of(out.data, marker)
	asserts(c"child reported the value", at >= 0)
	char* value = strclone(out.data + at + strlen(marker))
	for i in range(strlen(value)):
		if ((value[i] == 10) || (value[i] == 13)):
			value[i] = 0
			break
	string_free(out)
	free(marker)
	return value


void test_drive_paths():
	assert_strings_equal(c"C:/", path_dirname(c"C:/"))
	assert_strings_equal(c"C:/", path_dirname(c"C:/dir/"))
	assert_strings_equal(c"C:/dir", path_dirname(c"C:/dir/name"))
	assert_strings_equal(c".", path_dirname(c"name"))


void test_stat_and_chmod():
	char* path = rt_path(c"stat.txt")
	unlink(path)
	file_stat st
	assert_equal(-2, file_stat_path(path, &st))
	rt_write(path, c"hello")
	assert_equal(0, file_lstat_path(path, &st))
	assert_equal(5, st.size)
	assert_equal(32768 + 420, st.mode)
	asserts(c"recent mtime", st.mtime > 1600000000)
	assert_equal(0, chmod(path, 292))
	assert_equal(0, file_stat_path(path, &st))
	assert_equal(32768 + 292, st.mode)
	assert_equal(0, chmod(path, 420))
	assert_equal(0, file_stat_path(c"bin", &st))
	assert_equal(16384 + 493, st.mode)
	assert_equal(0, file_stat_path(self_exe_path(), &st))
	assert_equal(32768 + 493, st.mode)
	assert_equal(0, unlink(path))


void test_rename_new():
	char* old = rt_path(c"new-old.txt")
	char* target = rt_path(c"new-target.txt")
	rt_write(target, c"kept")
	# The no-replace rename refuses an existing name, then takes a free one.
	rt_write(old, c"new")
	assert_equal(-17, win_rename_new(old, target))
	rt_expect_text(target, c"kept")
	unlink(target)
	assert_equal(0, win_rename_new(old, target))
	assert_equal(-2, win_rename_new(old, target))
	unlink(target)


void test_rename_and_open_flags():
	char* old = rt_path(c"old.txt")
	char* target = rt_path(c"target.txt")
	unlink(old)
	rt_write(old, c"new text")
	rt_write(target, c"old text")
	assert_equal(0, rename(old, target))
	rt_expect_text(target, c"new text")
	assert_equal(-2, rename(old, target))
	# O_CREAT | O_EXCL | O_WRONLY on an existing file, then O_APPEND.
	assert_equal(-17, open(target, 64 + 128 + 1, 420))
	assert_equal(-2, open(old, 0, 0))
	int fd = open(target, 1024 + 1, 0)
	asserts(c"append open", fd >= 0)
	assert_equal(1, write(fd, c"!", 1))
	assert_equal(0, close(fd))
	rt_expect_text(target, c"new text!")
	assert_equal(0, unlink(target))


void test_flock():
	char* path = rt_path(c"lock")
	rt_write(path, c"")
	int first = open(path, 2, 0)
	int second = open(path, 2, 0)
	assert_equal(0, sys_flock(first, 2 + 4))
	assert_equal(-11, sys_flock(second, 2 + 4))
	assert_equal(0, sys_flock(first, 8))
	assert_equal(0, sys_flock(second, 2 + 4))
	# Closing releases the lock.
	close(second)
	assert_equal(0, sys_flock(first, 2 + 4))
	close(first)
	unlink(path)


void test_child_environment_arguments_and_pid():
	char** envp = strv_new(4)
	strv_set(envp, 0, c"RT_VALUE=from \xc3\x9c env")
	char* root = env_get(c"SystemRoot")
	if (root != 0): strv_set(envp, 1, strjoin(c"SystemRoot=", root))
	process* p = rt_child(c"env", c"a \"quoted\\\" b\\", envp, 0)
	asserts(c"child has a pid", p.pid > 0)
	char* value = rt_child_value(p, c"seen")
	assert_strings_equal(c"from \xc3\x9c env|a \"quoted\\\" b\\", value)
	assert_equal(0, process_wait(p))
	process_free(p)


# A reaped child keeps reporting the same exit code.
void test_exit_code_is_stable():
	char** argv = strv_new(4)
	strv_set(argv, 0, c"C:/Windows/System32/cmd.exe")
	strv_set(argv, 1, c"/d")
	strv_set(argv, 2, c"/c")
	strv_set(argv, 3, c"exit 7")
	process* p = process_spawn(argv[0], argv, 0)
	asserts(c"cmd.exe starts", p != 0)
	assert_equal(7, process_wait(p))
	assert_equal(7, process_wait(p))
	assert_equal(7, process_try_wait(p))
	process_free(p)


# Output of a program run to its end.
char* rt_output(char* path, char* a, char* b, char* d):
	char** argv = strv_new(5)
	strv_set(argv, 0, path)
	strv_set(argv, 1, a)
	strv_set(argv, 2, b)
	strv_set(argv, 3, d)
	process_result* r = process_run(path, argv, 0, 0, 30000)
	if (r == 0): return 0
	char* text = strclone(r.stdout_text)
	process_result_free(r)
	return text


void test_cmd_and_batch_arguments():
	char* shell = c"C:/Windows/System32/cmd.exe"
	char* text = rt_output(shell, c"/d", c"/c", c"echo \"a b\"&&echo second")
	asserts(c"cmd.exe runs", text != 0)
	assert_contains(text, c"\"a b\"")
	assert_contains(text, c"second")
	# A batch file's arguments are data: neither & nor %VAR% takes effect.
	char* path = rt_path(c"args.cmd")
	rt_write(path, c"@echo off\r\necho [%1]\r\necho [%2]\r\n")
	text = rt_output(path, c"x&echo injected", c"%OS% 50%", 0)
	asserts(c"batch file runs", text != 0)
	assert_contains(text, c"[\"x&echo injected\"]")
	# Wine's cmd.exe has no %name:~start,length% expansion, the escape.
	if (GetProcAddress(LoadLibraryA(c"ntdll.dll"), c"wine_get_version") == 0): assert_contains(text, c"[\"%OS% 50%\"]")
	asserts(c"line breaks are refused", rt_output(path, c"a\nb", 0, 0) == 0)
	unlink(path)


void test_poll_pipe():
	process* p = rt_child(c"echo", c"x", 0, 0)
	assert_equal(0, poll_single(p.stdout_fd, poll_in, 0) & poll_nval)
	process_close_stdin(p)
	int revents = poll_single(p.stdout_fd, poll_in, 20000)
	asserts(c"output or end of file arrives", (revents & (poll_in | poll_hup)) != 0)
	process_free(p)


# Killing a group takes the grandchild too: it holds the write end of the
# pipe, so end of file here means that it is gone.
void test_kill_group():
	process* p = rt_child(c"parent", c"x", 0, 1)
	char[1] ready
	int n = read(p.stdout_fd, &ready[0], 1)
	while ((n == 1) && (ready[0] != '@')): n = read(p.stdout_fd, &ready[0], 1)
	assert_equal(1, n)
	assert_equal(0, kill(p.pid, 0))
	int pid = p.pid
	assert_equal(0, process_kill_group(p, sigkill))
	int start = process_monotonic_ms()
	while (n > 0): n = read(p.stdout_fd, &ready[0], 1)
	assert_equal(0, n)
	asserts(c"the grandchild did not run to its end", process_monotonic_ms() - start < 15000)
	process_free(p)
	assert_equal(-3, kill(pid, 0))


void test_sockets():
	int listener = socket_tcp_ipv4()
	asserts(c"socket", listener >= 0)
	assert_equal(0, socket_set_reuseaddr(listener))
	assert_equal(0, socket_bind_ipv4(listener, 2130706433, 0))
	assert_equal(0, socket_listen(listener, 4))
	sockaddr_in addr
	assert_equal(0, socket_getsockname_ipv4(listener, &addr))
	int port = net_htons(addr.port)
	asserts(c"assigned port", port > 0)
	assert_equal(0, poll_single(listener, poll_in, 0))
	io_result r
	int client = net_connect_timeout_checked(2130706433, port, 5000, &r)
	asserts(c"connect", client >= 0)
	assert_equal(poll_in, poll_single(listener, poll_in, 5000))
	int server = socket_accept_connection(listener)
	asserts(c"accept", server >= 0)
	char[8] buf
	assert_equal(-11, socket_recv(client, &buf[0], 8, 0))
	assert_equal(3, write(server, c"abc", 3))
	assert_equal(poll_in, poll_single(client, poll_in, 5000))
	assert_equal(3, read(client, &buf[0], 8))
	assert_equal('c', buf[2])
	assert_equal(0, close(server))
	assert_equal(poll_in, poll_single(client, poll_in, 5000))
	assert_equal(0, socket_recv(client, &buf[0], 8, 0))
	assert_equal(0, close(client))
	assert_equal(0, close(listener))
	# Nothing listens there now.
	assert_equal(-1, net_connect_timeout_checked(2130706433, port, 5000, &r))


void test_socketpair():
	int[2] fds
	assert_equal(0, socket_pair(&fds[0]))
	int a = fds[0]
	int b = fds[1]
	char[4] buf
	assert_equal(2, socket_send(a, c"hi", 2, msg_nosignal()))
	assert_equal(2, socket_recv(b, &buf[0], 4, 0))
	assert_equal('i', buf[1])
	close(a)
	assert_equal(0, socket_recv(b, &buf[0], 4, 0))
	close(b)


# Wine before 10 has no AF_UNIX; Windows 10 and later do.
void test_unix_socket():
	int listener = socket_unix_stream()
	if (listener == -97): return
	asserts(c"unix socket", listener >= 0)
	char* path = rt_path(c"sock")
	unlink(path)
	assert_equal(0, socket_bind_unix(listener, path))
	assert_equal(0, socket_listen(listener, 1))
	file_stat st
	assert_equal(0, file_lstat_path(path, &st))
	assert_equal(49152, st.mode & 61440)
	int client = socket_unix_stream()
	assert_equal(0, socket_connect_unix(client, path))
	int server = socket_accept_connection(listener)
	asserts(c"accept", server >= 0)
	char[4] buf
	assert_equal(2, socket_send(client, c"ok", 2, msg_nosignal()))
	assert_equal(2, socket_recv(server, &buf[0], 4, 0))
	close(server)
	close(client)
	close(listener)
	assert_equal(0, unlink(path))


# Argument i from the end of this process's command line: the environment
# vector starts right after argv's terminator.
char* rt_argument_from_end(int i):
	char** envp = cast(char**, environ_ptr)
	return envp[-2 - i]


# Only does something in the child processes the tests above start.
void test_runtime_win64_child():
	if ((testing_filter == 0) || (strcmp(testing_filter, c"test_runtime_win64_child") != 0)): return
	char* role = rt_argument_from_end(1)
	if (strcmp(role, c"env") == 0):
		println(strjoin(c"seen=", strjoin(env_get(c"RT_VALUE"), strjoin(c"|", rt_argument_from_end(0)))))
	else if (strcmp(role, c"echo") == 0):
		char[1] ignored
		read(0, &ignored[0], 1)
	else if (strcmp(role, c"sleep") == 0): process_sleep_ms(30000)
	else if (strcmp(role, c"parent") == 0):
		char* self = self_exe_path()
		char** argv = strv_new(8)
		strv_set(argv, 0, self)
		strv_set(argv, 1, c"--filter")
		strv_set(argv, 2, c"test_runtime_win64_child")
		strv_set(argv, 3, c"--role")
		strv_set(argv, 4, c"sleep")
		strv_set(argv, 5, c"x")
		process_spawn(self, argv, 0)
		write(1, c"@", 1)
		process_sleep_ms(30000)
