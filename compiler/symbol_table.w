/*
table: stack of symbols
symbol format:
string: symbol
char: \0
char: [DULA]
int: 2: address low word (signed value on 32-bit hosts)
int: 6: type
int: 10: symtype
int: 14: size
int: 18: pointer indirection level
int: 22: number of declared parameters (functions), -1 when unknown
int: 26: declared parameter types (up to 10 slots of 4 bytes each)
int: 66: declaration file index (dwarf.w debug_files), -1 when unknown
int: 70: declaration line (1-based)
int: 74: declaration column (1-based)
int: 78: variadic C import: number of fixed parameters, -1 when not variadic
int: 82: GOT slot vaddr for extern imports, 0 otherwise
int: 86: default-value bitmask: bit i set when parameter i has a default
int: 90: default parameter values (up to 10 slots of 4 bytes each)
int: 130: W variadic function: number of fixed parameters, -1 when not variadic
int: 134: 1 for generator functions (declared with the 'generator' marker)
int: 138: 1 for gpu kernels (declared with the 'kernel' marker)
int: 142: 1 for thread_local globals
int: 146: register a promoted local lives in (hardware number: x86 esi 6 /
          edi 7, x64 r12-r15), 0 for a stack-resident local
          (docs/projects/register_allocation_pgo.md §2.2)
int: 150: pending rel32 call sites (A4)
int: 154: register entry address (O5)
int: 158: the parameters' registers (O5)
int: 162: address high word on 64-bit hosts
int: 166: 1 for an enum constant (a global of enum type is 0: its
          value is not known at compile time), 2 for the symbol an enum
          declaration gives its own type name
*/
char* table
int table_size
int table_pos
int stack_pos

# Lookup cost counters, printed by 'w --stats'. sym_lookup_steps counts
# symbol records visited, which is the metric that actually matters here:
# it is deterministic for a given input, so it can be compared across
# machines and asserted in a test, where wall time cannot.
# sym_lookup_calls is incremented once per call, so the counting itself
# never shows up in a profile.
int sym_lookup_calls
int sym_lookup_steps

# While an 'ensures' clause is compiled at a function exit
# (grammar/contract.w, K1), the records at offsets sym_hide_from up to
# sym_hide_to -- the locals the body declared -- do not resolve, so the
# clause binds its names as it would at the head of the body.
# sym_hide_to is 0 everywhere else.
int sym_hide_from
int sym_hide_to

# --- symbol lookup index -------------------------------------------------
# sym_index_offsets[i] is the table offset of the NUL of the i-th live
# record -- exactly the value sym_lookup returns for it. The array exists
# because the records themselves are variable-length and packed forward,
# so the blob cannot be walked backwards; with the offsets to hand,
# sym_lookup can scan newest-first and stop at the first match, which is
# by construction the innermost declaration.
#
# Mirroring the blob is sound because the blob is append-only: table_pos
# is only ever INCREASED by sym_declare below, and every other assignment
# to it restores a previously saved, smaller value --
# grammar/statement.w:226,257, grammar/program.w:193,499,
# grammar/extern_statement.w:140, grammar/generator_decl.w:150,
# grammar/gpu_for.w:195, grammar/kernel_decl.w:249,
# repl/core.w:434,517,618. Records are never moved or reordered, so a
# position is stable for as long as it is live. Scope exit therefore
# needs no cooperation from any of those sites: sym_index_sync() below
# discards the records they truncated, lazily, on the next use.
#
# Entries are 4-byte ints read with load_int/save_int, not an int* --
# W scales int* indexing by __word_size__, which would silently make
# these 8-byte entries on the 64-bit targets.
#
# sym_index_prev[i] is the position of the previous live record with the
# SAME name as record i (-1: none, -2: retracted, see sym_index_unbind),
# and sym_name_index maps a name to the position of the newest live
# record with that name, or -1 once the name has no live record left.
# Together they turn lookup from a scan into a map read: the map finds
# the newest declaration, and the chain is only walked when that one has
# been truncated away by a scope exit.
#
# The chain is what makes truncation cheap. Popping a record hands its
# name's map entry back to its predecessor, which is O(1) because the
# popped record is the newest live record overall and therefore the head
# of its own name's chain.
char* sym_index_offsets
char* sym_index_prev
int sym_index_count
int sym_index_capacity
map[char*, int] sym_name_index

# sym_index_lint[i] is one byte per index entry for the unused-local and
# shadow rules of 'w check --lint' (compiler/lint.w): 0 untracked, 1 a
# tracked local nothing has referenced yet, 2 a tracked local sym_lookup
# has resolved, 3 a loop variable (never tracked, never shadowed).
char* sym_index_lint


void sym_stats_dump():
	print_int0(c"sym_lookup calls: ", sym_lookup_calls)
	print_int0(c" records visited: ", sym_lookup_steps)
	print_error(c"\x0a")


const int symbol_data_size = 170


int next_token(int t):
	return t + symbol_data_size


int sym_index_offset(int i):
	return load_int(sym_index_offsets + i * 4)


# Records are contiguous, so record i's name begins where record i-1's
# data block ends. sym_declare writes the name at table_pos and leaves
# table_pos at next_token(nul), so the blob has no gaps and this is exact.
int sym_index_name_start(int i):
	if (i == 0): return 0
	return next_token(sym_index_offset(i - 1))


# Grow to hold at least n entries. Never shrinks -- that is what makes
# scope truncation free. The oldlen handed to realloc is always exactly
# what this block was last allocated with, which lib/memory_debug.w
# checks and aborts on. Growing from a null pointer at capacity 0 is
# realloc(0, 0, n), the same call the symbol blob itself makes on the
# first sym_declare.
void sym_index_reserve(int n):
	if (n <= sym_index_capacity): return
	int x = sym_index_capacity
	if (x == 0): x = 1024
	while (x < n): x = x << 1
	sym_index_offsets = realloc(sym_index_offsets, sym_index_capacity * 4, x * 4)
	sym_index_prev = realloc(sym_index_prev, sym_index_capacity * 4, x * 4)
	sym_index_lint = realloc(sym_index_lint, sym_index_capacity, x)
	sym_index_capacity = x


# The top live record must end exactly at table_pos. One comparison,
# always on: it catches a table_pos left off a record boundary, a
# table_pos restored to a LARGER value than the index knows about (which
# would resurrect popped records and make lookups silently miss them),
# and any future append path that bypasses sym_declare.
void sym_index_check():
	if (sym_index_count == 0):
		if (table_pos != 0): error(c"symbol index desync: empty index, non-empty table")
		return
	if (next_token(sym_index_offset(sym_index_count - 1)) != table_pos):
		error(c"symbol index desync: top record does not end at table_pos")


# Bring the index back in step with table_pos after a scope truncation.
# Lazy by design: the truncating sites listed above just move table_pos,
# and the next declare or lookup pays for it. Idempotent, so an error()
# longjmp between a truncation and the next sync is harmless.
# Drop the top live record. It is the newest live record overall, so it
# is the head of its own name's chain: handing the head back to its
# predecessor is the whole repair, and no other name can be affected
# because a map entry only ever holds a position of a record carrying
# that name.
#
# prev == -2 marks a record already retracted by sym_index_unbind: it is
# in no chain and no map entry points at it, and -- the reason this test
# is not merely an optimization -- its name bytes in the blob have been
# deliberately corrupted, so reading a name here would repair the wrong
# key and orphan the real one.
#
# sym_scope_drop_check (set by link_impl for the length of a compile):
# a function symbol that is still undefined and has call sites threaded
# on its chains must not leave the table, because the definition that
# would patch them then declares a fresh record and every one of those
# sites keeps its chain link as a call target. That happened to the trap
# helpers called from the modules compiled before structures/w_list.w
# defines them (declared on first use inside a function body, dropped at
# the body's end); they are now declared up front
# (runtime_helpers_declare, grammar/postfix_expr.w) and this makes a
# repeat an internal error instead of a jump to garbage. The REPL and
# wdbg's evaluator roll entries back, which drops such records on
# purpose, so the check is off outside link_impl.
int sym_scope_drop_check
int sym_value_at(int t);
int sym_rel_chain(int t);
void sym_index_pop():
	int p = sym_index_count - 1
	int previous = load_int(sym_index_prev + p * 4)
	if (previous != -2): sym_name_index[&table[sym_index_name_start(p)]] = previous
	sym_index_count = p
	if (sym_scope_drop_check == 0): return
	int off = sym_index_offset(p)
	if ((table[off + 1] != 'U') || (load_int(table + off + 10) != 2)): return
	if ((sym_value_at(off) == code_offset) && (sym_rel_chain(off) == 0)): return
	char* name = table + sym_index_name_start(p)
	error3(c"internal error: function '", name, c"' was declared inside a scope that ended before its definition, so its call sites would never be patched (declare it in runtime_helpers_declare)")


void sym_index_sync():
	while ((sym_index_count > 0) && (sym_index_offset(sym_index_count - 1) >= table_pos)):
		sym_index_pop()
	sym_index_check()


# Position holding the record whose NUL sits at off, or -1. Offsets are
# strictly increasing, so this is a binary search.
int sym_index_find(int off):
	int lo = 0
	int hi = sym_index_count - 1
	while (lo <= hi):
		int mid = (lo + hi) >> 1
		int v = sym_index_offset(mid)
		if (v == off):
			return mid
		if (v < off): lo = mid + 1
		else: hi = mid - 1
	return -1


# Retract the record whose name starts at name_start from the name index,
# so later lookups can no longer reach it, while the record itself stays
# in the blob and stays visible to the direct table walkers.
#
# wdbg's expression evaluator retires a scratch binding by overwriting the
# first byte of its name in place (debugger/eval.w): the bindings cannot
# be popped, because persistent definitions the same entry made live above
# them. A name-keyed index would keep resolving those names, so the
# retraction has to be explicit.
#
# Returns 1 when a live record really starts at name_start and the caller
# may go on to corrupt the name, 0 when it does not. The 0 case is real: a
# REPL rollback (repl/core.w) can truncate below a recorded binding, after
# which those bytes belong to a different record or to nothing, and
# corrupting them would damage an unrelated live symbol.
int sym_index_unbind(int name_start):
	sym_index_sync()
	char* name = &table[name_start]
	int p = sym_index_find(name_start + strlen(name))
	if (p < 0): return 0
	if (sym_index_name_start(p) != name_start): return 0
	int previous = load_int(sym_index_prev + p * 4)
	if (previous == -2): return 1
	# Unlink p from its name's chain. It is usually the head -- the
	# bindings are the newest records when the eval starts -- but the
	# entry may have redeclared the same name above them, so the interior
	# case has to work too.
	int head = -1
	if (name in sym_name_index): head = sym_name_index[name]
	if (head == p): sym_name_index[name] = previous
	else:
		int q = head
		while (q > p):
			int r = load_int(sym_index_prev + q * 4)
			if (r == p):
				save_int(sym_index_prev + q * 4, previous)
				q = -1
			else: q = r
	save_int(sym_index_prev + p * 4, -2)
	return 1


void sym_table_info():
	print_error(c"sym_table_info(")
	print_int0(c"table_size: ", table_size)
	print_int0(c", table_pos: ", table_pos)
	print_int0(c", stack_pos: ", stack_pos)
	print_error(c")\x0a")


void sym_info(int symbol):
	print_error(c"sym_info(")
	int t = cast(int, table) + symbol
	print_hex0(c"address: ", sym_value_at(symbol))
	print_error(c", visibility: ")
	put_error(load_i(t + 1, 1))
	print_int0(c", type: ", load_int(t + 6))
	print_int0(c", symtype: ", load_int(t + 10))
	print_int0(c", size: ", load_int(t + 14))
	print_int0(c", pointer: ", load_int(t + 18))
	print_error(c")\x0a")


# Returns the table offset of the symbol's data block, or -1 when not found.
# 0 is a valid offset (the first declared symbol), so callers must test for < 0.
# Newest-first scan of the offset index. Superseded by the name index in
# sym_lookup below, but kept as the reference implementation that
# sym_index_selfcheck compares against: it depends on nothing but the
# blob and the offsets, so it is the thing to trust when the two
# disagree.
int sym_index_scan(char* s):
	int i = sym_index_count
	while (i > 0):
		i = i - 1
		int t = sym_index_name_start(i)
		int j = 0
		# Character-identical to the original forward scan, so the
		# matching rule cannot have drifted.
		while ((s[j] == table[t]) && (s[j] != 0)):
			j = j + 1
			t = t + 1

		if (s[j] == table[t]): return sym_index_offset(i)

	return -1


# Set by 'w --stats-selfcheck': compute the lookup both ways and abort on
# any disagreement. One self-compile with this on compares every lookup
# against the scan, which is the exhaustive equivalence check the fixpoint
# cannot give for the REPL and debugger paths.
int sym_index_selfcheck


# Speculative AST binding must not mark a local as used, synchronize the
# index, issue diagnostics, or change lookup counters. Follow any stale
# scope heads without popping them; the committed lookup does that work.
int ns_sym_probe(char* name);   /* compiler/namespace.w */
int sym_probe_exact(char* name);


int sym_probe(char* name):
	# Inside a namespace block or under 'using', unqualified names also
	# resolve through the namespaces in scope (compiler/namespace.w)
	if (ns_lookup_active): return ns_sym_probe(name)
	return sym_probe_exact(name)


int sym_probe_exact(char* name):
	if (sym_name_index == 0): return -1
	if ((name in sym_name_index) == 0): return -1
	int p = sym_name_index[name]
	while (p >= 0):
		int off = sym_index_offset(p)
		if ((off < table_pos) && ((off >= sym_hide_to) || (off < sym_hide_from))): return off
		p = load_int(sym_index_prev + p * 4)
	return -1


# 1 when record t, declared under name, is still in scope: on name's
# chain below table_pos. Unlike sym_probe(name) == t this holds while a
# later declaration shadows the name -- an inner block's local, or the
# parameter of a body inlined at a call site (grammar/inline_call.w)
# whose name a caller's register-resident local also has.
int sym_record_live(char* name, int t):
	if ((t < 0) || (t >= table_pos)): return 0
	if (sym_name_index == 0): return 0
	if ((name in sym_name_index) == 0): return 0
	int p = sym_name_index[name]
	while (p >= 0):
		if (sym_index_offset(p) == t): return 1
		p = load_int(sym_index_prev + p * 4)
	return 0


void inline_note_lookup(char* s, int found);   /* compiler/inline_table.w */
void inline_const_note(int t);   /* grammar/inline_call.w */

int ns_sym_lookup(char* s);   /* compiler/namespace.w */
int sym_lookup_quiet(char* s);
int sym_lookup_exact(char* s);


int sym_lookup(char* s):
	if (ns_lookup_active):
		int resolved = ns_sym_lookup(s)
		if (inline_capture_active): inline_note_lookup(s, resolved)
		return resolved
	return sym_lookup_exact(s)


# The record declared under exactly this name, ignoring namespaces: the
# lookup declarations and the compiler's own runtime references use.
int sym_lookup_exact(char* s):
	int found = sym_lookup_quiet(s)
	# A function body being captured for inlining notes every name it
	# resolves outside itself (unit A5)
	if (inline_capture_active): inline_note_lookup(s, found)
	return found


int sym_lookup_quiet(char* s):
	sym_index_sync()
	sym_lookup_calls = sym_lookup_calls + 1
	int found = -1
	if (sym_name_index != 0):
		if (s in sym_name_index):
			int p = sym_name_index[s]
			if (sym_hide_to != 0):
				while ((p >= 0) && (sym_index_offset(p) < sym_hide_to) && (sym_index_offset(p) >= sym_hide_from)): p = load_int(sym_index_prev + p * 4)
			if (p >= 0):
				sym_lookup_steps = sym_lookup_steps + 1
				found = sym_index_offset(p)
				if (sym_index_lint[p] == 1): sym_index_lint[p] = 2
	if (sym_index_selfcheck && (sym_hide_to == 0)):
		if (found != sym_index_scan(s)): error(c"symbol index: name index and scan disagree")
	return found


# Recorded value of the symbol at table offset t: a code/data virtual
# address on the native targets, a funcref table index for functions on
# wasm. Only meaningful once the symbol is defined (sym_decl_visibility
# reports 'D'); before that the cell holds the backpatch chain head.
int sym_value_at(int t):
	int low = load_int(table + t + 2)
	if (__word_size__ == 4): return low
	# load_int sign-extends bit 31; mask it before joining the two words.
	int mask = (1 << 16) - 1
	mask = (mask << 16) | mask
	return (low & mask) | (load_int(table + t + 162) << 16 << 16)


# Keep every other packed field at its historical offset. Appending the
# high word permits an in-process compiler to retain macOS pointers above
# 4 GB without changing the target's word size or bootstrap representation.
void sym_set_value_at(int t, int value):
	save_int(table + t + 2, value)
	save_int(table + t + 162, value >> 16 >> 16)


int sym_address(char* s):
	int t = sym_lookup(s)
	if (t < 0): return 0
	return sym_value_at(t)


# An unresolved prototype contains a backpatch chain, not an address.
# Runtime entry selection must not choose a startup stub on that basis.
int sym_defined_address(char* s):
	int t = sym_lookup(s)
	if (t < 0): return 0
	if (table[t + 1] != 'D'): return 0
	return sym_value_at(t)


int sym_symtype(char* s):
	int t = sym_lookup(s)
	if (t < 0): return 0
	return load_int(table + t + 10)


# Registered index of the file currently being parsed, or -1 when no source
# file is active (e.g. runtime stubs declared by be_start before compilation).
int decl_file_index():
	if (filename == 0): return -1
	return debug_line_file_index()


int sym_decl_file_index(int t):
	return load_int(table + t + 66)


int sym_decl_line(int t):
	return load_int(table + t + 70)


int sym_decl_column(int t):
	return load_int(table + t + 74)


# A ':=' local is declared after its initializer, so its record carries
# the position of the token after the initializer (which is also where
# 'w check --lint' reports it unused). Under --json only, the name's own
# position is kept here for related notes (C3.2), keyed by record
# offset; sym_declare zeroes a reused offset's entry.
map[int, int] sym_inferred_lines
map[int, int] sym_inferred_columns


void sym_note_inferred_location(int t, int line, int column):
	if (diag_json == 0): return
	if (sym_inferred_lines == 0):
		sym_inferred_lines = new map[int, int]
		sym_inferred_columns = new map[int, int]
	sym_inferred_lines[t] = line
	sym_inferred_columns[t] = column


# Attach symbol t's declaration as a related note (lead + name + tail)
# to the next --json diagnostic (compiler/diagnostics.w, C3.2). Symbols
# with no source location (runtime stubs, c_import) attach nothing.
void sym_note_related(int t, char* lead, char* name, char* tail):
	if ((diag_json == 0) || (t < 0)): return
	int file_index = sym_decl_file_index(t)
	if ((file_index < 0) || (sym_decl_line(t) < 1)): return
	int line = sym_decl_line(t)
	int column = sym_decl_column(t)
	if (sym_inferred_lines != 0):
		if (t in sym_inferred_lines):
			if (sym_inferred_lines[t] > 0):
				line = sym_inferred_lines[t]
				column = sym_inferred_columns[t]
	char* head = strjoin(lead, name)
	char* message = strjoin(head, tail)
	diag_related_add(debug_file_name(file_index), line, column, message)
	free(head)
	free(message)


# The name of the live record whose NUL is at table offset t, or 0.
# Records are packed forward, so the name is found through the index.
char* sym_record_name(int t):
	sym_index_sync()
	int i = sym_index_count
	while (i > 0):
		i = i - 1
		if (sym_index_offset(i) == t): return &table[sym_index_name_start(i)]
	return 0


# Raw scope-type byte: 'D' defined global, 'U' undefined global, 'A'
# argument, 'L' local (see sym_get_value). import_warn_transitive
# (grammar/import_statement.w, --imports) uses this to skip locals and
# arguments -- their "declaration file" is not a module-provenance
# question the transitive-import check cares about.
int sym_decl_visibility(int t):
	return table[t + 1]


# Tracks the most recently *known-good* declaration location applied to
# any symbol, whether from sym_declare_global's own bookkeeping or an
# explicit sym_set_decl_location call right after it (e.g. enum values
# recording their own line/column). sym_define_global_at reads these to
# decide what a defining occurrence should move a symbol's location to.
int sym_last_declared_offset
int sym_last_declared_line
int sym_last_declared_column

void sym_set_decl_location(int t, int file_index, int line, int column):
	save_int(table + t + 66, file_index)
	save_int(table + t + 70, line)
	save_int(table + t + 74, column)
	sym_last_declared_offset = t
	sym_last_declared_line = line
	sym_last_declared_column = column


/*
s: zero terminated string to declare
type: variable type e.g. int, char, etc.
visibility: 'DUAL' Defined global, Undefined global, Argument, Local
value: memory address
symtype: 0:notype, 1:object, 2:func
*/
void retained_local_note(int sym);
# compiler/regalloc_scan.w: the promotion decision for a new local
int regalloc_declare(int t, char* name, int type);

int pointer_indirection
void sym_declare(char* s, int type, int visibility, int value, int symtype):
	if (verbosity >= 1):
		print2(itoa(line_number))
		print_string0(c": sym_declare('", s)
		print_int0(c"', type=", type)
		print_char0(c", visibility='", visibility)
		print_hex0(c"', value=", value)
		print_int0(c", symtype=", symtype)
		println2(c")")

	# Discard anything a scope exit truncated, and make room, before the
	# blob and the index start moving: after this point nothing between
	# writing the record and recording its offset can allocate or fail.
	sym_index_sync()
	sym_index_reserve(sym_index_count + 1)
	int t = table_pos
	int i = 0
	while (s[i] != 0):
		if (table_size <= next_token(t)):
			int x = next_token(t) << 1
			table = realloc(table, table_size, x)
			table_size = x

		table[t] = s[i]
		i = i + 1
		t = t + 1

	table[t] = 0
	table[t + 1] = visibility
	sym_set_value_at(t, value)
	save_int(table + t + 6, type)
	save_int(table + t + 10, symtype)
	save_int(table + t + 14, 0) /* size: recycled malloc blocks are not zeroed */
	save_int(table + t + 18, pointer_indirection)
	save_int(table + t + 22, -1) /* parameter count unknown until a '(...)' is parsed */
	save_int(table + t + 78, -1) /* not variadic */
	save_int(table + t + 82, 0)  /* no GOT slot */
	save_int(table + t + 86, 0)  /* no parameter defaults */
	save_int(table + t + 130, -1) /* not a W variadic function */
	save_int(table + t + 134, 0)  /* not a generator */
	save_int(table + t + 138, 0)  /* not a gpu kernel */
	save_int(table + t + 142, 0)  /* not thread_local */
	save_int(table + t + 146, 0)  /* stack-resident */
	save_int(table + t + 150, 0)  /* no pending rel32 call sites (A4) */
	save_int(table + t + 154, 0)  /* no register entry (O5) */
	save_int(table + t + 158, 0)  /* its parameters' registers (O5) */
	save_int(table + t + 166, 0)  /* not an enum constant */
	# Declaration location: token position of the name being declared
	save_int(table + t + 66, decl_file_index())
	save_int(table + t + 70, diag_token_line)
	save_int(table + t + 74, diag_token_column)
	if (sym_inferred_lines != 0): sym_inferred_lines[t] = 0
	# t is the record's NUL offset -- exactly what sym_lookup returns for
	# it. Index and table_pos move together.
	int p = sym_index_count
	save_int(sym_index_offsets + p * 4, t)
	# Read the name's current head before overwriting it: under the
	# invariant that is already the newest LIVE record of this name,
	# which is exactly what this record's chain link should be.
	int previous = -1
	if (sym_name_index == 0): sym_name_index = new map[char*, int]
	else if (s in sym_name_index): previous = sym_name_index[s]
	save_int(sym_index_prev + p * 4, previous)
	sym_index_lint[p] = 0
	sym_name_index[s] = p
	sym_index_count = p + 1
	table_pos = next_token(t)

	# Record where locals and arguments live so the in-process debugger
	# (wdbg) can inspect them by name at runtime. The locals of a body
	# inlined at a call site (unit A5) are not described: the inlined
	# bytes belong to the call site's line, with the caller's variables.
	if (((visibility == 'L') || (visibility == 'A')) && (inline_depth == 0)):
		# The record's codepos must stay an instruction boundary
		be_notes_reset()
		debug_local_note(s, value, visibility, type)
		if (visibility == 'L'):
			# Register promotion: a candidate of the function's pre-scan
			# gets its register here, recorded in the symbol and wdbg notes
			int reg = regalloc_declare(t, s, type)
			if (reg != 0): debug_local_set_register(reg)
			retained_local_note(t)


char* last_global_declaration
int sym_declare_global(char* s, int type, int symtype):
	strcpy(last_global_declaration, s)
	int current_symbol = sym_lookup_exact(s)
	if (current_symbol < 0):
		sym_declare(s, type, 'U', code_offset, symtype)
		current_symbol = table_pos - symbol_data_size
	else if (sym_decl_file_index(current_symbol) < 0):
		# Forward-referenced symbol (e.g. 'main' pre-declared by be_start):
		# this explicit declaration is the real source location
		sym_set_decl_location(current_symbol, decl_file_index(), diag_token_line, diag_token_column)
		# A runtime helper declared before its module was read
		# (runtime_helpers_declare) carries the asm stubs' pseudo-type
		# until the definition names its real one (sym_is_asm_stub)
		if ((table[current_symbol + 1] == 'U') && (load_int(table + current_symbol + 6) == 4)): save_int(table + current_symbol + 6, type)

	sym_last_declared_offset = current_symbol
	sym_last_declared_line = diag_token_line
	sym_last_declared_column = diag_token_column
	return current_symbol


# Define a global symbol at an explicit virtual address v: patch every
# pending reference (the backpatch chain threaded through the mov-imm / addr
# slots in `code`) to v and mark the symbol defined. v is a code address for
# functions and read-only globals, or a data-segment address for mutable
# globals under the W^X split (Stage 3).
# Address-slot backpatch chains, the encoding of 'U' symbols (patched
# by sym_define_global_at below), generic instantiations and the lazy
# runtime helpers (grammar/generic.w, grammar/lazy_runtime.w): each slot
# holds the previous slot's absolute address and code_offset ends the
# chain; a head of 0 is an empty chain.
# Emit an address slot linked onto the chain whose head is `head`
# (0 = empty) and return the new head. The slot is signed for pac=full.
int addr_chain_link(int head):
	if (head == 0): head = code_offset
	be_addr_slot_emit() /* mov $n,%eax (x86) / adrp+add pair (arm64) */
	be_addr_slot_write(codepos - 4, head)
	int slot = codepos + code_offset - 4
	be_code_ptr_sign()
	return slot


# Write `value` into every slot of the chain whose head is `head`.
void addr_chain_patch(int head, int value):
	if (head == 0): return;
	int p = head - code_offset
	while (p):
		int next = be_addr_slot_read(p) - code_offset
		be_addr_slot_write(p, value)
		p = next


# The rel32 twin of the address-slot chains (docs/projects/codegen_gap_plan.md
# §2.4, unit A4, direct calls): every cell is the displacement field of a
# `call rel32` emitted by code_generator/x86.w's call_direct_link while
# the callee was still undefined (x86 family only), and holds the
# previous cell's absolute address, code_offset ending the chain like
# the mov-imm chains above. Patching writes each cell's displacement
# from the end of its call instruction to value. A function symbol's
# head lives at table + t + 150, a generic instantiation's in its
# record (grammar/generic.w); 0 is an empty chain.
void rel_chain_patch(int head, int value):
	if (head == 0): return;
	int p = head - code_offset
	while (p):
		int next = load_int(code + p) - code_offset
		save_int(code + p, value - (code_offset + p + 4))
		p = next


# Call sites linked onto the rel32 chain of a function that is not
# defined yet, counted for --ast-opt: a dead arm that holds such a site
# cannot be removed, because the chain runs through its bytes
# (compiler/ast_opt.w, ast_opt_region_contained). emitted_call_count
# does not serve: overflow_trap_call puts it back, so that an overflow
# check does not make an operand look impure.
int sym_rel_links


int sym_rel_chain(int t):
	return load_int(table + t + 150)


void sym_set_rel_chain(int t, int head):
	save_int(table + t + 150, head)


void object_alias_defined(int t, int v);   /* code_generator/elf_object.w */


void sym_define_global_at(int current_symbol, int v):
	int t = current_symbol
	if (table[t + 1] != 'U'):
		sym_note_related(t, c"previous definition of '", last_global_declaration, c"' is here")
		error3(c"symbol redefined: '", last_global_declaration, c"'")
	# A defining occurrence is more useful than a bare forward declaration
	# for navigation (w symbols --json / windex/wlsp go-to-definition): a
	# prototype like lib.w's 'int main(int argc, int argv);' would
	# otherwise permanently own the symbol's recorded location even after
	# the program's real 'main' is defined. Only apply when this call is
	# reached immediately after THIS symbol's own sym_declare_global (the
	# ordinary declare-then-maybe-define sequence every function/global
	# goes through), so an unrelated declaration parsed in between (or a
	# declaration path that bypasses sym_declare_global) leaves it alone.
	if (sym_last_declared_offset == current_symbol):
		sym_set_decl_location(current_symbol, decl_file_index(), sym_last_declared_line, sym_last_declared_column)
	addr_chain_patch(sym_value_at(t), v)
	rel_chain_patch(sym_rel_chain(t), v)
	sym_set_rel_chain(t, 0)

	table[t + 1] = 'D'
	sym_set_value_at(t, v)
	# '@alias' declarations waiting for this definition (elf_object.w)
	if (object_alias_pending): object_alias_defined(t, v)


int stack_usage_last_symbol   /* code_generator/stack_usage.w */
void sym_define_global(int current_symbol):
	stack_usage_last_symbol = current_symbol
	# A symbol defined at codepos (a function entry) is a call target:
	# what follows is reachable again (O1, the terminator note)
	term_note_end = 0
	sym_define_global_at(current_symbol, code_offset + codepos)


int number_of_args

# Number of declared parameters for the function symbol at table offset t,
# or -1 when unknown (e.g. asm runtime stubs without a parameter list).
int sym_num_args(int t):
	return load_int(table + t + 22)


# Number of fixed parameters of a variadic C import at table offset t, or
# -1 when the symbol is not variadic.
int sym_variadic_fixed_args(int t):
	return load_int(table + t + 78)


void sym_set_variadic(int t, int fixed_args):
	save_int(table + t + 78, fixed_args)


# Number of fixed parameters of a W variadic function ("T... rest") at
# table offset t, or -1 when the symbol is not a W variadic function.
# Distinct from sym_variadic_fixed_args: that flag marks variadic C
# imports, which use the inline C ABI call path instead of a slice.
int sym_w_variadic_fixed_args(int t):
	return load_int(table + t + 130)


void sym_set_w_variadic(int t, int fixed_args):
	save_int(table + t + 130, fixed_args)


# GOT slot vaddr of an extern import (the dynamic loader stores the
# resolved C function address there), or 0 for ordinary symbols.
int sym_got_vaddr(int t):
	return load_int(table + t + 82)


void sym_set_got_vaddr(int t, int vaddr):
	save_int(table + t + 82, vaddr)


# 1 when the symbol at table offset t is a generator function: calling it
# creates a generator object instead of running the body.
int sym_is_generator(int t):
	return load_int(table + t + 134)


void sym_set_generator(int t):
	save_int(table + t + 134, 1)


# 1 when the symbol at table offset t is a gpu kernel (grammar/kernel_decl.w):
# its body is PTX in the embedded module, its symbol value is 0 (never a
# host code address), and it can only be invoked through 'launch'.
int sym_is_kernel(int t):
	return load_int(table + t + 138)


void sym_set_kernel(int t):
	save_int(table + t + 138, 1)


# 1 when the symbol at table offset t is a thread_local global
# (docs/projects/thread_local.md): its recorded value is a byte offset in
# the per-thread TLS block, not a virtual address, and sym_get_value
# materializes it through the segment register instead of an address
# slot.
int sym_is_thread_local(int t):
	return load_int(table + t + 142)


void sym_set_thread_local(int t):
	save_int(table + t + 142, 1)


# 1 when the symbol at table offset t is an enum constant, whose int32
# value the enum declaration stored at its address. A global variable
# of enum type has the same type kind but holds a runtime value, so the
# constant folders (grammar/program.w) must ask this, not the type.
int sym_is_enum_constant(int t):
	return load_int(table + t + 166) == 1


void sym_set_enum_constant(int t):
	save_int(table + t + 166, 1)


# 1 when the symbol at table offset t is the one 'enum Name:' declares
# for Name itself, still unclaimed by a value.
int sym_is_enum_name(int t):
	return load_int(table + t + 166) == 2


void sym_set_enum_name(int t):
	save_int(table + t + 166, 2)


# A global variable or function named like an enum: sym_declare_global
# hands back the enum's name symbol, which still carries the enum type,
# so give it the declaration's own type (types are looked up in the type
# table, not here, so the enum stays usable as a type).
void sym_claim_enum_name(int t, int type):
	if (sym_is_enum_name(t) == 0): return
	save_int(table + t + 6, type)
	save_int(table + t + 166, 0)


# Parameter type slots per symbol; arguments past the limit are unchecked.
const int sym_max_param_slots = 10

# Parameters an extern (C) function may declare; its per-call argument
# class buffers are this size. Used by grammar/postfix_expr.w,
# grammar/extern_statement.w and the C importer.
const int extern_max_params = 255


# Parameter defaults: bit i of the mask is set when parameter i (0-based)
# carries a compile-time constant default, stored in the matching value
# slot. Only the first 10 parameters can have defaults (same limit as the
# declared-type slots).
int sym_param_has_default(int t, int i):
	if (i >= sym_max_param_slots): return 0
	return (load_int(table + t + 86) >> i) & 1


int sym_param_default(int t, int i):
	return load_int(table + t + 90 + (i << 2))


void sym_set_param_default(int t, int i, int value):
	save_int(table + t + 86, load_int(table + t + 86) | (1 << i))
	save_int(table + t + 90 + (i << 2), value)


void sym_clear_param_defaults(int t):
	save_int(table + t + 86, 0)


# Declared type of the function's parameter at index i (0-based), or -1
# when unknown: no parameter list was parsed or the slot was not recorded.
int sym_param_type(int t, int i):
	int num_args = load_int(table + t + 22)
	if (num_args < 0): return -1
	if (i >= num_args): return -1
	if (i >= sym_max_param_slots): return -1
	return load_int(table + t + 26 + (i << 2))


# Parameter types past the sym_max_param_slots in the record, for the
# signatures that need every one (the System V adapters and shims of
# --c-abi, code_generator/c_abi.w): symbol -> an extern_max_params word
# array. Reset with the C ABI state (c_abi_reset).
map[int, int] sym_wide_param_types


# Record the declared type of parameter `count` (1-based) of function t.
void sym_record_param_type(int t, int count, int type):
	if (count <= sym_max_param_slots):
		save_int(table + t + 22 + (count << 2), type)
		return
	if (count > extern_max_params): return
	if (cast(int, sym_wide_param_types) == 0): sym_wide_param_types = new map[int, int]
	int* types = cast(int*, sym_wide_param_types.get(t, 0))
	if (cast(int, types) == 0):
		types = cast(int*, malloc(extern_max_params * __word_size__))
		for i in range(extern_max_params): types[i] = -1
		sym_wide_param_types[t] = cast(int, types)
	types[count - 1] = type


# sym_param_type without the record's slot limit.
int sym_param_type_wide(int t, int i):
	if (i < sym_max_param_slots): return sym_param_type(t, i)
	int num_args = load_int(table + t + 22)
	if ((i >= num_args) || (i >= extern_max_params)): return -1
	if (cast(int, sym_wide_param_types) == 0): return -1
	int* types = cast(int*, sym_wide_param_types.get(t, 0))
	if (cast(int, types) == 0): return -1
	return types[i]


# REPL late binding (issue #114): when nonzero, sym_get_value reports every
# global function address it materializes -- hook(name, slot, kind), slot
# being the buffer offset of the address cell be_addr_slot_write patches
# (kind 0), or of the displacement cell of a direct `call rel32`
# sym_emit_call emitted (kind 1, unit A4), which the REPL rewrites as a
# displacement from the end of that call. The REPL
# points this at its call-site registry while an entry compiles, so
# redefining a function at the prompt can rewrite every already-compiled
# caller to the newest definition (repl/core.w). Zero for ordinary
# compiles: nothing is recorded and the emitted bytes are unchanged (the
# self-host verify fixpoints prove the flag-off path costs nothing).
int repl_call_site_hook


# Device-mode symbol reference (grammar/kernel_decl.w): compiled after
# this file, reached through the forward-reference chain.
int gpu_sym_get_value(char* s);


# Identifier byte class for the forward-call hint scan below; UTF-8
# lead and continuation bytes count as name characters so a whole UTF-8
# name is one word (#287).
int sym_is_name_char(int c):
	if (is_ident_part_byte(c)): return 1
	c = c & 255
	return (c >= 128) & (c <= 191)


int sym_later_line
int sym_later_column


# Forward-call hint support: consume the rest of the current input file
# looking for what can only be a top-level definition (or prototype) of
# name -- the name as a whole word followed by '(' (spaces allowed
# between), on a line whose first character is a name character, i.e. at
# column 0. Function bodies are tab-indented, so a later CALL of the
# name can never match; a later 'type name(params)' definition does.
# Text behind a '#' on the line is ignored so a trailing comment cannot
# fake a definition. The scan eats the remaining input, which is fine on
# its only path: sym_not_found_error below, right before error() exits
# the process. On a match, sym_later_line/sym_later_column hold where
# the definition's name starts (1-based, codepoint columns like
# diag_token_column) for the --json related note (C3.2).
int sym_defined_later_in_file(char* name):
	int c = nextc
	int at_line_start = 1
	int line_can_define = 0
	int line_commented = 0
	int prev_is_name = 0
	int match_i = 0
	int scan_line = line_number + 1
	int scan_column = column_number + 1
	int match_line = 0
	int match_column = 0
	while (c != -1):
		if (at_line_start):
			# The scan starts mid-line (right after the failed name), so
			# the first "line" can never define: its true column 0 was
			# consumed long ago. sym_is_name_char is false for every
			# character that can directly follow an identifier token.
			line_can_define = sym_is_name_char(c)
			line_commented = 0
			prev_is_name = 0
			match_i = 0
			at_line_start = 0
		if (c == 10): at_line_start = 1
		else if (c == '#'): line_commented = 1
		else if (line_can_define && (line_commented == 0)):
			if ((match_i > 0) && (name[match_i] == 0)):
				# Whole name matched; only spaces may separate it from
				# the '(' of a parameter list. Anything else (another
				# name character, '[' of a generic definition, ...)
				# resets the search.
				if (c == '('):
					sym_later_line = match_line
					sym_later_column = match_column
					return 1
				if (c != ' '): match_i = 0
			else if ((c == name[match_i]) && ((match_i > 0) || (prev_is_name == 0))):
				if (match_i == 0):
					match_line = scan_line
					match_column = scan_column
				match_i = match_i + 1
			else: match_i = 0
			prev_is_name = sym_is_name_char(c)
		int previous = c
		c = getchar(file)
		if (previous == 10):
			scan_line = scan_line + 1
			scan_column = 1
		else if ((c & 192) != 128): scan_column = scan_column + 1
	return 0


# Shared cannot-find-symbol error for sym_get_value and the device-mode
# lookup (grammar/kernel_decl.w). The single-pass compiler registers a
# function only once its definition (or a C-style prototype,
# grammar/program.w's semicolon-terminated fix-up) has been parsed, so a
# call to a function defined further down the same file used to fail
# with a message indistinguishable from a typo; when the definition is
# visibly later in the file, say so and point at the prototype fix-up
# (docs/projects/ai_tooling.md). The lookahead scan consumes the rest of
# the input file, so it only runs when error() is about to exit the
# process -- under REPL recovery (error() longjmps back to a live
# prompt) the plain message is kept.
# Offer every live symbol -- newest (innermost scope) first -- to the
# did-you-mean suggester (compiler/diagnostics.w, #377).
# The suggested symbol's declaration also becomes the --json record's
# related note (C3.2).
void sym_suggest_similar(char* s):
	sym_index_sync()
	diag_suggest_begin(s)
	int i = sym_index_count
	int best = -1
	while (i > 0):
		i = i - 1
		char* before = diag_suggest_best
		diag_suggest_consider(&table[sym_index_name_start(i)])
		if (diag_suggest_best != before): best = i
	char* suggested = diag_suggest_best
	if (diag_suggest_finish() && (best >= 0)):
		sym_note_related(sym_index_offset(best), c"'", suggested, c"' is declared here")


void ns_not_found_error(char* s);   /* compiler/namespace.w */


void sym_not_found_error(char* s):
	ns_not_found_error(s)
	sym_suggest_similar(s)
	diag_part(c"Cannot find symbol: '")
	diag_part(token)
	if (repl_recovery == 0):
		if (sym_defined_later_in_file(s)):
			if (diag_json):
				char* later = strjoin(c"'", s)
				char* note = strjoin(later, c"' is defined here")
				diag_related_add(filename, sym_later_line, sym_later_column, note)
				free(later)
				free(note)
			error3(c"': declared later in this file -- forward-declare it with a prototype ('type ", s, c"(params);') before this point")
	error(c"'")


# Emits code leaving the symbol's ADDRESS in eax and returns its type index.
# Functions are the exception: their address is their value, so they return
# the "function" type (4), which promote() leaves untouched.
# The resolved-symbol emitter is shared with the AST walker. Name binding
# and its diagnostics happen before this call; stack-relative addresses
# are computed here, when the actual operand stack position is known.
type __repl_call_site_hook_callback = fn(char*, int, int) -> void


void const_global_note(int t, int start); /* grammar/program.w */

# Effect sets (compiler/effects.w, imported at the end of this file): 1
# while a definition's body is being compiled and its effects are being
# collected. The hooks below hand it every function symbol the emitters
# name.
int effects_active
void effects_note_symbol(int t);

int sym_emit_value(int t, char* s):
	# A kernel's body lives in the PTX module, not at a host address:
	# referencing its name as a value can only be a miscall.
	if (sym_is_kernel(t)): error(c"kernels cannot be called; use 'launch'")
	char scope_type = table[t + 1]
	int type = load_int(table + t + 6)
	int symtype = load_int(table + t + 10)

	# Only the GLOBAL branches consume the address slot: 'D' materializes
	# the symbol's address for the caller to use, 'U' additionally threads
	# its backpatch chain through the slot's cell. A local or argument
	# ('L'/'A') overwrites the accumulator with be_lea_acc_wstack below
	# without ever reading it, so emitting the slot on those paths was a
	# pure dead store -- 8.3% of the compiler's own emitted bytes on x86,
	# 7.2% on x64, 10.7% on arm64 (an adrp+add pair, 8 bytes) and 7.0% on
	# wasm (issue #110, docs/projects/optimization.md 1.1, implemented as
	# its 6.1 option 1: a conditional here, not a peephole pass).
	#
	# No data-flow analysis is needed, because the slot's every reader is
	# already reached only on the 'D'/'U' paths and addresses it as
	# codepos-4 with nothing emitted in between: the 'U' chain link below,
	# the REPL late-binding hook, be_code_ptr_sign (arm64 pac=full) and
	# wasm_call_target_note. Nothing indexes backwards past the removed
	# instruction on the 'L'/'A' path, and no already-emitted byte is
	# rewritten -- fewer bytes are emitted instead, so every codepos
	# bookmark (REPL rollback, wdbg line table) stays self-consistent.
	# thread_local global: the value is the TLS block offset; no address
	# slot, no backpatch chain (it is defined where it is declared).
	if (sym_is_thread_local(t)):
		be_tls_address(sym_value_at(t))
		return type
	if ((scope_type == 'D') || (scope_type == 'U')):
		int slot_start = codepos
		be_addr_slot_emit() /* mov $n,%eax (x86) / adrp+add pair (arm64) */
		be_addr_slot_write(codepos - 4, sym_value_at(t))
		# A const integer global or enum constant: promote() may load
		# its known value as an immediate instead (O1)
		if ((scope_type == 'D') && (symtype == 1) && (target_isa == 0)): const_global_note(t, slot_start)
		if ((symtype == 2) && effects_active): effects_note_symbol(t)

	int k = 0
	if (verbosity >= 2):
		print_error(s)
		print_error(c": ")
		sym_info(t)

	/* defined global */
	if (scope_type == 'D') {
		# Nothing needed since it directly uses the address from above
	}

	/* undefined global: link this site into the backpatch chain */
	else if (scope_type == 'U'): sym_set_value_at(t, codepos + code_offset - 4)

	/* local variable */
	else if (scope_type == 'L'):
		# A register-resident local emits nothing: the register lvalue
		# note tells the consumer (promote(), '=', ...) which register
		# holds the value (code_generator/code_emitter.w)
		int reg = load_int(table + t + 146)
		if (reg != 0):
			reg_lvalue = reg
			reg_lvalue_end = codepos
			reg_lvalue_sym = t
			return type
		k = (stack_pos - sym_value_at(t) - 1) << word_size_log2

	/* argument: register-resident while a loop owns it (R3,
	   compiler/regalloc_scan.w), the same note as a local */
	else if (scope_type == 'A'):
		int arg_reg = load_int(table + t + 146)
		if (arg_reg != 0):
			reg_lvalue = arg_reg
			reg_lvalue_end = codepos
			reg_lvalue_sym = t
			return type
		rg_touch = rg_touch + 1   # O5: the body reads its argument word
		k = (stack_pos + number_of_args - sym_value_at(t) + 1) << word_size_log2

	else:
		diag_part(c"Error getting symbol value for '")
		diag_part(s)
		diag_part(c"', table[t + 1]='")
		char* visibility = cast(char*, malloc(2))
		visibility[0] = table[t + 1]
		visibility[1] = 0
		diag_part(visibility)
		free(visibility)
		error(c"'")

	if ((scope_type == 'L') || (scope_type == 'A')):
		# Aggregates occupy several stack words; point at the lowest address
		# (last pushed word) so positive offsets stay inside the object.
		int words = type_stack_words(type)
		if (words > 1): k = k - ((words - 1) << word_size_log2)
		# lea (n)(%esp),%eax on x86; add x0,x28,#k on arm64
		be_lea_acc_wstack(k)
		# A parameter of a body emitted in place that is bound to its
		# constant argument (grammar/inline_call.w): promote() loads
		# the immediate instead
		if (inline_const_count != 0):
			if (scope_type == 'L'): inline_const_note(t)

	if (symtype == 2):
		if ((scope_type == 'D') || (scope_type == 'U')):
			# REPL late binding: report the address cell just emitted
			# (still at codepos-4: the D/U paths emit nothing after
			# be_addr_slot_emit) so a later redefinition of this name
			# can repatch it. No-op outside the REPL (hook is 0).
			if (repl_call_site_hook != 0): (cast(__repl_call_site_hook_callback*, repl_call_site_hook))(s, codepos - 4, 0)
			# pac=full: the address just materialized is now a value —
			# sign it (paciza; call_eax authenticates with blraaz).
			# Emitted here, after the 'U' backpatch-chain bookkeeping
			# above, so the chain's codepos-4 cell stays the add
			# instruction of the slot, not this extra word.
			be_code_ptr_sign()
			# wasm direct-call optimization: a DEFINED function's value is
			# its final table index (no chain threads through the slot just
			# emitted), so note it — an immediately following push or call
			# can then lower the call site to a direct `call`
			# (code_generator/wasm.w).
			if (target_isa == 2):
				if (scope_type == 'D'): wasm_call_target_note(sym_value_at(t))
			return 4 /* function */

	return type


int sym_get_value(char* s):
	# Device bodies use a separate symbol/stack model.
	if (target_isa == 3): return gpu_sym_get_value(s)
	int t = sym_lookup(s)
	if (t < 0): sym_not_found_error(s)
	return sym_emit_value(t, s)


# A runtime helper the compiler itself calls by name (malloc,
# str_from_cstr): never a namespace member of the same name.
int sym_get_global_value(char* s):
	if (target_isa == 3): return gpu_sym_get_value(s)
	int t = sym_lookup_exact(s)
	if (t < 0): sym_not_found_error(s)
	return sym_emit_value(t, s)


int c_abi_calls_through_symbol(int t);   /* code_generator/c_abi.w */


# 1 when a call to the symbol at table offset t may be a direct `call
# rel32` (docs/projects/codegen_gap_plan.md §2.4, unit A4): a global W
# function, defined ('D') or still pending ('U'), on the x86 family. A
# gpu kernel keeps sym_emit_value's diagnostic, a thread_local the TLS
# path; function-pointer values, C variadic imports (their inline ABI
# path never calls through the symbol) and the other targets keep the
# accumulator call, as does a --c-abi call of a weak function, which
# binds through its symbol (c_abi_calls_through_symbol). t may be -1
# (a failed lookup).
int direct_callee_ok(int t):
	if (direct_calls_disabled): return 0
	if (c_abi_calls_through_symbol(t)): return 0
	if (target_isa != 0): return 0
	if (t < 0): return 0
	char scope_type = table[t + 1]
	if ((scope_type != 'D') && (scope_type != 'U')): return 0
	if (load_int(table + t + 10) != 2): return 0
	if (sym_is_kernel(t)): return 0
	if (sym_is_thread_local(t)): return 0
	return 1


# Emit a direct call to the function symbol at table offset t (its
# arguments are already pushed; direct_callee_ok(t) holds): `call
# rel32` to its address when it is defined, otherwise linked onto its
# rel32 chain for sym_define_global_at to patch. s is the name for the
# verbose trace and for the REPL's late-binding registry, which records
# the displacement cell with kind 1 (repl/core.w).
void sym_emit_call(int t, char* s):
	if (verbosity >= 2):
		print_error(s)
		print_error(c": call ")
		sym_info(t)
	if (effects_active): effects_note_symbol(t)
	int slot = 0
	if (table[t + 1] == 'D'): slot = call_direct_to(sym_value_at(t))
	else:
		int head = call_direct_link(sym_rel_chain(t))
		sym_set_rel_chain(t, head)
		sym_rel_links = sym_rel_links + 1
		slot = head - code_offset
	if (repl_call_site_hook != 0): (cast(__repl_call_site_hook_callback*, repl_call_site_hook))(s, slot, 1)


void sym_define_declare_global_function(char* name):
	sym_define_global(sym_declare_global(name, 4, 2))


# A second name for the asm runtime stub about to be emitted (declared
# right after the stub's own sym_define_declare_global_function, so both
# resolve to the same bytes). A separate helper so an alias never reads
# as the start of a new stub.
void sym_stub_alias(char* name):
	sym_define_global(sym_declare_global(name, 4, 2))


# Asm runtime stubs have no parsed parameter list, so their calls are
# normally unchecked (parameter count -1). A stub that loads a fixed
# number of caller stack slots (syscall, syscall7) records that arity
# here so a call with the wrong argument count is rejected at compile
# time instead of silently reading garbage slots. Only the count is
# known: the parameter type slots are cleared to -1 (unknown), so the
# argument types stay unchecked.
void sym_define_declare_global_function_arity(char* name, int num_args):
	int t = sym_declare_global(name, 4, 2)
	sym_define_global(t)
	save_int(table + t + 22, num_args)
	int slots = num_args
	if (slots > sym_max_param_slots): slots = sym_max_param_slots
	for i in range(slots): save_int(table + t + 26 + (i << 2), -1)


# 1 when the symbol at table offset t is an asm runtime stub: stubs are
# declared with the 'function' pseudo-type (4) as their value type, while
# ordinary functions record their declared return type there.
int sym_is_asm_stub(int t):
	return load_int(table + t + 6) == 4


void print_symbol_table(int t):
	print_error(c"printing symbol table since ")
	print_error(itoa(t))
	print_error(c":\x0a")
	int symbol = 0
	while (t <= table_pos - 1):
		char* sym = table + t
		t = t + strlen(table + t)

		print_error(itoa(symbol))
		print_error(c": ")
		print_error(sym)

		print_error(c" type(")
		print_error(itoa(load_int(table + t + 6)))
		print_error(c") visibility(")
		put_error(table[t + 1])
		print_error(c") address(")
		print_error(hex_word(sym_value_at(t)))
		print_error(c") symtype(")
		print_error(itoa(load_int(table + t + 10)))
		print_int0(c") size (", load_int(table + t + 14))
		print_int0(c") pointer (", load_int(table + t + 18))
		print_error(c")\x0a")

		t = next_token(t)
		symbol = symbol + 1


int emit_string_table():
	if (verbosity >= 1): print_error(c"dumping string table\x0a")
	int t = 0
	int n = 0
	int count = 0
	emit_int8(0) /* index 0 must be the empty string */
	while (t <= table_pos - 1):
		char* sym = table + t
		n = strlen(table + t)
		t = t + n
		emit(n + 1, sym)
		t = next_token(t)
		count = count + 1

	return count


int emit_symbol_table():
	if (verbosity >= 1): print_error(c"dumping symbol table\x0a")
	int t = 0
	int n = 0
	int symbol = 1 /* string table starts with a null byte */
	int count = 1
	elf_emit_sym_table_entry(0, 0, 0, 0, 0, 0) /* mandatory null symbol */
	while (t <= table_pos - 1):
		char* sym = table + t
		n = strlen(table + t)
		t = t + n

		int visibility = table[t + 1]
		int binding = 1  /* global by default */
		if (visibility != 'D'): binding = 0
		int symtype = table[t + 10]
		int address = sym_value_at(t)
		int size = load_int(table + t + 14)
		elf_emit_sym_table_entry(symbol, address, size, binding, symtype, 1) /* shndx 1 = .text */

		t = next_token(t)
		symbol = symbol + n + 1
		count = count + 1

	return count


# The Mach-O writer's symbol table (arm64_darwin): every defined function,
# the same records emit_symbol_table writes to an ELF .symtab. GPU
# kernels have no host address and are skipped.
void macho_collect_symbols():
	macho_symbols_begin(table_pos + 64)
	int t = 0
	while (t <= table_pos - 1):
		char* sym = table + t
		t = t + strlen(table + t)
		if ((table[t + 1] == 'D') && (load_int(table + t + 10) == 2) && (load_int(table + t + 138) == 0)):
			macho_sym_add(sym, sym_value_at(t))
		t = next_token(t)


void emit_section_name(char* s, int header_addr, int strings_addr):
	save_int(code + header_addr, codepos - strings_addr)
	emit_string(s)


# Set a section header's file offset and size, and zero the symtab-oriented
# defaults that only apply to .symtab.
void section_set_range(int header, int addr, int length):
	elf_section_set_offset(header, addr)
	elf_section_set_size(header, length)
	elf_section_set_link(header, 0)
	elf_section_set_entsize(header, 0)


void dwarf_info_emit(int text_end);  /* code_generator/dwarf_info.w */
void dwarf_abbrev_emit();
void dwarf_frame_emit();


void emit_debugging_symbols(int word_size):
	int text_end = codepos

	# Store start of section header
	int header_addr = codepos

	# Save section header address + number of sections
	# Section order: null, text, debug_info, debug_abbrev, debug_line, strings,
	# symtab, .note.gnu.build-id when the writer emitted the note, then
	# debug_frame (last, so the indexes above stay put)
	int num_sections = 8
	if (build_id_note_pos != 0): num_sections = 9
	elf_save_section_info(word_size, header_addr, num_sections, 5)

	# Mandatory null section 0
	emit_zeros(elf_section_header_length())

	# .text covers the whole loaded image (headers + code + data)
	int text_section_header = codepos
	elf_emit_section_header(1)
	elf_section_set_flags(text_section_header, 6) /* alloc + exec */
	elf_section_set_addr(text_section_header, code_offset)
	elf_section_set_offset(text_section_header, 0)
	elf_section_set_size(text_section_header, text_end)
	elf_section_set_link(text_section_header, 0)
	elf_section_set_entsize(text_section_header, 0)

	# Emit debug info section header
	int debug_info_section_header = codepos
	elf_emit_section_header(1)

	int debug_abbrev_section_header = codepos
	elf_emit_section_header(1)

	int debug_line_section_header = codepos
	elf_emit_section_header(1)

	# Emit string section header
	int string_section_header = codepos
	elf_emit_section_header(3)

	# Emit symbol section header
	int symbol_section_header = codepos
	elf_emit_section_header(2)

	# The build-id note (SHT_NOTE) that the writer placed after the program
	# headers; readelf -n and debuggers look for it by section name.
	int build_id_section_header = 0
	if (build_id_note_pos != 0):
		build_id_section_header = codepos
		elf_emit_section_header(7)
		elf_section_set_flags(build_id_section_header, 2) /* alloc */
		elf_section_set_addr(build_id_section_header, code_offset + build_id_note_pos)
		section_set_range(build_id_section_header, build_id_note_pos, elf_build_id_note_size())

	int debug_frame_section_header = codepos
	elf_emit_section_header(1)

	# Emit strings
	int strings_addr = codepos
	int string_count = emit_string_table()

	# Emit section header name strings
	emit_section_name(c"strings", string_section_header, strings_addr)
	emit_section_name(c".symtab", symbol_section_header, strings_addr)
	emit_section_name(c".text", text_section_header, strings_addr)
	emit_section_name(c".debug_info", debug_info_section_header, strings_addr)
	emit_section_name(c".debug_abbrev", debug_abbrev_section_header, strings_addr)
	emit_section_name(c".debug_line", debug_line_section_header, strings_addr)
	emit_section_name(c".debug_frame", debug_frame_section_header, strings_addr)
	if (build_id_section_header != 0):
		emit_section_name(c".note.gnu.build-id", build_id_section_header, strings_addr)

	# Store string strings_addr + length
	int length = codepos - strings_addr
	elf_section_set_addr(string_section_header, strings_addr)
	elf_section_set_offset(string_section_header, strings_addr)
	elf_section_set_size(string_section_header, length)
	elf_section_set_link(string_section_header, 0)
	elf_section_set_info(string_section_header, 0)
	elf_section_set_entsize(string_section_header, 0)

	# Emit symbols
	int sym_table_addr = codepos
	int symbol_count = emit_symbol_table()
	int sym_table_length = codepos - sym_table_addr
	elf_section_set_addr(symbol_section_header, sym_table_addr)
	elf_section_set_offset(symbol_section_header, sym_table_addr)
	elf_section_set_size(symbol_section_header, sym_table_length)
	elf_section_set_link(symbol_section_header, 5) /* link: the strings section */
	elf_section_set_info(symbol_section_header, 0) /* info: no leading locals */

	# Emit the DWARF payloads
	int debug_info_addr = codepos
	dwarf_info_emit(text_end)
	section_set_range(debug_info_section_header, debug_info_addr, codepos - debug_info_addr)

	int debug_abbrev_addr = codepos
	dwarf_abbrev_emit()
	section_set_range(debug_abbrev_section_header, debug_abbrev_addr, codepos - debug_abbrev_addr)

	int debug_line_addr = codepos
	debug_line_emit()
	section_set_range(debug_line_section_header, debug_line_addr, codepos - debug_line_addr)

	int debug_frame_addr = codepos
	dwarf_frame_emit()
	section_set_range(debug_frame_section_header, debug_frame_addr, codepos - debug_frame_addr)

	emit_int8(0) /* placeholder so reader doesn't read beyond the end of the file */


# DWARF .debug_info/.debug_abbrev/.debug_frame writers: imported last
# because they read the symbol and type tables (issue #536).
import code_generator.dwarf_info
# Effect records, keyed like everything else here by table offset
# (docs/projects/effect_marks.md).
import compiler.effects
