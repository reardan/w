/*
Program generator for the ownership checker's soundness fuzzer
(tools/wsafefuzz.w; issue #934, unit A5 of docs/projects/rust_gap_plan.md).

sg_generate(seed, case) returns one small W program in the checked
subset of docs/projects/safe_mode.md. Its functions carry the prefix
'c<case>_' and its entry is 'int c<case>_main()', which returns 0, so
several programs fit in one source file after sg_prelude() (the fuzzer
compiles them in batches); sg_standalone() gives one program's full
text with a main of its own. A program has no 'unsafe:' block and no
raw pointer: owned integers, optional owners, shared, exclusive and
optional borrows, fixed arrays and checked slices, the audited
containers of lib/safe_buffer.w, lib/safe_vector.w and lib/safe_hash.w,
owned and borrowed records, loops, early exits, and calls that move,
lend and return all of them.

The generator keeps its own small model of each binding (moved, maybe
moved after a join, a borrow whose backing value has since changed), so
most programs are meant to be accepted. A share of the programs is
"risky": there the generator sometimes draws against its model on
purpose. It reads a moved owner, keeps a view across a push and reads
it in the next statement, returns a borrow of a local, and so on; each
such draw is marked in the program with a '# drawn against the model'
comment. The checker has to reject those that are real errors. Whether
a program is valid is never decided here: the compiler under test
decides, and the fuzzer runs whatever it accepts. A risky program the
checker accepts is either harmless (the model is stricter than the
checker: a borrow nobody reads again, an optional the checker knows is
present) or a soundness bug, and the runs under the debug allocator
and Memcheck tell the two apart.

Every generated program is bounded: loops run a fixed small number of
times, generated functions only call earlier ones, and a cost estimate
keeps nested calls inside loops from multiplying. Integer division and
shifts are not generated, so the only traps a program can reach are the
checked ones (an index out of range, a pop from an empty buffer).

sg_feature_count() / sg_feature_name() name the constructs a program
used (sg_program.features), for the fuzzer's coverage table.
*/
import lib.lib
import structures.string
import libs.standard.distributed.prng
import tools.fuzz.core


# Binding kinds.
const int sg_int = 0      # int
const int sg_own = 1      # own int*
const int sg_optown = 2   # optown int*
const int sg_ref = 3      # ref int*
const int sg_refmut = 4   # refmut int*
const int sg_optref = 5   # optref int*
const int sg_arr = 6      # int[N]
const int sg_slice = 7    # ref int[]
const int sg_mslice = 8   # refmut int[]
const int sg_ibuf = 9     # WIntBuffer
const int sg_bytes = 10   # WByteString
const int sg_obuf = 11    # WOwnedIntBuffer
const int sg_gbuf = 12    # WBuffer[int]
const int sg_map = 13     # WMap[int, int]
const int sg_pair = 14    # FzPair
const int sg_holder = 15  # FzHolder
const int sg_optbox = 16  # FzOptBox
const int sg_view = 17    # ref FzView (inline borrowed record)
const int sg_bslice = 18  # ref byte[]

# What an operation needs from the binding it picks.
const int sg_read = 0       # shared access
const int sg_write = 1      # exclusive access
const int sg_move = 2       # ownership transfer
const int sg_move_back = 3  # transfer that the same statement undoes

# Features, for the coverage table.
const int sgf_owner_new = 0
const int sgf_owner_move = 1
const int sgf_owner_consume = 2
const int sgf_owner_reassign = 3
const int sgf_owner_write = 4
const int sgf_borrow_shared = 5
const int sgf_borrow_mut = 6
const int sgf_borrow_stack = 7
const int sgf_call_lend = 8
const int sgf_named_lifetime = 9
const int sgf_optref = 10
const int sgf_optref_reassign = 11
const int sgf_optown = 12
const int sgf_optown_unwrap = 13
const int sgf_array = 14
const int sgf_slice = 15
const int sgf_subslice = 16
const int sgf_slice_iter = 17
const int sgf_mslice = 18
const int sgf_index_unchecked = 19
const int sgf_int_buffer = 20
const int sgf_buffer_view = 21
const int sgf_byte_string = 22
const int sgf_byte_view = 23
const int sgf_owned_buffer = 24
const int sgf_owned_buffer_ref = 25
const int sgf_generic_buffer = 26
const int sgf_generic_view_mut = 27
const int sgf_map = 28
const int sgf_map_find = 29
const int sgf_record_owned = 30
const int sgf_field_borrow = 31
const int sgf_field_replace = 32
const int sgf_partial_move = 33
const int sgf_record_buffer_field = 34
const int sgf_record_optional_field = 35
const int sgf_record_borrowed = 36
const int sgf_if_else = 37
const int sgf_for_range = 38
const int sgf_while = 39
const int sgf_break_continue = 40
const int sgf_early_return = 41
const int sgf_call_generated = 42
const int sgf_own_param = 43
const int sgf_ref_params = 44
const int sgf_slice_param = 45
const int sgf_own_result = 46
const int sgf_ref_result = 47
const int sgf_optown_result = 48
const int sgf_slice_result = 49
const int sgf_container_param = 50
const int sgf_record_param = 51
const int sgf_risky = 52


# sg_gen.shape while main is generated; functions use 0 to 14.
const int sg_shape_main = 99


int sg_feature_count():
	return 53


char* sg_feature_name(int feature):
	if (feature == sgf_owner_new): return c"owner created"
	if (feature == sgf_owner_move): return c"owner moved to a new binding"
	if (feature == sgf_owner_consume): return c"owner consumed by a call"
	if (feature == sgf_owner_reassign): return c"owner replaced"
	if (feature == sgf_owner_write): return c"write through an owner"
	if (feature == sgf_borrow_shared): return c"shared borrow"
	if (feature == sgf_borrow_mut): return c"exclusive borrow"
	if (feature == sgf_borrow_stack): return c"borrow of a stack integer"
	if (feature == sgf_call_lend): return c"borrow lent to a call"
	if (feature == sgf_named_lifetime): return c"named-lifetime result"
	if (feature == sgf_optref): return c"optional borrow"
	if (feature == sgf_optref_reassign): return c"optional borrow reassigned"
	if (feature == sgf_optown): return c"optional owner"
	if (feature == sgf_optown_unwrap): return c"optional owner unwrapped"
	if (feature == sgf_array): return c"fixed array"
	if (feature == sgf_slice): return c"checked slice"
	if (feature == sgf_subslice): return c"checked subrange"
	if (feature == sgf_slice_iter): return c"slice iteration"
	if (feature == sgf_mslice): return c"mutable slice"
	if (feature == sgf_index_unchecked): return c"index that may be out of range"
	if (feature == sgf_int_buffer): return c"integer buffer"
	if (feature == sgf_buffer_view): return c"buffer view"
	if (feature == sgf_byte_string): return c"byte string"
	if (feature == sgf_byte_view): return c"byte string view"
	if (feature == sgf_owned_buffer): return c"buffer of owners"
	if (feature == sgf_owned_buffer_ref): return c"borrow of a buffer element"
	if (feature == sgf_generic_buffer): return c"generic buffer"
	if (feature == sgf_generic_view_mut): return c"mutable generic view"
	if (feature == sgf_map): return c"checked map"
	if (feature == sgf_map_find): return c"map_find optional borrow"
	if (feature == sgf_record_owned): return c"record with owned fields"
	if (feature == sgf_field_borrow): return c"owned-field borrow"
	if (feature == sgf_field_replace): return c"owned-field replacement"
	if (feature == sgf_partial_move): return c"partial move of an owned field"
	if (feature == sgf_record_buffer_field): return c"record with a buffer field"
	if (feature == sgf_record_optional_field): return c"record with an optional owner field"
	if (feature == sgf_record_borrowed): return c"record with a borrowed field"
	if (feature == sgf_if_else): return c"if / else"
	if (feature == sgf_for_range): return c"range loop"
	if (feature == sgf_while): return c"while loop"
	if (feature == sgf_break_continue): return c"break / continue"
	if (feature == sgf_early_return): return c"early return"
	if (feature == sgf_call_generated): return c"call of a generated function"
	if (feature == sgf_own_param): return c"own parameter"
	if (feature == sgf_ref_params): return c"ref and refmut parameters"
	if (feature == sgf_slice_param): return c"slice parameter"
	if (feature == sgf_own_result): return c"own result"
	if (feature == sgf_ref_result): return c"borrowed result"
	if (feature == sgf_optown_result): return c"optional owner result"
	if (feature == sgf_slice_result): return c"slice result"
	if (feature == sgf_container_param): return c"container parameter"
	if (feature == sgf_record_param): return c"record parameter"
	return c"operation drawn against the model"


struct sg_var:
	char* name
	int kind
	int state     # 0 usable, 1 moved, 2 maybe moved after a join, 3 partly moved record
	int dead      # a borrow whose backing value has since been moved or changed
	int size      # arrays: element count; slices and buffers: a lower bound of the length
	int depth     # block depth of the declaration
	int loops     # loop nesting of the declaration
	int access    # 0 owned or local, 1 exclusively borrowed parameter, 2 shared parameter
	int fixed     # not assigned or borrowed by generated statements (acc, n, loop counters)
	int present   # optionals: proven present in the current straight-line region
	list[int] parents   # the bindings a borrow comes from


struct sg_fn:
	char* name
	int shape
	int cost


struct sg_gen:
	prng* r
	string_builder* out
	int indent
	list[sg_var*] vars
	int depth
	int loops
	int mult      # product of the enclosing loops' trip counts
	int cost      # estimated statements executed by the function so far
	int ids
	int risky     # this program draws invalid operations on purpose
	int hazards   # how many it drew
	int stale     # a borrow that a draw against the model left behind, or -1
	char* feats
	int budget    # statements left in the function
	int shape     # of the function being generated
	list[sg_fn*] fns
	int stopped   # the current block ended with return, break or continue
	char* prefix  # of every function name in the program


struct sg_program:
	char* part       # the program's functions and its entry '<prefix>main', without the prelude
	char* entry      # the entry function's name
	int lines        # lines in part
	char* features   # one byte per feature: 1 when the program uses it
	int risky
	int hazards


int sg_pick(sg_gen* g, int n):
	return prng_range(g.r, n)


int sg_chance(sg_gen* g, int percent):
	return prng_range(g.r, 100) < percent


void sg_feature(sg_gen* g, int feature):
	g.feats[feature] = 1


void sg_emit(sg_gen* g, char* line):
	for i in range(g.indent): string_append_char(g.out, 9)
	string_append(g.out, line)
	string_append_char(g.out, 10)
	g.cost = g.cost + g.mult


# The next statement ignores the model on purpose. The comment marks
# the place for whoever reads the program after the checker accepted
# it; the checker is expected to reject it when the statement runs
# into what the model forbade.
void sg_hazard(sg_gen* g):
	g.hazards = g.hazards + 1
	for i in range(g.indent): string_append_char(g.out, 9)
	string_append(g.out, c"# drawn against the model\n")


char* sg_name(sg_gen* g, char* prefix):
	g.ids = g.ids + 1
	return f"{prefix}{g.ids}"


int sg_add(sg_gen* g, char* name, int kind):
	sg_var* v = new sg_var()
	v.name = name
	v.kind = kind
	v.state = 0
	v.dead = 0
	v.size = 0
	v.depth = g.depth
	v.loops = g.loops
	v.access = 0
	v.fixed = 0
	v.present = 0
	v.parents = new list[int]
	g.vars.push(v)
	return g.vars.length - 1


int sg_is_exclusive_borrow(int kind):
	return (kind == sg_refmut) || (kind == sg_mslice)


int sg_has_parent(sg_var* v, int index):
	for int parent in v.parents:
		if (parent == index): return 1
	return 0


# Does binding 'index' have a live borrow that was declared outside the
# current loop? Changing the binding inside the loop would invalidate a
# borrow the next iteration may still read.
int sg_loop_blocked(sg_gen* g, int index, int exclusive):
	for i in range(g.vars.length):
		sg_var* v = g.vars[i]
		if ((i == index) || v.dead || (sg_has_parent(v, index) == 0)): continue
		if ((v.loops < g.loops) && (exclusive || sg_is_exclusive_borrow(v.kind))): return 1
		if (sg_loop_blocked(g, i, exclusive)): return 1
	return 0


void sg_kill(sg_gen* g, int index, int exclusive):
	for i in range(g.vars.length):
		sg_var* v = g.vars[i]
		if ((i == index) || v.dead || (sg_has_parent(v, index) == 0)): continue
		if (exclusive || sg_is_exclusive_borrow(v.kind)):
			v.dead = 1
			sg_kill(g, i, 1)


int sg_has_victim(sg_gen* g, int index, int exclusive):
	for i in range(g.vars.length):
		sg_var* v = g.vars[i]
		if ((i == index) || v.dead || (sg_has_parent(v, index) == 0)): continue
		if (exclusive || sg_is_exclusive_borrow(v.kind)): return 1
	return 0


int sg_victim(sg_gen* g, int index, int exclusive):
	for i in range(g.vars.length):
		sg_var* v = g.vars[i]
		if ((i == index) || v.dead || (sg_has_parent(v, index) == 0)): continue
		if (exclusive || sg_is_exclusive_borrow(v.kind)): return i
	return -1


# Binding 'index' is about to be read (exclusive = 0) or changed, moved
# or lent exclusively (exclusive = 1): the borrows that this conflicts
# with are retired, so later statements do not use them. A risky
# program sometimes keeps them, and usually reads one right after the
# statement (sg_stale_use): that is the use after free, or the read of
# a reallocated buffer, which the checker has to reject.
void sg_conflict(sg_gen* g, int index, int exclusive):
	if (index < 0): return
	if (g.risky && sg_has_victim(g, index, exclusive) && sg_chance(g, 30)):
		sg_hazard(g)
		g.stale = sg_victim(g, index, exclusive)
		return
	sg_kill(g, index, exclusive)


int sg_allowed(sg_gen* g, int index, int need):
	sg_var* v = g.vars[index]
	if (v.dead || (v.state != 0)): return 0
	if ((need >= sg_write) && (v.access == 2)): return 0
	if ((need >= sg_move) && (v.access != 0)): return 0
	if ((need == sg_move) && (v.loops < g.loops)): return 0
	if ((g.loops > 0) && sg_loop_blocked(g, index, need >= sg_write)): return 0
	return 1


# A binding of the kind that the operation may use, or -1. A risky
# program sometimes gets one the model says it may not use.
int sg_choose(sg_gen* g, int kind, int need):
	list[int] allowed = new list[int]
	list[int] every = new list[int]
	for i in range(g.vars.length):
		sg_var* v = g.vars[i]
		if ((v.kind != kind) || v.fixed): continue
		every.push(i)
		if (sg_allowed(g, i, need)): allowed.push(i)
	if (g.risky && (every.length > 0) && sg_chance(g, 10)):
		int any = every[sg_pick(g, every.length)]
		if (sg_allowed(g, any, need) == 0): sg_hazard(g)
		return any
	if (allowed.length == 0): return -1
	return allowed[sg_pick(g, allowed.length)]


int sg_choose2(sg_gen* g, int kind_a, int kind_b, int need):
	if (sg_chance(g, 50)):
		int first = sg_choose(g, kind_a, need)
		if (first >= 0): return first
		return sg_choose(g, kind_b, need)
	int second = sg_choose(g, kind_b, need)
	if (second >= 0): return second
	return sg_choose(g, kind_a, need)


char* sg_literal(sg_gen* g):
	int c = sg_pick(g, 10)
	if (c < 6): return itoa(sg_pick(g, 10))
	if (c < 8): return itoa(sg_pick(g, 200))
	if (c == 8): return f"(0 - {sg_pick(g, 50)})"
	return itoa(1000 + sg_pick(g, 100000))


# An integer expression that reads no checked pointer: safe to place
# after a move in the same statement.
char* sg_scalar(sg_gen* g):
	int c = sg_pick(g, 8)
	if (c < 3): return sg_literal(g)
	if (c == 3): return c"acc"
	if (c == 4): return c"n"
	if (c == 5):
		int v = sg_choose(g, sg_int, sg_read)
		if (v < 0): return c"acc"
		sg_conflict(g, v, 0)
		return g.vars[v].name
	if (c == 6): return f"(acc + {sg_literal(g)})"
	return f"(n & {1 + sg_pick(g, 7)})"


char* sg_expr(sg_gen* g, int depth):
	int c = sg_pick(g, 13)
	if ((depth <= 0) || (c < 3)): return sg_scalar(g)
	if (c == 3):
		int v = sg_choose(g, sg_int, sg_read)
		if (v < 0): return c"acc"
		sg_conflict(g, v, 0)
		return g.vars[v].name
	if (c == 4):
		int p = sg_choose2(g, sg_own, sg_ref, sg_read)
		if (p < 0): return sg_scalar(g)
		sg_conflict(g, p, 0)
		return f"*{g.vars[p].name}"
	if (c == 5):
		int m = sg_choose(g, sg_refmut, sg_read)
		if (m < 0): return sg_scalar(g)
		sg_conflict(g, m, 0)
		return f"*{g.vars[m].name}"
	if (c == 6):
		int q = sg_choose2(g, sg_own, sg_ref, sg_read)
		if (q < 0): return sg_scalar(g)
		sg_conflict(g, q, 0)
		sg_feature(g, sgf_call_lend)
		return f"fz_read({g.vars[q].name})"
	if (c == 7):
		int a = sg_choose(g, sg_arr, sg_read)
		if (a < 0): return sg_scalar(g)
		sg_conflict(g, a, 0)
		return f"{g.vars[a].name}[{sg_pick(g, g.vars[a].size)}]"
	if (c == 8):
		int s = sg_choose2(g, sg_slice, sg_mslice, sg_read)
		if (s < 0): return sg_scalar(g)
		sg_conflict(g, s, 0)
		if (g.vars[s].size > 0): return f"{g.vars[s].name}[{sg_pick(g, g.vars[s].size)}]"
		return f"{g.vars[s].name}.length"
	if (c == 9): return f"({sg_expr(g, depth - 1)} + {sg_expr(g, depth - 1)})"
	if (c == 10): return f"({sg_expr(g, depth - 1)} - {sg_expr(g, depth - 1)})"
	if (c == 11): return f"({sg_expr(g, depth - 1)} * {2 + sg_pick(g, 4)})"
	return f"({sg_expr(g, depth - 1)} & {1 + sg_pick(g, 255)})"


char* sg_condition(sg_gen* g):
	int c = sg_pick(g, 5)
	if (c == 0): return f"{sg_expr(g, 1)} < {sg_expr(g, 1)}"
	if (c == 1): return f"(acc & {1 + sg_pick(g, 3)}) == 0"
	if (c == 2): return f"n > {sg_pick(g, 4)}"
	if (c == 3): return f"{sg_expr(g, 1)} != {sg_literal(g)}"
	return f"{sg_scalar(g)} >= {sg_scalar(g)}"


# An index into storage with at least 'size' elements. Almost always in
# range; now and then past the end, which has to trap cleanly.
char* sg_index(sg_gen* g, int size):
	if ((size <= 0) || sg_chance(g, 3)):
		sg_feature(g, sgf_index_unchecked)
		int c = sg_pick(g, 4)
		if (c == 0): return itoa(size)
		if (c == 1): return c"(0 - 1)"
		if (c == 2): return itoa(size + 1 + sg_pick(g, 40))
		return c"(acc & 15)"
	return itoa(sg_pick(g, size))


# An owner to hand to a call or a constructor: a live binding, which is
# moved, or a fresh allocation.
char* sg_owner_argument(sg_gen* g):
	if (sg_chance(g, 55)):
		int p = sg_choose(g, sg_own, sg_move)
		if (p >= 0):
			sg_conflict(g, p, 1)
			g.vars[p].state = 1
			sg_feature(g, sgf_owner_consume)
			return g.vars[p].name
	return f"fz_box({sg_scalar(g)})"


int sg_stmt_int(sg_gen* g):
	int c = sg_pick(g, 3)
	if (c == 0):
		char* e = sg_expr(g, 2)
		char* name = sg_name(g, c"v")
		sg_emit(g, f"int {name} = {e}")
		sg_add(g, name, sg_int)
		return 1
	if (c == 1):
		int v = sg_choose(g, sg_int, sg_write)
		if (v < 0): return 0
		sg_conflict(g, v, 1)
		sg_emit(g, f"{g.vars[v].name} = {sg_expr(g, 2)}")
		return 1
	sg_emit(g, f"acc = acc + {sg_expr(g, 3)}")
	return 1


int sg_stmt_owner_new(sg_gen* g):
	char* name = sg_name(g, c"p")
	if (sg_chance(g, 70)): sg_emit(g, f"own int* {name} = fz_box({sg_expr(g, 2)})")
	else:
		sg_emit(g, f"own int* {name} = new int")
		sg_emit(g, f"*{name} = {sg_expr(g, 2)}")
	sg_add(g, name, sg_own)
	sg_feature(g, sgf_owner_new)
	return 1


int sg_stmt_owner_move(sg_gen* g):
	int p = sg_choose(g, sg_own, sg_move)
	if (p < 0): return 0
	sg_conflict(g, p, 1)
	g.vars[p].state = 1
	char* name = sg_name(g, c"p")
	if (sg_chance(g, 50)): sg_emit(g, f"own int* {name} = {g.vars[p].name}")
	else: sg_emit(g, f"{name} := {g.vars[p].name}")
	sg_add(g, name, sg_own)
	sg_feature(g, sgf_owner_move)
	return 1


int sg_stmt_owner_consume(sg_gen* g):
	# Inside a loop an outer owner is consumed and replaced at once.
	int p = sg_choose(g, sg_own, sg_move_back)
	if (p < 0): return 0
	sg_var* v = g.vars[p]
	sg_conflict(g, p, 1)
	sg_emit(g, f"acc = acc + fz_take({v.name})")
	sg_feature(g, sgf_owner_consume)
	if ((v.loops < g.loops) && ((g.risky == 0) || sg_chance(g, 80))):
		sg_emit(g, f"{v.name} = fz_box({sg_scalar(g)})")
		sg_feature(g, sgf_owner_reassign)
		return 1
	if (v.loops < g.loops): sg_hazard(g)
	v.state = 1
	return 1


# Replacement destroys the old value, so it also revives a moved or
# maybe-moved binding.
int sg_stmt_owner_reassign(sg_gen* g):
	list[int] owners = new list[int]
	for i in range(g.vars.length):
		sg_var* v = g.vars[i]
		if ((v.kind != sg_own) || v.fixed || (v.access != 0)): continue
		if ((g.loops > 0) && sg_loop_blocked(g, i, 1)): continue
		owners.push(i)
	if (owners.length == 0): return 0
	int p = owners[sg_pick(g, owners.length)]
	char* e = sg_scalar(g)
	sg_conflict(g, p, 1)
	sg_emit(g, f"{g.vars[p].name} = fz_box({e})")
	g.vars[p].state = 0
	sg_feature(g, sgf_owner_reassign)
	return 1


int sg_stmt_owner_write(sg_gen* g):
	int p = sg_choose(g, sg_own, sg_write)
	if (p < 0): return 0
	char* e = sg_expr(g, 2)
	sg_conflict(g, p, 1)
	sg_emit(g, f"*{g.vars[p].name} = {e}")
	sg_feature(g, sgf_owner_write)
	return 1


int sg_stmt_borrow_shared(sg_gen* g):
	char* name = sg_name(g, c"r")
	int c = sg_pick(g, 4)
	int parent = -1
	if (c == 0):
		parent = sg_choose(g, sg_int, sg_read)
		if (parent < 0): return 0
		sg_conflict(g, parent, 0)
		sg_emit(g, f"ref int* {name} = &{g.vars[parent].name}")
		sg_feature(g, sgf_borrow_stack)
	else:
		if (c == 1): parent = sg_choose2(g, sg_ref, sg_refmut, sg_read)
		else: parent = sg_choose(g, sg_own, sg_read)
		if (parent < 0): return 0
		sg_conflict(g, parent, 0)
		sg_emit(g, f"ref int* {name} = {g.vars[parent].name}")
	int r = sg_add(g, name, sg_ref)
	g.vars[r].parents.push(parent)
	sg_feature(g, sgf_borrow_shared)
	if (sg_chance(g, 60)): sg_emit(g, f"acc = acc + *{name}")
	return 1


int sg_stmt_borrow_mut(sg_gen* g):
	char* name = sg_name(g, c"m")
	int parent = -1
	if (sg_chance(g, 25)):
		parent = sg_choose(g, sg_int, sg_write)
		if (parent < 0): return 0
		sg_conflict(g, parent, 1)
		sg_emit(g, f"refmut int* {name} = &{g.vars[parent].name}")
		sg_feature(g, sgf_borrow_stack)
	else:
		if (sg_chance(g, 20)): parent = sg_choose(g, sg_refmut, sg_write)
		else: parent = sg_choose(g, sg_own, sg_write)
		if (parent < 0): return 0
		sg_conflict(g, parent, 1)
		sg_emit(g, f"refmut int* {name} = {g.vars[parent].name}")
	int m = sg_add(g, name, sg_refmut)
	g.vars[m].parents.push(parent)
	sg_feature(g, sgf_borrow_mut)
	if (sg_chance(g, 70)): sg_emit(g, f"*{name} = {sg_scalar(g)}")
	return 1


int sg_stmt_use_refmut(sg_gen* g):
	int m = sg_choose(g, sg_refmut, sg_write)
	if (m < 0): return 0
	char* e = sg_scalar(g)
	sg_conflict(g, m, 1)
	if (sg_chance(g, 50)): sg_emit(g, f"*{g.vars[m].name} = {e}")
	else:
		sg_emit(g, f"fz_bump({g.vars[m].name}, {e})")
		sg_feature(g, sgf_call_lend)
	return 1


int sg_stmt_bump(sg_gen* g):
	int p = sg_choose(g, sg_own, sg_write)
	if (p < 0): return 0
	char* e = sg_scalar(g)
	sg_conflict(g, p, 1)
	sg_emit(g, f"fz_bump({g.vars[p].name}, {e})")
	sg_feature(g, sgf_call_lend)
	return 1


int sg_stmt_pick(sg_gen* g):
	int a = sg_choose2(g, sg_own, sg_ref, sg_read)
	int b = sg_choose2(g, sg_own, sg_ref, sg_read)
	if ((a < 0) || (b < 0)): return 0
	sg_conflict(g, a, 0)
	sg_conflict(g, b, 0)
	char* name = sg_name(g, c"r")
	sg_emit(g, f"ref int* {name} = fz_pick({g.vars[a].name}, {g.vars[b].name}, {sg_scalar(g)})")
	int r = sg_add(g, name, sg_ref)
	g.vars[r].parents.push(a)
	if (b != a): g.vars[r].parents.push(b)
	sg_feature(g, sgf_named_lifetime)
	sg_emit(g, f"acc = acc + *{name}")
	return 1


int sg_stmt_optref(sg_gen* g):
	int o = sg_choose(g, sg_optref, sg_read)
	if ((o >= 0) && sg_chance(g, 65)):
		sg_var* v = g.vars[o]
		int c = sg_pick(g, 4)
		if ((c == 0) && ((v.present) || (g.risky && sg_chance(g, 25)))):
			if (v.present == 0): sg_hazard(g)
			sg_emit(g, f"acc = acc + *{v.name}")
			return 1
		if (c <= 1):
			sg_emit(g, f"if {v.name}:")
			g.indent = g.indent + 1
			sg_emit(g, f"acc = acc + *{v.name}")
			g.indent = g.indent - 1
			return 1
		if (c == 2):
			sg_emit(g, f"{v.name} = 0")
			v.present = 0
			sg_feature(g, sgf_optref_reassign)
			return 1
		int target = sg_choose2(g, sg_own, sg_ref, sg_read)
		if (target < 0): return 0
		# An optional keeps every value it was ever given borrowed, so
		# the new origin must live at least as long as the optional.
		if ((g.vars[target].depth > v.depth) || (g.vars[target].loops > v.loops)):
			if ((g.risky == 0) || (sg_chance(g, 50) == 0)): return 0
			sg_hazard(g)
		sg_conflict(g, target, 0)
		sg_emit(g, f"{v.name} = {g.vars[target].name}")
		if (sg_has_parent(v, target) == 0): v.parents.push(target)
		v.present = 0
		sg_feature(g, sgf_optref_reassign)
		return 1
	char* name = sg_name(g, c"o")
	int parent = sg_choose2(g, sg_own, sg_ref, sg_read)
	int present = 0
	if ((parent < 0) || sg_chance(g, 20)):
		sg_emit(g, f"optref int* {name} = 0")
		parent = -1
	else:
		sg_conflict(g, parent, 0)
		if (sg_chance(g, 50)): sg_emit(g, f"optref int* {name} = fz_maybe({g.vars[parent].name}, {sg_scalar(g)})")
		else:
			sg_emit(g, f"optref int* {name} = {g.vars[parent].name}")
			present = 1
	int added = sg_add(g, name, sg_optref)
	if (parent >= 0): g.vars[added].parents.push(parent)
	g.vars[added].present = present
	sg_feature(g, sgf_optref)
	return 1


int sg_stmt_optown(sg_gen* g):
	int u = sg_choose(g, sg_optown, sg_read)
	if ((u >= 0) && sg_chance(g, 65)):
		sg_var* v = g.vars[u]
		int c = sg_pick(g, 5)
		if (c == 0):
			sg_conflict(g, u, 1)
			sg_emit(g, f"{v.name} = 0")
			return 1
		if (c == 1):
			char* e = sg_scalar(g)
			sg_conflict(g, u, 1)
			sg_emit(g, f"{v.name} = fz_maybe_box({e}, {sg_scalar(g)})")
			return 1
		if ((c == 2) && g.risky && sg_chance(g, 40)):
			sg_hazard(g)
			sg_emit(g, f"acc = acc + *{v.name}")
			return 1
		sg_emit(g, f"if ({v.name}):")
		g.indent = g.indent + 1
		sg_emit(g, f"acc = acc + *{v.name}")
		if ((c == 4) && (v.loops == g.loops)):
			char* name = sg_name(g, c"p")
			sg_emit(g, f"own int* {name} = {v.name}")
			sg_emit(g, f"acc = acc + fz_take({name})")
			sg_conflict(g, u, 1)
			v.state = 2
			sg_feature(g, sgf_optown_unwrap)
		g.indent = g.indent - 1
		return 1
	# A moved or maybe-moved optional owner is usable again once it is
	# given a value.
	for i in range(g.vars.length):
		sg_var* stale = g.vars[i]
		if ((stale.kind == sg_optown) && (stale.state != 0) && sg_chance(g, 60)):
			sg_emit(g, f"{stale.name} = fz_maybe_box({sg_scalar(g)}, {sg_scalar(g)})")
			stale.state = 0
			return 1
	char* fresh = sg_name(g, c"u")
	int c = sg_pick(g, 3)
	if (c == 0): sg_emit(g, f"optown int* {fresh} = 0")
	else if (c == 1): sg_emit(g, f"optown int* {fresh} = fz_maybe_box({sg_scalar(g)}, {sg_scalar(g)})")
	else: sg_emit(g, f"optown int* {fresh} = {sg_owner_argument(g)}")
	sg_add(g, fresh, sg_optown)
	sg_feature(g, sgf_optown)
	return 1


int sg_stmt_array(sg_gen* g):
	int a = sg_choose(g, sg_arr, sg_write)
	if ((a >= 0) && sg_chance(g, 55)):
		char* e = sg_expr(g, 2)
		sg_conflict(g, a, 1)
		sg_emit(g, f"{g.vars[a].name}[{sg_index(g, g.vars[a].size)}] = {e}")
		return 1
	char* name = sg_name(g, c"a")
	int size = 1 + sg_pick(g, 8)
	sg_emit(g, f"int[{size}] {name}")
	int added = sg_add(g, name, sg_arr)
	g.vars[added].size = size
	int writes = sg_pick(g, 3)
	for i in range(writes): sg_emit(g, f"{name}[{sg_pick(g, size)}] = {sg_scalar(g)}")
	sg_feature(g, sgf_array)
	return 1


int sg_stmt_slice(sg_gen* g):
	int c = sg_pick(g, 7)
	if (c <= 1):
		int a = sg_choose2(g, sg_arr, sg_mslice, sg_read)
		if (a < 0): return 0
		sg_conflict(g, a, 0)
		char* name = sg_name(g, c"s")
		sg_emit(g, f"ref int[] {name} = {g.vars[a].name}")
		int s = sg_add(g, name, sg_slice)
		g.vars[s].size = g.vars[a].size
		g.vars[s].parents.push(a)
		sg_feature(g, sgf_slice)
		return 1
	int s = sg_choose(g, sg_slice, sg_read)
	if (s < 0): return 0
	sg_var* v = g.vars[s]
	sg_conflict(g, s, 0)
	if (c == 2):
		int low = sg_pick(g, v.size + 1)
		int high = low + sg_pick(g, v.size - low + 1)
		if (sg_chance(g, 3)):
			high = v.size + 1 + sg_pick(g, 5)
			sg_feature(g, sgf_index_unchecked)
		char* name = sg_name(g, c"s")
		int form = sg_pick(g, 4)
		int size = high - low
		if (form == 0):
			sg_emit(g, f"ref int[] {name} = {v.name}[{low}:]")
			size = v.size - low
		else if (form == 1):
			sg_emit(g, f"ref int[] {name} = {v.name}[:]")
			size = v.size
		else: sg_emit(g, f"ref int[] {name} = {v.name}[{low}:{high}]")
		int sub = sg_add(g, name, sg_slice)
		if (size < 0): size = 0
		if (high > v.size): size = 0
		g.vars[sub].size = size
		g.vars[sub].parents.push(s)
		sg_feature(g, sgf_subslice)
		return 1
	if (c == 3):
		char* item = sg_name(g, c"e")
		sg_emit(g, f"for {item} in {v.name}:")
		g.indent = g.indent + 1
		sg_emit(g, f"acc = acc + {item}")
		g.indent = g.indent - 1
		sg_feature(g, sgf_slice_iter)
		return 1
	if (c == 4):
		sg_emit(g, f"acc = acc + fz_sum({v.name})")
		sg_feature(g, sgf_call_lend)
		return 1
	if (c == 5):
		char* name = sg_name(g, c"s")
		sg_emit(g, f"ref int[] {name} = fz_tail({v.name})")
		int tail = sg_add(g, name, sg_slice)
		g.vars[tail].size = v.size - 1
		if (g.vars[tail].size < 0): g.vars[tail].size = 0
		g.vars[tail].parents.push(s)
		sg_feature(g, sgf_named_lifetime)
		return 1
	if (v.size > 0): sg_emit(g, f"acc = acc + {v.name}[{sg_index(g, v.size)}]")
	else:
		int at = sg_pick(g, 3)
		sg_emit(g, f"if {v.name}.length > {at}:")
		g.indent = g.indent + 1
		sg_emit(g, f"acc = acc + {v.name}[{at}]")
		g.indent = g.indent - 1
	return 1


int sg_stmt_mslice(sg_gen* g):
	int t = sg_choose(g, sg_mslice, sg_write)
	if ((t >= 0) && sg_chance(g, 60)):
		sg_var* v = g.vars[t]
		char* e = sg_scalar(g)
		sg_conflict(g, t, 1)
		int c = sg_pick(g, 3)
		if (c == 0):
			sg_emit(g, f"fz_fill({v.name}, {e})")
			sg_feature(g, sgf_call_lend)
		else if (v.size > 0): sg_emit(g, f"{v.name}[{sg_index(g, v.size)}] = {e}")
		else:
			sg_emit(g, f"if {v.name}.length > 0:")
			g.indent = g.indent + 1
			sg_emit(g, f"{v.name}[0] = {e}")
			g.indent = g.indent - 1
		return 1
	int a = sg_choose(g, sg_arr, sg_write)
	if (a < 0): return 0
	sg_conflict(g, a, 1)
	char* name = sg_name(g, c"t")
	sg_emit(g, f"refmut int[] {name} = {g.vars[a].name}")
	int added = sg_add(g, name, sg_mslice)
	g.vars[added].size = g.vars[a].size
	g.vars[added].parents.push(a)
	sg_feature(g, sgf_mslice)
	return 1


# The length bound of a buffer only grows where the push certainly runs
# once: in the block that declared the buffer.
void sg_grow(sg_gen* g, sg_var* v):
	if ((v.depth == g.depth) && (v.loops == g.loops) && (v.access == 0)): v.size = v.size + 1


void sg_shrink(sg_gen* g, sg_var* v, int clear):
	if (clear || (v.depth != g.depth) || (v.loops != g.loops) || (v.access != 0)): v.size = 0
	else if (v.size > 0): v.size = v.size - 1


# Emits 'if <length call> > <index>:' and indents, unless the bound
# already proves the index is in range or the statement is left
# unguarded on purpose (it may then trap). Returns 1 when it indented.
int sg_guard(sg_gen* g, sg_var* v, char* length_call, int at):
	if (at < v.size): return 0
	if (sg_chance(g, 4)):
		sg_feature(g, sgf_index_unchecked)
		return 0
	sg_emit(g, f"if {length_call}({v.name}) > {at}:")
	g.indent = g.indent + 1
	return 1


int sg_stmt_int_buffer(sg_gen* g):
	int b = sg_choose(g, sg_ibuf, sg_read)
	if ((b < 0) || sg_chance(g, 12)):
		char* name = sg_name(g, c"b")
		sg_emit(g, f"own WIntBuffer* {name} = int_buffer_new()")
		int added = sg_add(g, name, sg_ibuf)
		int pushes = sg_pick(g, 4)
		for i in range(pushes): sg_emit(g, f"int_buffer_push({name}, {sg_scalar(g)})")
		g.vars[added].size = pushes
		sg_feature(g, sgf_int_buffer)
		return 1
	sg_var* v = g.vars[b]
	int c = sg_pick(g, 9)
	if ((c >= 4) && (v.access != 2)):
		# Exclusive operations need the buffer free of live views.
		if (sg_allowed(g, b, sg_write) == 0):
			if ((g.risky == 0) || (sg_chance(g, 40) == 0)): return 0
			sg_hazard(g)
	if ((c <= 1) || (v.access == 2)):
		int at = sg_pick(g, 4)
		sg_conflict(g, b, 0)
		int guarded = sg_guard(g, v, c"int_buffer_length", at)
		sg_emit(g, f"acc = acc + int_buffer_get({v.name}, {at})")
		g.indent = g.indent - guarded
		return 1
	if (c == 2):
		sg_conflict(g, b, 0)
		sg_emit(g, f"acc = acc + int_buffer_length({v.name})")
		return 1
	if (c == 3):
		sg_conflict(g, b, 0)
		char* name = sg_name(g, c"s")
		sg_emit(g, f"ref int[] {name} = int_buffer_view({v.name})")
		int s = sg_add(g, name, sg_slice)
		g.vars[s].size = v.size
		g.vars[s].parents.push(b)
		sg_feature(g, sgf_buffer_view)
		return 1
	char* e = sg_scalar(g)
	sg_conflict(g, b, 1)
	if (c <= 5):
		sg_emit(g, f"int_buffer_push({v.name}, {e})")
		sg_grow(g, v)
		return 1
	if (c == 6):
		int at = sg_pick(g, 4)
		int guarded = sg_guard(g, v, c"int_buffer_length", at)
		sg_emit(g, f"int_buffer_set({v.name}, {at}, {e})")
		g.indent = g.indent - guarded
		return 1
	if (c == 7):
		int guarded = sg_guard(g, v, c"int_buffer_length", 0)
		sg_emit(g, f"acc = acc + int_buffer_pop({v.name})")
		g.indent = g.indent - guarded
		sg_shrink(g, v, guarded)
		return 1
	sg_emit(g, f"int_buffer_clear({v.name})")
	sg_shrink(g, v, 1)
	return 1


int sg_stmt_bytes(sg_gen* g):
	int y = sg_choose(g, sg_bytes, sg_read)
	if ((y < 0) || sg_chance(g, 15)):
		char* name = sg_name(g, c"y")
		int view = sg_choose(g, sg_bslice, sg_read)
		int added = 0
		if ((view >= 0) && sg_chance(g, 50)):
			sg_conflict(g, view, 0)
			sg_emit(g, f"own WByteString* {name} = byte_string_from({g.vars[view].name})")
			added = sg_add(g, name, sg_bytes)
			g.vars[added].size = g.vars[view].size
		else:
			sg_emit(g, f"own WByteString* {name} = byte_string_new()")
			added = sg_add(g, name, sg_bytes)
			int pushes = sg_pick(g, 4)
			for i in range(pushes): sg_emit(g, f"byte_string_push({name}, {sg_pick(g, 256)})")
			g.vars[added].size = pushes
		sg_feature(g, sgf_byte_string)
		return 1
	sg_var* v = g.vars[y]
	int c = sg_pick(g, 9)
	if (c >= 4):
		if (sg_allowed(g, y, sg_write) == 0):
			if ((g.risky == 0) || (sg_chance(g, 40) == 0)): return 0
			sg_hazard(g)
	if (c <= 1):
		int at = sg_pick(g, 4)
		sg_conflict(g, y, 0)
		int guarded = sg_guard(g, v, c"byte_string_length", at)
		sg_emit(g, f"acc = acc + byte_string_get({v.name}, {at})")
		g.indent = g.indent - guarded
		return 1
	if (c == 2):
		sg_conflict(g, y, 0)
		char* name = sg_name(g, c"z")
		sg_emit(g, f"ref byte[] {name} = byte_string_view({v.name})")
		int z = sg_add(g, name, sg_bslice)
		g.vars[z].size = v.size
		g.vars[z].parents.push(y)
		sg_feature(g, sgf_byte_view)
		return 1
	if (c == 3):
		int z = sg_choose(g, sg_bslice, sg_read)
		if (z < 0): return 0
		sg_conflict(g, z, 0)
		sg_emit(g, f"acc = acc + fz_byte_sum({g.vars[z].name}) + {g.vars[z].name}.length")
		return 1
	if (c == 4):
		# Appending a string's own view to it has to be rejected: the
		# view is retired first unless the program is risky.
		int z = sg_choose(g, sg_bslice, sg_read)
		if (z < 0): return 0
		char* source = g.vars[z].name
		sg_conflict(g, y, 1)
		if (g.vars[z].dead && (g.risky == 0)): return 0
		sg_emit(g, f"byte_string_append({v.name}, {source})")
		return 1
	sg_conflict(g, y, 1)
	if (c <= 6):
		sg_emit(g, f"byte_string_push({v.name}, {sg_pick(g, 256)})")
		sg_grow(g, v)
		return 1
	if (c == 7):
		int guarded = sg_guard(g, v, c"byte_string_length", 0)
		sg_emit(g, f"acc = acc + byte_string_pop({v.name})")
		g.indent = g.indent - guarded
		sg_shrink(g, v, guarded)
		return 1
	if (sg_chance(g, 50)):
		int at = sg_pick(g, 3)
		int guarded = sg_guard(g, v, c"byte_string_length", at)
		sg_emit(g, f"byte_string_set({v.name}, {at}, {sg_pick(g, 256)})")
		g.indent = g.indent - guarded
		return 1
	sg_emit(g, f"byte_string_clear({v.name})")
	sg_shrink(g, v, 1)
	return 1


int sg_stmt_owned_buffer(sg_gen* g):
	int b = sg_choose(g, sg_obuf, sg_read)
	if ((b < 0) || sg_chance(g, 12)):
		char* name = sg_name(g, c"k")
		sg_emit(g, f"own WOwnedIntBuffer* {name} = owned_int_buffer_new()")
		int added = sg_add(g, name, sg_obuf)
		int pushes = sg_pick(g, 3)
		for i in range(pushes): sg_emit(g, f"owned_int_buffer_push({name}, fz_box({sg_scalar(g)}))")
		g.vars[added].size = pushes
		sg_feature(g, sgf_owned_buffer)
		return 1
	sg_var* v = g.vars[b]
	int c = sg_pick(g, 8)
	if (c >= 3):
		if (sg_allowed(g, b, sg_write) == 0):
			if ((g.risky == 0) || (sg_chance(g, 40) == 0)): return 0
			sg_hazard(g)
	if (c <= 1):
		int at = sg_pick(g, 3)
		sg_conflict(g, b, 0)
		int guarded = sg_guard(g, v, c"owned_int_buffer_length", at)
		char* name = sg_name(g, c"r")
		sg_emit(g, f"ref int* {name} = owned_int_buffer_get({v.name}, {at})")
		sg_emit(g, f"acc = acc + *{name}")
		if (guarded): g.indent = g.indent - 1
		else:
			int r = sg_add(g, name, sg_ref)
			g.vars[r].parents.push(b)
		sg_feature(g, sgf_owned_buffer_ref)
		return 1
	if (c == 2):
		sg_conflict(g, b, 0)
		sg_emit(g, f"acc = acc + owned_int_buffer_length({v.name})")
		return 1
	sg_conflict(g, b, 1)
	if (c <= 4):
		sg_emit(g, f"owned_int_buffer_push({v.name}, {sg_owner_argument(g)})")
		sg_grow(g, v)
		return 1
	if (c == 5):
		int at = sg_pick(g, 3)
		int guarded = sg_guard(g, v, c"owned_int_buffer_length", at)
		sg_emit(g, f"owned_int_buffer_set({v.name}, {at}, fz_box({sg_scalar(g)}))")
		g.indent = g.indent - guarded
		return 1
	if (c == 6):
		int guarded = sg_guard(g, v, c"owned_int_buffer_length", 0)
		char* name = sg_name(g, c"p")
		sg_emit(g, f"own int* {name} = owned_int_buffer_pop({v.name})")
		sg_emit(g, f"acc = acc + *{name}")
		if (guarded): g.indent = g.indent - 1
		else: sg_add(g, name, sg_own)
		sg_shrink(g, v, guarded)
		return 1
	sg_emit(g, f"owned_int_buffer_clear({v.name})")
	sg_shrink(g, v, 1)
	return 1


int sg_stmt_generic_buffer(sg_gen* g):
	int b = sg_choose(g, sg_gbuf, sg_read)
	if ((b < 0) || sg_chance(g, 12)):
		char* name = sg_name(g, c"g")
		sg_emit(g, f"own WBuffer[int]* {name} = buffer_new[int]()")
		int added = sg_add(g, name, sg_gbuf)
		int pushes = sg_pick(g, 4)
		for i in range(pushes): sg_emit(g, f"buffer_push[int]({name}, {sg_scalar(g)})")
		g.vars[added].size = pushes
		sg_feature(g, sgf_generic_buffer)
		return 1
	sg_var* v = g.vars[b]
	int c = sg_pick(g, 8)
	if (c >= 3):
		if (sg_allowed(g, b, sg_write) == 0):
			if ((g.risky == 0) || (sg_chance(g, 40) == 0)): return 0
			sg_hazard(g)
	if (c == 0):
		int at = sg_pick(g, 4)
		sg_conflict(g, b, 0)
		int guarded = sg_guard(g, v, c"buffer_length[int]", at)
		sg_emit(g, f"acc = acc + buffer_get[int]({v.name}, {at})")
		g.indent = g.indent - guarded
		return 1
	if (c == 1):
		sg_conflict(g, b, 0)
		sg_emit(g, f"acc = acc + buffer_length[int]({v.name})")
		return 1
	if (c == 2):
		sg_conflict(g, b, 0)
		char* name = sg_name(g, c"s")
		sg_emit(g, f"ref int[] {name} = buffer_view[int]({v.name})")
		int s = sg_add(g, name, sg_slice)
		g.vars[s].size = v.size
		g.vars[s].parents.push(b)
		sg_feature(g, sgf_buffer_view)
		return 1
	char* e = sg_scalar(g)
	sg_conflict(g, b, 1)
	if (c <= 4):
		sg_emit(g, f"buffer_push[int]({v.name}, {e})")
		sg_grow(g, v)
		return 1
	if (c == 5):
		char* name = sg_name(g, c"t")
		sg_emit(g, f"refmut int[] {name} = buffer_view_mut[int]({v.name})")
		int t = sg_add(g, name, sg_mslice)
		g.vars[t].size = v.size
		g.vars[t].parents.push(b)
		sg_feature(g, sgf_generic_view_mut)
		return 1
	if (c == 6):
		int guarded = sg_guard(g, v, c"buffer_length[int]", 0)
		sg_emit(g, f"acc = acc + buffer_pop[int]({v.name})")
		g.indent = g.indent - guarded
		sg_shrink(g, v, guarded)
		return 1
	if (sg_chance(g, 50)):
		int at = sg_pick(g, 3)
		int guarded = sg_guard(g, v, c"buffer_length[int]", at)
		sg_emit(g, f"buffer_set[int]({v.name}, {at}, {e})")
		g.indent = g.indent - guarded
		return 1
	sg_emit(g, f"buffer_clear[int]({v.name})")
	sg_shrink(g, v, 1)
	return 1


int sg_stmt_map(sg_gen* g):
	int m = sg_choose(g, sg_map, sg_read)
	if ((m < 0) || sg_chance(g, 12)):
		char* name = sg_name(g, c"d")
		sg_emit(g, f"own WMap[int, int]* {name} = map_new[int, int]()")
		sg_add(g, name, sg_map)
		int sets = sg_pick(g, 3)
		for i in range(sets): sg_emit(g, f"map_set[int, int]({name}, {sg_pick(g, 6)}, {sg_scalar(g)})")
		sg_feature(g, sgf_map)
		return 1
	sg_var* v = g.vars[m]
	int c = sg_pick(g, 7)
	if (c >= 3):
		if (sg_allowed(g, m, sg_write) == 0):
			if ((g.risky == 0) || (sg_chance(g, 40) == 0)): return 0
			sg_hazard(g)
	if (c == 0):
		sg_conflict(g, m, 0)
		sg_emit(g, f"acc = acc + map_get_or[int, int]({v.name}, {sg_pick(g, 6)}, {sg_scalar(g)}) + map_length[int, int]({v.name})")
		return 1
	if (c == 1):
		sg_conflict(g, m, 0)
		sg_emit(g, f"acc = acc + map_contains[int, int]({v.name}, {sg_pick(g, 6)})")
		return 1
	if (c == 2):
		sg_conflict(g, m, 0)
		char* name = sg_name(g, c"o")
		sg_emit(g, f"optref int* {name} = map_find[int, int]({v.name}, {sg_pick(g, 6)})")
		int o = sg_add(g, name, sg_optref)
		g.vars[o].parents.push(m)
		sg_feature(g, sgf_map_find)
		return 1
	char* e = sg_scalar(g)
	sg_conflict(g, m, 1)
	if (c <= 4):
		sg_emit(g, f"map_set[int, int]({v.name}, {sg_pick(g, 6)}, {e})")
		return 1
	if (c == 5):
		sg_emit(g, f"acc = acc + map_remove[int, int]({v.name}, {sg_pick(g, 6)})")
		return 1
	sg_emit(g, f"map_clear[int, int]({v.name})")
	return 1


char* sg_field(sg_gen* g):
	if (sg_chance(g, 50)): return c"first"
	return c"second"


int sg_stmt_pair(sg_gen* g):
	int q = sg_choose(g, sg_pair, sg_read)
	if ((q < 0) || sg_chance(g, 12)):
		char* name = sg_name(g, c"q")
		if (sg_chance(g, 30)): sg_emit(g, f"own FzPair* {name} = fz_pair({sg_scalar(g)}, {sg_scalar(g)})")
		else:
			char* first = sg_owner_argument(g)
			char* second = sg_owner_argument(g)
			sg_emit(g, f"own FzPair* {name} = new FzPair({first}, {second}, {sg_literal(g)})")
		sg_add(g, name, sg_pair)
		sg_feature(g, sgf_record_owned)
		return 1
	sg_var* v = g.vars[q]
	int c = sg_pick(g, 8)
	if ((c >= 3) && (v.access == 2)): c = sg_pick(g, 3)
	if ((c >= 5) && (v.access != 0)): c = 3 + sg_pick(g, 2)
	if (c >= 3):
		if (sg_allowed(g, q, sg_write) == 0):
			if ((g.risky == 0) || (sg_chance(g, 40) == 0)): return 0
			sg_hazard(g)
	if (c == 0):
		sg_conflict(g, q, 0)
		char* name = sg_name(g, c"r")
		sg_emit(g, f"ref int* {name} = {v.name}.{sg_field(g)}")
		int r = sg_add(g, name, sg_ref)
		g.vars[r].parents.push(q)
		sg_feature(g, sgf_field_borrow)
		sg_emit(g, f"acc = acc + *{name}")
		return 1
	if (c == 1):
		sg_conflict(g, q, 0)
		sg_emit(g, f"acc = acc + {v.name}.tag")
		return 1
	if (c == 2):
		sg_conflict(g, q, 0)
		char* name = sg_name(g, c"r")
		sg_emit(g, f"ref int* {name} = fz_first({v.name})")
		int r = sg_add(g, name, sg_ref)
		g.vars[r].parents.push(q)
		sg_feature(g, sgf_named_lifetime)
		sg_emit(g, f"acc = acc + *{name}")
		return 1
	char* e = sg_scalar(g)
	sg_conflict(g, q, 1)
	if (c == 3):
		char* name = sg_name(g, c"m")
		sg_emit(g, f"refmut int* {name} = {v.name}.{sg_field(g)}")
		int m = sg_add(g, name, sg_refmut)
		g.vars[m].parents.push(q)
		sg_feature(g, sgf_field_borrow)
		sg_emit(g, f"*{name} = {e}")
		return 1
	if (c == 4):
		sg_emit(g, f"{v.name}.tag = {e}")
		return 1
	if (c == 5):
		sg_emit(g, f"{v.name}.{sg_field(g)} = fz_box({e})")
		sg_feature(g, sgf_field_replace)
		return 1
	# Partial move. The record stays usable when the field is put back;
	# otherwise the generator leaves it alone until its scope drops it.
	char* field = sg_field(g)
	char* name = sg_name(g, c"p")
	sg_emit(g, f"own int* {name} = {v.name}.{field}")
	int moved = sg_add(g, name, sg_own)
	sg_feature(g, sgf_partial_move)
	int restore = sg_pick(g, 3)
	if ((restore == 0) && (v.loops < g.loops) && (g.risky == 0)): restore = 1
	if (restore == 1):
		sg_emit(g, f"{v.name}.{field} = fz_box({e})")
		return 1
	if (restore == 2):
		sg_emit(g, f"acc = acc + *{name}")
		sg_emit(g, f"{v.name}.{field} = {name}")
		g.vars[moved].state = 1
		return 1
	if (v.loops < g.loops): sg_hazard(g)
	v.state = 3
	return 1


int sg_stmt_holder(sg_gen* g):
	int h = sg_choose(g, sg_holder, sg_read)
	if ((h < 0) || sg_chance(g, 15)):
		char* name = sg_name(g, c"h")
		sg_emit(g, f"own FzHolder* {name} = new FzHolder(int_buffer_new(), {sg_owner_argument(g)}, {sg_literal(g)})")
		sg_add(g, name, sg_holder)
		sg_feature(g, sgf_record_buffer_field)
		return 1
	sg_var* v = g.vars[h]
	int c = sg_pick(g, 7)
	if (c >= 3):
		if (sg_allowed(g, h, sg_write) == 0):
			if ((g.risky == 0) || (sg_chance(g, 40) == 0)): return 0
			sg_hazard(g)
	if (c == 0):
		sg_conflict(g, h, 0)
		sg_emit(g, f"acc = acc + int_buffer_length({v.name}.items) + {v.name}.tag")
		return 1
	if (c == 1):
		sg_conflict(g, h, 0)
		sg_emit(g, f"if int_buffer_length({v.name}.items) > 0:")
		g.indent = g.indent + 1
		sg_emit(g, f"acc = acc + int_buffer_get({v.name}.items, 0)")
		g.indent = g.indent - 1
		return 1
	if (c == 2):
		sg_conflict(g, h, 0)
		char* name = sg_name(g, c"s")
		sg_emit(g, f"ref int[] {name} = int_buffer_view({v.name}.items)")
		int s = sg_add(g, name, sg_slice)
		g.vars[s].parents.push(h)
		sg_feature(g, sgf_buffer_view)
		return 1
	char* e = sg_scalar(g)
	sg_conflict(g, h, 1)
	if (c <= 4):
		sg_emit(g, f"int_buffer_push({v.name}.items, {e})")
		return 1
	if (c == 5):
		sg_emit(g, f"{v.name}.items = int_buffer_new()")
		sg_feature(g, sgf_field_replace)
		return 1
	sg_emit(g, f"{v.name}.count = fz_box({e})")
	sg_feature(g, sgf_field_replace)
	return 1


int sg_stmt_optbox(sg_gen* g):
	int x = sg_choose(g, sg_optbox, sg_write)
	if ((x < 0) || sg_chance(g, 20)):
		char* name = sg_name(g, c"x")
		if (sg_chance(g, 50)): sg_emit(g, f"own FzOptBox* {name} = new FzOptBox(0, {sg_literal(g)})")
		else: sg_emit(g, f"own FzOptBox* {name} = new FzOptBox(fz_maybe_box({sg_scalar(g)}, {sg_scalar(g)}), {sg_literal(g)})")
		sg_add(g, name, sg_optbox)
		sg_feature(g, sgf_record_optional_field)
		return 1
	sg_var* v = g.vars[x]
	char* e = sg_scalar(g)
	sg_conflict(g, x, 1)
	int c = sg_pick(g, 4)
	if (c == 0):
		sg_emit(g, f"{v.name}.child = fz_maybe_box({e}, {sg_scalar(g)})")
		return 1
	if (c == 1):
		sg_emit(g, f"{v.name}.child = 0")
		return 1
	if (c == 2):
		sg_emit(g, f"acc = acc + {v.name}.tag")
		return 1
	# Extract the child, test it, and give the field a value again.
	char* name = sg_name(g, c"u")
	sg_emit(g, f"optown int* {name} = {v.name}.child")
	sg_emit(g, f"{v.name}.child = 0")
	sg_emit(g, f"if ({name}):")
	g.indent = g.indent + 1
	sg_emit(g, f"acc = acc + *{name}")
	g.indent = g.indent - 1
	sg_add(g, name, sg_optown)
	sg_feature(g, sgf_optown)
	return 1


int sg_stmt_view(sg_gen* g):
	int w = sg_choose(g, sg_view, sg_read)
	if ((w < 0) || sg_chance(g, 30)):
		int p = sg_choose2(g, sg_own, sg_ref, sg_read)
		if (p < 0): return 0
		sg_conflict(g, p, 0)
		char* name = sg_name(g, c"w")
		if (sg_chance(g, 50)): sg_emit(g, f"ref FzView {name} = FzView({g.vars[p].name}, {sg_literal(g)})")
		else: sg_emit(g, f"ref FzView {name} = fz_view({g.vars[p].name}, {sg_scalar(g)})")
		int added = sg_add(g, name, sg_view)
		g.vars[added].parents.push(p)
		sg_feature(g, sgf_record_borrowed)
		return 1
	sg_var* v = g.vars[w]
	sg_conflict(g, w, 0)
	int c = sg_pick(g, 3)
	if (c == 0):
		sg_emit(g, f"acc = acc + {v.name}.tag")
		return 1
	char* name = sg_name(g, c"r")
	if (c == 1): sg_emit(g, f"ref int* {name} = {v.name}.value")
	else: sg_emit(g, f"ref int* {name} = fz_view_value({v.name})")
	int r = sg_add(g, name, sg_ref)
	g.vars[r].parents.push(w)
	sg_emit(g, f"acc = acc + *{name}")
	return 1


# The early exit that fits the function's result type.
char* sg_early_exit(sg_gen* g):
	if (g.shape == 5): return c"return fz_box(acc)"
	if (g.shape == 6): return c"return a"
	if (g.shape == 10): return c"return 0"
	if (g.shape == 11): return c"return xs"
	# The entry's status is the fuzzer's verdict, so it only returns 0.
	if (g.shape == sg_shape_main): return c"return 0"
	return c"return acc"


list[int] sg_snapshot(sg_gen* g):
	list[int] saved = new list[int]
	for sg_var* v in g.vars:
		saved.push(v.state)
		saved.push(v.dead)
		saved.push(v.size)
		saved.push(v.present)
	return saved


void sg_restore(sg_gen* g, list[int] saved):
	for i in range(saved.length / 4):
		sg_var* v = g.vars[i]
		v.state = saved[i * 4]
		v.dead = saved[i * 4 + 1]
		v.size = saved[i * 4 + 2]
		v.present = saved[i * 4 + 3]


int sg_join_state(int a, int b):
	if (a == b): return a
	if ((a == 3) || (b == 3)): return 3
	return 2


# The bindings as they are after either of two paths.
void sg_join(sg_gen* g, list[int] other):
	for i in range(other.length / 4):
		sg_var* v = g.vars[i]
		v.state = sg_join_state(v.state, other[i * 4])
		if (other[i * 4 + 1]): v.dead = 1
		if (other[i * 4 + 2] < v.size): v.size = other[i * 4 + 2]
		if (other[i * 4 + 3] == 0): v.present = 0


void sg_statement(sg_gen* g);


# Statements in a nested block. Bindings declared inside end with it; a
# borrow that outlives a binding it came from is retired, unless the
# program is risky and keeps it.
void sg_block(sg_gen* g, int statements):
	int scope = g.vars.length
	g.depth = g.depth + 1
	g.indent = g.indent + 1
	g.stopped = 0
	int i = 0
	while ((i < statements) && (g.stopped == 0) && (g.budget > 0)):
		sg_statement(g)
		i = i + 1
	if (i == 0): sg_emit(g, f"acc = acc + {sg_literal(g)}")
	g.indent = g.indent - 1
	g.depth = g.depth - 1
	for j in range(scope):
		sg_var* v = g.vars[j]
		int dangling = 0
		for int parent in v.parents:
			if (parent >= scope): dangling = 1
		if (dangling == 0): continue
		list[int] kept = new list[int]
		for int parent in v.parents:
			if (parent < scope): kept.push(parent)
		v.parents = kept
		if (v.dead == 0):
			if (g.risky && sg_chance(g, 60)): sg_hazard(g)
			else: v.dead = 1
	while (g.vars.length > scope): g.vars.pop()


int sg_stmt_if(sg_gen* g):
	if (g.depth >= 3): return 0
	list[int] before = sg_snapshot(g)
	sg_emit(g, f"if {sg_condition(g)}:")
	sg_block(g, 1 + sg_pick(g, 4))
	int then_stopped = g.stopped
	sg_feature(g, sgf_if_else)
	if (sg_chance(g, 45)):
		list[int] after_then = sg_snapshot(g)
		sg_restore(g, before)
		sg_emit(g, c"else:")
		sg_block(g, 1 + sg_pick(g, 3))
		int else_stopped = g.stopped
		if (then_stopped && else_stopped):
			g.stopped = 1
			return 1
		if (else_stopped): sg_restore(g, after_then)
		else if (then_stopped == 0): sg_join(g, after_then)
		g.stopped = 0
		return 1
	if (then_stopped): sg_restore(g, before)
	else: sg_join(g, before)
	g.stopped = 0
	return 1


# A loop body starts with no optional proven present: the previous
# iteration may have cleared it.
void sg_enter_loop(sg_gen* g, int trips):
	g.loops = g.loops + 1
	g.mult = g.mult * trips
	for sg_var* v in g.vars: v.present = 0


int sg_stmt_for(sg_gen* g):
	if ((g.depth >= 3) || (g.loops >= 2)): return 0
	int trips = 1 + sg_pick(g, 4)
	list[int] before = sg_snapshot(g)
	char* index = sg_name(g, c"i")
	sg_emit(g, f"for {index} in range({trips}):")
	int saved_mult = g.mult
	sg_enter_loop(g, trips)
	int added = sg_add(g, index, sg_int)
	g.vars[added].fixed = 1
	g.vars[added].depth = g.depth + 1
	sg_block(g, 1 + sg_pick(g, 4))
	g.vars.pop()
	g.loops = g.loops - 1
	g.mult = saved_mult
	sg_join(g, before)
	g.stopped = 0
	sg_feature(g, sgf_for_range)
	return 1


int sg_stmt_while(sg_gen* g):
	if ((g.depth >= 3) || (g.loops >= 2)): return 0
	int trips = 1 + sg_pick(g, 4)
	char* counter = sg_name(g, c"c")
	sg_emit(g, f"int {counter} = {trips}")
	int added = sg_add(g, counter, sg_int)
	g.vars[added].fixed = 1
	list[int] before = sg_snapshot(g)
	sg_emit(g, f"while {counter} > 0:")
	g.indent = g.indent + 1
	sg_emit(g, f"{counter} = {counter} - 1")
	g.indent = g.indent - 1
	int saved_mult = g.mult
	sg_enter_loop(g, trips)
	sg_block(g, 1 + sg_pick(g, 4))
	g.loops = g.loops - 1
	g.mult = saved_mult
	sg_join(g, before)
	g.stopped = 0
	sg_feature(g, sgf_while)
	return 1


int sg_stmt_jump(sg_gen* g):
	if (g.depth == 0): return 0
	int c = sg_pick(g, 3)
	if ((c < 2) && (g.loops > 0)):
		if (c == 0): sg_emit(g, f"if {sg_condition(g)}: break")
		else: sg_emit(g, f"if {sg_condition(g)}: continue")
		sg_feature(g, sgf_break_continue)
		return 1
	sg_emit(g, f"if {sg_condition(g)}: {sg_early_exit(g)}")
	sg_feature(g, sgf_early_return)
	return 1


# Ends the current block for good. Only as a block's last statement.
int sg_stmt_stop(sg_gen* g):
	if (g.depth == 0): return 0
	if ((g.loops > 0) && sg_chance(g, 50)):
		if (sg_chance(g, 50)): sg_emit(g, c"break")
		else: sg_emit(g, c"continue")
		sg_feature(g, sgf_break_continue)
	else:
		sg_emit(g, sg_early_exit(g))
		sg_feature(g, sgf_early_return)
	g.stopped = 1
	return 1


# An argument for a slice parameter: a slice, or an array (which the
# call borrows whole). Creates an array when the function has neither.
int sg_slice_argument(sg_gen* g, int need):
	int s = -1
	if (need == sg_read): s = sg_choose2(g, sg_slice, sg_arr, sg_read)
	else: s = sg_choose2(g, sg_mslice, sg_arr, sg_write)
	if (s >= 0): return s
	char* name = sg_name(g, c"a")
	int size = 1 + sg_pick(g, 6)
	sg_emit(g, f"int[{size}] {name}")
	int added = sg_add(g, name, sg_arr)
	g.vars[added].size = size
	sg_feature(g, sgf_array)
	return added


int sg_owner_for_borrow(sg_gen* g, int need):
	int p = sg_choose(g, sg_own, need)
	if (p >= 0): return p
	char* name = sg_name(g, c"p")
	sg_emit(g, f"own int* {name} = fz_box({sg_scalar(g)})")
	sg_feature(g, sgf_owner_new)
	return sg_add(g, name, sg_own)


int sg_is_ancestor(sg_gen* g, int ancestor, int index):
	if (ancestor == index): return 1
	for int parent in g.vars[index].parents:
		if (sg_is_ancestor(g, ancestor, parent)): return 1
	return 0


int sg_stmt_call(sg_gen* g):
	if (g.fns.length == 0): return 0
	sg_fn* f = g.fns[sg_pick(g, g.fns.length)]
	if (g.cost + f.cost * g.mult > 60000): return 0
	int shape = f.shape
	char* n = sg_scalar(g)
	if (shape == 0): sg_emit(g, f"acc = acc + {f.name}({n})")
	else if (shape == 1): sg_emit(g, f"acc = acc + {f.name}({n}, {sg_owner_argument(g)})")
	else if (shape == 2):
		int a = sg_choose2(g, sg_own, sg_ref, sg_read)
		if (a < 0): a = sg_owner_for_borrow(g, sg_read)
		int b = sg_owner_for_borrow(g, sg_write)
		# The exclusive argument must not alias the shared one.
		if (sg_is_ancestor(g, b, a)):
			if (g.risky && sg_chance(g, 50)): sg_hazard(g)
			else:
				char* name = sg_name(g, c"p")
				sg_emit(g, f"own int* {name} = fz_box({sg_scalar(g)})")
				b = sg_add(g, name, sg_own)
		sg_conflict(g, a, 0)
		sg_conflict(g, b, 1)
		sg_emit(g, f"acc = acc + {f.name}({n}, {g.vars[a].name}, {g.vars[b].name})")
	else if (shape == 3):
		int s = sg_slice_argument(g, sg_read)
		sg_conflict(g, s, 0)
		sg_emit(g, f"acc = acc + {f.name}({n}, {g.vars[s].name})")
	else if (shape == 4):
		int t = sg_slice_argument(g, sg_write)
		sg_conflict(g, t, 1)
		sg_emit(g, f"acc = acc + {f.name}({n}, {g.vars[t].name})")
	else if (shape == 5):
		char* argument = sg_owner_argument(g)
		char* name = sg_name(g, c"p")
		sg_emit(g, f"own int* {name} = {f.name}({n}, {argument})")
		sg_emit(g, f"acc = acc + *{name}")
		sg_add(g, name, sg_own)
	else if (shape == 6):
		int a = sg_choose2(g, sg_own, sg_ref, sg_read)
		if (a < 0): a = sg_owner_for_borrow(g, sg_read)
		int b = sg_choose2(g, sg_own, sg_ref, sg_read)
		if (b < 0): b = a
		sg_conflict(g, a, 0)
		sg_conflict(g, b, 0)
		char* name = sg_name(g, c"r")
		sg_emit(g, f"ref int* {name} = {f.name}({g.vars[a].name}, {g.vars[b].name}, {n})")
		int r = sg_add(g, name, sg_ref)
		g.vars[r].parents.push(a)
		if (b != a): g.vars[r].parents.push(b)
		sg_emit(g, f"acc = acc + *{name}")
	else if ((shape == 7) || (shape == 14)):
		int need = sg_write
		if (shape == 14): need = sg_read
		int b = sg_choose(g, sg_ibuf, need)
		if (b < 0):
			char* name = sg_name(g, c"b")
			sg_emit(g, f"own WIntBuffer* {name} = int_buffer_new()")
			b = sg_add(g, name, sg_ibuf)
			sg_feature(g, sgf_int_buffer)
		sg_conflict(g, b, shape == 7)
		sg_emit(g, f"acc = acc + {f.name}({n}, {g.vars[b].name})")
		if (shape == 7): g.vars[b].size = 0
	else if ((shape == 8) || (shape == 9) || (shape == 12)):
		int need = sg_read
		if (shape == 9): need = sg_move
		if (shape == 12): need = sg_write
		int q = sg_choose(g, sg_pair, need)
		if (q < 0):
			char* name = sg_name(g, c"q")
			sg_emit(g, f"own FzPair* {name} = fz_pair({sg_scalar(g)}, {sg_scalar(g)})")
			q = sg_add(g, name, sg_pair)
			sg_feature(g, sgf_record_owned)
		sg_conflict(g, q, shape != 8)
		sg_emit(g, f"acc = acc + {f.name}({n}, {g.vars[q].name})")
		if (shape == 9): g.vars[q].state = 1
	else if (shape == 10):
		char* argument = sg_owner_argument(g)
		char* name = sg_name(g, c"u")
		sg_emit(g, f"optown int* {name} = {f.name}({n}, {argument})")
		sg_emit(g, f"if ({name}):")
		g.indent = g.indent + 1
		sg_emit(g, f"acc = acc + *{name}")
		g.indent = g.indent - 1
		sg_add(g, name, sg_optown)
		sg_feature(g, sgf_optown)
	else if (shape == 11):
		int s = sg_slice_argument(g, sg_read)
		sg_conflict(g, s, 0)
		char* name = sg_name(g, c"s")
		sg_emit(g, f"ref int[] {name} = {f.name}({g.vars[s].name}, {n})")
		int result = sg_add(g, name, sg_slice)
		g.vars[result].parents.push(s)
		sg_emit(g, f"acc = acc + {name}.length")
	else:
		int k = sg_choose(g, sg_obuf, sg_move)
		if (k >= 0):
			sg_conflict(g, k, 1)
			g.vars[k].state = 1
			sg_emit(g, f"acc = acc + {f.name}({n}, {g.vars[k].name})")
		else: sg_emit(g, f"acc = acc + {f.name}({n}, owned_int_buffer_new())")
	g.cost = g.cost + f.cost * g.mult
	sg_feature(g, sgf_call_generated)
	return 1


int sg_dispatch(sg_gen* g, int kind):
	if (kind < 6): return sg_stmt_int(g)
	if (kind < 11): return sg_stmt_owner_new(g)
	if (kind < 14): return sg_stmt_owner_move(g)
	if (kind < 17): return sg_stmt_owner_consume(g)
	if (kind < 19): return sg_stmt_owner_reassign(g)
	if (kind < 21): return sg_stmt_owner_write(g)
	if (kind < 26): return sg_stmt_borrow_shared(g)
	if (kind < 30): return sg_stmt_borrow_mut(g)
	if (kind < 32): return sg_stmt_use_refmut(g)
	if (kind < 34): return sg_stmt_bump(g)
	if (kind < 36): return sg_stmt_pick(g)
	if (kind < 40): return sg_stmt_optref(g)
	if (kind < 44): return sg_stmt_optown(g)
	if (kind < 47): return sg_stmt_array(g)
	if (kind < 52): return sg_stmt_slice(g)
	if (kind < 55): return sg_stmt_mslice(g)
	if (kind < 61): return sg_stmt_int_buffer(g)
	if (kind < 65): return sg_stmt_bytes(g)
	if (kind < 70): return sg_stmt_owned_buffer(g)
	if (kind < 74): return sg_stmt_generic_buffer(g)
	if (kind < 78): return sg_stmt_map(g)
	if (kind < 84): return sg_stmt_pair(g)
	if (kind < 87): return sg_stmt_holder(g)
	if (kind < 90): return sg_stmt_optbox(g)
	if (kind < 93): return sg_stmt_view(g)
	if (kind < 99): return sg_stmt_if(g)
	if (kind < 103): return sg_stmt_for(g)
	if (kind < 106): return sg_stmt_while(g)
	if (kind < 110): return sg_stmt_jump(g)
	if (kind < 111): return sg_stmt_stop(g)
	return sg_stmt_call(g)


# Reads the borrow that the statement just emitted should have retired.
void sg_stale_use(sg_gen* g):
	int index = g.stale
	g.stale = -1
	if ((index < 0) || (sg_chance(g, 75) == 0)): return
	sg_var* v = g.vars[index]
	if (v.kind == sg_ref): sg_emit(g, f"acc = acc + *{v.name}")
	else if (v.kind == sg_refmut): sg_emit(g, f"*{v.name} = acc")
	else if (v.kind == sg_optref):
		sg_emit(g, f"if {v.name}:")
		g.indent = g.indent + 1
		sg_emit(g, f"acc = acc + *{v.name}")
		g.indent = g.indent - 1
	else if ((v.kind == sg_slice) || (v.kind == sg_mslice) || (v.kind == sg_bslice)):
		sg_emit(g, f"if {v.name}.length > 0:")
		g.indent = g.indent + 1
		sg_emit(g, f"acc = acc + {v.name}[0]")
		g.indent = g.indent - 1
	else if (v.kind == sg_view):
		# A dereference needs a named pointer.
		char* inner = sg_name(g, c"r")
		sg_emit(g, f"ref int* {inner} = fz_view_value({v.name})")
		sg_emit(g, f"acc = acc + *{inner}")


void sg_statement(sg_gen* g):
	g.budget = g.budget - 1
	int done = 0
	for attempt in range(8):
		if (done == 0): done = sg_dispatch(g, sg_pick(g, 118))
	if (done == 0): sg_emit(g, f"acc = acc + {sg_expr(g, 2)}")
	sg_stale_use(g)


int sg_param(sg_gen* g, char* name, int kind, int access):
	int added = sg_add(g, name, kind)
	g.vars[added].access = access
	return added


void sg_function(sg_gen* g, int index):
	sg_fn* f = new sg_fn()
	f.name = f"{g.prefix}f{index}"
	f.shape = sg_pick(g, 15)
	g.shape = f.shape
	g.vars = new list[sg_var*]
	g.depth = 0
	g.loops = 0
	g.mult = 1
	g.cost = 0
	g.indent = 0
	g.stopped = 0
	g.budget = 6 + sg_pick(g, 14)
	int shape = f.shape
	if (shape == 0): sg_emit(g, f"int {f.name}(int n):")
	else if (shape == 1): sg_emit(g, f"int {f.name}(int n, own int* a):")
	else if (shape == 2): sg_emit(g, f"int {f.name}(int n, ref int* a, refmut int* b):")
	else if (shape == 3): sg_emit(g, f"int {f.name}(int n, ref int[] xs):")
	else if (shape == 4): sg_emit(g, f"int {f.name}(int n, refmut int[] xs):")
	else if (shape == 5): sg_emit(g, f"own int* {f.name}(int n, own int* a):")
	else if (shape == 6): sg_emit(g, f"ref[k] int* {f.name}(ref[k] int* a, ref[k] int* b, int n):")
	else if (shape == 7): sg_emit(g, f"int {f.name}(int n, refmut WIntBuffer* items):")
	else if (shape == 8): sg_emit(g, f"int {f.name}(int n, ref FzPair* pair):")
	else if (shape == 9): sg_emit(g, f"int {f.name}(int n, own FzPair* pair):")
	else if (shape == 10): sg_emit(g, f"optown int* {f.name}(int n, own int* a):")
	else if (shape == 11): sg_emit(g, f"ref[k] int[] {f.name}(ref[k] int[] xs, int n):")
	else if (shape == 12): sg_emit(g, f"int {f.name}(int n, refmut FzPair* pair):")
	else if (shape == 13): sg_emit(g, f"int {f.name}(int n, own WOwnedIntBuffer* owned):")
	else: sg_emit(g, f"int {f.name}(int n, ref WIntBuffer* items):")
	g.indent = 1
	int n = sg_add(g, c"n", sg_int)
	g.vars[n].fixed = 1
	sg_emit(g, c"int acc = n")
	int acc = sg_add(g, c"acc", sg_int)
	g.vars[acc].fixed = 1
	if ((shape == 1) || (shape == 5) || (shape == 10)):
		sg_param(g, c"a", sg_own, 0)
		sg_feature(g, sgf_own_param)
	if (shape == 2):
		sg_param(g, c"a", sg_ref, 2)
		sg_param(g, c"b", sg_refmut, 1)
		sg_feature(g, sgf_ref_params)
	if (shape == 6):
		sg_param(g, c"a", sg_ref, 2)
		sg_param(g, c"b", sg_ref, 2)
		sg_feature(g, sgf_ref_params)
	if ((shape == 3) || (shape == 11)):
		sg_param(g, c"xs", sg_slice, 2)
		sg_feature(g, sgf_slice_param)
	if (shape == 4):
		sg_param(g, c"xs", sg_mslice, 1)
		sg_feature(g, sgf_slice_param)
	if (shape == 7): sg_param(g, c"items", sg_ibuf, 1)
	if (shape == 14): sg_param(g, c"items", sg_ibuf, 2)
	if (shape == 13): sg_param(g, c"owned", sg_obuf, 0)
	if ((shape == 7) || (shape == 14) || (shape == 13)): sg_feature(g, sgf_container_param)
	if (shape == 8): sg_param(g, c"pair", sg_pair, 2)
	if (shape == 9): sg_param(g, c"pair", sg_pair, 0)
	if (shape == 12): sg_param(g, c"pair", sg_pair, 1)
	if ((shape == 8) || (shape == 9) || (shape == 12)): sg_feature(g, sgf_record_param)
	while (g.budget > 0): sg_statement(g)
	if (shape == 5):
		int a = sg_choose(g, sg_own, sg_move_back)
		if ((a >= 0) && sg_chance(g, 70)): sg_emit(g, f"return {g.vars[a].name}")
		else: sg_emit(g, c"return fz_box(acc)")
		sg_feature(g, sgf_own_result)
	else if (shape == 6):
		if (g.risky && sg_chance(g, 30)):
			# A borrow of a local must not leave the function.
			sg_hazard(g)
			sg_emit(g, c"own int* local = fz_box(acc)")
			sg_emit(g, c"ref int* escaping = local")
			sg_emit(g, c"return escaping")
		else:
			sg_emit(g, c"if (acc & 1) == 0: return a")
			sg_emit(g, c"return b")
		sg_feature(g, sgf_ref_result)
	else if (shape == 10):
		int a = sg_choose(g, sg_own, sg_move_back)
		int c = sg_pick(g, 4)
		if ((a >= 0) && (c <= 1)): sg_emit(g, f"return {g.vars[a].name}")
		else if (c == 2): sg_emit(g, c"return fz_maybe_box(acc, n & 1)")
		else: sg_emit(g, c"return 0")
		sg_feature(g, sgf_optown_result)
	else if (shape == 11):
		if (g.risky && sg_chance(g, 30)):
			sg_hazard(g)
			sg_emit(g, c"int[3] local")
			sg_emit(g, c"ref int[] escaping = local")
			sg_emit(g, c"return escaping")
		else:
			sg_emit(g, c"if xs.length > 1: return xs[1:]")
			sg_emit(g, c"return xs")
		sg_feature(g, sgf_slice_result)
	else: sg_emit(g, c"return acc")
	string_append(g.out, c"\n\n")
	f.cost = g.cost + 4
	g.fns.push(f)


char* sg_prelude():
	return c"import lib.safe\nimport lib.safe_buffer\nimport lib.safe_vector\nimport lib.safe_hash\n\n\nstruct FzPair:\n\town int* first\n\town int* second\n\tint tag\n\n\nstruct FzHolder:\n\town WIntBuffer* items\n\town int* count\n\tint tag\n\n\nstruct FzOptBox:\n\toptown int* child\n\tint tag\n\n\nstruct FzView:\n\tref[item] int* value\n\tint tag\n\n\nown int* fz_box(int value):\n\town int* p = new int\n\t*p = value\n\treturn p\n\n\nint fz_take(own int* p):\n\treturn *p\n\n\nint fz_read(ref int* p):\n\treturn *p\n\n\nvoid fz_bump(refmut int* p, int delta):\n\t*p = *p + delta\n\n\nref[a] int* fz_pick(ref[a] int* left, ref[a] int* right, int first):\n\tif first: return left\n\treturn right\n\n\noptref[a] int* fz_maybe(ref[a] int* p, int present):\n\tif present: return p\n\treturn 0\n\n\noptown int* fz_maybe_box(int value, int present):\n\tif present: return fz_box(value)\n\treturn 0\n\n\nint fz_sum(ref int[] values):\n\tint total = 0\n\tfor value in values:\n\t\ttotal = total + value\n\treturn total\n\n\nvoid fz_fill(refmut int[] values, int value):\n\tfor i in range(values.length):\n\t\tvalues[i] = value + i\n\n\nref[a] int[] fz_tail(ref[a] int[] values):\n\tif values.length == 0: return values\n\treturn values[1:]\n\n\nown FzPair* fz_pair(int a, int b):\n\treturn new FzPair(fz_box(a), fz_box(b), a + b)\n\n\nref[a] int* fz_first(ref[a] FzPair* pair):\n\treturn pair.first\n\n\nref[a] FzView fz_view(ref[a] int* value, int tag):\n\treturn FzView(value, tag)\n\n\nref[a] int* fz_view_value(ref[a] FzView view):\n\treturn view.value\n\n\nint fz_byte_sum(ref byte[] values):\n\tint total = 0\n\tfor value in values:\n\t\ttotal = total + value\n\treturn total\n\n\n"


# The entry function calls every generated function at least once and
# prints the running checksum after each call, so a run that stops early
# still shows how far it got. It returns 0.
void sg_main(sg_gen* g):
	g.shape = sg_shape_main
	g.vars = new list[sg_var*]
	g.depth = 0
	g.loops = 0
	g.mult = 1
	g.cost = 0
	g.indent = 0
	g.stopped = 0
	sg_emit(g, f"int {g.prefix}main():")
	g.indent = 1
	sg_emit(g, f"int n = {1 + sg_pick(g, 6)}")
	int n = sg_add(g, c"n", sg_int)
	g.vars[n].fixed = 1
	sg_emit(g, c"int acc = 0")
	int acc = sg_add(g, c"acc", sg_int)
	g.vars[acc].fixed = 1
	list[sg_fn*] all = g.fns
	for sg_fn* f in all:
		g.budget = 1 + sg_pick(g, 3)
		while (g.budget > 0): sg_statement(g)
		list[sg_fn*] one = new list[sg_fn*]
		one.push(f)
		g.fns = one
		sg_stmt_call(g)
		g.fns = all
		sg_emit(g, c"safe_println_int(acc)")
	sg_emit(g, c"return 0")


# Program 'case_id' of a seed. Its function names start with
# 'c<case_id>_', so several programs can share one compilation unit
# (tools/wsafefuzz.w compiles them in batches).
sg_program* sg_generate(int seed, int case_id):
	sg_gen* g = new sg_gen()
	g.r = wf_rng(seed, case_id)
	g.out = string_new()
	g.ids = 0
	g.hazards = 0
	g.stale = -1
	g.prefix = f"c{case_id}_"
	g.fns = new list[sg_fn*]
	g.feats = cast(char*, malloc(sg_feature_count()))
	for i in range(sg_feature_count()): g.feats[i] = 0
	g.risky = sg_chance(g, 35)
	int functions = 2 + sg_pick(g, 4)
	for i in range(functions): sg_function(g, i)
	sg_main(g)
	string_append(g.out, c"\n\n")
	if (g.hazards > 0): sg_feature(g, sgf_risky)
	sg_program* program = new sg_program()
	program.part = g.out.data
	program.entry = f"{g.prefix}main"
	program.lines = 0
	for i in range(g.out.length):
		if (g.out.data[i] == 10): program.lines = program.lines + 1
	program.features = g.feats
	program.risky = g.risky
	program.hazards = g.hazards
	prng_free(g.r)
	return program


# The program on its own: prelude, functions, and a main that runs the
# entry function.
char* sg_standalone(sg_program* program):
	return f"{sg_prelude()}{program.part}int main():\n\treturn {program.entry}()\n"
