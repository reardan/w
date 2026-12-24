# One type-table record. Every slot is a full host word: pointers must
# be, since the heap sits above 4 GB on arm64 macOS, and keeping the rest
# uniform costs nothing. Records are allocated individually (type_alloc)
# and never moved -- type_records holds their addresses as untyped words,
# which is the one word -> pointer boundary in this file.
#
# Field lists grow with the declaration rather than imposing an aggregate
# field limit. Alias, const and gpu records own independent copies of the
# lists, so REPL redefinition cannot mutate their existing field entries.
# The fixed function-parameter array still has an inline descriptor; records
# must therefore be allocated with 'new' and never byte-copied.
#
# Named 'type_rec' rather than 'type_record' because type_record() below
# is the accessor function external callers use.
struct type_rec:
	char* name
	char* safe_lifetime    # optional contract spelling; erased at runtime
	char** safe_labels     # owned null-terminated components, only for multiple labels
	int* fn_lifetime_order  # type-record-owned rows for a concrete generic contract
	int num_fields
	int total_size
	int pointer_level
	int alias_target        # alias/const/element/key type
	int kind                # type_kind_*; 0 for a plain struct
	int fn_return_type      # also the map value type
	int fn_param_count      # also the array length
	int decl_file_index     # -1 when unrecorded (dwarf.w debug_files)
	int decl_line           # 1-based
	int decl_column         # 1-based
	list[char*] field_names
	list[int] field_types
	int[10] fn_param_types


list[int] type_records
int type_safe_entrypoint
int type_safe_used
# D2: called (with 0) at the first construct that needs the whole program's
# syntax trees: a checked pointer type, a scoped defer, a function contract
# or an outlives clause. The command-line driver installs it while it is
# releasing lowered function bodies (compiler/compiler.w,
# keep_trees_required); it is 0 for every other user of this table.
int type_safe_hook

type __type_safe_hook_callback = fn(int) -> void


# The ownership checker walks every retained body at the end of the compile,
# so whoever is discarding bodies has to hear about this first.
void type_safe_trees_note():
	if (type_safe_hook != 0): (cast(__type_safe_hook_callback*, type_safe_hook))(0)


void type_safe_note():
	type_safe_trees_note()
	type_safe_used = 1

# Name -> index of the FIRST record carrying that name, which is what
# type_lookup returns. Names are not unique here: pointer records store
# their base type's name, 'const T' is pushed unconditionally, and an
# alias can collide with an existing type, so oldest-wins is load-bearing
# -- type_reset_for_redefinition's comment records that derived and
# memoized type records depend on it.
#
# Filled lazily from type_index_indexed up to type_records.length at
# lookup time, rather than at each of the eleven push sites: the table is
# append-only during a compile, so one watermark covers all of them.
# type_table_truncate (wdbg/REPL rollback) and a re-run of
# push_basic_types mark the index invalid with -1. A length watermark
# alone is insufficient if records are appended again before a lookup.
map[char*, int] type_name_index
int type_index_indexed

# Same-name chains over the indexed records, for type_lookup_pointer:
# type_name_next[i] is the next newer record whose name equals record i's
# (-1 at the chain's tail), and type_name_last[h], read only at a chain
# head h (the type_name_index entry), is that chain's current tail. Both
# are filled and invalidated together with type_name_index, so a chain
# lists every record carrying the name in index order -- the order the
# linear name-compare scan they replace visited them in.
list[int] type_name_next
list[int] type_name_last


# Float type indices, set by push_basic_types(). The two "value"
# pseudo-types follow the constant(3)/function(4) convention: eax already
# holds the value (raw IEEE-754 bits), not an address. Their names contain
# a space so no source token can ever look them up.
int float32_type
int float64_type
int float16_type
int bfloat16_type
int float_type
int float32_value_type
int float64_value_type
int bool_type
int int64_type
int uint_type
int uint64_type
int uint8_type
int uint16_type
int uint32_type
int type_kind_alias
int type_kind_function
int type_kind_union
int type_kind_enum
int type_kind_const
int string_type
int string_value_type
# A "..." or f"..." literal's value: a string value whose data is known
# to be NUL-terminated, so it also decays to char* (type_decays_to_pointer).
# Same name and kind as string_value_type; only identity tells them apart.
int string_literal_type
int var_type
int var_value_type


char* type_get_name(int type_index);
int type_get_size(int type_index);
int type_get_pointer_level(int type_index);
int type_lookup_previous_pointer(int type_index);
int type_lookup_pointer(char* name, int pointer_level);
int type_lookup(char* name);
int type_lookup_exact(char* name);
int type_canonical(int type_index);
int type_unqualified(int type_index);
int type_get_kind(int type_index);
void type_set_kind(int type_index, int kind);
int type_get_element_type(int type_index);
int type_get_array_length(int type_index);
int type_num_args(int type_index);
int type_get_field_type_at(int type_index, int i);
int type_float_kind(int t);


# A type-table record by index; the list stores record addresses as
# untyped words, so this is the one word -> pointer boundary. Callers
# inside this file inline the cast instead, to save the call on paths the
# compiler walks millions of times per build.
type_rec* type_record(int type_index):
	return cast(type_rec*, type_records[type_index])


# Number of live type-table records, for callers outside this file that
# used to read the transitively-imported structures/list.w 'length' global.
int type_count():
	return type_records.length


# Discards every record pushed since the table had n live records, without
# touching the backing capacity or storage. Used by wdbg's expression
# evaluator (debugger/eval.w) to roll back types pushed while compiling an
# expression that later failed to parse/typecheck. list[T]'s '.length' is
# read-only at the language level, so this reaches through to the runtime
# struct directly (structures/w_list.w, auto-imported into every program).
void type_table_truncate(int n):
	__w_list* raw = cast(__w_list*, type_records)
	raw.length = n
	type_index_indexed = -1


# Allocate a record with the declaration-location fields cleared; the
# type_push_* constructors fill in everything else. Locations are recorded
# by the grammar for user-declared types via type_set_decl_location().
type_rec* type_alloc():
	# 'new' (not malloc) because the record's array fields carry
	# descriptors that only 'new' initializes; it also zeroes the record.
	type_rec* new_type = new type_rec
	new_type.safe_lifetime = 0
	new_type.safe_labels = 0
	new_type.fn_lifetime_order = 0
	new_type.field_names = new list[char*]
	new_type.field_types = new list[int]
	new_type.decl_file_index = -1
	return new_type


# These take plain (non-negative) type-table indexes, as returned by the
# type_push_* constructors.
void type_set_decl_location(int type_index, int file_index, int line, int column):
	type_rec* t = cast(type_rec*, type_records[type_index])
	t.decl_file_index = file_index
	t.decl_line = line
	t.decl_column = column


int type_decl_file_index(int type_index):
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.decl_file_index


int type_decl_line(int type_index):
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.decl_line


int type_decl_column(int type_index):
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.decl_column


int type_push_pointer(char* name, int size, int pointer_level):
	type_rec* new_type = type_alloc()
	new_type.name = name
	new_type.num_fields = 0
	new_type.total_size = size
	new_type.pointer_level = pointer_level
	new_type.alias_target = -1
	new_type.kind = 0
	new_type.fn_return_type = -1
	new_type.fn_param_count = -1
	int new_type_index = type_records.length
	type_records.push(cast(int, new_type))
	return new_type_index


# Appends a record: name, total size, kind (0 for a plain struct), the
# alias/const/element/key type and fn_return_type (an array's length, a
# map's value type). Returns its index.
int type_push_composite(char* name, int size, int kind, int target, int extra):
	type_rec* new_type = type_alloc()
	new_type.name = name
	new_type.num_fields = 0
	new_type.total_size = size
	new_type.pointer_level = 0
	new_type.alias_target = target
	new_type.kind = kind
	new_type.fn_return_type = extra
	new_type.fn_param_count = -1
	int new_type_index = type_records.length
	type_records.push(cast(int, new_type))
	return new_type_index


int type_push_size(char* name, int size):
	return type_push_composite(name, size, 0, -1, -1)


const int type_kind_array = 6
const int type_kind_slice = 7
const int type_kind_string = 8
const int type_kind_slice_value = 9
const int type_kind_map = 10
const int type_kind_set = 11
const int type_kind_list = 12
const int type_kind_var = 13


char* type_make_array_name(int element_type, int length):
	char* open = strjoin(type_get_name(element_type), c"[")
	char* n = itoa(length)
	char* with_len = strjoin(open, n)
	char* name = strjoin(with_len, c"]")
	free(open)
	free(n)
	free(with_len)
	return name


char* type_make_slice_name(int element_type):
	return strjoin(type_get_name(element_type), c"[]")


char* type_make_map_name(int key_type, int value_type):
	char* open = strjoin(c"map[", type_get_name(key_type))
	char* comma = strjoin(open, c", ")
	char* value = strjoin(comma, type_get_name(value_type))
	char* name = strjoin(value, c"]")
	free(open)
	free(comma)
	free(value)
	return name


char* type_make_set_name(int key_type):
	char* open = strjoin(c"set[", type_get_name(key_type))
	char* name = strjoin(open, c"]")
	free(open)
	return name


# Pointer records store the base name without stars, so append them here
# to keep list[char*] distinguishable from list[char] in diagnostics.
char* type_make_list_name(int element_type):
	char* open = strjoin(c"list[", type_get_name(element_type))
	int stars = type_get_pointer_level(element_type)
	while (stars > 0):
		char* with_star = strjoin(open, c"*")
		free(open)
		open = with_star
		stars = stars - 1
	char* name = strjoin(open, c"]")
	free(open)
	return name


# A T[N] array is NOT flat element storage: type_push_array's size
# formula below, (2 * word_size) + (length * element_size), prepends a
# 2-word runtime descriptor header -- a data-pointer word (doubling as
# capacity bookkeeping) followed by a length word -- and only then the
# N inline elements. The array's lvalue address (and any struct field's
# offset for a T[N] field) is the HEADER's address; the element data
# starts this many bytes later. Reflection-style code that walks struct
# bytes via type_get_size/offset arithmetic must add this offset to
# reach a T[N] field's elements (ordinary indexing and decay already
# do).
int type_array_element_offset():
	return 2 * word_size


int type_push_array(int element_type, int length):
	int size = (2 * word_size) + (length * type_get_size(element_type))
	return type_push_composite(type_make_array_name(element_type, length), size, type_kind_array, element_type, length)


int type_push_slice(int element_type):
	return type_push_composite(type_make_slice_name(element_type), word_size, type_kind_slice, element_type, -1)


int type_push_slice_value(int element_type):
	char* storage_name = type_make_slice_name(element_type)
	char* name = strjoin(storage_name, c" value")
	free(storage_name)
	return type_push_composite(name, 0, type_kind_slice_value, element_type, -1)


int type_push_map(int key_type, int value_type):
	int value = type_canonical(value_type)
	return type_push_composite(type_make_map_name(key_type, value_type), word_size, type_kind_map, type_canonical(key_type), value)


int type_push_set(int key_type):
	return type_push_composite(type_make_set_name(key_type), word_size, type_kind_set, type_canonical(key_type), -1)


int type_push_list(int element_type):
	return type_push_composite(type_make_list_name(element_type), word_size, type_kind_list, type_canonical(element_type), -1)


int type_push(char* name):
	return type_push_size(name, 4)


# Brings type_name_index and the same-name chains up to date with
# type_records (see type_name_index above).
void type_name_index_sync():
	if ((type_name_index == 0) || (type_index_indexed < 0) || (type_index_indexed > type_records.length)):
		# Records were discarded (type_table_truncate) or the whole list
		# replaced (push_basic_types re-run). Indices below the new
		# length keep their meaning, but entries above it are stale and
		# there is no cheap way to tell which, so start over.
		type_name_index = new map[char*, int]
		type_name_next = new list[int]
		type_name_last = new list[int]
		type_index_indexed = 0
	while (type_index_indexed < type_records.length):
		int i = type_index_indexed
		# load_ptr, not *type: the name pointer occupies one pointer slot; a
		# wider load would drag in the neighboring num_fields field
		char* pushed = cast(char*, type_record(i).name)
		type_name_next.push(-1)
		type_name_last.push(i)
		# First writer wins, so the map answers with the oldest record
		# carrying the name -- what the linear scan this replaced did by
		# returning on its first hit. Later records join the chain's tail.
		int head = type_name_index.get(pushed, -1)
		if (head >= 0):
			type_name_next[type_name_last[head]] = i
			type_name_last[head] = i
		else: type_name_index[pushed] = i
		type_index_indexed = i + 1


int ns_type_lookup(char* name);   /* compiler/namespace.w */


int type_lookup(char* name):
	# Inside a namespace block or under 'using', unqualified type names
	# also resolve through the namespaces in scope (compiler/namespace.w)
	if (ns_lookup_active): return ns_type_lookup(name)
	return type_lookup_exact(name)


# The type declared under exactly this name, ignoring namespaces.
int type_lookup_exact(char* name):
	type_name_index_sync()
	# One probe: every stored index is >= 0
	return type_name_index.get(name, -1)


int type_value(int type_index):
	if (type_index < -1):
		return type_index
	return 0 - type_index - 2


int type_is_value(int type_index):
	return type_index < -1


int type_real(int type_index):
	if (type_index < -1): return 0 - type_index - 2
	return type_index


int type_get_alias_target(int type_index):
	type_index = type_real(type_index)
	if (type_index < 0): return -1
	type_rec* t = cast(type_rec*, type_records[type_index])
	# A gpu-object record (type_kind_gpu, see type_get_gpu) canonicalizes
	# like an alias: everything but the qualifier-aware checks sees the
	# plain element type through it.
	if ((t.kind != type_kind_alias) && (t.kind != 20) && (t.kind != 31) && (t.kind != 32)): return -1
	return t.alias_target


int type_canonical(int type_index):
	type_index = type_real(type_index)
	if (type_index < 0):
		return type_index
	int guard = 0
	# type_get_alias_target() per hop, written out: this runs eleven
	# million times in a self-compile and nearly every call ends on its
	# first record, which is not an alias (§15 of
	# docs/projects/compiler_performance.md). The result is the last
	# index as stored, not its type_real().
	while (guard < 100):
		int real = type_index
		if (real < -1): real = 0 - real - 2
		if (real < 0): return type_index
		type_rec* t = cast(type_rec*, type_records[real])
		int kind = t.kind
		if ((kind != type_kind_alias) && (kind != 20) && (kind != 31) && (kind != 32)): return type_index
		int target = t.alias_target
		if (target < 0): return type_index
		type_index = target
		guard = guard + 1
	return type_index


int type_get_const_target(int type_index):
	type_index = type_real(type_index)
	if (type_index < 0): return -1
	type_rec* t = cast(type_rec*, type_records[type_index])
	if (t.kind != type_kind_const): return -1
	return t.alias_target


int type_unqualified(int type_index):
	type_index = type_canonical(type_index)
	if (type_index < 0):
		return type_index
	int guard = 0
	# As in type_canonical: one type_get_const_target() per hop instead
	# of one in the condition and another in the body.
	int target = type_get_const_target(type_index)
	while ((target >= 0) && (guard < 100)):
		type_index = type_canonical(target)
		if (type_index < 0):
			return type_index
		target = type_get_const_target(type_index)
		guard = guard + 1
	return type_index


int type_push_alias(char* name, int target):
	int real_target = type_canonical(target)
	type_rec* new_type = type_alloc()
	type_rec* target_record = type_record(real_target)
	new_type.name = name
	new_type.num_fields = target_record.num_fields
	new_type.total_size = target_record.total_size
	new_type.pointer_level = target_record.pointer_level
	for i in range(target_record.num_fields):
		new_type.field_names.push(target_record.field_names[i])
		new_type.field_types.push(target_record.field_types[i])
	new_type.alias_target = real_target
	new_type.kind = type_kind_alias
	new_type.fn_return_type = -1
	new_type.fn_param_count = -1
	int new_type_index = type_records.length
	type_records.push(cast(int, new_type))
	return new_type_index


int type_push_const(int target):
	int real_target = type_canonical(target)
	char* name = strjoin(c"const ", type_get_name(real_target))
	type_rec* new_type = type_alloc()
	type_rec* target_record = type_record(real_target)
	new_type.name = name
	new_type.num_fields = target_record.num_fields
	new_type.total_size = target_record.total_size
	new_type.pointer_level = target_record.pointer_level
	for i in range(target_record.num_fields):
		new_type.field_names.push(target_record.field_names[i])
		new_type.field_types.push(target_record.field_types[i])
	new_type.alias_target = real_target
	new_type.kind = type_kind_const
	new_type.fn_return_type = -1
	new_type.fn_param_count = -1
	int new_type_index = type_records.length
	type_records.push(cast(int, new_type))
	return new_type_index


# Existing const wrapper over `target`, or -1 when none was pushed yet.
# The gpu capture path (grammar/kernel_decl.w) memoizes its const wrap
# through this instead of pushing a fresh record per reference.
int type_lookup_const(int target):
	int real_target = type_canonical(target)
	int i = 0
	while (i < type_records.length):
		type_rec* t = cast(type_rec*, type_records[i])
		if (t.kind == type_kind_const):
			if (t.alias_target == real_target):
				return i
		i = i + 1
	return -1


# 'gpu' pointer qualifier (docs/projects/cuda.md "Execution notes (gpu
# pointer qualifier)"). 'gpu float32* p' is a pointer to a GPU-OBJECT
# record G(float32): a kind-20 record named "gpu float32" that copies
# float32's size/fields and whose alias_target is float32, so
# type_canonical strips it exactly like an alias. The pointer record is
# the ordinary name-keyed one ("gpu float32", level 1), so
# type_lookup_previous_pointer (element lookup, index scaling) finds G
# by name with no special casing, and every float/size helper sees
# float32 through the canonical hop. Only the qualifier-aware checks
# look at the raw record: an lvalue typed G addresses device global
# memory (ld.global/st.global on device, a diagnostic on the host), and
# pointer compatibility compares the "gpu " name prefix.
const int type_kind_gpu = 20

# Checked pointer qualifiers retain distinct canonical identities. Their
# layout is an ordinary pointer; alias_target records that raw pointer.
# Ownership and borrow legality are checked from expression provenance,
# separately from representation compatibility.
const int type_kind_own = 21
const int type_kind_ref = 22
const int type_kind_refmut = 23
const int type_kind_safe_slice = 24
const int type_kind_safe_slicemut = 30
const int type_kind_safe_record = 25
const int type_kind_optref = 26
const int type_kind_optrefmut = 27
const int type_kind_safe_recordmut = 28
const int type_kind_optown = 29


int type_safe_kind(int type_index):
	type_index = type_unqualified(type_index)
	if (type_index < 0): return 0
	int kind = type_record(type_index).kind
	if ((kind == type_kind_safe_slice) || (kind == type_kind_safe_record)): return 2
	if ((kind == type_kind_safe_recordmut) || (kind == type_kind_safe_slicemut)): return 3
	if (kind == type_kind_optown): return 1
	if ((kind >= type_kind_own) && (kind <= type_kind_refmut)): return kind - 20
	if ((kind == type_kind_optref) || (kind == type_kind_optrefmut)): return kind - 24
	return 0


int type_safe_target(int type_index):
	type_index = type_unqualified(type_index)
	if (type_index >= 0):
		int kind = type_get_kind(type_index)
		if ((kind == type_kind_safe_slice) || (kind == type_kind_safe_slicemut) || (kind == type_kind_safe_record) || (kind == type_kind_safe_recordmut)): return type_index
	if (type_safe_kind(type_index)): return type_record(type_index).alias_target
	return type_index


# Single labels use their existing spelling without allocating a vector.
# Multi-label records own their component strings for the raw type lifetime.
char** type_lifetime_labels(char* spelling):
	int count = 1
	if (spelling == 0): return 0
	for i in range(strlen(spelling)):
		if (spelling[i] == ','): count = count + 1
	if (count == 1): return 0
	if (count > 32): error(c"borrowed aggregates support at most 32 lifetime groups")
	char** labels = cast(char**, malloc((count + 1) * __word_size__))
	int start = 0
	int at = 0
	for i in range(strlen(spelling) + 1):
		if ((spelling[i] == ',') || (spelling[i] == 0)):
			char* label = cast(char*, malloc(i - start + 1))
			for j in range(i - start): label[j] = spelling[start + j]
			label[i - start] = 0
			labels[at] = label
			at = at + 1
			start = i + 1
	labels[count] = 0
	return labels


int type_lifetime_count(int type):
	type = type_unqualified(type)
	if (type < 0): return 1
	char** labels = type_record(type).safe_labels
	if (labels == 0): return 1
	int count = 0
	while (labels[count] != 0): count = count + 1
	return count


char* type_lifetime_at(int type, int group):
	type = type_unqualified(type)
	if ((type < 0) || (type_safe_kind(type) < 1)): return 0
	type_rec* record = type_record(type)
	if (record.safe_labels == 0): return record.safe_lifetime
	return record.safe_labels[group]


int type_contract_slots(int* parameters, int result, int count):
	int slots = type_lifetime_count(result)
	for i in range(count): slots = slots + type_lifetime_count(parameters[i])
	return slots


# A template's groups are ordered by first occurrence in its immediate fields.
# Nested wrappers expose their declared mapping, not their inner template names.
list[char*] type_record_groups(int base):
	list[char*] groups = new list[char*]
	type_rec* record = type_record(type_unqualified(base))
	for i in range(record.num_fields):
		int field = record.field_types[i]
		for group in range(type_lifetime_count(field)):
			char* label = type_lifetime_at(field, group)
			if (label == 0): continue
			int found = 0
			for char* previous in groups:
				if (strcmp(previous, label) == 0): found = 1
			if (found == 0): groups.push(label)
	return groups


int type_get_safe_lifetime(int target, int kind, char* lifetime):
	if ((lifetime != 0) && ((kind != 1) && (kind != 9))):
		for i in range(strlen(lifetime)):
			if (lifetime[i] == ','): error(c"multiple lifetime labels require a borrowed aggregate")
	type_safe_note()
	target = type_unqualified(target)
	if (((kind == 1) || (kind == 9)) && (lifetime != 0)):
		int element = type_lookup_previous_pointer(target)
		if (element < 0): error(c"safe: owner lifetimes require a record with borrowed fields")
		list[char*] groups = type_record_groups(element)
		int count = 1
		for i in range(strlen(lifetime)):
			if (lifetime[i] == ','): count = count + 1
		int expected = groups.length
		groups.free()
		if ((expected == 0) || (count != expected)): error(c"safe: owner lifetime arity must match its borrowed field groups")
	int i = 0
	while (i < type_records.length):
		type_rec* t = type_record(i)
		if ((t.kind == kind + 20) && (t.alias_target == target)):
			if ((t.safe_lifetime == 0) && (lifetime == 0)): return i
			if ((t.safe_lifetime != 0) && (lifetime != 0)):
				if (strcmp(t.safe_lifetime, lifetime) == 0): return i
		i = i + 1
	char* prefix = c"own "
	if (kind == 2): prefix = c"ref "
	if (kind == 3): prefix = c"refmut "
	if (kind == 6): prefix = c"optref "
	if (kind == 7): prefix = c"optrefmut "
	if (kind == 9): prefix = c"optown "
	type_rec* new_type = type_alloc()
	if (lifetime != 0):
		if (kind == 2): prefix = c"ref["
		else: prefix = c"refmut["
		if (kind == 1): prefix = c"own["
		if (kind == 6): prefix = c"optref["
		if (kind == 7): prefix = c"optrefmut["
		if (kind == 9): prefix = c"optown["
		char* named = strjoin(prefix, lifetime)
		char* qualified = strjoin(named, c"] ")
		new_type.name = strjoin(qualified, type_get_name(target))
		new_type.safe_lifetime = strclone(lifetime)
		if ((kind == 1) || (kind == 9)): new_type.safe_labels = type_lifetime_labels(lifetime)
		free(named)
		free(qualified)
	else: new_type.name = strjoin(prefix, type_get_name(target))
	new_type.total_size = word_size
	new_type.pointer_level = type_get_pointer_level(target)
	new_type.alias_target = target
	new_type.kind = kind + 20
	new_type.fn_return_type = -1
	new_type.fn_param_count = -1
	int index = type_records.length
	type_records.push(cast(int, new_type))
	return index


int type_get_safe(int target, int kind):
	return type_get_safe_lifetime(target, kind, 0)

int type_is_safe_slice(int type):
	int kind = type_get_kind(type_unqualified(type))
	return (kind == type_kind_safe_slice) || (kind == type_kind_safe_slicemut)


# Checked slices own their inline descriptor, never the backing allocation.
# The two fields use the ordinary by-value/hidden-result aggregate ABI.
int type_get_safe_slice(int element, char* lifetime, int access_kind = 2):
	int shape_kind = type_kind_safe_slice
	if (access_kind == 3): shape_kind = type_kind_safe_slicemut
	if (lifetime != 0):
		for i in range(strlen(lifetime)):
			if (lifetime[i] == ','): error(c"multiple lifetime labels require a borrowed aggregate")
	type_safe_note()
	element = type_unqualified(element)
	for i in range(type_records.length):
		type_rec* old = type_record(i)
		if ((old.kind == shape_kind) && (old.alias_target == element)):
			if ((old.safe_lifetime == 0) && (lifetime == 0)): return i
			if ((old.safe_lifetime != 0) && (lifetime != 0)):
				if (strcmp(old.safe_lifetime, lifetime) == 0): return i
	type_rec* record = type_alloc()
	char* prefix = c"ref "
	char* label_prefix = c"ref["
	if (access_kind == 3):
		prefix = c"refmut "
		label_prefix = c"refmut["
	char* named = 0
	if (lifetime != 0):
		named = strjoin(label_prefix, lifetime)
		prefix = strjoin(named, c"] ")
		record.safe_lifetime = strclone(lifetime)
	char* base = strjoin(prefix, type_get_name(element))
	record.name = strjoin(base, c"[]")
	free(base)
	if (named != 0):
		free(named)
		free(prefix)
	record.kind = shape_kind
	record.pointer_level = 0
	record.total_size = 2 * word_size
	record.alias_target = element
	record.fn_return_type = -1
	record.fn_param_count = -1
	record.num_fields = 2
	int slice_pointer = type_lookup_pointer(type_get_name(element), 1)
	if (slice_pointer < 0): slice_pointer = type_push_pointer(type_get_name(element), word_size, 1)
	record.field_names.push(c"data")
	record.field_types.push(slice_pointer)
	record.field_names.push(c"length")
	record.field_types.push(type_lookup(c"int"))
	int result = type_records.length
	type_records.push(cast(int, record))
	return result


int type_is_safe_record(int type):
	int kind = type_get_kind(type_unqualified(type))
	return (kind == type_kind_safe_record) || (kind == type_kind_safe_recordmut)


# A borrowed aggregate binds template groups positionally. Field copies
# retain their layout and carry the outer labels for semantic projections.
# The safety pass checks the template and complete construction.
int type_get_safe_record_kind_at(int base, char* lifetime, int kind, int depth, int* remaining):
	*remaining = *remaining - 1
	if ((depth > 32) || (*remaining < 0)): error(c"safe: borrowed aggregate shape is too deeply nested")
	type_safe_note()
	int record_kind = type_kind_safe_record
	if (kind == 3): record_kind = type_kind_safe_recordmut
	base = type_unqualified(base)
	for i in range(type_records.length):
		type_rec* old = type_record(i)
		if ((old.kind == record_kind) && (old.alias_target == base)):
			if ((old.safe_lifetime == 0) && (lifetime == 0)): return i
			if ((old.safe_lifetime != 0) && (lifetime != 0)):
				if (strcmp(old.safe_lifetime, lifetime) == 0): return i
	type_rec* source = type_record(base)
	type_rec* record = type_alloc()
	record.safe_labels = type_lifetime_labels(lifetime)
	list[char*] groups = type_record_groups(base)
	int count = 1
	if (record.safe_labels != 0):
		count = 0
		while (record.safe_labels[count] != 0): count = count + 1
	if ((groups.length > 1) || (count > 1)):
		if ((lifetime == 0) || (count != groups.length)): error(c"safe: borrowed aggregate lifetime arity must match its named reference groups")
	char* prefix = c"ref "
	if (kind == 3): prefix = c"refmut "
	char* named = 0
	if (lifetime != 0):
		char* label_prefix = c"ref["
		if (kind == 3): label_prefix = c"refmut["
		named = strjoin(label_prefix, lifetime)
		prefix = strjoin(named, c"] ")
		record.safe_lifetime = strclone(lifetime)
	record.name = strjoin(prefix, type_get_name(base))
	if (named != 0):
		free(named)
		free(prefix)
	record.kind = record_kind
	record.pointer_level = 0
	record.total_size = source.total_size
	record.alias_target = base
	record.fn_return_type = -1
	record.fn_param_count = -1
	record.num_fields = source.num_fields
	for field in range(source.num_fields):
		int field_type = source.field_types[field]
		char* mapped = 0
		if (type_safe_kind(field_type) >= 2):
			for component in range(type_lifetime_count(field_type)):
				char* label = type_lifetime_at(field_type, component)
				char* outer = lifetime
				if ((record.safe_labels != 0) && (label != 0)):
					for group in range(groups.length):
						if (strcmp(label, groups[group]) == 0): outer = record.safe_labels[group]
				if (outer != 0):
					if (mapped == 0): mapped = strclone(outer)
					else:
						char* prefix = strjoin(mapped, c",")
						free(mapped)
						mapped = strjoin(prefix, outer)
						free(prefix)
		if (type_is_safe_record(field_type)):
			field_type = type_get_safe_record_kind_at(type_record(type_unqualified(field_type)).alias_target, mapped, type_safe_kind(field_type), depth + 1, remaining)
		else if (type_is_safe_slice(field_type)):
			field_type = type_get_safe_slice(type_get_element_type(field_type), mapped, type_safe_kind(field_type))
		else if ((type_safe_kind(field_type) >= 2) && (type_get_pointer_level(field_type) == 1)):
			int field_kind = type_get_kind(type_unqualified(field_type)) - 20
			field_type = type_get_safe_lifetime(type_safe_target(field_type), field_kind, mapped)
		if (mapped != 0): free(mapped)
		record.field_names.push(source.field_names[field])
		record.field_types.push(field_type)
	groups.free()
	int result = type_records.length
	type_records.push(cast(int, record))
	return result


int type_get_safe_record_kind(int base, char* lifetime, int kind):
	int remaining = 256
	return type_get_safe_record_kind_at(base, lifetime, kind, 0, &remaining)


int type_get_safe_record(int base, char* lifetime):
	return type_get_safe_record_kind(base, lifetime, 2)


# 1 when type_index (raw, value or not) is a gpu-object lvalue record.
int type_is_gpu_object(int type_index):
	type_index = type_real(type_index)
	if (type_index < 0): return 0
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.kind == 20


# The plain type under a gpu-object record (value-ness preserved);
# anything else is returned unchanged.
int type_strip_gpu(int type_index):
	if (type_is_gpu_object(type_index) == 0):
		return type_index
	type_rec* t = cast(type_rec*, type_records[type_real(type_index)])
	if (type_is_value(type_index)): return type_value(t.alias_target)
	return t.alias_target


# Memoized gpu-object record over target (a non-pointer type).
int type_get_gpu(int target):
	int real_target = type_canonical(target)
	int i = 0
	while (i < type_records.length):
		type_rec* t = cast(type_rec*, type_records[i])
		if (t.kind == 20):
			if (t.alias_target == real_target):
				return i
		i = i + 1
	char* name = strjoin(c"gpu ", type_get_name(real_target))
	type_rec* new_type = type_alloc()
	type_rec* target_record = type_record(real_target)
	new_type.name = name
	new_type.num_fields = target_record.num_fields
	new_type.total_size = target_record.total_size
	new_type.pointer_level = target_record.pointer_level
	i = 0
	while (i < target_record.num_fields):
		new_type.field_names.push(target_record.field_names[i])
		new_type.field_types.push(target_record.field_types[i])
		i = i + 1
	new_type.alias_target = real_target
	new_type.kind = 20
	new_type.fn_return_type = -1
	new_type.fn_param_count = -1
	int new_type_index = type_records.length
	type_records.push(cast(int, new_type))
	return new_type_index


# Segment address spaces: C's x86 named address spaces __seg_gs and
# __seg_fs, for per-CPU data in kernels (docs/projects/object_files.md,
# "Segment-relative accesses"). '__seg_gs T x' declares x in the %gs
# space; '__seg_gs T* p' points into it; '__seg_gs(T*)' is a pointer
# object that itself lives there. Like the gpu-object record above, a
# segment record (kind 31 for gs, 32 for fs) copies its target's size,
# fields and pointer level and canonicalizes to it, so every size, field
# and arithmetic helper sees the plain type; only promote() and
# assign_store() look at the raw record, and prefix the one load or
# store of the lvalue with the segment override. Its name is unique per
# target ('__seg_gs int', '__seg_gs(int*)'), so the name-keyed pointer
# records over it never collide with the target's own.
const int type_kind_seg_gs = 31
const int type_kind_seg_fs = 32


# The segment-override prefix byte of a segment record (0x65 for gs,
# 0x64 for fs; value-ness ignored), 0 for any other type.
int type_seg_prefix(int type_index):
	type_index = type_real(type_index)
	if (type_index < 0): return 0
	type_rec* t = cast(type_rec*, type_records[type_index])
	if (t.kind == type_kind_seg_gs): return 0x65
	if (t.kind == type_kind_seg_fs): return 0x64
	return 0


# The plain type under a segment record (value-ness preserved); anything
# else is returned unchanged.
int type_strip_seg(int type_index):
	if (type_seg_prefix(type_index) == 0):
		return type_index
	type_rec* t = cast(type_rec*, type_records[type_real(type_index)])
	if (type_is_value(type_index)): return type_value(t.alias_target)
	return t.alias_target


# Memoized segment record over target in the segment space kind
# (type_kind_seg_gs or type_kind_seg_fs). A target that already is a
# segment record is re-qualified (the last qualifier wins, as in C a
# type has at most one address space).
int type_get_seg(int target, int kind):
	int real_target = type_canonical(type_strip_seg(target))
	int i = 0
	while (i < type_records.length):
		type_rec* t = cast(type_rec*, type_records[i])
		if ((t.kind == kind) && (t.alias_target == real_target)): return i
		i = i + 1
	type_rec* target_record = type_record(real_target)
	char* prefix = c"__seg_gs"
	if (kind == type_kind_seg_fs): prefix = c"__seg_fs"
	char* name = 0
	if (target_record.pointer_level == 0): name = strjoin(prefix, strjoin(c" ", target_record.name))
	else:
		char* stars = cast(char*, malloc(target_record.pointer_level + 2))
		int s = 0
		while (s < target_record.pointer_level):
			stars[s] = '*'
			s = s + 1
		stars[s] = ')'
		stars[s + 1] = 0
		name = strjoin(prefix, strjoin(c"(", strjoin(target_record.name, stars)))
	type_rec* new_type = type_alloc()
	new_type.name = name
	new_type.num_fields = target_record.num_fields
	new_type.total_size = target_record.total_size
	new_type.pointer_level = target_record.pointer_level
	i = 0
	while (i < target_record.num_fields):
		new_type.field_names.push(target_record.field_names[i])
		new_type.field_types.push(target_record.field_types[i])
		i = i + 1
	new_type.alias_target = real_target
	new_type.kind = kind
	new_type.fn_return_type = -1
	new_type.fn_param_count = -1
	int new_type_index = type_records.length
	type_records.push(cast(int, new_type))
	return new_type_index


# 1 when t (after const/alias stripping) is a pointer whose base is a
# gpu-object record: 'gpu T*', 'gpu T**', ... Pointer records store their
# base type's name, and only type_get_gpu makes names with a space.
int type_is_gpu_pointer(int t):
	t = type_unqualified(t)
	if (t < 0): return 0
	if (type_get_pointer_level(t) < 1): return 0
	char* name = type_get_name(t)
	if ((name[0] == 'g') && (name[1] == 'p') && (name[2] == 'u') && (name[3] == ' ')): return 1
	return 0


# 1 when want/got are both pointer types on different sides of the
# host/device boundary (exactly one of them 'gpu'-qualified). Untyped
# constants and non-pointers never mismatch here; the ordinary checks
# own those.
int types_gpu_domain_mismatch(int want, int got):
	want = type_unqualified(want)
	got = type_unqualified(got)
	if ((want < 0) || (got < 0) || (got == 3) || (got == 4)): return 0
	if ((type_get_pointer_level(want) < 1) || (type_get_pointer_level(got) < 1)): return 0
	return type_is_gpu_pointer(want) != type_is_gpu_pointer(got)


# The host-side twin of a gpu pointer type (same level over the plain
# element type): 'gpu float32*' -> 'float32*'. Other types unchanged.
int type_gpu_pointer_host_twin(int t):
	if (type_is_gpu_pointer(t) == 0):
		return t
	t = type_unqualified(t)
	int level = type_get_pointer_level(t)
	int base = type_lookup_exact(type_get_name(t))
	if (base < 0):
		return t
	char* plain_name = type_get_name(type_strip_gpu(base))
	int twin = type_lookup_pointer(plain_name, level)
	if (twin < 0): twin = type_push_pointer(plain_name, word_size, level)
	return twin


int type_get_kind(int type_index):
	type_index = type_canonical(type_index)
	if (type_index < 0): return 0
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.kind


void type_set_kind(int type_index, int kind):
	type_index = type_real(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	t.kind = kind


int type_get_element_type(int type_index):
	type_index = type_canonical(type_index)
	if (type_index < 0): return -1
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.alias_target


int type_get_array_length(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.fn_return_type


int type_is_array(int type_index):
	return type_get_kind(type_index) == type_kind_array


int type_is_slice(int type_index):
	int kind = type_get_kind(type_index)
	return (kind == type_kind_slice) | (kind == type_kind_slice_value) | (kind == type_kind_safe_slice) | (kind == type_kind_safe_slicemut)


int type_is_string(int type_index):
	return type_get_kind(type_index) == type_kind_string


int type_is_char(int type_index):
	type_index = type_canonical(type_index)
	if (type_index < 0): return 0
	if (type_get_pointer_level(type_index) != 0): return 0
	return strcmp(type_get_name(type_index), c"char") == 0


int type_is_char_pointer(int type_index):
	type_index = type_canonical(type_index)
	if (type_index < 0): return 0
	if (type_get_pointer_level(type_index) != 1): return 0
	return strcmp(type_get_name(type_index), c"char") == 0


int type_is_map(int type_index):
	return type_get_kind(type_index) == type_kind_map


int type_is_set(int type_index):
	return type_get_kind(type_index) == type_kind_set


int type_is_list(int type_index):
	return type_get_kind(type_index) == type_kind_list


int type_is_var(int type_index):
	return type_get_kind(type_index) == type_kind_var


int type_is_buffer(int type_index):
	return type_is_array(type_index) | type_is_slice(type_index) | type_is_string(type_index)


# Self-embedding reachability for the struct-declaration cycle check:
# 1 when type_index's by-value fields (transitively, pointers excluded)
# reach -- or *are* -- target. Depth-bounded: a table already holding a
# cycle (only constructible through REPL redefinition) must not hang
# the walk; beyond the cap, stop instead of deciding.
int type_embeds_depth(int type_index, int target, int depth):
	type_index = type_canonical(type_index)
	if (type_index < 0): return 0
	if (type_index == target): return 1
	if (depth >= 32): return 0
	if (type_get_pointer_level(type_index) > 0): return 0
	# A T[N] array embeds its element inline (descriptor + element
	# bytes, see type_push_array): the element type is its alias_target,
	# with no field records to walk.
	if (type_get_kind(type_index) == type_kind_array):
		return type_embeds_depth(type_get_alias_target(type_index), target, depth + 1)
	int count = type_num_args(type_index)
	for i in range(count):
		if (type_embeds_depth(type_get_field_type_at(type_index, i), target, depth + 1)): return 1
	return 0


# A cyclic struct (one embedding itself by value -- struct S:
# S inner -- the struct name pre-registers before its fields parse, so
# the lookup succeeds) has no finite answer here: the plain recursive
# descent overran the stack (wfuzz, minimized to two lines).
# struct_declaration now rejects self-embedding at completion; this
# cap stays as the second layer for any other table state (redefined
# records reaching here through streams or the REPL).
int type_has_array_field_depth(int type_index, int depth):
	type_index = type_canonical(type_index)
	if (type_index < 0): return 0
	if (type_get_pointer_level(type_index) > 0): return 0
	if (type_is_array(type_index)): return 1
	if (depth >= 32): return 0
	int count = type_num_args(type_index)
	for i in range(count):
		if (type_has_array_field_depth(type_get_field_type_at(type_index, i), depth + 1)): return 1
	return 0


int type_has_array_field(int type_index):
	return type_has_array_field_depth(type_index, 0)


int type_stack_words(int type_index):
	int size = type_get_size(type_index)
	if (size <= word_size): return 1
	return (size + word_size - 1) >> word_size_log2


int type_is_function_signature(int type_index):
	type_index = type_canonical(type_index)
	return type_get_kind(type_index) == type_kind_function


int type_function_pointer_signature(int type_index):
	type_index = type_canonical(type_index)
	if (type_get_pointer_level(type_index) <= 0): return -1
	int base_type = type_lookup_previous_pointer(type_index)
	if (base_type < 0): return -1
	if (type_is_function_signature(base_type)):
		return base_type
	return -1


int type_checked_function_signature(int type_index):
	type_index = type_real(type_index)
	if (type_index < 0): return -1
	int signature = type_function_pointer_signature(type_index)
	if (signature < 0): return -1
	if (type_record(signature).fn_lifetime_order == 0): return -1
	return signature


int type_is_const(int type_index):
	type_index = type_canonical(type_index)
	if (type_get_kind(type_index) == type_kind_const): return 1
	return 0


int type_push_function(char* name, int return_type, int param_count, int param_types):
	type_rec* new_type = type_alloc()
	new_type.name = name
	new_type.num_fields = 0
	new_type.total_size = word_size
	new_type.pointer_level = 0
	new_type.alias_target = -1
	new_type.kind = type_kind_function
	new_type.fn_return_type = return_type
	new_type.fn_param_count = param_count
	for i in range(10):
		int param_type = -1
		if (i < param_count): param_type = load_ptr(param_types + i * __word_size__)
		new_type.fn_param_types[i] = param_type
	int new_type_index = type_records.length
	type_records.push(cast(int, new_type))
	return new_type_index


int type_function_return(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.fn_return_type


int type_function_param_count(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.fn_param_count


int type_function_param_type(int type_index, int i):
	type_index = type_canonical(type_index)
	if (i >= type_function_param_count(type_index)): return -1
	if (i >= 10): return -1
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.fn_param_types[i]


# The first record of the given kind whose canonical alias_target is
# target -- and, for an array, whose length (fn_return_type) is extra;
# for a map, whose canonical value type (fn_return_type) is extra. The
# kind is tested alone first: '&' does not short-circuit, and for other
# kinds these slots may hold a non-type value (an array keeps its length
# in fn_return_type), which must never reach type_canonical() as a type
# index.
int type_lookup_composite(int kind, int target, int extra):
	target = type_canonical(target)
	int i = 0
	while (i < type_records.length):
		type_rec* t = cast(type_rec*, type_records[i])
		if (t.kind == kind):
			if (type_canonical(t.alias_target) == target):
				if (kind == type_kind_array):
					if (t.fn_return_type == extra):
						return i
				else if (kind == type_kind_map):
					if (type_canonical(t.fn_return_type) == extra):
						return i
				else:
					return i
		i = i + 1
	return -1


int type_lookup_array(int element_type, int array_length):
	return type_lookup_composite(type_kind_array, element_type, array_length)


int type_lookup_slice(int element_type):
	return type_lookup_composite(type_kind_slice, element_type, -1)


int type_lookup_slice_value(int element_type):
	return type_lookup_composite(type_kind_slice_value, element_type, -1)


int type_lookup_map(int key_type, int value_type):
	return type_lookup_composite(type_kind_map, key_type, type_canonical(value_type))


int type_lookup_set(int key_type):
	return type_lookup_composite(type_kind_set, key_type, -1)


int type_lookup_list(int element_type):
	return type_lookup_composite(type_kind_list, element_type, -1)


int type_get_slice(int element_type):
	int slice = type_lookup_slice(element_type)
	if (slice < 0): slice = type_push_slice(type_canonical(element_type))
	return slice


int type_get_slice_value(int element_type):
	int slice = type_lookup_slice_value(element_type)
	if (slice < 0): slice = type_push_slice_value(type_canonical(element_type))
	return slice


int type_get_map(int key_type, int value_type):
	int map_type = type_lookup_map(key_type, value_type)
	if (map_type < 0):
		map_type = type_push_map(type_canonical(key_type), type_canonical(value_type))
	return map_type


int type_get_set(int key_type):
	int set_type = type_lookup_set(key_type)
	if (set_type < 0): set_type = type_push_set(type_canonical(key_type))
	return set_type


int type_get_list(int element_type):
	int list_type = type_lookup_list(element_type)
	if (list_type < 0): list_type = type_push_list(type_canonical(element_type))
	return list_type


int type_map_key_type(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.alias_target


int type_map_value_type(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.fn_return_type


int type_set_key_type(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.alias_target


int type_list_element_type(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.alias_target


char* type_get_name(int type_index):
	type_index = type_real(type_index)
	type_rec* t = type_record(type_index)
	return t.name


int type_num_args(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.num_fields


int type_get_size(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.total_size


int type_get_pointer_level(int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.pointer_level


# The first (oldest) record named name at pointer_level, or -1. Walks
# only the records carrying that name, via the same-name chain, instead
# of comparing every record's name (#714: the linear scan cost 432M Ir of
# an x86 self-compile and grew with every checked type). The level is
# read from the live record: type_reset_for_redefinition rewrites it in
# place.
int type_lookup_pointer(char* name, int pointer_level):
	type_name_index_sync()
	int trace = verbosity >= 1
	int i = type_name_index.get(name, -1)
	while (i >= 0):
		type_rec* t = cast(type_rec*, type_records[i])
		if (trace): print_hex(c"type_lookup_pointer t: ", cast(int, t))
		if (pointer_level == t.pointer_level): return i
		i = type_name_next[i]
	return -1


# 1 when t is exactly void* (one pointer level over void)
int type_is_void_pointer(int t):
	t = type_unqualified(t)
	if (type_get_pointer_level(t) != 1): return 0
	return strcmp(type_get_name(t), c"void") == 0


# 1 when values of type t convert to and from var: string, char*, and
# the word-or-narrower int-likes (int, fixed-width ints, char, bool,
# enums). Floats, structs, containers, and other pointers do not box.
int type_var_boxable(int t):
	t = type_unqualified(t)
	if (type_is_string(t)): return 1
	if (type_is_char_pointer(t)): return 1
	if (type_float_kind(t)): return 0
	if (type_get_pointer_level(t) > 0): return 0
	if (type_num_args(t) > 0): return 0
	if (type_is_map(t) | type_is_set(t) | type_is_list(t)): return 0
	if (type_is_array(t) | type_is_slice(t)): return 0
	int size = type_get_size(t)
	return (size == 1) | (size == 2) | (size == 4) | (size == 8)


# Unboxing additionally allows void*: the raw box pointer escape hatch
# used by seed-safe runtime helpers such as print_var.
int type_var_unboxable(int t):
	if (type_is_void_pointer(t)): return 1
	return type_var_boxable(t)


# 1 for the fixed-width unsigned integer types narrower than a 64-bit
# word (uint8/uint16/uint32). Their loads must zero-extend into the
# word-sized register (promote(), grammar/promote.w): the sign-extending
# subword loads the signed types use would hand every later compare,
# divide, modulo, shift and widening a negative word for a stored
# high-bit value. uint64 and word-sized uint load at full width already.
int type_is_unsigned_fixed(int type_index):
	type_index = type_unqualified(type_index)
	if (type_index == uint8_type): return 1
	if (type_index == uint16_type): return 1
	if (type_index == uint32_type): return 1
	return 0


# 1 when an operand of type t (a source type or a promote()d value)
# makes a word-sized integer operation unsigned: the unsigned integer
# types whose values fill the whole machine word -- uint everywhere,
# uint64 on 8-byte-word targets, uint32 on 4-byte-word targets. The
# narrower unsigned types (and uint32 on a 64-bit word) zero-extend into
# the word (type_is_unsigned_fixed), so the signed word operations are
# already exact for them, just as C's integer promotions turn them into
# a (word-sized) int. Pointers are separate type indices and never
# match. See docs/projects/type_system_p0.md, "Unsigned operations".
int type_is_unsigned_word(int t):
	t = type_unqualified(t)
	if (t < 0): return 0
	if (t == uint_type): return 1
	if (t == uint64_type): return word_size == 8
	if (t == uint32_type): return word_size == 4
	return 0


# Return 1 when a value of type 'got' can be stored where 'want' is expected.
# "constant" (3) results (integer/char/string literals, addresses from '&',
# untyped call results) carry no type information yet, so they remain
# compatible with everything until typed literals land. Everything else is
# checked: "function" (4) values only convert to a matching typed function
# pointer (see types_compatible_with_expression), scalars convert between
# widths silently, and pointers must agree on depth and base type, except
# that void* converts to and from any same-depth pointer. Plain 'int' is a
# word-sized scalar, not an untyped word: int <-> pointer conversions need
# an explicit cast(). Distinct struct types never convert.
int types_compatible(int want, int got):
	# The safety pass validates whether this is a move or a borrow and
	# rejects raw escapes/adoption; the ABI-level conversion is identical.
	want = type_safe_target(want)
	got = type_safe_target(got)
	if (type_is_safe_record(want) || type_is_safe_record(got)):
		int want_record = want
		int got_record = got
		if (type_is_safe_record(want)): want_record = type_record(want).alias_target
		if (type_is_safe_record(got)): got_record = type_record(got).alias_target
		return want_record == got_record
	if (got == 3): return 1
	if (got == 4): return 0
	if (want == got): return 1
	if (type_is_var(want) & type_is_var(got)): return 1
	if (type_is_var(want)): return type_var_boxable(got)
	if (type_is_var(got)): return type_var_unboxable(want)
	if (type_is_string(want) & type_is_string(got)): return 1
	if (type_is_string(want) & type_is_char_pointer(got)): return 1
	if (type_is_string(want) | type_is_string(got)): return 0
	if (type_is_map(want) & type_is_map(got)):
		return (type_unqualified(type_map_key_type(want)) == type_unqualified(type_map_key_type(got))) &
				(type_unqualified(type_map_value_type(want)) == type_unqualified(type_map_value_type(got)))
	if (type_is_set(want) & type_is_set(got)):
		return type_unqualified(type_set_key_type(want)) == type_unqualified(type_set_key_type(got))
	if (type_is_map(want) | type_is_map(got) | type_is_set(want) | type_is_set(got)): return 0
	if (type_is_list(want) & type_is_list(got)):
		return type_unqualified(type_list_element_type(want)) == type_unqualified(type_list_element_type(got))
	if (type_is_list(want) | type_is_list(got)): return 0
	if (type_is_slice(want) & type_is_array(got)):
		return type_unqualified(type_get_element_type(want)) == type_unqualified(type_get_element_type(got))
	if (type_is_slice(want) & type_is_slice(got)):
		return type_unqualified(type_get_element_type(want)) == type_unqualified(type_get_element_type(got))
	if (type_is_array(want) | type_is_array(got) | type_is_slice(want) | type_is_slice(got)):
		return 0
	if (type_get_pointer_level(want) != type_get_pointer_level(got)): return 0
	if (type_get_pointer_level(want) == 0):
		# Struct vs scalar or two different structs
		if ((type_num_args(want) > 0) | (type_num_args(got) > 0)): return 0
		return 1
	# The gpu qualifier partitions pointers into host and device
	# domains: crossing takes an explicit cast() (grammar/promote.w
	# reports the mismatch as an error). Within the device domain,
	# 'gpu void*' converts to and from any same-depth gpu pointer.
	int want_gpu = type_is_gpu_pointer(want)
	if (want_gpu != type_is_gpu_pointer(got)): return 0
	if (want_gpu):
		int want_elem = type_lookup_exact(type_get_name(want))
		int got_elem = type_lookup_exact(type_get_name(got))
		if ((want_elem >= 0) && (got_elem >= 0)):
			if ((strcmp(type_get_name(type_canonical(want_elem)), c"void") == 0) ||
					(strcmp(type_get_name(type_canonical(got_elem)), c"void") == 0)):
				return 1
	if (strcmp(type_get_name(want), c"void") == 0): return 1
	if (strcmp(type_get_name(got), c"void") == 0): return 1
	if (strcmp(type_get_name(want), type_get_name(got)) == 0): return 1
	# Distinct checked callable aliases need contract-aware compatibility.
	# Ordinary equal/scalar/pointer conversions have already returned.
	if ((type_checked_function_signature(want) >= 0) && (type_checked_function_signature(got) >= 0)): return 1
	# Pointer entries store the base type's name; aliases of the same base
	# (e.g. FILE* vs _IO_FILE*) must stay interchangeable.
	int want_base = type_lookup_exact(type_get_name(want))
	int got_base = type_lookup_exact(type_get_name(got))
	if ((want_base < 0) || (got_base < 0)): return 0
	return type_canonical(want_base) == type_canonical(got_base)


# Return 1 when 'got' is a slice VALUE (a promoted array or slice
# expression: eax holds the {data, length} descriptor's address) that
# decays to the pointer type 'want'. Decay targets are the element type's
# own pointer (char[] -> char*, char*[] -> char**) and void*. A string
# literal (string_literal_type) decays the same way to char* only.
# coerce() performs the decay by loading the descriptor's first word,
# turning the descriptor address into the data pointer.
int type_decays_to_pointer(int want, int got):
	got = type_unqualified(got)
	if (got == string_literal_type):
		return (want >= 0) && type_is_char_pointer(type_unqualified(want))
	if (type_get_kind(got) != type_kind_slice_value): return 0
	want = type_unqualified(want)
	if (want < 0): return 0
	int want_level = type_get_pointer_level(want)
	if (want_level < 1): return 0
	if (type_is_void_pointer(want)): return 1
	int element = type_unqualified(type_get_element_type(got))
	if (element < 0): return 0
	if (want_level != type_get_pointer_level(element) + 1): return 0
	if (strcmp(type_get_name(want), type_get_name(element)) == 0): return 1
	# Pointer entries store the base type's name; decay through an alias
	# of the element's base (e.g. FILE* from _IO_FILE[]) stays valid.
	int want_base = type_lookup_exact(type_get_name(want))
	int element_base = type_lookup_exact(type_get_name(element))
	if ((want_base < 0) || (element_base < 0)): return 0
	return type_canonical(want_base) == type_canonical(element_base)


# Float kind of an expression type, as a VALUE after promote(): 0 = not
# float, 1 = float32 bits in eax, 2 = float64 bits in rax. Both 16-bit
# storage formats count as kind 1 because loads widen to float32. Pointers have
# their own indices, so float* correctly reads as kind 0.
int type_float_kind(int t):
	# Unqualified, not just canonical: a const-wrapped float (e.g. a
	# 'gpu for' scalar capture) must still read as a float so promote()
	# routes its loads through the float pipeline.
	t = type_unqualified(t)
	if ((t == float32_type) || (t == float_type) ||
			(t == float16_type) || (t == bfloat16_type) || (t == float32_value_type)):
		return 1
	if ((t == float64_type) || (t == float64_value_type)): return 2
	return 0


# Narrow floats have distinct storage encodings but share float32 arithmetic.
int type_is_narrow_float(int t):
	t = type_unqualified(t)
	return (t == float16_type) || (t == bfloat16_type)


# Combined operating kind for a binary operator's two operand types:
# any float64 side means float64, else any float32 side means float32.
int binary_float_kind(int left_type, int right_type):
	int lk = type_float_kind(left_type)
	int rk = type_float_kind(right_type)
	if (lk > rk):
		return lk
	return rk


# The record a '*' stacks on: an alias ('type handle_t = void*') is
# looked through, so 'handle_t*' is the same record as void** -- the one
# type_get_next_pointer, '&' and cast() build -- instead of a separate
# ("handle_t", 2) record that no conversion check recognizes as void**.
int type_pointer_base(int type_index):
	int real = type_real(type_index)
	if (real < 0): return type_index
	type_rec* t = cast(type_rec*, type_records[real])
	if (t.kind != type_kind_alias): return type_index
	return type_canonical(real)


int type_lookup_next_pointer(int type_index):
	type_index = type_canonical(type_index)
	return type_lookup_pointer(type_get_name(type_index), type_get_pointer_level(type_index) + 1)


int type_get_next_pointer(int type_index):
	int pointer_type = type_lookup_next_pointer(type_index)
	if (pointer_type < 0):
		type_index = type_canonical(type_index)
		pointer_type = type_push_pointer(type_get_name(type_index), word_size, type_get_pointer_level(type_index) + 1)
	return pointer_type


int type_lookup_previous_pointer(int type_index):
	int safe_kind = type_safe_kind(type_index)
	if (safe_kind): type_index = type_safe_target(type_index)
	type_index = type_canonical(type_index)
	int element = type_lookup_pointer(type_get_name(type_index), type_get_pointer_level(type_index) - 1)
	if ((safe_kind == 2) && (element >= 0)):
		int read_only = type_lookup_const(element)
		if (read_only < 0): read_only = type_push_const(element)
		return read_only
	return element


# Clears an existing struct/union/enum's field list so a redeclaration at
# the REPL prompt (struct_declaration.w et al.) can re-add fields from
# scratch under the SAME type_index, instead of pushing a second, later
# record that type_lookup's first-match scan would never find — type_lookup
# scans oldest-first everywhere else (derived/memoized type names, e.g.
# pointer/array records, rely on that), so redefinition reuses the
# existing record in place rather than changing that scan order.
void type_reset_for_redefinition(int type_index, int size):
	type_rec* t = cast(type_rec*, type_records[type_index])
	t.num_fields = 0
	t.field_names.clear()
	t.field_types.clear()
	t.total_size = size
	t.pointer_level = 0


void type_add_arg(int type_index, char* field, int field_type):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	int num_fields = t.num_fields
	if (verbosity > 0):
		print_int(c"num_fields: ", num_fields)
		print2(c"adding field: ")
		print2(field)
		print2(c"(")
		print2(itoa(field_type))
		println2(c")")
	t.field_names.push(field)
	t.field_types.push(field_type)
	t.num_fields = num_fields + 1
	# Update total size. Structs sum fields; unions take the largest field.
	int field_size = type_get_size(field_type)
	if (type_get_kind(type_index) == type_kind_union):
		if (field_size > t.total_size): t.total_size = field_size
	else: t.total_size = t.total_size + field_size


# Pad a finished record to an explicit size (never below the fields'
# own): a sum type's payload union rounds up to whole words
# (grammar/sum_type.w), so the enclosing value is word-sized storage.
void type_set_size(int type_index, int size):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	if (size > t.total_size): t.total_size = size


int type_get_arg(int type_index, char* field):
	type_index = type_canonical(type_index)
	if (verbosity > 0):
		print2(c"type_get_arg(")
		print2(itoa(type_index))
		print2(c", '")
		print2(field)
		println2(c"')")
	type_rec* t = cast(type_rec*, type_records[type_index])
	int num_fields = t.num_fields
	if (verbosity > 0): print_int(c"num_fields: ", num_fields)
	for i in range(num_fields):
		char* f = t.field_names[i]
		if (verbosity > 0):
			print2(itoa(i))
			print2(c": ")
			print2(field)
			print2(c" ?= ")
			print2(str_from_cstr(f))
			println2(c"")
		if (strcmp(field, f) == 0):
			return i
	return -1


# Did-you-mean support (compiler/diagnostics.w, #377): offer the
# struct's field names for a misspelled member, and every named type for
# a misspelled type name. Derived records (pointers, arrays, maps, ...)
# carry names that are not identifiers, which the suggester can never
# pick for an identifier-shaped query within its edit budget anyway.
void type_suggest_fields(char* field, int type_index):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	diag_suggest_begin(field)
	int i = 0
	while (i < t.num_fields):
		diag_suggest_consider(t.field_names[i])
		i = i + 1
	diag_suggest_finish()


void type_suggest_names(char* name):
	diag_suggest_begin(name)
	int i = 0
	while (i < type_records.length):
		diag_suggest_consider(cast(char*, type_record(i).name))
		i = i + 1
	diag_suggest_finish()


# from type_index, return the offset of the field
int type_get_field_offset(int type_index, char* field):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	int num_fields = t.num_fields
	int offset = 0
	for i in range(num_fields):
		char* f = t.field_names[i]
		if (strcmp(field, f) == 0):
			return offset
		int field_type = t.field_types[i]
		int field_size = type_get_size(field_type)
		if (type_get_kind(type_index) != type_kind_union): offset = offset + field_size
	return -1


# Field name by 0-based field index
char* type_get_field_name_at(int type_index, int i):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.field_names[i]


# Field type by 0-based field index
int type_get_field_type_at(int type_index, int i):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	return t.field_types[i]


# Byte offset of the field at 0-based index i
int type_get_field_offset_at(int type_index, int i):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	int offset = 0
	int j = 0
	if (type_get_kind(type_index) == type_kind_union): return 0
	while (j < i):
		offset = offset + type_get_size(t.field_types[j])
		j = j + 1
	return offset


# return type.field.type
int type_get_field_type(int type_index, char* field):
	type_index = type_canonical(type_index)
	type_rec* t = cast(type_rec*, type_records[type_index])
	int num_fields = t.num_fields
	for i in range(num_fields):
		char* f = t.field_names[i]
		int field_type = t.field_types[i]
		if (strcmp(field, f) == 0):
			return field_type
	return -1


void type_print(int type_index):
	type_index = type_real(type_index)
	# print_int("type_print: ", type_index)
	type_rec* t = type_record(type_index)
	int i = 0
	int num_fields = t.num_fields
	print2((itoa(type_index)))
	print2(c":")
	if (num_fields > 0):
		print2(c"struct ")
		char* type_name = t.name
		print_n(type_name, strlen(type_name))
		print2(c": ")
	else:
		char* type_name = t.name
		print_n(type_name, strlen(type_name))
	# print_int("num_fields: ", num_fields)
	if (num_fields <= 0):
		println2(c"")
		return;
	print2(c"(")
	while (i < num_fields):
		char* field_name = t.field_names[i]
		int field_type = t.field_types[i]
		type_rec* field_type_name = type_record(field_type)

		if (i > 0): print2(c"; ")

		char* printed_field_type = field_type_name.name
		print_n(printed_field_type, strlen(printed_field_type))
		print2(c" ")
		print_n(field_name, strlen(field_name))

		i = i + 1

	println2(c"")


# Sizes use the global target word_size: 'int', 'uint' and 'pointer' are
# word-sized (8 bytes when compiling for x64) while the explicit-width
# types (int32, int16, ...) keep their fixed sizes on every target.
void push_basic_types():
	type_safe_used = 0
	# Callers that never pick a target (unit tests) default to 32-bit
	if (word_size == 0):
		word_size = 4
		word_size_log2 = 2

	type_records = new list[int]
	type_index_indexed = -1
	type_kind_alias = 1
	type_kind_function = 2
	type_kind_union = 3
	type_kind_enum = 4
	type_kind_const = 5
	type_push_size(c"void", 0)
	type_push_size(c"int", word_size)
	type_push_size(c"char", 1)
	type_push_size(c"constant", 0)
	type_push_size(c"function", 0)
	bool_type = type_push_size(c"bool", 1)

	# newer types, use these for now until void/int/char are fixed:
	type_push_size(c"byte", 1)
	type_push_size(c"int16", 2)
	type_push_size(c"int32", 4)
	int64_type = type_push_size(c"int64", 8)
	type_push_size(c"pointer", word_size)
	type_push_size(c"int8", 1)

	uint_type = type_push_size(c"uint", word_size)
	uint32_type = type_push_size(c"uint32", 4)
	uint16_type = type_push_size(c"uint16", 2)
	uint8_type = type_push_size(c"uint8", 1)
	uint64_type = type_push_size(c"uint64", 8)

	# IEEE-754 floating point. 'float' is an alias of float32 by kind (see
	# type_float_kind); float16/bfloat16 are storage-only (math in float32).
	float32_type = type_push_size(c"float32", 4)
	float64_type = type_push_size(c"float64", 8)
	float16_type = type_push_size(c"float16", 2)
	bfloat16_type = type_push_size(c"bfloat16", 2)
	float_type = type_push_size(c"float", 4)
	float32_value_type = type_push_size(c"float32 value", 0)
	float64_value_type = type_push_size(c"float64 value", 0)
	string_type = type_push_size(c"string", word_size)
	type_set_kind(string_type, type_kind_string)
	string_value_type = type_push_size(c"string value", 0)
	type_set_kind(string_value_type, type_kind_string)
	string_literal_type = type_push_size(c"string value", 0)
	type_set_kind(string_literal_type, type_kind_string)

	# Dynamic 'var': one word holding a pointer to a heap-allocated
	# tagged box (structures/w_dynamic.w). The value pseudo-type follows
	# the string convention: eax already holds the box pointer.
	var_type = type_push_size(c"var", word_size)
	type_set_kind(var_type, type_kind_var)
	var_value_type = type_push_size(c"var value", 0)
	type_set_kind(var_value_type, type_kind_var)

	# Common pointer types; type_name() creates any others on demand
	type_push_pointer(c"int", word_size, 1)
	type_push_pointer(c"int", word_size, 2)
	type_push_pointer(c"char", word_size, 1)
	type_push_pointer(c"char", word_size, 2)
	type_push_pointer(c"byte", word_size, 1)
	type_push_pointer(c"byte", word_size, 2)
	type_push_pointer(c"void", word_size, 1)
	type_push_pointer(c"void", word_size, 2)
	type_push_pointer(c"int32", word_size, 1)
	type_push_pointer(c"int64", word_size, 1)
	type_push_pointer(c"uint", word_size, 1)
	type_push_pointer(c"uint64", word_size, 1)
	type_push_pointer(c"bool", word_size, 1)
	type_push_pointer(c"function", word_size, 1)
	type_push_pointer(c"float", word_size, 1)
	type_push_pointer(c"float32", word_size, 1)
