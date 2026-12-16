# Indexing a sized integer used to read through its value as an address
# ('int32* p; p[0][0]' compiled silently and segfaulted); only pointers,
# arrays, containers and the legacy untyped word take an index
# (grammar/type_check.w, index_base_rejected).
# expect_fail
# expect_stderr: error: cannot index a value of type 'int32'; only pointers, arrays and containers take [index]
int f():
	int32 x = 3
	int32* p = &x
	return p[0][0]


int main():
	return f()
