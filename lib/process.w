/*
Process management: spawn/exec, pipes, wait/status, timeouts, env/cwd.

process_spawn forks and execs a program with per-stream stdio control
(inherit, pipe or /dev/null), an optional working directory and an
optional environment vector (see lib/env.w). process_run is the
convenience wrapper a test runner wants: pipe everything, feed stdin,
drain stdout and stderr concurrently with poll, and enforce a timeout.
process_run_bytes is the same wrapper with an explicit stdin byte count,
so the input may contain embedded NUL bytes (process_run measures its
stdin_text with strlen and stops at the first NUL).

Status convention: process_wait and friends return the decoded status —
the exit code 0..255 for a normal exit, 128 + signum when a signal killed
the child (the shell convention, so SIGKILL reads as 137) — or a negative
kernel errno when the wait itself failed. The raw wait4 status stays in
process.status. Distinct sentinels report non-statuses:
process_status_running (-1000) and process_status_timeout (-1001);
both are outside the errno range (-4095..-1), so the three failure kinds
cannot collide.

Descriptors: process_make_pipe creates its pipes close-on-exec
(pipe2 + o_cloexec), and a spawned child closes every descriptor above
2 before execve (close_range, or a close loop up to
process_close_fd_limit where the kernel lacks it), so a child sees only
the stdin/stdout/stderr it was given -- never another child's pipe ends
(which would hold that child's EOF open) or the parent's files and
sockets. spawn_options.keep_fds = 1 restores plain fork+exec inheritance
of non-close-on-exec descriptors.

Process groups: spawn_options.new_group = 1 makes the child the leader
of its own process group (setpgid on both sides of the fork, so the
group exists whichever side runs first), and every timeout kill in this
module -- process_wait_or_kill, process_run's deadline, process_free of
a still-running child -- signals the whole group via process_kill_group,
so grandchildren (a test's `sleep`, a shell pipeline) die with the
child. It is opt-in because a child outside the caller's group no longer
receives the terminal's Ctrl-C (the parent must forward or clean up), a
background-group child that reads an inherited tty stops on SIGTTIN, and
callers such as tools/wexec.w sweep their own worker groups and need
step children to stay inside them. Without new_group, process_kill_group
still kills the direct child (its kill(-pid) finds no group: only the
child itself could have created one with its pid as the id).

A last word before the kill: spawn_options.on_timeout, when set, is
called once by process_run (not on Windows) when its deadline passes,
with the child's pid, before anything is killed. It may signal the
child (tools/wexec.w sends SIGQUIT, on which a program run with
W_TRACE_THREADS writes its thread trace) and returns the milliseconds
process_run keeps draining the child's output before the SIGKILL. The
result is process_status_timeout either way, also when the child exits
during that grace period.

Reaping: process_free reaps the child. A child that already exited is
collected with WNOHANG; one still running is SIGKILLed (its group too)
and then reaped with a blocking wait -- freeing the handle is the last
chance to collect it, so the alternative would be a guaranteed zombie.
Callers that want a child to outlive its handle must not free it.

Timeouts poll with WNOHANG + nanosleep against a CLOCK_MONOTONIC deadline
rather than signal-based timers: x86-64 signal handlers would need an
SA_RESTORER trampoline the runtime does not provide (see the
rt_sigaction note in lib/__arch__/x64/syscalls.w).
*/
import lib.lib
import lib.env
import lib.__arch__.pipe_write
import structures.string

const int process_status_running = -1000
const int process_status_timeout = -1001


/* stdio modes for spawn_options */

const int process_inherit = 0
const int process_pipe = 1
const int process_null = 2


/* Sentinels returned by the wait family (outside the errno range). */


/* Common signal numbers for process_kill. */

const int sigint = 2
const int sigkill = 9
const int sigterm = 15


/* PATH lookup: execve (and so process_spawn) does none. */

type process_path_check = fn(char*) -> int


# 1 when path opens for reading: process_which's notion of "there".
int process_path_readable(char* path):
	int fd = open(path, 0, 0)
	if (fd < 0): return 0
	close(fd)
	return 1


# Resolve a command name against PATH. A name containing '/' (or '\'
# on Windows) is returned as-is. Otherwise returns a fresh
# "<dir>/<name>" for the first PATH entry that usable() accepts, or 0
# when none does. Empty entries are skipped; an unset PATH searches
# /usr/bin:/bin. On Windows the separator is ';', the default is
# C:/Windows/System32, and each directory is tried for name with .exe,
# .cmd and .bat appended before the bare name.
char* process_which_by(char* name, process_path_check* usable):
	int win = os_windows()
	int i = 0
	while (name[i] != 0):
		if ((name[i] == '/') || (win && (name[i] == 92))):
			return name
		i = i + 1
	char* path = env_get(c"PATH")
	char path_sep = ':'
	if (win): path_sep = ';'
	if (path == 0):
		path = c"/usr/bin:/bin"
		if (win): path = c"C:/Windows/System32"
		if (os_android()): path = c"/system/bin"
	string_builder* candidate = string_new()
	char* found = 0
	int p = 0
	while ((found == 0) && (path[p] != 0)):
		string_clear(candidate)
		while ((path[p] != path_sep) && (path[p] != 0)):
			string_append_char(candidate, path[p])
			p = p + 1
		if (path[p] != 0): p = p + 1
		if (candidate.length > 0):
			string_append_char(candidate, '/')
			string_append(candidate, name)
			if (win):
				char*[3] extensions
				extensions[0] = c".exe"
				extensions[1] = c".cmd"
				extensions[2] = c".bat"
				for i in range(3):
					if (found != 0): break
					string_append(candidate, extensions[i])
					if (usable(candidate.data)): found = strclone(candidate.data)
					candidate.length = candidate.length - 4
					candidate.data[candidate.length] = 0
			if ((found == 0) && usable(candidate.data)): found = strclone(candidate.data)
	string_free(candidate)
	return found


# process_which_by with the readable-file check.
char* process_which(char* name):
	return process_which_by(name, process_path_readable)


/* NULL-terminated char* vector builder (argv/envp for execve). */

# A vector with room for capacity entries, every slot NULL.
char** strv_new(int capacity):
	char* vector = cast(char*, malloc((capacity + 1) * __word_size__))
	for i in range(capacity + 1): save_word(vector + i * __word_size__, 0)
	return cast(char**, vector)


void strv_set(char** v, int i, char* s):
	save_word(cast(char*, v) + i * __word_size__, cast(int, s))


char* strv_get(char** v, int i):
	return env_entry_at(v, i)


# spawn_options.on_timeout: called with the child's pid when
# process_run's deadline passes; returns the grace period in ms.
type process_timeout_fn = fn(int) -> int


struct spawn_options:
	char** env       # 0 = inherit the current environment
	char* cwd        # 0 = inherit the current directory
	int stdin_mode   # process_inherit / process_pipe / process_null
	int stdout_mode
	int stderr_mode
	int new_group    # 1 = child leads its own process group (see the header)
	int keep_fds     # 1 = child inherits non-close-on-exec fds above 2
	process_timeout_fn* on_timeout   # process_run: a last word before the kill (see the header)
	int no_console   # 1 = on Windows, the child does not share this
					 # process's console, so closing that leaves it running


spawn_options* spawn_options_new():
	spawn_options* opts = new spawn_options()
	opts.env = 0
	opts.cwd = 0
	opts.stdin_mode = process_inherit
	opts.stdout_mode = process_inherit
	opts.stderr_mode = process_inherit
	opts.new_group = 0
	opts.keep_fds = 0
	opts.on_timeout = 0
	opts.no_console = 0
	return opts


struct process:
	int pid
	int stdin_fd     # parent's write end, -1 when not piped
	int stdout_fd    # parent's read end, -1 when not piped
	int stderr_fd    # parent's read end, -1 when not piped
	int status       # raw wait4 status (Unix) or exit code (Windows), valid once reaped
	int reaped
	int win_handle   # Windows: process HANDLE; 0 on Unix
	int win_job      # Windows: job object of a new_group child, else 0


# Upper bound for the child's close loop when close_range is missing
# (Linux before 5.9, Darwin): descriptors above it stay open there.
const int process_close_fd_limit = 1024


# The kernel writes two 32-bit fds regardless of architecture. Both ends
# are close-on-exec: process_redirect's dup2 onto 0/1/2 clears the flag
# on the copy a child keeps, and no unrelated exec inherits them.
int process_make_pipe(int* read_end, int* write_end):
	char* kernel_fds = cast(char*, malloc(8))
	int err = pipe2(cast(int*, kernel_fds), o_cloexec)
	if (err < 0):
		free(kernel_fds)
		return err
	*read_end = load_int32(kernel_fds)
	*write_end = load_int32(kernel_fds + 4)
	free(kernel_fds)
	return 0


# Child-side helper: point target_fd (0, 1 or 2) at fd and drop the
# original descriptor. When fd already is target_fd (the parent had that
# slot closed) there is nothing to dup -- dup2 would be a no-op that
# leaves close-on-exec set, and arm64's dup3 rejects it -- so just clear
# the flag.
void process_redirect(int fd, int target_fd):
	if (fd == target_fd):
		sys_fcntl(fd, f_setfd, 0)
		return
	dup2(fd, target_fd)
	if (fd > 2): close(fd)


# Child-side helper: close every descriptor from first up, so execve
# hands the new image only what the caller arranged on 0, 1 and 2.
void process_close_from(int first):
	if (close_range(first, -1, 0) == 0): return
	int fd = first
	while (fd < process_close_fd_limit):
		close(fd)
		fd = fd + 1


# Child-side helper: open /dev/null onto target_fd. Mode 0 reads (stdin),
# mode 1 writes (stdout/stderr).
void process_redirect_null(int target_fd, int mode):
	int fd = open(c"/dev/null", mode, 0)
	if (fd >= 0): process_redirect(fd, target_fd)


void process_close_fd_if_open(int fd):
	if (fd >= 0): close(fd)


# Append one argument quoted by the CommandLineToArgvW rules: wrapped in
# double quotes when it is empty or holds whitespace, a double quote
# escaped with a backslash, and the backslashes before one doubled.
void process_cmdline_append_arg(string_builder* s, char* arg):
	int quoted = arg[0] == 0
	int j = 0
	while (arg[j] != 0):
		if ((arg[j] == ' ') || (arg[j] == 9)): quoted = 1
		j = j + 1
	if (quoted): string_append_char(s, '"')
	int slashes = 0
	j = 0
	while (arg[j] != 0):
		if (arg[j] == '"'):
			for i in range(slashes + 1): string_append_char(s, 92)
		if (arg[j] == 92): slashes = slashes + 1
		else: slashes = 0
		string_append_char(s, arg[j])
		j = j + 1
	if (quoted):
		for i in range(slashes): string_append_char(s, 92)
		string_append_char(s, '"')


# 1 when text ends in suffix, ignoring ASCII case.
int process_ends_with_nocase(char* text, char* suffix):
	int at = strlen(text) - strlen(suffix)
	if (at < 0): return 0
	for i in range(strlen(suffix)):
		int c = text[at + i]
		if ((c >= 'A') && (c <= 'Z')): c = c + 32
		if (c != suffix[i]): return 0
	return 1


# One argument of a batch file. cmd.exe expands %NAME% even in quotes and
# knows no backslash escapes, so quotes are doubled and each % is followed
# by an empty expansion. Returns 0 for a line break, which cmd.exe cannot
# carry in an argument.
int process_cmdline_append_batch(string_builder* s, char* arg):
	string_append_char(s, '"')
	int i = 0
	int slashes = 0
	while (arg[i] != 0):
		int c = arg[i]
		if ((c == 10) || (c == 13)): return 0
		if (c == '"'):
			for k in range(slashes): string_append_char(s, 92)
			string_append_char(s, '"')
		if (c == '%'): string_append(s, c"%%cd:~,")
		if (c == 92): slashes = slashes + 1
		else: slashes = 0
		string_append_char(s, c)
		i = i + 1
	for k in range(slashes): string_append_char(s, 92)
	string_append_char(s, '"')
	return 1


# Windows: build the flattened command-line string CreateProcessW expects,
# or 0 when argv cannot be expressed.
# The first token is path -- the program the caller resolved -- not argv[0],
# because CreateProcessW locates the executable from the command line's
# first token (lpApplicationName stays NULL to keep its .exe searching).
#
# Two programs do not parse arguments the usual way. A batch file runs
# through cmd.exe with its arguments escaped for it, so their text is
# never executed. For cmd.exe itself, what follows /c or /k is a command
# line in its own syntax and passes unchanged, like sh -c.
char* process_build_cmdline(char* path, char** argv):
	string_builder* s = string_new()
	int batch = process_ends_with_nocase(path, c".cmd") || process_ends_with_nocase(path, c".bat")
	int shell = process_ends_with_nocase(path, c"cmd.exe")
	if (batch): string_append(s, c"cmd.exe /e:ON /v:OFF /d /s /c \"\"")
	int program = s.length
	if (batch): string_append(s, path)
	else: process_cmdline_append_arg(s, path)
	# CreateProcessW's command-line search does not accept '/' in the
	# program token ("bin/wv2.exe" fails to spawn), unlike the file APIs;
	# flip the separators in the program token only (arguments stay as
	# given: W tools accept either).
	int p = program
	while (p < s.length):
		if (s.data[p] == '/'): s.data[p] = 92
		p = p + 1
	if (batch): string_append_char(s, '"')
	int i = 1
	if (strv_get(argv, 0) == 0): i = 0
	int raw = 0
	int ok = 1
	while (1):
		char* arg = strv_get(argv, i)
		if (arg == 0): break
		string_append_char(s, ' ')
		if (batch):
			if (process_cmdline_append_batch(s, arg) == 0): ok = 0
		else if (raw):
			if (raw == 1): string_append_char(s, '"')
			string_append(s, arg)
			raw = 2
		else:
			process_cmdline_append_arg(s, arg)
			if (shell && (process_ends_with_nocase(arg, c"/c") || process_ends_with_nocase(arg, c"/k"))): raw = 1
		i = i + 1
	if (batch || (raw == 2)): string_append_char(s, '"')
	# Detach the data buffer; free the builder struct but keep the string.
	char* result = s.data
	free(s)
	if (ok == 0):
		free(result)
		return 0
	return result


# Windows counterpart of process_close_fd_if_open: -1 means "never opened".
void process_win_close_if_open(int handle):
	if (handle >= 0): CloseHandle(handle)


# Windows: create an anonymous pipe and mark the child-facing end inheritable.
# child_is_read_end selects which end the child will use (1 = read, 0 = write).
# parent_end and child_end receive the two handle values.
# Returns 0 on success, -1 on failure.
int process_win_pipe(int* parent_end, int* child_end, int child_is_read_end):
	int read_end = 0
	int write_end = 0
	if (CreatePipe(&read_end, &write_end, 0, 0) == 0): return -1
	# Make the child-facing handle inheritable; keep the parent-facing
	# handle non-inheritable so it isn't passed to grandchildren.
	int child_h = 0
	int parent_h = 0
	if (child_is_read_end):
		child_h = read_end
		parent_h = write_end
	else:
		child_h = write_end
		parent_h = read_end
	SetHandleInformation(child_h, 1, 1)   # HANDLE_FLAG_INHERIT = 1
	*parent_end = parent_h
	*child_end = child_h
	return 0


# Windows process spawn: build STARTUPINFOW + PROCESS_INFORMATION buffers,
# call CreateProcessW, and return a process* with win_handle set.
# STARTUPINFOW on x64 is 104 bytes; PROCESS_INFORMATION is 24 bytes.
process* process_spawn_windows(char* path, char** argv, spawn_options* opts):
	int stdin_parent = -1    # write end kept by parent
	int stdin_child = -1     # read end given to child
	int stdout_parent = -1   # read end kept by parent
	int stdout_child = -1    # write end given to child
	int stderr_parent = -1
	int stderr_child = -1
	int err = 0

	if (opts.stdin_mode == process_pipe): err = process_win_pipe(&stdin_parent, &stdin_child, 1)
	if ((err == 0) && (opts.stdout_mode == process_pipe)):
		err = process_win_pipe(&stdout_parent, &stdout_child, 0)
	if ((err == 0) && (opts.stderr_mode == process_pipe)):
		err = process_win_pipe(&stderr_parent, &stderr_child, 0)

	if (err != 0):
		process_win_close_if_open(stdin_parent)
		process_win_close_if_open(stdin_child)
		process_win_close_if_open(stdout_parent)
		process_win_close_if_open(stdout_child)
		process_win_close_if_open(stderr_parent)
		process_win_close_if_open(stderr_child)
		return 0

	# STARTUPINFOW layout on x64 (104 bytes, all zeros except what we set):
	#   offset  0: cb (int32) = 104
	#   offset 60: dwFlags (int32) = STARTF_USESTDHANDLES (0x100) when piping
	#   offset 80: hStdInput  (int64 handle)
	#   offset 88: hStdOutput (int64 handle)
	#   offset 96: hStdError  (int64 handle)
	int si_size = 104
	char* si = cast(char*, malloc(si_size))
	int k = 0
	while (k < si_size):
		si[k] = 0
		k = k + 1
	save_int32(si, si_size)   # cb

	int use_handles = 0
	if ((stdin_child >= 0) || (stdout_child >= 0) || (stderr_child >= 0)): use_handles = 1
	if (opts.stdin_mode == process_null): use_handles = 1
	if (opts.stdout_mode == process_null): use_handles = 1
	if (opts.stderr_mode == process_null): use_handles = 1
	# Without a console to share, an inherited stream has to be passed on
	# explicitly.
	if (win_has_console() == 0): use_handles = 1

	# NUL-device handles opened for process_null streams; the parent
	# closes them once CreateProcessW has duplicated them into the child.
	int null_stdin = -1
	int null_stdout = -1
	int null_stderr = -1
	if (use_handles):
		save_int32(si + 60, 256)  # dwFlags = STARTF_USESTDHANDLES (0x100)
		# Determine handles for each stream
		int h_stdin = GetStdHandle(-10)
		int h_stdout = GetStdHandle(-11)
		int h_stderr = GetStdHandle(-12)
		if (opts.stdin_mode == process_pipe): h_stdin = stdin_child
		if (opts.stdin_mode == process_null):
			null_stdin = CreateFileA(c"NUL", cast(int, 2147483648), 3, 0, 3, 128, 0)
			SetHandleInformation(null_stdin, 1, 1)  # HANDLE_FLAG_INHERIT
			h_stdin = null_stdin
		if (opts.stdout_mode == process_pipe): h_stdout = stdout_child
		if (opts.stdout_mode == process_null):
			null_stdout = CreateFileA(c"NUL", 1073741824, 3, 0, 3, 128, 0)
			SetHandleInformation(null_stdout, 1, 1)
			h_stdout = null_stdout
		if (opts.stderr_mode == process_pipe): h_stderr = stderr_child
		if (opts.stderr_mode == process_null):
			null_stderr = CreateFileA(c"NUL", 1073741824, 3, 0, 3, 128, 0)
			SetHandleInformation(null_stderr, 1, 1)
			h_stderr = null_stderr
		save_word(si + 80, h_stdin)
		save_word(si + 88, h_stdout)
		save_word(si + 96, h_stderr)

	# PROCESS_INFORMATION layout on x64 (24 bytes):
	#   offset 0: hProcess (int64)
	#   offset 8: hThread  (int64)
	#   offset 16: dwProcessId (int32)
	#   offset 20: dwThreadId  (int32)
	char* pi = cast(char*, malloc(24))
	k = 0
	while (k < 24):
		pi[k] = 0
		k = k + 1

	char* cmdline = process_build_cmdline(path, argv)
	int job = 0
	int* job_out = 0
	if (opts.new_group): job_out = &job
	int ok = 0
	int flags = 0
	if (opts.no_console): flags = 134217728 /* CREATE_NO_WINDOW */
	if (cmdline != 0): ok = win_spawn(cmdline, opts.env, opts.cwd, 1, flags, si, pi, job_out)
	free(cmdline)
	free(si)
	# The child holds its own copies of the NUL handles now (or was never
	# created); the parent's are no longer needed either way.
	process_win_close_if_open(null_stdin)
	process_win_close_if_open(null_stdout)
	process_win_close_if_open(null_stderr)

	if (ok == 0):
		# CreateProcessW failed
		process_win_close_if_open(stdin_parent)
		process_win_close_if_open(stdin_child)
		process_win_close_if_open(stdout_parent)
		process_win_close_if_open(stdout_child)
		process_win_close_if_open(stderr_parent)
		process_win_close_if_open(stderr_child)
		free(pi)
		return 0

	int proc_handle = load_int64(pi)
	int thread_handle = load_int64(pi + 8)
	int process_id = load_int32(pi + 16)
	free(pi)
	# Close thread handle immediately — we only need the process handle.
	CloseHandle(thread_handle)
	# Close the child-facing ends now that the child has them.
	process_win_close_if_open(stdin_child)
	process_win_close_if_open(stdout_child)
	process_win_close_if_open(stderr_child)

	process* p = new process()
	p.pid = process_id
	p.win_handle = proc_handle
	p.win_job = job
	p.stdin_fd = stdin_parent
	p.stdout_fd = stdout_parent
	p.stderr_fd = stderr_parent
	p.status = 0
	p.reaped = 0
	return p


# Fork and exec path with the given NULL-terminated argv. opts may be 0
# for all defaults. Returns 0 when pipe or fork creation failed; exec or
# chdir failure inside the child surfaces as exit status 127 (the shell
# convention for "command not found").
process* process_spawn(char* path, char** argv, spawn_options* opts):
	spawn_options* defaults = 0
	if (opts == 0):
		defaults = spawn_options_new()
		opts = defaults

	# Dispatch to the Windows path when running on Windows.
	if (os_windows()):
		process* wp = process_spawn_windows(path, argv, opts)
		if (defaults != 0): free(defaults)
		return wp

	int stdin_read = -1
	int stdin_write = -1
	int stdout_read = -1
	int stdout_write = -1
	int stderr_read = -1
	int stderr_write = -1
	int err = 0
	if (opts.stdin_mode == process_pipe): err = process_make_pipe(&stdin_read, &stdin_write)
	if ((err == 0) && (opts.stdout_mode == process_pipe)):
		err = process_make_pipe(&stdout_read, &stdout_write)
	if ((err == 0) && (opts.stderr_mode == process_pipe)):
		err = process_make_pipe(&stderr_read, &stderr_write)

	int pid = 0
	if (err == 0):
		pid = fork()
		if (pid < 0): err = pid

	if (err != 0):
		process_close_fd_if_open(stdin_read)
		process_close_fd_if_open(stdin_write)
		process_close_fd_if_open(stdout_read)
		process_close_fd_if_open(stdout_write)
		process_close_fd_if_open(stderr_read)
		process_close_fd_if_open(stderr_write)
		if (defaults != 0): free(defaults)
		return 0

	if (pid == 0):
		# Child. Join the new group before anything else, so a
		# timeout's group kill cannot miss a grandchild forked early.
		if (opts.new_group): setpgid(0, 0)
		# Drop the parent's pipe ends first so EOF propagates
		# (a retained stdin write end would keep the child's stdin
		# open forever).
		process_close_fd_if_open(stdin_write)
		process_close_fd_if_open(stdout_read)
		process_close_fd_if_open(stderr_read)
		if (opts.stdin_mode == process_pipe): process_redirect(stdin_read, 0)
		if (opts.stdin_mode == process_null): process_redirect_null(0, 0)
		if (opts.stdout_mode == process_pipe): process_redirect(stdout_write, 1)
		if (opts.stdout_mode == process_null): process_redirect_null(1, 1)
		if (opts.stderr_mode == process_pipe): process_redirect(stderr_write, 2)
		if (opts.stderr_mode == process_null): process_redirect_null(2, 1)
		if (opts.cwd != 0):
			if (chdir(opts.cwd) < 0): exit(127)
		char** envp = opts.env
		if (envp == 0): envp = env_current()
		if (opts.keep_fds == 0): process_close_from(3)
		execve(path, argv, envp)
		exit(127)

	# Parent: the same setpgid from this side (the shell job-control
	# idiom), so the group exists before process_spawn returns. Losing
	# the race to the child's own call (EACCES once it has exec'd) leaves
	# exactly the intended group, so failure is ignored.
	if (opts.new_group): setpgid(pid, pid)
	# Drop the child's pipe ends.
	process_close_fd_if_open(stdin_read)
	process_close_fd_if_open(stdout_write)
	process_close_fd_if_open(stderr_write)
	if (defaults != 0): free(defaults)

	process* p = new process()
	p.pid = pid
	p.win_handle = 0
	p.stdin_fd = stdin_write
	p.stdout_fd = stdout_read
	p.stderr_fd = stderr_read
	p.status = 0
	p.reaped = 0
	return p


# Exit code for a normal exit, 128 + signum for a signal death. Windows has
# no signals: process.status holds the exit code itself there.
int process_decode_status(int status):
	if (os_windows()): return status
	int sig = status & 127
	if (sig == 0): return (status >> 8) & 255
	return 128 + sig


# Close the parent's write end of the child's stdin, delivering EOF.
void process_close_stdin(process* p):
	if (p.stdin_fd >= 0):
		close(p.stdin_fd)
		p.stdin_fd = -1


# Blocking reap. Returns the decoded status, or a negative errno when
# wait4 failed.
int process_wait(process* p):
	if (p.reaped): return process_decode_status(p.status)
	if (p.win_handle != 0):
		# Windows: INFINITE = 0xFFFFFFFF (unsigned); as a signed int it is -1.
		WaitForSingleObject(p.win_handle, -1)
		int code = 0
		GetExitCodeProcess(p.win_handle, &code)
		CloseHandle(p.win_handle)
		p.win_handle = 0
		p.status = code
		p.reaped = 1
		return code
	# Pre-zero: the kernel writes a 32-bit status, W ints are word-sized.
	int status = 0
	int err = wait4(p.pid, &status, 0, 0)
	if (err < 0):
		return err
	p.status = status
	p.reaped = 1
	return process_decode_status(status)


# Non-blocking reap (WNOHANG). Returns process_status_running() while the
# child lives, otherwise like process_wait.
int process_try_wait(process* p):
	if (p.reaped): return process_decode_status(p.status)
	if (p.win_handle != 0):
		# WaitForSingleObject with timeout 0: WAIT_TIMEOUT = 258
		int r = WaitForSingleObject(p.win_handle, 0)
		if (r == 258):
			return process_status_running
		int code = 0
		GetExitCodeProcess(p.win_handle, &code)
		CloseHandle(p.win_handle)
		p.win_handle = 0
		p.status = code
		p.reaped = 1
		return code
	int status = 0
	int err = wait4(p.pid, &status, 1, 0)
	if (err < 0):
		return err
	if (err == 0):
		return process_status_running
	p.status = status
	p.reaped = 1
	return process_decode_status(status)


int process_kill(process* p, int sig):
	if (p.reaped): return 0
	if (p.win_handle != 0):
		if (TerminateProcess(p.win_handle, 1) == 0): return -1
		return 0
	return kill(p.pid, sig)


# Like process_kill, but when the child leads its own process group
# (spawn_options.new_group) every member of that group is signaled too.
# Safe for any unreaped child: a group whose id is the child's pid can
# only have been created by the child itself, so kill(-pid) otherwise
# fails with ESRCH and only the direct child is signaled.
int process_kill_group(process* p, int sig):
	if (p.reaped): return 0
	if (p.win_handle != 0):
		if ((p.win_job != 0) && (win_job_kill(p.win_job) == 0)): return 0
		return process_kill(p, sig)
	kill(0 - p.pid, sig)
	return kill(p.pid, sig)


# Milliseconds on the monotonic clock. Only differences are meaningful.
int process_monotonic_ms(): # overflow: wrap (monotonic milliseconds: only differences are meaningful)
	int* ts = cast(int*, malloc(2 * __word_size__))
	clock_gettime(1, ts)
	int seconds = 0
	int nanos = 0
	if (__word_size__ == 8):
		seconds = load_int64(cast(char*, ts))
		nanos = load_int64(cast(char*, ts) + 8)
	else:
		seconds = load_int32(cast(char*, ts))
		nanos = load_int32(cast(char*, ts) + 4)
	free(ts)
	return seconds * 1000 + nanos / 1000000


void process_sleep_ms(int ms):
	char* ts = cast(char*, malloc(2 * __word_size__))
	save_word(ts, ms / 1000)
	save_word(ts + __word_size__, (ms % 1000) * 1000000)
	nanosleep(cast(int*, ts), 0)
	free(ts)


# Reap whichever of the listed unreaped children exits first. Returns
# the index into `kids` (>= 0). When hang is 0 and none have exited,
# returns process_status_running(). Wait failures return a negative
# errno; an empty list returns -EINVAL (-22). Already-reaped entries are
# skipped. Decoded status lives on kids[i]. See
# docs/projects/unix_primitives.md.
int process_wait_any(list[process*] kids, int hang):
	if ((kids == 0) || (kids.length == 0)): return 0 - 22
	int i = 0
	while (i < kids.length):
		process* p = kids[i]
		if ((p != 0) && (p.reaped == 0)):
			int decoded = process_try_wait(p)
			if (decoded != process_status_running):
				# Exit/signal statuses are >= 0; wait errno is negative.
				if (decoded < 0):
					return decoded
				return i
		i = i + 1
	if (hang == 0):
		return process_status_running
	# Blocking: wait for any child, then match against the list.
	# Windows has no wait4(-1); keep polling try_wait with a short sleep.
	if (os_windows()):
		while (1):
			i = 0
			while (i < kids.length):
				process* p = kids[i]
				if ((p != 0) && (p.reaped == 0)):
					int decoded = process_try_wait(p)
					if (decoded != process_status_running):
						if (decoded < 0):
							return decoded
						return i
				i = i + 1
			process_sleep_ms(2)
	while (1):
		int status = 0
		int pid = wait4(0 - 1, &status, 0, 0)
		if (pid < 0):
			return pid
		i = 0
		while (i < kids.length):
			process* p = kids[i]
			if ((p != 0) && (p.reaped == 0) && (p.pid == pid)):
				p.status = status
				p.reaped = 1
				return i
			i = i + 1
		# Reaped a child that is not in the list; keep waiting.


# Wait up to timeout_ms. On expiry returns process_status_timeout() and
# leaves the child running so the caller decides between process_kill and
# more waiting. timeout_ms <= 0 degrades to a blocking process_wait.
int process_wait_timeout(process* p, int timeout_ms):
	if (timeout_ms <= 0): return process_wait(p)
	int deadline = process_monotonic_ms() + timeout_ms
	int decoded = process_try_wait(p)
	while (decoded == process_status_running):
		if ((deadline - process_monotonic_ms()) <= 0):
			return process_status_timeout
		process_sleep_ms(2)
		decoded = process_try_wait(p)
	return decoded


# Like process_wait_timeout, but on expiry SIGKILLs (with its process
# group, see process_kill_group) and reaps the child. Still returns
# process_status_timeout() in that case; the post-kill raw status is in
# p.status.
int process_wait_or_kill(process* p, int timeout_ms):
	int decoded = process_wait_timeout(p, timeout_ms)
	if (decoded != process_status_timeout):
		return decoded
	process_kill_group(p, sigkill)
	process_wait(p)
	return process_status_timeout


# Close the parent's pipe ends, reap the child, and free the handle. A
# child still running is SIGKILLed (with its group) first: see "Reaping"
# in the header. A wait failure (say ECHILD, because the caller reaped
# the pid with a raw wait4) is not retried.
void process_free(process* p):
	process_close_stdin(p)
	process_close_fd_if_open(p.stdout_fd)
	process_close_fd_if_open(p.stderr_fd)
	p.stdout_fd = -1
	p.stderr_fd = -1
	if ((p.reaped == 0) && ((p.pid > 0) || (p.win_handle != 0))):
		if (process_try_wait(p) == process_status_running):
			process_kill_group(p, sigkill)
			process_wait(p)
	if (p.win_job != 0): CloseHandle(p.win_job)
	free(p)


/* poll-based capture (process_run) */

# pollfd is int32 fd, int16 events, int16 revents: 8 bytes on both
# architectures. POLLIN 1, POLLOUT 4, POLLERR 8, POLLHUP 16.
void process_pollfd_set(char* fds, int i, int fd, int events):
	save_int32(fds + i * 8, fd)
	save_int16(fds + i * 8 + 4, events)
	save_int16(fds + i * 8 + 6, 0)


int process_pollfd_revents(char* fds, int i):
	return load_int16(fds + i * 8 + 6)


# write() to the child's stdin pipe. A child that closed its end (it
# exited, or never reads stdin) makes this fail with -32 (EPIPE); on
# Linux it cannot raise the SIGPIPE that would kill this process
# (lib/pipe_write_linux.w). On the other targets it is a plain write,
# and process_run's poll check below is what avoids the write to a pipe
# that is already closed.
int process_write_stdin(int fd, char* data, int length):
	return pipe_write_quiet(fd, data, length)


struct process_capture:
	char* data
	int length
	int capacity


void process_capture_init(process_capture* buffer):
	buffer.capacity = 4096
	buffer.length = 0
	buffer.data = cast(char*, malloc(buffer.capacity))


# Read up to 4096 bytes from fd into the buffer, growing as needed.
# Returns the read() result.
int process_capture_read(process_capture* buffer, int fd):
	if ((buffer.length + 4096) > buffer.capacity):
		int new_capacity = buffer.capacity * 2
		buffer.data = realloc(buffer.data, buffer.capacity, new_capacity)
		buffer.capacity = new_capacity
	int count = read(fd, buffer.data + buffer.length, 4096)
	if (count > 0): buffer.length = buffer.length + count
	return count


# NUL-terminate and hand the accumulated bytes to the caller.
char* process_capture_take(process_capture* buffer):
	if ((buffer.length + 1) > buffer.capacity):
		buffer.data = realloc(buffer.data, buffer.capacity, buffer.length + 1)
		buffer.capacity = buffer.length + 1
	buffer.data[buffer.length] = 0
	return buffer.data


struct process_result:
	int status           # decoded status, or process_status_timeout()
	char* stdout_text    # malloc'd, NUL-terminated
	int stdout_length
	char* stderr_text    # malloc'd, NUL-terminated
	int stderr_length


void process_result_free(process_result* result):
	free(result.stdout_text)
	free(result.stderr_text)
	free(result)


# Run path to completion with stdio piped: write stdin_text (0 for none)
# to the child, drain stdout and stderr concurrently with poll (so a child
# filling one stream cannot deadlock against the other), and enforce
# timeout_ms (<= 0 for no timeout; on expiry the child is SIGKILLed and
# the partial output is returned with status process_status_timeout()).
# opts may be 0; only its env, cwd, new_group and keep_fds fields apply,
# the stdio modes are forced to pipes. With new_group the timeout kill
# takes the child's whole process group. Returns 0 when the spawn itself failed.
#
# The _bytes variants take stdin's length explicitly, so the input may
# contain embedded NUL bytes; process_run/process_run_windows measure
# stdin_text with strlen and therefore stop at the first NUL.
#
# Windows variant: no poll for pipes here, so stdin is written up front
# and stdout/stderr are drained with PeekNamedPipe. A child that fills
# its output pipes before consuming a stdin_text larger than the pipe
# buffer (4KB) can deadlock; build-system children read stdin first or
# not at all, so this stays out of scope for now.
process_result* process_run_windows_bytes(char* path, char** argv, spawn_options* opts, char* stdin_text, int stdin_length, int timeout_ms):
	spawn_options* run_opts = spawn_options_new()
	if (opts != 0):
		run_opts.env = opts.env
		run_opts.cwd = opts.cwd
		run_opts.new_group = opts.new_group
		run_opts.keep_fds = opts.keep_fds
	run_opts.stdin_mode = process_pipe
	run_opts.stdout_mode = process_pipe
	run_opts.stderr_mode = process_pipe
	process* p = process_spawn(path, argv, run_opts)
	free(run_opts)
	if (p == 0): return 0

	# Write stdin all at once and close it so the child can see EOF.
	if (stdin_text != 0):
		int stdin_offset = 0
		while (stdin_offset < stdin_length):
			int chunk = stdin_length - stdin_offset
			if (chunk > 4096): chunk = 4096
			int written = write(p.stdin_fd, stdin_text + stdin_offset, chunk)
			if (written <= 0): break
			stdin_offset = stdin_offset + written
	process_close_stdin(p)

	process_capture out_buffer
	process_capture err_buffer
	process_capture_init(&out_buffer)
	process_capture_init(&err_buffer)

	int deadline = 0
	if (timeout_ms > 0): deadline = process_monotonic_ms() + timeout_ms

	int timed_out = 0
	int stdout_open = 1
	int stderr_open = 1
	# Drain stdout and stderr using PeekNamedPipe to avoid blocking.
	while (stdout_open | stderr_open):
		if (timeout_ms > 0):
			if ((deadline - process_monotonic_ms()) <= 0):
				timed_out = 1
				break
		if (stdout_open):
			int avail = 0
			int peek_ok = PeekNamedPipe(p.stdout_fd, 0, 0, 0, &avail, 0)
			if (peek_ok == 0):
				# Broken pipe: child closed its end (EOF)
				stdout_open = 0
			else if (avail > 0):
				if (process_capture_read(&out_buffer, p.stdout_fd) <= 0): stdout_open = 0
		if (stderr_open):
			int avail = 0
			int peek_ok = PeekNamedPipe(p.stderr_fd, 0, 0, 0, &avail, 0)
			if (peek_ok == 0): stderr_open = 0
			else if (avail > 0):
				if (process_capture_read(&err_buffer, p.stderr_fd) <= 0): stderr_open = 0
		if (stdout_open | stderr_open): process_sleep_ms(1)

	int decoded = 0
	if (timed_out):
		process_kill_group(p, sigkill)
		process_wait(p)
		decoded = process_status_timeout
	else:
		int remaining_ms = 0
		if (timeout_ms > 0):
			remaining_ms = deadline - process_monotonic_ms()
			if (remaining_ms <= 0): remaining_ms = 1
		decoded = process_wait_or_kill(p, remaining_ms)

	process_result* result = new process_result()
	result.status = decoded
	result.stdout_length = out_buffer.length
	result.stdout_text = process_capture_take(&out_buffer)
	result.stderr_length = err_buffer.length
	result.stderr_text = process_capture_take(&err_buffer)
	process_free(p)
	return result


process_result* process_run_windows(char* path, char** argv, spawn_options* opts, char* stdin_text, int timeout_ms):
	int stdin_length = 0
	if (stdin_text != 0): stdin_length = strlen(stdin_text)
	return process_run_windows_bytes(path, argv, opts, stdin_text, stdin_length, timeout_ms)


process_result* process_run_bytes(char* path, char** argv, spawn_options* opts, char* stdin_text, int stdin_length, int timeout_ms):
	if (os_windows()):
		return process_run_windows_bytes(path, argv, opts, stdin_text, stdin_length, timeout_ms)
	spawn_options* run_opts = spawn_options_new()
	process_timeout_fn* on_timeout = 0
	if (opts != 0):
		run_opts.env = opts.env
		run_opts.cwd = opts.cwd
		run_opts.new_group = opts.new_group
		run_opts.keep_fds = opts.keep_fds
		on_timeout = opts.on_timeout
	run_opts.stdin_mode = process_pipe
	run_opts.stdout_mode = process_pipe
	run_opts.stderr_mode = process_pipe
	process* p = process_spawn(path, argv, run_opts)
	free(run_opts)
	if (p == 0): return 0

	int stdin_offset = 0
	if (stdin_text == 0): process_close_stdin(p)

	process_capture out_buffer
	process_capture err_buffer
	process_capture_init(&out_buffer)
	process_capture_init(&err_buffer)

	int deadline = 0
	if (timeout_ms > 0): deadline = process_monotonic_ms() + timeout_ms

	char* fds = cast(char*, malloc(3 * 8))
	int timed_out = 0
	int grace = 0   # 1 once the deadline passed and on_timeout was asked
	int stdout_open = 1
	int stderr_open = 1
	while (stdout_open | stderr_open | (p.stdin_fd >= 0)):
		int nfds = 0
		int stdin_slot = -1
		int stdout_slot = -1
		int stderr_slot = -1
		if (p.stdin_fd >= 0):
			stdin_slot = nfds
			process_pollfd_set(fds, nfds, p.stdin_fd, 4)
			nfds = nfds + 1
		if (stdout_open):
			stdout_slot = nfds
			process_pollfd_set(fds, nfds, p.stdout_fd, 1)
			nfds = nfds + 1
		if (stderr_open):
			stderr_slot = nfds
			process_pollfd_set(fds, nfds, p.stderr_fd, 1)
			nfds = nfds + 1

		int wait_ms = -1
		if (timeout_ms > 0):
			wait_ms = deadline - process_monotonic_ms()
			if (wait_ms <= 0): timed_out = 1
		if (timed_out == 0):
			int ready = poll(cast(int*, fds), nfds, wait_ms)
			if (ready < 0): timed_out = 1
			if (ready == 0): timed_out = 1
		if (timed_out && (grace == 0) && (on_timeout != 0)):
			# The deadline passed: one last word for the child, and
			# its output is drained for the grace period it is given.
			grace = 1
			int extra_ms = on_timeout(p.pid)
			if (extra_ms > 0):
				deadline = process_monotonic_ms() + extra_ms
				timed_out = 0
				continue
		if (timed_out):
			process_kill_group(p, sigkill)
			process_close_stdin(p)
			stdout_open = 0
			stderr_open = 0
		else:
			if (stdin_slot >= 0):
				int stdin_events = process_pollfd_revents(fds, stdin_slot)
				if ((stdin_events & 24) != 0):
					# POLLERR (8), or POLLHUP (16) where the kernel
					# reports it on a write end: the child closed its
					# stdin or exited without reading it. The rest of
					# the input has nowhere to go.
					process_close_stdin(p)
				else if (stdin_events != 0):
					# POLLOUT guarantees PIPE_BUF (4096) writable
					# bytes, so a bounded write cannot block.
					int chunk = stdin_length - stdin_offset
					if (chunk > 4096): chunk = 4096
					int written = process_write_stdin(p.stdin_fd, stdin_text + stdin_offset, chunk)
					if (written > 0): stdin_offset = stdin_offset + written
					if ((written < 0) || (stdin_offset >= stdin_length)): process_close_stdin(p)
			if (stdout_slot >= 0):
				if (process_pollfd_revents(fds, stdout_slot) != 0):
					if (process_capture_read(&out_buffer, p.stdout_fd) <= 0): stdout_open = 0
			if (stderr_slot >= 0):
				if (process_pollfd_revents(fds, stderr_slot) != 0):
					if (process_capture_read(&err_buffer, p.stderr_fd) <= 0): stderr_open = 0
	free(fds)

	int decoded = 0
	if (timed_out || grace):
		# A child that exited during the grace period (its streams
		# closed) still timed out; the kill then finds nothing.
		if (timed_out == 0): process_kill_group(p, sigkill)
		process_wait(p)
		decoded = process_status_timeout
	else:
		# Streams are drained but the child may still be running (it
		# can close its stdio and keep working); the deadline applies
		# to the reap too.
		int remaining_ms = 0
		if (timeout_ms > 0):
			remaining_ms = deadline - process_monotonic_ms()
			if (remaining_ms <= 0): remaining_ms = 1
		decoded = process_wait_or_kill(p, remaining_ms)

	process_result* result = new process_result()
	result.status = decoded
	result.stdout_length = out_buffer.length
	result.stdout_text = process_capture_take(&out_buffer)
	result.stderr_length = err_buffer.length
	result.stderr_text = process_capture_take(&err_buffer)
	process_free(p)
	return result


process_result* process_run(char* path, char** argv, spawn_options* opts, char* stdin_text, int timeout_ms):
	int stdin_length = 0
	if (stdin_text != 0): stdin_length = strlen(stdin_text)
	return process_run_bytes(path, argv, opts, stdin_text, stdin_length, timeout_ms)
