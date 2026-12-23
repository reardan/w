/*
Heap allocator entry points: malloc, free and realloc.

This file is a thin dispatcher, not an allocator: it picks one of the
backend modules below and forwards every call to it. The choice is made
once, on the first allocation call, and cached for the rest of the
process:

  - lib/memory_freelist.w -- the default, production free-list
    allocator (fast, minimal memory overhead).
  - lib/memory_debug.w -- a guard-page allocator that trades speed and
    memory for catching heap bugs (overflow, use-after-free, double
    free, and leaks) as close to the point of the bug as possible.
    Freed blocks stay PROT_NONE in a bounded quarantine, then munmap,
    so long-running tools under W_DEBUG_ALLOC do not OOM.

Debug mode is opt-in: set W_DEBUG_ALLOC before
the program starts, or call malloc_force_debug_mode() before the first
allocation of the process. Adding another backend later (say a
bounds-checking allocator tuned for one arch) means adding another
module and another branch below -- callers of malloc/free/realloc never
need to change. The special value 'valgrind' uses pooled storage with
Memcheck annotations (Linux x86/x64); launch with bin/wgrind. Other
values retain native guard pages, now with prefix canaries as well.

This file is part of the container runtime (structures/hash_table.w,
structures/w_list.w) that the compiler auto-imports into every program,
so it must not pull in lib.lib: lib.lib defines _main, and a handful of
minimal fixtures (e.g. tests/hello.w) define their own _main to bypass
the standard runtime entirely, which would conflict. That's why the
W_DEBUG_ALLOC check below reads /proc/self/environ directly through
lib.linux's raw open/read/close instead of going through lib.env (which
needs lib.lib's environ_ptr, set by lib.lib's own _main). /proc doesn't
exist on win64/wasm/arm64_darwin, so auto-detection there is a no-op;
malloc_force_debug_mode() still works everywhere.
*/
# Forward declarations so cyclic imports (memory_debug.w pulls in
# lib.stack_trace for its fatal-error path, which imports lib.memory
# back here; the import registry dedupes the cycle, so without these
# the detour would see calls to free()/realloc() before this file's own
# definitions below are parsed) still resolve. Mirrors lib/lib.w's
# forward declaration of malloc for the same reason.
void* malloc(int size);
int free(void* mem_address);
char* realloc(void* old, int oldlen, int newlen);
void malloc_init_mode();

import lib.linux
import lib.memory_freelist
import lib.memory_debug
import lib.memory_provenance


int malloc_mode_determined /* 0 until the first malloc/free/realloc call, or malloc_force_debug_mode() */
int malloc_debug_mode      /* 0 = freelist backend, 1 = debug backend */


# Force debug-mode allocation regardless of W_DEBUG_ALLOC. Must be
# called before the first malloc/free/realloc of the process -- the
# backend choice is fixed on first use and never revisited.
void malloc_force_debug_mode():
	# Honor an explicitly requested Memcheck backend before forcing
	# debug allocation (also used by W_TEST_LEAKS).
	malloc_init_mode()
	malloc_debug_mode = 1


# In-process hosts (repl/frontend.w, debugger/wdbg.w) call this before
# they allocate: the code they compile and run links its own copy of this
# file, so W_DEBUG_ALLOC then selects that session allocator's backend
# while the compiler hosting the session keeps the free list. Its guard
# pages would otherwise cover every allocation the compiler retains and
# exhaust vm.max_map_count long before the session's own blocks do.
# Returns 1 when the host's backend is the free list, 0 when an earlier
# allocation (or malloc_force_debug_mode) already fixed debug mode.
int malloc_host_freelist_mode():
	if (malloc_mode_determined): return malloc_debug_mode == 0
	malloc_mode_determined = 1
	malloc_debug_mode = 0
	return 1


# Best-effort W_DEBUG_ALLOC check: 1 for native guards, 2 for the exact
# value 'valgrind', 0 when absent. Reads /proc/self/environ directly (see
# the file header for why) using the freelist backend's own allocator
# for the scratch buffer, never the dispatcher, to keep this out of the
# mode-selection path it is itself deciding.
int malloc_debug_env_check():
	int fd = open(c"/proc/self/environ", 0, 0)
	if (fd < 0): return 0
	int cap = 65536
	char* buf = cast(char*, freelist_malloc(cap))
	int n = read(fd, buf, cap - 1)
	close(fd)
	if (n <= 0):
		freelist_free(buf)
		return 0
	char* needle = c"W_DEBUG_ALLOC="
	int needle_len = 14
	int i = 0
	int found = 0
	while ((i < n) && (found == 0)):
		if (i + needle_len <= n):
			int matches = 1
			for j in range(needle_len):
				if (buf[i + j] != needle[j]): matches = 0
			if (matches):
				found = 1
				char* mode = c"valgrind"
				if (i + needle_len + 8 < n):
					int same = 1
					for k in range(8):
						if (buf[i + needle_len + k] != mode[k]): same = 0
					if (same && (buf[i + needle_len + 8] == 0)): found = 2
		while ((i < n) && (buf[i] != 0)): i = i + 1
		i = i + 1
	freelist_free(buf)
	return found


void malloc_init_mode():
	if (malloc_mode_determined == 0):
		malloc_mode_determined = 1
		int mode = malloc_debug_env_check()
		if (mode): malloc_debug_mode = 1
		if (mode == 2):
			if (vg_init() == 0):
				st_write_cstr(c"memory_debug: valgrind mode requires Valgrind on x86/x64\x0a")
				exit(1)


# Thread hooks (lib/thread_heap.w, docs/projects/thread_local.md
# "Allocator"): 0 until lib/thread.w's first thread_spawn installs
# per-thread heaps, so a program that never spawns pays one null check
# per call. The hooks route the main thread back to the *_backend
# functions below. Hooks retain word-sized storage; each call explicitly
# recovers its function-pointer type before invoking the backend.
int malloc_hook_malloc
int malloc_hook_free
int malloc_hook_realloc


# Main thread only, before any second thread exists (the stores are
# plain).
void malloc_hook_set(int m, int f, int r):
	malloc_hook_malloc = m
	malloc_hook_free = f
	malloc_hook_realloc = r


void* malloc_backend(int size):
	malloc_init_mode()
	if (malloc_debug_mode): return debug_malloc(size)
	return freelist_malloc(size)


int malloc_backend_free(void* mem_address):
	malloc_init_mode()
	if (malloc_debug_mode): return debug_free(mem_address)
	return freelist_free(mem_address)


char* malloc_backend_realloc(void* old, int oldlen, int newlen):
	malloc_init_mode()
	if (malloc_debug_mode): return debug_realloc(old, oldlen, newlen)
	return freelist_realloc(old, oldlen, newlen)


# Sizes no allocation can satisfy (issue #530): negative, or so close to
# the word's maximum that rounding up and adding a block header would
# wrap. malloc(0) stays a valid 1-byte request.
int malloc_size_invalid(int size):
	int word_max = ~(1 << (__word_size__ * 8 - 1))
	return (size < 0) || (size > word_max - 131072)


# Reported like heap exhaustion (lib/memory_freelist.w
# malloc_oom_notice): a one-line notice on stderr, then null, which
# 'new' and the container runtime turn into an out-of-memory trap
# (structures/w_list.w __w_oom_trap).
void* malloc_reject_size(int size):
	st_write_cstr(c"malloc: invalid allocation size ")
	if (size >= 0): st_write_dec(size)
	else if (0 - size > 0):
		st_write_cstr(c"-")
		st_write_dec(0 - size)
	else: st_write_hex(size)
	st_write_cstr(c"\x0a")
	return cast(void*, 0)


type __malloc_hook_malloc_callback = fn(int) -> void*


void* malloc(int size):
	if (malloc_size_invalid(size)): return malloc_reject_size(size)
	void* result
	if (malloc_hook_malloc != 0): result = cast(void*, (cast(__malloc_hook_malloc_callback*, malloc_hook_malloc))(size))
	else: result = malloc_backend(size)
	if (malloc_provenance_enabled): malloc_provenance_record(result, size)
	return result


type __malloc_hook_free_callback = fn(void*) -> int


int free(void* mem_address):
	if (malloc_provenance_enabled): malloc_provenance_forget(mem_address)
	if (malloc_hook_free != 0): return (cast(__malloc_hook_free_callback*, malloc_hook_free))(mem_address)
	return malloc_backend_free(mem_address)


# An invalid newlen returns null and leaves old allocated, like a
# failed growth.
type __malloc_hook_realloc_callback = fn(void*, int, int) -> char*


char* realloc(void* old, int oldlen, int newlen):
	if (malloc_size_invalid(newlen)): return cast(char*, malloc_reject_size(newlen))
	int provenance_size = -1
	if (malloc_provenance_enabled):
		provenance_size = malloc_provenance_size(old)
		malloc_provenance_forget(old)
	char* result
	if (malloc_hook_realloc != 0): result = cast(char*, (cast(__malloc_hook_realloc_callback*, malloc_hook_realloc))(old, oldlen, newlen))
	else: result = malloc_backend_realloc(old, oldlen, newlen)
	if (malloc_provenance_enabled):
		if (result != 0): malloc_provenance_record(result, newlen)
		else if (provenance_size >= 0): malloc_provenance_record(old, provenance_size)
	return result
