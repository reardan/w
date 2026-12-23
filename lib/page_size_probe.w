# The per-target half of lib/page_size.w on the AArch64 targets, where
# the kernel picks the page size (Linux, Android, macOS, iOS).
# lib/page_size.w imports this file through
# lib/__arch__/<target>/page_size.w, after runtime_page_size_cached and
# the auxv reader are defined: it is not a module of its own.


# Only Android startup calls this: Darwin appends an apple vector here,
# and Windows/Wasm do not provide the Linux initial-stack contract.
void runtime_page_size_init(int* envp):
	if (os_android() == 0): return
	int i = 0
	while (envp[i] != 0): i = i + 1
	runtime_page_size_cached = runtime_page_size_from_auxv(envp + (i + 1) * __word_size__)


# Darwin lacks procfs; the mmap probe works there.
int runtime_page_size_probe():
	int fd = open(c"/proc/self/auxv", 0, 0)
	if (fd >= 0):
		int[2] entry
		while (read(fd, cast(char*, &entry[0]), 2 * __word_size__) == 2 * __word_size__):
			if (entry[0] == 0): break
			if ((entry[0] == 6) && runtime_page_size_valid(entry[1])):
				runtime_page_size_cached = entry[1]
				break
		close(fd)
	if (runtime_page_size_cached != 0): return runtime_page_size_cached
	int region = mmap(0, 131072, 3, 34)
	if ((region < 0) && (region > -4096)): return 65536
	int size = 4096
	while (size < 65536):
		if (mprotect(region + size, size, 3) == 0): break
		size = size * 2
	munmap(region, 131072)
	runtime_page_size_cached = size
	return size
