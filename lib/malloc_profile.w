# Peak-live heap attribution by call site, through lib/memory.w's
# allocation hooks (docs/projects/compiler_performance.md, "Where the
# memory goes").
#
#	malloc_profile_start(depth)      once, early, on the main thread
#	...the program runs...
#	malloc_profile_report(fd, rows)  the table, largest site first
#
# From malloc_profile_start on, every malloc, realloc and free is
# recorded against its site: the chain of up to `depth` callers of
# malloc (return addresses, read off the frame-pointer chain, so a W
# binary built by a compiler that emits frame pointers; lib/stack_trace.w
# names them from the binary's own symbols and line table). The report
# lists what each site held when the heap was at its largest, not what
# it allocated in total: a site that allocates and frees a gigabyte in
# small pieces does not appear, and one that keeps everything does.
# Bytes are heap footprint: the payload rounded up to 8 plus the
# free-list allocator's two-word header.
#
# The peak is sampled, not tracked per call: the per-site figures are
# copied whenever the live total has grown about 0.4% past the previous
# copy, and once more by the report when the heap is at its largest
# then, which is the usual case for a compiler and makes the table
# exact.
#
# A pooled allocator hides its users behind the few sites that grow the
# pool. Such an allocator calls malloc_profile_sub(bytes, skip) from its
# allocation function when malloc_profile_on is set, and the report
# adds a second table of those sub-allocations by site (cumulative: a
# pool that rewinds is counted for everything it ever handed out).
#
# The tables live in pages mapped directly, so they neither recurse
# into the allocator nor appear in the profile. Main thread only: the
# first thread_spawn installs lib/thread_heap.w's hooks over these.
# Linux x86/x64.
import lib.lib
import lib.memory
import lib.stack_trace

const int malloc_profile_max_depth = 8
# One site: its chain's hash, malloc_profile_max_depth return addresses
# (0 past the chain's end), then the counters below.
const int malloc_profile_site_words = 16
const int malloc_profile_live_bytes_at = 9
const int malloc_profile_live_blocks_at = 10
const int malloc_profile_peak_bytes_at = 11
const int malloc_profile_peak_blocks_at = 12
const int malloc_profile_sub_bytes_at = 13
const int malloc_profile_sub_count_at = 14
const int malloc_profile_listed_at = 15

int malloc_profile_on
int malloc_profile_depth
int* malloc_profile_sites
int malloc_profile_site_count
int malloc_profile_site_room
# Open addressing over the sites: a site's number plus one, 0 = empty.
int* malloc_profile_index
int malloc_profile_index_room
# Live blocks, three words per slot: the pointer (0 = empty, 1 = a
# removed entry), its footprint and its site.
int* malloc_profile_blocks
int malloc_profile_block_room
int malloc_profile_block_used
int malloc_profile_block_live
int malloc_profile_live_bytes
# The live total and block count at the last copy of the per-site figures.
int malloc_profile_peak_bytes
int malloc_profile_peak_blocks
int malloc_profile_sub_bytes
int* malloc_profile_chain
char* malloc_profile_jmp


int* malloc_profile_map(int words):
	int address = mmap(0, words * __word_size__, 3, 34)
	if ((address < 0) && (address > -4096)):
		st_write_cstr(c"malloc_profile: cannot map its tables\x0a")
		exit(1)
	return cast(int*, address)


void malloc_profile_unmap(int* table, int words):
	munmap(cast(int, table), words * __word_size__)


# Fills malloc_profile_chain with the return addresses of the callers of
# this function's caller, leaving out the first `skip` of them, and
# returns the chain's hash. The walk trusts the frame-pointer chain
# (exact on a W image, lib/stack_trace.w) and stops at a zero or
# non-increasing frame.
int malloc_profile_capture(int skip):
	repl_setjmp(malloc_profile_jmp)
	int* saved = cast(int*, malloc_profile_jmp)
	int fp = saved[2]
	int* chain = malloc_profile_chain
	int depth = malloc_profile_depth
	int hash = 0
	int k = 0
	# This function's own return address is the first on the chain.
	int left = skip + 1
	while ((k < depth) && (fp != 0)):
		int* frame = cast(int*, fp)
		int next = frame[0]
		if (left > 0): left = left - 1
		else:
			int address = frame[1]
			chain[k] = address
			hash = ((hash << 5) - hash) ^ address ^ (hash >> 19)
			k = k + 1
		if (next <= fp): fp = 0
		else: fp = next
	while (k < malloc_profile_max_depth):
		chain[k] = 0
		k = k + 1
	return hash


void malloc_profile_index_rebuild():
	if (malloc_profile_index != 0): malloc_profile_unmap(malloc_profile_index, malloc_profile_index_room)
	malloc_profile_index_room = malloc_profile_site_room * 2
	malloc_profile_index = malloc_profile_map(malloc_profile_index_room)
	int mask = malloc_profile_index_room - 1
	for i in range(malloc_profile_site_count):
		int slot = malloc_profile_sites[i * malloc_profile_site_words] & mask
		while (malloc_profile_index[slot] != 0): slot = (slot + 1) & mask
		malloc_profile_index[slot] = i + 1


void malloc_profile_sites_grow():
	int room = malloc_profile_site_room * 2
	int* grown = malloc_profile_map(room * malloc_profile_site_words)
	int words = malloc_profile_site_count * malloc_profile_site_words
	for i in range(words): grown[i] = malloc_profile_sites[i]
	malloc_profile_unmap(malloc_profile_sites, malloc_profile_site_room * malloc_profile_site_words)
	malloc_profile_sites = grown
	malloc_profile_site_room = room
	malloc_profile_index_rebuild()


# The number of the site whose chain malloc_profile_chain holds (hash is
# malloc_profile_capture's result), added when it is new.
int malloc_profile_site(int hash):
	int* chain = malloc_profile_chain
	int mask = malloc_profile_index_room - 1
	int slot = hash & mask
	while (malloc_profile_index[slot] != 0):
		int number = malloc_profile_index[slot] - 1
		int* site = &malloc_profile_sites[number * malloc_profile_site_words]
		if (site[0] == hash):
			int same = 1
			for k in range(malloc_profile_max_depth):
				if (site[1 + k] != chain[k]): same = 0
			if (same): return number
		slot = (slot + 1) & mask
	if (malloc_profile_site_count == malloc_profile_site_room):
		malloc_profile_sites_grow()
		mask = malloc_profile_index_room - 1
		slot = hash & mask
		while (malloc_profile_index[slot] != 0): slot = (slot + 1) & mask
	int fresh = malloc_profile_site_count
	int* record = &malloc_profile_sites[fresh * malloc_profile_site_words]
	record[0] = hash
	for k in range(malloc_profile_max_depth): record[1 + k] = chain[k]
	malloc_profile_site_count = fresh + 1
	malloc_profile_index[slot] = fresh + 1
	return fresh


int malloc_profile_block_slot(int* blocks, int room, int pointer):
	int mask = room - 1
	int slot = ((pointer >> 3) ^ (pointer >> 19)) & mask
	while ((blocks[slot * 3] != 0) && (blocks[slot * 3] != pointer)): slot = (slot + 1) & mask
	return slot


void malloc_profile_blocks_grow():
	int room = malloc_profile_block_room
	# Removed entries are dropped by the rebuild; double only when the
	# live blocks alone fill a quarter of the table.
	if (malloc_profile_block_live * 4 >= room): room = room * 2
	int* grown = malloc_profile_map(room * 3)
	for i in range(malloc_profile_block_room):
		int pointer = malloc_profile_blocks[i * 3]
		if ((pointer != 0) && (pointer != 1)):
			int slot = malloc_profile_block_slot(grown, room, pointer)
			grown[slot * 3] = pointer
			grown[slot * 3 + 1] = malloc_profile_blocks[i * 3 + 1]
			grown[slot * 3 + 2] = malloc_profile_blocks[i * 3 + 2]
	malloc_profile_unmap(malloc_profile_blocks, malloc_profile_block_room * 3)
	malloc_profile_blocks = grown
	malloc_profile_block_room = room
	malloc_profile_block_used = malloc_profile_block_live


# Copy every site's live figures: the heap is at its largest so far.
void malloc_profile_snapshot():
	malloc_profile_peak_bytes = malloc_profile_live_bytes
	malloc_profile_peak_blocks = malloc_profile_block_live
	int* site = malloc_profile_sites
	for i in range(malloc_profile_site_count):
		site[malloc_profile_peak_bytes_at] = site[malloc_profile_live_bytes_at]
		site[malloc_profile_peak_blocks_at] = site[malloc_profile_live_blocks_at]
		site = &site[malloc_profile_site_words]


int malloc_profile_footprint(int size):
	if (size < 1): size = 1
	return ((size + 7) & (0 - 8)) + 2 * __word_size__


void malloc_profile_added(int pointer, int size, int site_number):
	if (pointer == 0): return
	if (malloc_profile_block_used * 2 >= malloc_profile_block_room): malloc_profile_blocks_grow()
	int bytes = malloc_profile_footprint(size)
	int* blocks = malloc_profile_blocks
	int slot = malloc_profile_block_slot(blocks, malloc_profile_block_room, pointer)
	if (blocks[slot * 3] == 0): malloc_profile_block_used = malloc_profile_block_used + 1
	blocks[slot * 3] = pointer
	blocks[slot * 3 + 1] = bytes
	blocks[slot * 3 + 2] = site_number
	malloc_profile_block_live = malloc_profile_block_live + 1
	int* site = &malloc_profile_sites[site_number * malloc_profile_site_words]
	site[malloc_profile_live_bytes_at] = site[malloc_profile_live_bytes_at] + bytes
	site[malloc_profile_live_blocks_at] = site[malloc_profile_live_blocks_at] + 1
	int live = malloc_profile_live_bytes + bytes
	malloc_profile_live_bytes = live
	int peak = malloc_profile_peak_bytes
	if (live > peak + (peak >> 8) + 4096): malloc_profile_snapshot()


# A block from before malloc_profile_start is not in the table and is
# ignored.
void malloc_profile_removed(int pointer):
	if (pointer == 0): return
	int* blocks = malloc_profile_blocks
	int slot = malloc_profile_block_slot(blocks, malloc_profile_block_room, pointer)
	if (blocks[slot * 3] != pointer): return
	int bytes = blocks[slot * 3 + 1]
	int* site = &malloc_profile_sites[blocks[slot * 3 + 2] * malloc_profile_site_words]
	blocks[slot * 3] = 1
	malloc_profile_block_live = malloc_profile_block_live - 1
	site[malloc_profile_live_bytes_at] = site[malloc_profile_live_bytes_at] - bytes
	site[malloc_profile_live_blocks_at] = site[malloc_profile_live_blocks_at] - 1
	malloc_profile_live_bytes = malloc_profile_live_bytes - bytes


# The hooks. Each is entered from lib/memory.w's malloc, free or realloc,
# so the chain leaves out that one caller.
void* malloc_profile_malloc(int size):
	void* result = malloc_backend(size)
	malloc_profile_added(cast(int, result), size, malloc_profile_site(malloc_profile_capture(1)))
	return result


int malloc_profile_free(void* pointer):
	malloc_profile_removed(cast(int, pointer))
	return malloc_backend_free(pointer)


char* malloc_profile_realloc(void* old, int oldlen, int newlen):
	char* result = malloc_backend_realloc(old, oldlen, newlen)
	# A failed growth leaves the old block allocated.
	if (result == 0): return result
	malloc_profile_removed(cast(int, old))
	malloc_profile_added(cast(int, result), newlen, malloc_profile_site(malloc_profile_capture(1)))
	return result


# `bytes` handed out by a pooled allocator, charged to the caller `skip`
# frames above the function that calls this (0 = that function's caller).
void malloc_profile_sub(int bytes, int skip):
	if (malloc_profile_on == 0): return
	int number = malloc_profile_site(malloc_profile_capture(skip + 1))
	int* site = &malloc_profile_sites[number * malloc_profile_site_words]
	site[malloc_profile_sub_bytes_at] = site[malloc_profile_sub_bytes_at] + bytes
	site[malloc_profile_sub_count_at] = site[malloc_profile_sub_count_at] + 1
	malloc_profile_sub_bytes = malloc_profile_sub_bytes + bytes


# Record from here on. depth is the number of callers a site keeps (1 to
# malloc_profile_max_depth). A second call does nothing.
void malloc_profile_start(int depth):
	if (malloc_profile_on): return
	if (depth < 1): depth = 1
	if (depth > malloc_profile_max_depth): depth = malloc_profile_max_depth
	malloc_profile_depth = depth
	# Allocated and initialised before the hooks exist: the symbol
	# reader's own buffer and this module's two scratch blocks.
	malloc_profile_chain = cast(int*, malloc((malloc_profile_max_depth + 1) * __word_size__))
	malloc_profile_jmp = cast(char*, malloc(8 * __word_size__))
	stack_trace_collect(cast(char*, malloc_profile_chain), 1)
	malloc_profile_site_room = 4096
	malloc_profile_sites = malloc_profile_map(malloc_profile_site_room * malloc_profile_site_words)
	malloc_profile_index_rebuild()
	malloc_profile_block_room = 65536
	malloc_profile_blocks = malloc_profile_map(malloc_profile_block_room * 3)
	malloc_profile_on = 1
	malloc_hook_set(cast(int, malloc_profile_malloc), cast(int, malloc_profile_free), cast(int, malloc_profile_realloc))


# Stop recording and settle the peak: when the heap is at its largest
# now, the per-site figures are copied one last time.
void malloc_profile_stop():
	if (malloc_profile_on == 0): return
	malloc_hook_set(0, 0, 0)
	malloc_profile_on = 0
	if (malloc_profile_live_bytes > malloc_profile_peak_bytes): malloc_profile_snapshot()


# Bytes live at the peak (after malloc_profile_stop).
int malloc_profile_peak():
	return malloc_profile_peak_bytes


# 1 when frame `depth` of a site is inside the function called name.
int malloc_profile_frame_is(int* site, int depth, char* name):
	int address = site[1 + depth]
	if (address == 0): return 0
	char* symbol = stack_trace_symbol(address - 1)
	if (symbol == 0): return 0
	return strcmp(symbol, name) == 0


# Bytes at the peak (which = 0), bytes live now (1) or sub-allocated
# bytes (2) of every site whose innermost caller is the function name.
int malloc_profile_bytes_in(char* name, int which):
	int at = malloc_profile_peak_bytes_at
	if (which == 1): at = malloc_profile_live_bytes_at
	if (which == 2): at = malloc_profile_sub_bytes_at
	int total = 0
	for i in range(malloc_profile_site_count):
		int* site = &malloc_profile_sites[i * malloc_profile_site_words]
		if (malloc_profile_frame_is(site, 0, name)): total = total + site[at]
	return total


void malloc_profile_write(int fd, char* text):
	write(fd, text, strlen(text))


void malloc_profile_write_int(int fd, int value, int width):
	char* digits = itoa(value)
	int pad = width - strlen(digits)
	while (pad > 0):
		malloc_profile_write(fd, c" ")
		pad = pad - 1
	malloc_profile_write(fd, digits)


# value as a percentage of total with one decimal.
void malloc_profile_write_share(int fd, int value, int total):
	int tenths = 0
	# value * 1000 / total without leaving a 32-bit word.
	if (total >= 2000000): tenths = (value / 1024) * 1000 / (total / 1024)
	else if (total > 0): tenths = value * 1000 / total
	malloc_profile_write_int(fd, tenths / 10, 6)
	malloc_profile_write(fd, c".")
	malloc_profile_write(fd, itoa(tenths % 10))


# "name (file:line) < name (file:line) < ...", innermost caller first.
void malloc_profile_write_chain(int fd, int* site):
	for k in range(malloc_profile_max_depth):
		int address = site[1 + k]
		if (address == 0): break
		if (k > 0): malloc_profile_write(fd, c" < ")
		char* symbol = stack_trace_symbol(address - 1)
		if (symbol != 0): malloc_profile_write(fd, symbol)
		else: malloc_profile_write(fd, c"?")
		char* file = stack_trace_file(address - 1)
		if (file != 0):
			malloc_profile_write(fd, c" (")
			malloc_profile_write(fd, file)
			malloc_profile_write(fd, c":")
			malloc_profile_write(fd, itoa(stack_trace_line(address - 1)))
			malloc_profile_write(fd, c")")


# The `rows` largest sites by the counter at word `at`, with each one's
# share of total and the running share.
void malloc_profile_table(int fd, int rows, int at, int count_at, int total):
	for i in range(malloc_profile_site_count): malloc_profile_sites[i * malloc_profile_site_words + malloc_profile_listed_at] = 0
	int running = 0
	int row = 0
	while (row < rows):
		int best = -1
		int best_bytes = 0
		for i in range(malloc_profile_site_count):
			int* candidate = &malloc_profile_sites[i * malloc_profile_site_words]
			if ((candidate[malloc_profile_listed_at] == 0) && (candidate[at] > best_bytes)):
				best = i
				best_bytes = candidate[at]
		if (best < 0): break
		int* site = &malloc_profile_sites[best * malloc_profile_site_words]
		site[malloc_profile_listed_at] = 1
		running = running + best_bytes
		malloc_profile_write_int(fd, best_bytes, 12)
		malloc_profile_write_share(fd, best_bytes, total)
		malloc_profile_write_share(fd, running, total)
		malloc_profile_write_int(fd, site[count_at], 10)
		malloc_profile_write(fd, c"  ")
		malloc_profile_write_chain(fd, site)
		malloc_profile_write(fd, c"\x0a")
		row = row + 1


# Stop recording and write the report to fd: up to `rows` sites of the
# peak, then (when any were recorded) of the pooled sub-allocations.
void malloc_profile_report(int fd, int rows):
	malloc_profile_stop()
	malloc_profile_write(fd, c"memory profile: peak ")
	malloc_profile_write(fd, itoa(malloc_profile_peak_bytes))
	malloc_profile_write(fd, c" bytes live in ")
	malloc_profile_write(fd, itoa(malloc_profile_peak_blocks))
	malloc_profile_write(fd, c" blocks, ")
	malloc_profile_write(fd, itoa(malloc_profile_site_count))
	malloc_profile_write(fd, c" sites of up to ")
	malloc_profile_write(fd, itoa(malloc_profile_depth))
	malloc_profile_write(fd, c" callers\x0a")
	malloc_profile_write(fd, c"       bytes      %  cum %    blocks  site (innermost caller first)\x0a")
	malloc_profile_table(fd, rows, malloc_profile_peak_bytes_at, malloc_profile_peak_blocks_at, malloc_profile_peak_bytes)
	if (malloc_profile_sub_bytes == 0): return
	malloc_profile_write(fd, c"memory profile: ")
	malloc_profile_write(fd, itoa(malloc_profile_sub_bytes))
	malloc_profile_write(fd, c" bytes sub-allocated from pooled blocks (cumulative)\x0a")
	malloc_profile_write(fd, c"       bytes      %  cum %     calls  site (innermost caller first)\x0a")
	malloc_profile_table(fd, rows, malloc_profile_sub_bytes_at, malloc_profile_sub_count_at, malloc_profile_sub_bytes)
