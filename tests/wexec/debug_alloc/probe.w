# Fixture of wexec_debug_alloc_test: prints which allocator backend the
# process selected, after a label naming the manifest step that ran it.
import lib.lib
import lib.memory


int main(int argc, char** argv):
	free(malloc(8))
	if (argc > 1):
		print(argv[1])
		print(c": ")
	if (malloc_debug_mode): println(c"debug allocator")
	else: println(c"free list")
	return 0
