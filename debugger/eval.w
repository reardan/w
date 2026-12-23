/*
Expression evaluation at a breakpoint, on the shared REPL engine
(repl/core.w).

The whole compiler is already in this process, and the debuggee's code
buffer, symbol table and type table are all live -- the same in-process
model the REPL runs on. dbg_eval() wraps the expression as the entry
"return <expr>" and hands it to repl_eval(), which stages it in the
session's staging directory, compiles it as a fresh anonymous function
appended to the code buffer, calls it, and rolls it back cleanly (via
the shared repl_setjmp recovery hook and checkpoint) when it fails to
compile or faults at runtime, instead of killing wdbg. dbg_eval_entry()
exposes the full engine to the 'repl' command in wdbg's loop: multi-line
entries, persistent helper definitions and imports work at a stop, with
the same declaration persistence as the REPL prompt.

Locals and arguments visible at the stop are bound as temporary symbols
so expressions like "x + y * 2" or "add(x, 1)" work on locals too. The
generated code addresses symbols with 32-bit immediates, and on x64 the
debuggee's stack sits above 4GB, so each local's value is copied into a
low-memory scratch slot that the symbol points at; after the entry runs
the slots are copied back, so assignments to locals stick. The binding
runs as the engine's pre-entry hook (repl_bind_hook), so the symbols
exist while the entry compiles; afterwards they are retracted from
lookup (dbg_eval_unbind) -- they cannot be truncated away, because a
persistent definition made by the same entry lives above them in the
table. The binding record is saved and restored around each eval, so a
nested eval (a breakpoint hit inside code an eval is executing) keeps
its own.
*/
import debugger.breakpoints
import repl.core
import compiler.safe_session


int dbg_eval_ok /* set by dbg_eval_call: 0 = the expression failed to compile (or faulted) */

# Result of the last successful dbg_eval_entry: the value of the entry's
# final bare expression (or the entry function's return value) and its
# compile-time type for echoing, -1 when nothing should echo.
int dbg_eval_value
int dbg_eval_echo_type

# Stop context for the pre-entry binding hook.
int dbg_eval_stop_addr
int dbg_eval_esp

# Scratch copies of the bound locals (low memory) and the copy-back
# list: runtime address, scratch address, byte size, plus each binding's
# symbol-table name offset for dbg_eval_unbind. Allocated fresh per eval
# (dbg_eval_entry) so nested evals keep their own record.
char* dbg_eval_scratch
char* dbg_eval_bound_from
char* dbg_eval_bound_to
char* dbg_eval_bound_size
char* dbg_eval_bound_sym
int dbg_eval_bound_count


const int dbg_eval_bound_max = 128
const int dbg_eval_scratch_size = 8192


void dbg_eval_copy(int from, int to, int n):
	char* src = cast(char*, from)
	char* dst = cast(char*, to)
	for i in range(n): dst[i] = src[i]


# Checked programs (#713): run the checker over the selected frame's
# function once per eval, when a visible local has a checked type, so the
# entry may read exactly the checked locals that are definitely initialized
# -- and, for borrows, still live -- at the stop. An outer frame is
# suspended inside a call its statement makes, so it is probed in call
# mode (compiler/safe_session.w): the statement's moves and exclusive loans
# count. Returns 1 when the probe ran, 0 when the frame is not stopped in an
# analyzed function (the caller then hides every checked local).
int dbg_eval_probe(int stop_addr):
	int rel = stop_addr - code_offset
	int checked = 0
	for i in range(debug_local_count):
		if (dbg_local_visible(i, rel) && safe_session_type_checked(dbg_local_type(i), 0)): checked = 1
	if (checked == 0): return 0
	int entry = dbg_find_line(rel)
	if (entry < 0): return 0
	int line = dbg_line_line(entry)
	int function = safe_session_find_function(dbg_function_name(stop_addr), dbg_file_name(dbg_line_file(entry)), line)
	if (function < 0): return 0
	safe_session_probe(function, line, (dbg_fr_sel > 0) && (dbg_fr_sel < dbg_fr_count))
	return 1


# Why a checked local has no read-only view (dbg_eval_view_spelling).
char* dbg_eval_unviewable


# The template name of a borrowed record, when it resolves back to exactly
# that record (not a generic instantiation or a redefined struct).
char* dbg_eval_record_name(int template):
	char* name = type_get_name(template)
	if (name == 0): return 0
	if (type_lookup(name) != type_real(type_unqualified(template))): return 0
	return name


char* dbg_eval_shared_record(int template, int depth);


# "head[labels] tail", or "head tail" without labels.
char* dbg_eval_labeled(char* head, char* labels, char* tail):
	string_builder* out = string_new()
	string_append(out, head)
	if (labels != 0):
		string_append_char(out, '[')
		string_append(out, labels)
		string_append_char(out, ']')
	string_append_char(out, ' ')
	string_append(out, tail)
	char* result = out.data
	free(out)
	return result


# The shared spelling of one field of a borrowed record template, its
# template labels kept: 'refmut[g] T*' becomes 'ref[g] T*', 'optrefmut'
# becomes 'optref', 'refmut[g] T[]' becomes 'ref[g] T[]' and a nested
# 'refmut[g] R' names R's shared twin. 0 when the field has no spelling.
char* dbg_eval_shared_field(int field, int depth):
	int bare = type_unqualified(field)
	if (type_safe_kind(bare) == 0): return safe_session_spell(bare)
	int kind = type_get_kind(bare)
	char* labels = type_record(bare).safe_lifetime
	char* tail = 0
	char* head = c"ref"
	if ((kind == type_kind_ref) || (kind == type_kind_refmut) || (kind == type_kind_optref) || (kind == type_kind_optrefmut)):
		if ((kind == type_kind_optref) || (kind == type_kind_optrefmut)): head = c"optref"
		tail = safe_session_spell(type_safe_target(bare))
	else if ((kind == type_kind_safe_slice) || (kind == type_kind_safe_slicemut)):
		char* item = safe_session_spell(type_record(bare).alias_target)
		if (item == 0): return 0
		tail = strjoin(item, c"[]")
		free(item)
	else if (kind == type_kind_safe_record):
		char* name = dbg_eval_record_name(type_record(bare).alias_target)
		if (name != 0): tail = strclone(name)
	else if (kind == type_kind_safe_recordmut): tail = dbg_eval_shared_record(type_record(bare).alias_target, depth + 1)
	if (tail == 0): return 0
	char* result = dbg_eval_labeled(head, labels, tail)
	free(tail)
	return result


# A borrowed record template with an exclusive field has no shared view
# ('ref[a] R' is not a checked type), so a view of one names a twin
# template with every exclusive field shared, defined ahead of the entry's
# checked transcript (safe_session_view_type). The twin has the record's
# layout and field names and is only ever checked against: the entry
# itself compiles against the frame's real local. Returns the twin's name,
# 0 when a field has no spelling.
char* dbg_eval_shared_record(int template, int depth):
	if (depth > 8): return 0
	char* record = dbg_eval_record_name(template)
	if (record == 0): return 0
	char* twin = strjoin(c"__wdbg_shared_", record)
	char* header = strjoin(c"struct ", twin)
	char* opened = strjoin(header, c":\x0a")
	free(header)
	for i in range(safe_session_view_types.length):
		if (starts_with(safe_session_view_types[i], opened)):
			free(opened)
			return twin
	string_builder* out = string_new()
	string_append(out, opened)
	free(opened)
	for i in range(type_num_args(template)):
		char* spelled = dbg_eval_shared_field(type_get_field_type_at(template, i), depth)
		if (spelled == 0):
			string_free(out)
			free(twin)
			return 0
		string_append_char(out, 9)
		string_append(out, spelled)
		string_append_char(out, ' ')
		string_append(out, type_get_field_name_at(template, i))
		string_append_char(out, 10)
		free(spelled)
	char* definition = out.data
	free(out)
	safe_session_view_type(definition)
	return twin


# The read-only view spelling of checked type: "ref T*" for owners
# (including owners carrying borrowed groups) and references, "optref T*"
# for optional ones, "ref T[]" for inline slices, "ref[labels] R" for an
# inline borrowed record ("ref[labels] __wdbg_shared_R" when R has
# exclusive fields, dbg_eval_shared_record); 0 when it has none, with the
# reason in dbg_eval_unviewable. Lifetime labels on pointers and
# slices are dropped: the view is a parameter of the entry's own check,
# which only reads through it. Sets *view to the view's type.
char* dbg_eval_view_spelling(int type, int* view):
	int bare = type_unqualified(type)
	int kind = type_get_kind(bare)
	dbg_eval_unviewable = c"safe: this checked local's type has no read-only view spelling at a debugger stop (generic or redefined target)"
	if (type_is_array(bare)):
		dbg_eval_unviewable = c"safe: arrays of checked values cannot be viewed at a debugger stop"
		return 0
	if ((kind == type_kind_safe_record) || (kind == type_kind_safe_recordmut)):
		int template = type_record(bare).alias_target
		char* record = dbg_eval_record_name(template)
		if (record == 0): return 0
		for i in range(type_num_args(template)):
			if (type_safe_kind(type_get_field_type_at(template, i)) == 3):
				record = dbg_eval_shared_record(template, 0)
				if (record == 0): return 0
				break
		char* labels = type_record(bare).safe_lifetime
		*view = type_get_safe_record_kind(template, labels, 2)
		if (labels == 0): return strjoin(c"ref ", record)
		char* opened = strjoin(c"ref[", labels)
		char* closed = strjoin(opened, c"] ")
		char* spelled = strjoin(closed, record)
		free(opened)
		free(closed)
		return spelled
	if ((kind == type_kind_safe_slice) || (kind == type_kind_safe_slicemut)):
		int element = type_record(bare).alias_target
		char* item = safe_session_spell(element)
		if (item == 0): return 0
		*view = type_get_safe_slice(element, 0, 2)
		char* prefixed = strjoin(c"ref ", item)
		char* result = strjoin(prefixed, c"[]")
		free(prefixed)
		free(item)
		return result
	int optional = (kind == type_kind_optref) || (kind == type_kind_optrefmut) || (kind == type_kind_optown)
	if ((((kind < type_kind_own) || (kind > type_kind_refmut)) && (optional == 0)) || (type_get_pointer_level(bare) != 1)): return 0
	int target = type_safe_target(bare)
	char* spelled_target = safe_session_spell(target)
	if (spelled_target == 0): return 0
	char* result = 0
	if (optional):
		*view = type_get_safe(target, 6)
		result = strjoin(c"optref ", spelled_target)
	else:
		*view = type_get_safe(target, 2)
		result = strjoin(c"ref ", spelled_target)
	free(spelled_target)
	return result


# Present local i to the entry's checker. A checked owner, borrow or slice
# that the probe found usable becomes a read-only shared view; any other
# checked local is hidden with the reason a reference reports. Plain
# locals pass by value when their type can be spelled.
void dbg_eval_present(int i, int probed):
	char* name = dbg_local_name_at(i)
	int type = dbg_local_type(i)
	if (safe_session_type_checked(type, 0) == 0):
		char* spelling = safe_session_spell(type)
		if (spelling != 0): safe_session_view(name, type, spelling)
		return;
	if (probed == 0):
		safe_session_hide(name, c"safe: checked locals are only available in analyzed functions at a debugger stop")
		return;
	int view = -1
	char* spelling = dbg_eval_view_spelling(type, &view)
	if (spelling == 0):
		safe_session_hide(name, dbg_eval_unviewable)
		return;
	# Parameters are unique in their function; locals match by declaration
	# line too, so a shadowed outer declaration is never mistaken for one.
	int line = -1
	if (dbg_local_kind(i) != 'A'):
		int entry = dbg_find_line(dbg_local_decl(i))
		if (entry >= 0): line = dbg_line_line(entry)
	int state = safe_session_probe_state(name, line)
	if (state == 1):
		safe_session_view(name, view, spelling)
		return;
	free(spelling)
	if (state == 2):
		safe_session_hide(name, c"safe: this checked local is lent exclusively to the call this frame is suspended in")
		return;
	safe_session_hide(name, c"safe: this checked local is not definitely initialized and live at this debugger stop")


# The scratch the bound locals are copied to must be addressable by a
# 32-bit immediate. malloc is no longer low on x64 Linux: a
# position-independent debugger (the default) has its heap wherever the
# kernel put the image, so the scratch is its own MAP_32BIT mapping
# there. The other targets keep malloc, as before.
int dbg_eval_scratch_mapped():
	return (__word_size__ == 8) && (__target_isa__ == 0) && (os_windows() == 0)


char* dbg_eval_scratch_alloc():
	if (dbg_eval_scratch_mapped() == 0): return cast(char*, malloc(dbg_eval_scratch_size))
	int low = mmap(0, dbg_eval_scratch_size, 3, 34 + 64) /* RW, PRIVATE|ANONYMOUS|MAP_32BIT */
	asserts(c"mmap of the eval scratch failed", (low > 0) || (low < -4095))
	return cast(char*, low)


void dbg_eval_scratch_free(char* scratch):
	if (dbg_eval_scratch_mapped()): munmap(cast(int, scratch), dbg_eval_scratch_size)
	else: free(scratch)


# Bind every local and argument visible at the stop as a defined global
# object pointing at a scratch copy of its value. Later declarations win
# in sym_lookup, so inner shadowing declarations take precedence over
# outer ones and over real globals, like in the source. Runs as the
# engine's pre-entry hook inside repl_compile_entry, after the entry's
# rollback checkpoint: a failed entry rolls the bindings back with it.
void dbg_eval_bind_locals(int stop_addr, int esp):
	dbg_eval_bound_count = 0
	dbg_frame_compute(stop_addr)
	if (dbg_frame_ok == 0): return;
	if (dbg_eval_scratch == 0):
		dbg_eval_scratch = dbg_eval_scratch_alloc()
		dbg_eval_bound_from = cast(char*, malloc(dbg_eval_bound_max * __word_size__))
		dbg_eval_bound_to = cast(char*, malloc(dbg_eval_bound_max * __word_size__))
		dbg_eval_bound_size = cast(char*, malloc(dbg_eval_bound_max * 4))
		dbg_eval_bound_sym = cast(char*, malloc(dbg_eval_bound_max * 4))
	int rel = stop_addr - code_offset
	int probed = 0
	if (safe_check_requested()): probed = dbg_eval_probe(stop_addr)
	int saved_indirection = pointer_indirection
	int used = 0
	int i = 0
	while (i < debug_local_count):
		if (dbg_local_visible(i, rel)):
			int type = dbg_local_type(i)
			int size = __word_size__
			if ((type_get_pointer_level(type) == 0) & (type_num_args(type) > 0)):
				# struct value: whole object, rounded up to words
				size = (type_get_size(type) + __word_size__ - 1) / __word_size__ * __word_size__
			int addr = dbg_local_runtime_addr(i, esp)
			if ((used + size <= dbg_eval_scratch_size) && (dbg_eval_bound_count < dbg_eval_bound_max)):
				if (dbg_mem_readable(addr, size)):
					int slot = cast(int, dbg_eval_scratch) + used
					dbg_eval_copy(addr, slot, size)
					int b = dbg_eval_bound_count
					save_word(dbg_eval_bound_from + b * __word_size__, addr)
					save_word(dbg_eval_bound_to + b * __word_size__, slot)
					save_int(dbg_eval_bound_size + b * 4, size)
					save_int(dbg_eval_bound_sym + b * 4, table_pos)
					dbg_eval_bound_count = b + 1
					used = used + size
					pointer_indirection = type_get_pointer_level(type)
					sym_declare(dbg_local_name_at(i), type, 'D', slot, 1)
					if (safe_check_requested()): dbg_eval_present(i, probed)
		i = i + 1
	pointer_indirection = saved_indirection


# The engine's pre-entry hook: bind the locals of the recorded stop.
void dbg_eval_bind_hook():
	dbg_eval_bind_locals(dbg_eval_stop_addr, dbg_eval_esp)


# Copy possibly-assigned scratch values back into the stack slots.
void dbg_eval_writeback():
	int b = 0
	while (b < dbg_eval_bound_count):
		int from = load_word(dbg_eval_bound_to + b * __word_size__)
		int to = load_word(dbg_eval_bound_from + b * __word_size__)
		dbg_eval_copy(from, to, load_int(dbg_eval_bound_size + b * 4))
		b = b + 1


# Retract the scratch bindings from symbol lookup once the entry has run:
# each binding's stored name gets a leading byte no identifier can start
# with, so later lookups never match it, while the entry keeps its length
# for the table walk. The bindings cannot be popped off the table --
# persistent definitions the same entry made live above them.
void dbg_eval_unbind():
	int b = 0
	while (b < dbg_eval_bound_count):
		int name_start = load_int(dbg_eval_bound_sym + b * 4)
		# Retract from the name index first, while the name is still
		# readable, and only corrupt the bytes once the index confirms a
		# live record really starts there -- a rollback may have
		# truncated the binding away and handed those bytes to an
		# unrelated symbol (compiler/symbol_table.w, sym_index_unbind).
		if (sym_index_unbind(name_start)): table[name_start] = 1
		b = b + 1


# Evaluate one full REPL entry at the stop described by stop_addr/esp:
# the locals bind around it, declarations persist for the rest of the
# session, and assigned locals write back on success. Returns 1 when the
# entry compiled and ran to completion (dbg_eval_value/dbg_eval_echo_type
# then hold the result), 0 when it failed to compile or faulted (already
# reported and rolled back by the engine, bindings included).
int dbg_eval_entry(char* entry_text, int stop_addr, int esp):
	# Give this eval its own binding record and stop context; a nested
	# eval (a breakpoint hit inside code this entry executes) saves ours
	# here on its own stack and restores it before we use them again.
	char* outer_scratch = dbg_eval_scratch
	char* outer_from = dbg_eval_bound_from
	char* outer_to = dbg_eval_bound_to
	char* outer_size = dbg_eval_bound_size
	char* outer_sym = dbg_eval_bound_sym
	int outer_count = dbg_eval_bound_count
	int outer_stop = dbg_eval_stop_addr
	int outer_esp = dbg_eval_esp
	int outer_hook = repl_bind_hook
	dbg_eval_scratch = 0
	dbg_eval_bound_count = 0
	dbg_eval_stop_addr = stop_addr
	dbg_eval_esp = esp
	repl_bind_hook = cast(int, dbg_eval_bind_hook)

	repl_result r = repl_eval(entry_text)

	int ok = 0
	if (r.status == 1):
		dbg_eval_writeback()
		dbg_eval_unbind()
		dbg_eval_value = r.value
		dbg_eval_echo_type = r.echo_type
		ok = 1

	repl_bind_hook = outer_hook
	if (dbg_eval_scratch != 0):
		dbg_eval_scratch_free(dbg_eval_scratch)
		free(dbg_eval_bound_from)
		free(dbg_eval_bound_to)
		free(dbg_eval_bound_size)
		free(dbg_eval_bound_sym)
	dbg_eval_scratch = outer_scratch
	dbg_eval_bound_from = outer_from
	dbg_eval_bound_to = outer_to
	dbg_eval_bound_size = outer_size
	dbg_eval_bound_sym = outer_sym
	dbg_eval_bound_count = outer_count
	dbg_eval_stop_addr = outer_stop
	dbg_eval_esp = outer_esp
	return ok


# Non-printing evaluation for conditions and logpoints. Sets dbg_eval_ok
# to 0 (a compile error already reported its own diagnostic) or 1; the
# return value is only meaningful when dbg_eval_ok is 1, so callers must
# check it before trusting a 0 result as "condition false" rather than
# "condition failed to compile".
int dbg_eval_call(char* expr, int stop_addr, int esp):
	dbg_eval_ok = 0
	char* entry_text = strjoin(c"return ", expr)
	int ok = dbg_eval_entry(entry_text, stop_addr, esp)
	free(entry_text)
	# A staged "return <expr>" entry cannot define a generic, so no later
	# entry re-parses its file; remove it now instead of at repl_cleanup.
	# Conditions and logpoints evaluate on every hit, and a long run would
	# otherwise flood the staging directory with one file per hit. (The
	# 'repl' command's entries go through dbg_eval_entry directly and
	# keep their files, like entries at the REPL prompt.)
	if (repl_staged_path != 0): unlink(repl_staged_path)
	if (ok == 0): return 0
	dbg_eval_ok = 1
	return dbg_eval_value


# Evaluate the expression at the stop and print its value.
void dbg_eval(char* expr, int stop_addr, int esp):
	int v = dbg_eval_call(expr, stop_addr, esp)
	if (dbg_eval_ok == 0): return;
	print(c"= ")
	dbg_print_int_value(v)
	put_char(10)
