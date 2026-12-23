# wbuild: binary=wtrace arch=x64 staged
/*
wtrace: reader for thread and task traces (docs/projects/threads.md,
"Tracing"; the recorder and the file format are lib/thread_trace.w).

Usage: wtrace [options] FILE

A program run with W_TRACE_THREADS=FILE writes its event rings to FILE
when it exits, traps, crashes or receives SIGQUIT. wtrace prints:

  1. a timeline per thread: the last events of each ring, oldest first
     (--thread N for one thread, --limit N for the number of events,
     default 40 and 0 for all, --frames to show the return addresses
     kept with wait and acquire events);
  2. the longest lock waits, each with who held the lock meanwhile,
     and the longest lock holds (--top N entries, default 5);
  3. who waits for whom at the end of the trace: every thread or task
     still blocked, what it is blocked on and who holds it, and for
     every cycle one line

       deadlock: thread 1 waits for mutex a (0x...) held by thread 2; thread 2 waits for mutex b (0x...) held by thread 1

     followed by where each lock in the cycle was acquired and where
     each wait is, as function (file:line).

--json prints the same data as one JSON object, with every event of
each timeline unless --limit says otherwise. --check verifies the
trace instead of only printing it: timestamps do not go backwards
within a thread, every mutex was unlocked as often as it was locked
(when no ring wrapped), nothing is still held, there is no cycle and
the file is whole;
it prints "trace check: ok" or one "trace check: FAILED" line per
problem and exits 1 on a failure.

Names come from the traced executable, whose path is in the trace
(--exe PATH names another copy): functions and file:line from .symtab
and .debug_line through lib/core_file.w and lib/stack_trace.w, as
tools/wcore.w does, and global mutexes and conditions by their data
symbol. Without the executable addresses are printed as they are.

The thread tables in the file (what each thread is blocked on and
which mutexes it holds) are what the wait-for graph is built from, so
a deadlock is reported even when the events that led to it were
overwritten. Task waits and task mutex holders are rebuilt from the
events, so a ring that wrapped can hide them.

A thread is named by the position of its ring in the file (thread 0 is
the one that switched tracing on, the main thread); its kernel thread
id is printed next to it. A task is named by its scheduler's id, with
its thread when tasks ran on more than one.

Exit status: 0, 1 on an unreadable or malformed trace or a failed
--check, 2 on a usage error. Built as a 64-bit binary so the addresses
of a 64-bit trace fit in int; it reads 32-bit traces too.
*/
import lib.lib
import lib.hex
import lib.stream
import lib.stack_trace
import lib.core_file
import lib.thread_trace
import structures.string
import structures.json


struct wt_event:
	int thread          # ring index
	int tag             # sequence number within the ring, from 1
	int kind
	int reason          # task park reason
	int nframes
	int time            # nanoseconds since the trace began
	int task            # task id, 0 outside a task
	int object
	int aux
	int frames          # file offset of the frame words


# A lock held from start to end by a thread or a task. open: still held
# at the end of the trace.
struct wt_hold:
	int thread
	int task
	int is_task
	int mutex
	int start
	int end
	int open
	int nframes
	int frames


# A wait for a lock, from start to end.
struct wt_wait:
	int thread
	int task
	int is_task
	int mutex
	int start
	int end
	int open
	int nframes
	int frames


struct wt_thread:
	int index
	int tid
	int state               # 1 running, 2 exited
	int count               # events ever written
	int parent              # ring index of the spawner, -1 unknown
	int wait_kind           # thread_trace_lock_wait, _cond_wait, _join or 0
	int wait_object
	int wait_aux
	int wait_time
	int wait_nframes
	int wait_frames
	int held_lost
	int disordered          # events older than their predecessor
	list[wt_event*] events
	list[wt_hold*] held     # from the ring header


# One blocked thread or task at the end of the trace.
struct wt_node:
	int is_task
	int thread
	int task
	int kind                # thread_trace_lock_wait, _cond_wait, _join or _task_park
	int reason              # task park reason
	int object
	int aux
	int since
	int nframes
	int frames
	int holder_known        # the lock has a holder on record
	int holder_thread
	int holder_task
	wt_hold* hold           # the holder's acquisition, or 0
	int next                # index of the node the holder is, or -1
	int in_cycle


int wt_buf
int wt_size
int wt_wsize
int wt_machine
int wt_ring_header
int wt_event_words
int wt_slots
int wt_start_s
int wt_start_ns
int wt_pid
int wt_reason
int wt_dump_tid
int wt_dump_time
int wt_recycled
int wt_untraced
int wt_truncated        # the file ends inside a ring
int wt_torn             # events dropped: first and last word differ
char* wt_path
char* wt_exe
int wt_task_threads     # rings that carry task events

list[wt_thread*] wt_threads
list[wt_event*] wt_all      # every event, by time
list[wt_hold*] wt_holds
list[wt_wait*] wt_waits
list[wt_node*] wt_nodes
map[int, char*] wt_names    # data symbol of an address, c"" when none
int[20] wt_kind_counts

int wt_opt_json
int wt_opt_check
int wt_opt_frames
int wt_opt_thread
int wt_opt_limit
int wt_opt_top
char* wt_opt_exe

wstream* wt_out


void o(char* s):
	stream_write_cstr(wt_out, s)


void o_int(int v):
	stream_write_int(wt_out, v)


void o_nl():
	stream_write_byte(wt_out, 10)


# "0x" and at least eight digits: a 64-bit address loses its leading
# zeros.
char* wt_hex(int v):
	int digits = 8
	while ((digits < wt_wsize * 2) && ((v >> (digits * 4)) != 0)): digits = digits + 1
	return hex_fixed(v, digits)


void o_hex(int v):
	char* h = wt_hex(v)
	o(h)
	free(h)


# The builder's text; the builder itself is freed.
char* wt_take(string_builder* sb):
	char* text = sb.data
	free(cast(void*, sb))
	return text


int wt_fail(char* message):
	print2(c"wtrace: ")
	println2(message)
	return 1


# A word of the trace at file offset off: unsigned for a 32-bit trace.
int wt_word(int off):
	if ((off < 0) || (off + wt_wsize > wt_size)): return 0
	if (wt_wsize == 8): return st_word(wt_buf + off)
	return st_int32(wt_buf + off)


# The same word as a signed value (results, wake values, timeouts).
int wt_signed(int v):
	if ((wt_wsize == 4) && (v >= (1 << 31))): return v - (1 << 32)
	return v


# "S.NNNNNNNNN" for a time in nanoseconds.
char* wt_time_text(int ns):
	string_builder* sb = string_new()
	if (ns < 0):
		string_append(sb, c"-")
		ns = 0 - ns
	char* whole = itoa(ns / 1000000000)
	string_append(sb, whole)
	free(whole)
	string_append(sb, c".")
	char* digits = itoa(ns % 1000000000 + 1000000000)
	string_append(sb, &digits[1])
	free(digits)
	return wt_take(sb)


# "A.BBB unit" with value in thousandths of the unit.
char* wt_scaled(int thousandths, char* unit):
	string_builder* sb = string_new()
	char* whole = itoa(thousandths / 1000)
	string_append(sb, whole)
	free(whole)
	string_append(sb, c".")
	char* digits = itoa(thousandths % 1000 + 1000)
	string_append(sb, &digits[1])
	free(digits)
	string_append(sb, c" ")
	string_append(sb, unit)
	return wt_take(sb)


char* wt_duration(int ns):
	if (ns < 0): ns = 0
	if (ns < 1000):
		char* n = itoa(ns)
		char* text = strjoin(n, c" ns")
		free(n)
		return text
	if (ns < 1000000): return wt_scaled(ns, c"us")
	if (ns < 1000000000): return wt_scaled(ns / 1000, c"ms")
	return wt_scaled(ns / 1000000, c"s")


char* wt_kind_name(int kind):
	if (kind == thread_trace_spawn): return c"spawn"
	if (kind == thread_trace_start): return c"start"
	if (kind == thread_trace_exit): return c"exit"
	if (kind == thread_trace_lock_wait): return c"lock_wait"
	if (kind == thread_trace_lock): return c"lock"
	if (kind == thread_trace_unlock): return c"unlock"
	if (kind == thread_trace_cond_wait): return c"cond_wait"
	if (kind == thread_trace_cond_wake): return c"cond_wake"
	if (kind == thread_trace_cond_signal): return c"cond_signal"
	if (kind == thread_trace_cond_broadcast): return c"cond_broadcast"
	if (kind == thread_trace_join): return c"join"
	if (kind == thread_trace_joined): return c"joined"
	if (kind == thread_trace_task_spawn): return c"task_spawn"
	if (kind == thread_trace_task_park): return c"task_park"
	if (kind == thread_trace_task_resume): return c"task_resume"
	if (kind == thread_trace_task_finish): return c"task_finish"
	if (kind == thread_trace_task_lock): return c"task_lock"
	if (kind == thread_trace_task_unlock): return c"task_unlock"
	return c"unknown"


char* wt_reason_name(int reason):
	if (reason == thread_trace_park_channel): return c"channel"
	if (reason == thread_trace_park_mutex): return c"mutex"
	if (reason == thread_trace_park_sleep): return c"sleep"
	if (reason == thread_trace_park_io): return c"io"
	if (reason == thread_trace_park_join): return c"join"
	if (reason == thread_trace_park_queue): return c"queue"
	if (reason == thread_trace_park_external): return c"external"
	return c"unknown"


/* Names from the executable. */

# 1 when addr lies in a writable segment of the executable.
int wt_in_data(int addr):
	if (cf_bin_buf == 0): return 0
	int i = 0
	while (i < cf_bin_phnum):
		int p = cf_bin_buf + cf_bin_phoff + i * cf_bin_phentsize
		if (cf_ph_type(p) == 1):
			int flags = 0
			int memsz = 0
			if (cf_class == 2):
				flags = st_int32(p + 4)
				memsz = st_word(p + 40)
			else:
				flags = st_int32(p + 24)
				memsz = st_int32(p + 20)
			int lo = cf_ph_vaddr(p) + cf_slide
			if ((flags & 2) && (addr >= lo) && (addr < lo + memsz)): return 1
		i = i + 1
	return 0


# The data symbol addr belongs to ("name" or "name+0xN"), or c"" when
# it is not a global: the closest object symbol at or below it.
char* wt_data_name(int addr):
	if (addr in wt_names): return wt_names[addr]
	char* name = c""
	if (cf_have_syms && wt_in_data(addr)):
		int best = 0
		int best_value = 0
		int i = 1
		while (i < st_symtab_count):
			int e = st_symtab_lo + i * st_symtab_entsize
			int info = 0
			int value = 0
			if (st_class == 1):
				info = st_byte(e + 12)
				value = st_int32(e + 4)
			else:
				info = st_byte(e + 4)
				value = st_word(e + 8)
			value = value + st_slide
			if (((info & 15) == 1) && (value <= addr) && (value >= best_value)):
				best = e
				best_value = value
			i = i + 1
		if (best != 0):
			name = strclone(cast(char*, st_entry_name(best)))
			if (addr != best_value):
				char* offset = hex_fixed(addr - best_value, 1)
				if (addr - best_value >= 16): offset = hex_fixed(addr - best_value, 4)
				char* joined = strjoin(strjoin(name, c"+"), offset)
				name = joined
	wt_names[addr] = name
	return name


# "what name (0xADDR)" or "what 0xADDR".
char* wt_object_text(char* what, int addr):
	string_builder* sb = string_new()
	string_append(sb, what)
	string_append(sb, c" ")
	char* name = wt_data_name(addr)
	char* h = wt_hex(addr)
	if (name[0] != 0):
		string_append(sb, name)
		string_append(sb, c" (")
		string_append(sb, h)
		string_append(sb, c")")
	else: string_append(sb, h)
	free(h)
	return wt_take(sb)


# "function (file:line)", or the address when it has no symbol.
char* wt_frame_text(int addr):
	string_builder* sb = string_new()
	int e = 0
	if (cf_have_syms): e = st_func_entry(addr)
	if (e != 0): string_append(sb, cast(char*, st_entry_name(e)))
	else:
		char* h = wt_hex(addr)
		string_append(sb, h)
		free(h)
	if (cf_have_syms && st_line_lookup(addr)):
		string_append(sb, c" (")
		int fname = st_file_name(st_file_found)
		if (fname != 0):
			string_append(sb, cast(char*, fname))
			string_append(sb, c":")
		char* line = itoa(st_line_found)
		string_append(sb, line)
		free(line)
		string_append(sb, c")")
	return wt_take(sb)


void wt_print_frames(char* indent, int nframes, int frames):
	for k in range(nframes):
		int addr = wt_word(frames + k * wt_wsize)
		if (addr == 0): continue
		# The entry stub below main has no symbol.
		if (cf_have_syms && (st_func_entry(addr) == 0)): continue
		o(indent)
		o(c"at ")
		char* text = wt_frame_text(addr)
		o(text)
		free(text)
		o_nl()


json_value* wt_json_frames(int nframes, int frames):
	json_value* out = json_array()
	for k in range(nframes):
		int addr = wt_word(frames + k * wt_wsize)
		if (addr == 0): continue
		json_value* f = json_object()
		json_object_set(f, c"pc", json_string_take(wt_hex(addr)))
		int e = 0
		if (cf_have_syms): e = st_func_entry(addr)
		if (e != 0): json_object_set(f, c"function", json_string(cast(char*, st_entry_name(e))))
		if (cf_have_syms && st_line_lookup(addr)):
			int fname = st_file_name(st_file_found)
			if (fname != 0): json_object_set(f, c"file", json_string(cast(char*, fname)))
			json_object_set(f, c"line", json_int(st_line_found))
		json_array_push(out, f)
	return out


/* Loading. */

type wt_before_fn = fn(wt_event*, wt_event*) -> int


int wt_before_tag(wt_event* a, wt_event* b):
	return a.tag < b.tag


int wt_before_time(wt_event* a, wt_event* b):
	if (a.time != b.time): return a.time < b.time
	if (a.thread != b.thread): return a.thread < b.thread
	return a.tag < b.tag


# Stable merge sort of items[lo, hi) through scratch.
void wt_sort(list[wt_event*] items, list[wt_event*] scratch, int lo, int hi, wt_before_fn* before):
	if (hi - lo < 2): return
	int mid = (lo + hi) / 2
	wt_sort(items, scratch, lo, mid, before)
	wt_sort(items, scratch, mid, hi, before)
	int a = lo
	int b = mid
	int k = lo
	while (k < hi):
		int take_b = 0
		if (a >= mid): take_b = 1
		else if (b < hi): take_b = before(items[b], items[a])
		if (take_b):
			scratch[k] = items[b]
			b = b + 1
		else:
			scratch[k] = items[a]
			a = a + 1
		k = k + 1
	for i in range(lo, hi): items[i] = scratch[i]


void wt_sort_events(list[wt_event*] items, wt_before_fn* before):
	list[wt_event*] scratch = new list[wt_event*]
	for i in range(items.length): scratch.push(items[i])
	wt_sort(items, scratch, 0, items.length, before)
	list_free[wt_event*](scratch)


wt_hold* wt_hold_new(int thread, int task, int is_task, int mutex, int start, int nframes, int frames):
	wt_hold* h = new wt_hold()
	h.thread = thread
	h.task = task
	h.is_task = is_task
	h.mutex = mutex
	h.start = start
	h.end = start
	h.open = 1
	h.nframes = nframes
	h.frames = frames
	return h


wt_wait* wt_wait_new(int thread, int task, int is_task, int mutex, int start, int nframes, int frames):
	wt_wait* w = new wt_wait()
	w.thread = thread
	w.task = task
	w.is_task = is_task
	w.mutex = mutex
	w.start = start
	w.end = start
	w.open = 1
	w.nframes = nframes
	w.frames = frames
	return w


int wt_time_of(int seconds, int nanoseconds):
	return (seconds - wt_start_s) * 1000000000 + (nanoseconds - wt_start_ns)


# Parse one ring whose header page is at file offset base, followed by
# slots event slots.
wt_thread* wt_load_ring(int index, int base, int slots):
	int w = wt_wsize
	wt_thread* t = new wt_thread()
	t.index = index
	t.state = wt_word(base + thread_trace_h_state * w)
	t.tid = wt_word(base + thread_trace_h_tid * w)
	t.count = wt_word(base + thread_trace_h_count * w)
	t.parent = -1
	t.disordered = 0
	t.events = new list[wt_event*]
	t.held = new list[wt_hold*]
	int wait = base + thread_trace_h_wait * w
	t.wait_kind = wt_word(wait)
	t.wait_object = wt_word(wait + w)
	t.wait_aux = wt_word(wait + 2 * w)
	t.wait_time = wt_time_of(wt_word(wait + 3 * w), wt_word(wait + 4 * w))
	t.wait_nframes = wt_word(wait + 5 * w)
	t.wait_frames = wait + 6 * w
	if ((t.wait_nframes < 0) || (t.wait_nframes > thread_trace_frames)): t.wait_nframes = 0
	if ((t.wait_kind != thread_trace_lock_wait) && (t.wait_kind != thread_trace_cond_wait) && (t.wait_kind != thread_trace_join)): t.wait_kind = 0
	t.held_lost = wt_word(base + thread_trace_h_held_lost * w)
	int held = wt_word(base + thread_trace_h_held_count * w)
	if ((held < 0) || (held > thread_trace_held_max)): held = 0
	for k in range(held):
		int entry = base + (thread_trace_h_held + k * thread_trace_held_words) * w
		int nframes = wt_word(entry + 3 * w)
		if ((nframes < 0) || (nframes > thread_trace_frames)): nframes = 0
		t.held.push(wt_hold_new(index, 0, 0, wt_word(entry), wt_time_of(wt_word(entry + w), wt_word(entry + 2 * w)), nframes, entry + 4 * w))
	for slot in range(slots):
		int e = base + wt_ring_header + slot * wt_event_words * w
		int tag = wt_word(e + thread_trace_e_tag * w)
		if (tag == 0): continue
		if (tag != wt_word(e + thread_trace_e_tag_end * w)):
			# Being written while the dump copied it.
			wt_torn = wt_torn + 1
			continue
		int packed = wt_word(e + thread_trace_e_kind * w)
		int kind = packed & 255
		int nframes = (packed >> 16) & 255
		if ((kind < 1) || (kind >= thread_trace_kind_count) || (nframes > thread_trace_frames)):
			wt_torn = wt_torn + 1
			continue
		wt_event* ev = new wt_event()
		ev.thread = index
		ev.tag = tag
		ev.kind = kind
		ev.reason = (packed >> 8) & 255
		ev.nframes = nframes
		ev.time = wt_time_of(wt_word(e + thread_trace_e_seconds * w), wt_word(e + thread_trace_e_nanoseconds * w))
		ev.task = wt_word(e + thread_trace_e_task * w)
		ev.object = wt_word(e + thread_trace_e_object * w)
		ev.aux = wt_word(e + thread_trace_e_aux * w)
		ev.frames = e + thread_trace_e_frames * w
		t.events.push(ev)
	wt_sort_events(t.events, wt_before_tag)
	for i in range(1, t.events.length):
		if (t.events[i].time < t.events[i - 1].time): t.disordered = t.disordered + 1
	return t


# Read and parse the trace. Returns 0 or an error message.
char* wt_load(char* path):
	wt_buf = cf_load_file(path)
	if (wt_buf == 0): return c"cannot read the trace file"
	wt_size = cf_read_size
	if (wt_size < 4096): return c"not a thread trace: the file is too short"
	char* magic = c"WTHTRACE"
	for k in range(8):
		if (st_byte(wt_buf + k) != magic[k]): return c"not a thread trace: bad magic"
	if (st_byte(wt_buf + 8) != 1): return c"unsupported trace format version (this wtrace reads version 1)"
	wt_wsize = st_byte(wt_buf + 9)
	if ((wt_wsize != 4) && (wt_wsize != 8)): return c"malformed trace: word size is neither 4 nor 8"
	wt_machine = st_byte(wt_buf + 10) + st_byte(wt_buf + 11) * 256
	int w = wt_wsize
	wt_ring_header = wt_word(16)
	wt_event_words = wt_word(16 + w)
	wt_slots = wt_word(16 + 2 * w)
	cf_slide = wt_word(16 + 3 * w)
	wt_pid = wt_word(16 + 4 * w)
	wt_start_s = wt_word(16 + 5 * w)
	wt_start_ns = wt_word(16 + 6 * w)
	int block_words = wt_word(16 + 7 * w)
	int path_length = wt_word(16 + 8 * w)
	if ((wt_event_words != thread_trace_event_words) || (wt_ring_header != thread_trace_header_bytes)):
		return c"malformed trace: unexpected ring layout"
	if ((wt_slots < 1) || (wt_slots > 1048576) || (block_words < 7) || (block_words > 64)):
		return c"malformed trace: bad header counts"
	if ((path_length < 0) || (path_length > 3800)): return c"malformed trace: bad path length"
	wt_exe = cast(char*, malloc(path_length + 1))
	for k in range(path_length): wt_exe[k] = st_byte(wt_buf + 256 + k)
	wt_exe[path_length] = 0
	int block = 4096
	if (block + block_words * w > wt_size): return c"truncated trace: no dump block"
	wt_reason = wt_word(block)
	wt_dump_tid = wt_word(block + w)
	wt_dump_time = wt_time_of(wt_word(block + 2 * w), wt_word(block + 3 * w))
	int rings = wt_word(block + 4 * w)
	wt_recycled = wt_word(block + 5 * w)
	wt_untraced = wt_word(block + 6 * w)
	if ((rings < 0) || (rings > 65536)): return c"malformed trace: bad ring count"
	int base = block + block_words * w
	for r in range(rings):
		int slots = wt_word(base)
		int bytes = wt_ring_header + slots * wt_event_words * w
		if ((slots < 0) || (slots > wt_slots) || (base + w + bytes > wt_size)):
			wt_truncated = 1
			break
		wt_threads.push(wt_load_ring(r, base + w, slots))
		base = base + w + bytes
	return cast(char*, 0)


# The executable, for names. A missing or mismatched one only costs
# the names.
void wt_load_symbols():
	char* path = wt_exe
	if (wt_opt_exe != 0): path = wt_opt_exe
	if (path[0] == 0): return
	cf_wsize = wt_wsize
	cf_class = 1
	if (wt_wsize == 8): cf_class = 2
	cf_machine = wt_machine
	char* err = cf_load_binary(path)
	if (err != 0):
		cf_bin_buf = 0
		print2(c"wtrace: no names: ")
		print2(err)
		print2(c" ")
		println2(path)
		return
	cf_load_symbols()


wt_thread* wt_thread_by_tid(int tid):
	int i = wt_threads.length
	while (i > 0):
		i = i - 1
		if (wt_threads[i].tid == tid): return wt_threads[i]
	return cast(wt_thread*, 0)


/* Analysis. */

# Thread mutexes: holds and waits from the events of every ring merged
# by time (an unlock is recorded before the word is released and a lock
# after it is taken, so the order of the two is the order they happened
# in). Holds still open at the end come from the ring headers instead,
# which survive a wrapped ring.
void wt_analyze_threads():
	map[int, wt_hold*] open_holds = new map[int, wt_hold*]
	map[int, wt_wait*] open_waits = new map[int, wt_wait*]
	for wt_event* ev in wt_all:
		if (ev.kind == thread_trace_lock):
			if (ev.object in open_holds): open_holds.remove(ev.object)
			open_holds[ev.object] = wt_hold_new(ev.thread, 0, 0, ev.object, ev.time, ev.nframes, ev.frames)
			if ((ev.aux == 1) && (ev.thread in open_waits)):
				wt_wait* w = open_waits[ev.thread]
				open_waits.remove(ev.thread)
				if (w.mutex == ev.object):
					w.end = ev.time
					w.open = 0
					wt_waits.push(w)
		else if (ev.kind == thread_trace_unlock):
			if (ev.object in open_holds):
				wt_hold* h = open_holds[ev.object]
				open_holds.remove(ev.object)
				if (h.thread == ev.thread):
					h.end = ev.time
					h.open = 0
					wt_holds.push(h)
		else if (ev.kind == thread_trace_lock_wait):
			if (ev.thread in open_waits): open_waits.remove(ev.thread)
			open_waits[ev.thread] = wt_wait_new(ev.thread, 0, 0, ev.object, ev.time, ev.nframes, ev.frames)
	for wt_thread* t in wt_threads:
		for wt_hold* h in t.held:
			h.end = wt_dump_time
			wt_holds.push(h)
		if ((t.state != 2) && (t.wait_kind == thread_trace_lock_wait)):
			wt_wait* w = wt_wait_new(t.index, 0, 0, t.wait_object, t.wait_time, t.wait_nframes, t.wait_frames)
			w.end = wt_dump_time
			wt_waits.push(w)


# The thread that holds mutex according to the ring headers, and its
# acquisition.
wt_hold* wt_thread_holder(int mutex):
	for wt_thread* t in wt_threads:
		for wt_hold* h in t.held:
			if (h.mutex == mutex): return h
	return cast(wt_hold*, 0)


wt_node* wt_node_new(int is_task, int thread, int task, int kind, int reason, int object, int aux, int since, int nframes, int frames):
	wt_node* n = new wt_node()
	n.is_task = is_task
	n.thread = thread
	n.task = task
	n.kind = kind
	n.reason = reason
	n.object = object
	n.aux = aux
	n.since = since
	n.nframes = nframes
	n.frames = frames
	n.holder_known = 0
	n.holder_thread = -1
	n.holder_task = 0
	n.hold = cast(wt_hold*, 0)
	n.next = -1
	n.in_cycle = 0
	return n


# Tasks, one ring at a time (a task never leaves its thread): task mutex
# holds and waits, and the tasks still parked at the end.
void wt_analyze_tasks(wt_thread* t):
	map[int, wt_event*] parked = new map[int, wt_event*]
	map[int, wt_hold*] open_holds = new map[int, wt_hold*]
	map[int, int] task_ids = new map[int, int]
	int any = 0
	for wt_event* ev in t.events:
		if (ev.kind < thread_trace_task_spawn): continue
		any = 1
		if (ev.kind == thread_trace_task_spawn): task_ids[ev.object] = ev.aux
		else if (ev.kind == thread_trace_task_park): parked[ev.task] = ev
		else if ((ev.kind == thread_trace_task_resume) || (ev.kind == thread_trace_task_finish)):
			if (ev.task in parked): parked.remove(ev.task)
		else if (ev.kind == thread_trace_task_lock):
			if (ev.task in parked):
				# Handed the lock while parked for it: the wait ends here.
				wt_event* p = parked[ev.task]
				if ((p.reason == thread_trace_park_mutex) && (p.object == ev.object)):
					wt_wait* w = wt_wait_new(t.index, ev.task, 1, ev.object, p.time, p.nframes, p.frames)
					w.end = ev.time
					w.open = 0
					wt_waits.push(w)
			if (ev.object in open_holds): open_holds.remove(ev.object)
			open_holds[ev.object] = wt_hold_new(t.index, ev.task, 1, ev.object, ev.time, ev.nframes, ev.frames)
		else if (ev.kind == thread_trace_task_unlock):
			if (ev.object in open_holds):
				wt_hold* h = open_holds[ev.object]
				open_holds.remove(ev.object)
				h.end = ev.time
				h.open = 0
				wt_holds.push(h)
	if (any): wt_task_threads = wt_task_threads + 1
	# A resumed task records its lock before anything else, so a task
	# that was woken for a mutex is off the parked map by now.
	for int id in parked:
		wt_event* p = parked[id]
		wt_node* n = wt_node_new(1, t.index, id, thread_trace_task_park, p.reason, p.object, wt_signed(p.aux), p.time, p.nframes, p.frames)
		if (p.reason == thread_trace_park_mutex):
			wt_wait* w = wt_wait_new(t.index, id, 1, p.object, p.time, p.nframes, p.frames)
			w.end = wt_dump_time
			wt_waits.push(w)
			if (p.object in open_holds):
				wt_hold* h = open_holds[p.object]
				n.holder_known = 1
				n.holder_thread = h.thread
				n.holder_task = h.task
				n.hold = h
		else if ((p.reason == thread_trace_park_join) && (p.object in task_ids)):
			n.aux = task_ids[p.object]
			n.holder_known = 1
			n.holder_thread = t.index
			n.holder_task = n.aux
		wt_nodes.push(n)
	for int mutex in open_holds:
		wt_hold* h = open_holds[mutex]
		h.end = wt_dump_time
		wt_holds.push(h)


# Who waits for whom at the end, and the cycles.
void wt_analyze_waiting():
	for wt_thread* t in wt_threads:
		if ((t.state == 2) || (t.wait_kind == 0)): continue
		wt_node* n = wt_node_new(0, t.index, 0, t.wait_kind, 0, t.wait_object, t.wait_aux, t.wait_time, t.wait_nframes, t.wait_frames)
		if (t.wait_kind == thread_trace_lock_wait):
			wt_hold* h = wt_thread_holder(t.wait_object)
			if (cast(int, h) != 0):
				n.holder_known = 1
				n.holder_thread = h.thread
				n.hold = h
		else if (t.wait_kind == thread_trace_join):
			wt_thread* target = wt_thread_by_tid(t.wait_aux)
			if (cast(int, target) != 0):
				n.holder_known = 1
				n.holder_thread = target.index
		wt_nodes.push(n)
	for wt_thread* t in wt_threads: wt_analyze_tasks(t)
	for wt_node* n in wt_nodes:
		if (n.holder_known == 0): continue
		for k in range(wt_nodes.length):
			wt_node* other = wt_nodes[k]
			if ((other.is_task == n.is_task) && (other.thread == n.holder_thread) && (other.task == n.holder_task)): n.next = k
	# Every node has at most one way out, so a walk either ends or
	# comes back to a node it passed: a cycle. The cycle is marked from
	# its lowest node, so it is reported once.
	for start in range(wt_nodes.length):
		int steps = 0
		int at = start
		while ((at >= 0) && (steps <= wt_nodes.length)):
			at = wt_nodes[at].next
			steps = steps + 1
			if (at == start): break
		if (at != start): continue
		int lowest = start
		at = wt_nodes[start].next
		while (at != start):
			if (at < lowest): lowest = at
			at = wt_nodes[at].next
		if (lowest == start): wt_nodes[start].in_cycle = 1


void wt_analyze():
	for wt_thread* t in wt_threads:
		for wt_event* ev in t.events:
			wt_all.push(ev)
			wt_kind_counts[ev.kind] = wt_kind_counts[ev.kind] + 1
			if (ev.kind == thread_trace_spawn):
				wt_thread* child = wt_thread_by_tid(ev.aux)
				if (cast(int, child) != 0): child.parent = t.index
	wt_sort_events(wt_all, wt_before_time)
	wt_analyze_threads()
	wt_analyze_waiting()


/* Text. */

char* wt_who(int is_task, int thread, int task):
	string_builder* sb = string_new()
	if (is_task):
		string_append(sb, c"task ")
		char* id = itoa(task)
		string_append(sb, id)
		free(id)
		if (wt_task_threads < 2): return wt_take(sb)
		string_append(sb, c" on ")
	string_append(sb, c"thread ")
	char* index = itoa(thread)
	string_append(sb, index)
	free(index)
	return wt_take(sb)


char* wt_thread_ref(int tid):
	wt_thread* t = wt_thread_by_tid(tid)
	if (cast(int, t) != 0): return wt_who(0, t.index, 0)
	char* id = itoa(tid)
	char* text = strjoin(c"thread with tid ", id)
	free(id)
	return text


# One timeline line's text, without the time.
char* wt_event_text(wt_event* ev):
	string_builder* sb = string_new()
	if (ev.kind >= thread_trace_task_spawn):
		if ((ev.task != 0) || (ev.kind != thread_trace_task_spawn)):
			string_append(sb, c"task ")
			char* id = itoa(ev.task)
			string_append(sb, id)
			free(id)
			string_append(sb, c": ")
	char* text = c""
	int owned = 0
	if (ev.kind == thread_trace_spawn):
		string_append(sb, c"spawn ")
		text = wt_thread_ref(ev.aux)
		owned = 1
	else if (ev.kind == thread_trace_start): text = c"start"
	else if (ev.kind == thread_trace_exit): text = c"exit"
	else if (ev.kind == thread_trace_lock_wait):
		string_append(sb, c"wait for ")
		text = wt_object_text(c"mutex", ev.object)
		owned = 1
	else if (ev.kind == thread_trace_lock):
		string_append(sb, c"lock ")
		if (ev.aux == 2): string_append(sb, c"(try) ")
		text = wt_object_text(c"mutex", ev.object)
		owned = 1
	else if (ev.kind == thread_trace_unlock):
		string_append(sb, c"unlock ")
		text = wt_object_text(c"mutex", ev.object)
		owned = 1
	else if ((ev.kind == thread_trace_cond_wait) || (ev.kind == thread_trace_cond_wake)):
		if (ev.kind == thread_trace_cond_wait): string_append(sb, c"wait on ")
		else: string_append(sb, c"woke from ")
		char* cond = wt_object_text(c"cond", ev.object)
		string_append(sb, cond)
		free(cond)
		string_append(sb, c" with ")
		text = wt_object_text(c"mutex", ev.aux)
		owned = 1
	else if (ev.kind == thread_trace_cond_signal):
		string_append(sb, c"signal ")
		text = wt_object_text(c"cond", ev.object)
		owned = 1
	else if (ev.kind == thread_trace_cond_broadcast):
		string_append(sb, c"broadcast ")
		text = wt_object_text(c"cond", ev.object)
		owned = 1
	else if (ev.kind == thread_trace_join):
		string_append(sb, c"join ")
		text = wt_thread_ref(ev.aux)
		owned = 1
	else if (ev.kind == thread_trace_joined):
		string_append(sb, c"joined ")
		text = wt_thread_ref(ev.aux)
		owned = 1
	else if (ev.kind == thread_trace_task_spawn):
		string_append(sb, c"spawn task ")
		text = itoa(ev.aux)
		owned = 1
	else if (ev.kind == thread_trace_task_park):
		string_append(sb, c"park (")
		string_append(sb, wt_reason_name(ev.reason))
		if ((ev.reason == thread_trace_park_channel) || (ev.reason == thread_trace_park_mutex) || (ev.reason == thread_trace_park_queue)):
			char* h = wt_object_text(c"", ev.object)
			string_append(sb, h)
			free(h)
		else if (ev.reason == thread_trace_park_io):
			string_append(sb, c" fd ")
			char* fd = itoa(ev.object)
			string_append(sb, fd)
			free(fd)
		if (wt_signed(ev.aux) >= 0):
			string_append(sb, c", timer ")
			char* ms = itoa(wt_signed(ev.aux))
			string_append(sb, ms)
			free(ms)
			string_append(sb, c" ms")
		text = c")"
	else if (ev.kind == thread_trace_task_resume): text = c"resume"
	else if (ev.kind == thread_trace_task_finish):
		string_append(sb, c"finish, result ")
		text = itoa(wt_signed(ev.aux))
		owned = 1
	else if (ev.kind == thread_trace_task_lock):
		string_append(sb, c"lock ")
		text = wt_object_text(c"task mutex", ev.object)
		owned = 1
	else if (ev.kind == thread_trace_task_unlock):
		string_append(sb, c"unlock ")
		text = wt_object_text(c"task mutex", ev.object)
		owned = 1
	string_append(sb, text)
	if (owned): free(text)
	return wt_take(sb)


void wt_print_timeline(wt_thread* t):
	char* who = wt_who(0, t.index, 0)
	o(who)
	free(who)
	o(c" (tid ")
	o_int(t.tid)
	if (t.parent >= 0):
		o(c", spawned by thread ")
		o_int(t.parent)
	if (t.state == 2): o(c", exited")
	o(c"): ")
	o_int(t.count)
	o(c" events recorded")
	if (t.count > t.events.length):
		o(c", the last ")
		o_int(t.events.length)
		o(c" kept")
	o_nl()
	int first = 0
	if ((wt_opt_limit > 0) && (t.events.length > wt_opt_limit)):
		first = t.events.length - wt_opt_limit
		o(c"  ... ")
		o_int(first)
		o(c" earlier events not shown (--limit 0 shows all)\n")
	for i in range(first, t.events.length):
		wt_event* ev = t.events[i]
		o(c"  +")
		char* time = wt_time_text(ev.time)
		o(time)
		free(time)
		o(c"  ")
		char* text = wt_event_text(ev)
		o(text)
		free(text)
		o_nl()
		if (wt_opt_frames): wt_print_frames(c"        ", ev.nframes, ev.frames)


# The index of the longest wait (or hold) not yet taken, or -1.
int wt_longest_wait(list[int] taken):
	int best = -1
	for i in range(wt_waits.length):
		if (taken[i]): continue
		if ((best < 0) || (wt_waits[i].end - wt_waits[i].start > wt_waits[best].end - wt_waits[best].start)): best = i
	return best


int wt_longest_hold(list[int] taken):
	int best = -1
	for i in range(wt_holds.length):
		if (taken[i]): continue
		if ((best < 0) || (wt_holds[i].end - wt_holds[i].start > wt_holds[best].end - wt_holds[best].start)): best = i
	return best


# Who held w's mutex while w waited: ", held meanwhile by A, B", or c"".
char* wt_holders_during(wt_wait* w):
	string_builder* sb = string_new()
	list[char*] seen = new list[char*]
	for wt_hold* h in wt_holds:
		if ((h.mutex != w.mutex) || (h.is_task != w.is_task)): continue
		if ((h.start >= w.end) || (h.end <= w.start)): continue
		if ((h.thread == w.thread) && (h.task == w.task)): continue
		char* who = wt_who(h.is_task, h.thread, h.task)
		int known = 0
		for char* s in seen:
			if (strcmp(s, who) == 0): known = 1
		if (known):
			free(who)
			continue
		if (seen.length == 0): string_append(sb, c", held meanwhile by ")
		else: string_append(sb, c", ")
		string_append(sb, who)
		seen.push(who)
	return wt_take(sb)


char* wt_mutex_text(int is_task, int mutex):
	if (is_task): return wt_object_text(c"task mutex", mutex)
	return wt_object_text(c"mutex", mutex)


void wt_print_locks():
	o(c"longest lock waits:\n")
	list[int] taken = new list[int]
	for i in range(wt_waits.length): taken.push(0)
	int shown = 0
	while (shown < wt_opt_top):
		int i = wt_longest_wait(taken)
		if (i < 0): break
		taken[i] = 1
		wt_wait* w = wt_waits[i]
		o(c"  ")
		char* d = wt_duration(w.end - w.start)
		o(d)
		free(d)
		o(c"  ")
		char* who = wt_who(w.is_task, w.thread, w.task)
		o(who)
		free(who)
		if (w.open): o(c" is still waiting for ")
		else: o(c" waited for ")
		char* m = wt_mutex_text(w.is_task, w.mutex)
		o(m)
		free(m)
		char* holders = wt_holders_during(w)
		o(holders)
		free(holders)
		o_nl()
		wt_print_frames(c"      ", w.nframes, w.frames)
		shown = shown + 1
	if (shown == 0): o(c"  none\n")
	o(c"longest lock holds:\n")
	list[int] held = new list[int]
	for i in range(wt_holds.length): held.push(0)
	shown = 0
	while (shown < wt_opt_top):
		int i = wt_longest_hold(held)
		if (i < 0): break
		held[i] = 1
		wt_hold* h = wt_holds[i]
		o(c"  ")
		char* d = wt_duration(h.end - h.start)
		o(d)
		free(d)
		o(c"  ")
		char* who = wt_who(h.is_task, h.thread, h.task)
		o(who)
		free(who)
		if (h.open): o(c" still holds ")
		else: o(c" held ")
		char* m = wt_mutex_text(h.is_task, h.mutex)
		o(m)
		free(m)
		o_nl()
		wt_print_frames(c"      ", h.nframes, h.frames)
		shown = shown + 1
	if (shown == 0): o(c"  none\n")


# "thread 1 waits for mutex a (0x...) held by thread 2".
char* wt_node_text(wt_node* n):
	string_builder* sb = string_new()
	char* who = wt_who(n.is_task, n.thread, n.task)
	string_append(sb, who)
	free(who)
	char* what = c""
	int owned = 1
	if (n.kind == thread_trace_lock_wait):
		string_append(sb, c" waits for ")
		what = wt_object_text(c"mutex", n.object)
	else if (n.kind == thread_trace_cond_wait):
		string_append(sb, c" waits on ")
		what = wt_object_text(c"cond", n.object)
	else if (n.kind == thread_trace_join):
		string_append(sb, c" waits for ")
		what = wt_thread_ref(n.aux)
		string_append(sb, what)
		free(what)
		what = c" to exit"
		owned = 0
	else if (n.reason == thread_trace_park_mutex):
		string_append(sb, c" waits for ")
		what = wt_object_text(c"task mutex", n.object)
	else if (n.reason == thread_trace_park_join):
		string_append(sb, c" waits for task ")
		if (n.holder_known): what = itoa(n.aux)
		else: what = wt_hex(n.object)
		string_append(sb, what)
		free(what)
		what = c" to finish"
		owned = 0
	else if (n.reason == thread_trace_park_channel):
		string_append(sb, c" waits on ")
		what = wt_object_text(c"channel", n.object)
	else if (n.reason == thread_trace_park_io):
		string_append(sb, c" waits for fd ")
		what = itoa(n.object)
	else if (n.reason == thread_trace_park_sleep):
		what = c" sleeps"
		owned = 0
	else if (n.reason == thread_trace_park_external):
		what = c" waits for another thread"
		owned = 0
	else:
		string_append(sb, c" waits on ")
		what = wt_object_text(c"queue", n.object)
	string_append(sb, what)
	if (owned): free(what)
	if ((n.kind == thread_trace_lock_wait) || (n.reason == thread_trace_park_mutex)):
		if (n.holder_known):
			string_append(sb, c" held by ")
			char* holder = wt_who(n.is_task, n.holder_thread, n.holder_task)
			string_append(sb, holder)
			free(holder)
		else: string_append(sb, c" (holder not on record)")
	return wt_take(sb)


void wt_print_cycle(int start):
	o(c"deadlock: ")
	int at = start
	while (1):
		char* text = wt_node_text(wt_nodes[at])
		o(text)
		free(text)
		at = wt_nodes[at].next
		if (at == start): break
		o(c"; ")
	o_nl()
	# Each member of the cycle: where it took the lock the one before
	# it waits for, then where it waits itself.
	at = start
	while (1):
		wt_node* n = wt_nodes[at]
		int before = start
		while (wt_nodes[before].next != at): before = wt_nodes[before].next
		wt_node* waiter = wt_nodes[before]
		char* who = wt_who(n.is_task, n.thread, n.task)
		if (cast(int, waiter.hold) != 0):
			char* m = wt_mutex_text(waiter.is_task, waiter.object)
			o(c"  ")
			o(who)
			o(c" acquired ")
			o(m)
			o(c" at:\n")
			free(m)
			wt_print_frames(c"      ", waiter.hold.nframes, waiter.hold.frames)
		o(c"  ")
		o(who)
		o(c" waits at:\n")
		free(who)
		wt_print_frames(c"      ", n.nframes, n.frames)
		at = n.next
		if (at == start): break


void wt_print_waiting():
	o(c"waiting at the end of the trace:\n")
	for wt_node* n in wt_nodes:
		o(c"  ")
		char* text = wt_node_text(n)
		o(text)
		free(text)
		o(c", for ")
		char* d = wt_duration(wt_dump_time - n.since)
		o(d)
		free(d)
		if (n.is_task && (n.aux >= 0) && (n.reason != thread_trace_park_join)):
			o(c" (timer ")
			o_int(n.aux)
			o(c" ms)")
		o_nl()
		if (wt_opt_frames): wt_print_frames(c"      ", n.nframes, n.frames)
	if (wt_nodes.length == 0): o(c"  nothing\n")
	for k in range(wt_nodes.length):
		if (wt_nodes[k].in_cycle): wt_print_cycle(k)


char* wt_reason_text():
	if (wt_reason == 0): return c"at exit"
	if (wt_reason == 3): return c"on SIGQUIT"
	if (wt_reason == 4): return c"on SIGILL"
	if (wt_reason == 7): return c"on SIGBUS"
	if (wt_reason == 8): return c"on SIGFPE"
	if (wt_reason == 11): return c"on SIGSEGV"
	return c"on a signal"


void wt_print_report():
	o(c"trace: ")
	o(wt_path)
	o_nl()
	o(c"program: ")
	o(wt_exe)
	if (wt_wsize == 8): o(c" (x86-64, pid ")
	else: o(c" (x86, pid ")
	o_int(wt_pid)
	o(c")\n")
	o(c"written: ")
	o(wt_reason_text())
	o(c", ")
	char* at = wt_time_text(wt_dump_time)
	o(at)
	free(at)
	o(c" s after tracing began")
	wt_thread* dumper = wt_thread_by_tid(wt_dump_tid)
	if (cast(int, dumper) != 0):
		o(c", by thread ")
		o_int(dumper.index)
	o_nl()
	o(c"threads: ")
	o_int(wt_threads.length)
	o(c", events: ")
	o_int(wt_all.length)
	o(c" (")
	o_int(wt_slots)
	o(c" per thread kept)\n")
	if (wt_recycled > 0):
		o(c"note: ")
		o_int(wt_recycled)
		o(c" rings of exited threads were reused; their events are gone\n")
	if (wt_untraced > 0):
		o(c"note: ")
		o_int(wt_untraced)
		o(c" threads were not traced (no ring left)\n")
	if (wt_truncated): o(c"note: the file is truncated; some rings are missing\n")
	if (wt_torn > 0):
		o(c"note: ")
		o_int(wt_torn)
		o(c" events were being written during the dump and are left out\n")
	o_nl()
	for wt_thread* t in wt_threads:
		if ((wt_opt_thread >= 0) && (t.index != wt_opt_thread)): continue
		wt_print_timeline(t)
		o_nl()
	wt_print_locks()
	o_nl()
	wt_print_waiting()


/* JSON. */

json_value* wt_json_event(wt_event* ev):
	json_value* e = json_object()
	json_object_set(e, c"time_ns", json_int(ev.time))
	json_object_set(e, c"seq", json_int(ev.tag))
	json_object_set(e, c"kind", json_string(wt_kind_name(ev.kind)))
	if (ev.kind >= thread_trace_task_spawn): json_object_set(e, c"task", json_int(ev.task))
	if (ev.kind == thread_trace_task_park): json_object_set(e, c"reason", json_string(wt_reason_name(ev.reason)))
	json_object_set(e, c"object", json_string_take(wt_hex(ev.object)))
	char* name = wt_data_name(ev.object)
	if (name[0] != 0): json_object_set(e, c"object_name", json_string(name))
	json_object_set(e, c"aux", json_int(wt_signed(ev.aux)))
	json_object_set(e, c"text", json_string_take(wt_event_text(ev)))
	if (ev.nframes > 0): json_object_set(e, c"frames", wt_json_frames(ev.nframes, ev.frames))
	return e


json_value* wt_json_who(json_value* out, char* prefix, int is_task, int thread, int task):
	json_object_set(out, strjoin(prefix, c"thread"), json_int(thread))
	if (is_task): json_object_set(out, strjoin(prefix, c"task"), json_int(task))
	return out


json_value* wt_json_node(wt_node* n):
	json_value* out = json_object()
	wt_json_who(out, c"", n.is_task, n.thread, n.task)
	json_object_set(out, c"text", json_string_take(wt_node_text(n)))
	char* on = c"mutex"
	if (n.kind == thread_trace_cond_wait): on = c"cond"
	else if (n.kind == thread_trace_join): on = c"thread"
	else if (n.kind == thread_trace_task_park): on = wt_reason_name(n.reason)
	json_object_set(out, c"waits_on", json_string(on))
	json_object_set(out, c"object", json_string_take(wt_hex(n.object)))
	char* name = wt_data_name(n.object)
	if (name[0] != 0): json_object_set(out, c"object_name", json_string(name))
	json_object_set(out, c"since_ns", json_int(n.since))
	if (n.holder_known): wt_json_who(out, c"holder_", n.is_task, n.holder_thread, n.holder_task)
	json_object_set(out, c"frames", wt_json_frames(n.nframes, n.frames))
	if (cast(int, n.hold) != 0): json_object_set(out, c"holder_acquired_at", wt_json_frames(n.hold.nframes, n.hold.frames))
	return out


json_value* wt_json_report():
	json_value* root = json_object()
	json_object_set(root, c"trace", json_string(wt_path))
	json_object_set(root, c"format_version", json_int(1))
	json_object_set(root, c"program", json_string(wt_exe))
	json_object_set(root, c"word_size", json_int(wt_wsize))
	json_object_set(root, c"pid", json_int(wt_pid))
	json_object_set(root, c"written", json_string(wt_reason_text()))
	json_object_set(root, c"signal", json_int(wt_reason))
	json_object_set(root, c"dump_time_ns", json_int(wt_dump_time))
	json_object_set(root, c"events_per_ring", json_int(wt_slots))
	json_object_set(root, c"rings_reused", json_int(wt_recycled))
	json_object_set(root, c"threads_untraced", json_int(wt_untraced))
	json_object_set(root, c"events_torn", json_int(wt_torn))
	json_value* threads = json_array()
	for wt_thread* t in wt_threads:
		if ((wt_opt_thread >= 0) && (t.index != wt_opt_thread)): continue
		json_value* jt = json_object()
		json_object_set(jt, c"thread", json_int(t.index))
		json_object_set(jt, c"tid", json_int(t.tid))
		if (t.parent >= 0): json_object_set(jt, c"spawned_by", json_int(t.parent))
		json_object_set(jt, c"exited", json_bool(t.state == 2))
		json_object_set(jt, c"events_recorded", json_int(t.count))
		json_object_set(jt, c"events_kept", json_int(t.events.length))
		json_value* held = json_array()
		for wt_hold* h in t.held:
			json_value* jh = json_object()
			json_object_set(jh, c"mutex", json_string_take(wt_hex(h.mutex)))
			char* name = wt_data_name(h.mutex)
			if (name[0] != 0): json_object_set(jh, c"mutex_name", json_string(name))
			json_object_set(jh, c"since_ns", json_int(h.start))
			json_object_set(jh, c"frames", wt_json_frames(h.nframes, h.frames))
			json_array_push(held, jh)
		json_object_set(jt, c"holds", held)
		json_value* events = json_array()
		int first = 0
		if ((wt_opt_limit > 0) && (t.events.length > wt_opt_limit)): first = t.events.length - wt_opt_limit
		for i in range(first, t.events.length): json_array_push(events, wt_json_event(t.events[i]))
		json_object_set(jt, c"timeline", events)
		json_array_push(threads, jt)
	json_object_set(root, c"threads", threads)
	json_value* waits = json_array()
	list[int] taken = new list[int]
	for i in range(wt_waits.length): taken.push(0)
	while (json_array_length(waits) < wt_opt_top):
		int i = wt_longest_wait(taken)
		if (i < 0): break
		taken[i] = 1
		wt_wait* w = wt_waits[i]
		json_value* jw = wt_json_who(json_object(), c"", w.is_task, w.thread, w.task)
		json_object_set(jw, c"mutex", json_string_take(wt_hex(w.mutex)))
		char* name = wt_data_name(w.mutex)
		if (name[0] != 0): json_object_set(jw, c"mutex_name", json_string(name))
		json_object_set(jw, c"start_ns", json_int(w.start))
		json_object_set(jw, c"duration_ns", json_int(w.end - w.start))
		json_object_set(jw, c"still_waiting", json_bool(w.open))
		json_value* holders = json_array()
		for wt_hold* h in wt_holds:
			if ((h.mutex != w.mutex) || (h.is_task != w.is_task)): continue
			if ((h.start >= w.end) || (h.end <= w.start)): continue
			if ((h.thread == w.thread) && (h.task == w.task)): continue
			json_array_push(holders, wt_json_who(json_object(), c"", h.is_task, h.thread, h.task))
		json_object_set(jw, c"held_meanwhile_by", holders)
		json_object_set(jw, c"frames", wt_json_frames(w.nframes, w.frames))
		json_array_push(waits, jw)
	json_object_set(root, c"lock_waits", waits)
	json_value* holds = json_array()
	list[int] held_taken = new list[int]
	for i in range(wt_holds.length): held_taken.push(0)
	while (json_array_length(holds) < wt_opt_top):
		int i = wt_longest_hold(held_taken)
		if (i < 0): break
		held_taken[i] = 1
		wt_hold* h = wt_holds[i]
		json_value* jh = wt_json_who(json_object(), c"", h.is_task, h.thread, h.task)
		json_object_set(jh, c"mutex", json_string_take(wt_hex(h.mutex)))
		char* name = wt_data_name(h.mutex)
		if (name[0] != 0): json_object_set(jh, c"mutex_name", json_string(name))
		json_object_set(jh, c"start_ns", json_int(h.start))
		json_object_set(jh, c"duration_ns", json_int(h.end - h.start))
		json_object_set(jh, c"still_held", json_bool(h.open))
		json_object_set(jh, c"frames", wt_json_frames(h.nframes, h.frames))
		json_array_push(holds, jh)
	json_object_set(root, c"lock_holds", holds)
	json_value* waiting = json_array()
	for wt_node* n in wt_nodes: json_array_push(waiting, wt_json_node(n))
	json_object_set(root, c"waiting", waiting)
	json_value* deadlocks = json_array()
	for k in range(wt_nodes.length):
		if (wt_nodes[k].in_cycle == 0): continue
		json_value* cycle = json_array()
		int at = k
		while (1):
			json_array_push(cycle, wt_json_node(wt_nodes[at]))
			at = wt_nodes[at].next
			if (at == k): break
		json_array_push(deadlocks, cycle)
	json_object_set(root, c"deadlocks", deadlocks)
	return root


/* --check. */

int wt_check():
	int failed = 0
	int wrapped = 0
	if (wt_truncated):
		o(c"trace check: FAILED: the file is truncated; some rings are missing\n")
		failed = 1
	for wt_thread* t in wt_threads:
		if (t.count > t.events.length): wrapped = 1
		if (t.disordered > 0):
			o(c"trace check: FAILED: thread ")
			o_int(t.index)
			o(c" has ")
			o_int(t.disordered)
			o(c" events older than the event before them\n")
			failed = 1
		if (t.held.length > 0):
			o(c"trace check: FAILED: thread ")
			o_int(t.index)
			o(c" still holds ")
			o_int(t.held.length)
			o(c" mutexes\n")
			failed = 1
	int locks = wt_kind_counts[thread_trace_lock]
	int unlocks = wt_kind_counts[thread_trace_unlock]
	int task_locks = wt_kind_counts[thread_trace_task_lock]
	int task_unlocks = wt_kind_counts[thread_trace_task_unlock]
	if ((wrapped == 0) && ((locks != unlocks) || (task_locks != task_unlocks))):
		o(c"trace check: FAILED: ")
		o_int(locks + task_locks)
		o(c" locks but ")
		o_int(unlocks + task_unlocks)
		o(c" unlocks\n")
		failed = 1
	for k in range(wt_nodes.length):
		if (wt_nodes[k].in_cycle):
			o(c"trace check: FAILED: ")
			wt_print_cycle(k)
			failed = 1
	if (failed): return 1
	o(c"trace check: ok (")
	o_int(wt_threads.length)
	o(c" threads, ")
	o_int(wt_all.length)
	o(c" events in order, ")
	o_int(locks + task_locks)
	o(c" locks, ")
	o_int(unlocks + task_unlocks)
	o(c" unlocks")
	if (wrapped): o(c"; events are missing from a ring, so the two counts are not compared")
	o(c")\n")
	return 0


int wt_usage():
	println2(c"usage: wtrace [--thread N] [--limit N] [--top N] [--frames] [--json] [--check] [--exe PATH] FILE")
	return 2


int main(int argc, int argv):
	wt_opt_thread = -1
	wt_opt_limit = -1
	wt_opt_top = 5
	int i = 1
	while (i < argc):
		char** slot = argv + i * __word_size__
		char* a = *slot
		char* value = cast(char*, 0)
		if (i + 1 < argc):
			char** next = argv + (i + 1) * __word_size__
			value = *next
		if (strcmp(a, c"--json") == 0): wt_opt_json = 1
		else if (strcmp(a, c"--check") == 0): wt_opt_check = 1
		else if (strcmp(a, c"--frames") == 0): wt_opt_frames = 1
		else if ((strcmp(a, c"--thread") == 0) && (value != 0)):
			wt_opt_thread = atoi(value)
			i = i + 1
		else if ((strcmp(a, c"--limit") == 0) && (value != 0)):
			wt_opt_limit = atoi(value)
			i = i + 1
		else if ((strcmp(a, c"--top") == 0) && (value != 0)):
			wt_opt_top = atoi(value)
			i = i + 1
		else if ((strcmp(a, c"--exe") == 0) && (value != 0)):
			wt_opt_exe = value
			i = i + 1
		else if ((a[0] == '-') || (wt_path != 0)): return wt_usage()
		else: wt_path = a
		i = i + 1
	if (wt_path == 0): return wt_usage()
	if (wt_opt_limit < 0):
		wt_opt_limit = 40
		if (wt_opt_json): wt_opt_limit = 0
	wt_threads = new list[wt_thread*]
	wt_all = new list[wt_event*]
	wt_holds = new list[wt_hold*]
	wt_waits = new list[wt_wait*]
	wt_nodes = new list[wt_node*]
	wt_names = new map[int, char*]
	char* err = wt_load(wt_path)
	if (err != 0): return wt_fail(err)
	wt_load_symbols()
	wt_analyze()
	wt_out = stdout_writer()
	int status = 0
	if (wt_opt_check): status = wt_check()
	else if (wt_opt_json):
		char* text = json_stringify(wt_json_report())
		o(text)
		o_nl()
	else: wt_print_report()
	stream_flush(wt_out)
	return status
