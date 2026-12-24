/*
Structural W^X check for the Linux ELF backends (docs/projects/wx_split.md
Stages B and C). Parses the program headers of freshly built images of
tests/elf_wx_segment_input.w (compiled by the build target's first steps)
and asserts the properties the split exists for:

- exactly two PT_LOAD segments, one R+X and one R+W -- no segment is
  writable and executable at once,
- the entry point lies inside the R+X load,
- the R+W load ends its GOT pages at the fixed data base (image base +
  16MB), with a page-congruent file offset,
- every dynamic relocation's target (GOT slots the loader binds, COPY
  space it fills) lies inside the R+W load, never in the R+X one,
- a PT_GNU_STACK header marks the stack R+W, not executable (issue
  #526): without it the i386 kernel applies READ_IMPLIES_EXEC and maps
  the stack, the heap and the data load rwx regardless of the headers,
- a PT_GNU_RELRO header (issue #537) covers whole pages at the bottom of
  the R+W load, ending exactly at the data base, and holds every GOT
  slot (GLOB_DAT target) but no COPY space, so ld.so can make the GOT
  read-only after relocation while copied data stays writable
  (tests/elf_relro_test.w checks the resulting run-time mapping).

The headers are only half the story, so test_runtime_maps_not_wx also
reads this process's own /proc/self/maps and asserts that no mapping
is writable and executable at once -- in particular the [stack], the
[heap] and the R+W data load come up rw-p. The target runs this binary
as both a 32-bit and a 64-bit image.

The mutable-global compile-and-run half of the story is covered by this
test binary itself (wx_check_global below runs as a split image) and by
the extern_data/dynamic test targets, which execute loader-bound
binaries for real.
*/
import lib.testing
import lib.assert
import lib.str


# The image under inspection, read once per wx_load_image call.
char* wx_bytes
int wx_length
int wx_class      /* 1 = ELFCLASS32, 2 = ELFCLASS64 */


void wx_load_image(char* path):
	if (wx_bytes != 0):
		free(wx_bytes)
		wx_bytes = 0
	int fd = open(path, 0, 0)
	asserts(c"input ELF opened", fd >= 0)
	int cap = 65536
	char* buf = cast(char*, malloc(cap))
	int total = 0
	int n = read(fd, &buf[total], cap - total)
	while (n > 0):
		total = total + n
		if (total == cap):
			buf = realloc(buf, cap, cap * 2)
			cap = cap * 2
		n = read(fd, &buf[total], cap - total)
	close(fd)
	asserts(c"input ELF is not empty", total > 128)
	wx_bytes = buf
	wx_length = total


int wx_u8(int off):
	asserts(c"read stays inside the file", off >= 0 && off < wx_length)
	return wx_bytes[off] & 255


int wx_u16(int off):
	return wx_u8(off) | (wx_u8(off + 1) << 8)


int wx_u32(int off):
	return wx_u16(off) | (wx_u16(off + 2) << 16)


# A word-sized field: 4 bytes on ELFCLASS32, 8 on ELFCLASS64. Every value
# in these images fits in 32 bits (the layout tops out below 0x0a000000),
# so the high half must be zero -- asserted rather than truncated.
int wx_word(int off):
	int v = wx_u32(off)
	if (wx_class == 2): asserts(c"field fits in 32 bits", wx_u32(off + 4) == 0)
	return v


# --- ELF header fields ---------------------------------------------------

int wx_entry():
	return wx_word(24)


int wx_phoff():
	if (wx_class == 2): return wx_word(32)
	return wx_u32(28)


int wx_phentsize():
	if (wx_class == 2): return wx_u16(54)
	return wx_u16(42)


int wx_phnum():
	if (wx_class == 2): return wx_u16(56)
	return wx_u16(44)


# --- Program header fields (index i) -------------------------------------

int wx_ph_off(int i):
	return wx_phoff() + i * wx_phentsize()


int wx_ph_type(int i):
	return wx_u32(wx_ph_off(i))


int wx_ph_flags(int i):
	if (wx_class == 2): return wx_u32(wx_ph_off(i) + 4)
	return wx_u32(wx_ph_off(i) + 24)


int wx_ph_offset(int i):
	if (wx_class == 2): return wx_word(wx_ph_off(i) + 8)
	return wx_u32(wx_ph_off(i) + 4)


int wx_ph_vaddr(int i):
	if (wx_class == 2): return wx_word(wx_ph_off(i) + 16)
	return wx_u32(wx_ph_off(i) + 8)


int wx_ph_filesz(int i):
	if (wx_class == 2): return wx_word(wx_ph_off(i) + 32)
	return wx_u32(wx_ph_off(i) + 16)


int wx_ph_memsz(int i):
	if (wx_class == 2): return wx_word(wx_ph_off(i) + 40)
	return wx_u32(wx_ph_off(i) + 20)


# Index of the first program header of the given type from `from`, or -1.
int wx_ph_find(int ptype, int from):
	int i = from
	while (i < wx_phnum()):
		if (wx_ph_type(i) == ptype):
			return i
		i = i + 1
	return 0 - 1


# --- The structural assertions -------------------------------------------

# Walk PT_DYNAMIC for one entry's value (DT_REL=17, DT_RELA=7, ...);
# returns 0 when the tag is absent. The dynamic section lives in the text
# load, whose file offset equals vaddr - base, so it is read in place.
int wx_dyn_value(int tag):
	int d = wx_ph_find(2, 0)
	if (d < 0): return 0
	int entsize = 8
	if (wx_class == 2): entsize = 16
	int off = wx_ph_offset(d)
	int end = off + wx_ph_filesz(d)
	while (off < end):
		int t = wx_u32(off)
		if (wx_class == 2): t = wx_word(off)
		if (t == 0): return 0
		if (t == tag):
			if (wx_class == 2): return wx_word(off + 8)
			return wx_u32(off + 4)
		off = off + entsize
	return 0


# pie is 1 for a position-independent image (the x64 default): ET_DYN,
# with R_X86_64_RELATIVE relocations for its stored pointers next to the
# GOT and COPY ones; 0 for a fixed-address ET_EXEC image, which has none.
void wx_check_image(char* path, int expected_class, int pie):
	wx_load_image(path)

	# ELF identification.
	asserts(c"ELF magic", wx_u32(0) == 1179403647) /* 0x7f 'E' 'L' 'F' */
	wx_class = wx_u8(4)
	assert_equal(expected_class, wx_class)
	assert_equal(2 + pie, wx_u8(16)) /* e_type: ET_EXEC or ET_DYN */

	# Exactly two PT_LOADs: R+X text holding the entry point, R+W data at
	# base + 16MB. No load may be writable and executable at once.
	int text = wx_ph_find(1, 0)
	asserts(c"a first PT_LOAD exists", text >= 0)
	int data_seg = wx_ph_find(1, text + 1)
	asserts(c"a second PT_LOAD exists", data_seg >= 0)
	asserts(c"no third PT_LOAD", wx_ph_find(1, data_seg + 1) < 0)

	assert_equal(5, wx_ph_flags(text))     /* R+X */
	assert_equal(6, wx_ph_flags(data_seg)) /* R+W */

	# Entry point inside the text load; text maps the file head in place.
	asserts(c"entry in the R+X load", wx_entry() >= wx_ph_vaddr(text) && wx_entry() < wx_ph_vaddr(text) + wx_ph_memsz(text))
	assert_equal(0, wx_ph_offset(text))
	assert_equal(134512640, wx_ph_vaddr(text)) /* 0x08048000 */

	# Data load: mutable data at the fixed base 16MB above the image,
	# preceded by the whole GOT pages PT_GNU_RELRO covers;
	# page-congruent file offset (the loader requirement), and real
	# contents.
	int data_base = 134512640 + 16777216 /* 0x09048000 */
	int relro = wx_ph_find(1685382482, 0) /* PT_GNU_RELRO */
	asserts(c"a PT_GNU_RELRO header exists", relro >= 0)
	assert_equal(4, wx_ph_flags(relro)) /* R */
	assert_equal(wx_ph_vaddr(data_seg), wx_ph_vaddr(relro))
	assert_equal(wx_ph_offset(data_seg), wx_ph_offset(relro))
	assert_equal(data_base, wx_ph_vaddr(relro) + wx_ph_memsz(relro))
	assert_equal(0, wx_ph_memsz(relro) & 4095)
	asserts(c"RELRO covers at least one page", wx_ph_memsz(relro) >= 4096)
	assert_equal(wx_ph_memsz(relro), wx_ph_filesz(relro))
	assert_equal(0, (wx_ph_vaddr(data_seg) - wx_ph_offset(data_seg)) & 4095)
	asserts(c"data load is not empty", wx_ph_memsz(data_seg) > 0)
	asserts(c"data load is fully backed", wx_ph_filesz(data_seg) == wx_ph_memsz(data_seg))
	asserts(c"data bytes inside the file", wx_ph_offset(data_seg) + wx_ph_filesz(data_seg) <= wx_length)
	asserts(c"mutable data above the RELRO pages", wx_ph_memsz(data_seg) > wx_ph_memsz(relro))

	# Every loader-written relocation target (GOT slot, COPY space) lies
	# inside the R+W load: GOT slots (GLOB_DAT, type 6) in the RELRO
	# pages, COPY space (type 5) above them in the writable data. DT_RELA
	# (tag 7) on 64-bit, DT_REL (17) on 32-bit; entry sizes 24 and 8,
	# r_offset is the leading word of each, the type the low byte of
	# r_info after it.
	int rel_vaddr = wx_dyn_value(7)
	int rel_size = wx_dyn_value(8)
	int rel_ent = 24
	if (wx_class == 1):
		rel_vaddr = wx_dyn_value(17)
		rel_size = wx_dyn_value(18)
		rel_ent = 8
	asserts(c"dynamic relocations exist", rel_vaddr != 0 && rel_size > 0)
	int lo = wx_ph_vaddr(data_seg)
	int hi = lo + wx_ph_memsz(data_seg)
	int off = rel_vaddr - 134512640 /* text load: file offset == vaddr - base */
	int end = off + rel_size
	int checked = 0
	int relative = 0
	while (off < end):
		int target = wx_u32(off)
		if (wx_class == 2): target = wx_word(off)
		asserts(c"relocation targets the R+W load", target >= lo && target < hi)
		int rel_type = wx_u8(off + 4)          /* Elf32_Rel r_info */
		if (wx_class == 2): rel_type = wx_u8(off + 8)  /* Elf64_Rela r_info */
		if (rel_type == 6): asserts(c"GOT slot inside RELRO", target < data_base)
		else if (rel_type == 8):
			# R_X86_64_RELATIVE: a stored pointer the loader slides.
			# Only a PIE has them, and only in mutable data: no text
			# relocation, nothing in the read-only GOT pages.
			asserts(c"RELATIVE relocations only in a PIE", pie)
			asserts(c"RELATIVE target in mutable data", target >= data_base)
			relative = relative + 1
		else:
			assert_equal(5, rel_type)
			asserts(c"COPY space outside RELRO", target >= data_base)
		off = off + rel_ent
		checked = checked + 1
	asserts(c"at least three relocations checked", checked - relative >= 3)
	if (pie): asserts(c"a PIE relocates its stored pointers", relative > 0)

	# PT_GNU_STACK (0x6474e551): present, R+W, not executable.
	int gnu_stack = wx_ph_find(1685382481, 0)
	asserts(c"a PT_GNU_STACK header exists", gnu_stack >= 0)
	assert_equal(6, wx_ph_flags(gnu_stack)) /* R+W, no X */


# This test binary is itself a split image: a mutable global write + read
# proves the RW data segment is mapped and writable at run time.
int wx_test_global


void wx_check_global():
	wx_test_global = 7
	wx_test_global = wx_test_global * 6
	assert_equal(42, wx_test_global)


void test_own_global_write():
	wx_check_global()


void test_x64_image():
	wx_check_image(c"bin/elf_wx_segment_input64", 2, 1)


void test_x64_fixed_image():
	wx_check_image(c"bin/elf_wx_segment_input64_fixed", 2, 0)


void test_x86_image():
	wx_check_image(c"bin/elf_wx_segment_input32", 1, 0)


# --- Run time: this process's own mappings ---------------------------------

# The mapping's start address, parsed from a /proc/self/maps line.
int wx_maps_start(char* line):
	int v = 0
	int i = 0
	int c = line[0]
	while (((c >= '0') && (c <= '9')) || ((c >= 'a') && (c <= 'f'))):
		if (c <= '9'): v = (v << 4) + c - '0'
		else: v = (v << 4) + c - 'a' + 10
		i = i + 1
		c = line[i]
	return v


# The mapping's end address: the hex number after the '-'.
int wx_maps_end(char* line):
	int i = 0
	while (line[i] != '-'): i = i + 1
	return wx_maps_start(&line[i + 1])


# The four permission characters ("rw-p", ...) follow the first space.
char* wx_maps_perms(char* line):
	int i = 0
	while (line[i] != ' '): i = i + 1
	return &line[i + 1]


void test_runtime_maps_not_wx():
	wx_load_image(c"/proc/self/maps")
	char* maps = wx_bytes
	maps[wx_length - 1] = 0   /* the file ends in a newline */
	int seen_stack = 0
	int seen_data = 0
	int line = 0
	while (line < wx_length - 1):
		char* text = &maps[line]
		int end = line
		while ((maps[end] != 10) && (maps[end] != 0)): end = end + 1
		maps[end] = 0
		char* perms = wx_maps_perms(text)
		if ((perms[1] == 'w') && (perms[2] == 'x')):
			println(text)
			asserts(c"no mapping is writable and executable", 0)
		if (contains(text, c"[stack]") || contains(text, c"[heap]")):
			assert_strings_equal(c"rw-p", substring(perms, 0, 4))
			if (contains(text, c"[stack]")): seen_stack = 1
		# The R+W data load (no GOT here: static): the mapping that holds
		# a mutable global. In a fixed-address image it starts at the
		# data base, 0x09048000; a position-independent one (the x64
		# default) is slid, so it is found by address either way.
		int global_addr = cast(int, &wx_test_global)
		if ((wx_maps_start(text) <= global_addr) && (global_addr < wx_maps_end(text))):
			assert_strings_equal(c"rw-p", substring(perms, 0, 4))
			if (__word_size__ == 4): assert_equal(134512640 + 16777216, wx_maps_start(text))
			seen_data = 1
		line = end + 1
	asserts(c"the [stack] mapping was checked", seen_stack)
	asserts(c"the R+W data load was checked", seen_data)
