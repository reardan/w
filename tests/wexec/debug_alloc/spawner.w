# Fixture of wexec_debug_alloc_test: a program that starts another one.
# --debug-alloc leaves it on the free list, because the child would
# inherit W_DEBUG_ALLOC; both lines must say "free list".
import lib.lib
import lib.memory
import lib.process


int main(int argc, char** argv):
	free(malloc(8))
	if (malloc_debug_mode): println(c"spawner: debug allocator")
	else: println(c"spawner: free list")
	char** child = strv_new(3)
	strv_set(child, 0, c"bin/wexec_debug_alloc_probe")
	strv_set(child, 1, c"child")
	process_result* result = process_run(c"bin/wexec_debug_alloc_probe", child, 0, 0, 10000)
	if (result == 0): return 1
	print(result.stdout_text)
	return result.status
