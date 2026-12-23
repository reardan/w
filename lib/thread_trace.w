/*
Thread and task tracing (docs/projects/threads.md, "Tracing").

With W_TRACE_THREADS=FILE in the environment, lib/thread.w and the task
libraries record what their blocking primitives do: thread spawn, start
and exit, mutex wait, acquisition and release, condition wait and
signal, join, and task spawn, park, resume and finish. Each thread
writes its events into a ring of its own, and the rings are written to
FILE when the process exits, traps, crashes or receives SIGQUIT.
bin/wtrace (tools/wtrace.w) reads FILE and prints a timeline per
thread, the longest lock waits and holds, and who waits for whom at the
end of the trace, with any cycle reported as a deadlock.

Off is the normal state. Every event site in the libraries is

	if (thread_trace_off == 0): thread_trace_...(...)

thread_trace_off starts at 0, "not decided yet". The first site a
program reaches calls in here, thread_trace_begin reads the
environment, and with the variable unset it stores 1: from then on a
site is one load and one branch that is never taken, with no call, no
allocation and no mapping. Linux x86 and x64 only; on every other
target the first site switches tracing off.

Recording. A ring is one anonymous mapping: a header page, then
thread_trace_slots events of thread_trace_event_words words each. Only
the owning thread writes its ring, so recording takes no lock and no
atomic instruction, and never allocates. The event path is one
clock_gettime system call (CLOCK_MONOTONIC; the tree has no vDSO
caller and no rdtsc), a frame-pointer walk for the events that keep
frames (lib/lock_level.w's lock_level_capture: no symbol lookup), and a
dozen stores. When the ring is full the oldest event is overwritten.

The header page also holds what the thread is doing now, which a ring
that wrapped could no longer tell: the object it is blocked on, with
the frames of that call, and the mutexes it holds, each with the frames
of its acquisition (thread_trace_held_max of them; more are counted in
the header and not recorded). The wait-for graph is built from these.

Rings are created when no other thread can create one: the first by
thread_trace_begin, a spawned thread's by thread_entry before it
acknowledges the spawn (lib/thread.w holds its spawn lock until then).
A thread that exits leaves its ring in place, so its history is in the
dump. Once thread_trace_ring_max rings exist, a new thread takes over
the ring of a thread that exited, losing that history; when none has
exited the new thread is not traced. A ring is never unmapped, so a
dump may read any of them at any time.

Dump. thread_trace_dump writes FILE.tmp.TID.N and renames it over FILE,
so a reader never sees half a file and two threads that dump at once do
not interleave. It runs on whichever thread is exiting, crashing or
handling SIGQUIT, and reads the other threads' rings as they are: a
thread blocked forever takes no part. An event another thread is
writing during the copy is detected and dropped by the reader: each
event carries its sequence number in its first and its last word, the
writer stores the last word first and the first word last, and the
copy runs from low addresses to high, so the two differ exactly when
the copy and the write overlapped. The dump allocates nothing (the
heap may be the reason for the crash). A child made by fork inherits
the rings but writes no file: it would overwrite its parent's.

"%p" in FILE is replaced by the process id, for a program that starts
other traced programs. W_TRACE_THREADS_EVENTS=N sets the events per
ring (default 4096, 64 to 1048576).

File format, version 1. All words are little endian and have the
traced program's word size (4 or 8 bytes).

	offset 0     "WTHTRACE"
	offset 8     format version (1 byte), word size (1 byte),
	             ELF e_machine (2 bytes): 3 x86, 62 x86-64
	offset 16    words: ring header bytes, words per event, events per
	             ring, load slide, process id, start seconds, start
	             nanoseconds, words in the dump block, path length
	offset 256   the executable's path, NUL terminated
	offset 4096  the dump block: reason (0 exit, else the signal),
	             dumping thread id, dump seconds, dump nanoseconds,
	             rings in the file, rings taken over, threads not
	             traced; padded to the word count above
	then         each ring: one word, the number of event slots that
	             follow (a ring that never filled is written only
	             up to its last event), its header page, the slots

Ring header words: thread_trace_h_* below. Event words:
thread_trace_e_* below.

This file is sha256-pinned in compiler/safe_runtime.w (lib/thread.w
imports it): re-pin after any edit.
*/
import lib.lib
import lib.exit_hook
import lib.signal
import lib.stack_trace
import lib.lock_level


# What every event site tests: 0 until the first site has run (not
# decided) and while tracing is on, 1 once it is known to be off.
int thread_trace_off


# 1 once tracing is on and the first ring exists.
int thread_trace_ready


# Event kinds.
const int thread_trace_spawn = 1          # object: thread handle, aux: child thread id
const int thread_trace_start = 2          # object: thread handle; first event of a spawned thread
const int thread_trace_exit = 3           # object: thread handle
const int thread_trace_lock_wait = 4      # object: mutex; the lock is held, about to sleep
const int thread_trace_lock = 5           # object: mutex, aux: 0 free, 1 after a wait, 2 try-lock
const int thread_trace_unlock = 6         # object: mutex
const int thread_trace_cond_wait = 7      # object: cond, aux: its mutex
const int thread_trace_cond_wake = 8      # object: cond, aux: its mutex; the wait returned
const int thread_trace_cond_signal = 9    # object: cond
const int thread_trace_cond_broadcast = 10
const int thread_trace_join = 11          # object: thread handle, aux: its thread id
const int thread_trace_joined = 12        # object: thread handle, aux: its thread id
const int thread_trace_task_spawn = 13    # task: the spawner, object: new task, aux: its id
const int thread_trace_task_park = 14     # task, reason below, object and aux by reason
const int thread_trace_task_resume = 15   # task; the scheduler switches into it
const int thread_trace_task_finish = 16   # task, aux: its result
const int thread_trace_task_lock = 17     # task, object: task_mutex
const int thread_trace_task_unlock = 18   # task, object: task_mutex
const int thread_trace_kind_count = 19


# Why a task parked, and what the event's object is.
const int thread_trace_park_channel = 1   # the channel
const int thread_trace_park_mutex = 2     # the task_mutex
const int thread_trace_park_sleep = 3     # nothing; aux: milliseconds
const int thread_trace_park_io = 4        # the file descriptor; aux: poll mask
const int thread_trace_park_join = 5      # the task joined; aux: its id
const int thread_trace_park_queue = 6     # another wait queue (semaphore, event, group)
const int thread_trace_park_external = 7  # woken from another thread


# Event words. The sequence tag (events written before this one, plus
# one) is stored in the last word first and in the first word last; see
# the header comment.
const int thread_trace_e_tag = 0
const int thread_trace_e_kind = 1         # kind | reason << 8 | frame count << 16
const int thread_trace_e_seconds = 2
const int thread_trace_e_nanoseconds = 3
const int thread_trace_e_task = 4         # task id, 0 outside a task
const int thread_trace_e_object = 5
const int thread_trace_e_aux = 6
const int thread_trace_e_frames = 7       # thread_trace_frames return addresses
const int thread_trace_e_tag_end = 11
const int thread_trace_event_words = 12


# Return addresses kept per event and per held lock.
const int thread_trace_frames = 4


# Ring header words.
const int thread_trace_h_state = 0        # 1 running, 2 exited
const int thread_trace_h_tid = 1
const int thread_trace_h_count = 2        # events ever written
const int thread_trace_h_pos = 3          # slot the next event goes to
const int thread_trace_h_park_reason = 4  # set by thread_trace_park_hint for the next park
const int thread_trace_h_park_object = 5
const int thread_trace_h_wait = 6         # blocked on: kind (0 none), object, aux, time, frames
const int thread_trace_h_held_count = 16
const int thread_trace_h_held_lost = 17   # acquisitions not recorded: the table was full
const int thread_trace_h_held = 18        # entries: mutex, seconds, nanoseconds, frame count, frames
const int thread_trace_held_words = 8
const int thread_trace_held_max = 16
const int thread_trace_header_bytes = 4096


const int thread_trace_ring_max = 256


# Events per ring.
int thread_trace_slots


# The rings, in creation order: thread_trace_ring_count addresses.
int* thread_trace_rings
int thread_trace_ring_count
int thread_trace_recycled       # rings taken over from a thread that exited
int thread_trace_untraced       # threads that got no ring


# The ring of the thread that switched tracing on (the main thread).
int* thread_trace_main_ring


# The calling thread's ring. lib/thread.w installs this (a thread_local
# lookup) before its first clone; until then there is one thread.
type thread_trace_ring_fn = fn() -> int*


thread_trace_ring_fn* thread_trace_ring_hook


# One mapping: the file's first page (built once), then the path of the
# trace file, then the ring table.
char* thread_trace_file_header
char* thread_trace_path
int thread_trace_pid
int thread_trace_dumps


int thread_trace_is_error(int r):
	return (r < 0) && (r > -4096)


# The value of the environment variable name, or 0. lib/env.w is not
# used: this file is in the audited runtime closure.
char* thread_trace_env(char* name):
	if (environ_ptr == 0): return cast(char*, 0)
	int* envp = cast(int*, environ_ptr)
	int i = 0
	while (envp[i] != 0):
		char* entry = cast(char*, envp[i])
		int k = 0
		while ((name[k] != 0) && (entry[k] == name[k])): k = k + 1
		if ((name[k] == 0) && (entry[k] == '=')): return &entry[k + 1]
		i = i + 1
	return cast(char*, 0)


# Append the decimal digits of v >= 0 at out[n]; returns the new length.
int thread_trace_put_dec(char* out, int n, int v):
	char[24] digits
	int k = 0
	while ((v > 0) || (k == 0)):
		digits[k] = '0' + (v % 10)
		v = v / 10
		k = k + 1
	while (k > 0):
		k = k - 1
		out[n] = digits[k]
		n = n + 1
	return n


int thread_trace_ring_bytes():
	return thread_trace_header_bytes + thread_trace_slots * thread_trace_event_words * __word_size__


# The slots of ring that hold an event: all of them once it wrapped.
int thread_trace_ring_used(int* ring):
	int used = ring[thread_trace_h_count]
	if ((used < 0) || (used > thread_trace_slots)): used = thread_trace_slots
	return used


# A ring for the thread tid, or 0 when the table is full of running
# threads or the mapping fails (the thread is then not traced). Callers
# are serialized: see the header comment.
int* thread_trace_ring_new(int tid):
	int index = thread_trace_ring_count
	if (index >= thread_trace_ring_max):
		# Take over the ring of a thread that exited: wipe what it used.
		index = 0
		while (index < thread_trace_ring_max):
			int* old = cast(int*, thread_trace_rings[index])
			if (old[thread_trace_h_state] == 2):
				int words = thread_trace_header_bytes / __word_size__ + thread_trace_ring_used(old) * thread_trace_event_words
				for k in range(words): old[k] = 0
				old[thread_trace_h_tid] = tid
				old[thread_trace_h_state] = 1
				thread_trace_recycled = thread_trace_recycled + 1
				return old
			index = index + 1
		thread_trace_untraced = thread_trace_untraced + 1
		return cast(int*, 0)
	int block = mmap(0, thread_trace_ring_bytes(), 3, 0x22)
	if (thread_trace_is_error(block)):
		thread_trace_untraced = thread_trace_untraced + 1
		return cast(int*, 0)
	int* ring = cast(int*, block)
	ring[thread_trace_h_tid] = tid
	ring[thread_trace_h_state] = 1
	thread_trace_rings[index] = block
	thread_trace_ring_count = index + 1
	return ring


int* thread_trace_ring():
	if (cast(int, thread_trace_ring_hook) != 0): return thread_trace_ring_hook()
	return thread_trace_main_ring


void thread_trace_dump(int reason);


# SIGQUIT: write the trace and carry on. x64 enters through lib/signal.w's
# thunk with (signal, context); i386 calls the one-argument entry.
void thread_trace_on_quit(int sig, int context):
	thread_trace_dump(sig)


void thread_trace_on_quit_entry(int sig):
	thread_trace_dump(sig)


# rt_sigaction for SIGQUIT with SA_RESTART, so a system call the signal
# interrupts is resumed. Done by hand (lib/signal.w's installer
# allocates, and the first event site may be inside the allocator).
void thread_trace_install_quit():
	int[5] act
	act[2] = 0
	act[3] = 0
	act[4] = 0
	if (__word_size__ == 8):
		signal_thunk_init()
		act[0] = signal_emit_handler_thunk(cast(int, thread_trace_on_quit))
		act[1] = 0x10000000 | 4 | 0x04000000
		act[2] = signal_restorer
	else:
		act[0] = cast(int, thread_trace_on_quit_entry)
		act[1] = 0x10000000
	rt_sigaction(3, &act[0], cast(int*, 0))


int thread_trace_parse_count(char* s):
	int v = 0
	int i = 0
	while ((s[i] >= '0') && (s[i] <= '9') && (v < 100000000)):
		v = v * 10 + (s[i] - '0')
		i = i + 1
	return v


# Switch tracing on or off, once. Returns 1 when it is on.
int thread_trace_begin():
	if (thread_trace_ready): return 1
	if (thread_trace_off): return 0
	# Off unless everything below succeeds.
	thread_trace_off = 1
	char* file = thread_trace_env(c"W_TRACE_THREADS")
	if (cast(int, file) == 0): return 0
	if (file[0] == 0): return 0
	if (os_windows()): return 0
	lock_level_prepare()
	if ((st_state != 1) || st_macho): return 0
	if ((st_machine != 3) && (st_machine != 62)): return 0
	int slots = 4096
	char* wanted = thread_trace_env(c"W_TRACE_THREADS_EVENTS")
	if (cast(int, wanted) != 0): slots = thread_trace_parse_count(wanted)
	if (slots < 64): slots = 64
	if (slots > 1048576): slots = 1048576
	int table_bytes = (thread_trace_ring_max * __word_size__ + 4095) & ~4095
	int block = mmap(0, 8192 + table_bytes, 3, 0x22)
	if (thread_trace_is_error(block)): return 0
	char* header = cast(char*, block)
	char* path = cast(char*, block + 4096)
	int pid = getpid()
	# The path, with "%p" replaced by the process id. A longer path than
	# fits leaves tracing off.
	int n = 0
	int i = 0
	while (file[i] != 0):
		if (n > 3000): return 0
		if ((file[i] == '%') && (file[i + 1] == 'p')):
			n = thread_trace_put_dec(path, n, pid)
			i = i + 2
		else:
			path[n] = file[i]
			n = n + 1
			i = i + 1
	path[n] = 0
	char* magic = c"WTHTRACE"
	for k in range(8): header[k] = magic[k]
	header[8] = 1
	header[9] = __word_size__
	header[10] = st_machine
	header[11] = 0
	int[2] now
	sys_clock_gettime(1, cast(int, &now[0]))
	int* words = cast(int*, block + 16)
	words[0] = thread_trace_header_bytes
	words[1] = thread_trace_event_words
	words[2] = slots
	words[3] = st_slide
	words[4] = pid
	words[5] = now[0]
	words[6] = now[1]
	words[7] = 16
	int length = readlink(c"/proc/self/exe", &header[256], 3800)
	if (length < 0): length = 0
	header[256 + length] = 0
	words[8] = length
	thread_trace_slots = slots
	thread_trace_file_header = header
	thread_trace_path = path
	thread_trace_pid = pid
	thread_trace_rings = cast(int*, block + 8192)
	# The first site runs before the first clone (lib/thread.w decides in
	# thread_spawn), on the main thread, whose thread id is the process id.
	thread_trace_main_ring = thread_trace_ring_new(pid)
	if (cast(int, thread_trace_main_ring) == 0): return 0
	exit_hook = thread_trace_dump
	thread_trace_install_quit()
	thread_trace_ready = 1
	thread_trace_off = 0
	return 1


# Record one event in the calling thread's ring and return it, or 0
# when the thread has no ring. skip is the number of callers between
# this function and the library call the event is about (0: none kept).
int* thread_trace_put(int kind, int reason, int task, int object, int aux, int skip):
	if (thread_trace_ready == 0):
		if (thread_trace_begin() == 0): return cast(int*, 0)
	int* ring = thread_trace_ring()
	if (cast(int, ring) == 0): return cast(int*, 0)
	int[8] pcs
	int found = 0
	if (skip > 0):
		# pcs[0] is this function, then skip - 1 wrappers.
		found = lock_level_capture(&pcs[0], thread_trace_frames + skip) - skip
		if (found < 0): found = 0
	int[2] now
	sys_clock_gettime(1, cast(int, &now[0]))
	int pos = ring[thread_trace_h_pos]
	int count = ring[thread_trace_h_count]
	int* event = &ring[thread_trace_header_bytes / __word_size__ + pos * thread_trace_event_words]
	int tag = count + 1
	if (tag == 0): tag = 1
	event[thread_trace_e_tag_end] = tag
	int k = thread_trace_frames
	while (k > 0):
		k = k - 1
		int pc = 0
		if (k < found): pc = pcs[skip + k]
		event[thread_trace_e_frames + k] = pc
	event[thread_trace_e_aux] = aux
	event[thread_trace_e_object] = object
	event[thread_trace_e_task] = task
	event[thread_trace_e_nanoseconds] = now[1]
	event[thread_trace_e_seconds] = now[0]
	event[thread_trace_e_kind] = kind | (reason << 8) | (found << 16)
	event[thread_trace_e_tag] = tag
	pos = pos + 1
	if (pos >= thread_trace_slots): pos = 0
	ring[thread_trace_h_count] = count + 1
	ring[thread_trace_h_pos] = pos
	return event


# The calling thread is now blocked on what event says.
void thread_trace_wait_set(int* event):
	if (cast(int, event) == 0): return
	int* ring = thread_trace_ring()
	int* wait = &ring[thread_trace_h_wait]
	# Kind last: a dump reads the rest only once it is nonzero.
	wait[1] = event[thread_trace_e_object]
	wait[2] = event[thread_trace_e_aux]
	wait[3] = event[thread_trace_e_seconds]
	wait[4] = event[thread_trace_e_nanoseconds]
	wait[5] = (event[thread_trace_e_kind] >> 16) & 255
	for k in range(thread_trace_frames): wait[6 + k] = event[thread_trace_e_frames + k]
	wait[0] = event[thread_trace_e_kind] & 255


void thread_trace_wait_clear():
	int* ring = thread_trace_ring()
	if (cast(int, ring) != 0): ring[thread_trace_h_wait] = 0


/* Threads (lib/thread.w). */

# A contended mutex_lock is about to sleep.
void thread_trace_mutex_wait(int mutex):
	thread_trace_wait_set(thread_trace_put(thread_trace_lock_wait, 0, 0, mutex, 0, 2))


# The calling thread took mutex: how is 0 when it was free, 1 after a
# wait, 2 for a try-lock.
void thread_trace_mutex_locked(int mutex, int how):
	int* event = thread_trace_put(thread_trace_lock, 0, 0, mutex, how, 2)
	if (cast(int, event) == 0): return
	int* ring = thread_trace_ring()
	if (how == 1): ring[thread_trace_h_wait] = 0
	int held = ring[thread_trace_h_held_count]
	if (held >= thread_trace_held_max):
		ring[thread_trace_h_held_lost] = ring[thread_trace_h_held_lost] + 1
		return
	int* entry = &ring[thread_trace_h_held + held * thread_trace_held_words]
	entry[0] = mutex
	entry[1] = event[thread_trace_e_seconds]
	entry[2] = event[thread_trace_e_nanoseconds]
	entry[3] = (event[thread_trace_e_kind] >> 16) & 255
	for k in range(thread_trace_frames): entry[4 + k] = event[thread_trace_e_frames + k]
	ring[thread_trace_h_held_count] = held + 1


# Called before the mutex word is released, so the event is older than
# the next holder's acquisition.
void thread_trace_mutex_unlock(int mutex):
	int* event = thread_trace_put(thread_trace_unlock, 0, 0, mutex, 0, 0)
	if (cast(int, event) == 0): return
	int* ring = thread_trace_ring()
	int held = ring[thread_trace_h_held_count]
	int i = held
	while (i > 0):
		i = i - 1
		int* entry = &ring[thread_trace_h_held + i * thread_trace_held_words]
		if (entry[0] == mutex):
			int words = (held - 1 - i) * thread_trace_held_words
			for k in range(words): entry[k] = entry[k + thread_trace_held_words]
			ring[thread_trace_h_held_count] = held - 1
			return


# cond_wait, thread_join: the wait begins (kind is thread_trace_cond_wait
# or thread_trace_join) and ends (thread_trace_cond_wake, _joined).
void thread_trace_wait_begin(int kind, int object, int aux):
	thread_trace_wait_set(thread_trace_put(kind, 0, 0, object, aux, 2))


void thread_trace_wait_end(int kind, int object, int aux):
	if (cast(int, thread_trace_put(kind, 0, 0, object, aux, 0)) != 0): thread_trace_wait_clear()


# An event with nothing to keep but itself.
void thread_trace_note(int kind, int object, int aux):
	thread_trace_put(kind, 0, 0, object, aux, 0)


# A ring for the calling thread, just spawned with thread id tid, or 0
# when it is not traced. lib/thread.w calls this before it acknowledges
# the spawn, keeps the result in a thread_local and records the start
# event.
int* thread_trace_thread_ring(int tid):
	if (thread_trace_begin() == 0): return cast(int*, 0)
	return thread_trace_ring_new(tid)


void thread_trace_thread_exit(int handle):
	if (cast(int, thread_trace_put(thread_trace_exit, 0, 0, handle, 0, 0)) == 0): return
	int* ring = thread_trace_ring()
	ring[thread_trace_h_state] = 2


/* Tasks (lib/task.w, lib/task_sync.w, lib/task_chan.w,
   lib/task_runtime.w). Events go to the ring of the thread the task
   runs on; a task is named by that thread and its id. */

# What the next task_park of the calling thread waits on.
void thread_trace_park_hint(int reason, int object):
	if (thread_trace_begin() == 0): return
	int* ring = thread_trace_ring()
	if (cast(int, ring) == 0): return
	ring[thread_trace_h_park_reason] = reason
	ring[thread_trace_h_park_object] = object


# Task id parks. Without a hint the caller's reason and object stand.
void thread_trace_task_parks(int id, int reason, int object, int aux):
	if (thread_trace_begin() == 0): return
	int* ring = thread_trace_ring()
	if (cast(int, ring) == 0): return
	if (ring[thread_trace_h_park_reason] != 0):
		reason = ring[thread_trace_h_park_reason]
		object = ring[thread_trace_h_park_object]
		ring[thread_trace_h_park_reason] = 0
	# The callers kept start at task_park's caller: this function,
	# lib/task.w's task_trace_parks and task_park are skipped.
	thread_trace_put(thread_trace_task_park, reason, id, object, aux, 4)


void thread_trace_task_note(int kind, int id, int object, int aux):
	thread_trace_put(kind, 0, id, object, aux, 0)


# Called through lib/task_sync.w's task_mutex_trace_locked, which is
# skipped with this function.
void thread_trace_task_locked(int id, int mutex):
	thread_trace_put(thread_trace_task_lock, 0, id, mutex, 0, 3)


/* The dump. */

int thread_trace_write_all(int fd, char* data, int bytes):
	int done = 0
	while (done < bytes):
		int r = write(fd, &data[done], bytes - done)
		if (r <= 0): return 0
		done = done + r
	return 1


void thread_trace_say(char* s):
	int n = 0
	while (s[n]): n = n + 1
	write(2, s, n)


# Write every ring to the trace file. reason is 0 at exit and the signal
# number otherwise; a signal also prints where the trace went. Safe on
# any thread and on a signal stack.
void thread_trace_dump(int reason):
	if (thread_trace_ready == 0): return
	if (getpid() != thread_trace_pid): return
	int tid = 0
	int* own = thread_trace_ring()
	if (cast(int, own) != 0): tid = own[thread_trace_h_tid]
	thread_trace_dumps = thread_trace_dumps + 1
	char[3100] temp
	int n = 0
	while (thread_trace_path[n] != 0):
		temp[n] = thread_trace_path[n]
		n = n + 1
	char* suffix = c".tmp."
	for k in range(5): temp[n + k] = suffix[k]
	n = thread_trace_put_dec(&temp[0], n + 5, tid)
	temp[n] = '.'
	n = thread_trace_put_dec(&temp[0], n + 1, thread_trace_dumps)
	temp[n] = 0
	# O_WRONLY | O_CREAT | O_TRUNC, rw-r--r--
	int fd = open(&temp[0], 577, 420)
	if (fd < 0):
		if (reason != 0):
			thread_trace_say(c"thread trace: cannot write ")
			thread_trace_say(thread_trace_path)
			thread_trace_say(c"\n")
		return
	int rings = thread_trace_ring_count
	int[16] block
	for k in range(16): block[k] = 0
	int[2] now
	sys_clock_gettime(1, cast(int, &now[0]))
	block[0] = reason
	block[1] = tid
	block[2] = now[0]
	block[3] = now[1]
	block[4] = rings
	block[5] = thread_trace_recycled
	block[6] = thread_trace_untraced
	int ok = thread_trace_write_all(fd, thread_trace_file_header, 4096)
	if (ok): ok = thread_trace_write_all(fd, cast(char*, &block[0]), 16 * __word_size__)
	int i = 0
	while (ok && (i < rings)):
		# The slot count goes first: the ring's own header is copied
		# while its thread may still be writing.
		int* ring = cast(int*, thread_trace_rings[i])
		int used = thread_trace_ring_used(ring)
		ok = thread_trace_write_all(fd, cast(char*, &used), __word_size__)
		if (ok): ok = thread_trace_write_all(fd, cast(char*, ring), thread_trace_header_bytes + used * thread_trace_event_words * __word_size__)
		i = i + 1
	close(fd)
	if (ok): ok = rename(&temp[0], thread_trace_path) == 0
	if (ok == 0): unlink(&temp[0])
	if (reason == 0): return
	if (ok): thread_trace_say(c"thread trace written to ")
	else: thread_trace_say(c"thread trace: cannot write ")
	thread_trace_say(thread_trace_path)
	if (ok):
		thread_trace_say(c" (read it with: bin/wtrace ")
		thread_trace_say(thread_trace_path)
		thread_trace_say(c")")
	thread_trace_say(c"\n")
