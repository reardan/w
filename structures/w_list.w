/*
Runtime for the built-in typed list[T] container.

The compiler lowers list syntax (new list[T], list[T]{...} literals,
l[index], l.push(v), l.pop(), l.length and for x in l) to these helpers.
Storage is byte-addressed: every element occupies element_size bytes, so
list[char] stays compact and wider element types keep their natural width.
Word-sized elements travel through the helpers as plain words; the
compiler loads and stores elements through __w_list_addr with the element
type's own width, so language semantics match slices and arrays.
*/
import lib.memory
import lib.stack_trace


struct __w_list:
	int capacity
	int length
	int element_size
	char* items


# Runtime trap output (issue #188): container misuse dies with a one-line
# diagnostic on stderr instead of a silent exit(1). write() is the syscall
# wrapper already reachable through lib.memory's import graph.
void __w_trap_cstr(char* s):
	int length = 0
	while (s[length]): length = length + 1
	write(2, s, length)


# Digits of v <= 0 (non-positive so the minimum word needs no negation),
# most significant first. No allocation: the out-of-memory trap prints
# through here.
void __w_trap_digits(int v):
	int q = v / 10
	if (q != 0): __w_trap_digits(q)
	int digit = '0' - (v - q * 10)
	write(2, cast(char*, &digit), 1)


void __w_trap_int(int value):
	if (value < 0):
		__w_trap_cstr(c"-")
		__w_trap_digits(value)
	else: __w_trap_digits(0 - value)


void __w_trap(char* message):
	__w_trap_cstr(message)
	__w_trap_cstr(c"\n")
	print_stack_trace()
	exit(1)


void __w_list_index_trap(char* what, int index, int length):
	__w_trap_cstr(what)
	__w_trap_cstr(c": index ")
	__w_trap_int(index)
	__w_trap_cstr(c", length ")
	__w_trap_int(length)
	__w_trap_cstr(c"\n")
	print_stack_trace()
	exit(1)


# Compiler-emitted bounds checks (issue #228): array/slice/string indexing
# and slicing call this when a check fails (grammar/postfix_expr.w lowers
# the failing branch to a call here), so the failure prints what trapped
# instead of dying on a bare int3/brk #0. For a range check the reported
# pair is the offending bound and the limit it violated (for start > end
# that is the end bound, not the buffer length). Never returns.
void __w_bounds_trap(int index, int length):
	__w_list_index_trap(c"index out of range", index, length)


# Compiler-emitted division checks (--div-check=on, the default;
# docs/projects/division_check.md): an integer '/' or '%' whose divisor
# is zero calls this instead of dividing, so the failure is one message
# and one exit status on every target, where the hardware would raise
# SIGFPE (x86, x64), yield 0 (arm64) or trap without a message (wasm).
# Never returns.
void __w_div_trap():
	__w_trap_cstr(c"division by zero\n")
	print_stack_trace()
	exit(1)


# Compiler-emitted contract checks (--contracts=on, the default;
# docs/projects/contracts.md): a 'requires' or 'ensures' clause whose
# expression is false calls this with its report, built at compile
# time: the clause's kind and source text, then the function, the file
# and the clause's line. Never returns.
void __w_contract_trap(char* message):
	__w_trap_cstr(message)
	__w_trap_cstr(c"\n")
	print_stack_trace()
	exit(1)


# Compiler-emitted overflow checks (--overflow=trap;
# docs/projects/overflow_trap.md), one helper per kind of check so a
# call site passes no argument: signed '+', '-', '*' and unary minus
# whose result leaves the word, a computed value stored into a narrower
# integer type that cannot hold it, a shift count that is negative or
# not below the word's width, and the minimum value divided by -1.
# Each prints its message and the stack trace and exits like the bounds
# and division traps. Never return.
void __w_overflow_trap_add():
	__w_trap_cstr(c"integer overflow: add\n")
	print_stack_trace()
	exit(1)


void __w_overflow_trap_sub():
	__w_trap_cstr(c"integer overflow: subtract\n")
	print_stack_trace()
	exit(1)


void __w_overflow_trap_mul():
	__w_trap_cstr(c"integer overflow: multiply\n")
	print_stack_trace()
	exit(1)


void __w_overflow_trap_neg():
	__w_trap_cstr(c"integer overflow: negate\n")
	print_stack_trace()
	exit(1)


void __w_overflow_trap_narrow():
	__w_trap_cstr(c"integer overflow: value does not fit the destination type\n")
	print_stack_trace()
	exit(1)


void __w_overflow_trap_shift():
	__w_trap_cstr(c"integer overflow: shift count out of range\n")
	print_stack_trace()
	exit(1)


void __w_overflow_trap_div():
	__w_trap_cstr(c"integer overflow: division of the minimum value by -1\n")
	print_stack_trace()
	exit(1)


# new type[count] with a negative or implausibly large element count
# (grammar/unary_expression.w). Never returns.
void __w_alloc_trap(int length, int limit):
	__w_trap_cstr(c"array length out of range: length ")
	__w_trap_int(length)
	__w_trap_cstr(c", limit ")
	__w_trap_int(limit)
	__w_trap_cstr(c"\n")
	print_stack_trace()
	exit(1)


# Allocation safety (issue #530) for compiler-emitted 'new' and the
# container runtime: a null allocation dies with a one-line diagnostic
# instead of a segfault at address 0, and size arithmetic that would
# overflow the word dies before it can wrap into a tiny block. Never
# returns. The out-of-memory trap prints no stack trace: the
# symbolizer allocates, and the heap is exactly what just ran out.
void __w_oom_trap(int size):
	__w_trap_cstr(c"out of memory: allocation of ")
	__w_trap_int(size)
	__w_trap_cstr(c" bytes failed\n")
	exit(1)


void __w_size_overflow_trap(int a, char* op, int b):
	__w_trap_cstr(c"allocation size overflow: ")
	__w_trap_int(a)
	__w_trap_cstr(op)
	__w_trap_int(b)
	__w_trap_cstr(c"\n")
	print_stack_trace()
	exit(1)


# Largest positive word (2^31 - 1 or 2^63 - 1), built at run time.
int __w_word_max():
	int top = 1 << (__word_size__ * 8 - 1)
	return ~top


# a * b for non-negative sizes; traps on a negative operand or overflow.
int __w_size_mul(int a, int b):
	if ((a < 0) || (b < 0)): __w_size_overflow_trap(a, c" * ", b)
	if (a == 0): return 0
	# The word maximum is spelled inline rather than through
	# __w_word_max(): these helpers sit on every container growth path.
	if (b > (~(1 << (__word_size__ * 8 - 1))) / a): __w_size_overflow_trap(a, c" * ", b)
	return a * b


# a + b for non-negative sizes; traps on a negative operand or overflow.
# With both operands non-negative the sum overflows the word exactly when
# the wrapped two's-complement sum comes out negative, so one sign test
# of a | b | sum covers both trap conditions.
int __w_size_add(int a, int b): # overflow: wrap (the wrapped sum is the test)
	int sum = a + b
	if ((a | b | sum) < 0): __w_size_overflow_trap(a, c" + ", b)
	return sum


# Growth target for a container holding capacity slots that needs at
# least needed: double, unless doubling would overflow or fall short.
int __w_grow_capacity(int capacity, int needed):
	if (capacity > (~(1 << (__word_size__ * 8 - 1))) / 2): return needed
	int doubled = capacity * 2
	if (doubled < needed): return needed
	return doubled


# malloc that never returns null.
void* __w_alloc(int size):
	void* p = malloc(size)
	if (p == 0): __w_oom_trap(size)
	return p


# realloc that never returns null.
char* __w_realloc(void* old, int oldlen, int newlen):
	char* p = realloc(old, oldlen, newlen)
	if (p == 0): __w_oom_trap(newlen)
	return p


# 'new T' and 'new T[n]' (grammar/unary_expression.w,
# code_generator/expression_ast.w): size bytes, zeroed, never null.
void* __w_new_object(int size):
	char* p = cast(char*, __w_alloc(size))
	int words = size / __word_size__
	int* w = cast(int*, p)
	int i = 0
	while (i < words):
		w[i] = 0
		i = i + 1
	i = words * __word_size__
	while (i < size):
		p[i] = 0
		i = i + 1
	return p


__w_list* __w_list_new(int element_size):
	if (element_size <= 0): __w_trap(c"list element size must be positive")
	int capacity = 8
	__w_list* list = cast(__w_list*, __w_alloc(4 * __word_size__))
	list.capacity = capacity
	list.length = 0
	list.element_size = element_size
	list.items = cast(char*, __w_alloc(__w_size_mul(capacity, element_size)))
	return list


void __w_list_ensure(__w_list* list, int extra):
	int needed = __w_size_add(list.length, extra)
	if (needed > list.capacity):
		int new_capacity = __w_grow_capacity(list.capacity, needed)
		int new_bytes = __w_size_mul(new_capacity, list.element_size)
		# oldlen is the allocation size (capacity * element_size), not
		# the populated prefix — see structures/string.w string_reserve.
		list.items = __w_realloc(list.items, list.capacity * list.element_size, new_bytes)
		list.capacity = new_capacity


# Address of element index; the compiler reads and writes elements through
# this so l[i] is a normal lvalue of the element type. A negative index
# counts from the end (l[-1] is the last element, l[-length] the first,
# issue #360); out of range still traps reporting the index as written.
char* __w_list_addr(__w_list* list, int index):
	int i = index
	if (i < 0): i = i + list.length
	if (i < 0): __w_list_index_trap(c"list index out of range", index, list.length)
	if (i >= list.length): __w_list_index_trap(c"list index out of range", index, list.length)
	return list.items + i * list.element_size


void __w_list_store_word(char* addr, int element_size, int value): # overflow: wrap (stores the value's low bytes: a narrow element, a float32's bits)
	if (element_size == 1): addr[0] = value
	else if (element_size == 2):
		int16* addr16 = cast(int16*, addr)
		addr16[0] = value
	else if (element_size == 4):
		int32* addr32 = cast(int32*, addr)
		addr32[0] = value
	else:
		int* addr_word = cast(int*, addr)
		addr_word[0] = value


int __w_list_load_word(char* addr, int element_size):
	if (element_size == 1): return addr[0]
	if (element_size == 2):
		int16* addr16 = cast(int16*, addr)
		return addr16[0]
	if (element_size == 4):
		int32* addr32 = cast(int32*, addr)
		return addr32[0]
	int* addr_word = cast(int*, addr)
	return addr_word[0]


void __w_list_push(__w_list* list, int value):
	__w_list_ensure(list, 1)
	__w_list_store_word(list.items + list.length * list.element_size, list.element_size, value)
	list.length = list.length + 1


# Aggregate elements (structs) are copied by address: push copies
# element_size bytes from src into the new slot.
void __w_list_push_bytes(__w_list* list, char* src):
	__w_list_ensure(list, 1)
	char* dst = list.items + list.length * list.element_size
	for i in range(list.element_size): dst[i] = src[i]
	list.length = list.length + 1


int __w_list_pop(__w_list* list):
	if (list.length == 0): __w_trap(c"pop on empty list")
	list.length = list.length - 1
	return __w_list_load_word(list.items + list.length * list.element_size, list.element_size)


# Aggregate pop: returns the address of the removed element's bytes. The
# storage stays valid until the next push reuses the slot, so callers must
# copy before mutating the list.
char* __w_list_pop_addr(__w_list* list):
	if (list.length == 0): __w_trap(c"pop on empty list")
	list.length = list.length - 1
	return list.items + list.length * list.element_size


void __w_list_clear(__w_list* list):
	list.length = 0


# Removes the element at index, shifting the tail left.
void __w_list_remove(__w_list* list, int index):
	if (index < 0): __w_list_index_trap(c"list remove index out of range", index, list.length)
	if (index >= list.length):
		__w_list_index_trap(c"list remove index out of range", index, list.length)
	char* dst = list.items + index * list.element_size
	int tail_bytes = (list.length - index - 1) * list.element_size
	for i in range(tail_bytes): dst[i] = dst[i + list.element_size]
	list.length = list.length - 1


# Opens a hole at index (0..length inclusive) and returns its address.
char* __w_list_insert_slot(__w_list* list, int index):
	if (index < 0): __w_list_index_trap(c"list insert index out of range", index, list.length)
	if (index > list.length):
		__w_list_index_trap(c"list insert index out of range", index, list.length)
	__w_list_ensure(list, 1)
	char* base = list.items + index * list.element_size
	int i = (list.length - index) * list.element_size
	while (i > 0):
		i = i - 1
		base[i + list.element_size] = base[i]
	list.length = list.length + 1
	return base


void __w_list_insert(__w_list* list, int index, int value):
	char* slot = __w_list_insert_slot(list, index)
	__w_list_store_word(slot, list.element_size, value)


# Aggregate insert: copies element_size bytes from src into the new slot.
void __w_list_insert_bytes(__w_list* list, int index, char* src):
	char* slot = __w_list_insert_slot(list, index)
	for i in range(list.element_size): slot[i] = src[i]


# Word-compared membership scan for scalar elements.
int __w_list_contains(__w_list* list, int value):
	int i = 0
	while (i < list.length):
		if (__w_list_load_word(list.items + i * list.element_size, list.element_size) == value):
			return 1
		i = i + 1
	return 0


# Content-compared membership for char* elements, matching how map and
# set keys compare C strings by contents.
int __w_list_contains_cstr(__w_list* list, int value):
	char* wanted = cast(char*, value)
	int i = 0
	while (i < list.length):
		char* element = cast(char*, __w_list_load_word(list.items + i * list.element_size, list.element_size))
		int j = 0
		while ((element[j] != 0) && (element[j] == wanted[j])): j = j + 1
		if (element[j] == wanted[j]): return 1
		i = i + 1
	return 0


int __w_list_iter_begin(__w_list* list):
	return 0


# Do not mutate the list while iterating.
int __w_list_iter_done(__w_list* list, int cursor):
	return cursor >= list.length


int __w_list_iter_next(__w_list* list, int cursor):
	return cursor + 1


int __w_list_iter_value(__w_list* list, int cursor):
	if (cursor >= list.length):
		__w_list_index_trap(c"list iterator out of range", cursor, list.length)
	return __w_list_load_word(list.items + cursor * list.element_size, list.element_size)


# Two-variable list iteration ("for i, x in l", issue #360): the cursor
# is the element index, exposed through the same accessor shape the
# other iter helpers have so for_cursor_loop can bind it to the first
# loop variable.
int __w_list_iter_index(__w_list* list, int cursor):
	return cursor


# Copy n bytes; staging for aggregate sort_by and reverse.
void __w_list_copy_bytes(char* dst, char* src, int n):
	for i in range(n): dst[i] = src[i]


# l[start:end] copies the selected range into a NEW list (issue #360).
# Copy semantics, like Python: a view would dangle when the source
# reallocs on push. Negative bounds count from the end like l[-1];
# has_end = 0 means the end was omitted (l[i:] / l[:]) and defaults to
# the length. After normalization the range must satisfy
# 0 <= start <= end <= length or the slice traps like buffer slicing
# (the reported pair is the offending bound and the limit it violated;
# for start > end both are reported normalized).
__w_list* __w_list_slice(__w_list* list, int start, int end, int has_end):
	int length = list.length
	int s = start
	if (s < 0): s = s + length
	int e = end
	if (has_end == 0): e = length
	else if (e < 0): e = e + length
	if (s < 0): __w_list_index_trap(c"list slice out of range", start, length)
	if (e < 0): __w_list_index_trap(c"list slice out of range", end, length)
	if (e > length): __w_list_index_trap(c"list slice out of range", end, length)
	if (s > e): __w_list_index_trap(c"list slice out of range", s, e)
	__w_list* result = __w_list_new(list.element_size)
	int count = e - s
	if (count > 0):
		__w_list_ensure(result, count)
		__w_list_copy_bytes(result.items, list.items + s * list.element_size, count * list.element_size)
		result.length = count
	return result


# Scalar ordering for sort/count/index: kind 1 compares words (signed),
# kind 2 compares char* contents like map and set keys. Negative, zero
# or positive like strcmp.
int __w_list_compare_values(int a, int b, int kind):
	if (kind == 2):
		char* sa = cast(char*, a)
		char* sb = cast(char*, b)
		int j = 0
		while ((sa[j] != 0) && (sa[j] == sb[j])): j = j + 1
		return sa[j] - sb[j]
	if (a < b): return 0 - 1
	if (a > b): return 1
	return 0


# Sort comparison modes for __w_list_merge_sort: compare the keys
# list's scalar words with __w_list_compare_values (arg is the kind; keys
# may be the list itself), call a comparator on element values, or call
# a comparator on element addresses.
const int __w_sort_by_kind = 0
const int __w_sort_by_value = 1
const int __w_sort_by_addr = 2


type __arg_callback = fn(int, int) -> int


int __w_list_sort_compare(__w_list* list, __w_list* keys, int mode, int arg, int a, int b):
	if (mode == __w_sort_by_kind):
		int ka = __w_list_load_word(keys.items + a * keys.element_size, keys.element_size)
		int kb = __w_list_load_word(keys.items + b * keys.element_size, keys.element_size)
		return __w_list_compare_values(ka, kb, arg)
	if (mode == __w_sort_by_value):
		int va = __w_list_load_word(list.items + a * list.element_size, list.element_size)
		int vb = __w_list_load_word(list.items + b * list.element_size, list.element_size)
		return (cast(__arg_callback*, arg))(va, vb)
	return (cast(__arg_callback*, arg))(cast(int, list.items + a * list.element_size), cast(int, list.items + b * list.element_size))


# Moves list (and keys, when it is a separate list) into the order given
# by perm: slot k receives the element that was at perm[k].
void __w_list_apply_permutation(__w_list* list, int* perm):
	int size = list.element_size
	char* staged = cast(char*, __w_alloc(__w_size_mul(list.length, size)))
	int k = 0
	if (size == __word_size__):
		# Word-sized elements: move whole words, no per-element call.
		int* from = cast(int*, list.items)
		int* to = cast(int*, staged)
		while (k < list.length):
			to[k] = from[perm[k]]
			k = k + 1
		k = 0
		while (k < list.length):
			from[k] = to[k]
			k = k + 1
		free(staged)
		return
	while (k < list.length):
		__w_list_copy_bytes(staged + k * size, list.items + perm[k] * size, size)
		k = k + 1
	__w_list_copy_bytes(list.items, staged, list.length * size)
	free(staged)


# __w_list_merge_sort's passes for the common by-kind case whose keys
# are word-sized (list.sort() / l.sorted() on int, pointer and char*
# lists, sort_by keys of word type): the same merge order and tie rule
# as the generic loop, with the keys read directly as words and the
# __w_list_compare_values comparison done inline instead of three calls
# per comparison. Returns whichever of perm / tmp holds the result.
int* __w_list_merge_words(int* perm, int* tmp, int n, int* key_words, int kind):
	int width = 1
	while (width < n):
		int lo = 0
		while (lo < n):
			int mid = lo + width
			if (mid > n): mid = n
			int hi = mid + width
			if (hi > n): hi = n
			int i = lo
			int j = mid
			int out = lo
			while (out < hi):
				int take_left = 0
				if (i < mid):
					if (j >= hi): take_left = 1
					else:
						int a = key_words[perm[i]]
						int b = key_words[perm[j]]
						if (kind == 2):
							char* sa = cast(char*, a)
							char* sb = cast(char*, b)
							int c = 0
							while ((sa[c] != 0) && (sa[c] == sb[c])): c = c + 1
							take_left = (sa[c] - sb[c]) <= 0
						else: take_left = a <= b
				if (take_left):
					tmp[out] = perm[i]
					i = i + 1
				else:
					tmp[out] = perm[j]
					j = j + 1
				out = out + 1
			lo = hi
		int* swap = perm
		perm = tmp
		tmp = swap
		width = width * 2
	return perm


# Stable bottom-up merge sort (issue #528; the lib/byte_map.w
# byte_map_sorted scheme): O(n log n) comparisons for every sort flavour.
# It sorts a permutation of indices, so elements never move while the
# comparator runs (aggregate comparators see addresses inside the list),
# then permutes list and keys once. Ties keep their original order: the
# left run wins whenever compare(left, right) <= 0.
void __w_list_merge_sort(__w_list* list, __w_list* keys, int mode, int arg):
	int n = list.length
	if (n < 2): return
	int* perm = cast(int*, __w_alloc(__w_size_mul(n, __word_size__)))
	int* tmp = cast(int*, __w_alloc(__w_size_mul(n, __word_size__)))
	int k = 0
	while (k < n):
		perm[k] = k
		k = k + 1
	if ((mode == __w_sort_by_kind) && (keys.element_size == __word_size__)):
		int* sorted = __w_list_merge_words(perm, tmp, n, cast(int*, keys.items), arg)
		if (sorted != perm):
			tmp = perm
			perm = sorted
		__w_list_apply_permutation(list, perm)
		if (keys != list): __w_list_apply_permutation(keys, perm)
		free(perm)
		free(tmp)
		return
	int width = 1
	while (width < n):
		int lo = 0
		while (lo < n):
			int mid = lo + width
			if (mid > n): mid = n
			int hi = mid + width
			if (hi > n): hi = n
			int i = lo
			int j = mid
			int out = lo
			while (out < hi):
				if ((i < mid) && ((j >= hi) || (__w_list_sort_compare(list, keys, mode, arg, perm[i], perm[j]) <= 0))):
					tmp[out] = perm[i]
					i = i + 1
				else:
					tmp[out] = perm[j]
					j = j + 1
				out = out + 1
			lo = hi
		int* swap = perm
		perm = tmp
		tmp = swap
		width = width * 2
	__w_list_apply_permutation(list, perm)
	if (keys != list): __w_list_apply_permutation(keys, perm)
	free(perm)
	free(tmp)


# Stable in-place sort over scalar slots (kind as in
# __w_list_compare_values).
void __w_list_sort(__w_list* list, int kind):
	__w_list_merge_sort(list, list, __w_sort_by_kind, kind)


# Stable sort with a caller-provided comparator (negative/zero/positive
# like strcmp). Scalar elements: the comparator receives element values.
void __w_list_sort_by(__w_list* list, int comparator):
	__w_list_merge_sort(list, list, __w_sort_by_value, comparator)


# Aggregate variant: the comparator receives element ADDRESSES.
void __w_list_sort_by_addr(__w_list* list, int comparator):
	__w_list_merge_sort(list, list, __w_sort_by_addr, comparator)


# Fresh list holding the same element bytes; staging for the
# non-mutating sorts below.
__w_list* __w_list_copy(__w_list* list):
	__w_list* result = __w_list_new(list.element_size)
	__w_list_ensure(result, list.length)
	__w_list_copy_bytes(result.items, list.items, list.length * list.element_size)
	result.length = list.length
	return result


# Non-mutating sorts (issue #360): copy the list, then reuse the
# in-place sorts on the copy.
__w_list* __w_list_sorted(__w_list* list, int kind):
	__w_list* result = __w_list_copy(list)
	__w_list_sort(result, kind)
	return result


__w_list* __w_list_sorted_by(__w_list* list, int comparator):
	__w_list* result = __w_list_copy(list)
	__w_list_sort_by(result, comparator)
	return result


type __f_callback = fn(int) -> int
type __reduce_callback = fn(int, int) -> int


__w_list* __w_list_sorted_by_addr(__w_list* list, int comparator):
	__w_list* result = __w_list_copy(list)
	__w_list_sort_by_addr(result, comparator)
	return result


# New list of f(x) for every x; the compiler passes the result element
# size because f may map to a different scalar type.
__w_list* __w_list_map(__w_list* list, int f, int result_element_size):
	__w_list* result = __w_list_new(result_element_size)
	int i = 0
	while (i < list.length):
		int value = __w_list_load_word(list.items + i * list.element_size, list.element_size)
		__w_list_push(result, (cast(__f_callback*, f))(value))
		i = i + 1
	return result


# New list of the x where f(x) is true.
__w_list* __w_list_filter(__w_list* list, int f):
	__w_list* result = __w_list_new(list.element_size)
	int i = 0
	while (i < list.length):
		int value = __w_list_load_word(list.items + i * list.element_size, list.element_size)
		if ((cast(__f_callback*, f))(value)): __w_list_push(result, value)
		i = i + 1
	return result


# Left fold: f(f(f(init, x0), x1), x2)...
int __w_list_reduce(__w_list* list, int f, int init):
	int acc = init
	int i = 0
	while (i < list.length):
		acc = (cast(__reduce_callback*, f))(acc, __w_list_load_word(list.items + i * list.element_size, list.element_size))
		i = i + 1
	return acc


int __w_list_sum(__w_list* list):
	int total = 0
	int i = 0
	while (i < list.length):
		total = total + __w_list_load_word(list.items + i * list.element_size, list.element_size)
		i = i + 1
	return total


int __w_list_min(__w_list* list):
	if (list.length == 0): __w_trap(c"min on empty list")
	int best = __w_list_load_word(list.items, list.element_size)
	int i = 1
	while (i < list.length):
		int value = __w_list_load_word(list.items + i * list.element_size, list.element_size)
		if (value < best): best = value
		i = i + 1
	return best


int __w_list_max(__w_list* list):
	if (list.length == 0): __w_trap(c"max on empty list")
	int best = __w_list_load_word(list.items, list.element_size)
	int i = 1
	while (i < list.length):
		int value = __w_list_load_word(list.items + i * list.element_size, list.element_size)
		if (value > best): best = value
		i = i + 1
	return best


# In-place reversal, any element size (structs included).
void __w_list_reverse(__w_list* list):
	if (list.length < 2): return;
	char* temp = cast(char*, __w_alloc(list.element_size))
	int i = 0
	int j = list.length - 1
	while (i < j):
		char* a = list.items + i * list.element_size
		char* b = list.items + j * list.element_size
		__w_list_copy_bytes(temp, a, list.element_size)
		__w_list_copy_bytes(a, b, list.element_size)
		__w_list_copy_bytes(b, temp, list.element_size)
		i = i + 1
		j = j - 1
	free(temp)


int __w_list_count(__w_list* list, int value, int kind):
	int total = 0
	int i = 0
	while (i < list.length):
		int element = __w_list_load_word(list.items + i * list.element_size, list.element_size)
		if (__w_list_compare_values(element, value, kind) == 0): total = total + 1
		i = i + 1
	return total


# First index holding the value, or -1.
int __w_list_index(__w_list* list, int value, int kind):
	int i = 0
	while (i < list.length):
		int element = __w_list_load_word(list.items + i * list.element_size, list.element_size)
		if (__w_list_compare_values(element, value, kind) == 0):
			return i
		i = i + 1
	return 0 - 1


# it-expression support (l.map(it * 2), l.filter(it > 0), ...; see
# list_it_method in grammar/list_builtin.w). The compiler evaluates the
# expression inline for every element and collects the results into a
# "keys" list whose element size is only known once the expression has
# been parsed, so the list is created lazily on the first push and by
# __w_list_or_new after the loop (an empty source list). The trailing
# helpers then combine the source list with its keys.
__w_list* __w_list_or_new(__w_list* list, int element_size):
	if (cast(int, list) == 0): return __w_list_new(element_size)
	return list


__w_list* __w_list_push_lazy(__w_list* list, int value, int element_size):
	list = __w_list_or_new(list, element_size)
	__w_list_push(list, value)
	return list


# The elements whose key is nonzero, in order (any element size).
__w_list* __w_list_filter_keys(__w_list* list, __w_list* keys):
	__w_list* result = __w_list_new(list.element_size)
	int i = 0
	while (i < list.length):
		if (__w_list_load_word(keys.items + i * keys.element_size, keys.element_size)):
			__w_list_push_bytes(result, list.items + i * list.element_size)
		i = i + 1
	return result


# Truthiness summary of the keys: mode 0 counts the nonzero keys, 1 is
# any (0/1), 2 all (0/1), 3 the first nonzero index or -1.
int __w_list_truth(__w_list* keys, int mode):
	int total = 0
	int i = 0
	while (i < keys.length):
		if (__w_list_load_word(keys.items + i * keys.element_size, keys.element_size)):
			if (mode == 3):
				return i
			total = total + 1
		i = i + 1
	if (mode == 1): return total > 0
	if (mode == 2):
		return total == keys.length
	if (mode == 3): return 0 - 1
	return total


# Stable in-place sort of list by its parallel keys (kind as in
# __w_list_compare_values); keys are reordered alongside.
void __w_list_sort_keys(__w_list* list, __w_list* keys, int kind):
	__w_list_merge_sort(list, keys, __w_sort_by_kind, kind)


__w_list* __w_list_sorted_keys(__w_list* list, __w_list* keys, int kind):
	__w_list* result = __w_list_copy(list)
	__w_list_sort_keys(result, keys, kind)
	return result


# Index of the first smallest (flags bit 2 clear) or first largest key;
# the low bits are the compare kind. Traps on an empty list.
int __w_list_best_key(__w_list* keys, int flags):
	if (keys.length == 0): __w_trap(c"min_by/max_by on empty list")
	int kind = flags & 3
	int best = 0
	int i = 1
	while (i < keys.length):
		int c = __w_list_compare_values(__w_list_load_word(keys.items + i * keys.element_size, keys.element_size), __w_list_load_word(keys.items + best * keys.element_size, keys.element_size), kind)
		if (flags & 4): c = 0 - c
		if (c < 0): best = i
		i = i + 1
	return best


# Non-mutating reversal (l.reversed()).
__w_list* __w_list_reversed(__w_list* list):
	__w_list* result = __w_list_copy(list)
	__w_list_reverse(result)
	return result


# Releases the backing storage and the header. Element POINTERS are not
# chased: freeing pointed-to elements stays the caller's job. Using the
# list after free() is caller error (the lib/memory.w free contract);
# as a cheap best-effort safety the header is zeroed first — the
# freelist backend only rewrites the block's own header words on free,
# so until the block is reused a stale .length reads 0 and stale
# indexing/pop traps instead of returning plausible garbage (the debug
# backend unmaps the page, so any stale use faults outright).
void __w_list_free(__w_list* list):
	free(list.items)
	list.capacity = 0
	list.length = 0
	list.element_size = 0
	list.items = 0
	free(list)
