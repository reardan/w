/*
Lock levels: a run-time check of lock order (docs/projects/threads.md,
"Lock levels").

A lock created with a level (mutex_init_level in lib/thread.w,
task_mutex_new_level in lib/task_sync.w, safe_mutex_new_level in
lib/safe_thread.w) may only be taken while every leveled lock its
holder already has is at a strictly higher level: locks are taken from
the highest level to the lowest. Two threads that both follow the rule
cannot wait on each other in a cycle, and a thread that breaks it is
stopped on the spot, on the first run that takes the two locks in the
wrong order, whether or not another thread is there to deadlock with.
Level 0 means unleveled: such a lock never reaches this file.

This file is the bookkeeping the three lock types share. The holder (a
thread, or a task for task_mutex) owns one wlock_set, a small array of
the leveled locks it holds, newest last. Each entry keeps the lock's
address, its level and the return addresses of the call that took it,
so a report can show where the conflicting lock was acquired. The
holder's set is touched only by the holder, so nothing here is atomic
or locked.

What traps, each with a message, the conflicting lock's acquisition
and a stack trace of the offending call, then exit(1):

	lock order violation: taking level N while holding level M
	lock level violation: unlocking level N, which this thread does not hold
	lock level violation: thread exited while holding level N
	lock level violation: waiting on level N while holding level M
	lock level violation: waiting on level N, which this thread does not hold

("task" and "finished" in place of "thread" and "exited" for a
task_mutex.)

Cost of a leveled acquisition: a scan of the held entries (usually
none to two), then a walk of up to lock_level_frames frame pointers,
with no system call and no symbol lookup. A release is a scan and, for
the usual newest-first release, a decrement. Symbol and line lookup
happen only in a report. The first leveled acquisition of a holder
allocates its set (one page mapped for a thread, one malloc for a
task). Creating the first leveled lock of a process parses the image's
section headers once (lock_level_prepare, lib/stack_trace.w st_init),
so no acquisition does.

Frames are captured by following the frame-pointer chain, which every
W function on x86, x64 and arm64 keeps (lib/stack_trace.w). The walk
reads only frames whose return address lies inside this image's code
and stops at the first one that does not, at a zero frame pointer (the
start of a thread or of the process), or at a pointer that does not
move up the stack by a plausible amount, so a frame pushed by foreign
code (a C callback) ends the capture instead of being followed. On a
target without frame pointers or symbols nothing is captured and the
report says so; the level check itself works everywhere.
*/
import lib.lib
import lib.stack_trace


# Return addresses kept per held lock.
const int lock_level_frames = 8


# Words per entry: the lock's address, its level, the number of frames
# captured, then lock_level_frames return addresses.
const int lock_level_entry_words = 11


# A frame pointer further than this above the previous one is not the
# same stack (thread stacks are 4MB mappings, task stacks far smaller).
const int lock_level_frame_span = 4194304


# One block: this header, then capacity entries. A thread's set is its
# own anonymous mapping (mapped is its size in bytes), so a mutex taken
# inside an allocator never re-enters malloc and the main thread's set,
# which lives as long as the process, is not a heap block a leak check
# would count. A task's set is a malloc block freed when the task ends.
struct wlock_set:
	int count
	int capacity
	int mapped
	int* entries


int* lock_level_entry(wlock_set* set, int i):
	return &set.entries[i * lock_level_entry_words]


# Whether frames can be captured in this image: 0 not yet known, 1 yes,
# -1 no (no symbols, or no frame-pointer chain).
int lock_level_walk


# st_init probes pages with mincore, one page at a time, into a result
# buffer it would otherwise malloc and keep for the life of the process.
# lock_level_prepare lends it this word instead, so creating a leveled
# lock allocates nothing: a leak check would report the block.
int lock_level_mincore_result


# Find out, once, whether this image's frames can be walked. Every
# constructor of a leveled lock calls it, so the lock paths never parse
# the image (st_init probes memory with system calls). Threads that
# race here compute the same answer.
void lock_level_prepare():
	if (lock_level_walk != 0): return
	int[8] regs   # jmp_buf_words (lib/lib.w)
	repl_setjmp(cast(char*, &regs[0]))
	if (st_mincore_vec == 0): st_mincore_vec = cast(char*, &lock_level_mincore_result)
	if (st_state == 0): st_init(st_code_address(regs[0]))
	int walk = -1
	if ((st_state == 1) && (st_text_hi != 0) && st_uses_frame_pointers()): walk = 1
	lock_level_walk = walk


# Fill out with up to max code addresses (each inside its calling
# statement, as lib/stack_trace.w's printers expect), starting with
# this function's caller. Returns the number stored.
int lock_level_capture(int* out, int max):
	if (lock_level_walk <= 0): return 0
	int[8] regs   # jmp_buf_words (lib/lib.w)
	repl_setjmp(cast(char*, &regs[0]))
	int fp = regs[2]
	int n = 0
	while ((n < max) && (fp != 0)):
		int* frame = cast(int*, fp)
		int ret = st_code_address(frame[1])
		if ((ret <= st_base) || (ret >= st_text_hi)): break
		out[n] = ret - 1
		n = n + 1
		int next = frame[0]
		if ((next <= fp) || ((next & (__word_size__ - 1)) != 0) || (next - fp > lock_level_frame_span)): break
		fp = next
	return n


char* lock_level_holder(int task):
	if (task): return c"task"
	return c"thread"


# Trace lines for n captured addresses, ending at main like
# print_stack_trace. Frames inside this file are left out: they are the
# bookkeeping, not the caller.
void lock_level_write_frames(int* pcs, int n):
	for k in range(n):
		int addr = pcs[k]
		char* name = stack_trace_symbol(addr)
		# No symbol: the entry stub below main.
		if (cast(int, name) == 0): return
		if (starts_with(name, c"lock_level_")): continue
		st_write_frame(addr)
		if (strcmp(name, c"main") == 0): return


# "level M was acquired at:" and the entry's captured frames.
void lock_level_write_acquired(int* entry):
	st_write_cstr(c"level ")
	st_write_dec(entry[1])
	if (entry[2] == 0):
		st_write_cstr(c" was acquired earlier (no frames recorded)\n")
		return
	st_write_cstr(c" was acquired at:\n")
	lock_level_write_frames(&entry[3], entry[2])


# Frames shown for the offending call.
const int lock_level_trap_frames = 32


# The end of every report: the offending call's trace in
# print_stack_trace's format, then exit(1). The frames come from this
# file's own walk instead of print_stack_trace: that one keeps its
# register snapshot in one global buffer shared by all threads, and
# its fallback scan can run past the top of a spawned thread's stack
# (docs/projects/threads.md "Lock levels"), while a report here is
# often raised on a worker thread.
void lock_level_trap_finish():
	int[32] pcs   # lock_level_trap_frames
	int n = lock_level_capture(&pcs[0], lock_level_trap_frames)
	if (n > 0):
		st_write_cstr(c"stack trace (most recent call first):\n")
		lock_level_write_frames(&pcs[0], n)
	exit(1)


void lock_level_order_trap(int* entry, int level):
	st_write_cstr(c"lock order violation: taking level ")
	st_write_dec(level)
	st_write_cstr(c" while holding level ")
	st_write_dec(entry[1])
	st_write_cstr(c"\n")
	lock_level_write_acquired(entry)
	lock_level_trap_finish()


# Trap unless every lock in set is at a level strictly above level.
# Call it before blocking on the lock, so the wrong order is reported
# even when the lock happens to be free.
void lock_level_check(wlock_set* set, int level):
	if (cast(int, set) == 0): return
	int i = set.count
	while (i > 0):
		i = i - 1
		int* entry = lock_level_entry(set, i)
		if (entry[1] <= level): lock_level_order_trap(entry, level)


# A set with room for at least capacity entries. mapped asks for an
# anonymous mapping (MAP_PRIVATE | MAP_ANONYMOUS as Linux numbers them:
# only lib/thread.w, which is Linux x86/x64 only, asks) and falls back
# to malloc when the mapping fails.
wlock_set* lock_level_set_new(int capacity, int mapped):
	int header = 4 * __word_size__
	int bytes = header + capacity * lock_level_entry_words * __word_size__
	wlock_set* set = cast(wlock_set*, 0)
	if (mapped):
		bytes = (bytes + 4095) & ~4095
		int block = mmap(0, bytes, 3, 0x22)
		if ((block < 0) && (block > -4096)): mapped = 0
		else:
			set = cast(wlock_set*, block)
			set.mapped = bytes
			capacity = (bytes - header) / (lock_level_entry_words * __word_size__)
	if (mapped == 0):
		set = cast(wlock_set*, malloc(bytes))
		set.mapped = 0
	set.count = 0
	set.capacity = capacity
	set.entries = cast(int*, cast(int, set) + header)
	return set


# Free the set without looking at it (an abandoned task).
void lock_level_discard(wlock_set** home):
	wlock_set* set = *home
	if (cast(int, set) == 0): return
	*home = cast(wlock_set*, 0)
	if (set.mapped): munmap(cast(int, set), set.mapped)
	else: free(cast(void*, set))


# Record that the holder of *home now holds lock, with the caller's
# frames. Allocates the set on the holder's first leveled lock (mapped:
# see lock_level_set_new) and doubles it when it is full.
void lock_level_push(wlock_set** home, void* lock, int level, int mapped):
	wlock_set* set = *home
	if (cast(int, set) == 0):
		set = lock_level_set_new(4, mapped)
		*home = set
	if (set.count == set.capacity):
		wlock_set* grown = lock_level_set_new(set.capacity * 2, mapped)
		int words = set.count * lock_level_entry_words
		for k in range(words): grown.entries[k] = set.entries[k]
		grown.count = set.count
		lock_level_discard(home)
		set = grown
		*home = set
	int* entry = lock_level_entry(set, set.count)
	entry[0] = cast(int, lock)
	entry[1] = level
	entry[2] = lock_level_capture(&entry[3], lock_level_frames)
	set.count = set.count + 1


# A blocking acquisition: check the order, then record the hold.
void lock_level_acquire(wlock_set** home, void* lock, int level, int mapped):
	lock_level_check(*home, level)
	lock_level_push(home, lock, level, mapped)


# Forget lock, which the holder is releasing. Traps when the holder
# has no record of it: it never took the lock, or already released it.
void lock_level_release(wlock_set* set, void* lock, int level, int task):
	int i = 0
	if (cast(int, set) != 0): i = set.count
	while (i > 0):
		i = i - 1
		int* entry = lock_level_entry(set, i)
		if (entry[0] == cast(int, lock)):
			int last = set.count - 1
			int words = (last - i) * lock_level_entry_words
			for k in range(words): entry[k] = entry[k + lock_level_entry_words]
			set.count = last
			return
	st_write_cstr(c"lock level violation: unlocking level ")
	st_write_dec(level)
	st_write_cstr(c", which this ")
	st_write_cstr(lock_level_holder(task))
	st_write_cstr(c" does not hold\n")
	lock_level_trap_finish()


# cond_wait releases lock and takes it again: that second acquisition
# must obey the order too, so every other held lock has to sit at a
# higher level. Checked before the wait instead of after it, so the
# report does not depend on the wakeup arriving. Traps as well when the
# holder does not hold lock at all.
void lock_level_check_wait(wlock_set* set, void* lock, int level, int task):
	int held = 0
	int i = 0
	if (cast(int, set) != 0): i = set.count
	while (i > 0):
		i = i - 1
		int* entry = lock_level_entry(set, i)
		if (entry[0] == cast(int, lock)): held = 1
		else if (entry[1] <= level):
			st_write_cstr(c"lock level violation: waiting on level ")
			st_write_dec(level)
			st_write_cstr(c" while holding level ")
			st_write_dec(entry[1])
			st_write_cstr(c"\n")
			lock_level_write_acquired(entry)
			lock_level_trap_finish()
	if (held): return
	st_write_cstr(c"lock level violation: waiting on level ")
	st_write_dec(level)
	st_write_cstr(c", which this ")
	st_write_cstr(lock_level_holder(task))
	st_write_cstr(c" does not hold\n")
	lock_level_trap_finish()


# The holder is going away (its thread function returned, its task
# body finished). A lock it still holds can never be released: trap
# and show where the newest one was taken. Otherwise free the set.
void lock_level_finish(wlock_set** home, int task):
	wlock_set* set = *home
	if (cast(int, set) == 0): return
	if (set.count > 0):
		int* entry = lock_level_entry(set, set.count - 1)
		st_write_cstr(c"lock level violation: ")
		st_write_cstr(lock_level_holder(task))
		if (task): st_write_cstr(c" finished")
		else: st_write_cstr(c" exited")
		st_write_cstr(c" while holding level ")
		st_write_dec(entry[1])
		st_write_cstr(c"\n")
		lock_level_write_acquired(entry)
		lock_level_trap_finish()
	lock_level_discard(home)
