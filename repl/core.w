/*
REPL session and eval engine. No prompt or I/O policy lives here:
repl.w is the command-line front end (argument parsing, banner, prompt
loop, auto-indent, :commands, history, echo printing), and repl/scan.w
is the continuation scanner it reads entries with.

repl_init() maps the executable code buffer, installs the recovery jump
buffers, the runtime-fault signal handlers and the per-arch syscall
stubs, preloads the stdlib and the container runtime, and creates the
per-session staging directory. repl_eval() then runs one entry: the
text is staged to its own file, compiled into the buffer as a fresh
anonymous function __repl_N, and called immediately. Declarations --
imports, structs, extern, function definitions and top-level variables
-- define symbols that persist for the whole session; executable
statements become the body of the entry function.

Top-level variable declarations become globals, so their values survive
between entries. On macOS their storage is in the separate writable data
arena; other hosts keep it inline in the code buffer, jumped over by the
entry function. Redefining a name declares a fresh symbol that shadows
the old one: for variables, code compiled earlier keeps its old binding
and later entries see the new one; for functions, the late-binding
registry additionally repatches every already-compiled call site to the
newest definition (issue #114 -- see the registry section below).

When the entry is a single bare expression, its value and compile-time
type come back in repl_eval's result for the front end to echo; the
optional repl_echo_hook runs inside the fault window (echoing can
dereference a bad pointer too).

A compile error does not end the session: repl_compile_entry checkpoints
the compiler's globals and error() jumps back (repl_setjmp/repl_longjmp),
after which the checkpoint rolls back the failed entry's code and
symbols.

A runtime fault in an executing entry (SIGSEGV/SIGILL/SIGBUS/SIGFPE)
does not exit either: signal handlers (the delivery shims replicated
from debugger/wdbg.w) report the signal, print a stack trace, and
long-jump back into repl_eval; the same checkpoint then rolls the entry
back exactly like a compile error.
*/
import compiler.compiler
import lib.args
import lib.stack_trace
import lib.utf8
import debugger.sigcontext
import debugger.common
import structures.json
import structures.json_codec
import compiler.safe_session
import lib.__arch__.thread_id
import repl.__arch__.jit


# Result of one repl_eval() call. status 1: the entry compiled and ran
# to completion. status 0: it failed to compile (the error is already
# reported and the entry rolled back). status 2: a runtime fault rolled
# it back (already reported by the fault handler). value and echo_type
# carry a bare expression's result and its compile-time type for
# echoing; echo_type is -1 when the entry ended with something that
# should not echo.
struct repl_result:
	int status
	int value
	int echo_type


# Optional echo hook: when nonzero, called as hook(value, echo_type)
# after the entry function returns, still inside the fault window --
# echoing can dereference a bad pointer, and a fault while echoing must
# roll the entry back like any other runtime fault. The front end points
# this at its printing routine; embedders can leave it 0 and format
# repl_eval's returned value themselves.
int repl_echo_hook

# Optional pre-entry hook: when nonzero, called as hook() inside
# repl_compile_entry after the entry's anonymous function symbol is
# declared and before the entry's items compile. An embedder uses it to
# declare extra symbols the entry should see -- wdbg (debugger/eval.w)
# binds the stopped frame's locals and arguments here. Symbols the hook
# declares sit below the entry's own declarations in the table, and like
# them they roll back with the entry on a compile error or fault.
int repl_bind_hook

# When nonzero, repl_eval compiles the entry as usual (so its
# declarations persist and repl_result_type reflects its final
# expression) but does not call the compiled entry function: no
# statement in it executes, so a call, an assignment or a print produces
# no side effect. repl.w's :type command sets this to report an
# expression's compile-time type without evaluating it. A skipped
# entry's late-bind patches (#114) are discarded rather than applied,
# matching "patches apply only after the entry compiles AND executes".
int repl_no_run


int repl_counter

# Type of the entry's final bare expression, for echoing; -1 means the
# entry ended with something that should not echo.
int repl_result_type

# The staged entry file's descriptor, so error recovery can close it even
# when the failure happened inside an imported file.
int repl_entry_file

# Checked sessions (compiler/safe_session.w, #713): the item
# repl_entry_item just compiled -- 0 a declaration, 1 a typed persistent
# variable, 2 an inferred one, 3 a statement, 4 a bare expression -- with a
# persistent variable's global and the entry-text offset of its name.
int repl_item_kind
int repl_item_symbol
int repl_item_name_at
# repl_transcript_active (compiler/tokenizer.w) is 1 while the
# checked-session transcript compiles: its function definitions are
# analysis-only, never late-bound or recorded as items.
# Nesting depth of repl_eval: a 'debugger' stop inside an executing entry
# evaluates further entries before the outer one finishes.
int repl_eval_depth
# The text of the entry being compiled (item spans index into it).
char* repl_entry_text

# The session's staging directory (created by repl_init, pid-tagged),
# the number of entries staged so far, and the most recently staged
# entry's path. Only the path string is freed when the next entry
# replaces it: the files themselves stay until repl_cleanup(), because
# generic definitions record (file, offset) spans that later entries
# re-parse on instantiation.
char* repl_staging_dir
int repl_staged_count
char* repl_staged_path


# ---------------------------------------------------------------------------
# Compiling entries.

# Emit a jump over a region that must not execute inline in the entry
# function (module code from imports, function bodies, global storage).
# Returns the position to patch with repl_skip_end.
int repl_skip_start():
	jmp_int32(0)
	return codepos


void repl_skip_end(int pos):
	# arm64: the region may end in data, and the branch target must be a
	# word-aligned instruction. On x86 the alignment is a no-op and the
	# patch is the same rel32 store.
	be_align_code()
	be_branch_patch(pos, codepos)


# ---------------------------------------------------------------------------
# Threads and thread_local storage in the interactive REPL (#713,
# docs/projects/threads.md "In the REPL").
#
# A compile sizes its per-thread block once, at finish; a session cannot,
# because entries keep declaring thread_local variables while threads
# started by earlier entries still run. repl_threads_enable() therefore
# gives the session a fixed 64KB block per thread: the __w_tls_size stub
# answers the capacity, so every lib/thread.w thread reserves a whole
# block at the bottom of its stack (zeroed by mmap, freed by thread_join's
# munmap), the main thread's block is mapped here, and the compiler
# rejects a declaration that would not fit (tls_reserve). Offsets are
# never handed out twice while a thread that may hold an old value is
# alive: a rollback rewinds them (and zeroes the main block's tail) only
# when no other thread exists, otherwise the rolled-back code, globals and
# thread_local offsets stay reserved (repl_keep_code) and only names roll
# back. A compile error never ran anything, so its offsets are released
# even then: no thread can have touched them.
#
# lib/thread.w's first spawn points the session allocator's hooks
# (lib/memory.w malloc_hook_*) at lib/thread_heap.w. A rollback that
# releases that code clears the hooks again (no other thread exists then,
# so the main thread's allocator is the only one; a block a finished
# worker allocated has the free-list block layout, so a later free files it
# in the main heap and its segment is simply leaked). A rollback that keeps
# the code keeps the hooks too, and the thread runtime they point into is
# then the only one: loading lib/thread.w afresh while threads still run
# on the kept copy would install a second set of hooks under them, so
# that is rejected (repl_thread_runtime_check).
#
# Rules enforced against threads started by entries:
# - a fault on such a thread ends the process (its stack is not the one
#   repl_eval's checkpoint lives on);
# - a fault on the main thread while a thread the entry started is still
#   running ends the process too: that thread may borrow the abandoned
#   entry frame (safe_thread_fork_join lends its caller's storage);
# - a redefinition never patches call sites while another thread runs
#   (cross-modifying code); those callers keep the previous definition.

int repl_threads_enabled
int repl_tls_block
# Nonzero while a rollback must keep code and thread_local offsets.
int repl_keep_code
# Tids live when the outermost running entry started; count -1: unknown.
int* repl_thread_snapshot
int repl_thread_snapshot_count
int* repl_thread_ids
char* repl_thread_dirents

const int repl_thread_ids_capacity = 256
const int repl_tls_capacity = 65536


int repl_gettid():
	return arch_gettid()


# The tids of this process's threads, from /proc/self/task, into ids.
# Returns their count, or -1 when unreadable or beyond capacity. Allocates
# nothing, so the fault handler can call it.
int repl_thread_scan(int* ids):
	int fd = open(c"/proc/self/task", 65536, 0) /* O_DIRECTORY */
	if (fd < 0): return -1
	int count = 0
	int n = getdents(fd, repl_thread_dirents, 4096)
	while (n > 0):
		int at = 0
		while (at < n):
			char* record = repl_thread_dirents + at
			int reclen = (record[2 * __word_size__] & 255) | ((record[2 * __word_size__ + 1] & 255) << 8)
			char* name = record + 2 * __word_size__ + 2
			if ((name[0] >= '0') && (name[0] <= '9')):
				if (count >= repl_thread_ids_capacity):
					close(fd)
					return -1
				int tid = 0
				int k = 0
				while ((name[k] >= '0') && (name[k] <= '9')):
					tid = tid * 10 + (name[k] - '0')
					k = k + 1
				ids[count] = tid
				count = count + 1
			if (reclen <= 0): break
			at = at + reclen
		n = getdents(fd, repl_thread_dirents, 4096)
	close(fd)
	if (n < 0): return -1
	return count


# A joined thread can stay listed in /proc/self/task for a moment after
# thread_join returns: the kernel clears its tid word before it removes
# the task. Checks that find extra threads rescan a few times, 1ms apart,
# so a thread that is only exiting is not reported as running. Allocates
# nothing, so the fault handler can call it.
const int repl_thread_settle_tries = 20


void repl_thread_settle_pause():
	int[2] ts
	ts[0] = 0
	ts[1] = 1000000
	nanosleep(&ts[0], 0)


# Number of live threads besides the main one (unknown counts as one).
int repl_other_threads():
	if (repl_threads_enabled == 0): return 0
	int count = repl_thread_scan(repl_thread_ids)
	int tries = 0
	while ((count > 1) && (tries < repl_thread_settle_tries)):
		repl_thread_settle_pause()
		count = repl_thread_scan(repl_thread_ids)
		tries = tries + 1
	if (count < 1): return 1
	return count - 1


# 1 when a thread that was not live when the outermost entry started is
# live now (or the answer is unknown).
int repl_new_threads_once():
	int count = repl_thread_scan(repl_thread_ids)
	if ((count < 0) || (repl_thread_snapshot_count < 0)): return 1
	for i in range(count):
		int known = 0
		for k in range(repl_thread_snapshot_count):
			if (repl_thread_snapshot[k] == repl_thread_ids[i]): known = 1
		if (known == 0): return 1
	return 0


int repl_new_threads():
	int found = repl_new_threads_once()
	int tries = 0
	while ((found != 0) && (tries < repl_thread_settle_tries)):
		repl_thread_settle_pause()
		found = repl_new_threads_once()
		tries = tries + 1
	return found


void repl_thread_snapshot_take():
	if (repl_threads_enabled == 0): return;
	repl_thread_snapshot_count = repl_thread_scan(repl_thread_snapshot)


# Addresses of the session allocator and provenance lock hooks,
# found once, before any entry can shadow their names.
int* repl_hook_words
# 1 while a rollback kept the thread runtime the hooks point into.
int repl_thread_runtime_kept


type __repl_tls_set_callback = fn(int) -> void


# Give the interactive REPL per-thread storage and threads: called by the
# front end after repl_init and before the :reset checkpoint. x86/x64
# Linux only, like lib/thread.w.
void repl_threads_enable():
	if ((target_isa != 0) || (target_os != 0) || (tls_size_patch_pos == 0)): return;
	repl_thread_snapshot = cast(int*, malloc(repl_thread_ids_capacity * __word_size__))
	repl_thread_ids = cast(int*, malloc(repl_thread_ids_capacity * __word_size__))
	repl_thread_dirents = cast(char*, malloc(4096))
	repl_thread_snapshot_count = -1
	int block = mmap(0, repl_tls_capacity, 3, 34) /* RW, PRIVATE|ANONYMOUS */
	asserts(c"mmap of the session's thread_local block failed", (block > 0) | (block < -4095))
	repl_tls_block = block
	tls_inprocess_capacity = repl_tls_capacity
	save_int32(code + tls_size_patch_pos, repl_tls_capacity)
	int set_symbol = sym_lookup(c"__w_tls_set")
	asserts(c"__w_tls_set stub missing", set_symbol >= 0)
	__repl_tls_set_callback* install = cast(__repl_tls_set_callback*, sym_value_at(set_symbol))
	install(block)
	# Five hooks (the provenance pair joined the allocator three): a
	# three-word block here overflowed into the next heap block's header.
	repl_hook_words = cast(int*, malloc(5 * __word_size__))
	repl_hook_words[0] = sym_address(c"malloc_hook_malloc")
	repl_hook_words[1] = sym_address(c"malloc_hook_free")
	repl_hook_words[2] = sym_address(c"malloc_hook_realloc")
	repl_hook_words[3] = sym_address(c"malloc_provenance_lock_hook")
	repl_hook_words[4] = sym_address(c"malloc_provenance_unlock_hook")
	for i in range(5): asserts(c"session allocator hooks missing", repl_hook_words[i] != 0)
	repl_threads_enabled = 1


# wdbg's stop lock (#713). A debuggee thread that stops (a breakpoint, a
# 'debugger' statement, a step, a watchpoint or a fault) runs the command
# loop, the compiler and the evaluation engine on its own stack, and those
# keep their state in plain globals: one thread at a time owns them, and a
# stop on another thread waits in its signal handler until the owner
# resumes. The owner keeps the lock through a resume that single-steps (its
# trap flag is set), so a breakpoint re-arm, a step or a watchpoint scan
# finishes before another thread can stop. A lock whose owner has exited
# (it stepped into thread exit) is taken over. Nested stops on the owning
# thread (a 'debugger' statement inside an evaluated expression) count
# depth.
int repl_host_owner
int repl_host_depth


void repl_host_enter():
	int tid = repl_gettid()
	if (repl_host_owner == tid):
		repl_host_depth = repl_host_depth + 1
		return;
	while (arch_thread_cas(&repl_host_owner, 0, tid) != 0):
		int owner = repl_host_owner
		if ((owner != 0) && (arch_thread_alive(owner) == 0)): arch_thread_cas(&repl_host_owner, owner, 0)
		else: repl_thread_settle_pause()
	repl_host_depth = 1


# Leave one stop. keep_owner: the thread resumes single-stepping, and its
# next trap continues this tenure.
void repl_host_leave(int keep_owner):
	repl_host_depth = repl_host_depth - 1
	if (repl_host_depth > 0): return;
	if (keep_owner): return;
	arch_thread_cas(&repl_host_owner, repl_gettid(), 0)


# ---------------------------------------------------------------------------
# Parked background-thread stops (#878). A thread an entry started that
# hits a 'debugger' stop in the interactive REPL cannot run the command
# loop: that loop and stdin belong to the main thread, which owns the
# prompt between entries. So instead of ending the process, the thread
# parks here -- it records its stop and blocks in its signal handler until
# the main thread resumes it at the next prompt (repl/frontend.w's
# :threads/:thread/:resume). The frame stays intact while the thread is
# parked, so the main thread inspects its locals and the session's checked
# values read-only (debugger/eval.w, dbg_eval_entry) against the saved
# pc/esp -- nothing on the parked thread runs during inspection. One thread
# parks at a time; a second that stops meanwhile waits for the slot (a CAS
# on repl_parked_tid), so stops queue instead of racing. The main thread
# releases a parked thread before any join, rollback or :reset/:quit, so
# storage a parked thread still references is never freed under it. wdbg
# keeps its own per-thread stop path (dbg_thread_stops); this is only the
# interactive REPL case.
#
# x86/x64 only, like the rest of the REPL thread support; those targets
# order stores, so a store published after the pc/esp stores is seen after
# them by the main thread.
int repl_parked_tid      # holder of the slot (CAS), 0 when free
int repl_parked_ready    # 1 once pc/esp are published and the thread is blocked
int repl_parked_resume   # the main thread sets this to release the parked thread
int repl_parked_pc       # the stop address (the 'debugger' int3), for frames/lines
int repl_parked_esp      # the parked thread's stack pointer at the stop
int repl_parked_sig


# 1 when a background thread is parked and waiting for the prompt.
int repl_thread_parked():
	return repl_parked_ready


int repl_parked_thread_tid():
	return repl_parked_tid


int repl_parked_thread_pc():
	return repl_parked_pc


int repl_parked_thread_esp():
	return repl_parked_esp


# Up to ~5s (1ms pauses) waiting for the main thread to return to the
# prompt before giving up on parking: a spawning entry that joins the
# stopping thread in the same entry never returns, and parking would
# deadlock that join, so the stop then fails closed instead.
const int repl_park_wait_tries = 5000


# Called from wdbg_trap on a background thread's 'debugger' stop. Parks the
# thread and blocks until the main thread resumes it. Returns 1 when it
# parked and was resumed. Returns 0 when it could not park because the
# spawning entry never returned to the prompt -- the main thread is still
# executing an entry (e.g. joining this very thread) and there is no prompt
# to hand the stop to; the caller then ends the process, as a REPL-entry
# thread stop with nowhere to go did before #878. Runs inside the signal
# handler, so it allocates nothing.
int repl_thread_park(int pc, int esp, int sig):
	# Park only once the main thread is idle at the prompt. repl_eval_depth
	# is > 0 while the main thread is inside repl_eval (compiling or running
	# an entry, at any nesting) and 0 at the prompt; wait briefly for it to
	# reach 0, then give up if it does not (the spawning entry is blocked,
	# most likely joining this thread).
	int tries = 0
	while ((repl_eval_depth != 0) && (tries < repl_park_wait_tries)):
		repl_thread_settle_pause()
		tries = tries + 1
	if (repl_eval_depth != 0): return 0
	int tid = repl_gettid()
	while (arch_thread_cas(&repl_parked_tid, 0, tid) != 0): repl_thread_settle_pause()
	repl_parked_pc = pc
	repl_parked_esp = esp
	repl_parked_sig = sig
	repl_parked_resume = 0
	# Publish last: the main thread reads pc/esp only after it sees ready.
	repl_parked_ready = 1
	while (repl_parked_resume == 0): repl_thread_settle_pause()
	repl_parked_ready = 0
	repl_parked_pc = 0
	repl_parked_esp = 0
	arch_thread_cas(&repl_parked_tid, tid, 0)
	return 1


# Wait up to ~2s for a background thread to park. The stop is asynchronous
# to the prompt (an entry spawns a thread and returns; the thread traps a
# moment later), so a :thread/:threads issued right after the spawn waits
# briefly for it. Returns 1 if a thread is parked, 0 on timeout.
int repl_thread_wait_parked():
	int tries = 0
	while ((repl_parked_ready == 0) && (tries < 2000)):
		repl_thread_settle_pause()
		tries = tries + 1
	return repl_parked_ready


# Release the parked thread, if any, and wait for it to leave its handler
# so its frame is gone before the caller continues. A no-op when none is
# parked. Only the main thread calls this (between entries / at the
# prompt), so its calls never interleave. Called before a join, a rollback
# and session end, so storage a parked thread references is never freed
# under it.
void repl_parked_release():
	if (repl_parked_ready == 0): return;
	int who = repl_parked_tid
	repl_parked_resume = 1
	while ((repl_parked_tid == who) && (repl_parked_ready != 0)): repl_thread_settle_pause()
	repl_parked_resume = 0


# After a rollback to code position `kept_end` (everything at or above it
# is released unless repl_keep_code): hooks that point into released code
# are cleared; hooks into code that is kept mark the thread runtime kept.
void repl_hooks_restore(int kept_end):
	if (repl_hook_words == 0): return;
	int boundary = code_offset + kept_end
	int stale = 0
	for i in range(5):
		int target = load_word(cast(char*, repl_hook_words[i]))
		if ((target != 0) && (target >= boundary) && (target < code_offset + code_size)): stale = 1
	if (stale == 0): return;
	if (repl_keep_code):
		repl_thread_runtime_kept = 1
		return;
	for i in range(5): save_word(cast(char*, repl_hook_words[i]), 0)
	repl_thread_runtime_kept = 0


# Reject an entry or :load that compiled lib/thread_heap.w afresh while
# threads still run on a copy a rollback kept (see above). Once they have
# all finished, the fresh copy may replace the kept one.
void repl_thread_runtime_check(int first_import):
	if (repl_thread_runtime_kept == 0): return;
	int fresh = 0
	for i in range(first_import, imported_count):
		char* path = cast(char*, load_ptr(imported_paths + i * __word_size__))
		# registered as resolved module paths, without the .w
		if (ends_with(path, c"/lib/thread_heap") || (strcmp(path, c"lib/thread_heap") == 0)): fresh = 1
	if (fresh == 0): return;
	if (repl_other_threads() > 0):
		error(c"lib/thread.w cannot be loaded again while threads started before a rollback or :reset still run on its previous copy; restart the REPL")
	repl_thread_runtime_kept = 0


# Rewind the session's thread_local offsets to `to` after a rollback,
# zeroing the main thread's copy of every released offset so a later
# declaration starts zeroed. Released offsets were never used by another
# thread: either none exists (fault or :reset), or the entry never ran
# (compile error); otherwise repl_keep_code keeps them.
void repl_tls_restore(int to):
	if (repl_keep_code || (tls_size <= to)): return;
	if (repl_tls_block != 0):
		# word 0 is the block's self pointer, which every access reads
		int first = to
		if (first < __word_size__): first = __word_size__
		char* bytes = cast(char*, repl_tls_block)
		for i in range(first, tls_size): bytes[i] = 0
	tls_size = to


# ---------------------------------------------------------------------------
# Late binding for redefined functions (issue #114).
#
# Call sites bake their target's address at compile time: sym_get_value
# materializes it as an immediate (the "mov eax, fn; call eax" pattern),
# so redefining f at the prompt would leave every previously compiled
# caller still calling the old f. While an entry (or a loaded file)
# compiles, the compiler's repl_call_site_hook reports every function
# address slot sym_get_value emits, and the registry below records them
# by name. When a function definition at the prompt completes, every
# recorded slot for that name is rewritten in place (be_addr_slot_write,
# the same slot-patching the GOT mechanism for variadic C imports and the
# 'U'-prototype backpatch chains use), so all callers -- however many
# generations of redefinition back they were compiled -- call the latest
# definition. Prototype ('U') sites are registered too: their slots hold
# backpatch-chain links until the first definition resolves them, and no
# patch can run before that, because patching is keyed to a definition of
# that very name completing.
#
# The registry is one flat growable buffer of (name, slot, kind) records,
# checkpointed by count: rolling an entry back truncates it in lockstep
# with codepos, so a failed entry's slots (offsets later code will reuse)
# are never patched. Patches are queued per definition and applied only
# after the whole entry has compiled AND executed: a definition followed
# by a failing item in the same entry, or an entry that compiles but
# faults at runtime, rolls back completely, and the old callers must
# keep their old target in those cases. (The one visible consequence:
# code executed by the very entry that redefines f still reaches the
# previous f; from the next entry on, every caller sees the new one.)
#
# Ordinary compiles never set the hook: nothing is registered and the
# emitted bytes are unchanged (the self-host verify fixpoints prove it).

char* repl_sites /* (name, slot) records, 2 words each */
int repl_sites_count
int repl_sites_capacity

char* repl_sites_pending /* (name, address) patches queued by this entry */
int repl_sites_pending_count
int repl_sites_pending_capacity


# Hook target for the compiler's repl_call_site_hook: record one function
# address slot the compiling entry just materialized. The name is cloned;
# the caller may free or reuse its buffer.
void repl_register_call_site(char* name, int slot, int kind):
	if (repl_sites_count == repl_sites_capacity):
		int cap = repl_sites_capacity * 2
		if (cap == 0):
			cap = 128
			repl_sites = cast(char*, malloc(cap * 3 * __word_size__))
		else:
			repl_sites = realloc(repl_sites, repl_sites_capacity * 3 * __word_size__, cap * 3 * __word_size__)
		repl_sites_capacity = cap
	char* rec = repl_sites + repl_sites_count * 3 * __word_size__
	save_word(rec, cast(int, strclone(name)))
	save_word(rec + __word_size__, slot)
	save_word(rec + 2 * __word_size__, kind)
	repl_sites_count = repl_sites_count + 1


# Queue "rewrite every recorded site for name to address" until the entry
# is known good. Called right after a function definition at the prompt
# completes ('D' symbols only: an undefined prototype's address slot holds
# its backpatch chain, not an entry point).
void repl_queue_late_bind(char* name, int address):
	if (repl_sites_pending_count == repl_sites_pending_capacity):
		int cap = repl_sites_pending_capacity * 2
		if (cap == 0):
			cap = 8
			repl_sites_pending = cast(char*, malloc(cap * 2 * __word_size__))
		else:
			repl_sites_pending = realloc(repl_sites_pending, repl_sites_pending_capacity * 2 * __word_size__, cap * 2 * __word_size__)
		repl_sites_pending_capacity = cap
	char* rec = repl_sites_pending + repl_sites_pending_count * 2 * __word_size__
	save_word(rec, cast(int, strclone(name)))
	save_word(rec + __word_size__, address)
	repl_sites_pending_count = repl_sites_pending_count + 1


# Apply the queued patches: every registered slot whose name matches is
# rewritten to the queued definition's address. Queue order is definition
# order, so with several redefinitions in one entry the last one wins.
# Sites the same entry compiled against the new definition are in the
# registry too; rewriting them stores the address they already hold.
#
# While another thread runs (repl_threads_enable), a slot whose target
# would change is left alone: rewriting code another processor may be
# executing is not safe without stopping it, so those callers keep the
# previous definition and a note says so.
void repl_apply_late_bind():
	int others = -1
	int kept = 0
	int i = 0
	if (repl_sites_pending_count > 0): repl_jit_open()
	while (i < repl_sites_pending_count):
		char* rec = repl_sites_pending + i * 2 * __word_size__
		char* name = cast(char*, load_word(rec))
		int address = load_word(rec + __word_size__)
		int k = 0
		while (k < repl_sites_count):
			char* site = repl_sites + k * 3 * __word_size__
			if (strcmp(cast(char*, load_word(site)), name) == 0):
				int slot = load_word(site + __word_size__)
				# kind 0: an address cell; kind 1: the displacement of a
				# direct `call rel32` (unit A4), relative to the call's end
				int direct = load_word(site + 2 * __word_size__)
				int target = address - (code_offset + slot + 4)
				int current = 0
				if (direct == 0): current = be_addr_slot_read(slot)
				else: current = load_int32(code + slot)
				int changes = current != target
				if (direct == 0): changes = current != address
				if (changes && (others < 0)): others = repl_other_threads()
				if (changes && (others > 0)): kept = kept + 1
				else if (direct == 0): be_addr_slot_write(slot, address)
				else: save_int(code + slot, target)
			k = k + 1
		free(name)
		i = i + 1
	# Rewritten slots are code (arm64: adrp+add pairs) that older entries run
	if (repl_sites_pending_count > 0): repl_jit_commit()
	repl_sites_pending_count = 0
	if (kept > 0):
		println(c"note: threads started by entries are still running, so earlier call sites keep the previous definition of a redefined function")


# Rollback support: discard the queued patches of a failed entry, and
# truncate the registry back to its checkpointed count.
void repl_discard_late_bind():
	int i = 0
	while (i < repl_sites_pending_count):
		free(cast(char*, load_word(repl_sites_pending + i * 2 * __word_size__)))
		i = i + 1
	repl_sites_pending_count = 0


void repl_sites_truncate(int count):
	while (repl_sites_count > count):
		repl_sites_count = repl_sites_count - 1
		free(cast(char*, load_word(repl_sites + repl_sites_count * 3 * __word_size__)))


# Declare a global symbol for a REPL definition. An undefined symbol (a
# prototype with pending call sites) is reused so its backpatch chain
# resolves; a defined one gets a fresh entry that shadows it, because
# sym_lookup keeps the LAST match. This is Python-style rebinding: later
# entries bind the new definition, and for functions the late-binding
# registry repatches earlier-compiled call sites too (variables keep
# their old storage binding in earlier code).
int repl_declare_global(char* name, int type, int symtype):
	int t = sym_lookup(name)
	if (t >= 0):
		if (table[t + 1] == 'U'):
			save_int(table + t + 6, type)
			save_int(table + t + 10, symtype)
			save_int(table + t + 18, pointer_indirection)
			return t
	sym_declare(name, type, 'U', code_offset, symtype)
	return table_pos - symbol_data_size


# True when the current token begins a non-expression statement.
int repl_token_is_statement():
	if (peek(c"{")): return 1
	if (peek(c":")): return 1
	if (peek(c"if")): return 1
	if (peek(c"while")): return 1
	if (peek(c"for")): return 1
	if (peek(c"switch")): return 1
	# a sum type match, unless a symbol named match is in scope
	if (peek(c"match") && (sym_lookup(c"match") < 0) && ((nextc == ' ') || (nextc == 9) || (nextc == '('))): return 1
	if (peek(c"break")): return 1
	if (peek(c"continue")): return 1
	if (peek(c"return")): return 1
	if (peek(c"debugger")): return 1
	if (peek(c"pass")): return 1
	if (peek(c"raw_asm")): return 1
	if (peek(c"defer")): return 1
	# prefix increment/decrement statement (grammar/increment.w)
	if (peek(c"++")): return 1
	if (peek(c"--")): return 1
	return 0


# A declaration replacing a held checked lock guard of the same name
# releases the old guard where the checked-session transcript destroys it,
# at the redeclaration and before the new initializer runs (which may lock
# the same mutex again), not after the entry: the executing entry calls the
# session's own destruction of that generation (safe_session_replace_now),
# which marks it dropped so commit, :reset and exit never unlock it again.
void repl_replace_guard_now(char* name):
	if ((repl_transcript_active != 0) || (ast_retain_mode == 0) || (repl_entry_text == 0)): return;
	int binding = safe_session_held_guard(name)
	if (binding == 0): return;
	push_slot_int(binding)
	mov_eax_int(cast(int, safe_session_replace_now))
	call_eax()
	drop_slots(1)


# 'name := expression' in an entry: a persistent variable whose type is
# inferred from the initializer, mirroring the typed persistent-variable
# path below. The initializer compiles into the entry function first
# (its type is unknown until then); the storage blob is emitted after,
# jumped over like every other REPL definition.
int repl_infer_declaration():
	int c0 = token[0]
	int is_ident = (('a' <= c0) & (c0 <= 'z')) | (('A' <= c0) & (c0 <= 'Z')) | (c0 == '_')
	if (is_ident == 0): return 0
	if ((nextc != ':') && (nextc != ' ') && (nextc != 9)): return 0
	char* name = strclone(token)
	char* save = generic_reparse_save()
	get_token()
	if (peek(c":=") == 0):
		free(name)
		getchar_seek(file, load_ptr(save + 7 * __word_size__))
		generic_reparse_restore(save)
		return 0
	free(cast(char*, load_ptr(save + 11 * __word_size__)))
	free(save)
	get_token() /* consume ':=' */
	repl_replace_guard_now(name)
	int got = expression()
	got = promote(got)
	int decl_type = inferred_storage_type(name, got)
	expect_or_newline(c";")
	int global_symbol = repl_declare_global(name, decl_type, 1)
	repl_item_kind = 2
	repl_item_symbol = global_symbol
	int gskip = repl_skip_start()
	define_global_variable(global_symbol, decl_type)
	repl_skip_end(gskip)
	pointer_indirection = 0
	# The value (or struct address) is in eax; fetch the storage address
	# and store through it
	push_slot()
	sym_get_value(name)
	push_slot()
	pop_ebx_slot()
	pop_eax_slot()
	if (type_num_args(decl_type) > 0): assign_store_struct(decl_type)
	else: assign_store(decl_type)
	free(name)
	return 1


# Compile one top-level item of the entry: a declaration (import, struct,
# extern, function, persistent variable) or an executable statement.
void repl_entry_item(int entry_symbol):
	repl_result_type = -1
	repl_item_kind = 0
	repl_item_name_at = token_start_offset

	# Privacy words that have no meaning for an entry: 'module private'
	# scopes a source file, and 'private' marks a member inside a
	# namespace block (which namespace_declaration parses itself)
	if (namespace_word_ahead(c"module")): error(c"'module private' is a file-level directive; the REPL has no file to make private")
	if (namespace_word_ahead(c"private")): error(c"'private' is only allowed on a declaration inside a namespace block")

	# Pure declarations: none of this executes now, but imports and extern
	# shims emit code, so the entry function jumps over the region
	# A namespace block (its functions emit code) or a 'using' line
	# (docs/projects/namespaces.md) is a declaration too
	int namespace_item = namespace_word_ahead(c"namespace") | namespace_word_ahead(c"using") | namespace_word_ahead(c"interface")
	if (peek(c"import") | peek(c"type") | peek(c"struct") | peek(c"union") | peek(c"enum") | peek(c"c_lib") | peek(c"extern") | namespace_item):
		int skip = repl_skip_start()
		if (import_statement()) { }
		else if (namespace_declaration()) { }
		else if (using_statement()) { }
		else if (interface_declaration()) { }
		else if (type_alias_declaration()) { }
		else if (struct_declaration()) { }
		else if (union_declaration()) { }
		else if (enum_declaration()) { }
		else if (extern_statement()) { }
		repl_skip_end(skip)
		current_function_symbol = entry_symbol
		number_of_args = 0
		return;

	# 'thread_local type name' (contextual, as at a file's top level): an
	# offset in the session's per-thread block (repl_threads_enable); it
	# emits no code.
	if (peek(c"thread_local") && (type_lookup(token) < 0) && (sym_lookup(token) < 0)):
		get_token()
		thread_local_declaration()
		current_function_symbol = entry_symbol
		number_of_args = 0
		return;

	# Generic function definitions ('T twice[T](T a):'): captured into
	# the generics registry (no code emitted) and skipped. Each entry is
	# staged in its own file, so the recorded span stays re-parseable
	# from later entries. A statement keyword never starts one: 'return
	# d[1]' (the debugger's wrapped expressions) indexes, it does not
	# declare a generic named d.
	if ((repl_token_is_statement() == 0) && generic_declaration_scan_repl()):
		current_function_symbol = entry_symbol
		number_of_args = 0
		return;

	# type-name ...: a function definition or a persistent variable. A
	# checked qualifier (own/ref/refmut) starts one too.
	# ('shape.circle(r)...' names a sum type's variant: an expression,
	# grammar/sum_type.w)
	if (((nextc != '.') || (sum_ctor_ready() == 0)) && (safe_qualifier_ahead() | peek(c"const") | (peek(c"map") & (nextc == '[')) | (peek(c"set") & (nextc == '[')) | (peek(c"list") & (nextc == '[')) | (type_lookup(token) >= 0) | generic_type_starts_here())):
		int decl_type = type_name()
		if (token[0] == 0): error(c"identifier expected after type name")
		char* decl_name = strclone(token)
		repl_item_name_at = token_start_offset
		get_token()

		# function definition, e.g. "int add(int a, int b):"
		if (peek(c"(")):
			int function_symbol = repl_declare_global(decl_name, decl_type, 2)
			get_token() /* consume the '(' */
			int fskip = repl_skip_start()
			function_definition(function_symbol)
			repl_skip_end(fskip)
			# Late binding (#114): once this entry compiles and runs to
			# completion, rewrite every call site compiled against an
			# older definition of this name to the address just defined.
			# Only 'D' symbols: a bare prototype ("int f(int);") stays
			# 'U' and its address slot holds the backpatch chain.
			if ((table[function_symbol + 1] == 'D') && (repl_transcript_active == 0)):
				repl_queue_late_bind(decl_name, sym_value_at(function_symbol))
			current_function_symbol = entry_symbol
			number_of_args = 0
			enclosing_tab_level = 0
			free(decl_name)
			return;

		# Persistent storage follows the target's text/data split; the
		# initializer runs inside the entry function.
		int global_symbol = repl_declare_global(decl_name, decl_type, 1)
		repl_item_kind = 1
		repl_item_symbol = global_symbol
		int gskip = repl_skip_start()
		define_global_variable(global_symbol, decl_type)
		repl_skip_end(gskip)
		pointer_indirection = 0
		# Top-level executable code is analyzed by the checked-session
		# transcript, not as an anonymous entry function: keep it out of the
		# semantic forest (compiler/safe_session.w).
		int decl_semantic = retained_semantic_mode
		retained_semantic_mode = 0
		repl_replace_guard_now(decl_name)

		if (accept(c"=")):
			# compile "name = expression" into the entry function
			sym_get_value(decl_name) /* address into eax */
			push_slot()
			int address_slot = stack_pos
			int value_type = expression()
			value_type = promote(value_type)
			# Conversions the compiler's variable_declaration also
			# performs (var boxing, cstr-to-string, float widths)
			coerce(decl_type, value_type)
			# A struct-valued initializer (a constructor or a call
			# returning a record) parks its buffer on the stack above the
			# saved address and leaves its address in eax: read the saved
			# address in place and copy the aggregate, as assignment does
			# (grammar/expression.w). The entry's final be_pop drops the
			# parked words.
			int buried = stack_pos - address_slot
			if (buried > 0): mov_ebx_esp_plus(buried << word_size_log2)
			else: pop_ebx()
			if (types_compatible_with_expression(decl_type, value_type) == 0):
				warn_type_mismatch(c"initialization", decl_type, value_type)
			if ((type_num_args(decl_type) > 0) && (type_num_args(value_type) > 0)): assign_store_struct(decl_type)
			else: assign_store(decl_type)
			if (buried == 0): stack_pos = stack_pos - 1
		expect_or_newline(c";")
		retained_semantic_mode = decl_semantic
		free(decl_name)
		return;

	int semantic = retained_semantic_mode
	retained_semantic_mode = 0
	# 'name := expression': a persistent variable with an inferred type
	if (repl_infer_declaration()):
		retained_semantic_mode = semantic
		return;

	# control flow and other non-expression statements
	if (repl_token_is_statement()):
		repl_item_kind = 3
		int statement_table_pos = table_pos
		enclosing_tab_level = 0
		statement()
		table_pos = statement_table_pos /* drop statement-local symbols */
		retained_semantic_mode = semantic
		return;

	# bare expression: keep its value for echoing (unless it assigns)
	repl_item_kind = 4
	expression_is_assignment = 0
	last_call_return_type = -1
	last_call_end = -1
	# A REPL entry is statement position, so a trailing 'x++'/'x--'
	# reads as the increment statement (grammar/increment.w), exactly
	# like statement()'s expression fallback
	increment_statement_context = 1
	int result_type = expression()
	promote(result_type)
	expect_or_newline(c";")
	repl_result_type = type_real(result_type)
	# When the expression ends in a call, the callee's declared return
	# type drives the echo: void stays silent, char* prints as a string
	if ((result_type == 3) && (last_call_end == codepos)):
		if (last_call_return_type >= 0): repl_result_type = last_call_return_type
	if (expression_is_assignment): repl_result_type = -1
	retained_semantic_mode = semantic


# ---------------------------------------------------------------------------
# Entry rollback: a checkpoint of everything a failed entry could leave
# half-updated, taken before each entry compiles. It is restored when
# error() long-jumps out of a failing compile, and again when a runtime
# fault long-jumps out of the entry's execution (repl_fault below), which
# discards the faulted entry's definitions exactly like a compile error.

struct repl_state:
	retained_checkpoint retained
	int codepos
	int datapos
	int table_pos
	int stack_pos
	int loop_depth
	int loop_break_chain
	int loop_continue_chain
	int loop_stack_pos
	int switch_depth
	int switch_break_chain
	int switch_stack_pos
	int break_in_switch
	int defer_count
	int for_cleanup_count
	int number_of_args
	int type_count
	int imported_count
	int attestations
	int alias_base
	int alias_count
	int plain_base
	int plain_count
	int function_symbol
	int sites_count
	int tls_size
	int generic_defs
	int generic_insts
	int generic_forwards
	# type_redefine_count(): in-place struct/union/enum redefinitions to undo
	int type_redefines


# The session's retained semantic mode, as each entry starts: top-level
# items switch it off while they compile and error recovery restores it.
int repl_semantic_mode

# The per-entry checkpoint (nested evaluations swap in their own, see
# repl_nest_save) and the :reset snapshot below (0 until taken).
repl_state* repl_saved
repl_state* repl_genesis


void repl_state_capture(repl_state* st):
	retained_capture(&st.retained)
	st.codepos = codepos
	st.datapos = datapos
	st.table_pos = table_pos
	st.stack_pos = stack_pos
	st.loop_depth = loop_depth
	st.loop_break_chain = loop_break_chain
	st.loop_continue_chain = loop_continue_chain
	st.loop_stack_pos = loop_stack_pos
	st.switch_depth = switch_depth
	st.switch_break_chain = switch_break_chain
	st.switch_stack_pos = switch_stack_pos
	st.break_in_switch = break_in_switch
	st.defer_count = defer_count()
	st.for_cleanup_count = for_cleanup_count()
	st.number_of_args = number_of_args
	st.type_count = type_count()
	st.imported_count = imported_count
	st.attestations = 0
	if (import_attested_paths != 0): st.attestations = import_attested_paths.length
	st.alias_base = import_alias_base
	st.alias_count = import_alias_count
	st.plain_base = import_plain_base
	st.plain_count = import_plain_count
	st.function_symbol = current_function_symbol
	st.sites_count = repl_sites_count
	st.tls_size = tls_size
	st.generic_defs = generic_def_count()
	st.generic_insts = generic_inst_count()
	st.generic_forwards = generic_forward_count()
	st.type_redefines = type_redefine_count()


# The JSON and protobuf codecs cache descriptor blobs per type index.
# Entries whose blob lies in released code, or
# whose type record was truncated, are dropped after a rollback; entries
# for a type about to be redefined in place are dropped before the
# compile, so its next use emits a descriptor for the new layout.
void repl_codec_drop_if(int type_index, int released_from):
	int boundary = code_offset + released_from
	int kept = 0
	for i in range(json_codec_count):
		int type = load_int(json_codec_types + i * 4)
		int address = load_ptr(json_codec_addresses + i * __word_size__)
		int released = (released_from >= 0) && ((address - boundary >= 0) || (type >= type_count()))
		if ((type != type_index) && (released == 0)):
			save_int(json_codec_types + kept * 4, type)
			save_ptr(json_codec_addresses + kept * __word_size__, address)
			kept = kept + 1
	json_codec_count = kept
	kept = 0
	for i in range(protobuf_desc_count):
		int type = load_int(protobuf_desc_types + i * 4)
		int address = load_ptr(protobuf_desc_addresses + i * __word_size__)
		int released = (released_from >= 0) && ((address - boundary >= 0) || (type >= type_count()))
		if ((type != type_index) && (released == 0)):
			save_int(protobuf_desc_types + kept * 4, type)
			save_ptr(protobuf_desc_addresses + kept * __word_size__, address)
			kept = kept + 1
	protobuf_desc_count = kept


# Everything but current_function_symbol, which only the per-entry
# rollback restores.
void repl_state_restore(repl_state* st):
	retained_rollback(&st.retained)
	# Attestation is a declaration in the rolled-back entry, not permanent
	# permission for a later import reusing the same resolved source path.
	if (import_attested_paths != 0):
		while (import_attested_paths.length > st.attestations):
			free(import_attested_paths.pop())
			free(import_attested_digests.pop())
			import_attested_nodes.pop()
	# Retained source IDs are reused after rollback: no trust or checker
	# cache may outlive the source it was computed for.
	safe_session_sync_sources()
	# Under --ast-emit-retained an entry that fails mid-statement leaves the
	# statement's walk record open; its node was just retracted, so the
	# record and its phases go back to the walk pools here rather than at
	# the next walked statement.
	if (retained_walks != 0): retained_walk_release()
	# Threads may still run the code and use the globals and thread_local
	# offsets this rollback would release: keep them (only names roll back).
	if ((repl_keep_code == 0) || (codepos < st.codepos)): codepos = st.codepos
	# arm64 string descriptors and Darwin mutable globals share the data arena.
	if ((repl_keep_code == 0) || (datapos < st.datapos)): datapos = st.datapos
	repl_tls_restore(st.tls_size)
	repl_hooks_restore(st.codepos)
	generic_registry_truncate(st.generic_defs, st.generic_insts, st.generic_forwards)
	be_cmp_note_reset()
	be_imm_note_reset()
	ers_reset()
	# an entry that failed inside a function body leaves the register
	# promotion state of that body armed; nothing may inherit it
	regalloc_reset()
	# likewise the call records and the callee note of the calls it was
	# inside (grammar/stack_slot.w)
	direct_call_reset()
	direct_callee_kind = 0
	direct_callee_group = 0
	table_pos = st.table_pos
	stack_pos = st.stack_pos
	loop_depth = st.loop_depth
	loop_break_chain = st.loop_break_chain
	loop_continue_chain = st.loop_continue_chain
	loop_stack_pos = st.loop_stack_pos
	switch_depth = st.switch_depth
	switch_break_chain = st.switch_break_chain
	switch_stack_pos = st.switch_stack_pos
	break_in_switch = st.break_in_switch
	defer_truncate(st.defer_count)
	for_cleanup_truncate(st.for_cleanup_count)
	number_of_args = st.number_of_args
	# In-place redefinitions first (grammar/type_redefine.w): their layouts,
	# descriptor-cache entries and enum constants go back before the count
	# truncation discards the records pushed since.
	type_redefine_undo(st.type_redefines)
	type_table_truncate(st.type_count)
	# Descriptor caches must follow every rollback, including :reset and
	# failed REPL entries. codepos retains any code still used by threads.
	repl_codec_drop_if(-1, codepos)
	imported_count = st.imported_count
	import_alias_base = st.alias_base
	import_alias_count = st.alias_count
	import_plain_base = st.plain_base
	import_plain_count = st.plain_count


# The parse-context flags error() can leave set when it jumps out from
# inside a condition or cast() operand, cleared so later entries warn
# correctly, and the pending diagnostic.
void repl_state_clear_context():
	pointer_indirection = 0
	condition_context = 0
	cast_context = 0
	cond_pending = 0
	cond_discard_mark = 0
	ast_cond_discard = 0
	diag_clear()
	# An error inside a top-level item leaves its semantic suppression on.
	retained_semantic_mode = repl_semantic_mode
	repl_transcript_active = 0


void repl_checkpoint():
	if (repl_saved == 0): repl_saved = new repl_state
	repl_state_capture(repl_saved)


void repl_rollback():
	repl_state_restore(repl_saved)
	current_function_symbol = repl_saved.function_symbol
	# Late binding (#114): the failed entry's queued patches must never
	# apply (its definitions just rolled back), and its registered call
	# sites sit at code offsets later entries will reuse
	repl_discard_late_bind()
	repl_sites_truncate(repl_saved.sites_count)
	repl_state_clear_context()


# ---------------------------------------------------------------------------
# :reset support. repl.w calls repl_genesis_checkpoint() once, after
# repl_init() and any startup file load finish and before the prompt loop
# starts, snapshotting the same fields repl_checkpoint/repl_rollback track
# per entry. repl_reset_to_genesis() (repl.w's :reset) then rolls the
# whole session back to that snapshot the same way a failed entry rolls
# back to its pre-entry one -- just spanning every entry (and any :load)
# since startup instead of one.
void repl_genesis_checkpoint():
	repl_genesis = new repl_state
	repl_state_capture(repl_genesis)


# Roll every declaration, import and late-bind site added since the
# genesis checkpoint back out, exactly like repl_rollback does for a
# single failed entry. Returns 0 when repl_genesis_checkpoint() was never
# called (nothing to reset to). Only safe between entries: no entry may
# be mid-compile or mid-execution.
#
# Threads started by entries may outlive them (lib/thread.w handles never
# joined, the parallel_for pool). While any is alive the reset keeps the
# code, globals and thread_local offsets they may use, and says so.
int repl_reset_to_genesis():
	if (repl_genesis == 0): return 0
	int others = repl_other_threads()
	repl_keep_code = others > 0
	repl_state_restore(repl_genesis)
	repl_keep_code = 0
	repl_sites_truncate(repl_genesis.sites_count)
	repl_state_clear_context()
	if (others > 0):
		print(c"note: ")
		print(itoa(others))
		println(c" thread(s) started by entries are still running; the code and thread_local storage they may use stay reserved")
	return 1


# Compile the staged entry file. Returns the address of the entry's
# anonymous function, or 0 when the entry failed to compile.
type __repl_bind_hook_callback = fn() -> void


# Prime the tokenizer on a freshly opened staged file.
void repl_prime_file(char* path):
	filename = path
	file = open(path, 0, 511)
	asserts(c"could not reopen entry buffer", file >= 0)
	if (ast_retain_mode): retained_source_begin(filename)
	getchar_reset(file)
	repl_entry_file = file
	line_number = 0
	column_number = 0
	tab_level = 0
	byte_offset = 0
	expr_nesting_depth = 0
	stmt_nesting_depth = 0
	nextc = 0
	nextc = get_character()
	get_token()


# Checked sessions (#713, compiler/safe_session.w): after an entry compiled,
# replay the session transcript with its items appended, run the ordinary
# checker over the whole forest and roll the transcript back. Errors unwind
# through repl_compile_entry's recovery like any compile error, so a
# rejected entry runs nothing and publishes nothing.
void repl_safe_check_entry(int first_node):
	repl_state* mark = new repl_state
	repl_state_capture(mark)
	int saved_symbol = current_function_symbol
	int saved_hook = repl_call_site_hook
	repl_call_site_hook = 0
	int warnings = warning_count
	int result_type = repl_result_type
	if (safe_session_pending()):
		char* text = safe_session_transcript()
		# One reused path: diagnostics quote it after the compile, and the
		# next transcript replaces it.
		char* path = cstr(f"{repl_staging_dir}/session.w")
		int out = create_file(path, 511)
		asserts(c"could not create the checked session transcript", out >= 0)
		write(out, text, strlen(text))
		close(out)
		free(text)
		if (safe_session_transcript_path != 0): free(safe_session_transcript_path)
		safe_session_transcript_path = path
		repl_transcript_active = 1
		repl_prime_file(path)
		while (token[0] != 0): repl_entry_item(-1)
		repl_transcript_active = 0
		close(file)
	safe_session_token = token
	safe_session_capture_check(first_node)
	safe_session_contract_check(first_node)
	safe_session_invalidate()
	safe_session_seen = 0
	safe_check_finish()
	safe_session_validate()
	safe_session_token = 0
	repl_state_restore(mark)
	free(cast(char*, mark))
	current_function_symbol = saved_symbol
	repl_call_site_hook = saved_hook
	warning_count = warnings
	repl_result_type = result_type


int repl_compile_entry(char* path):
	if (safe_mode): target_option_error(c"--safe is not supported by in-process REPL or debugger sessions")
	# Checkpoint everything a failed compile could leave half-updated
	repl_checkpoint()
	# The mode error recovery restores: whatever the session (or an API
	# client such as repl/incremental.w) configured, not a default.
	repl_semantic_mode = retained_semantic_mode

	repl_recovery = 1
	# Late binding (#114): register the function-address slots this entry
	# emits, so a redefinition can repatch them later. Armed only while
	# the engine compiles; the echo path's descriptor building stays out.
	repl_call_site_hook = cast(int, repl_register_call_site)
	repl_jit_open()
	if (repl_setjmp(repl_jump_buffer)):
		# error() jumped back: roll back the failed entry and skip execution.
		# A checker diagnostic points the tokenizer's token at a retained
		# name; the next entry must tokenize into the real buffer again.
		if (safe_session_token != 0): token = safe_session_token
		safe_session_token = 0
		repl_recovery = 0
		repl_call_site_hook = 0
		# A failure in the checked-session transcript names its line there;
		# say which entry line that replays.
		safe_session_explain(filename, line_number + 1)
		repl_rollback()
		safe_session_discard()
		# The failure may have happened inside an imported file
		if (file != repl_entry_file): close(file)
		close(repl_entry_file)
		repl_jit_commit()
		return 0

	filename = path
	file = open(path, 0, 511)
	asserts(c"could not reopen entry buffer", file >= 0)
	if (ast_retain_mode): retained_source_begin(filename)
	getchar_reset(file)
	repl_entry_file = file
	line_number = 0
	column_number = 0
	tab_level = 0
	byte_offset = 0
	# A failed entry's error() longjmps straight back to the setjmp above,
	# unwinding past every pending expr_nesting_depth/stmt_nesting_depth
	# decrement in grammar/unary_expression.w, grammar/conditional_expr.w,
	# grammar/expression.w and grammar/statement.w -- reset both here, at
	# the start of every entry (the one after a failure and every ordinary
	# one alike), so a nesting-guard trip (or any other error) inside one
	# entry can never leave the next entry starting already "nested".
	expr_nesting_depth = 0
	stmt_nesting_depth = 0
	# Same reset compile_attempt performs (compiler/compiler.w): a failed
	# entry's longjmp can leave nextc holding its last lookahead -- a
	# stale newline there makes the priming read below bump line_number
	# 0 -> 1 before any byte of the new entry is read, shifting this
	# entry's first-line diagnostics one line high.
	nextc = 0
	nextc = get_character()
	get_token()

	char* name = cstr(f"__repl_{repl_counter}")
	repl_counter = repl_counter + 1

	int entry_symbol = sym_declare_global(name, 1, 2)
	sym_define_global(entry_symbol)
	int entry_start = codepos
	# arm64: blr leaves the return address in x30; push it into the
	# return-address slot ret() pops (x86's call pushes it itself)
	if (target_isa == 1): a64(op(0xf8, 0x1f8f9e))   # str x30, [x28, #-8]!
	current_function_symbol = entry_symbol
	number_of_args = 0
	defer_reset()
	repl_result_type = -1
	if (repl_bind_hook != 0): (cast(__repl_bind_hook_callback*, repl_bind_hook))()

	int entry_length = 0
	if (repl_entry_text != 0): entry_length = strlen(repl_entry_text)
	while (token[0] != 0):
		int item_start = token_start_offset
		repl_entry_item(entry_symbol)
		# Record executable items for the checked-session transcript
		if ((repl_item_kind != 0) && (repl_entry_text != 0) && ast_retain_mode):
			int item_end = token_start_offset
			if ((token[0] == 0) || (item_end > entry_length)): item_end = entry_length
			safe_session_item(item_start, item_end, repl_item_kind, repl_item_name_at, repl_item_symbol)

	# The entry function's implicit end is a function exit: run any
	# deferred statements registered by this entry (LIFO)
	defer_emit_all()
	defer_reset()
	be_pop(stack_pos)
	stack_pos = 0
	ret()
	# Record the entry function's code length (like function_definition
	# does) so address-to-function queries (wdbg's dbg_function_at) can
	# attribute a stop inside the entry to it
	save_int(table + entry_symbol + 14, codepos - entry_start)
	# On-demand runtimes for to_json/from_json and f"..." template
	# strings: the modules' functions land after the entry's ret, so
	# they are never in the execution path. Generic instantiations
	# requested by this entry compile here too.
	# Generic instantiations first, so only the injected runtimes after
	# them are trusted -- the same order link_impl uses.
	generic_finish_instantiations()
	int runtime_sources = 0
	if (retained_sources != 0): runtime_sources = retained_sources.length
	finish_on_demand_imports()
	# Compiler-injected runtimes are audited like a compile's (link_impl)
	safe_trust_sources(runtime_sources)
	close(file)
	repl_thread_runtime_check(repl_saved.imported_count)
	if (safe_check_requested()): repl_safe_check_entry(repl_saved.retained.nodes)
	repl_recovery = 0
	repl_call_site_hook = 0
	repl_jit_commit()

	int address = sym_address(name)
	free(name)
	return address


# ---------------------------------------------------------------------------
# Runtime fault recovery.
#
# A fault (SIGSEGV/SIGILL/SIGBUS/SIGFPE) inside an executing entry must
# not kill the session. The signal delivery shims replicate
# debugger/wdbg.w's (kept separate so wdbg stays untouched):
#
# i386: a non-SA_SIGINFO handler is called with the classic frame
# [restorer][sig][sigcontext...] on the stack, so &sig + 4 is the
# sigcontext, and the kernel's vdso trampoline performs sigreturn when
# the handler returns. repl_fault_entry computes the context and
# forwards to the two-argument handler.
#
# x86-64: the kernel always builds an rt frame and calls the handler
# with sig in rdi and the ucontext pointer in rdx, and rt_sigaction
# requires an SA_RESTORER trampoline. Neither matches a W function, so
# tiny runtime thunks in an executable page convert the register
# convention into a W stack call of repl_fault(sig, ucontext + 40) -
# the sigcontext is the uc_mcontext field at offset 40 - and a shared
# restorer performs rt_sigreturn.
#
# The handlers are installed once at startup but only recover while
# repl_fault_active is set, i.e. during entry execution: the recovery
# long-jumps back into repl_eval without ever calling sigreturn, so
# every handler is installed with SA_NODEFER (the kernel then never adds
# the signal to the blocked mask, and the abandoned signal frame cannot
# leave it blocked for a later faulting entry). A fault anywhere else
# (entry compilation, the REPL's own code, a loaded file's main) restores
# the signal's default disposition and returns, re-executing the faulting
# instruction, so the process dies exactly as it did before the handlers
# existed.

# Nonzero only while a compiled entry is executing; the buffer holds
# repl_eval's repl_setjmp checkpoint the fault handler jumps to.
int repl_fault_active
int repl_fault_jump_buffer
# The thread whose repl_eval armed the window: a fault on any other thread
# (a wdbg debuggee thread running while the owner of a stop evaluates)
# cannot long-jump onto that thread's stack.
int repl_fault_tid

# Optional fault report hook (repl/embed.w): when nonzero, repl_fault
# calls hook(sig, context) in place of printing the banner, the stack
# trace and "entry rolled back", then long-jumps as usual. It runs inside
# the signal handler (on the alternate signal stack when one is armed),
# so it must not allocate.
int repl_fault_hook

type __repl_fault_hook_callback = fn(int, int) -> void

# Extra sa_flags for the fault handlers, set by an embedder before
# repl_init: repl/embed.w adds SA_ONSTACK (0x08000000) after arming an
# alternate signal stack, so a stack overflow recovers like a segfault.
int repl_fault_flags

int repl_fault_thunk_page
int repl_fault_thunk_pos
int repl_fault_restorer

# Scratch struct sigaction, preallocated so the fault handler itself
# never calls malloc when restoring a default disposition.
int* repl_fault_act


void repl_fault_thunk_emit(int n, char* bytes):
	char* p = cast(char*, repl_fault_thunk_page + repl_fault_thunk_pos)
	for i in range(n): p[i] = bytes[i]
	repl_fault_thunk_pos = repl_fault_thunk_pos + n


void repl_fault_thunk_init():
	if (repl_fault_thunk_page != 0): return;
	repl_fault_thunk_page = mmap(0, 4096, 7, 34) /* RWX, PRIVATE|ANONYMOUS */
	asserts(c"mmap of signal thunk page failed", (repl_fault_thunk_page > 0) | (repl_fault_thunk_page < -4095))
	repl_fault_restorer = repl_fault_thunk_page
	/* mov eax,15 ; syscall  (rt_sigreturn) */
	repl_fault_thunk_emit(7, c"\xb8\x0f\x00\x00\x00\x0f\x05")


# Emit an x64 thunk calling handler(sig, &uc_mcontext) with the W stack
# convention (first argument at the highest address). The handler
# address is a full-width immediate: a position-independent repl image
# (the x64 default) loads above 4GB, as lib/signal.w's thunk allows for.
int repl_fault_emit_handler_thunk(int handler):
	int addr = repl_fault_thunk_page + repl_fault_thunk_pos
	/* push rdi ; lea rax,[rdx+40] ; push rax ; movabs rax,imm64 */
	repl_fault_thunk_emit(8, c"\x57\x48\x8d\x42\x28\x50\x48\xb8")
	save_i(cast(char*, repl_fault_thunk_page + repl_fault_thunk_pos), handler, 8)
	repl_fault_thunk_pos = repl_fault_thunk_pos + 8
	/* call rax ; add rsp,16 ; ret  (returns into the restorer) */
	repl_fault_thunk_emit(7, c"\xff\xd0\x48\x83\xc4\x10\xc3")
	return addr


# struct sigaction: on i386 {handler, flags, restorer, mask[2]} with
# 4-byte fields, no SA_SIGINFO/SA_RESTORER (the vdso trampoline does
# sigreturn); on x86-64 {handler, flags, restorer, mask} with 8-byte
# fields, SA_SIGINFO (4) | SA_RESTORER (0x04000000) and the thunks.
void repl_fault_install(int signum, int handler, int flags):
	if (repl_fault_act == 0): repl_fault_act = cast(int*, malloc(5 * __word_size__))
	if (repl_jit_install(signum, handler, flags)): return;
	int* act = repl_fault_act
	if (__word_size__ == 8):
		repl_fault_thunk_init()
		act[0] = repl_fault_emit_handler_thunk(handler)
		act[1] = flags | 4 | 0x04000000
		act[2] = repl_fault_restorer
		act[3] = 0
	else:
		act[0] = handler
		act[1] = flags
		act[2] = 0
		act[3] = 0
		act[4] = 0
	int err = rt_sigaction(signum, act, 0)
	asserts(c"rt_sigaction failed", err == 0)


# Restore a signal's default disposition. Returning from the handler
# then re-executes the faulting instruction, which kills the process
# with the same signal (and exit status) as an unhandled fault.
void repl_fault_restore_default(int signum):
	int* act = repl_fault_act
	act[0] = 0 /* SIG_DFL */
	act[1] = 0
	act[2] = 0
	act[3] = 0
	act[4] = 0
	rt_sigaction(signum, act, 0)


# Symbolized stack trace of the fault, written to stderr. This mirrors
# print_stack_trace (lib/stack_trace.w) but scans from the FAULT
# context's stack pointer instead of the handler's own: everything
# below the fault - the kernel's signal frame, the handler frames, and
# the stale return addresses the entry's just-finished compile left
# deeper in the stack - stays out of the trace. Frames inside the entry
# buffer itself carry no image symbols and are skipped by the scanner;
# calls the entry made into repl-image functions (and the prompt loop's
# main) still symbolize. Silent no-op when the image has no symbols.
void repl_fault_trace(int context):
	if (st_state == 0): st_init(cast(int, repl_fault_install))
	char* pcs = cast(char*, malloc(64 * __word_size__))
	int n = st_scan(ctx_esp(context), pcs, 64, 0)
	if (n == 0):
		free(pcs)
		return;
	st_write_cstr(c"stack trace (most recent call first):\n")
	for k in range(n):
		int addr = load_word(pcs + k * __word_size__)
		st_write_cstr(c"  at ")
		int e = st_func_entry(addr)
		if (e != 0): st_write_cstr(cast(char*, st_entry_name(e)))
		else: st_write_hex(addr)
		if (st_line_lookup(addr)):
			st_write_cstr(c" (")
			int fname = st_file_name(st_file_found)
			if (fname != 0):
				st_write_cstr(cast(char*, fname))
				st_write_cstr(c":")
			st_write_dec(st_line_found)
			st_write_cstr(c")")
		st_write_cstr(c"\n")
	free(pcs)


# Fault handler: report the signal, print a stack trace, and long-jump
# back into repl_eval, which rolls the entry back like a compile
# error. Clearing repl_fault_active first means a fault inside this
# handler (or anywhere outside an entry) takes the die-as-before path.
# 1 when the fault window is armed by the calling thread.
int repl_fault_window_mine():
	return repl_fault_active && (repl_fault_tid == repl_gettid())


# arm64 fault recovery resumes here (from rt_sigreturn, not a call): the
# W stack pointer is the one repl_eval's repl_setjmp saved.
void repl_fault_resumed():
	repl_longjmp(repl_fault_jump_buffer, 1)


void repl_fault(int sig, int context):
	# A thread an entry started faulted: repl_eval's checkpoint lives on
	# the main thread's stack, so there is nothing to return to. wdbg
	# evaluates on whichever debuggee thread stopped, so a fault inside
	# that thread's own evaluation recovers like one on the main thread.
	if (repl_threads_enabled && (repl_gettid() != getpid()) && (repl_fault_window_mine() == 0)):
		dbg_fault_banner(c"runtime fault in a thread started by an entry: ", sig, context)
		println(c"the session cannot recover from a fault on another thread; exiting")
		repl_fault_restore_default(sig)
		return;
	if (repl_fault_window_mine() == 0):
		repl_fault_restore_default(sig)
		return;
	repl_fault_active = 0
	if (repl_threads_enabled):
		# A thread this entry started may still use the entry's frame
		# (safe_thread_fork_join lends its caller's storage), which the
		# long jump abandons: the session cannot continue soundly.
		if (repl_new_threads()):
			dbg_fault_banner(c"runtime fault: ", sig, context)
			println(c"a thread this entry started is still running and may use the entry's stack; the session cannot recover; exiting")
			repl_fault_restore_default(sig)
			return;
		# Older threads may run code this entry defined: keep it.
		repl_keep_code = repl_other_threads() > 0
	if (repl_fault_hook != 0): (cast(__repl_fault_hook_callback*, repl_fault_hook))(sig, context)
	else:
		dbg_fault_banner(c"runtime fault: ", sig, context)
		repl_fault_trace(context)
		println(c"entry rolled back")
	# arm64: return through sigreturn into repl_fault_resumed on the
	# checkpoint's W stack (repl/jit_arm64.w explains why)
	if (repl_jit_fault_resume(context, cast(int, repl_fault_resumed), load_word(cast(char*, repl_fault_jump_buffer) + __word_size__))): return;
	repl_longjmp(repl_fault_jump_buffer, 1)


void repl_fault_entry(int sig):
	repl_fault(sig, &sig + 4)


# Install the fault handlers once at startup. On x86 the kernel calls
# the 1-argument entry wrapper; on x64 the thunks call the 2-argument
# handler directly. SA_NODEFER (0x40000000) on every one: recovery
# long-jumps out of the handler without sigreturn.
void repl_fault_install_handlers():
	int handler = cast(int, repl_fault_entry)
	if (__word_size__ == 8): handler = cast(int, repl_fault)
	int flags = 1073741824 | repl_fault_flags
	repl_fault_install(4, handler, flags) /* SIGILL */
	int bus = 7
	if (sigcontext_darwin): bus = 10
	repl_fault_install(bus, handler, flags) /* SIGBUS */
	repl_fault_install(8, handler, flags) /* SIGFPE */
	repl_fault_install(11, handler, flags) /* SIGSEGV */
	# arm64: a 'debugger' statement (brk) rolls the entry back too, until
	# wdbg's breakpoint machinery runs there
	if (__target_isa__ == 1): repl_fault_install(5, handler, flags) /* SIGTRAP */


# ---------------------------------------------------------------------------
# Nested evaluation. A 'debugger' statement inside an executing entry
# traps into a command loop (wdbg's), and expressions evaluated there run
# through repl_eval again while the outer repl_eval is still in flight.
# Everything the outer call still needs after it resumes -- its rollback
# checkpoint, its fault window (the jump buffer contents and the active
# flag) and its pending echo type -- lives in globals a nested call would
# clobber, so repl_eval saves them on entry and restores them on every
# exit. The same applies to wdbg evaluating a breakpoint hit inside code
# an earlier eval is already executing.

int repl_nest_size():
	return (4 + jmp_buf_words) * __word_size__


char* repl_nest_save():
	char* s = cast(char*, malloc(repl_nest_size()))
	# The outer checkpoint stays put; the nested call checkpoints into its own
	save_word(s + 0 * __word_size__, cast(int, repl_saved))
	repl_saved = new repl_state
	save_word(s + 1 * __word_size__, repl_fault_active)
	save_word(s + 2 * __word_size__, repl_result_type)
	save_word(s + 3 * __word_size__, repl_entry_file)
	for i in range(jmp_buf_words):
		save_word(s + (4 + i) * __word_size__, load_word(cast(char*, repl_fault_jump_buffer) + i * __word_size__))
	return s


void repl_nest_restore(char* s):
	free(repl_saved)
	repl_saved = cast(repl_state*, load_word(s + 0 * __word_size__))
	repl_fault_active = load_word(s + 1 * __word_size__)
	repl_result_type = load_word(s + 2 * __word_size__)
	repl_entry_file = load_word(s + 3 * __word_size__)
	for i in range(jmp_buf_words):
		save_word(cast(char*, repl_fault_jump_buffer) + i * __word_size__, load_word(s + (4 + i) * __word_size__))
	free(s)


# ---------------------------------------------------------------------------
# Rendering struct echoes.

# Render a struct value as JSON for echoing (D3), reusing the compiler's
# to_json codec (grammar/json_builtin.w, structures/json_codec.w) instead
# of re-deriving the supported-field-type rules here. json_codec_descriptor
# can call error() for a field type the codec does not support (a float
# field, say); that longjmps back to the checkpoint just below through the
# same repl_setjmp hook repl_compile_entry uses, so a struct the codec
# can't encode falls back to a plain address instead of corrupting
# anything (the entry that produced the value already ran and persisted
# by the time this is called). Returns a malloc'd string, or 0 when the
# codec could not encode this type.
char* repl_echo_json(int type, int value):
	int saved_codepos = codepos
	char* saved_filename = filename
	int saved_line = line_number
	filename = c"<repl echo>"
	line_number = 0
	repl_recovery = 1
	if (repl_setjmp(repl_jump_buffer)):
		repl_recovery = 0
		codepos = saved_codepos
		be_cmp_note_reset()
		be_imm_note_reset()
		ers_reset()
		filename = saved_filename
		line_number = saved_line
		repl_jit_commit()
		return 0
	# The descriptor is emitted into the code buffer
	repl_jit_open()
	int desc = json_codec_descriptor(type)
	repl_jit_commit()
	json_value* encoded = __w_json_encode(desc, cast(char*, value))
	repl_recovery = 0
	filename = saved_filename
	line_number = saved_line
	return json_stringify(encoded)


# ---------------------------------------------------------------------------
# Staging directory (D6): one per session, so concurrent REPL processes
# never collide and every staged entry file has a single well-known home.

# The staging globals (repl_staging_dir, repl_staged_count,
# repl_staged_path) are declared with the session globals near the top.


# Path for staged entry n inside the session's staging directory
# ("<dir>/entry_<n>.w"). Shared by entry creation and session cleanup so
# the naming rule lives in one place.
char* repl_entry_path(char* dir, int n):
	return cstr(f"{dir}/entry_{n}.w")


# Remove every staged entry file this session created, then the staging
# directory itself. Only safe once the session is ending (:quit/EOF):
# generic instantiation re-parses recorded (file, offset) spans from
# these files, so they must survive until then.
void repl_remove_staging(char* dir, int file_count):
	for i in range(file_count):
		char* path = repl_entry_path(dir, i)
		unlink(path)
		free(path)
	rmdir(dir)


# ---------------------------------------------------------------------------
# Session lifecycle.

# The eval engine's own state: the recovery jump buffers error() and the
# fault handlers long-jump through, and the per-session staging directory
# entries compile from. repl_init() calls this as part of the full
# session setup; an embedder that already owns its code buffer and signal
# handlers (wdbg) calls just this before its first repl_eval().
void repl_engine_init():
	if (repl_jump_buffer == 0): repl_jump_buffer = cast(int, malloc(jmp_buf_words * __word_size__))
	repl_error_jump = cast(int, repl_longjmp)
	if (repl_fault_jump_buffer == 0): repl_fault_jump_buffer = cast(int, malloc(jmp_buf_words * __word_size__))


# Create the session's staging directory on first use, so a session that
# never evaluates anything (a wdbg run without a p/repl command, say)
# leaves nothing in /tmp. Every entry gets its own staging file inside
# the one per-session directory; it is pid-tagged so two REPL processes
# running concurrently (e.g. repl_test and repl_test_x64 under a
# parallel test runner) never collide.
void repl_stage_init():
	if (repl_staging_dir != 0): return;
	repl_staging_dir = cstr(f"/tmp/w_repl_{getpid()}")
	mkdir(repl_staging_dir, 511)


# AST front-end modes for the in-process compilers (repl.w's main and
# wdbg_main), from the same flags the compiler driver takes and through the
# driver's own link_option, so --ast-emit-retained implies --ast-retain and
# full-expression mode exactly as it does for a compile. As in link_impl
# (P1.4, S2.5), the AST front end with retained emission is the default
# (so --ast-retain and --ast-emit-retained change nothing) and --streaming
# opts out of all three; with --streaming, --ast-expressions is the grouped
# scalar mode and an AST-only flag is the driver's streaming_conflict_error.
# Call after args_init and before the first compile.
# Returns 1 when the flag was given (and applied).
int repl_ast_option(char* name):
	if (args_has_bool_flag(name) == 0): return 0
	char* spelled = cstr(f"--{name}")
	link_option(spelled, 1)
	free(spelled)
	return 1


void repl_ast_options():
	if (args_has_bool_flag(c"safe")):
		target_option_error(c"--safe is not supported by in-process REPL or debugger sessions")
	ast_expressions_mode = 2
	# S2.5: the retained forest and emission from it are the default too.
	ast_retain_mode = 1
	ast_emit_retained_mode = 1
	# Semantic records for every declaration, as a compile keeps them: a
	# later entry may pass checked pointers to an earlier definition, and
	# the checker reads them (#713). Top-level executable items switch them
	# off; the checked-session transcript analyzes those instead.
	retained_semantic_mode = 1
	int streaming = args_has_bool_flag(c"streaming")
	if (streaming):
		ast_expressions_mode = 0
		ast_retain_mode = 0
		ast_emit_retained_mode = 0
		retained_semantic_mode = 0
	repl_ast_option(c"ast-expressions")
	repl_semantic_mode = retained_semantic_mode
	char* ast_only_flag = 0
	if (repl_ast_option(c"ast-full-expressions")): ast_only_flag = c"--ast-full-expressions"
	if (repl_ast_option(c"ast-retain")): ast_only_flag = c"--ast-retain"
	if (repl_ast_option(c"ast-required")): ast_only_flag = c"--ast-required"
	if (repl_ast_option(c"ast-emit-retained")): ast_only_flag = c"--ast-emit-retained"
	if (streaming && (ast_only_flag != 0)): streaming_conflict_error(ast_only_flag)
	repl_semantic_mode = retained_semantic_mode


# Embedder parameters (repl/embed.w), read by repl_inprocess_setup; all
# 0 for the REPL and wdbg. repl_buffer_size: the JIT buffer's size in
# bytes, reserved with MAP_NORESERVE (0: the fixed 8 MB). Nonzero
# repl_provenance_off leaves the session allocator's provenance tracking
# off (it costs ~5x on allocation-heavy code; checked boundaries need it).
int repl_buffer_size
int repl_provenance_off


# Initialize the session: the compiler configured for in-process
# compilation, the executable buffer the compiled entries run from, the
# recovery jump buffers and fault handlers, the runtime stubs and
# preloaded library modules, and the per-session staging directory.
# The in-process compile-and-run model shared with wdbg (wdbg_main):
# native word size, basic types, the executable buffer compiled code
# runs from, the shared eval engine (repl_engine_init: recoverable
# compile errors, staging directory) and the runtime support modules.
void repl_inprocess_setup():
	# Checked pointers are admitted: every entry, loaded file and debuggee
	# runs the ordinary checker before it executes (#713).
	type_safe_entrypoint = 1
	safe_function_end_hook = cast(int, safe_session_end_hook)
	if (safe_mode): target_option_error(c"--safe is not supported by in-process REPL or debugger sessions")
	verbosity = -1
	# The in-process model runs compiled code directly, so the target
	# architecture is the one this binary was compiled for.
	word_size = __word_size__
	word_size_log2 = 2
	if (word_size == 8): word_size_log2 = 3
	# arm64 (docs/projects/scripting.md Phase A): the A64 emitter
	repl_jit_configure()
	push_basic_types()
	pointer_indirection = 0
	last_identifier = cast(char*, malloc(8000))
	last_global_declaration = cast(char*, malloc(8000))

	# code_offset makes every embedded address point into this mapping,
	# so no relocation is needed. x64 address slots are RIP-relative,
	# but its rel32 prototype chains still store 32-bit virtual addresses:
	# keep the x64 JIT arena (and its data) in the low 2GB with MAP_32BIT.
	# The A64 hooks use native addresses on macOS and low hints on Linux.
	int buffer_size = 8388608
	int mmap_flags = 34 /* PRIVATE|ANONYMOUS */
	if (word_size == 8): mmap_flags = 34 + 64
	if (repl_buffer_size > 0):
		buffer_size = repl_buffer_size
		mmap_flags = mmap_flags + 16384 /* MAP_NORESERVE */
	# The target hook supplies MAP_JIT or fixed low hints on A64.
	int buffer = repl_jit_map_code(buffer_size, mmap_flags)
	asserts(c"mmap of code buffer failed", (buffer > 0) | (buffer < -4095))
	code = buffer + 0
	code_size = buffer_size
	code_size = repl_jit_data_init(buffer, buffer_size)
	code_fixed = 1
	code_fixed_error_hook = cast(int, error)
	codepos = 0
	be_cmp_note_reset()
	be_imm_note_reset()
	ers_reset()
	code_offset = buffer
	repl_engine_init()
	repl_jit_open()

	# Runtime support: syscall stubs first, then the container runtime,
	# exactly like link_impl: built-in list/map/set lower to
	# __w_list_*/__w_hash_* helper calls, so the first 'new list[T]' dies
	# in sym_get_value (with a misleading message naming the lookahead
	# token) unless the helpers are preloaded here too. This runs once at
	# startup, before any entry's repl_setjmp checkpoint exists, so
	# per-entry rollback in repl_compile_entry never touches it.
	if (__target_isa__ == 1): define_asm_functions_arm64()
	elif (word_size == 8): define_asm_functions_x64()
	else: define_asm_functions()
	import_module(c"structures.hash_table")
	import_module(c"structures.w_list")
	# A later entry may introduce an attested foreign boundary. Track the
	# session allocator from its first allocation so existing owners can
	# cross that boundary too. The compiler's host allocator stays separate.
	int provenance = sym_address(c"malloc_provenance_enabled")
	asserts(c"session allocation provenance missing", provenance != 0)
	if (repl_provenance_off == 0): save_i(data + provenance - data_offset, 1, word_size)
	# The auto-imported runtime closure is audited, as in link_impl.
	safe_trust_sources(0)
	repl_jit_commit()


void repl_init():
	repl_inprocess_setup()
	# Recoverable runtime faults: a fault inside an executing entry
	# long-jumps back into repl_eval. repl_fault_active gates the
	# handlers, so faults anywhere else still kill the process as before.
	repl_fault_install_handlers()
	# import_module (not compile_save) registers the library modules, so
	# a loaded file importing lib.lib is not compiled a second time.
	repl_jit_open()
	import_module(c"lib.lib")
	import_module(c"lib.assert")
	repl_jit_commit()


# Every file compiled through repl_load_file, using the same absolute
# spelling as compile_input_file records in declaration metadata: the user's own
# code, which repl_session_function counts as session-defined alongside
# the staged prompt entries. Never shrinks (":reset" rolls the symbols
# back, so a stale path simply matches nothing).
list[char*] repl_loaded_files


void repl_note_loaded_file(char* path):
	if (repl_loaded_files == 0): repl_loaded_files = new list[char*]
	char* absolute = strclone(path)
	path_normalize_sep(absolute)
	if (path_is_absolute(absolute) == 0):
		char* cwd = cast(char*, malloc(4096))
		getcwd(cwd, 4096)
		path_normalize_sep(cwd)
		char* prefix = strjoin(cwd, c"/")
		char* joined = strjoin(prefix, absolute)
		free(prefix)
		free(cwd)
		free(absolute)
		absolute = joined
	repl_loaded_files.push(absolute)


# Table offset of name's newest symbol when it is a function the user
# defined in this session -- at the prompt, or in a file run with
# "repl file.w"/":load" -- else -1. Library code (the preloaded stdlib,
# lib/shell_commands.w, anything a file imports) never counts, so shell
# mode's "your function first" rule (repl.w) cannot turn a typed "exit"
# or "open" into a raw library call.
int repl_session_function(char* name):
	int t = sym_lookup(name)
	if (t < 0): return -1
	if ((table[t + 1] != 'D') || (sym_symtype(name) != 2)): return -1
	int file_index = sym_decl_file_index(t)
	if (file_index < 0): return -1
	char* file = debug_file_name(file_index)
	if (file == 0): return -1
	if (repl_staging_dir != 0):
		if (starts_with(file, repl_staging_dir)):
			return t
	if (repl_loaded_files != 0):
		int i = 0
		while (i < repl_loaded_files.length):
			if (strcmp(file, repl_loaded_files[i]) == 0):
				return t
			i = i + 1
	return -1


# Finish an in-process compile of a whole file (repl_load_file, wdbg's
# debuggee): queued generic instantiations and on-demand runtimes (trusted
# like the auto-imported runtime), then the same analysis a compile runs
# before publishing (#713). A loaded file never executes before its
# checked code is accepted, and it may not retarget existing callers under
# a different checked contract.
void repl_finish_load(int first_node):
	generic_finish_instantiations()
	int runtime_sources = 0
	if (retained_sources != 0): runtime_sources = retained_sources.length
	finish_on_demand_imports()
	safe_trust_sources(runtime_sources)
	if (safe_check_requested()):
		safe_session_token = token
		safe_session_capture_check(first_node)
		safe_session_contract_check(first_node)
		safe_session_invalidate()
		safe_check_finish()
		safe_session_token = 0


type __target_main_callback = fn(int, char**) -> int


# Compile a source file into the session buffer and resolve the deferred
# runtimes it may have used (print builtin, f-strings, json codec, var):
# the call sites go through backpatch chains until the modules are
# imported. When run_main is nonzero its main() runs, shifted so the
# target sees itself as argv[0]; main must be 'D'efined, because an
# undefined prototype's address slot holds its backpatch chain, not an
# entry point. Returns 1 when main ran, 0 otherwise. Afterwards every
# function and global from the file is live for later entries.
int repl_load_file(char* path, int run_main, int argc, int argv):
	repl_note_loaded_file(path)
	# Late binding (#114): register the file's call sites too, so
	# redefining one of its functions at the prompt retargets the file's
	# own callers (the python -i workflow). A compile error here exits
	# the process (no entry checkpoint exists yet), so no rollback pairing
	# is needed.
	repl_call_site_hook = cast(int, repl_register_call_site)
	int first_node = retained_node_count()
	int first_import = imported_count
	repl_jit_open()
	compile_input_file(path)
	repl_thread_runtime_check(first_import)
	repl_finish_load(first_node)
	repl_call_site_hook = 0
	repl_jit_commit()
	if (run_main == 0): return 0
	int main_symbol = sym_lookup(c"main")
	if (main_symbol >= 0):
		if (table[main_symbol + 1] == 'D'):
			__target_main_callback* target_main = cast(__target_main_callback*, sym_value_at(main_symbol))
			target_main(argc - 1, argv + __word_size__)
			return 1
	return 0


# Stage, compile and run one entry. entry_text is the entry's source
# without a trailing newline (one is appended for the tokenizer). The
# tokenizer reads from a file, so the text is staged in the session's
# staging directory first; the entry then compiles as a fresh anonymous
# function and runs. The fault window covers the entry's execution and
# the echo of its result (echoing can dereference a bad pointer too).
# On a fault the handler long-jumps back here and the entry rolls back
# exactly like a compile error; the staged file is already closed, so
# only the compiler state restores.
type __address_callback = fn() -> int


type __repl_echo_hook_callback = fn(int, int) -> void


# End of one repl_eval: leave the nesting level and give an outer entry its
# pending checked-session state back.
void repl_eval_finish(char* suspended):
	repl_eval_depth = repl_eval_depth - 1
	# Frame locals a debugger stop presented belong to this entry alone.
	safe_session_views_clear()
	if (suspended != 0): safe_session_resume(suspended)


repl_result repl_eval(char* entry_text):
	repl_result r
	r.status = 0
	r.value = 0
	r.echo_type = -1

	# Save the state an enclosing in-flight repl_eval still needs (see
	# repl_nest_save): this call may be running from a 'debugger' stop's
	# command loop in the middle of another entry's execution.
	char* nest = repl_nest_save()
	# A nested entry (a 'debugger' stop inside an executing one) keeps the
	# outer entry's pending checked-session state aside; it may not name or
	# make checked session bindings itself (compiler/safe_session.w).
	char* suspended = 0
	if (repl_eval_depth > 0): suspended = safe_session_suspend()
	repl_eval_depth = repl_eval_depth + 1

	repl_stage_init()
	if (repl_staged_path != 0): free(repl_staged_path)
	repl_staged_path = repl_entry_path(repl_staging_dir, repl_staged_count)
	repl_staged_count = repl_staged_count + 1
	int out = create_file(repl_staged_path, 511)
	asserts(c"could not create entry buffer", out >= 0)
	write(out, entry_text, strlen(entry_text))
	write(out, c"\x0a", 1)
	close(out)

	char* outer_text = repl_entry_text
	repl_entry_text = entry_text
	safe_session_begin(repl_staged_path, entry_text, repl_no_run)
	safe_session_nested = (suspended != 0) || (repl_bind_hook != 0)
	int address = repl_compile_entry(repl_staged_path)
	repl_entry_text = outer_text
	if (address == 0):
		repl_eval_finish(suspended)
		repl_nest_restore(nest)
		return r /* compile error: reported and rolled back already */

	if (repl_no_run):
		repl_discard_late_bind()
		safe_session_discard()
		r.value = 0
		r.echo_type = repl_result_type
		r.status = 1
		repl_eval_finish(suspended)
		repl_nest_restore(nest)
		return r

	if (repl_eval_depth == 1): repl_thread_snapshot_take()
	repl_fault_tid = repl_gettid()
	repl_fault_active = 1
	if (repl_setjmp(repl_fault_jump_buffer)):
		# repl_fault decided whether other threads keep the entry's code
		repl_rollback()
		safe_session_fault()
		repl_keep_code = 0
		r.status = 2
		repl_eval_finish(suspended)
		repl_nest_restore(nest)
		return r
	r.value = (cast(__address_callback*, address))()
	r.echo_type = repl_result_type
	if (repl_echo_hook != 0): (cast(__repl_echo_hook_callback*, repl_echo_hook))(r.value, repl_result_type)
	repl_fault_active = 0
	# Late binding (#114): the entry compiled and ran to completion, so
	# its function definitions are permanent -- rewrite every older call
	# site of each (re)defined name to the new address. A fault above
	# skips this: repl_rollback discarded the queue with the definitions.
	repl_apply_late_bind()
	# Checked sessions: publish the entry's checked state; owners it moved
	# are cleared and owners it replaced are destroyed.
	safe_session_commit()
	r.status = 1
	repl_eval_finish(suspended)
	repl_nest_restore(nest)
	return r


# End the session's checked state (#713): destroy every checked session
# owner still held, newest first, exactly once. Called on :quit, end of
# input, :reset and the other normal session exits; safe while no entry
# is compiling or running.
void repl_session_end():
	# Release any parked background thread first (#878): destroying a
	# checked session owner that holds its WSafeThread handle joins the
	# thread, which would deadlock on a thread still blocked in its stop.
	# Resuming lets it run to completion so the join can reclaim it.
	repl_parked_release()
	safe_session_end()


# End the session: remove the staged entry files and the staging
# directory. Only safe once no more entries will compile -- generic
# instantiation re-parses recorded spans from the staged files. A no-op
# when nothing was ever staged (the directory is created lazily).
void repl_cleanup():
	if (repl_staging_dir == 0): return;
	repl_remove_staging(repl_staging_dir, repl_staged_count)


# ---------------------------------------------------------------------------
# Tab completion (issue #276 P2): candidates for the identifier "prefix",
# sourced from the live compiler symbol table -- the same structure
# print_symbol_table (compiler/symbol_table.w) walks, and the same one
# ":symbols" dumps at the prompt. repl.w wires this exact signature to
# lib/line_edit.w's le_complete_hook, so the library stays free of any
# REPL/compiler knowledge (it just calls hook(prefix, out, capacity)).
#
# Writes up to `capacity` matching names, each strclone'd (the caller --
# line_edit.w -- takes ownership and frees them), into the word-sized
# slots of `out`. Returns how many were written; 0 is a normal "nothing
# matches" result. Between entries the table only ever holds 'D'/'U'
# globals (an entry's own transient locals are truncated again as soon as
# the statement that declared them finishes, see repl_entry_item), so no
# visibility filtering is needed here.
int repl_complete_names(char* prefix, char* out, int capacity):
	int count = 0
	int t = 0
	while ((t <= table_pos - 1) && (count < capacity)):
		char* name = table + t
		int end = t + strlen(name)
		if (starts_with(name, prefix)):
			# Shadowed redefinitions (Python-style rebinding, see
			# repl_declare_global) can leave the same name more than once
			# in the table; only offer it once.
			int dup = 0
			for k in range(count):
				if (strcmp(cast(char*, load_word(out + k * __word_size__)), name) == 0): dup = 1
			if (dup == 0):
				save_word(out + count * __word_size__, cast(int, strclone(name)))
				count = count + 1
		t = next_token(end)
	return count
