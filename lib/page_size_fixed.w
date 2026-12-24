# The per-target half of lib/page_size.w on a target where the runtime
# works in 4096-byte pages (x86, x64, win64, wasm): nothing to read at
# start-up and nothing to probe. lib/page_size.w imports this file
# through lib/__arch__/<target>/page_size.w: it is not a module of its
# own.
void runtime_page_size_init(int* envp):
	return;


int runtime_page_size_probe():
	return 4096
