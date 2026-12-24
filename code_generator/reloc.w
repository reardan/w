/*
Per-definition relocation records (docs/projects/dead_functions.md,
rust_gap_plan.md unit C2).

The emitter writes every function straight into one code buffer and bakes
addresses in as it goes, so a function's bytes cannot be moved or dropped
afterwards without knowing which bytes depend on where something lives.
While reloc_mode is set, the emitter records exactly that:

  extents   the byte range of each function definition, from its first
            byte (be_function_define, or where a generator body starts)
            to the end of its body (be_function_epilogue). Bytes outside
            every extent -- the ELF header, the entry stub, the asm
            runtime stubs, import shims, constants and top-level literal
            bytes -- are "gaps": they are never dropped, and what they
            refer to stays.
  sites     every position in the code buffer whose bytes encode an
            address, in emission order:
              slot  an address slot (be_addr_slot_emit): 'mov eax,imm32'
                    on x86, 'lea rax,[rip+disp32]' on x64, and the other
                    RIP-relative disp32 fields (an FFI 'call [rip+got]')
              call  the displacement of a 'call rel32' (call_relative32)
              abs   a word-sized absolute address stored in the text
                    itself (an x86 string descriptor's data pointer, a
                    descriptor blob's pointer words)
  cells     pointer cells in the data segment are already recorded in the
            rebase table (rebase_note, code_generator/code_emitter.w).
  data      the byte range of each object in the data segment that
            nothing reaches but through its own address: a global
            variable's storage, a string literal's descriptor
            (reloc_data_reserve). The rest of the data segment --
            descriptor blobs, imported objects, a static library's
            data -- is a "gap" like the code's: never dropped, and
            what its cells point at stays.

A site records only its position: its target is read back from the
finished bytes, after every backpatch chain has been resolved, so the
records need no notion of symbols and a chain link costs nothing extra.
Intra-function branches are relative and move with their function; they
are not recorded.

compiler/relocate.w consumes the records after the last function is
compiled: it lays the surviving extents out again, moves their bytes and
rewrites every site and every table that is keyed by a code position.

The site list is the only per-instruction cost, so it is kept small: two
bytes a site, the distance from the previous one and its kind. A fold
that takes emitted bytes back (peep_rollback, code_generator/x86.w) pops
the sites it discarded.

This file is compiled by the pinned seed: seed syntax only.
*/
import code_generator.code_emitter


# 1 while records are collected: an x86/x64 Linux executable compile that
# will lay its functions out again (compiler/compiler.w, link_impl).
int reloc_mode
# --reloc-selfcheck: pad around every function while emitting and take
# the padding out again afterwards, dropping nothing. The image must be
# byte-identical to one compiled without the records, which is what
# proves that every address-dependent byte is recorded.
int reloc_selfcheck
# Drop the functions nothing reaches (unit C3).
int reloc_dce
# --no-dce or -O0.
int reloc_dce_disabled
# --dce-report: list every function with what kept it, or that it went.
int reloc_report

const int reloc_site_filler = 0
const int reloc_site_slot = 1
const int reloc_site_call = 2
const int reloc_site_abs = 3
# Largest distance one site entry holds; a longer one is bridged with
# filler entries.
const int reloc_site_reach = 16383

# Site entries, 2 bytes each: (distance from the previous entry << 2) | kind.
char* reloc_sites
int reloc_site_count
int reloc_site_capacity
# Code position of the newest entry.
int reloc_site_last

const int reloc_extent_root = 1      # never dropped
const int reloc_extent_aligned = 2   # keeps its position modulo 16
const int reloc_extent_pad = 4       # selfcheck padding: always dropped
const int reloc_extent_object = 8    # a constant's cell in the code, not a function

# Extents, 4 words each: start, end (code buffer offsets), flags, symbol
# table offset of the function (-1 for padding).
char* reloc_extents
int reloc_extent_count
int reloc_extent_capacity
# The extent whose body is being emitted, or -1; and how many function
# definitions are open inside it (a body emitted inside another one moves
# with it).
int reloc_extent_open
int reloc_extent_nested

# Data extents (unit C3b), 3 words each: start, end (data buffer offsets)
# and the symbol table offset of the global whose storage it is. Ascending:
# the data cursor only grows.
const int reloc_data_unnamed = -1   # a string literal's descriptor
const int reloc_data_pad = -2       # selfcheck padding: always dropped
char* reloc_data_extents
int reloc_data_count
int reloc_data_capacity
# Set when data was placed whose references are not all recorded (a
# static library's image, code_generator/static_link.w): the data
# segment then stays as it was emitted.
int reloc_data_fixed

# Pointer cells that hold a global's address plus a constant
# ('&table + 16', '&record - 8' in a global initialiser), 2 words each:
# the cell's vaddr and the constant. Such a cell refers to the global,
# wherever the sum itself points.
char* reloc_cell_addends
int reloc_cell_addend_count
int reloc_cell_addend_capacity

# Symbols that must stay whatever reaches them ('export', '@used'): symbol
# table offsets.
char* reloc_root_symbols
int reloc_root_count
int reloc_root_capacity

# --reloc-selfcheck: padding bytes emitted so far. The inline table
# measures a body by the bytes it emitted (compiler/inline_table.w) and
# takes the padding out of that again.
int reloc_pad_bytes
# Where the last --reloc-selfcheck pad ended
int reloc_pad_end

# Set around a descriptor blob that is emitted into the data buffer
# through the code cursor (be_blob_begin under PIE): positions are data
# positions then, and nothing in a blob is a code site.
int reloc_suspended


# What the layout pass did (compiler/relocate.w), for --stats.
int reloc_functions_kept
int reloc_functions_dropped
int reloc_bytes_dropped
int reloc_data_kept
int reloc_data_dropped
int reloc_data_bytes_dropped


void reloc_reset():
	reloc_mode = 0
	reloc_functions_kept = 0
	reloc_functions_dropped = 0
	reloc_bytes_dropped = 0
	reloc_data_kept = 0
	reloc_data_dropped = 0
	reloc_data_bytes_dropped = 0
	reloc_selfcheck = 0
	reloc_dce = 0
	reloc_dce_disabled = 0
	reloc_report = 0
	reloc_site_count = 0
	reloc_site_last = 0
	reloc_extent_count = 0
	reloc_extent_open = -1
	reloc_extent_nested = 0
	reloc_data_count = 0
	reloc_data_fixed = 0
	reloc_cell_addend_count = 0
	reloc_root_count = 0
	reloc_suspended = 0
	reloc_pad_bytes = 0
	reloc_pad_end = -1


void reloc_site_raw(int entry):
	if (reloc_site_count >= reloc_site_capacity):
		int grown = reloc_site_capacity + (reloc_site_capacity >> 1)
		if (grown < 4096): grown = 4096
		reloc_sites = realloc(reloc_sites, reloc_site_capacity * 2, grown * 2)
		reloc_site_capacity = grown
	save_int16(reloc_sites + reloc_site_count * 2, entry)
	reloc_site_count = reloc_site_count + 1


void error(char* s);   /* compiler/diagnostics.w */


void reloc_site_note(int pos, int kind):
	if (reloc_suspended): return
	int delta = pos - reloc_site_last
	if (delta < 0): error(c"internal error: relocation records out of order (compile with --no-dce and report this)")
	while (delta > reloc_site_reach):
		reloc_site_raw((reloc_site_reach << 2) | reloc_site_filler)
		delta = delta - reloc_site_reach
	reloc_site_raw((delta << 2) | kind)
	reloc_site_last = pos


# An address slot whose last four bytes sit at pos.
void reloc_note_slot(int pos):
	reloc_site_note(pos, reloc_site_slot)


# The displacement of a 'call rel32' at pos.
void reloc_note_call(int pos):
	reloc_site_note(pos, reloc_site_call)


# A word-sized absolute address stored in the text at pos.
void reloc_note_abs(int pos):
	reloc_site_note(pos, reloc_site_abs)


# A fold moved codepos back to pos: the sites at or past it are gone.
void reloc_rollback(int pos):
	while ((reloc_site_count > 0) && (reloc_site_last >= pos)):
		reloc_site_count = reloc_site_count - 1
		reloc_site_last = reloc_site_last - (load_int16(reloc_sites + reloc_site_count * 2) >> 2)


int reloc_extent_field(int index, int field):
	return load_int32(reloc_extents + (index * 4 + field) * 4)


void reloc_extent_set(int index, int field, int value):
	save_int32(reloc_extents + (index * 4 + field) * 4, value)


int reloc_extent_add(int start, int end, int flags, int symbol):
	if (reloc_extent_count * 4 + 4 > reloc_extent_capacity):
		int grown = reloc_extent_capacity * 2
		if (grown < 1024): grown = 1024
		reloc_extents = realloc(reloc_extents, reloc_extent_capacity * 4, grown * 4)
		reloc_extent_capacity = grown
	int index = reloc_extent_count
	reloc_extent_count = index + 1
	reloc_extent_set(index, 0, start)
	reloc_extent_set(index, 1, end)
	reloc_extent_set(index, 2, flags)
	reloc_extent_set(index, 3, symbol)
	return index


# --reloc-selfcheck: bytes no function owns, between two of them. A
# multiple of 16, so a loop head --profile-use aligned stays aligned, and
# a different size at each call, so no two functions keep their distance.
void reloc_selfcheck_pad():
	int start = codepos
	int n = 16 + ((reloc_extent_count & 3) << 4)
	for i in range(n): emit_int8(0xcc)
	reloc_pad_bytes = reloc_pad_bytes + n
	reloc_extent_add(start, codepos, reloc_extent_pad, -1)
	reloc_pad_end = codepos


# The grammar is about to take codepos as the start of a function (the
# value its size and its debugger records are measured from), so the
# --reloc-selfcheck pad goes in first.
void reloc_function_start():
	if (reloc_selfcheck && (reloc_suspended == 0) && (reloc_extent_open < 0)): reloc_selfcheck_pad()


# A function definition starts at codepos (be_function_define,
# code_generator/arm64.w): open its extent. symbol is its symbol table
# offset.
void reloc_function_begin(int symbol):
	if (reloc_suspended): return
	if (reloc_extent_open >= 0):
		reloc_extent_nested = reloc_extent_nested + 1
		return
	# Functions the compiler synthesises never pass reloc_function_start
	if (reloc_selfcheck && (codepos != reloc_pad_end)): reloc_selfcheck_pad()
	reloc_extent_open = reloc_extent_add(codepos, -1, 0, symbol)


# A constant's cell starts at codepos (an enum value's int32, which lives
# in the code and is read like a global): an extent of its own, dropped
# when no site refers to it (unit C3c). reloc_function_end closes it.
# symbol is its symbol table offset.
void reloc_object_begin(int symbol):
	int outer = reloc_extent_open
	reloc_function_begin(symbol)
	if ((outer < 0) && (reloc_extent_open >= 0)): reloc_extent_set(reloc_extent_open, 2, reloc_extent_object)


# The function's last byte has been emitted (be_function_epilogue, or the
# end of an asm block that is the whole function).
void reloc_function_end():
	if (reloc_extent_open < 0): return
	if (reloc_extent_nested > 0):
		reloc_extent_nested = reloc_extent_nested - 1
		return
	reloc_extent_set(reloc_extent_open, 1, codepos)
	reloc_extent_open = -1


# The function being emitted holds bytes that were placed at an absolute
# boundary of at most 16 bytes (a hot loop head under --profile-use, a
# label an asm_native template aligned with .balign / .p2align): it may
# only move by multiples of 16.
void reloc_keep_alignment():
	if (reloc_extent_open < 0): return
	reloc_extent_set(reloc_extent_open, 2, reloc_extent_field(reloc_extent_open, 2) | reloc_extent_aligned)


int reloc_data_field(int index, int field):
	return load_int32(reloc_data_extents + (index * 3 + field) * 4)


void reloc_data_add(int start, int end, int symbol):
	if (reloc_data_count * 3 + 3 > reloc_data_capacity):
		int grown = reloc_data_capacity * 2
		if (grown < 1024): grown = 1024
		reloc_data_extents = realloc(reloc_data_extents, reloc_data_capacity * 4, grown * 4)
		reloc_data_capacity = grown
	save_int32(reloc_data_extents + reloc_data_count * 12, start)
	save_int32(reloc_data_extents + reloc_data_count * 12 + 4, end)
	save_int32(reloc_data_extents + reloc_data_count * 12 + 8, symbol)
	reloc_data_count = reloc_data_count + 1


# Reserve bytes zeroed bytes in the data segment for one object that the
# program reaches only through this address: the storage of the global at
# symbol table offset symbol, or (reloc_data_unnamed) a string literal's
# descriptor. Returns its vaddr, as emit_data_zeros does. The layout pass
# drops the object when nothing kept refers to it.
#
# --reloc-selfcheck puts padding in front of each one, a multiple of 16
# bytes that differs from one object to the next, which the pass takes
# out again: an address into the data segment that no record covers
# keeps its padded value and shows up as a difference.
int reloc_data_reserve(int bytes, int symbol):
	if ((reloc_mode == 0) || reloc_data_fixed): return emit_data_zeros(bytes)
	if (reloc_selfcheck):
		int pad = datapos
		emit_data_zeros(16 + ((reloc_data_count & 3) << 4))
		reloc_data_add(pad, datapos, reloc_data_pad)
	int vaddr = emit_data_zeros(bytes)
	reloc_data_add(vaddr - data_offset, datapos, symbol)
	return vaddr


# The pointer cell at vaddr in the data segment holds the address of a
# global plus addend.
void reloc_note_cell_addend(int vaddr, int addend):
	if (reloc_cell_addend_count * 2 + 2 > reloc_cell_addend_capacity):
		int grown = reloc_cell_addend_capacity * 2
		if (grown < 64): grown = 64
		reloc_cell_addends = realloc(reloc_cell_addends, reloc_cell_addend_capacity * 4, grown * 4)
		reloc_cell_addend_capacity = grown
	save_int32(reloc_cell_addends + reloc_cell_addend_count * 8, vaddr)
	save_int32(reloc_cell_addends + reloc_cell_addend_count * 8 + 4, addend)
	reloc_cell_addend_count = reloc_cell_addend_count + 1


# The function or the global at symbol table offset symbol must stay in
# the image: 'export', '@used'.
void reloc_note_root(int symbol):
	if (reloc_root_count >= reloc_root_capacity):
		int grown = reloc_root_capacity * 2
		if (grown < 64): grown = 64
		reloc_root_symbols = realloc(reloc_root_symbols, reloc_root_capacity * 4, grown * 4)
		reloc_root_capacity = grown
	save_int32(reloc_root_symbols + reloc_root_count * 4, symbol)
	reloc_root_count = reloc_root_count + 1
