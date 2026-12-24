# wbuild: x64
# wbuild: step="bin/wv2 x86 tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_plain"
# wbuild: step="bin/wv2 x86 --reloc-selfcheck tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_moved"
# wbuild: step="cmp bin/reloc_selfcheck_plain bin/reloc_selfcheck_moved"
# wbuild: step="bin/reloc_selfcheck_moved"
# wbuild: step="bin/wv2 x64 tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_plain_64"
# wbuild: step="bin/wv2 x64 --reloc-selfcheck tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_moved_64"
# wbuild: step="cmp bin/reloc_selfcheck_plain_64 bin/reloc_selfcheck_moved_64"
# wbuild: step="bin/reloc_selfcheck_moved_64"
# wbuild: step="bin/wv2 x64 --no-pie tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_plain_nopie"
# wbuild: step="bin/wv2 x64 --no-pie --reloc-selfcheck tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_moved_nopie"
# wbuild: step="cmp bin/reloc_selfcheck_plain_nopie bin/reloc_selfcheck_moved_nopie"
# wbuild: step="bin/reloc_selfcheck_moved_nopie"
# wbuild: step="bin/wv2 x86 --no-dce tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_plain_kept"
# wbuild: step="bin/wv2 x86 --no-dce --reloc-selfcheck tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_moved_kept"
# wbuild: step="cmp bin/reloc_selfcheck_plain_kept bin/reloc_selfcheck_moved_kept"
# wbuild: step="bin/reloc_selfcheck_moved_kept"
# wbuild: step="bin/wv2 x64 --no-dce tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_plain_kept_64"
# wbuild: step="bin/wv2 x64 --no-dce --reloc-selfcheck tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_moved_kept_64"
# wbuild: step="cmp bin/reloc_selfcheck_plain_kept_64 bin/reloc_selfcheck_moved_kept_64"
# wbuild: step="bin/reloc_selfcheck_moved_kept_64"
# wbuild: step="bin/wv2 x86 --stats w.w -o bin/reloc_selfcheck_w"
# wbuild: step="bin/wv2 x86 --stats --reloc-selfcheck w.w -o bin/reloc_selfcheck_w_moved" expect_stderr="Functions laid out: kept "
# wbuild: step="cmp bin/reloc_selfcheck_w bin/reloc_selfcheck_w_moved"
# wbuild: step="bin/wv2 x64 w.w -o bin/reloc_selfcheck_w_64"
# wbuild: step="bin/wv2 x64 --reloc-selfcheck w.w -o bin/reloc_selfcheck_w_moved_64"
# wbuild: step="cmp bin/reloc_selfcheck_w_64 bin/reloc_selfcheck_w_moved_64"
# wbuild: step="bin/wv2 x64 --shared --reloc-selfcheck tests/reloc_selfcheck_test.w -o bin/reloc_selfcheck_rejected.so" expect_fail expect_stderr="--reloc-selfcheck requires an x86 or x64 Linux executable"
/*
Per-definition relocation records (docs/projects/dead_functions.md, unit
C2; code_generator/reloc.w, compiler/relocate.w).

--reloc-selfcheck emits padding in front of every function and then
takes it out again by moving each function down and repairing every
reference through the records. Each function therefore lands somewhere
other than where it was emitted, by a different distance than its
neighbours, and the image must still equal the one a plain compile
writes, byte for byte: any reference the records missed (a call, an
address taken, a pointer kept in data, a row of a debugging table) would
still hold the padded address and show up as a difference. The steps
above compare the two images for this program and for the compiler
itself, on x86 and x64 (position independent and --no-pie), and run the
moved programs. The plain compile drops the functions nothing reaches
(unit C3), so those pairs cover dropping as well as moving; the --no-dce
pairs compare against an image written with no records at all.

The program holds one of each kind of reference: direct calls forward
and backward, a call the compiler emits before it has seen the
definition, addresses taken into locals, struct fields and a global
initialiser, string literals of both kinds, a generator (whose body is
entered through a recorded address), a generic instantiation, a function
that is one asm block, and a defer.
*/
import lib.lib
import lib.assert
import lib.generator

type binary = fn(int, int) -> int


struct named_op:
	char* name
	binary* run


int add(int a, int b): return a + b


int sub(int a, int b): return a - b


int later(int n);


# Called before its definition: the call is linked on a chain the
# definition patches.
int earlier(int n):
	if (n <= 0): return 0
	return later(n - 1) + 1


int later(int n):
	if (n <= 0): return 0
	return earlier(n - 1) + 2


binary* chosen = sub


T largest[T](T a, T b):
	if (a > b): return a
	return b


generator int squares(int n):
	for i in range(n): yield i * i


int twice(int x):
	asm x86:
		"mov eax,[esp+4]"
		"add eax,eax"
		"ret"
	asm x64:
		"mov rax,[rsp+8]"
		"add rax,rax"
		"ret"
	return x + x


int deferred_total


void deferred_add(int n):
	defer deferred_total = deferred_total + n
	deferred_total = deferred_total * 2


int apply(binary* f, int a, int b): return f(a, b)


char* greeting(): return c"moved"


int main():
	asserts(c"direct call", add(2, 3) == 5)
	asserts(c"forward call chain", earlier(4) == 6)
	binary* local = add
	asserts(c"address in a local", local(20, 22) == 42)
	asserts(c"address as an argument", apply(sub, 9, 4) == 5)
	asserts(c"address in a global initialiser", chosen(9, 4) == 5)
	named_op op
	op.name = c"add"
	op.run = add
	asserts(c"address in a field", op.run(1, 1) == 2)
	asserts(c"c string literal", strcmp(greeting(), c"moved") == 0)
	string s = "moved twice"
	asserts(c"string literal", s.length == 11)
	asserts(c"generic instance", largest[int](3, 8) == 8)
	int total = 0
	generator* g = squares(5)
	while (gen_next(g)): total = total + gen_value(g)
	gen_free(g)
	asserts(c"generator body", total == 30)
	asserts(c"asm function", twice(21) == 42)
	deferred_total = 5
	deferred_add(3)
	asserts(c"defer", deferred_total == 13)
	println(c"reloc_selfcheck_test OK")
	return 0
