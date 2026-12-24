# The Mach-O half of lib/stack_trace.w, for the Darwin targets (macOS,
# iOS device and simulator). lib/stack_trace.w imports this file through
# lib/__arch__/<target>/stack_trace_macho.w, after the globals and the
# byte readers below are defined: it is not a module of its own.
#
# In the seed's import graph with lib/stack_trace.w: seed-era syntax only.


# Parse our own mapped Mach-O image (arm64 only): the slide, __text
# and the LC_SYMTAB nlist table. Leaves st_state at -1 when anything is
# off.
void st_init_macho(int base):
	if (st_int32(base + 4) != 16777228):  /* CPU_TYPE_ARM64 0x0100000c */
		return;
	st_class = 2
	st_machine = 183
	int ncmds = st_int32(base + 16)
	if (st_range_readable(base + 32, st_int32(base + 20)) == 0): return;
	int text_vm = 0
	int sect_addr = 0
	int sect_size = 0
	int dline_addr = 0
	int dline_size = 0
	int linkedit_vm = 0
	int linkedit_off = 0
	int symoff = 0
	int nsyms = 0
	int stroff = 0
	int lc = base + 32
	for i in range(ncmds):
		int cmd = st_int32(lc)
		int size = st_int32(lc + 4)
		if (size < 8): return;
		if (cmd == 25):  /* LC_SEGMENT_64 */
			if (st_cstr_eq(lc + 8, c"__TEXT")):
				text_vm = st_word(lc + 24)
				# Sections (80 bytes each) follow the 72-byte
				# command: __text, and __debug_line (the DWARF line
				# table, addresses as linked vmaddrs).
				int nsects = st_int32(lc + 64)
				for k in range(nsects):
					int sect = lc + 72 + k * 80
					if (st_cstr_eq(sect, c"__text")):
						sect_addr = st_word(sect + 32)
						sect_size = st_word(sect + 40)
					else if (st_cstr_eq(sect, c"__debug_line")):
						dline_addr = st_word(sect + 32)
						dline_size = st_word(sect + 40)
			else if (st_cstr_eq(lc + 8, c"__LINKEDIT")):
				linkedit_vm = st_word(lc + 24)
				linkedit_off = st_word(lc + 40)
		else if (cmd == 2):  /* LC_SYMTAB */
			symoff = st_int32(lc + 8)
			nsyms = st_int32(lc + 12)
			stroff = st_int32(lc + 16)
		lc = lc + size
	if ((text_vm == 0) || (sect_size == 0) || (linkedit_vm == 0) || (nsyms == 0)): return;
	st_slide = base - text_vm
	st_text_lo = sect_addr + st_slide
	st_text_hi = st_text_lo + sect_size
	# __LINKEDIT is mapped at its vmaddr; file offsets inside it map
	# relative to its fileoff.
	int linkedit = linkedit_vm + st_slide - linkedit_off
	st_symtab_lo = linkedit + symoff
	st_symtab_count = nsyms
	st_symtab_entsize = 16
	st_strtab_lo = linkedit + stroff
	if (st_range_readable(st_symtab_lo, nsyms * 16) == 0): return;
	st_dline_lo = 0
	if (dline_size > 0):
		if (st_range_readable(dline_addr + st_slide, dline_size)):
			st_dline_lo = dline_addr + st_slide
			st_dline_size = dline_size
	st_base = base
	st_state = 1


# Mach-O nlist entries carry no size: the function containing pc is the
# section symbol with the greatest address at or below it, inside
# __text.
int st_macho_func_entry(int pc):
	if ((pc < st_text_lo) || (pc >= st_text_hi)): return 0
	int best = 0
	int best_value = 0
	int i = 0
	while (i < st_symtab_count):
		int e = st_symtab_lo + i * 16
		if ((st_byte(e + 4) & 14) == 14):  /* N_SECT */
			int value = st_word(e + 8) + st_slide
			if ((value <= pc) && (value >= best_value)):
				best = e
				best_value = value
		i = i + 1
	return best
