# The Mach-O half of lib/stack_trace.w on a target whose images are never
# Mach-O (Linux, Android, Windows, wasm): nothing to parse, so st_init
# leaves the state at -1 for a Mach-O header and no function is found.
# The reader itself is lib/darwin/stack_trace_macho.w.
void st_init_macho(int base):
	return;


int st_macho_func_entry(int pc):
	return 0
