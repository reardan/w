/*
Laying a program's functions out again after they were emitted
(docs/projects/dead_functions.md, rust_gap_plan.md units C2 and C3).

code_generator/reloc.w records, while the program compiles, where every
function's bytes are and which bytes encode an address. reloc_apply()
runs once, after the last function is compiled and before anything that
describes the image is written (the debugging sections, the entry
thunks, the ELF finish):

  1. the code buffer is cut into segments: each function's extent, and
     the gaps between them;
  2. the segments that stay are chosen: every gap, and every function
     that a gap, a root or another kept function refers to (under
     --no-dce --reloc-selfcheck all of them: only the padding goes);
  3. the survivors get new positions, in their old order;
  4. their bytes move down in place, and every recorded site in them is
     rewritten for its own new position and its target's;
  5. every table keyed by a code position follows: symbol values, the
     line table, the DWARF subprogram, block and CFI notes, the
     debugger's local and function notes, pointer cells in the data
     segment and the rebase table that lists them.

After that the compiler's state is what it would have been had the
dropped bytes never been emitted, so the writers that run next need not
know anything moved.

This file is compiled by the pinned seed: seed syntax only.
*/


# Segments, in code order. rlc_start has one more entry than there are
# segments: the end of the code. rlc_extent is the function extent a
# segment is, or -1 for a gap. rlc_new is where a surviving segment
# starts afterwards; for a dropped one, where the next surviving byte
# lands. rlc_site_index / rlc_site_base are the segment's first entry in
# the site list and the position the entry's distance counts from.
char* rlc_start
char* rlc_new
char* rlc_extent
char* rlc_live
char* rlc_site_index
char* rlc_site_base
int rlc_count
int rlc_old_end
int rlc_new_end


int rlc_get(char* a, int i):
	return load_int32(a + i * 4)


void rlc_set(char* a, int i, int v):
	save_int32(a + i * 4, v)


void rlc_segment_add(int start, int extent):
	rlc_set(rlc_start, rlc_count, start)
	rlc_set(rlc_extent, rlc_count, extent)
	rlc_count = rlc_count + 1


void rlc_build_segments():
	int room = (reloc_extent_count * 2 + 3) * 4
	rlc_start = cast(char*, malloc(room))
	rlc_new = cast(char*, malloc(room))
	rlc_extent = cast(char*, malloc(room))
	rlc_site_index = cast(char*, malloc(room))
	rlc_site_base = cast(char*, malloc(room))
	rlc_live = cast(char*, malloc(reloc_extent_count * 2 + 3))
	rlc_count = 0
	int pos = 0
	for e in range(reloc_extent_count):
		int start = reloc_extent_field(e, 0)
		int end = reloc_extent_field(e, 1)
		if (end < 0):
			# Never closed: it runs to the end of the code and stays.
			end = rlc_old_end
			reloc_extent_set(e, 1, end)
			reloc_extent_set(e, 2, reloc_extent_field(e, 2) | reloc_extent_root)
		if ((start < pos) || (end < start) || (end > rlc_old_end)):
			error(c"internal error: function extents overlap (compile with --no-dce and report this)")
		if (start > pos): rlc_segment_add(pos, -1)
		if (end > start): rlc_segment_add(start, e)
		pos = end
	if (pos < rlc_old_end): rlc_segment_add(pos, -1)
	rlc_set(rlc_start, rlc_count, rlc_old_end)


# Give every segment its first entry in the site list.
void rlc_index_sites():
	int s = 0
	int pos = 0
	rlc_set(rlc_site_index, 0, 0)
	rlc_set(rlc_site_base, 0, 0)
	for i in range(reloc_site_count):
		int next = pos + (load_int16(reloc_sites + i * 2) >> 2)
		while ((s + 1 < rlc_count) && (rlc_get(rlc_start, s + 1) <= next)):
			s = s + 1
			rlc_set(rlc_site_index, s, i)
			rlc_set(rlc_site_base, s, pos)
		pos = next
	while (s + 1 < rlc_count):
		s = s + 1
		rlc_set(rlc_site_index, s, reloc_site_count)
		rlc_set(rlc_site_base, s, pos)


# The segment holding code buffer offset pos (0 <= pos < rlc_old_end).
# Every site, line row and debugger note asks, so the search starts from
# an index of the code in 256-byte blocks: rlc_block[b] is the segment
# holding the block's first byte, and the one wanted is at most a few
# segments further on.
char* rlc_block


void rlc_index_blocks():
	int blocks = (rlc_old_end >> 8) + 1
	rlc_block = cast(char*, malloc(blocks * 4))
	int s = 0
	for b in range(blocks):
		int pos = b << 8
		while ((s + 1 < rlc_count) && (rlc_get(rlc_start, s + 1) <= pos)): s = s + 1
		rlc_set(rlc_block, b, s)


int rlc_segment_at(int pos):
	int s = rlc_get(rlc_block, pos >> 8)
	while ((s + 1 < rlc_count) && (rlc_get(rlc_start, s + 1) <= pos)): s = s + 1
	return s


int rlc_segment_is_pad(int s):
	int e = rlc_get(rlc_extent, s)
	if (e < 0): return 0
	return (reloc_extent_field(e, 2) & reloc_extent_pad) != 0


# 1 when the code at pos was dropped with its function: what describes it
# goes too. (Selfcheck padding is not: what was noted at a padding byte
# belongs to the function after it.)
int rlc_dropped(int pos):
	if ((pos < 0) || (pos >= rlc_old_end)): return 0
	int s = rlc_segment_at(pos)
	if (rlc_live[s]): return 0
	return rlc_segment_is_pad(s) == 0


# Where code buffer offset pos is afterwards. A position in a dropped
# segment maps to where the next surviving byte lands.
int rlc_map_pos(int pos):
	if (pos < 0): return pos
	if (pos >= rlc_old_end): return pos - rlc_old_end + rlc_new_end
	int s = rlc_segment_at(pos)
	if (rlc_live[s]): return pos - rlc_get(rlc_start, s) + rlc_get(rlc_new, s)
	return rlc_get(rlc_new, s)


# The same for a position that ends a range: where the byte before it
# lands, plus one.
int rlc_map_end(int pos):
	if ((pos <= 0) || (pos > rlc_old_end)): return rlc_map_pos(pos)
	int s = rlc_segment_at(pos - 1)
	while ((s > 0) && (rlc_live[s] == 0)):
		s = s - 1
		pos = rlc_get(rlc_start, s + 1)
	return pos - rlc_get(rlc_start, s) + rlc_get(rlc_new, s)


int rlc_in_text(int vaddr):
	return (vaddr >= code_offset) && (vaddr < code_offset + rlc_old_end)


# Where the thing at vaddr lives afterwards: code moves, data does not.
int rlc_map_addr(int vaddr):
	if ((vaddr < code_offset) || (vaddr > code_offset + rlc_old_end)): return vaddr
	return code_offset + rlc_map_pos(vaddr - code_offset)


# The address a site refers to. at is where the site's bytes are now,
# pos the code position they were emitted at.
int rlc_site_target(char* at, int pos, int kind):
	if (kind == reloc_site_abs): return load_i(at, word_size)
	if ((kind == reloc_site_slot) && (word_size != 8)): return load_int32(at)
	return code_offset + pos + 4 + load_int32(at)


void rlc_site_store(char* at, int pos, int kind, int target):
	if (kind == reloc_site_abs): save_i(at, target, word_size)
	else if ((kind == reloc_site_slot) && (word_size != 8)): save_int32(at, target)
	else: save_int32(at, target - (code_offset + pos + 4))


# The extent a data cell is private to (reloc_note_private_cell), or -1.
int rlc_private_owner(int cell):
	int lo = 0
	int hi = reloc_private_count - 1
	while (lo <= hi):
		int mid = (lo + hi) >> 1
		int at = load_int32(reloc_private_cells + mid * 8)
		if (at == cell): return load_int32(reloc_private_cells + mid * 8 + 4)
		if (at < cell): lo = mid + 1
		else: hi = mid - 1
	return -1


# Step 2: which segments stay. Under --reloc-selfcheck alone, all of
# them. Otherwise the ones something reaches, starting from the roots:
# every gap (the entry stub and the asm runtime stubs live in gaps), the
# functions the finish passes look up by name, 'export' and '@used', and
# every code address held in the data segment by a cell that is not
# private to one function. From there each kept segment's sites say what
# it refers to. rlc_queue holds the kept segments whose sites are still
# to be read.
char* rlc_queue
int rlc_queued
# Why each kept segment was kept, for --dce-report: the segment that
# referred to it first, or one of the codes below. rlc_from is the
# reason the keeps being made right now carry.
char* rlc_why
int rlc_from
const int rlc_why_always = -1   # a gap, a function whose end was never marked, or nothing is being dropped
const int rlc_why_entry = -2    # the entry point and what its thunks call
const int rlc_why_marked = -3   # 'export' or '@used'
const int rlc_why_data = -4     # its address is held in the data segment


void rlc_keep(int s):
	if (rlc_live[s] || rlc_segment_is_pad(s)): return
	rlc_live[s] = 1
	rlc_set(rlc_why, s, rlc_from)
	rlc_set(rlc_queue, rlc_queued, s)
	rlc_queued = rlc_queued + 1


void rlc_keep_addr(int vaddr):
	if (rlc_in_text(vaddr)): rlc_keep(rlc_segment_at(vaddr - code_offset))


void rlc_keep_symbol(int t):
	if (table[t + 1] == 'D'): rlc_keep_addr(sym_value_at(t))


void rlc_keep_name(char* name):
	int t = sym_lookup(name)
	if (t >= 0): rlc_keep_symbol(t)


# Keep what the sites of segment s refer to. Its bytes are still where
# they were emitted.
void rlc_follow_sites(int s):
	int end = rlc_get(rlc_start, s + 1)
	int i = rlc_get(rlc_site_index, s)
	int pos = rlc_get(rlc_site_base, s)
	while (i < reloc_site_count):
		int entry = load_int16(reloc_sites + i * 2)
		pos = pos + (entry >> 2)
		if (pos >= end): return
		int kind = entry & 3
		# A call whose target is outside the text is an unpatched chain
		# link (rlc_fix_sites): it calls nothing.
		if (kind != reloc_site_filler): rlc_keep_addr(rlc_site_target(code + pos, pos, kind))
		i = i + 1


# Code addresses the data segment holds.
void rlc_keep_data_targets():
	for r in range(rebase_count):
		int cell = load_i(rebase_table + r * 8, 8)
		int at = cell - data_offset
		if ((at < 0) || (at + word_size > datapos)): continue
		int value = load_i(data + at, word_size)
		if (rlc_in_text(value) && (rlc_private_owner(cell) < 0)): rlc_keep_addr(value)


void rlc_choose():
	for s in range(rlc_count): rlc_live[s] = 0
	rlc_queue = cast(char*, malloc((rlc_count + 1) * 4))
	rlc_why = cast(char*, malloc((rlc_count + 1) * 4))
	rlc_queued = 0
	rlc_from = rlc_why_always
	for s in range(rlc_count):
		int e = rlc_get(rlc_extent, s)
		if (reloc_dce == 0): rlc_keep(s)
		else if (e < 0): rlc_keep(s)
		else if (reloc_extent_field(e, 2) & reloc_extent_root): rlc_keep(s)
	if (reloc_dce):
		# The entry (code_generator/image.w, entry_symbol) and what the
		# entry thunks call (code_generator/elf_32.w)
		rlc_from = rlc_why_entry
		rlc_keep_name(c"main")
		rlc_keep_name(c"_main")
		rlc_keep_name(c"__w_crash_install")
		rlc_keep_name(c"__w_tls_set")
		rlc_from = rlc_why_marked
		for i in range(reloc_root_count): rlc_keep_symbol(load_int32(reloc_root_symbols + i * 4))
		rlc_from = rlc_why_data
		rlc_keep_data_targets()
	int done = 0
	while (done < rlc_queued):
		rlc_from = rlc_get(rlc_queue, done)
		rlc_follow_sites(rlc_from)
		done = done + 1
	free(rlc_queue)


# The name of the function segment s is.
char* rlc_segment_name(int s):
	int e = rlc_get(rlc_extent, s)
	if (e < 0): return c"(code outside any function)"
	char* name = sym_record_name(reloc_extent_field(e, 3))
	if (name == 0): return c"(unnamed)"
	return name


# --dce-report: one line a function, in code order. A kept function's
# line says what kept it: the first function found to refer to it, or
# the kind of root it is.
void rlc_report():
	for s in range(rlc_count):
		if ((rlc_get(rlc_extent, s) < 0) || rlc_segment_is_pad(s)): continue
		if (rlc_live[s]): print_error(c"dce: kept ")
		else: print_error(c"dce: dropped ")
		print_error(itoa(rlc_get(rlc_start, s + 1) - rlc_get(rlc_start, s)))
		print_error(c" ")
		print_error(rlc_segment_name(s))
		if (rlc_live[s]):
			int why = rlc_get(rlc_why, s)
			print_error(c" <- ")
			if (why >= 0): print_error(rlc_segment_name(why))
			else if (why == rlc_why_entry): print_error(c"(the entry point)")
			else if (why == rlc_why_marked): print_error(c"(export or @used)")
			else if (why == rlc_why_data): print_error(c"(an address held in data)")
			else: print_error(c"(always kept)")
		print_error(c"\x0a")


# Step 3: new positions. A gap keeps its position modulo 16 (whatever
# alignment its bytes were given holds), and so does a function that
# holds a loop head --profile-use aligned or a label an asm_native
# template aligned (reloc_keep_alignment).
void rlc_layout():
	int cursor = 0
	for s in range(rlc_count):
		if (rlc_live[s] == 0): continue
		int start = rlc_get(rlc_start, s)
		int e = rlc_get(rlc_extent, s)
		int aligned = e < 0
		if (e >= 0): aligned = (reloc_extent_field(e, 2) & reloc_extent_aligned) != 0
		if (aligned):
			while ((cursor & 15) != (start & 15)): cursor = cursor + 1
		rlc_set(rlc_new, s, cursor)
		cursor = cursor + rlc_get(rlc_start, s + 1) - start
	rlc_new_end = cursor
	int next = rlc_new_end
	int back = rlc_count
	while (back > 0):
		back = back - 1
		if (rlc_live[back]): next = rlc_get(rlc_new, back)
		else: rlc_set(rlc_new, back, next)


# Copy n bytes down (dst <= src), a word at a time.
void rlc_copy(char* dst, char* src, int n):
	int words = n / __word_size__
	int* d = cast(int*, dst)
	int* s = cast(int*, src)
	for i in range(words): d[i] = s[i]
	for i in range(words * __word_size__, n): dst[i] = src[i]


# Rewrite the sites of segment s, whose bytes are already at their new
# position.
void rlc_fix_sites(int s):
	int end = rlc_get(rlc_start, s + 1)
	int delta = rlc_get(rlc_start, s) - rlc_get(rlc_new, s)
	int i = rlc_get(rlc_site_index, s)
	int pos = rlc_get(rlc_site_base, s)
	while (i < reloc_site_count):
		int entry = load_int16(reloc_sites + i * 2)
		pos = pos + (entry >> 2)
		if (pos >= end): return
		int kind = entry & 3
		if (kind != reloc_site_filler):
			char* at = code + pos - delta
			int target = rlc_site_target(at, pos, kind)
			if ((kind == reloc_site_call) && (rlc_in_text(target) == 0)):
				# A call nothing ever defined: its cell is still a link of
				# the rel32 backpatch chain (compiler/symbol_table.w), the
				# address of the previous such cell, not a displacement.
				int link = load_int32(at)
				if (rlc_in_text(link)): save_int32(at, rlc_map_addr(link))
			else: rlc_site_store(at, pos - delta, kind, rlc_map_addr(target))
		i = i + 1


# Step 4.
void rlc_move():
	int filled = 0
	for s in range(rlc_count):
		if (rlc_live[s] == 0): continue
		int start = rlc_get(rlc_start, s)
		int n = rlc_get(rlc_start, s + 1) - start
		int to = rlc_get(rlc_new, s)
		while (filled < to):
			code[filled] = 0xcc
			filled = filled + 1
		if (to != start): rlc_copy(code + to, code + start, n)
		filled = to + n
		rlc_fix_sites(s)
	codepos = rlc_new_end


# Step 5: symbol values. A symbol defined in dropped code is no longer
# defined: 'X', which no lookup treats as an address.
void rlc_remap_symbols():
	int t = 0
	while (t <= table_pos - 1):
		t = t + strlen(table + t)
		if (table[t + 1] == 'D'):
			int value = sym_value_at(t)
			if (rlc_in_text(value)):
				if (rlc_dropped(value - code_offset)):
					table[t + 1] = 'X'
					sym_set_value_at(t, 0)
				else:
					sym_set_value_at(t, rlc_map_addr(value))
					# its register entry (unit O5) follows its body
					int entry = load_int(table + t + 154)
					if (rlc_in_text(entry)): save_int(table + t + 154, rlc_map_addr(entry))
		t = next_token(t)


# The line table: rows of dropped code go; a row whose bytes all went
# (it now starts where the next row does) is replaced by that row, as
# debug_line_note_in replaces a statement that emitted nothing.
void rlc_remap_lines():
	int out = 0
	for i in range(debug_line_count):
		int address = load_int(debug_line_addresses + i * 4)
		if (rlc_dropped(address)): continue
		address = rlc_map_pos(address)
		if ((out > 0) && (load_int(debug_line_addresses + (out - 1) * 4) == address)): out = out - 1
		save_int(debug_line_addresses + out * 4, address)
		save_int(debug_line_lines + out * 4, load_int(debug_line_lines + i * 4))
		save_int(debug_line_file_indexes + out * 4, load_int(debug_line_file_indexes + i * 4))
		save_int(debug_line_stack_pos + out * 4, load_int(debug_line_stack_pos + i * 4))
		out = out + 1
	debug_line_count = out


# The debugger's and DWARF's notes. Positions inside one function move
# together; a dropped function's notes are marked -1, which no address
# matches and the DWARF writers skip.
void rlc_remap_debug():
	for i in range(debug_local_count):
		int declared = load_int(debug_local_addresses + i * 4)
		if (rlc_dropped(declared)): save_int(debug_local_addresses + i * 4, -1)
		else: save_int(debug_local_addresses + i * 4, rlc_map_pos(declared))
	for i in range(debug_func_count):
		int start = load_int(debug_func_starts + i * 4)
		if (rlc_dropped(start)): save_int(debug_func_starts + i * 4, -1)
		else: save_int(debug_func_starts + i * 4, rlc_map_pos(start))
	if (cast(int, dwarf_funcs) == 0): return
	int count = dwarf_funcs.length / dwarf_func_stride
	for f in range(count):
		int record = f * dwarf_func_stride
		int start = dwarf_funcs[record + 1]
		if (rlc_dropped(start)): dwarf_funcs[record + 1] = -1
		else:
			int delta = start - rlc_map_pos(start)
			dwarf_funcs[record + 1] = start - delta
			dwarf_funcs[record + 2] = dwarf_funcs[record + 2] - delta
			dwarf_funcs[record + 3] = dwarf_funcs[record + 3] - delta
	int blocks = dwarf_blocks.length / 3
	for b in range(blocks):
		int start = dwarf_blocks[b * 3]
		if (rlc_dropped(start)): continue
		int delta = start - rlc_map_pos(start)
		dwarf_blocks[b * 3] = start - delta
		dwarf_blocks[b * 3 + 1] = dwarf_blocks[b * 3 + 1] - delta
	int leaves = dwarf_leaves.length / 2
	for l in range(leaves):
		int at = dwarf_leaves[l * 2 + 1]
		if (rlc_dropped(at) == 0): dwarf_leaves[l * 2 + 1] = rlc_map_pos(at)


int rlc_extent_dropped(int e):
	return rlc_dropped(reloc_extent_field(e, 0))


# Pointer cells in the data segment (the rebase table lists them all):
# one that holds a code address follows the code. A cell private to a
# dropped function is cleared and leaves the table.
void rlc_remap_cells():
	map[int, int] seen = new map[int, int]
	int out = 0
	for r in range(rebase_count):
		int cell = load_i(rebase_table + r * 8, 8)
		int at = cell - data_offset
		int keep = 1
		if ((at >= 0) && (at + word_size <= datapos) && (seen.get(cell, 0) == 0)):
			seen[cell] = 1
			int value = load_i(data + at, word_size)
			if (rlc_in_text(value)):
				int owner = rlc_private_owner(cell)
				if ((owner >= 0) && rlc_extent_dropped(owner)):
					save_i(data + at, 0, word_size)
					keep = 0
				else: save_i(data + at, rlc_map_addr(value), word_size)
		if (keep):
			save_i(rebase_table + out * 8, cell, 8)
			out = out + 1
	rebase_count = out


# Code positions kept for the finish passes and --stats.
void rlc_remap_positions():
	if (tls_size_patch_pos != 0): tls_size_patch_pos = rlc_map_pos(tls_size_patch_pos)
	for i in range(x64_hypercall_count): x64_hypercall_sites[i] = rlc_map_pos(x64_hypercall_sites[i])
	for i in range(profile_use_loops_aligned): profile_use_aligned_pos[i] = rlc_map_pos(profile_use_aligned_pos[i])


void rlc_count_functions():
	reloc_functions_kept = 0
	reloc_functions_dropped = 0
	for s in range(rlc_count):
		if ((rlc_get(rlc_extent, s) < 0) || rlc_segment_is_pad(s)): continue
		if (rlc_live[s]): reloc_functions_kept = reloc_functions_kept + 1
		else: reloc_functions_dropped = reloc_functions_dropped + 1


void rlc_free():
	free(rlc_start)
	free(rlc_new)
	free(rlc_extent)
	free(rlc_live)
	free(rlc_site_index)
	free(rlc_site_base)
	free(rlc_block)


# Lay the program out again. Collection stops here: what the finish
# passes emit after this is placed once and never moves.
void reloc_apply():
	if (reloc_mode == 0): return
	reloc_mode = 0
	reloc_bytes_dropped = 0
	if (reloc_extent_count == 0): return
	rlc_old_end = codepos
	rlc_build_segments()
	rlc_index_blocks()
	rlc_index_sites()
	rlc_choose()
	rlc_count_functions()
	if (reloc_report): rlc_report()
	free(rlc_why)
	rlc_layout()
	int changed = 0
	for s in range(rlc_count):
		if (rlc_live[s] == 0): changed = 1
	if (changed):
		rlc_move()
		rlc_remap_symbols()
		rlc_remap_lines()
		rlc_remap_debug()
		rlc_remap_cells()
		rlc_remap_positions()
		reloc_bytes_dropped = rlc_old_end - rlc_new_end
	rlc_free()


# --stats: what the layout pass kept and dropped.
void reloc_stats_dump():
	print_error(c"Functions laid out: kept ")
	print_error(itoa(reloc_functions_kept))
	print_error(c", dropped ")
	print_error(itoa(reloc_functions_dropped))
	print_error(c" (")
	print_error(itoa(reloc_bytes_dropped))
	print_error(c" bytes)\x0a")
