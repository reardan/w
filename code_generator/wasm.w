/*
WebAssembly (wasm32) instruction emitter — the wasm twin of
code_generator/x86.w (docs/projects/wasm_backend.md D2/D3).

The cc500 stack-machine model is preserved with wasm module globals in
place of registers:

  global 0 = $sp  the W evaluation-stack pointer (linear memory offset)
  global 1 = $ax  accumulator            (the x86 backend's eax)
  global 2 = $bx  secondary operand      (ebx)
  global 3 = $cx  scratch                (ecx)

By default the accumulator registers instead live in per-function wasm
LOCALS, which engines register-allocate more readily than globals
(~13% faster on the self-compile benchmark, ~4% larger modules — the
stage-5 measurement; --wasm-acc=globals selects the plain-globals
form): every function body declares local twins for $ax/$bx/$cx (+ the
i64/f32 scratch), and the $ax module global remains as the cross-call
return channel — a ret publishes local $ax to it and every call site
reloads from it, so the host-visible contract (the exported "ax"
global) is unchanged. $sp always stays a module global (one W stack).
All register access goes through wasm_reg_get/wasm_reg_set, which pick
the representation.

The W stack lives in linear memory (wasm locals cannot have their address
taken, and W takes addresses of locals everywhere): pushes are
"$sp -= 4; [$sp] = v", locals and arguments are loads/stores at [$sp + k],
so the stack_pos bookkeeping and sym_get_value offset math are unchanged
(4-byte words, word_size_log2 = 2 — the same layout as the x86 target).

Every W function has the single wasm type [] -> [] (type index 0):
arguments travel on the W stack and the return value in $ax, exactly as on
the native targets. All calls are call_indirect through the one funcref
table, so a function's "address" (its symbol value) is its table index —
assigned in definition order by be_function_define — and the classic
backpatch chains thread through i32.const address slots unchanged. Each
function body's prologue reserves one W-stack slot so the callee sees the
same [return-slot | args...] layout the x86 backend's hardware `call`
produces; ret() releases it.

wasm has no arbitrary branches: the be_ctrl / be_br control regions
(code_generator/x86.w) lower to block/loop/br_if here, with the branch
depth computed from the shared control stack at emission time.

Everything backpatchable — function body sizes, address-slot immediates —
is emitted as PADDED 5-byte LEB128 (spec-legal non-minimal encodings), so
the single-pass emit-then-patch model works exactly as on the native
targets. Plain constants use canonical encodings.

This file is compiled by the committed seed, so it uses only seed-known
syntax. Emission is gated on target_isa == 2, which the x86.w helpers
branch on, so every existing target's output stays byte-identical.
*/

import code_generator.code_emitter

# Number of W functions defined so far (entry stub included). Table index
# N is the N-th defined function (index 0 is the reserved null function
# pointer); the module writer emits the identity element segment and the
# matching function/table/code section counts from this.
int wasm_func_count

# Buffer offset of the current function body's 5-byte size placeholder;
# patched by wasm_function_end.
int wasm_body_size_pos

# Function names by table index, for the emitted "name" custom section
# (engine stack traces show W function names). Best-effort debug info.
char** wasm_func_names
int wasm_func_names_cap

void wasm_func_name_note(int table_index, char* name):
	if (table_index >= wasm_func_names_cap):
		int new_cap = wasm_func_names_cap * 2
		if (new_cap < 256): new_cap = 256
		if (new_cap <= table_index): new_cap = table_index + 256
		# Host pointer array: element width is __word_size__, not 4
		# (x64 host compiling wasm used to pass the wrong oldlen).
		wasm_func_names = cast(char**, realloc(cast(char*, wasm_func_names), wasm_func_names_cap * __word_size__, new_cap * __word_size__))
		wasm_func_names_cap = new_cap
	char* copy = cast(char*, malloc(strlen(name) + 1))
	strcpy(copy, name)
	wasm_func_names[table_index] = copy

################################ LEB128 #######################################

# Canonical unsigned LEB128.
void wasm_leb(int v):
	while (1):
		int b = v & 0x7f
		# Logical shift: W's >> is arithmetic, so mask after shifting.
		v = (v >> 7) & 0x1ffffff
		if (v): emit_int8(b | 0x80)
		else:
			emit_int8(b)
			return

# Padded 5-byte LEB128 for a 32-bit value; both the unsigned and signed
# readings of the encoding reproduce the value's 32-bit pattern, so one
# form serves size fields (u32) and i32.const immediates (s33) alike:
# the top byte's bit 3 (value bit 31) is sign-extended through bits 4-6
# so the signed decoding agrees.
void wasm_leb5(int v):
	emit_int8((v & 0x7f) | 0x80)
	emit_int8(((v >> 7) & 0x7f) | 0x80)
	emit_int8(((v >> 14) & 0x7f) | 0x80)
	emit_int8(((v >> 21) & 0x7f) | 0x80)
	int top = (v >> 28) & 0x0f
	if (top & 0x08): top = top | 0x70
	emit_int8(top)

# Overwrite the padded 5-byte LEB128 at buffer offset pos with v.
void wasm_leb5_patch(int pos, int v):
	code[pos] = (v & 0x7f) | 0x80
	code[pos + 1] = ((v >> 7) & 0x7f) | 0x80
	code[pos + 2] = ((v >> 14) & 0x7f) | 0x80
	code[pos + 3] = ((v >> 21) & 0x7f) | 0x80
	int top = (v >> 28) & 0x0f
	if (top & 0x08): top = top | 0x70
	code[pos + 4] = top

# Read the 32-bit value stored in a padded 5-byte LEB128 at buffer offset
# pos (the inverse of wasm_leb5_patch; used by the address-slot chain
# walkers).
int wasm_leb5_read(int pos):
	int v = code[pos] & 0x7f
	v = v | ((code[pos + 1] & 0x7f) << 7)
	v = v | ((code[pos + 2] & 0x7f) << 14)
	v = v | ((code[pos + 3] & 0x7f) << 21)
	v = v | ((code[pos + 4] & 0x0f) << 28)
	return v

########################### direct-call optimization ##########################
# Every W call site is call_indirect through the funcref table (D2). When
# the callee is a function that is ALREADY DEFINED at the call site, its
# table index is a known constant, and the call can be a direct `call`
# instead — better for engine inlining and validation-time typing.
#
# The backend cannot see grammar state, so the optimization is driven by
# two exact emission patterns plus a conservative model of the shadow
# stack:
#
# - sym_get_value (compiler/symbol_table.w) notes a defined function's
#   table index right after materializing it (wasm_call_target_note).
# - A wasm_push_eax immediately after the note records a CANDIDATE: "the
#   W-stack slot just pushed holds constant table index N".
# - wasm_call_eax immediately after that materialization (no push) or
#   immediately after a stack reload (wasm_mov_eax_esp_plus) of a slot
#   with a live candidate rewinds the dead materialization/reload and
#   emits `call` with a padded 5-byte immediate holding the table index;
#   wasm_finish rewrites each recorded site to the final function index
#   (imports precede defined functions, and the import count is only
#   final at finish).
#
# Slots are keyed by a linear push-depth counter fed by wasm_sp_add.
# Linear emission order and runtime order agree only in straight-line
# code, so ALL candidates are dropped at every control-flow emission
# (block/loop/end/br/br_if): a candidate can only be consumed within the
# branch-free window that created it, where the counter's arithmetic is
# exact. Within a window, candidates die when their slot is popped
# (depth decrease), directly overwritten (the stack-store helpers), or
# has its address taken (wasm_lea_eax_esp_plus). Unmatched call sites
# keep today's call_indirect — the optimization is allowed to miss, never
# to mistake.

int wasm_depth          # linear shadow-stack depth, in words
int* wasm_cand_depth    # candidate slots: depth ...
int* wasm_cand_index    # ... and the table index each holds
int wasm_cand_count

int wasm_note_index     # last materialized defined-function table index
int wasm_note_pos       # codepos right after that materialization

int wasm_reload_start   # extent of the last stack-slot reload ...
int wasm_reload_pos
int wasm_reload_words   # ... and the loaded slot's offset, in words

int* wasm_dcall_sites   # padded call immediates to rebase at finish
int wasm_dcall_count
int wasm_dcall_cap

const int wasm_cand_max = 64

void wasm_cand_reset():
	wasm_cand_count = 0
	wasm_note_pos = 0 - 1
	wasm_reload_pos = 0 - 1

void wasm_cand_drop_all():
	wasm_cand_count = 0

# Candidates are created in increasing depth order and dropped from the
# top, so trimming after a depth decrease is a suffix cut.
void wasm_cand_trim():
	while (wasm_cand_count):
		if (wasm_cand_depth[wasm_cand_count - 1] > wasm_depth):
			wasm_cand_count = wasm_cand_count - 1
		else: return

void wasm_cand_add(int depth, int table_index):
	if (wasm_cand_depth == 0):
		wasm_cand_depth = cast(int*, malloc(wasm_cand_max * __word_size__))
		wasm_cand_index = cast(int*, malloc(wasm_cand_max * __word_size__))
	if (wasm_cand_count >= wasm_cand_max): return
	wasm_cand_depth[wasm_cand_count] = depth
	wasm_cand_index[wasm_cand_count] = table_index
	wasm_cand_count = wasm_cand_count + 1

int wasm_cand_find(int depth):
	int i = wasm_cand_count - 1
	while (i >= 0):
		if (wasm_cand_depth[i] == depth):
			return i
		i = i - 1
	return 0 - 1

# A direct store to the W-stack slot at byte offset v from $sp: any
# candidate for that slot is stale.
void wasm_cand_store_invalidate(int v):
	int d = wasm_depth - (v >> 2)
	int i = 0
	while (i < wasm_cand_count):
		if (wasm_cand_depth[i] == d):
			while (i + 1 < wasm_cand_count):
				wasm_cand_depth[i] = wasm_cand_depth[i + 1]
				wasm_cand_index[i] = wasm_cand_index[i + 1]
				i = i + 1
			wasm_cand_count = wasm_cand_count - 1
			return
		i = i + 1

# Called by sym_get_value right after it materializes a DEFINED function
# on the wasm target: the address slot just emitted holds the final table
# index (no backpatch chain threads through it).
void wasm_call_target_note(int table_index):
	wasm_note_index = table_index
	wasm_note_pos = codepos

void wasm_dcall_note(int pos):
	if (wasm_dcall_count >= wasm_dcall_cap):
		int new_cap = wasm_dcall_cap * 2
		if (new_cap < 1024): new_cap = 1024
		wasm_dcall_sites = cast(int*, realloc(cast(char*, wasm_dcall_sites), wasm_dcall_cap * __word_size__, new_cap * __word_size__))
		wasm_dcall_cap = new_cap
	wasm_dcall_sites[wasm_dcall_count] = pos
	wasm_dcall_count = wasm_dcall_count + 1

########################## data-segment blob regions ##########################
# grammar/json_builtin.w emits its to_json/from_json descriptor blobs
# through the ordinary code-emission helpers (emit / emit_target_word /
# code_offset + codepos), jumped over in the instruction stream on the
# native targets. On wasm code is not readable memory, so be_blob_begin /
# be_blob_end (code_generator/x86.w) call these twins instead: the
# emission cursor is swapped onto the RW `data` buffer, so the unchanged
# grammar-side writer streams the blob into the data segment and
# code_offset + codepos yields linear-memory addresses the runtime
# (structures/json_codec.w) can load. No code bytes and no jump are
# emitted at all. Blob regions never nest (nested struct descriptors are
# emitted in their own preceding regions) and nothing else emits while
# one is open, so a plain save/restore of the cursor globals suffices.

char* wasm_blob_saved_code
int wasm_blob_saved_size
int wasm_blob_saved_pos
int wasm_blob_saved_offset

void wasm_blob_begin():
	# The cursor swap makes codepos jump around: retire any pending
	# position-paired direct-call records first.
	wasm_note_pos = 0 - 1
	wasm_reload_pos = 0 - 1
	wasm_blob_saved_code = code
	wasm_blob_saved_size = code_size
	wasm_blob_saved_pos = codepos
	wasm_blob_saved_offset = code_offset
	code = data
	code_size = data_size
	codepos = datapos
	code_offset = data_offset

void wasm_blob_end():
	# Keep the data cursor word-aligned for the storage emitted after the
	# blob: AArch64 atomics fault on a misaligned global (on wasm unaligned
	# accesses are legal, but tidy layout is free here).
	while (codepos & (word_size - 1)): emit_int8(0)
	data = code
	data_size = code_size
	datapos = codepos
	code = wasm_blob_saved_code
	code_size = wasm_blob_saved_size
	codepos = wasm_blob_saved_pos
	code_offset = wasm_blob_saved_offset

############################ core emission helpers ############################

void wasm_op(int opcode):
	emit_int8(opcode)

# i32.const with a canonical signed-LEB immediate (plain constants).
void wasm_i32_const(int v):
	# Folded bit patterns can be positive 0x80000000..0xffffffff on a
	# 64-bit host. Sign-extend the target i32 before signed LEB emission;
	# otherwise the fifth byte has invalid unused bits (e.g. fexp2).
	int shift = (__word_size__ - 4) * 8
	v = (v << shift) >> shift
	emit_int8(0x41)
	while (1):
		int b = v & 0x7f
		v = v >> 7   # arithmetic shift: sign propagates
		if (((v == 0) && ((b & 0x40) == 0)) || ((v == -1) && ((b & 0x40) == 0x40))):
			emit_int8(b)
			return
		emit_int8(b | 0x80)

# i32.const with a padded 5-byte immediate (patchable slots).
void wasm_i32_const_slot(int v):
	emit_int8(0x41)
	wasm_leb5(v)

void wasm_global_get(int g):
	emit_int8(0x23)
	wasm_leb(g)

void wasm_global_set(int g):
	emit_int8(0x24)
	wasm_leb(g)

# Accumulator representation (docs/projects/wasm_backend.md, the stage-5
# globals-vs-locals measurement): 0 = module globals (--wasm-acc=globals),
# 1 = per-function locals (the default — engines run locals ~13% faster
# for ~4% larger modules). Whole-program: every body and call site must
# agree, so compiler.w pre-scans the flag before be_start.
int wasm_acc_locals

# Read/write virtual register r (1 = $ax, 2 = $bx, 3 = $cx, 4 = $t64,
# 5 = $f0, 6 = $f1): the module global in globals mode, the function's
# local twin (local r - 1, wasm_function_begin's declaration order) in
# locals mode. $sp is always global 0 — use wasm_global_get for it.
void wasm_reg_get(int r):
	if (wasm_acc_locals):
		emit_int8(0x20)   # local.get
		wasm_leb(r - 1)
		return
	emit_int8(0x23)   # global.get
	wasm_leb(r)

void wasm_reg_set(int r):
	if (wasm_acc_locals):
		emit_int8(0x21)   # local.set
		wasm_leb(r - 1)
		return
	emit_int8(0x24)   # global.set
	wasm_leb(r)

# Loads/stores: [opcode, align(log2), offset]. The align field is a hint;
# unaligned addresses still work, so word accesses use align=2 safely.
void wasm_load_op(int opcode, int align, int offset):
	emit_int8(opcode)
	wasm_leb(align)
	wasm_leb(offset)

void wasm_get_ax():
	wasm_reg_get(1)

void wasm_set_ax():
	wasm_reg_set(1)

void wasm_get_bx():
	wasm_reg_get(2)

void wasm_set_bx():
	wasm_reg_set(2)

########################### W-stack (shadow stack) ############################

# $sp += bytes (negative to grow the stack). Also feeds the linear depth
# counter of the direct-call optimizer; a depth decrease pops any
# candidates whose slots just died.
void wasm_sp_add(int bytes):
	wasm_depth = wasm_depth - (bytes >> 2)
	if (bytes > 0): wasm_cand_trim()
	wasm_global_get(0)
	wasm_i32_const(bytes)
	wasm_op(0x6a)   # i32.add
	wasm_global_set(0)

# Push the value of register r onto the W stack.
void wasm_push_reg(int r):
	wasm_sp_add(0 - 4)
	wasm_global_get(0)
	wasm_reg_get(r)
	wasm_load_op(0x36, 2, 0)   # i32.store

void wasm_push_eax():
	# Direct-call optimization: a push immediately after sym_get_value's
	# defined-function note means the new W-stack slot holds that table
	# index as a constant — record the candidate.
	int noted = 0
	if (wasm_note_pos == codepos): noted = 1
	wasm_push_reg(1)
	if (noted): wasm_cand_add(wasm_depth, wasm_note_index)
	wasm_note_pos = 0 - 1

void wasm_push_ebx():
	wasm_push_reg(2)

# Pop the W stack top into register r.
void wasm_pop_reg(int r):
	wasm_global_get(0)
	wasm_load_op(0x28, 2, 0)   # i32.load
	wasm_reg_set(r)
	wasm_sp_add(4)

void wasm_pop_eax():
	wasm_pop_reg(1)

void wasm_pop_ebx():
	wasm_pop_reg(2)

# Pop the W stack top into $cx (the left operand of pop-style ALU ops).
void wasm_pop_ecx():
	wasm_pop_reg(3)

void wasm_push_const(int v):
	wasm_sp_add(0 - 4)
	wasm_global_get(0)
	wasm_i32_const(v)
	wasm_load_op(0x36, 2, 0)

# push word [$ax + v]
void wasm_push_eax_plus(int v):
	wasm_sp_add(0 - 4)
	wasm_global_get(0)
	wasm_get_ax()
	wasm_load_op(0x28, 2, v)
	wasm_load_op(0x36, 2, 0)

void wasm_be_pop(int n):
	wasm_sp_add(n << 2)

########################### accumulator operations ############################

# The constant note (K3): $ax holds wasm_const_note_value while codepos
# is still wasm_const_note_end, which is all a division's divisor check
# reads (code_generator/x86.w, div_const_known). Every write of $ax
# emits bytes, so the note goes stale by itself.
int wasm_const_note_end
int wasm_const_note_value

void wasm_mov_eax_int(int v):
	wasm_i32_const(v)
	wasm_set_ax()
	wasm_const_note_end = codepos
	wasm_const_note_value = v

void wasm_mov_eax_ebx():
	wasm_get_bx()
	wasm_set_ax()

void wasm_mov_ecx_eax():
	wasm_get_ax()
	wasm_reg_set(3)

# $ax = $ax OP v for a binary opcode taking (ax, const)
void wasm_ax_op_const(int opcode, int v):
	wasm_get_ax()
	wasm_i32_const(v)
	wasm_op(opcode)
	wasm_set_ax()

# $ax = $ax OP $bx
void wasm_ax_op_bx(int opcode):
	wasm_get_ax()
	wasm_get_bx()
	wasm_op(opcode)
	wasm_set_ax()

# $ax = $bx OP $ax (subtraction-style operand order)
void wasm_bx_op_ax(int opcode):
	wasm_get_bx()
	wasm_get_ax()
	wasm_op(opcode)
	wasm_set_ax()

# pop lhs into $cx, then $ax = $cx OP $ax (division/shift operand order)
void wasm_pop_op_ax(int opcode):
	wasm_pop_ecx()
	wasm_reg_get(3)
	wasm_get_ax()
	wasm_op(opcode)
	wasm_set_ax()

# K2: the dividend in $cx is the minimum, the divisor -1
void wasm_idiv_minimum_trap();
int overflow_on();                   /* code_generator/x86.w */


# Signed division whose divisor may be -1 (K3): i32.div_s traps on
# INT_MIN / -1, where W defines the wrapped quotient INT_MIN, so
# $ax = ($ax == -1) ? 0 - $cx : $cx / $ax. The then arm is the one
# place the policy lives on wasm, as div_minus_one_x86 is on x86.
void wasm_idiv_guarded():
	wasm_pop_ecx()
	wasm_cand_drop_all()
	wasm_get_ax()
	wasm_i32_const(0 - 1)
	wasm_op(0x46)   # i32.eq
	wasm_op(0x04)   # if (result i32)
	wasm_op(0x7f)
	if (overflow_on()): wasm_idiv_minimum_trap()
	wasm_i32_const(0)
	wasm_reg_get(3)
	wasm_op(0x6b)   # i32.sub
	wasm_op(0x05)   # else
	wasm_reg_get(3)
	wasm_get_ax()
	wasm_op(0x6d)   # i32.div_s
	wasm_op(0x0b)   # end
	wasm_set_ax()

void wasm_add_ebx_int(int v):
	wasm_get_bx()
	wasm_i32_const(v)
	wasm_op(0x6a)
	wasm_set_bx()

void wasm_neg_eax():
	wasm_i32_const(0)
	wasm_get_ax()
	wasm_op(0x6b)   # i32.sub
	wasm_set_ax()

void wasm_not_eax():
	wasm_ax_op_const(0x73, 0 - 1)   # i32.xor -1

########################### overflow checks (K2) ############################
# --overflow=trap on wasm (code_generator/x86.w, "overflow checks"): no
# flags to read, so each check computes its predicate on the operand
# stack and calls the trap helper inside an 'if'. The word is 32 bits.
void overflow_trap_call(int kind);   /* grammar/postfix_expr.w */

# The i32 on the operand stack is nonzero when the check failed.
void wasm_overflow_trap_if(int kind):
	wasm_cand_drop_all()
	wasm_op(0x04)   # if
	wasm_op(0x40)
	overflow_trap_call(kind)
	wasm_op(0x0b)   # end
	wasm_cand_drop_all()

void wasm_minimum_const():
	wasm_i32_const(0 - 2147483647 - 1)

# $ax = $bx + $ax (kind 1), $bx - $ax (2) or $bx * $ax (3), signed. A
# sum overflows when both operands differ in sign from it, a difference
# when the operands differ in sign and the result differs from the left
# one; a product is computed in 64 bits and must equal its own low half.
void wasm_overflow_alu(int kind):
	if (kind == 3):
		wasm_get_bx()
		wasm_op(0xac)   # i64.extend_i32_s
		wasm_get_ax()
		wasm_op(0xac)
		wasm_op(0x7e)   # i64.mul
		wasm_reg_set(4)
		wasm_reg_get(4)
		wasm_op(0xa7)   # i32.wrap_i64
		wasm_set_ax()
		wasm_reg_get(4)
		wasm_get_ax()
		wasm_op(0xac)
		wasm_op(0x52)   # i64.ne
		wasm_overflow_trap_if(3)
		return
	int opcode = 0x6a   # i32.add
	if (kind == 2): opcode = 0x6b   # i32.sub
	wasm_get_bx()
	wasm_get_bx()
	wasm_get_ax()
	wasm_op(opcode)
	wasm_op(0x73)   # i32.xor: left ^ result
	wasm_get_ax()
	if (kind == 1):
		wasm_get_bx()
		wasm_get_ax()
		wasm_op(opcode)
	else: wasm_get_bx()
	wasm_op(0x73)   # right ^ result (add), right ^ left (sub)
	wasm_op(0x71)   # i32.and
	wasm_i32_const(0)
	wasm_op(0x48)   # i32.lt_s
	wasm_overflow_trap_if(kind)
	wasm_bx_op_ax(opcode)

void wasm_overflow_neg():
	# A constant in the int32 range (so that a 64-bit host decides as a
	# 32-bit one does) other than the minimum negates exactly: load the
	# result, which keeps it a noted constant for the store after it
	int v = wasm_const_note_value
	if ((wasm_const_note_end != 0) && (wasm_const_note_end == codepos) && (v > 0 - 2147483647 - 1) && (((v >> 31) == 0) || ((v >> 31) == 0 - 1))):
		wasm_mov_eax_int(0 - v)
		return
	wasm_get_ax()
	wasm_minimum_const()
	wasm_op(0x46)   # i32.eq
	wasm_overflow_trap_if(4)
	wasm_neg_eax()

# code_generator/x86.w, overflow_narrow_check: size is 1 or 2 here.
void wasm_overflow_narrow(int size, int mode):
	int bits = size * 8
	wasm_get_ax()
	if (mode == 1):
		wasm_i32_const((1 << bits) - 1)
		wasm_op(0x4b)   # i32.gt_u
	elif (mode == 2):
		wasm_i32_const(128)
		wasm_op(0x6a)   # i32.add
		wasm_i32_const(383)
		wasm_op(0x4b)
	else:
		wasm_i32_const(32 - bits)
		wasm_op(0x74)   # i32.shl
		wasm_i32_const(32 - bits)
		wasm_op(0x75)   # i32.shr_s
		wasm_get_ax()
		wasm_op(0x47)   # i32.ne
	wasm_overflow_trap_if(5)

void wasm_overflow_shift(int limit):
	if ((wasm_const_note_end != 0) && (wasm_const_note_end == codepos) && (wasm_const_note_value >= 0) && (wasm_const_note_value <= limit)): return
	wasm_get_ax()
	wasm_i32_const(limit)
	wasm_op(0x4b)   # i32.gt_u
	wasm_overflow_trap_if(6)

void wasm_idiv_minimum_trap():
	wasm_reg_get(3)
	wasm_minimum_const()
	wasm_op(0x46)   # i32.eq
	wasm_overflow_trap_if(7)

# pop lhs into $cx, then $ax = $cx % $ax, trapping for INT_MIN % -1
void wasm_imod_trapping():
	wasm_pop_ecx()
	wasm_get_ax()
	wasm_i32_const(0 - 1)
	wasm_op(0x46)   # i32.eq
	wasm_reg_get(3)
	wasm_minimum_const()
	wasm_op(0x46)
	wasm_op(0x71)   # i32.and
	wasm_overflow_trap_if(7)
	wasm_reg_get(3)
	wasm_get_ax()
	wasm_op(0x6f)   # i32.rem_s
	wasm_set_ax()


############################# loads and stores ################################

# $ax = load of the given width at [$ax] (promote family)
void wasm_promote_eax_op(int load_opcode):
	wasm_get_ax()
	int align = 2
	if (load_opcode != 0x28):
		align = 0
		if ((load_opcode == 0x2e) || (load_opcode == 0x2f)): align = 1
	wasm_load_op(load_opcode, align, 0)
	wasm_set_ax()

# same for $bx
void wasm_promote_ebx():
	wasm_get_bx()
	wasm_load_op(0x28, 2, 0)
	wasm_set_bx()

# store $ax at [$bx] with the given width
void wasm_store_ebx_op(int store_opcode):
	wasm_get_bx()
	wasm_get_ax()
	int align = 2
	if (store_opcode == 0x3a): align = 0
	if (store_opcode == 0x3b): align = 1
	wasm_load_op(store_opcode, align, 0)

# $ax = $sp + v. Taking a W-stack slot's address means it can be written
# through the pointer: drop any direct-call candidate for that slot.
void wasm_lea_eax_esp_plus(int v):
	wasm_cand_store_invalidate(v)
	wasm_global_get(0)
	wasm_i32_const(v)
	wasm_op(0x6a)
	wasm_set_ax()

# $ax = [$sp + v]. Records the reload's extent and slot so a call_eax
# immediately after it can become a direct call when the slot holds a
# known table index (see the direct-call section above).
void wasm_mov_eax_esp_plus(int v):
	wasm_reload_start = codepos
	wasm_reload_words = v >> 2
	wasm_global_get(0)
	wasm_load_op(0x28, 2, v)
	wasm_set_ax()
	wasm_reload_pos = codepos

# $bx = [$sp] — the x86 helper is 'mov ebx,[esp]' (8b 1c 24), a LOAD of
# the W stack top (always a pointer at its call sites), not the stack
# pointer itself. The constructor/array-descriptor paths depend on the
# load; a '$bx = $sp' reading corrupts the W stack.
void wasm_mov_ebx_esp():
	wasm_global_get(0)
	wasm_load_op(0x28, 2, 0)
	wasm_set_bx()

# $bx = [$sp + v]
void wasm_mov_ebx_esp_plus(int v):
	wasm_global_get(0)
	wasm_load_op(0x28, 2, v)
	wasm_set_bx()

# [$sp + v] = $ax
void wasm_store_stack_var(int v):
	wasm_cand_store_invalidate(v)
	wasm_global_get(0)
	wasm_get_ax()
	wasm_load_op(0x36, 2, v)

# [$sp + v] = $bx
void wasm_store_ebx_stack_var(int v):
	wasm_cand_store_invalidate(v)
	wasm_global_get(0)
	wasm_get_bx()
	wasm_load_op(0x36, 2, v)

# [$sp + v] += 1
void wasm_inc_dword_esp_plus(int v):
	wasm_cand_store_invalidate(v)
	wasm_global_get(0)
	wasm_global_get(0)
	wasm_load_op(0x28, 2, v)
	wasm_i32_const(1)
	wasm_op(0x6a)
	wasm_load_op(0x36, 2, v)

# [$sp + v] += $ax
void wasm_add_dword_esp_plus_eax(int v):
	wasm_cand_store_invalidate(v)
	wasm_global_get(0)
	wasm_global_get(0)
	wasm_load_op(0x28, 2, v)
	wasm_get_ax()
	wasm_op(0x6a)
	wasm_load_op(0x36, 2, v)

# [$sp + offset] += v
void wasm_add_stack_word_int32(int offset, int v):
	wasm_cand_store_invalidate(offset)
	wasm_global_get(0)
	wasm_global_get(0)
	wasm_load_op(0x28, 2, offset)
	wasm_i32_const(v)
	wasm_op(0x6a)
	wasm_load_op(0x36, 2, offset)

############################### comparisons ###################################

# Map an x86 setcc opcode to the i32 comparison with (left, right) operand
# order; alu_cmp_set applies it as (bx CC ax), alu_test_set as (ax CC 0).
int wasm_cmp_opcode(int setcc_opcode):
	if (setcc_opcode == 0x94): return 0x46   # sete  -> i32.eq
	if (setcc_opcode == 0x95): return 0x47   # setne -> i32.ne
	if (setcc_opcode == 0x9c): return 0x48   # setl  -> i32.lt_s
	if (setcc_opcode == 0x9d): return 0x4e   # setge -> i32.ge_s
	if (setcc_opcode == 0x9e): return 0x4c   # setle -> i32.le_s
	if (setcc_opcode == 0x9f): return 0x4a   # setg  -> i32.gt_s
	if (setcc_opcode == 0x92): return 0x49   # setb  -> i32.lt_u
	if (setcc_opcode == 0x93): return 0x4f   # setae -> i32.ge_u
	if (setcc_opcode == 0x96): return 0x4d   # setbe -> i32.le_u
	return 0x4b       # seta (0x97) -> i32.gt_u

# $ax = ($bx CC $ax) as 0/1
void wasm_alu_cmp_set(int setcc_opcode):
	wasm_get_bx()
	wasm_get_ax()
	wasm_op(wasm_cmp_opcode(setcc_opcode))
	wasm_set_ax()

# $ax = ($ax CC 0) as 0/1
void wasm_alu_test_set(int setcc_opcode):
	wasm_get_ax()
	wasm_i32_const(0)
	wasm_op(wasm_cmp_opcode(setcc_opcode))
	wasm_set_ax()

############################## limb intrinsics ################################
# 32-bit unsigned multi-precision helpers (grammar/limb_builtin.w): the
# 64-bit intermediates use wasm's native i64 value type, which is available
# in any wasm32 module (only the language-level int64 needs word_size 8).

# $ax = high 32 bits of unsigned $bx * $ax
void wasm_alu_mul_hi():
	wasm_get_bx()
	wasm_op(0xad)   # i64.extend_i32_u
	wasm_get_ax()
	wasm_op(0xad)
	wasm_op(0x7e)   # i64.mul
	wasm_i32_const(32)
	wasm_op(0xac)   # i64.extend_i32_s
	wasm_op(0x88)   # i64.shr_u
	wasm_op(0xa7)   # i32.wrap_i64
	wasm_set_ax()

# mul_wide: $ax = low half of unsigned $bx * $ax, high half stored to [$cx]
# (the grammar moves the high-half pointer into $cx before the call, the
# same convention as x86's ecx). Register 4 is the i64 scratch ($t64).
void wasm_alu_mul_wide():
	wasm_get_bx()
	wasm_op(0xad)
	wasm_get_ax()
	wasm_op(0xad)
	wasm_op(0x7e)   # i64.mul -> full 64-bit product on the operand stack
	# store high half: [cx] = wrap(product >> 32); keep product in $ax low
	wasm_reg_set(4)   # spill the product to $t64 (i64 scratch)
	wasm_reg_get(3)
	wasm_reg_get(4)
	wasm_i32_const(32)
	wasm_op(0xac)
	wasm_op(0x88)   # i64.shr_u
	wasm_op(0xa7)   # i32.wrap
	wasm_load_op(0x36, 2, 0)
	wasm_reg_get(4)
	wasm_op(0xa7)   # i32.wrap: low half
	wasm_set_ax()

# add_carry: $ax = ($bx + $ax) mod 2^32, carry-out stored to [$cx]
void wasm_alu_add_carry():
	wasm_get_bx()
	wasm_op(0xad)
	wasm_get_ax()
	wasm_op(0xad)
	wasm_op(0x7c)   # i64.add
	wasm_reg_set(4)
	wasm_reg_get(3)
	wasm_reg_get(4)
	wasm_i32_const(32)
	wasm_op(0xac)
	wasm_op(0x88)
	wasm_op(0xa7)   # carry (0/1)
	wasm_load_op(0x36, 2, 0)
	wasm_reg_get(4)
	wasm_op(0xa7)
	wasm_set_ax()

############################## bit intrinsics #################################
# shr/rotl/rotr/popcount/clz/ctz (grammar/bit_builtin.w): all direct wasm
# opcodes with the same zero-case semantics (i32.clz(0) == i32.ctz(0) == 32)
# and mod-32 shift counts. Operands arrive as ($bx = value, $ax = count)
# via alu_bit_operands on x86; here the same convention applies.

# $ax = unsigned $bx >> $ax
void wasm_alu_shr32():
	wasm_bx_op_ax(0x76)   # i32.shr_u

void wasm_alu_rotl32():
	wasm_bx_op_ax(0x77)   # i32.rotl

void wasm_alu_rotr32():
	wasm_bx_op_ax(0x78)   # i32.rotr

void wasm_alu_popcount32():
	wasm_get_ax()
	wasm_op(0x69)   # i32.popcnt
	wasm_set_ax()

void wasm_alu_clz32():
	wasm_get_ax()
	wasm_op(0x67)   # i32.clz
	wasm_set_ax()

void wasm_alu_ctz32():
	wasm_get_ax()
	wasm_op(0x68)   # i32.ctz
	wasm_set_ax()

############################### float32 ######################################
# Float bits ride the integer pipeline in $ax/$bx (docs/projects/float.md);
# the virtual xmm0/xmm1 pair maps to the f32 registers 5/6 ($f0/$f1), with
# reinterpret casts as the movd transfers. Only the float32 family exists
# here: float64 is rejected on word_size-4 targets before codegen.

# $f<xmm> = f32.reinterpret_i32($ax or $bx)
void wasm_movd_xmm(int xmm, int reg):
	wasm_reg_get(1 + reg)
	wasm_op(0xbe)   # f32.reinterpret_i32
	wasm_reg_set(5 + xmm)

# $ax = i32.reinterpret_f32($f0)
void wasm_movd_eax_xmm0():
	wasm_reg_get(5)
	wasm_op(0xbc)   # i32.reinterpret_f32
	wasm_set_ax()

# $f0 = $f0 OP $f1
void wasm_f32_arith(int opcode):
	wasm_reg_get(5)
	wasm_reg_get(6)
	wasm_op(opcode)
	wasm_reg_set(5)

# The x86 model splits compare (ucomiss: flags) from materialization
# (setcc); wasm compares produce the 0/1 directly, so ucomiss emits
# nothing and setcc emits the comparison. The unsigned condition codes
# map to the unordered-false wasm comparisons exactly (NaN yields 0 for
# seta/setae/sete and 1 for setne, matching ucomiss flag semantics).
void wasm_setcc_f32(int setcc_opcode):
	wasm_reg_get(5)
	wasm_reg_get(6)
	if (setcc_opcode == 0x94): wasm_op(0x5b)   # sete  -> f32.eq
	else if (setcc_opcode == 0x95): wasm_op(0x5c)   # setne -> f32.ne
	else if (setcc_opcode == 0x92): wasm_op(0x5d)   # setb  -> f32.lt
	else if (setcc_opcode == 0x96): wasm_op(0x5f)   # setbe -> f32.le
	else if (setcc_opcode == 0x93): wasm_op(0x60)   # setae -> f32.ge
	else: wasm_op(0x5e)   # seta (0x97) -> f32.gt
	wasm_set_ax()

# $f<xmm> = f32.convert_i32_s($ax or $bx)
void wasm_cvtsi2ss(int xmm, int reg):
	wasm_reg_get(1 + reg)
	wasm_op(0xb2)   # f32.convert_i32_s
	wasm_reg_set(5 + xmm)

# $ax = trunc($f0), saturating (x86 gives INT_MIN on overflow/NaN, the
# saturating form clamps and maps NaN to 0 — the trap-free choice)
void wasm_cvttss2si():
	wasm_reg_get(5)
	emit_int8(0xfc)   # i32.trunc_sat_f32_s
	wasm_leb(0)
	wasm_set_ax()

######################### structured control flow #############################
# The wasm lowering of the be_ctrl_*/be_br* regions (x86.w): blocks and
# loops are void-typed (all values travel in the globals / the W stack, so
# no operand-stack values ever cross a label) and branch depths fall out of
# the shared control stack: region h sits (ctrl_stack_pos - 1 - h) labels
# out from the innermost one.

void wasm_ctrl_block():
	wasm_cand_drop_all()
	emit_int8(0x02)
	emit_int8(0x40)   # void block type

void wasm_ctrl_loop():
	wasm_cand_drop_all()
	emit_int8(0x03)
	emit_int8(0x40)

void wasm_ctrl_end():
	wasm_cand_drop_all()
	emit_int8(0x0b)

# br (cond 0), or br_if on ($ax == 0) (cond 1) / ($ax != 0) (cond 2)
void wasm_br_on(int cond, int depth):
	wasm_cand_drop_all()
	if (cond == 0): emit_int8(0x0c)
	else:
		wasm_get_ax()
		if (cond == 1): wasm_op(0x45)   # i32.eqz
		emit_int8(0x0d)
	wasm_leb(depth)

# Bounds checks: compare + br_if into region h at the given depth.
void wasm_bounds_br_if(int depth):
	wasm_cand_drop_all()
	emit_int8(0x0d)
	wasm_leb(depth)

# Operands and signed compare of a be_bounds_branch kind (x86.w).
void wasm_bounds_branch(int kind, int limit, int depth):
	if ((kind == BOUNDS_EAX_NEG) || (kind == BOUNDS_EAX_LE_LIMIT)): wasm_get_ax()
	else: wasm_get_bx()
	if (kind <= BOUNDS_EBX_NEG): wasm_i32_const(0)
	elif (kind == BOUNDS_EAX_LE_LIMIT): wasm_i32_const(limit)
	else: wasm_get_ax()
	wasm_op(0x48 + 2 * bounds_relation(kind))   # i32.lt_s / gt_s / le_s
	wasm_bounds_br_if(depth)

########################## functions and address slots ########################

# Begin a function body unit in the code section: a padded 5-byte body-size
# placeholder (patched by wasm_function_end) and the local-declaration
# vector, then the prologue that reserves the W-stack return-address slot
# so argument offsets match the native targets. In locals mode the vector
# declares the register twins (after any wasm-level parameters, which only
# the export wrappers have — and those never touch the register locals).
void wasm_function_begin():
	wasm_func_count = wasm_func_count + 1
	wasm_body_size_pos = codepos
	wasm_leb5(0)
	if (wasm_acc_locals):
		emit_int8(3)      # three local groups:
		emit_int8(3)
		emit_int8(0x7f)   # $ax, $bx, $cx (i32)
		emit_int8(1)
		emit_int8(0x7e)   # $t64 (i64)
		emit_int8(2)
		emit_int8(0x7d)   # $f0, $f1 (f32)
	else: emit_int8(0)   # no locals
	wasm_sp_add(0 - 4)
	# Fresh direct-call state per body: the depth counter restarts at the
	# prologue's post-reserve level.
	wasm_depth = 0
	wasm_cand_reset()

# Close the current function body: the final `end` opcode, then patch the
# size prefix. Every W body ends in ret() (grammar/program.w emits one
# unconditionally), so the code before `end` never falls through.
void wasm_function_end():
	emit_int8(0x0b)
	wasm_leb5_patch(wasm_body_size_pos, codepos - (wasm_body_size_pos + 5))

# ret(): release the prologue's return-address slot and return. In locals
# mode the local $ax is first published to the $ax module global — the
# cross-call return channel the caller (and the embedding host) reads.
void wasm_ret():
	if (wasm_acc_locals):
		emit_int8(0x20)   # local.get $ax
		wasm_leb(0)
		emit_int8(0x24)   # global.set $ax
		wasm_leb(1)
	wasm_sp_add(4)
	emit_int8(0x0f)   # return

# In locals mode a call site reloads the local $ax from the $ax module
# global — the cross-call return channel the callee's ret published to.
# Nothing in globals mode (the callee set the global directly).
void wasm_call_reload_ax():
	if (wasm_acc_locals):
		emit_int8(0x23)   # global.get $ax
		wasm_leb(1)
		emit_int8(0x21)   # local.set $ax
		wasm_leb(0)

# call through the accumulator: every W call site. The callee's "address"
# in $ax is its table index; type 0 is the universal [] -> [] W type.
# Direct-call optimization: when the immediately preceding emission
# materialized a known table index into $ax — either a stack reload of a
# candidate slot or sym_get_value's defined-function slot itself — the
# dead materialization is rewound and the call becomes a direct `call`
# (padded immediate, rebased to the function index space at finish).
void wasm_call_eax():
	int direct = 0 - 1
	if (wasm_reload_pos == codepos):
		int c = wasm_cand_find(wasm_depth - wasm_reload_words)
		if (c >= 0):
			codepos = wasm_reload_start
			direct = wasm_cand_index[c]
	if ((direct < 0) && (wasm_note_pos == codepos)):
		# The 8-byte address slot (i32.const + 5-byte immediate + a
		# 2-byte set of $ax) sits directly before the call: rewind it.
		codepos = codepos - 8
		direct = wasm_note_index
	# A call site ends the usefulness of any pending materialization or
	# reload record either way.
	wasm_note_pos = 0 - 1
	wasm_reload_pos = 0 - 1
	if (direct >= 0):
		emit_int8(0x10)   # call
		wasm_dcall_note(codepos)
		wasm_leb5(direct)
		wasm_call_reload_ax()
		return
	wasm_get_ax()
	emit_int8(0x11)   # call_indirect
	wasm_leb(0)       # type index 0
	wasm_leb(0)       # table index 0
	wasm_call_reload_ax()

# Address slot: i32.const with a padded immediate, then $ax = it. The
# patchable cell convention matches the native targets: callers address the
# slot as codepos - 4 right after emission, so the 5 immediate bytes sit at
# [pos - 3, pos + 2).
void wasm_addr_slot_emit():
	wasm_i32_const_slot(0)
	wasm_set_ax()

void wasm_addr_slot_write(int pos, int v):
	wasm_leb5_patch(pos - 3, v)

int wasm_addr_slot_read(int pos):
	return wasm_leb5_read(pos - 3)

void wasm_int3():
	wasm_cand_drop_all()
	emit_int8(0x00)   # unreachable (a bare `debugger` dies, like int3 does)
