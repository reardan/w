# Kernel page size, without depending on malloc or lib.lib (_main).
# Linux supplies AT_PAGESZ in auxv after the initial envp vector. Reading
# /proc/self/auxv also supports programs that provide their own _main.
# An mmap probe is the fallback when procfs is unavailable. Every probe
# stays inside one owned mapping; mprotect rejects unaligned addresses.
#
# Only the AArch64 targets have a page size to find out (4, 16 or 64 KB),
# so the start-up read and the probe are per target
# (lib/page_size_probe.w); everywhere else the page is 4096 bytes and
# the image carries neither (lib/page_size_fixed.w).
import lib.linux


int runtime_page_size_cached


int runtime_page_size_valid(int size):
	return (size >= 4096) && (size <= 65536) && ((size & (size - 1)) == 0)


int runtime_page_size_from_auxv(int* entries):
	int i = 0
	while (entries[i] != 0):
		if (entries[i] == 6):
			if (runtime_page_size_valid(entries[i + 1])): return entries[i + 1]
			return 0
		i = i + 2
	return 0


# runtime_page_size_init(envp), called by _main, and
# runtime_page_size_probe(), the answer when nothing is cached.
import lib.__arch__.page_size


int runtime_page_size():
	if (runtime_page_size_cached != 0): return runtime_page_size_cached
	return runtime_page_size_probe()
