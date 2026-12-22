# lib/pty.w sessions on Windows: a pseudoconsole (ConPTY) between two
# pipes. The entry points are looked up at run time, so programs still
# load on Windows versions without them.
import lib.lib
import lib.process

c_lib "kernel32.dll"
extern int InitializeProcThreadAttributeList(char* attributes, int count, int flags, int* size)
extern int UpdateProcThreadAttribute(char* attributes, int flags, int attribute, int value, int size, int previous, int returned)
extern int SetNamedPipeHandleState(int pipe, int* mode, int max_collection, int collect_timeout)


const int pty_would_block = -11


type pty_create_fn = fn(int, int, int, int, int) -> int
type pty_resize_fn = fn(int, int) -> int
type pty_close_fn = fn(int) -> int


struct pty_session:
	process* child
	int console      # HPCON
	int input
	int output
	int exited_at    # monotonic ms when the exit was first seen, or 0


int pty_create_proc
int pty_resize_proc
int pty_close_proc


# conhost needs a moment to turn a program's last writes into output.
const int pty_drain_ms = 150


int pty_console_entry_points():
	if (pty_close_proc != 0): return 1
	int kernel = LoadLibraryA(c"kernel32.dll")
	pty_create_proc = win_c_function(GetProcAddress(kernel, c"CreatePseudoConsole"), 5, 1)
	pty_resize_proc = win_c_function(GetProcAddress(kernel, c"ResizePseudoConsole"), 2, 1)
	if ((pty_create_proc == 0) || (pty_resize_proc == 0)): return 0
	pty_close_proc = win_c_function(GetProcAddress(kernel, c"ClosePseudoConsole"), 1, 0)
	return pty_close_proc != 0


# COORD by value: columns in the low half, rows in the high half.
int pty_coord(int rows, int cols):
	return ((rows & 32767) << 16) | (cols & 32767)


void pty_console_close(int console, int input, int output):
	# Closing our read end first keeps ClosePseudoConsole from waiting for
	# somebody to drain the output.
	CloseHandle(input)
	CloseHandle(output)
	pty_close_fn* close_console = cast(pty_close_fn*, pty_close_proc)
	close_console(console)


# Starts the program attached to console; 0 on failure.
process* pty_spawn_attached(int console, char* path, char** argv, char** envp, char* cwd):
	int list_size = 0
	InitializeProcThreadAttributeList(cast(char*, 0), 1, 0, &list_size)
	if (list_size <= 0): return 0
	char* attributes = cast(char*, malloc(list_size))
	if (cast(int32, InitializeProcThreadAttributeList(attributes, 1, 0, &list_size)) == 0):
		free(attributes)
		return 0
	# PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE takes the handle itself.
	UpdateProcThreadAttribute(attributes, 0, 0x20016, console, 8, 0, 0)
	# STARTUPINFOEXW: STARTUPINFOW (104 bytes), then the attribute list.
	char[112] startup
	for i in range(112): startup[i] = 0
	save_int32(&startup[0], 112)
	save_int64(&startup[104], cast(int, attributes))
	char[24] info
	for i in range(24): info[i] = 0
	char* command = process_build_cmdline(path, argv)
	int job = 0
	# Without STARTF_USESTDHANDLES the child copies this process's streams
	# when they are redirected; invalid handles make it open the terminal.
	save_int32(&startup[60], 256)
	for i in range(3): save_int64(&startup[80 + i * 8], -1)
	int ok = win_spawn(command, envp, cwd, 0, 524288, &startup[0], &info[0], &job)
	free(command)
	free(attributes)
	if (ok == 0): return 0
	CloseHandle(load_int64(&info[8]))
	process* child = new process()
	child.pid = load_int32(&info[16])
	child.win_handle = load_int64(&info[0])
	child.win_job = job
	child.stdin_fd = -1
	child.stdout_fd = -1
	child.stderr_fd = -1
	return child


pty_session* pty_session_start(char* path, char** argv, char** envp, char* cwd, int rows, int cols):
	if (pty_console_entry_points() == 0): return 0
	int input_read = 0
	int input_write = 0
	int output_read = 0
	int output_write = 0
	if (CreatePipe(&input_read, &input_write, 0, 65536) == 0): return 0
	if (CreatePipe(&output_read, &output_write, 0, 65536) == 0):
		CloseHandle(input_read)
		CloseHandle(input_write)
		return 0
	int console = 0
	pty_create_fn* create = cast(pty_create_fn*, pty_create_proc)
	int failed = create(pty_coord(rows, cols), input_read, output_write, 0, cast(int, &console))
	# The console host holds its own copies now.
	CloseHandle(input_read)
	CloseHandle(output_write)
	if (failed):
		CloseHandle(input_write)
		CloseHandle(output_read)
		return 0
	int nowait = 1 /* PIPE_NOWAIT: a full pipe writes 0 bytes */
	SetNamedPipeHandleState(input_write, &nowait, 0, 0)
	process* child = pty_spawn_attached(console, path, argv, envp, cwd)
	if (child == 0):
		pty_console_close(console, input_write, output_read)
		return 0
	pty_session* s = new pty_session()
	s.child = child
	s.console = console
	s.input = input_write
	s.output = output_read
	return s


int pty_session_resize(pty_session* s, int rows, int cols):
	pty_resize_fn* resize = cast(pty_resize_fn*, pty_resize_proc)
	if (resize(s.console, pty_coord(rows, cols)) != 0): return -22
	return 0


int pty_session_read(pty_session* s, char* buf, int size):
	int available = 0
	if (PeekNamedPipe(s.output, 0, 0, 0, &available, 0) == 0): return 0
	if (available == 0): return pty_would_block
	return read(s.output, buf, size)


int pty_session_write(pty_session* s, char* buf, int size):
	if (size == 0): return 0
	int n = write(s.input, buf, size)
	if (n == 0): return pty_would_block
	return n


int pty_session_try_wait(pty_session* s):
	int status = process_try_wait(s.child)
	if (status == process_status_running): return status
	int now = process_monotonic_ms()
	if (s.exited_at == 0): s.exited_at = now
	if (now - s.exited_at < pty_drain_ms): return process_status_running
	return status


void pty_session_free(pty_session* s):
	if (s.child.win_job != 0): win_job_kill(s.child.win_job)
	pty_console_close(s.console, s.input, s.output)
	process_free(s.child)
	free(s)
