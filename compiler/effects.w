/*
Computed effect sets and the marks @no_io, @no_alloc and @pure (unit F1
of docs/projects/rattle_gap_plan.md; the user-facing description is
docs/projects/effect_marks.md).

One record per function, keyed by the function's symbol-table offset
like the inliner's (compiler/inline_table.w): a word of flags (the
effect set, the marks, how the set was obtained) and one "reason" per
effect a mark can forbid, which is what an error message prints. The
unit emits no code: every hook below only reads what the emitters were
about to do.

The set has five members. io, alloc and global_write are the effects a
mark can forbid; asm and indirect say why a set is not known and each
implies all three.

  io            a raw system-call built-in (the asm runtime stubs:
                syscall, syscall7, the socket stubs, thread_create,
                ...), an extern, c_lib or c_import function, a wasi_*
                import stub
  alloc         the allocator's entry points (malloc, free and realloc
                of lib/memory.w), and so everything built on them: 'new'
                (__w_new_object), growth of a built-in list, map or set,
                string building
  global_write  an assignment ('=', a compound operator, '++', '--', a
                parallel assignment, a map or ndarray element store)
                whose target expression begins at a global variable:
                'g = v', 'g.f = v', 'g[i] = v', '*g = v', 'g.p.q = v'
  asm           an 'asm <isa>:' body, raw_asm(...) or an asm_native
                block
  indirect      a call through a function pointer, or one of the
                control-transfer stubs (setjmp, longjmp, gen_switch,
                function_call, the context switches)

How a set is computed, in the compiler's single pass:

- While a definition's body compiles, every function symbol the code
  generator is handed adds that function's set: sym_emit_value (a
  function's address, which is every call on arm64 and wasm and every
  function used as a value), sym_emit_call and direct_call_record_aux
  (the x86 direct and register calls and the inlined bodies,
  grammar/stack_slot.w), c_abi_function_value. These are below both
  front ends, so the AST and the streaming grammar feed them the same
  sequence, and they see the helper calls the compiler emits itself
  (list growth, map inserts, 'new', string concatenation) exactly as
  they see a call the source wrote. Naming a function without calling
  it adds its set too: its address is about to escape.
- A callee whose body was compiled earlier has a computed set. One
  known only by a prototype contributes what the prototype's marks
  allow, or io, alloc and global_write when it has none. A generic
  function's instances are compiled after every user file
  (grammar/generic.w), so a call of one is charged the same way, by the
  marks on the generic definition; each instance is checked against
  them when it is compiled. A function calling itself adds nothing.
- A call of a function that never returns adds nothing
  (function_is_noreturn, grammar/type_check.w: exit, the trap helpers,
  every 'die' helper whose body cannot complete). Otherwise nothing
  with an index or a division could be @no_io: the bounds and division
  traps print and exit. The compiler's own trap paths are also skipped
  where they are emitted (effects_suspend in grammar/postfix_expr.w),
  since a helper named before its definition has no record yet.
- Four groups of names are trusted roots, because their bodies do more
  than the effect they stand for (effects_root_bits): the allocator's
  entry points are alloc and nothing else although they reach mmap and
  keep free lists in globals; the hash seed's one-time getrandom draw
  (__w_hash_seed_init) is alloc too, so building a map or a set is not
  I/O; the assertion helpers of lib/assert.w
  have no effect although their failure path prints and exits; the
  wasi_* prototypes of the wasm syscall layer are io. The helpers of
  the deferred runtimes (grammar/lazy_runtime.w: f-strings, print, var,
  the json codec) are not compiled when their callers are, so they are
  charged from a table too (effects_lazy_bits).
- '@assume_pure' on a definition discards what its body does: the
  record is the empty set, unchecked. It is the escape for an audited
  leaf (an asm kernel, a memo table).

A mark is checked where the effect arrives, not at the end of the
body, so the error points at the call or the assignment that brought
it in. Its text names the callee and follows the reasons down:
"function 'f' is marked @no_io but calls 'g', which performs I/O
through 'h' -> 'syscall'".

The store target: both front ends report the first identifier of an
assignment's target expression. The streaming grammar arms
effects_target_first before it parses the target (grammar/expression.w)
and identifier_value_at fills it; the AST emitter walks the target's
tree down its left links (code_generator/expression_ast.w). A store
through a local pointer or a parameter is not a global write, whatever
it points at.

Sets differ by target where the sources do (lib/__arch__/, an asm block
for one ISA), never by front end or optimization flag.

This file is imported at the end of compiler/symbol_table.w and is
compiled by the committed seed: only seed-understood syntax here.
*/


# The effect set (bits 0-4), the marks (bits 5-8) and how the record
# came about.
const int effect_io = 1
const int effect_alloc = 2
const int effect_global_write = 4
const int effect_asm = 8
const int effect_indirect = 16
const int effect_mask = 31
const int effect_base = 7
const int effect_mark_no_io = 32
const int effect_mark_no_alloc = 64
const int effect_mark_pure = 128
const int effect_mark_assume = 256
const int effect_mark_mask = 480
# The record holds a set callers may read: a compiled body, a root, a
# built-in, an extern
const int effect_defined = 512
const int effect_noreturn = 1024
# The set was given, not computed from the body: 1 the roots table, 2 a
# built-in stub, 3 an extern function, 4 '@assume_pure'
const int effect_given_shift = 11
const int effect_given_mask = 14336

# A reason is 0 (none), a construct (negative), or (id + 1) << 2 | kind:
# kind 0 a callee with a readable set, 1 a callee charged from its
# declaration, 2 a global variable, 3 a name in effects_names.
const int effect_reason_asm_body = -1
const int effect_reason_raw_asm = -2
const int effect_reason_asm_native = -3
const int effect_reason_indirect = -4

# effects_names kinds
const int effect_name_runtime = 1
const int effect_name_generic = 2


# Four words per record: flags, then the reason for io, alloc and
# global_write.
int* effects_recs
int effects_rec_count
int effects_rec_capacity
# Symbol offset -> record index, open addressing (keys 0 when empty: no
# record sits at table offset 0, a name precedes it).
int* effects_hash_keys
int* effects_hash_vals
int effects_hash_size
int effects_hash_count

# The definition being compiled; effects_cur_sym is 0 outside one.
int effects_cur_sym
int effects_cur_bits
int effects_cur_marks
int effects_cur_reason_io
int effects_cur_reason_alloc
int effects_cur_reason_gw
char* effects_cur_name
# The last symbol noted in this definition: a repeat adds nothing.
int effects_last_noted
# >0 while the emitters write a path that is not the function's own
# (a compiler-emitted trap call).
int effects_suspended

# Marks parsed for the declaration that follows
# (grammar/object_attributes.w), and the ones a generic definition
# hands its instance (grammar/generic.w).
int effects_pending_marks
int effects_instance_marks
int* effects_generic_marks
int effects_generic_capacity

# The first identifier of the assignment target being parsed: 0 idle,
# -2 armed and nothing seen, -1 armed and not a symbol, else the symbol.
int effects_target_first

# Names a reason refers to when there is no symbol yet: a deferred
# runtime helper, a generic function.
list[char*] effects_names
list[int] effects_name_kinds
map[char*, int] effects_name_index


int effects_hash_slot(int sym):  # overflow: wrap (a multiplicative hash)
	int mask = effects_hash_size - 1
	int i = (sym * 40503 + (sym >> 11)) & mask
	while (1):
		int k = effects_hash_keys[i]
		if ((k == sym) || (k == 0)): return i
		i = (i + 1) & mask
	return -1


void effects_hash_put(int sym, int r):
	if ((effects_hash_count + 1) * 2 > effects_hash_size):
		int* old_keys = effects_hash_keys
		int* old_vals = effects_hash_vals
		int old_size = effects_hash_size
		int size = old_size * 2
		if (size < 1024): size = 1024
		effects_hash_keys = cast(int*, malloc(size * __word_size__))
		effects_hash_vals = cast(int*, malloc(size * __word_size__))
		effects_hash_size = size
		for i in range(size): effects_hash_keys[i] = 0
		for i in range(old_size):
			if (old_keys[i] != 0):
				int j = effects_hash_slot(old_keys[i])
				effects_hash_keys[j] = old_keys[i]
				effects_hash_vals[j] = old_vals[i]
		if (old_size > 0):
			free(cast(char*, old_keys))
			free(cast(char*, old_vals))
	int slot = effects_hash_slot(sym)
	if (effects_hash_keys[slot] == 0): effects_hash_count = effects_hash_count + 1
	effects_hash_keys[slot] = sym
	effects_hash_vals[slot] = r


# The record of the function at table offset sym, or -1.
int effects_lookup(int sym):
	if (effects_hash_size == 0): return -1
	int slot = effects_hash_slot(sym)
	if (effects_hash_keys[slot] != sym): return -1
	return effects_hash_vals[slot]


# The record of sym, created empty when there is none.
int effects_record(int sym):
	int r = effects_lookup(sym)
	if (r >= 0): return r
	if (effects_rec_count == effects_rec_capacity):
		int old_bytes = effects_rec_capacity * 4 * __word_size__
		int capacity = effects_rec_capacity * 2
		if (capacity < 512): capacity = 512
		if (old_bytes == 0): effects_recs = cast(int*, malloc(capacity * 4 * __word_size__))
		else: effects_recs = cast(int*, realloc(cast(char*, effects_recs), old_bytes, capacity * 4 * __word_size__))
		effects_rec_capacity = capacity
	r = effects_rec_count
	effects_rec_count = r + 1
	for i in range(4): effects_recs[r * 4 + i] = 0
	effects_hash_put(sym, r)
	return r


# The flags of sym's record, 0 when it has none.
int effects_flags(int sym):
	int r = effects_lookup(sym)
	if (r < 0): return 0
	return effects_recs[r * 4]


# What a callee known only by its marks may still do.
int effects_allowed(int marks):
	if (marks & (effect_mark_pure | effect_mark_assume)): return 0
	int bits = effect_base
	if (marks & effect_mark_no_io): bits = bits - effect_io
	if (marks & effect_mark_no_alloc): bits = bits - effect_alloc
	return bits


# path is the source file rel ('lib/memory.w'), wherever it resolved.
int effects_path_is(char* path, char* rel):
	if (path == 0): return 0
	int n = strlen(path)
	int m = strlen(rel)
	if (n < m): return 0
	if (strcmp(path + n - m, rel) != 0): return 0
	return (n == m) || (path[n - m - 1] == '/')


# The trusted roots: the set a function named name, declared in the file
# at path, is given whatever its body does; -1 for everything else. To
# add a root, add a line here and a row to the table in
# docs/projects/effect_marks.md.
int effects_root_bits(char* path, char* name):
	if (path == 0): return -1
	# The allocator: malloc reaches mmap and keeps its free lists in
	# globals, and none of that is what a caller means by io or a global
	# write.
	if (effects_path_is(path, c"lib/memory.w")):
		if ((strcmp(name, c"malloc") == 0) || (strcmp(name, c"free") == 0) || (strcmp(name, c"realloc") == 0)): return effect_alloc
		return -1
	# The hash seed: the first table created draws it with getrandom and
	# caches it in globals. Like the allocator's mmap, that is not what a
	# caller means by io: building a map or a set is alloc.
	if (effects_path_is(path, c"structures/hash_table.w")):
		if (strcmp(name, c"__w_hash_seed_init") == 0): return effect_alloc
		return -1
	# Assertion helpers: their failure path prints and exits, like a trap
	if (effects_path_is(path, c"lib/assert.w")): return 0
	# The wasm syscall layer's import stubs, defined by the code generator
	if (effects_path_is(path, c"lib/__arch__/wasm/syscalls.w")):
		if (starts_with(name, c"wasi_")): return effect_io
	return -1


# An asm runtime stub (declared with the 'function' pseudo-type, no W
# body): the byte swaps and the TLS size are pure, the control transfers
# are indirect, and every other stub is a raw entry to the kernel.
int effects_stub_flags(char* name):
	int given = 2 << effect_given_shift
	if ((strcmp(name, c"swap_endian") == 0) || (strcmp(name, c"swap_endian16") == 0) || (strcmp(name, c"__w_tls_size") == 0)): return effect_defined | given
	if ((strcmp(name, c"setjmp") == 0) || (strcmp(name, c"longjmp") == 0) || (strcmp(name, c"repl_setjmp") == 0) || (strcmp(name, c"repl_longjmp") == 0)): return effect_base | effect_indirect | effect_defined | given
	if ((strcmp(name, c"get_context") == 0) || (strcmp(name, c"store_context") == 0) || (strcmp(name, c"gen_switch") == 0) || (strcmp(name, c"function_call") == 0) || (strcmp(name, c"signal_trampoline") == 0)): return effect_base | effect_indirect | effect_defined | given
	return effect_io | effect_defined | given


# The helpers of the deferred runtimes are compiled after their callers
# (grammar/lazy_runtime.w), so their sets are given here. Each must be a
# superset of what the helper's body computes; tests/effects_test.w
# checks that against 'w symbols --json'.
int effects_lazy_bits(char* name):
	# f-strings, var boxes and arithmetic: they build strings and objects
	if (starts_with(name, c"__w_template") || starts_with(name, c"__w_var_")): return effect_alloc
	# the prelude: pure arithmetic and scans
	if ((strcmp(name, c"__w_max") == 0) || (strcmp(name, c"__w_min") == 0) || (strcmp(name, c"__w_abs") == 0) || (strcmp(name, c"strlen") == 0)): return 0
	if ((strcmp(name, c"__w_any") == 0) || (strcmp(name, c"__w_all") == 0)): return 0
	# string splitting and joining, an enum's name
	if ((strcmp(name, c"__w_split") == 0) || (strcmp(name, c"__w_join") == 0) || (strcmp(name, c"__w_enum_name") == 0)): return effect_alloc
	# print and println (their writes go through the print hook, a
	# function pointer) and to_json, which shares the float printer
	if (starts_with(name, c"__w_print") || (strcmp(name, c"__w_json_encode") == 0)): return effect_base | effect_indirect
	# input, read_all, ints, lines, words, from_json
	return effect_base


void effects_update_active():
	effects_active = (effects_cur_sym != 0) && (effects_suspended == 0) && ((effects_cur_marks & effect_mark_assume) == 0)


# The compiler is about to emit a path that is not the function's own
# doing (the bounds and division trap calls): nothing is noted until
# effects_resume.
void effects_suspend():
	effects_suspended = effects_suspended + 1
	effects_active = 0


void effects_resume():
	effects_suspended = effects_suspended - 1
	effects_update_active()


char* effects_bit_name(int bit):
	if (bit == effect_io): return c"io"
	if (bit == effect_alloc): return c"alloc"
	if (bit == effect_global_write): return c"global_write"
	if (bit == effect_asm): return c"asm"
	return c"indirect"


char* effects_bit_phrase(int bit):
	if (bit == effect_io): return c"performs I/O"
	if (bit == effect_alloc): return c"allocates"
	return c"writes a global"


# The mark of the current definition that forbids bit, as written.
char* effects_mark_for(int bit):
	int marks = effects_cur_marks
	if ((bit == effect_io) && (marks & effect_mark_no_io)): return c"@no_io"
	if ((bit == effect_alloc) && (marks & effect_mark_no_alloc)): return c"@no_alloc"
	return c"@pure"


char* effects_symbol_name(int t):
	char* name = sym_record_name(t)
	if (name == 0): return c"?"
	return name


# The reason sym's record keeps for bit, 0 when it has none to follow.
int effects_reason_of(int sym, int bit):
	int r = effects_lookup(sym)
	if (r < 0): return 0
	if (effects_recs[r * 4] & effect_given_mask): return 0
	if (bit == effect_io): return effects_recs[r * 4 + 1]
	if (bit == effect_alloc): return effects_recs[r * 4 + 2]
	return effects_recs[r * 4 + 3]


char* effects_construct_text(int reason):
	if (reason == effect_reason_asm_body): return c"asm body"
	if (reason == effect_reason_raw_asm): return c"raw_asm"
	if (reason == effect_reason_asm_native): return c"asm_native block"
	return c"function-pointer call"


# The rest of the message after "calls 'g', which <phrase>": the names
# g's own reasons lead through, at most six hops.
void effects_describe_chain(int sym, int bit):
	int hops = 0
	while (hops < 6):
		int reason = effects_reason_of(sym, bit)
		if (reason == 0): return
		if (reason < 0):
			diag_part(c" (")
			diag_part(effects_construct_text(reason))
			diag_part(c")")
			return
		int kind = reason & 3
		int id = (reason >> 2) - 1
		if (kind == 2):
			diag_part(c" (global '")
			diag_part(effects_symbol_name(id))
			diag_part(c"')")
			return
		if (hops == 0): diag_part(c" through '")
		else: diag_part(c" -> '")
		if (kind == 3):
			diag_part(effects_names[id])
			diag_part(c"'")
			return
		diag_part(effects_symbol_name(id))
		diag_part(c"'")
		if (kind == 1):
			diag_part(c" (declared, not yet defined)")
			return
		sym = id
		hops = hops + 1


# What the current definition did to get bit, for the message after
# "but ".
void effects_describe(int bit, int reason):
	if (reason == effect_reason_asm_body):
		diag_part(c"has an asm body, which is treated as every effect")
		return
	if (reason == effect_reason_raw_asm):
		diag_part(c"contains raw_asm, which is treated as every effect")
		return
	if (reason == effect_reason_asm_native):
		diag_part(c"contains an asm_native block, which is treated as every effect")
		return
	if (reason < 0):
		diag_part(c"calls through a function pointer, which is treated as every effect")
		return
	int kind = reason & 3
	int id = (reason >> 2) - 1
	if (kind == 2):
		diag_part(c"writes global '")
		diag_part(effects_symbol_name(id))
		diag_part(c"'")
		return
	if (kind == 3):
		if (effects_name_kinds[id] == effect_name_generic):
			diag_part(c"calls generic function '")
			diag_part(effects_names[id])
			diag_part(c"', whose instances are compiled later and which carries no mark that rules this out")
			return
		diag_part(c"calls the runtime helper '")
		diag_part(effects_names[id])
		diag_part(c"', which ")
		diag_part(effects_bit_phrase(bit))
		return
	diag_part(c"calls '")
	diag_part(effects_symbol_name(id))
	if (kind == 1):
		diag_part(c"', which is declared but not yet defined and carries no mark that rules this out")
		return
	diag_part(c"', which ")
	# A callee that writes the global itself reads better named
	int inner = effects_reason_of(id, bit)
	if ((bit == effect_global_write) && (inner > 0) && ((inner & 3) == 2)):
		diag_part(c"writes global '")
		diag_part(effects_symbol_name((inner >> 2) - 1))
		diag_part(c"'")
		return
	diag_part(effects_bit_phrase(bit))
	effects_describe_chain(id, bit)


void effects_violation(int bit, int reason):
	diag_part(c"function '")
	diag_part(effects_cur_name)
	diag_part(c"' is marked ")
	diag_part(effects_mark_for(bit))
	diag_part(c" but ")
	effects_describe(bit, reason)
	type_error(c"")


# The current definition does bits, for reason. Only the bits it did
# not have yet are recorded, and a mark is checked against those: one
# error per effect per function, where the effect first arrives.
void effects_add(int bits, int reason):
	int fresh = bits & (effect_mask ^ (effects_cur_bits & effect_mask))
	if (fresh == 0): return
	effects_cur_bits = effects_cur_bits | fresh
	if (fresh & effect_io): effects_cur_reason_io = reason
	if (fresh & effect_alloc): effects_cur_reason_alloc = reason
	if (fresh & effect_global_write): effects_cur_reason_gw = reason
	int marks = effects_cur_marks
	if (marks == 0): return
	if ((fresh & effect_io) && (marks & (effect_mark_no_io | effect_mark_pure))): effects_violation(effect_io, reason)
	else if ((fresh & effect_alloc) && (marks & (effect_mark_no_alloc | effect_mark_pure))): effects_violation(effect_alloc, reason)
	else if ((fresh & effect_global_write) && (marks & effect_mark_pure)): effects_violation(effect_global_write, reason)


# A function symbol the emitters were handed (sym_emit_value,
# sym_emit_call, direct_call_record_aux, c_abi_function_value; callers
# test effects_active first): the function at table offset t is called,
# or its address taken, by the definition being compiled.
void effects_note_symbol(int t):
	if ((t == effects_last_noted) || (t == effects_cur_sym)): return
	int flags = effects_flags(t)
	int reason = (t + 1) << 2
	int bits = 0
	if ((flags & effect_defined) == 0):
		if (load_int(table + t + 10) != 2): return
		if (sym_is_asm_stub(t)):
			# A built-in: classify it by name once, and keep the answer
			flags = effects_stub_flags(effects_symbol_name(t))
			int stub = effects_record(t)
			effects_recs[stub * 4] = flags
		else:
			bits = effects_allowed(flags & effect_mark_mask)
			reason = reason | 1
	if (flags & effect_defined):
		if (flags & effect_noreturn):
			effects_last_noted = t
			return
		bits = flags & effect_mask
	effects_last_noted = t
	effects_add(bits, reason)


# A callee with no symbol yet (kind effect_name_runtime: a deferred
# runtime helper; effect_name_generic: a generic function, charged by
# its definition's marks).
void effects_note_named(char* name, int kind, int bits):
	if (effects_active == 0): return
	if ((bits & (effect_mask ^ (effects_cur_bits & effect_mask))) == 0): return
	if (effects_names == 0):
		effects_names = new list[char*]
		effects_name_kinds = new list[int]
		effects_name_index = new map[char*, int]
	int id = 0
	if (name in effects_name_index): id = effects_name_index[name]
	else:
		id = effects_names.length
		char* copy = strclone(name)
		effects_names.push(copy)
		effects_name_kinds.push(kind)
		effects_name_index[copy] = id
	effects_add(bits, ((id + 1) << 2) | 3)


void effects_note_lazy(char* name):
	if (effects_active): effects_note_named(name, effect_name_runtime, effects_lazy_bits(name))


int effects_generic_def_marks(int def):
	if (def >= effects_generic_capacity): return 0
	return effects_generic_marks[def]


void effects_note_generic(int def, char* name):
	if (effects_active): effects_note_named(name, effect_name_generic, effects_allowed(effects_generic_def_marks(def)))


# A generic function definition was registered as def
# (grammar/object_attributes.w): it keeps the pending marks for its
# instances and for the calls that precede them.
void effects_generic_definition(int def):
	int marks = effects_pending_marks
	effects_pending_marks = 0
	if ((marks == 0) || (def < 0)): return
	if (def >= effects_generic_capacity):
		int old = effects_generic_capacity
		int capacity = old * 2
		if (capacity < 64): capacity = 64
		while (capacity <= def): capacity = capacity * 2
		int* grown = cast(int*, malloc(capacity * __word_size__))
		for i in range(capacity): grown[i] = 0
		for i in range(old): grown[i] = effects_generic_marks[i]
		if (old != 0): free(cast(char*, effects_generic_marks))
		effects_generic_marks = grown
		effects_generic_capacity = capacity
	effects_generic_marks[def] = marks


# grammar/generic.w is about to compile an instance of def through
# function_definition.
void effects_generic_instantiate(int def):
	effects_instance_marks = effects_generic_def_marks(def)


# An asm body, raw_asm or an asm_native block (every effect and asm), or
# a call through a function pointer (every effect and indirect).
void effects_note_construct(int reason):
	if (effects_active == 0): return
	int bits = effect_base | effect_asm
	if (reason == effect_reason_indirect): bits = effect_base | effect_indirect
	effects_add(bits, reason)


# An assignment whose target began at the symbol t (effects_target_take's
# result, or the AST emitter's walk): a global write when t is a global
# variable.
void effects_note_store(int t):
	if ((effects_active == 0) || (t <= 0)): return
	if (effects_cur_bits & effect_global_write): return
	int scope = table[t + 1]
	if ((scope != 'D') && (scope != 'U')): return
	if (load_int(table + t + 10) != 1): return
	effects_add(effect_global_write, ((t + 1) << 2) | 2)


# The target of an assignment is about to be parsed: returns the state
# effects_target_take restores.
int effects_target_arm():
	int saved = effects_target_first
	effects_target_first = -2
	return saved


# The target was parsed: its first identifier's symbol, or -1. An outer
# target that had seen no identifier yet takes this one as its first.
int effects_target_take(int saved):
	int mine = effects_target_first
	if ((saved == -2) && (mine != -2)): effects_target_first = mine
	else: effects_target_first = saved
	if (mine == -2): return -1
	return mine


# An extern, c_lib or c_import function: its body is not W, so it is io.
void effects_extern_function(int sym):
	int r = effects_record(sym)
	effects_recs[r * 4] = effect_io | effect_defined | (3 << effect_given_shift)


# Definitions do not nest (a generic instance is compiled after every
# user file, grammar/generic.w), so closing one leaves no current
# function.
void effects_definition_close():
	if (effects_cur_name != 0): free(effects_cur_name)
	effects_cur_name = 0
	effects_cur_sym = 0
	effects_cur_marks = 0
	effects_last_noted = 0
	effects_update_active()


# function_definition (grammar/program.w) opens a definition or a
# prototype of the function at table offset sym: its marks are the ones
# just parsed, the ones its generic definition carries, and the ones an
# earlier prototype recorded.
void effects_definition_begin(int sym, char* name):
	if (effects_cur_name != 0): free(effects_cur_name)
	int marks = effects_pending_marks | effects_instance_marks
	effects_pending_marks = 0
	effects_instance_marks = 0
	marks = marks | (effects_flags(sym) & effect_mark_mask)
	effects_cur_sym = sym
	effects_cur_bits = 0
	effects_cur_marks = marks
	effects_cur_reason_io = 0
	effects_cur_reason_alloc = 0
	effects_cur_reason_gw = 0
	effects_cur_name = strclone(name)
	effects_last_noted = 0
	effects_target_first = 0
	effects_update_active()


# The declaration was a prototype: it keeps its marks for the callers
# that precede the definition, or takes a root's set at once.
void effects_definition_prototype():
	int sym = effects_cur_sym
	int flags = effects_flags(sym) | effects_cur_marks
	int root = effects_root_bits(filename, effects_cur_name)
	if (root >= 0): flags = (flags & effect_mark_mask) | root | effect_defined | (1 << effect_given_shift)
	if (flags != 0):
		# (the record first: creating it may move effects_recs)
		int r = effects_record(sym)
		effects_recs[r * 4] = flags
	effects_definition_close()


# The body is complete: store the set. noreturn: the body can never
# return (function_is_noreturn), so calls of it add nothing.
void effects_definition_end(int noreturn):
	int sym = effects_cur_sym
	int flags = (effects_cur_bits & effect_mask) | effects_cur_marks | effect_defined
	int root = effects_root_bits(filename, effects_cur_name)
	if (effects_cur_marks & effect_mark_assume): flags = effects_cur_marks | effect_defined | (4 << effect_given_shift)
	else if (root >= 0): flags = root | effects_cur_marks | effect_defined | (1 << effect_given_shift)
	if (noreturn): flags = flags | effect_noreturn
	int r = effects_record(sym)
	effects_recs[r * 4] = flags
	effects_recs[r * 4 + 1] = effects_cur_reason_io
	effects_recs[r * 4 + 2] = effects_cur_reason_alloc
	effects_recs[r * 4 + 3] = effects_cur_reason_gw
	effects_definition_close()


# A new compile in the same process (the REPL, tests that link twice):
# the symbol table is rebuilt, so every record is stale.
void effects_reset():
	effects_rec_count = 0
	effects_hash_count = 0
	for i in range(effects_hash_size): effects_hash_keys[i] = 0
	effects_cur_sym = 0
	effects_cur_marks = 0
	effects_suspended = 0
	effects_pending_marks = 0
	effects_instance_marks = 0
	effects_target_first = 0
	effects_last_noted = 0
	for i in range(effects_generic_capacity): effects_generic_marks[i] = 0
	effects_active = 0


# 'w symbols --json': the "effects" array of the function at table
# offset sym, in the fixed order io, alloc, global_write, asm, indirect,
# then "marks" when it has any and "effects_from" when the set was given
# rather than computed. A function with no body in this compile reports
# what a caller is charged for it.
void effects_emit_json(int sym):
	int flags = effects_flags(sym)
	if (((flags & effect_defined) == 0) && sym_is_asm_stub(sym)): flags = effects_stub_flags(effects_symbol_name(sym))
	int bits = effects_allowed(flags & effect_mark_mask)
	int from = 5
	if (flags & effect_defined):
		bits = flags & effect_mask
		from = (flags & effect_given_mask) >> effect_given_shift
	diag_write_cstr(c", ")
	diag_write_json_string(c"effects")
	diag_write_cstr(c": [")
	int first = 1
	int bit = 1
	while (bit <= effect_indirect):
		if (bits & bit):
			if (first == 0): diag_write_cstr(c", ")
			diag_write_json_string(effects_bit_name(bit))
			first = 0
		bit = bit << 1
	diag_write_cstr(c"]")
	if (flags & effect_mark_mask):
		diag_write_cstr(c", ")
		diag_write_json_string(c"marks")
		diag_write_cstr(c": [")
		first = 1
		if (flags & effect_mark_no_io):
			diag_write_json_string(c"no_io")
			first = 0
		if (flags & effect_mark_no_alloc):
			if (first == 0): diag_write_cstr(c", ")
			diag_write_json_string(c"no_alloc")
			first = 0
		if (flags & effect_mark_pure):
			if (first == 0): diag_write_cstr(c", ")
			diag_write_json_string(c"pure")
			first = 0
		if (flags & effect_mark_assume):
			if (first == 0): diag_write_cstr(c", ")
			diag_write_json_string(c"assume_pure")
		diag_write_cstr(c"]")
	if (from != 0):
		char* text = c"declaration"
		if (from == 1): text = c"roots"
		else if (from == 2): text = c"built-in"
		else if (from == 3): text = c"extern"
		else if (from == 4): text = c"assume_pure"
		diag_write_cstr(c", ")
		diag_write_json_field(c"effects_from", text)
