/*
Generic ring-buffer deque (issue #360). Not auto-imported: ordinary
'import structures.deque'.

deque[T] stores its elements in a circular growable array: push and
pop at either end are O(1) amortized, indexed access O(1). Growth
doubles the buffer and linearizes the contents. Element count reads as
d.length, matching the built-in containers' .length convention.

Payload policy: keep T word-sized (int, char, bool, pointers) like
wresult[T] (lib/result.w); put aggregates behind a pointer.

Iteration: 'for T x in d' walks front to back. Do not mutate the deque
while iterating.

Traps: a pop or a peek has the precondition 'requires d.length > 0',
so on an empty deque it stops with "requires failed: d.length > 0", the
function, and a stack trace (docs/projects/contracts.md;
--contracts=off removes the check, as --bounds=off does for a list).
deque_get/deque_set keep the container convention of the built-in
list, because the report echoes the index and the length: they print
what trapped and a stack trace, then exit(1), in every build.

Effects: every function is marked. Construction, growth, the pushes
and deque_free are @no_io (they allocate); everything else is @pure,
so a deque can be read and drained where no allocation is allowed.

Generic calls need explicit type arguments (deque_push_back[int](d, 5)):
inference cannot see through the deque[T]* parameter shape
(docs/projects/generics.md).
*/
import lib.lib
import lib.stack_trace


struct deque[T]:
	int capacity
	int length
	int head
	T* items


# Mirrors the built-in containers' index trap: echo the index and the
# length, print a stack trace, exit(1).
void deque_index_trap(char* what, int index, int length):
	print2(what)
	print2(c": index ")
	print2(itoa(index))
	print2(c", length ")
	print2(itoa(length))
	println2(c"")
	print_stack_trace()
	exit(1)


@no_io
deque[T]* deque_new_sized[T](int capacity):
	if (capacity < 4): capacity = 4
	# four word-sized fields on every instantiation (payload policy)
	deque[T]* d = cast(deque[T]*, malloc(4 * __word_size__))
	d.capacity = capacity
	d.length = 0
	d.head = 0
	d.items = cast(T*, malloc(capacity * __word_size__))
	return d


@no_io
deque[T]* deque_new[T]():
	return deque_new_sized[T](8)


# Physical slot of logical index i (0 = front). No bounds check: the
# public accessors guard first.
@pure
int deque_physical[T](deque[T]* d, int i):
	int p = d.head + i
	if (p >= d.capacity): p = p - d.capacity
	return p


# Double the buffer and linearize: the front moves to items[0].
@no_io
void deque_grow[T](deque[T]* d):
	int new_capacity = d.capacity * 2
	T* new_items = cast(T*, malloc(new_capacity * __word_size__))
	int i = 0
	while (i < d.length):
		new_items[i] = d.items[deque_physical[T](d, i)]
		i = i + 1
	free(cast(void*, d.items))
	d.items = new_items
	d.capacity = new_capacity
	d.head = 0


@no_io
void deque_push_back[T](deque[T]* d, T value):
	if (d.length == d.capacity): deque_grow[T](d)
	d.items[deque_physical[T](d, d.length)] = value
	d.length = d.length + 1


@no_io
void deque_push_front[T](deque[T]* d, T value):
	if (d.length == d.capacity): deque_grow[T](d)
	int h = d.head - 1
	if (h < 0): h = d.capacity - 1
	d.head = h
	d.items[h] = value
	d.length = d.length + 1


@pure
T deque_peek_front[T](deque[T]* d):
	requires d.length > 0
	return d.items[d.head]


@pure
T deque_peek_back[T](deque[T]* d):
	requires d.length > 0
	return d.items[deque_physical[T](d, d.length - 1)]


@pure
T deque_pop_front[T](deque[T]* d):
	requires d.length > 0
	T value = d.items[d.head]
	d.head = d.head + 1
	if (d.head >= d.capacity): d.head = 0
	d.length = d.length - 1
	return value


@pure
T deque_pop_back[T](deque[T]* d):
	requires d.length > 0
	d.length = d.length - 1
	return d.items[deque_physical[T](d, d.length)]


@pure
T deque_get[T](deque[T]* d, int index):
	if ((index < 0) || (index >= d.length)):
		deque_index_trap(c"deque index out of range", index, d.length)
	return d.items[deque_physical[T](d, index)]


@pure
void deque_set[T](deque[T]* d, int index, T value):
	if ((index < 0) || (index >= d.length)):
		deque_index_trap(c"deque index out of range", index, d.length)
	d.items[deque_physical[T](d, index)] = value


@pure
int deque_length[T](deque[T]* d):
	return d.length


@pure
void deque_clear[T](deque[T]* d):
	d.length = 0
	d.head = 0


@no_io
void deque_free[T](deque[T]* d):
	free(cast(void*, d.items))
	free(d)


# Cursor protocol (grammar/for_statement.w): front-to-back iteration.
@pure
int deque_iter_begin[T](deque[T]* d):
	return 0


@pure
int deque_iter_done[T](deque[T]* d, int cursor):
	return cursor >= d.length


@pure
int deque_iter_next[T](deque[T]* d, int cursor):
	return cursor + 1


@pure
T deque_iter_value[T](deque[T]* d, int cursor):
	if (cursor >= d.length): deque_index_trap(c"deque iterator out of range", cursor, d.length)
	return d.items[deque_physical[T](d, cursor)]
