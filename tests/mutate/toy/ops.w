# Lines for 'bin/wmutate sites' (wmutate_test): what the operator table
# must and must not touch. The a == b in this comment is not code.
import lib.lib


type binary = fn(int, int) -> int


int ops_strings(int a):
	char* text = c"a == b && c < d"   # nor is x != y here
	if (text[0] == '<'): return 1
	/* a block comment: a >= b || c + d */
	return a << 2


int ops_unary(int a):
	int negative = -1
	if (a < negative): return -a
	return a - negative


void ops_void(int a):
	if (a == 0): return
	println(c"0 + 1")


int ops_chain(int a):
	if (a > 3): return 3
	else: return a
