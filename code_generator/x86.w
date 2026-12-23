void emit_x64_opcode():
	if (word_size == 8): emit(1, c"\x48")


# Local-slot load fusion (docs/projects/optimization.md, the v0 window).
# A local or argument read is emitted as an address materialization
# (lea eax,[esp+N]) followed by a load through eax. lea_eax_esp_plus notes
# the lea; a loader running while the note is still CURRENT -- nothing
# emitted since, so lea_note_end == codepos -- rolls the lea back and
# emits one load addressing [esp+N] directly. add_eax_int32 folds a
# constant offset into a current lea (struct fields of a local). The
# folded load notes itself in turn, so pop_ebx can move it into the
# register shuttle of a binary operator, and push_eax notes every push
# for that shuttle and for the shift-by-constant fold. Same fail-closed
# contract as the constant and compare notes further down: any emission
# the fold did not expect advances codepos and the note stops matching;
# every backward codepos move and every jump target (region ends, loop
# heads, labels, statement starts) clears the notes.
int lea_note_start
int lea_note_end
int lea_note_disp
int load_note_start
int load_note_end
int load_note_disp
int load_note_oplen
char* load_note_op
int push_note_start
int push_note_end
# A 'mov eax,R' read of a register-resident local (mov_eax_reg), so the
# pop_ebx shuttle can fold 'push eax; mov eax,R; pop ebx' like a local
# load.
int regload_note_start
int regload_note_end
int regload_note_reg
# The register read the push carried (push_eax saw a current regload
# note): the left operand of a binary operator is 'mov eax,R' directly
# before its push, so pop_ebx can shuttle it as 'mov ebx,R' and the
# operator can use R itself (R3, docs/projects/register_allocation_pgo.md
# §2.3). Cleared with push_note_end.
int push_left_reg
int push_left_start
# A folded park (A3, ers_push_eax): the left operand's one instruction
# was replaced by the same instruction targeting the park register, so
# eax never held the value: kind 1 a constant (push_left_value), 2 a
# word-sized local load ([esp+push_left_disp], the logical
# displacement), 4 a word-sized memory load ([push_left_base +
# push_left_index*push_left_scale + push_left_disp]); 0 when eax held
# the value (a register read is push_left_reg, as for a push). pop_ebx's
# shuttle puts the operand back into eax before the right operand.
# Cleared with push_note_end.
int push_left_kind
int push_left_value
int push_left_disp
int push_left_base
int push_left_index
int push_left_scale
# The register shuttle note (R3): pop_ebx emitted 'mov ebx,<left>;
# mov eax,X' with X a constant (kind 1), a word-sized local load
# (kind 2, [esp+disp]) or a register (kind 3), and the left operand is
# register shuttle_left_reg or, when that is 0, whatever eax held at
# shuttle_start. A binary operator running while the note is CURRENT
# (shuttle_end == codepos) rolls the shuttle back and emits
# 'op eax,X' (an ALU operator) or 'cmp eax,X' / 'cmp R,X' (a compare)
# instead of 'op eax,ebx'. Any other consumer sees the ordinary shuttle.
int shuttle_start
int shuttle_end
int shuttle_kind
int shuttle_left_reg
int shuttle_value      # kind 1: the constant
int shuttle_disp       # kind 2: the esp displacement
int shuttle_oplen      # kind 2: the load's opcode (only the word load folds)
char* shuttle_op
int shuttle_reg        # kind 3: the register
# The register binary-operator note (R3): an ALU operator consumed the
# shuttle note, so the bytes from binop_start to codepos are
# '[mov eax,R_left;] op eax,X' and eax holds R_left op X. A store into a
# register-resident local R (regalloc_reg_store) running while this note
# is current and R == R_left (or X == R for a commutative op) rolls the
# sequence back and emits 'op R,X' in place: 'i = i + 1' is 'add R,1'.
int binop_start
int binop_end
int binop_op           # the /n extension: 0 add, 1 or, 4 and, 5 sub, 6 xor; 8 imul
int binop_left_reg
int binop_kind
int binop_value
int binop_disp
int binop_reg
# The constant-folding notes (described at their section further down):
# mov_eax_int's immediate, the constant push_eax carried, and the armed
# two-operand fold.
int imm_note_start
int imm_note_end
int imm_note_value
int push_imm_start
int push_imm_end
int push_imm_value
int binfold_end
int binfold_start
int binfold_left
int binfold_right
# Exact constant folding (O1, the k64_* section further down). The wide
# constant note: 'mov rax,imm64' of a value outside int32 (x64), between
# wimm_note_start and wimm_note_end, and the constant a push or park
# carried (push_wimm_*, the wide twin of push_imm_*). binfold_lhi/rhi
# are the armed fold's high halves (binfold_left/right the low ones; a
# narrow operand's high half is its sign).
int wimm_note_start
int wimm_note_end
int wimm_note_hi
int wimm_note_lo
int push_wimm_start
int push_wimm_end
int push_wimm_hi
int push_wimm_lo
int binfold_lhi
int binfold_rhi
# The const-global read note (O1): sym_emit_value just materialized the
# address of a const integer global or an enum constant whose value is
# known (grammar/program.w, const_global_note); promote() of that
# address while the note is current loads cg_note_value as an immediate
# instead. cg_note_type is the symbol's type, the only one promote may
# fold for.
int cg_note_start
int cg_note_end
int cg_note_type
int cg_note_value
int const_global_reads_folded
# The terminator note (O1): the instruction that ends at term_note_end
# is a 'ret' or an unconditional 'jmp', and no jump target has been
# placed at codepos since (every jump target resets the notes). Code
# emitted while it is current is unreachable: an unconditional branch,
# a stack adjustment or a return there is dropped (be_br_on, be_pop,
# be_return, be_return_bare).
int term_note_end
int term_notes_elided
int term_unreachable();
int fold_mul_fits(int a, int b);
int fold_add_fits(int a, int b);

void peep_rollback(int pos);
int overflow_note_ready();   /* overflow checks (K2), below */
int overflow_note_take();
void overflow_flag_check(int kind);
void be_cmp_note_reset();
void be_imm_note_reset();
void be_notes_reset();

######################## expression register stack (A3) ########################
# Expression temporaries in scratch registers (docs/projects/
# codegen_gap_plan.md §2.3, unit A3). A binary operator's left operand,
# the parked address of a store and the loaded left value of a compound
# assignment used to go 'push eax' ... 'pop ebx'. Their grammar sites now
# call ers_push_eax (through grammar/stack_slot.w's ers_slot), which
# PARKS the accumulator in the next free register of a fixed sequence --
# x64: rcx rdx r8 r9 r10 r11, x86: ecx edx -- minus the registers the
# open loops own (regalloc_loop_owned, R3) and minus ecx/edx in a
# function that may shift by a variable, divide or take a modulo
# (ers_hazard, from the pre-scan; they are the count and the high half).
# The grammar's stack_pos bookkeeping is untouched: a parked register
# occupies a VIRTUAL stack word that the grammar counts like a pushed
# one, and
#
#   real esp == the esp stack_pos describes + word_size * ers_count
#
# holds at every point, because the virtual words are always the
# youngest ones (ers_count of them, ers_reg[ers_count - 1] the top).
# Every esp-relative emitter below subtracts that bias (esp_disp), and
# one that names a virtual word (ers_slot_reg) reads or writes the
# register instead; a lea of one, or anything else the mechanism cannot
# express, SPILLS: ers_spill_all pushes every parked register, oldest
# first, which restores exactly the stack the grammar describes (then
# ers_count is 0 and nothing is biased). The spill points: any real
# push (an argument, a return buffer, a hidden slot), every call,
# every branch or region opened (a parked register never lives across
# a control-flow edge: both sides of a join must agree on the stack
# shape, so the branch site spills and the target asserts
# ers_count == 0 through be_notes_reset), and every emitter that writes
# ecx/edx (the variable shifts, div/idiv/mul, the limb and bit
# intrinsics) while that register is parked (ers_hazard_regs). The
# pops: pop_ebx moves the top register into ebx and notes it (ebxreg_*,
# so the operator can use the register itself: 'add eax,R' instead of
# 'pop ebx; add eax,ebx'), pop_eax and the division/shift pops move it
# into eax, be_pop drops it. A fold that rolls a push back
# (peep_rollback to or before the park's first byte) drops the record,
# which is exactly the one-word discrepancy a rolled-back real push
# leaves, so the existing '- word_size' compensations stay right.
# Fail-closed: a virtual word addressed by an unhandled path, and a
# parked register still live at a jump target, are internal errors
# (ers_internal). --no-expr-regs (ers_disabled) and the other ISAs keep
# the push/pop form; the retained emitter (code_generator/
# expression_ast.w) shares these entry points and stays byte-identical.
int ers_count
int[8] ers_reg
int[8] ers_start
# The constant a park carries (O1): the park's end (0: not a constant),
# where the constant's materialization starts, and its 64-bit halves.
# Unlike push_imm_*, these survive the folds of a later operand (whose
# rollback drops only the parks above), so '(1 << 16) * (1 << 16)'
# still sees its left constant once the right one has folded.
int[8] ers_kend
int[8] ers_kstart
int[8] ers_khi
int[8] ers_klo
int ers_used           # bitmask of the parked registers
# The "ebx holds register R" note: pop_ebx (a virtual top) and
# mov_ebx_esp / mov_ebx_esp_plus (a virtual word) emitted 'mov ebx,R'
# from ebxreg_start to ebxreg_end; a consumer running while it is
# current rolls the move back and uses R.
int ebxreg_start
int ebxreg_end
int ebxreg_reg
# --stats
int ers_parks
int ers_spills
# The last spill: where its pushes begin and end, and the parks it
# pushed. A fold that rolls back to or before ers_spill_start discards
# the pushes themselves, so the parks come back as they were (every
# fold's rollback target is a note that was current, so nothing of the
# spill's run can be kept while its pushes go); a rollback into the
# middle of a spill is a compiler bug. ers_spill_prev_end is the end of
# the spill before that one, for the same check once the last one has
# been undone.
int ers_spill_start
int ers_spill_end
int ers_spill_prev_end
int ers_spill_count
int[8] ers_spill_reg
int[8] ers_spill_at

void ers_spill_all();

void ers_internal(char* what):
	error3(c"internal error: expression register ", what, c" (compile with --no-expr-regs and report this)")

int ers_bias():
	return ers_count << word_size_log2

# The register holding the word a logical esp displacement names, 0 when
# that word is on the real stack.
int ers_slot_reg(int disp):
	if (ers_count == 0): return 0
	if ((disp < 0) || (disp >= ers_bias())): return 0
	if (disp & (word_size - 1)): ers_internal(c"word addressed at a byte offset")
	return ers_reg[ers_count - 1 - (disp >> word_size_log2)]

# The real esp displacement of a logical one that names a stack word.
# Nothing the emitter addresses lies below esp (no red zone), which
# --kernel-codegen relies on: an interrupt overwrites that memory. A lea
# only computes an address: '&p' in p's own initializer names the word
# the initializer's value is about to be pushed to (esp_lea_below).
int esp_lea_below
int esp_disp(int disp):
	if (kernel_codegen && (disp < 0) && (esp_lea_below == 0)): ers_internal(c"stack word below rsp")
	if (ers_count == 0): return disp
	if (ers_slot_reg(disp) != 0): ers_internal(c"word used by an unhandled path")
	return disp - ers_bias()

int ebxreg_current():
	if (ebxreg_end == 0): return 0
	return ebxreg_end == codepos

# Spill when any register of mask is parked (an emitter is about to
# write it).
void ers_hazard_regs(int mask):
	if (ers_used & mask): ers_spill_all()

# A jump target is being placed: no parked register may be live.
void ers_assert_none():
	if (ers_count != 0): ers_internal(c"live across a control-flow edge")

# Consume the top park: its register, 0 when the top word is real.
int ers_pop_top():
	if (ers_count == 0): return 0
	ers_count = ers_count - 1
	int r = ers_reg[ers_count]
	ers_used = ers_used & ~(1 << r)
	return r

void ers_reset():
	ers_count = 0
	ers_used = 0
	ebxreg_end = 0
	ers_spill_end = 0
	ers_spill_prev_end = 0

######################## operand retargeting (O6) ########################
# Expression registers instead of the accumulator shuttle (unit O6,
# /mnt/project-files/codegen-gap/optimizer_plan_2026-10-10.md). A3 parks
# a binary operator's left operand in a scratch register R while the
# right operand runs in eax, then the operator reads R:
#
#   <left into eax>; mov R,eax; <right into eax>; op eax,R
#
# The right operand is usually a short straight-line computation of its
# own ('rotr(e, 11)', '~e & g', 'k[i]'), so the park's move is pure
# overhead: the same instructions could have computed the right operand
# into R while the left one stayed in eax:
#
#   <left into eax>; <right into R>; op eax,R
#
# which also turns the non-commutative 'sub R,eax; mov eax,R' into one
# 'sub eax,R', and lets a right operand whose last instruction is a
# word load be the operator's memory operand itself ('add
# rax,[r11+r12*8]'). A folded park (the left
# operand was one instruction re-emitted into R: a register read, a
# constant, a word load) and a commutative operator go the other way:
# the right operand runs in eax as before and the operator reads the
# left operand's register, immediate or memory word directly
# ('mov rax,r14; ror eax,6; xor rax,r13').
#
# This is the note-based form of that retargeting, so both front ends
# (streaming and AST, which emit through the same entry points) get it
# and stay byte-identical. THE TRACE: while any park is live, the
# emitters that write only the accumulator from a simple source record
# each instruction they emit (xrt_add): mov eax,R (mov_eax_reg), mov
# eax,imm (mov_eax_int), the folded loads (emit_esp_load,
# addr_load_fold, plain_load), the register shuttle's 'op eax,X'
# (shuttle_alu), the shifts and rotates by a constant (shift_imm_fold,
# alu_bit_shuttle_imm), not/neg, and the retargeted sequences this
# section emits itself. An entry names registers by number, eax = 0
# being the accumulator; retargeting maps register 0 to R. Every park
# notes where its trace begins (ers_xrt_anchor, the codepos right after
# the park's bytes). THE CONSUMER (xrt_consume, from ebxreg_alu and
# alu_cmp_set): when the operator pops the park as the ebxreg note and
# the recorded entries cover exactly the bytes from the park's end to
# the pop, every byte of the right operand is known and re-emittable,
# so it rolls back to the park and emits the retargeted form above.
# Fail-closed: any emission that is not recorded leaves a gap in the
# trace (a call, a real push or spill, a branch, a store, a nested park
# that was not itself retargeted, a read of a parked word), and a gap
# keeps the A3 form. A rollback drops the entries past its target
# (peep_rollback), a jump target drops them all (be_notes_reset). The
# retargeted instructions read the same registers and memory at the
# same point of the program: the trace has no stores, and a recorded
# instruction writes only its destination (the accumulator, or the
# scratch register of a nested retarget), so evaluation order and
# every observable effect are unchanged. x86 and x64 (on x86 the park
# registers are ecx/edx, so fewer operators qualify); --no-expr-regs
# and -O0 have no parks, so no retargets either.
#
# Entry fields (12 words each, at most 32 entries): 0 start, 1 end, 2
# kind, 3 destination register, then by kind: 1 MOVR (4 source), 2 IMM
# (4 value, a signed 32-bit one), 3 LOAD (4 REX.W, 5 opcode length, 6 opcode bytes, 7 base,
# 8 index or -1, 9 scale, 10 displacement), 4 ALU (4 /n extension, 5
# operand kind 1 immediate or 3 register, 6 value or register), 5 ALUM
# (4 extension, 7..10 the memory operand), 6 SHIFT (4 REX.W, 5 /n
# extension, 6 count, 7 the by-one 0xd1 form), 7 UNARY (4 /n: 2 not, 3
# neg). A memory operand based on esp keeps its REAL displacement, which
# no park or pop changes; it is turned back into the logical one the
# emitters take (+ ers_bias()) when re-emitted.
int xrt_n
int[384] xrt_f
int[384] xrt_c
int xrt_retargets
# The park a pop just consumed (ers_pop_ebx): the ebxreg note it left
# ends at xrt_pop_end, and the park was at index xrt_pop_index.
int xrt_pop_end
int xrt_pop_index
# Per park: where its trace begins, its first byte and register (to
# recognize it when it is popped), and how its left operand got into
# the register: 0 'mov R,eax' (eax held it), 1 a register read
# (ers_xrt_a = the register), 2 a constant (a = value), 3 a word local
# load (a = real displacement), 4 a word memory load (a..d = base, index,
# scale, displacement).
int[8] ers_xrt_anchor
int[8] ers_xrt_start
int[8] ers_xrt_reg
int[8] ers_xrt_form
int[8] ers_xrt_a
int[8] ers_xrt_b
int[8] ers_xrt_c
int[8] ers_xrt_d

# The segment-override prefix (0x65 gs, 0x64 fs) of the one load or
# store of a segment-space lvalue ('__seg_gs T', compiler/type_table.w),
# or 0. The grammar sets it around exactly that emission (promote,
# assign_store): every memory-operand form leads with it (emit_rex_mem,
# so it precedes REX as the encoding requires, and the [ebx] stores),
# and such an instruction is neither noted as a foldable memory load nor
# recorded in the register-retarget trace, so no later fold re-emits it
# without the prefix.
int seg_override

# Record one accumulator instruction emitted from start to codepos.
void xrt_add(int start, int kind, int dst, int x4, int x5, int x6, int x7, int x8, int x9, int x10):
	if (ers_count == 0): return
	while ((xrt_n > 0) && (xrt_f[(xrt_n - 1) * 12 + 1] > start)): xrt_n = xrt_n - 1
	if (xrt_n == 32):
		# Full: entries before the oldest live park can never be part
		# of a trace again
		int low = ers_start[0]
		int keep = 0
		int i = 0
		while (i < xrt_n):
			if (xrt_f[i * 12] >= low):
				int k = 0
				while (k < 12):
					xrt_f[keep * 12 + k] = xrt_f[i * 12 + k]
					k = k + 1
				keep = keep + 1
			i = i + 1
		xrt_n = keep
		if (xrt_n == 32): return
	int b = xrt_n * 12
	xrt_f[b] = start
	xrt_f[b + 1] = codepos
	xrt_f[b + 2] = kind
	xrt_f[b + 3] = dst
	xrt_f[b + 4] = x4
	xrt_f[b + 5] = x5
	xrt_f[b + 6] = x6
	xrt_f[b + 7] = x7
	xrt_f[b + 8] = x8
	xrt_f[b + 9] = x9
	xrt_f[b + 10] = x10
	xrt_n = xrt_n + 1

# A folded load of the accumulator: op[0..oplen) with REX.W in w, the
# esp-relative displacement made real.
void xrt_add_load(int start, int w, int oplen, char* op, int base, int index, int scale, int disp):
	if ((ers_count == 0) || (seg_override != 0)): return
	if (base == 4): disp = disp - ers_bias()
	xrt_add(start, 3, 0, w, oplen, cast(int, op), base, index, scale, disp)

# The register shuttle's 'op eax,X' (X a constant, a word local or a
# register); a parked word read as X is the register of an outer park,
# left unrecorded (a gap).
void xrt_add_alu(int start, int ext, int kind, int value, int disp, int reg):
	if (ers_count == 0): return
	if (kind == 1): xrt_add(start, 4, 0, ext, 1, value, 0, 0, 0, 0)
	elif (kind == 3): xrt_add(start, 4, 0, ext, 3, reg, 0, 0, 0, 0)
	elif (ers_slot_reg(disp) == 0): xrt_add(start, 5, 0, ext, 0, 0, 4, -1, 1, disp - ers_bias())

void arm64_promote_acc(int instruction);

############################ register-resident locals ###########################
# Function-scoped promotion of word-sized locals into callee-saved
# registers (docs/projects/register_allocation_pgo.md §2.2, unit R2):
# x64 r12-r15, x86 esi/edi. The state is in code_generator/code_emitter.w
# (reg_lvalue note, regalloc_* prologue masks), the decision in
# compiler/regalloc_scan.w. These are the x86-family emitters: the
# register moves the note's consumers emit, the prologue pushes and the
# epilogue pops. (The stack-slot assertion that keeps every path off a
# promoted local's never-updated stack word is regalloc_slot_assert in
# regalloc_scan.w, called by the slot-addressing grammar helpers: the raw
# [esp+disp] emitters here also serve pushes stack_pos does not track,
# so a displacement alone does not name a slot.)

# 1 when the register lvalue note is current: the accumulator "holds" the
# address of a register-resident local.
int regalloc_note_current():
	if (reg_lvalue_end == 0): return 0
	return reg_lvalue_end == codepos

# Consume the note: returns the register, clearing the note.
int regalloc_note_take():
	int r = reg_lvalue
	reg_lvalue_end = 0
	return r

# The narrow-register table (unit A8, docs/projects/codegen_gap_plan.md
# §2.7): the kind of value a promoted register holds, 0 a word, 1 a
# uint32 (zero-extended), 2 an int32 (sign-extended), from the masks in
# code_emitter.w. The decision side (compiler/regalloc_scan.w) binds a
# register when it hands it to a symbol and releases it with the
# symbol; the writers below (mov_reg_eax, regalloc_reg_store, the
# frame-home loads, the for-loop steps) ask here and emit the 32-bit
# forms, so the register holds exactly what the memory path's
# movsxd/mov load would have promoted. x86-32 binds nothing: its
# 32-bit register is the word.
int regalloc_reg_kind(int r):
	if (word_size != 8): return 0
	if ((regalloc_zx_mask >> r) & 1): return 1
	if ((regalloc_sx_mask >> r) & 1): return 2
	return 0

void regalloc_reg_bind(int r, int kind):
	regalloc_zx_mask = regalloc_zx_mask & ~(1 << r)
	regalloc_sx_mask = regalloc_sx_mask & ~(1 << r)
	if (kind == 1): regalloc_zx_mask = regalloc_zx_mask | (1 << r)
	if (kind == 2): regalloc_sx_mask = regalloc_sx_mask | (1 << r)

void regalloc_reg_unbind_all():
	regalloc_zx_mask = 0
	regalloc_sx_mask = 0

# A REX prefix with REX.W when wide, REX.R for the reg field and REX.B
# for the r/m field; nothing when no bit is set, nothing on x86. The
# 32-bit forms of the narrow registers (wide 0: 'add r12d,1' is
# 41 83 c4 01) and the word forms (wide 1) share every encoder below.
void emit_rex(int wide, int reg, int rm):
	if (word_size != 8): return
	int rex = 0x40
	if (wide): rex = rex | 8
	if (reg >= 8): rex = rex | 4
	if (rm >= 8): rex = rex | 1
	if (rex != 0x40): emit_int8(rex)

/* movsxd R,R32 (REX.W+R+B 63 /r): re-extend an int32 register after a
   32-bit in-place operation */
void regalloc_reg_sx(int r):
	emit_rex(1, r, r)
	emit(1, c"\x63")
	emit_int8(0xc0 | ((r & 7) << 3) | (r & 7))

# REX prefix for one extended register (r8-r15) in the r/m field (REX.B)
# or the reg field (REX.R), with REX.W set.
void emit_rex_w_b(int r):
	if (r >= 8): emit(1, c"\x49")
	else: emit(1, c"\x48")

void emit_rex_w_r(int r):
	if (r >= 8): emit(1, c"\x4c")
	else: emit(1, c"\x48")

/* mov eax,R (x86: 89 /r with eax as r/m; x64: REX.W[+R] 89 /r) */
void mov_eax_reg(int r):
	regload_note_start = codepos
	if (target_isa == 1):
		arm64_mov_reg_reg(0, r)   # mov x0,xR
		regload_note_end = codepos
		regload_note_reg = r
		return
	if (word_size == 8): emit_rex_w_r(r)
	emit(1, c"\x89")
	emit_int8(0xc0 | ((r & 7) << 3))
	regload_note_end = codepos
	regload_note_reg = r
	if (ers_count != 0): xrt_add(regload_note_start, 1, 0, r, 0, 0, 0, 0, 0, 0)

/* mov R,eax -- or, for a narrow register (A8), 'mov R32,eax' (89 /r
   without REX.W: the 32-bit write zero-extends) for a uint32 and
   'movsxd R,eax' (REX.W 63 /r) for an int32, the truncating store and
   the extending load of the memory path in one instruction */
void mov_reg_eax(int r):
	if (target_isa == 1):
		arm64_mov_reg_reg(r, 0)   # mov xR,x0
		return
	int kind = regalloc_reg_kind(r)
	if (kind == 1):
		emit_rex(0, 0, r)
		emit(1, c"\x89")
		emit_int8(0xc0 | (r & 7))
		return
	if (kind == 2):
		emit_rex(1, r, 0)
		emit(1, c"\x63")
		emit_int8(0xc0 | ((r & 7) << 3))
		return
	if (word_size == 8): emit_rex_w_b(r)
	emit(1, c"\x89")
	emit_int8(0xc0 | (r & 7))

/* push R / pop R (41 prefix for r8-r15) */
void push_reg(int r):
	if (r >= 8): emit(1, c"\x41")
	emit_int8(0x50 | (r & 7))

void pop_reg(int r):
	if (r >= 8): emit(1, c"\x41")
	emit_int8(0x58 | (r & 7))

/* add R,imm8 (sign-extended): 83 /0 ib; a narrow register takes the
   32-bit form (and re-extends when signed), like every writer here */
void add_reg_int8(int r, int v):
	if (target_isa == 1):
		arm64_add_reg_imm(r, r, v)
		return
	int kind = regalloc_reg_kind(r)
	emit_rex(kind == 0, 0, r)
	emit(1, c"\x83")
	emit_int8(0xc0 | (r & 7))
	emit_int8(v)
	if (kind == 2): regalloc_reg_sx(r)

/* add R,eax: 01 /r with R as r/m */
void add_reg_eax(int r):
	if (target_isa == 1):
		arm64_add_reg_reg(r, r, 0)   # add xR,xR,x0
		return
	int kind = regalloc_reg_kind(r)
	emit_rex(kind == 0, 0, r)
	emit(1, c"\x01")
	emit_int8(0xc0 | (r & 7))
	if (kind == 2): regalloc_reg_sx(r)

/* mov ebx,R (89 /r with ebx as r/m) */
void mov_ebx_reg(int r):
	if (word_size == 8): emit_rex_w_r(r)
	emit(1, c"\x89")
	emit_int8(0xc3 | ((r & 7) << 3))

/* mov R,ebx (89 /r with R as r/m, ebx in the reg field) */
void mov_reg_ebx(int r):
	if (word_size == 8): emit_rex_w_b(r)
	emit(1, c"\x89")
	emit_int8(0xd8 | (r & 7))

/* mov eax,R without the regload note: a parked word read back into the
   accumulator, whose register no fold may keep using (A3) */
void mov_eax_reg_quiet(int r):
	if (word_size == 8): emit_rex_w_r(r)
	emit(1, c"\x89")
	emit_int8(0xc0 | ((r & 7) << 3))

# REX.W with REX.R for the reg field and REX.B for the r/m field, x64 only.
void emit_rex_w_rb(int reg, int rm):
	if (word_size != 8): return
	int rex = 0x48
	if (reg >= 8): rex = rex | 4
	if (rm >= 8): rex = rex | 1
	emit_int8(rex)

/* mov D,S (any two word registers) */
void mov_reg_reg(int dst, int src):
	emit_rex_w_rb(src, dst)
	emit(1, c"\x89")
	emit_int8(0xc0 | ((src & 7) << 3) | (dst & 7))

/* mov R,imm: B8+r id (zero-extending on x64), REX.W C7 /0 id for a
   negative value, movabs for the rest */
void mov_reg_imm(int r, int v):
	if ((word_size == 8) && ((v >> 31) == -1)):
		emit_rex_w_b(r)
		emit(1, c"\xc7")
		emit_int8(0xc0 | (r & 7))
		emit_int32(v)
		return
	if ((word_size == 8) && ((v >> 31) != 0)):
		emit_rex_w_b(r)
		emit_int8(0xb8 | (r & 7))
		emit_int64(v)
		return
	if (r >= 8): emit(1, c"\x41")
	emit_int8(0xb8 | (r & 7))
	emit_int32(v)

# The register-operand ALU forms (R3). ext is the ModRM /n extension of
# the 81/83 immediate group (0 add, 1 or, 4 and, 5 sub, 6 xor, 7 cmp);
# 8 stands for imul, which has its own opcodes. dst is any register
# (0 = eax); the x64 forms carry REX.W.

/* op dst,imm: 83 /ext ib when the immediate fits a signed byte, the
   short eax form (05/0d/25/2d/35/3d id) for eax, 81 /ext id otherwise;
   imul dst,dst,imm is 6b/69 /r. wide 0 is the 32-bit form (A8: the
   in-place operation on a narrow register), wide 1 the word form. */
void emit_alu_reg_imm_w(int wide, int ext, int dst, int v):
	int fits8 = (v >= -128) && (v <= 127)
	if (ext == 8):
		# always the imm32 form (69): libs/asm decodes no 6b
		emit_rex(wide, dst, dst)
		emit_int8(0x69)
		emit_int8(0xc0 | ((dst & 7) << 3) | (dst & 7))
		emit_int32(v)
		return
	emit_rex(wide, 0, dst)
	if (fits8):
		emit_int8(0x83)
		emit_int8(0xc0 | (ext << 3) | (dst & 7))
		emit_int8(v)
		return
	if (dst == 0):
		emit_int8(0x05 | (ext << 3))
		emit_int32(v)
		return
	emit_int8(0x81)
	emit_int8(0xc0 | (ext << 3) | (dst & 7))
	emit_int32(v)

void emit_alu_reg_imm(int ext, int dst, int v):
	emit_alu_reg_imm_w(1, ext, dst, v)

/* The 'op r32, r/m32' opcode of an extension: add 03, or 0b, and 23,
   sub 2b, xor 33, cmp 3b (each 8*ext + 3). */
void emit_alu_rm_opcode(int ext):
	if (ext == 8): emit(2, c"\x0f\xaf")
	else: emit_int8(0x03 | (ext << 3))

/* op dst,src (register source): the 'r/m, reg' form (01/09/21/29/31/39,
   dst in r/m) that libs/asm's encoder picks for two registers, so the
   asm_x64_test encode identity holds; imul has only its 'reg, r/m' form. */
void emit_alu_reg_reg_w(int wide, int ext, int dst, int src):
	if (ext == 8):
		emit_rex(wide, dst, src)
		emit(2, c"\x0f\xaf")
		emit_int8(0xc0 | ((dst & 7) << 3) | (src & 7))
		return
	emit_rex(wide, src, dst)
	emit_int8(0x01 | (ext << 3))
	emit_int8(0xc0 | ((src & 7) << 3) | (dst & 7))

void emit_alu_reg_reg(int ext, int dst, int src):
	emit_alu_reg_reg_w(1, ext, dst, src)

/* op dst,[esp+disp]; a parked word is the register itself (A3), at the
   same width (A8: a narrow register's in-place fold reads its low half) */
void emit_alu_reg_esp_w(int wide, int ext, int dst, int disp):
	int r = ers_slot_reg(disp)
	if (r != 0):
		emit_alu_reg_reg_w(wide, ext, dst, r)
		return
	disp = esp_disp(disp)
	emit_rex(wide, dst, 0)
	emit_alu_rm_opcode(ext)
	if ((disp >= -128) && (disp <= 127)):
		emit_int8(0x44 | ((dst & 7) << 3))
		emit_int8(0x24)
		emit_int8(disp)
	else:
		emit_int8(0x84 | ((dst & 7) << 3))
		emit_int8(0x24)
		emit_int32(disp)

/* add eax,R: the register-base fold of a subscript (A1,
   docs/projects/codegen_gap_plan.md §2.1): the base of 'p[i]' lives in
   R, so the scaled index in eax gets it added directly instead of
   through a parked copy ('push eax; ...; pop ebx; add eax,ebx'). The
   two-register ALU form emit_alu_reg_reg already carries the x64 REX
   bits for r8-r15. */
void add_eax_reg(int r):
	if (target_isa == 1):
		arm64_add_reg_reg(0, 0, r)   # add x0,x0,xR
		return
	emit_alu_reg_reg(0, 0, r)

# 'op dst,X' for the operand X a shuttle or binop note recorded (kind 1
# constant, 2 [esp+disp] word load, 3 register), at the word width or
# (wide 0) the 32-bit width: the low 32 bits of a sum, difference,
# product or bitwise result depend only on the low 32 bits of the
# operands, so the 32-bit form on a narrow register reads a word
# operand's low half and writes the truncated result the memory path
# would have stored.
void emit_alu_reg_x_w(int wide, int ext, int dst, int kind, int value, int disp, int reg):
	if (kind == 1): emit_alu_reg_imm_w(wide, ext, dst, value)
	elif (kind == 2): emit_alu_reg_esp_w(wide, ext, dst, disp)
	else: emit_alu_reg_reg_w(wide, ext, dst, reg)

void emit_alu_reg_x(int ext, int dst, int kind, int value, int disp, int reg):
	emit_alu_reg_x_w(1, ext, dst, kind, value, disp, reg)

# --- the expression register stack's emitters (A3; the state and the
# queries are at the top of the file) ---------------------------------
void push_eax();
void emit_mem_insn(int w, int oplen, char* op, int reg, int base, int index, int scale, int disp);
int memload_is_word();

# Push every parked register, oldest first: the real stack then holds
# exactly the words stack_pos describes.
void ers_spill_all():
	if (ers_count == 0): return
	# a trap path's call never returns (K2): the parks stay registers
	if (call_noreturn_cold == 2): return
	ers_spill_prev_end = ers_spill_end
	ers_spill_start = codepos
	int i = 0
	while (i < ers_count):
		ers_spill_reg[i] = ers_reg[i]
		ers_spill_at[i] = ers_start[i]
		push_reg(ers_reg[i])
		i = i + 1
	ers_spill_count = ers_count
	ers_spills = ers_spills + ers_count
	ers_count = 0
	ers_used = 0
	ers_spill_end = codepos
	push_note_end = 0
	push_imm_end = 0

# The next register of the sequence, 0 when none is free.
int ers_pick():
	int mask = 6   # ecx, edx
	if (word_size == 8): mask = mask | 0xf00   # r8-r11
	if (ers_hazard): mask = mask & ~6
	mask = mask & ~regalloc_loop_owned
	mask = mask & ~ers_used
	int r = 1
	while (r < 12):
		if (mask & (1 << r)): return r
		r = r + 1
	return 0

# The current load note is the plain word-sized 'mov eax,[esp+disp]'
# (not a narrow, extending load).
int load_note_is_word():
	if (word_size == 8):
		if (load_note_oplen != 2): return 0
		if ((load_note_op[0] & 255) != 0x48): return 0
		return (load_note_op[1] & 255) == 0x8b
	if (load_note_oplen != 1): return 0
	return (load_note_op[0] & 255) == 0x8b

# The top word into eax: 'mov eax,R' for a parked one, else 'pop eax'.
void ers_pop_eax():
	int r = ers_pop_top()
	if (r != 0): mov_eax_reg_quiet(r)
	else: emit(1, c"\x58")

# The top word into ebx, noted: 'mov ebx,R' for a parked one (the
# ebxreg note), else 'pop ebx'.
void ers_pop_ebx():
	int r = ers_pop_top()
	if (r != 0):
		ebxreg_start = codepos
		mov_ebx_reg(r)
		ebxreg_end = codepos
		ebxreg_reg = r
		xrt_pop_end = codepos
		xrt_pop_index = ers_count
	else: emit(1, c"\x5b")

# A word's register into ebx, NOT noted (the mov_ebx_esp* twins): the
# word stays parked, and the callers of those twins go on using ebx
# after the store or operator that follows.
void ers_mov_ebx_reg(int r):
	mov_ebx_reg(r)

# --- operand retargeting (O6; the state and the recorders are at the top
# of the file) ---------------------------------------------------------
void emit_rex_mem(int w, int reg, int index, int base);
void emit_mem_modrm(int reg, int base, int index, int scale, int disp);

# A recorded register with the accumulator (0) mapped to t.
int xrt_map(int q, int t):
	if (q == 0): return t
	return q

# The logical displacement the emitters take for a recorded real one.
int xrt_disp(int base, int disp):
	if (base == 4): return disp + ers_bias()
	return disp

# 'op d,[mem]' at the word width (ext as for emit_alu_reg_x, 8 imul).
void xrt_alu_mem(int ext, int d, int base, int index, int scale, int disp):
	emit_rex_mem(1, d, index, base)
	emit_alu_rm_opcode(ext)
	emit_mem_modrm(d, base, index, scale, xrt_disp(base, disp))

# 'mov d,imm' (xor for zero, as mov_eax_int32 does).
void xrt_mov_imm(int d, int v):
	if (v == 0):
		emit_rex(0, d, d)
		emit_int8(0x31)
		emit_int8(0xc0 | ((d & 7) << 3) | (d & 7))
	else: mov_reg_imm(d, v)

# Re-emit the copied entry at xrt_c[b] with the accumulator mapped to t,
# recording it again (it may belong to an outer park's trace).
void xrt_emit(int b, int t):
	int kind = xrt_c[b + 2]
	int d = xrt_map(xrt_c[b + 3], t)
	int x4 = xrt_c[b + 4]
	int x5 = xrt_c[b + 5]
	int x6 = xrt_c[b + 6]
	int x7 = xrt_c[b + 7]
	int x8 = xrt_c[b + 8]
	int x9 = xrt_c[b + 9]
	int x10 = xrt_c[b + 10]
	int start = codepos
	if (kind == 1):
		x4 = xrt_map(x4, t)
		mov_reg_reg(d, x4)
	elif (kind == 2): xrt_mov_imm(d, x4)
	elif (kind == 3):
		x7 = xrt_map(x7, t)
		if (x8 == 0): x8 = t
		emit_mem_insn(x4, x5, cast(char*, x6), d, x7, x8, x9, xrt_disp(x7, x10))
	elif (kind == 4):
		if (x5 == 1): emit_alu_reg_imm_w(1, x4, d, x6)
		else:
			x6 = xrt_map(x6, t)
			emit_alu_reg_reg_w(1, x4, d, x6)
	elif (kind == 5):
		x7 = xrt_map(x7, t)
		if (x8 == 0): x8 = t
		xrt_alu_mem(x4, d, x7, x8, x9, x10)
	elif (kind == 6):
		emit_rex(x4, 0, d)
		if (x7):
			emit_int8(0xd1)
			emit_int8(0xc0 | (x5 << 3) | (d & 7))
		else:
			emit_int8(0xc1)
			emit_int8(0xc0 | (x5 << 3) | (d & 7))
			emit_int8(x6)
	else:
		emit_rex(1, 0, d)
		emit_int8(0xf7)
		emit_int8(0xc0 | (x4 << 3) | (d & 7))
	xrt_add(start, kind, d, x4, x5, x6, x7, x8, x9, x10)

# A register the trace reads: the accumulator only once the trace has
# written it, never the park's register or ebx.
int xrt_read_ok(int q, int defined, int r):
	if (q == 0): return defined
	return (q != r) && (q != 3)

# The copied trace (n entries) is one the retarget can re-emit: it
# writes the accumulator before reading it and ends with its value
# there, and it neither reads nor writes the park's register r, ebx or
# the register avoid (a folded park's source, 0 for none).
int xrt_trace_ok(int n, int r, int avoid):
	int defined = 0
	int i = 0
	while (i < n):
		int b = i * 12
		int kind = xrt_c[b + 2]
		int d = xrt_c[b + 3]
		if ((d == r) || (d == 3) || (d == 4)): return 0
		if ((d != 0) && (d == avoid)): return 0
		int acc = d == 0
		if (kind == 1):
			if (xrt_read_ok(xrt_c[b + 4], defined, r) == 0): return 0
		elif (kind == 3):
			if (xrt_read_ok(xrt_c[b + 7], defined, r) == 0): return 0
			if ((xrt_c[b + 8] >= 0) && (xrt_read_ok(xrt_c[b + 8], defined, r) == 0)): return 0
		elif (kind != 2):
			# the in-place forms read their destination
			if (acc && (defined == 0)): return 0
			if ((kind == 4) || (kind == 5)):
				int ext = xrt_c[b + 4]
				if ((ext != 0) && (ext != 1) && (ext != 4) && (ext != 5) && (ext != 6) && (ext != 8)): return 0
			if ((kind == 4) && (xrt_c[b + 5] == 3) && (xrt_read_ok(xrt_c[b + 6], defined, r) == 0)): return 0
			if (kind == 5):
				if (xrt_read_ok(xrt_c[b + 7], defined, r) == 0): return 0
				if ((xrt_c[b + 8] >= 0) && (xrt_read_ok(xrt_c[b + 8], defined, r) == 0)): return 0
		if (acc): defined = 1
		i = i + 1
	return defined

# The last copied entry can be the operator's source operand itself: a
# word load into the accumulator. (A right operand that is one register
# read or one constant never gets here: pop_ebx's shuttle takes it.)
int xrt_last_folds(int b):
	if ((xrt_c[b + 3] != 0) || (xrt_c[b + 2] != 3)): return 0
	if ((xrt_c[b + 4] != (word_size == 8)) || (xrt_c[b + 5] != 1)): return 0
	char* op = cast(char*, xrt_c[b + 6])
	return (op[0] & 255) == 0x8b

# An operator 'op eax,X' just emitted from start: record it, and note it
# as the binop R3's store folds know (X a register, kind 3, or a
# constant, kind 1; eax held the left operand at start).
void xrt_note_op(int start, int ext, int kind, int x):
	xrt_add(start, 4, 0, ext, kind, x, 0, 0, 0, 0)
	binop_start = start
	binop_end = codepos
	binop_op = ext
	binop_left_reg = 0
	binop_kind = kind
	binop_value = 0
	binop_disp = 0
	binop_reg = 0
	if (kind == 1): binop_value = x
	else: binop_reg = x

# The operator 'op eax,[mem]' (ext as for emit_alu_reg_x; 7 cmp) with
# [mem] the folded last entry's operand at xrt_c[b], its accumulator
# mapped to r; recorded unless it is a compare.
void xrt_emit_op_last(int ext, int b, int r):
	int start = codepos
	int base = xrt_map(xrt_c[b + 7], r)
	int index = xrt_c[b + 8]
	if (index == 0): index = r
	xrt_alu_mem(ext, 0, base, index, xrt_c[b + 9], xrt_c[b + 10])
	if (ext != 7): xrt_add(start, 5, 0, ext, 0, 0, base, index, xrt_c[b + 9], xrt_c[b + 10])

# The consumer: the operator ext (emit_alu_reg_x's /n: 0 add, 1 or, 4
# and, 5 sub, 6 xor, 8 imul; 7 a compare, whose flags the caller turns
# into a value or a branch) pops the park the ebxreg note names, and the
# right operand's bytes are exactly the recorded trace after the park:
# re-emit them retargeted (see the section comment at the top of the
# file). Returns 1 when it emitted the operator, 0 to keep the A3 form.
int xrt_consume(int ext):
	if (xrt_n == 0): return 0
	if ((xrt_pop_end != ebxreg_end) || (ebxreg_end != codepos)): return 0
	int k = xrt_pop_index
	int r = ebxreg_reg
	if ((ers_count != k) || (ers_reg[k] != r) || (ers_xrt_reg[k] != r)): return 0
	int park = ers_start[k]
	if (ers_xrt_start[k] != park): return 0
	int anchor = ers_xrt_anchor[k]
	int stop = ebxreg_start
	if (anchor >= stop): return 0
	if ((ers_spill_end != 0) && (park <= ers_spill_end)): return 0
	# the entries from the anchor must cover [anchor, stop) exactly
	int j = xrt_n
	while ((j > 0) && (xrt_f[(j - 1) * 12] >= anchor)): j = j - 1
	if (j == xrt_n): return 0
	int pos = anchor
	int i = j
	while (i < xrt_n):
		if (xrt_f[i * 12] != pos): return 0
		pos = xrt_f[i * 12 + 1]
		i = i + 1
	if (pos != stop): return 0
	int n = xrt_n - j
	i = 0
	while (i < n * 12):
		xrt_c[i] = xrt_f[j * 12 + i]
		i = i + 1
	int form = ers_xrt_form[k]
	int a = ers_xrt_a[k]
	int fi = ers_xrt_b[k]
	int fs = ers_xrt_c[k]
	int fd = ers_xrt_d[k]
	int avoid = 0
	if (form == 1): avoid = a
	if ((form == 4) && ((a == 3) || (fi == 3))): return 0
	if (xrt_trace_ok(n, r, avoid) == 0): return 0
	int commutative = (ext == 0) || (ext == 1) || (ext == 4) || (ext == 6) || (ext == 8)
	int swap = 0
	if ((form == 1) && (commutative || (ext == 7))): swap = 1
	if (((form == 2) || (form == 3)) && commutative): swap = 1
	if ((form == 4) && commutative && (a != 0) && (fi != 0)): swap = 1
	peep_rollback(park)
	xrt_retargets = xrt_retargets + 1
	int start = 0
	if (swap):
		# the right operand in eax as before, the left operand read
		# where the park got it from
		i = 0
		while (i < n):
			xrt_emit(i * 12, 0)
			i = i + 1
		start = codepos
		if (form == 1):
			if (ext == 7): emit_alu_reg_reg(7, a, 0)
			else:
				emit_alu_reg_reg(ext, 0, a)
				xrt_note_op(start, ext, 3, a)
		elif (form == 2):
			emit_alu_reg_imm_w(1, ext, 0, a)
			xrt_note_op(start, ext, 1, a)
		elif (form == 3):
			xrt_alu_mem(ext, 0, 4, -1, 1, a)
			xrt_add(start, 5, 0, ext, 0, 0, 4, -1, 1, a)
		else:
			xrt_alu_mem(ext, 0, a, fi, fs, fd)
			xrt_add(start, 5, 0, ext, 0, 0, a, fi, fs, fd)
		return 1
	# the left operand into eax (a folded park's one instruction), the
	# right one into r
	start = codepos
	if (form == 1):
		mov_reg_reg(0, a)
		xrt_add(start, 1, 0, a, 0, 0, 0, 0, 0, 0)
	elif (form == 2):
		xrt_mov_imm(0, a)
		xrt_add(start, 2, 0, a, 0, 0, 0, 0, 0, 0)
	elif (form == 3):
		emit_mem_insn(1, 1, c"\x8b", 0, 4, -1, 1, xrt_disp(4, a))
		xrt_add(start, 3, 0, 1, 1, cast(int, c"\x8b"), 4, -1, 1, a)
	elif (form == 4):
		emit_mem_insn(1, 1, c"\x8b", 0, a, fi, fs, xrt_disp(a, fd))
		xrt_add(start, 3, 0, 1, 1, cast(int, c"\x8b"), a, fi, fs, fd)
	int last = (n - 1) * 12
	int folds = xrt_last_folds(last)
	int count = n
	if (folds): count = n - 1
	i = 0
	while (i < count):
		xrt_emit(i * 12, r)
		i = i + 1
	if (folds):
		xrt_emit_op_last(ext, last, r)
		return 1
	start = codepos
	emit_alu_reg_reg(ext, 0, r)
	if (ext != 7): xrt_add(start, 4, 0, ext, 3, r, 0, 0, 0, 0)
	return 1

# An ALU operator whose right operand is in eax and whose left one is
# the register ebx was just loaded from: 'op eax,R' (the commutative
# forms and imul), 'sub R,eax; mov eax,R' for the difference, noted as
# a binop (kind 3) so a compound store can fold it. Returns 1 when it
# emitted the operator, 0 when the note is not current.
int ebxreg_alu(int ext):
	if (ebxreg_current() == 0): return 0
	if (xrt_consume(ext)): return 1
	int r = ebxreg_reg
	peep_rollback(ebxreg_start)
	int start = codepos
	if (ext == 5):
		emit_alu_reg_reg(5, r, 0)
		mov_eax_reg_quiet(r)
		return 1
	emit_alu_reg_reg(ext, 0, r)
	binop_start = start
	binop_end = codepos
	binop_op = ext
	binop_left_reg = 0
	binop_kind = 3
	binop_value = 0
	binop_disp = 0
	binop_reg = r
	return 1

/* mov R,[ebp+disp] / mov [ebp+disp],R (8b / 89 /r, ebp base, no SIB):
   the loop-scoped register loads, write-backs and call spills (R3,
   compiler/regalloc_scan.w), addressed from the frame pointer so no
   push or pop between them matters. */
void emit_ebp_disp_modrm(int r, int disp):
	if ((disp >= -128) && (disp <= 127)):
		emit_int8(0x45 | ((r & 7) << 3))
		emit_int8(disp)
	else:
		emit_int8(0x85 | ((r & 7) << 3))
		emit_int32(disp)

void mov_reg_ebp_disp(int r, int disp):
	if (target_isa == 1):
		arm64_fp_word(1, r, disp)   # ldr xR,[x29,#disp]
		return
	# A narrow register (A8) loads its home at the width the memory
	# path reads it: 'mov R32,[ebp+disp]' zero-extends a uint32,
	# 'movsxd R,[ebp+disp]' sign-extends an int32 (the word's high half
	# is stale after a 32-bit store, exactly as for a stack read)
	int kind = regalloc_reg_kind(r)
	if (kind == 2):
		emit_rex(1, r, 0)
		emit(1, c"\x63")
		emit_ebp_disp_modrm(r, disp)
		return
	if (kind == 1): emit_rex(0, r, 0)
	elif (word_size == 8): emit_rex_w_r(r)
	emit(1, c"\x8b")
	emit_ebp_disp_modrm(r, disp)

void mov_ebp_disp_reg(int r, int disp):
	if (target_isa == 1):
		arm64_fp_word(0, r, disp)   # str xR,[x29,#disp]
		return
	if (word_size == 8): emit_rex_w_r(r)
	emit(1, c"\x89")
	emit_ebp_disp_modrm(r, disp)

# Loop-scoped allocation is on for the current function (the scan found
# no goto/label/defer and at least one loop); set with the pending mask.
int regalloc_loops_ok
void regalloc_call_spill();    /* compiler/regalloc_scan.w */
void regalloc_call_reload();
# A sequence below writes ecx or edx (the shift count, the division's
# high half, the limb and bit intrinsics' temporaries): on x86 a loop
# may own them (A9, compiler/regalloc_scan.w's rl_target_mask), so the
# emitter parks the owned one in its home around the sequence
# (regalloc_hazard_spill / _reload, nothing when no loop owns any) --
# the fallback for a loop the scan could not see the hazard in (a
# shift-by-constant whose fold fails, an inlined body). A sequence
# whose ecx lives across grammar-emitted operands (mov_ecx_eax before
# the limb intrinsics' pointer, the atomic cas) cannot be bracketed and
# asserts instead (regalloc_hazard_assert): the scan marks every such
# intrinsic as a call, so this is fail-closed, not a path. Each site
# also counts for the inline table (inline_clobber_count), so a body
# that clobbers them never passes as a leaf a loop may own registers
# across (compiler/inline_table.w, inline_name_is_leaf).
void regalloc_hazard_spill(int mask);
void regalloc_hazard_reload(int mask);
void regalloc_hazard_assert(int mask);
void rl_hazard_begin(int mask):
	inline_clobber_count = inline_clobber_count + 1
	regalloc_hazard_spill(mask)
void rl_hazard_end(int mask):
	regalloc_hazard_reload(mask)
void alu_idiv_x86(int remainder);
void alu_udiv_x86(int remainder);

/* lea esp,[ebp-disp8] */
void lea_esp_ebp_minus(int disp):
	emit_x64_opcode()
	emit(2, c"\x8d\x65")
	emit_int8(0 - disp)

# The prologue's share: right after 'push ebp ; mov ebp,esp', push the
# registers the pre-scan asked for (regalloc_pending_mask), making them
# the current function's saved set. Called by be_function_prologue on the
# x86 path only; the pending mask is only ever set for that path.
# 'sub esp,W*n' (the parameters' homes of unit O5); nothing for 0.
void sub_rsp_words(int n):
	if (n == 0): return;
	emit_x64_opcode()
	emit(2, c"\x83\xec")
	emit_int8(n << word_size_log2)

void regalloc_prologue_args();   /* compiler/regalloc_scan.w: the argument loads (A1) */
void regalloc_fn_region_enter(); /* compiler/regalloc_scan.w: the function region (O2) */
void regalloc_prologue_emit():
	int mask = regalloc_pending_mask
	regalloc_pending_mask = 0
	regalloc_saved_mask = 0
	regalloc_saved_count = 0
	regalloc_active = 0
	if (regalloc_loops_ok): regalloc_active = 1
	if (mask == 0):
		sub_rsp_words(rg_homes)
		regalloc_fn_region_enter()
		return
	regalloc_active = 1
	# arm64 (#801): stp/str pairs below the frame record
	if (target_isa == 1): regalloc_saved_count = arm64_regalloc_save(mask)
	else:
		int r = 0
		while (r < 16):
			if (mask & (1 << r)):
				push_reg(r)
				regalloc_saved_count = regalloc_saved_count + 1
			r = r + 1
	regalloc_saved_mask = mask
	sub_rsp_words(rg_homes)
	regalloc_prologue_args()
	regalloc_fn_region_enter()

# The framed return of a function whose prologue pushed registers:
# 'lea esp,[ebp-W*saved] ; pop ... ; pop ebp' replaces 'leave'. Callers
# emit the ret. Returns 1 when it emitted the frame teardown, 0 when the
# function saved nothing (the caller emits 'leave').
int regalloc_epilogue_emit():
	if (regalloc_saved_count == 0): return 0
	lea_esp_ebp_minus(regalloc_saved_count << word_size_log2)
	int r = 15
	while (r >= 0):
		if (regalloc_saved_mask & (1 << r)): pop_reg(r)
		r = r - 1
	return 1

# ModRM+SIB(+disp) for [esp+disp] with eax in the reg field; disp8 when
# it fits. disp is logical (the word stack_pos describes): the parked
# words above it come off here (A3).
void emit_eax_esp_disp(int disp):
	disp = esp_disp(disp)
	if ((disp >= -128) && (disp <= 127)):
		emit(2, c"\x44\x24")
		emit_int8(disp)
		return
	emit(2, c"\x84\x24")
	emit_int32(disp)

# A load of [esp+disp] into eax whose opcode bytes (prefixes included) are
# op[0..oplen). Noted so pop_ebx can re-emit it at another displacement.
# A parked word (A3) is read from its register, unnoted: the register
# is not a local's, so no fold may keep using it as a base or an index.
void emit_esp_load(int oplen, char* op, int disp):
	int r = ers_slot_reg(disp)
	if (r != 0):
		if ((op[oplen - 1] & 255) != 0x8b): ers_internal(c"word read at a narrow width")
		mov_eax_reg_quiet(r)
		return
	int start = codepos
	emit(oplen, op)
	emit_eax_esp_disp(disp)
	load_note_start = start
	load_note_end = codepos
	load_note_disp = disp
	load_note_op = op
	load_note_oplen = oplen
	if (ers_count != 0):
		# on x64 the REX.W byte leads the opcode bytes here
		if ((word_size == 8) && ((op[0] & 255) == 0x48)): xrt_add_load(start, 1, oplen - 1, op + 1, 4, -1, 1, disp)
		else: xrt_add_load(start, 0, oplen, op, 4, -1, 1, disp)

# Replace the current lea note with a direct [esp+disp] load. Callers have
# checked the note is current (lea_note_end != 0 && == codepos).
void lea_load_fold(int oplen, char* op):
	int disp = lea_note_disp
	peep_rollback(lea_note_start)
	emit_esp_load(oplen, op, disp)


############################ memory operands (A2) ############################
# Addressing modes (docs/projects/codegen_gap_plan.md §2.2, unit A2). The
# emitter's one data-addressing form was "compute the address into eax,
# then load [eax] / store [ebx]". The ADDRESS NOTE below describes an
# address the accumulator holds as a base register, an optional index
# register with a scale and a displacement -- [base + index*scale + disp]
# -- so the load or store that consumes it can address memory in one
# instruction with a ModRM/SIB operand instead. Who sets it:
#
# - a subscript whose base is register-resident (A1) or parked on the
#   stack (subscript_reg_base / subscript_stack_base, called from
#   grammar/postfix_expr.w's '[' and its retained twin): the index is a
#   constant (folded into the displacement), a register-resident local
#   (the SIB index), 'R +/- c' (index and displacement) or whatever eax
#   holds (eax as the index);
# - add_eax_int32, the field offset of 'p.f': a register-resident pointer
#   becomes 'lea eax,[R+off]', anything else keeps 'add eax,off' and is
#   noted as [eax+off]; a current note just grows its displacement, which
#   is how 'p.a.b' and 'a[i].f' compose.
#
# The bytes the note describes always leave the address in eax: 'lea
# eax,[...]' (or the 'add') is emitted, so a consumer that does not know
# the note -- '&a[i]', a struct element copied by address, every path on
# the other ISAs -- is correct by construction. A consumer that does
# (the promote_* loaders, the stores and compound stores of
# grammar/expression.w and grammar/increment.w through mem_lvalue_*
# below) rolls the bytes back and uses the operand directly, under the
# same contract as every other note here: valid only while nothing has
# been emitted since (addr_note_end == codepos), cleared by
# peep_rollback and be_notes_reset. Base 0 / index 0 mean "the value eax
# held before the noted bytes" (the two are never both 0), base 4 is
# esp (a stack local, from the lea note) and 3 is ebx (a popped base).
int addr_note_start
int addr_note_end
int addr_note_base
int addr_note_index    # -1: no index
int addr_note_scale
int addr_note_disp

# The folded memory load the loaders leave behind ('mov eax,[mem]',
# 'movsx eax,byte [mem]', ...): the compound store can turn 'load; op
# eax,X; store' into 'op [mem],X', and a comparison of the load against
# a constant into 'cmp [mem],imm' at the load's width (shuttle_cmp).
int memload_start
int memload_end
int memload_base
int memload_index
int memload_scale
int memload_disp
int memload_w          # REX.W (the word-sized load)
int memload_oplen
char* memload_op

void mov_ebx_esp_plus(int v);
void imul_eax_int32(int v);
void mov_eax_int(int v);
void pop_ebx();
void alu_add();

# REX prefix for an instruction with a memory operand: W for a 64-bit
# operand, R for an extended reg field, X for an extended SIB index and B
# for an extended base. Nothing when no bit is needed (the 32-bit forms,
# movzx/movsx, byte and short stores keep their REX-free encodings).
void emit_rex_mem(int w, int reg, int index, int base):
	if (seg_override != 0): emit_int8(seg_override)
	if (word_size != 8): return
	int rex = 0x40
	if (w): rex = rex | 8
	if (reg >= 8): rex = rex | 4
	if (index >= 8): rex = rex | 2
	if (base >= 8): rex = rex | 1
	if (rex != 0x40): emit_int8(rex)

# ModRM (+SIB, +disp8/disp32) for reg against [base + index*scale + disp].
# A base of esp/r12 needs the SIB form, ebp/r13 a displacement (mod 1 or
# 2) even when it is zero, and an SIB index field of 4 with REX.X clear
# means "no index", so esp can never be an index (W never uses it as a
# value register) while r12 can.
void emit_mem_modrm(int reg, int base, int index, int scale, int disp):
	# an esp base addresses a stack word by its logical displacement (A3)
	if (base == 4): disp = esp_disp(disp)
	int mod = 2
	if ((disp == 0) && ((base & 7) != 5)): mod = 0
	elif ((disp >= -128) && (disp <= 127)): mod = 1
	if ((index >= 0) || ((base & 7) == 4)):
		emit_int8((mod << 6) | ((reg & 7) << 3) | 4)
		int ss = 0
		if (scale == 2): ss = 1
		elif (scale == 4): ss = 2
		elif (scale == 8): ss = 3
		int idx = 4
		if (index >= 0): idx = index & 7
		emit_int8((ss << 6) | (idx << 3) | (base & 7))
	else: emit_int8((mod << 6) | ((reg & 7) << 3) | (base & 7))
	if (mod == 1): emit_int8(disp)
	elif (mod == 2): emit_int32(disp)

# REX + opcode bytes + memory ModRM.
void emit_mem_insn(int w, int oplen, char* op, int reg, int base, int index, int scale, int disp):
	emit_rex_mem(w, reg, index, base)
	emit(oplen, op)
	emit_mem_modrm(reg, base, index, scale, disp)

int scale_ok(int s):
	return (s == 1) || (s == 2) || (s == 4) || (s == 8)

# Leave eax = base + index*scale + disp (index -1: none) and note it.
# The eax-plus-displacement shape keeps the 'add eax,imm32' form
# add_eax_int32 always emitted (nothing for a zero displacement: the note
# is then empty, and its consumer rolls back nothing).
void addr_form(int base, int index, int scale, int disp):
	int start = codepos
	if ((base == 0) && (index < 0)):
		if (disp != 0):
			emit_x64_opcode()
			emit(1, c"\x05")
			emit_int32(disp)
	else: emit_mem_insn(word_size == 8, 1, c"\x8d", 0, base, index, scale, disp)
	if (addr_modes_disabled): return
	addr_note_start = start
	addr_note_end = codepos
	addr_note_base = base
	addr_note_index = index
	addr_note_scale = scale
	addr_note_disp = disp

# The loaders' consumer: replace the current address note with one load
# of its operand into eax (w: REX.W; op the opcode bytes), noting the
# load for the compound store and the byte compare.
void memload_note(int start, int base, int index, int scale, int disp, int w, int oplen, char* op):
	if (seg_override != 0): return
	memload_start = start
	memload_end = codepos
	memload_base = base
	memload_index = index
	memload_scale = scale
	memload_disp = disp
	memload_w = w
	memload_oplen = oplen
	memload_op = op

void addr_load_fold(int w, int oplen, char* op):
	int base = addr_note_base
	int index = addr_note_index
	int scale = addr_note_scale
	int disp = addr_note_disp
	peep_rollback(addr_note_start)
	int start = codepos
	emit_mem_insn(w, oplen, op, 0, base, index, scale, disp)
	memload_note(start, base, index, scale, disp, w, oplen, op)
	if (ers_count != 0): xrt_add_load(start, w, oplen, op, base, index, scale, disp)

# The plain '[eax]' load the loaders emit when no address note precedes
# them (a field at offset 0, a dereference): the same bytes, noted as
# the memload of [eax] (base 0: the address eax held before it) so a
# compare against a constant still folds (shuttle_cmp).
void plain_load(int w, int oplen, char* op):
	# O2: the address is a register's value ('mov eax,R' directly
	# before: a field at offset 0 or a dereference of a register-resident
	# pointer): load through the register, '[R]'
	if ((addr_modes_disabled == 0) && (regload_note_end != 0) && (regload_note_end == codepos)):
		int r = regload_note_reg
		peep_rollback(regload_note_start)
		int rstart = codepos
		emit_mem_insn(w, oplen, op, 0, r, -1, 1, 0)
		memload_note(rstart, r, -1, 1, 0, w, oplen, op)
		if (ers_count != 0): xrt_add_load(rstart, w, oplen, op, r, -1, 1, 0)
		return
	int start = codepos
	emit_mem_insn(w, oplen, op, 0, 0, -1, 1, 0)
	if (ers_count != 0): xrt_add_load(start, w, oplen, op, 0, -1, 1, 0)
	if (addr_modes_disabled): return
	memload_note(start, 0, -1, 1, 0, w, oplen, op)

# The folded load is the word-sized 'mov eax,[mem]'.
int memload_is_word():
	if (memload_oplen != 1): return 0
	if ((memload_op[0] & 255) != 0x8b): return 0
	if (word_size == 8): return memload_w
	return 1

# A displacement the disp32 field can hold: the compiler may be a 64-bit
# host folding offsets a 32-bit field cannot carry.
int disp_fits(int v):
	if (__word_size__ == 4): return 1
	return (v >= -2147483647 - 1) && (v <= 2147483647)

# --- the index of a subscript ------------------------------------------
# After the index expression ran (its first byte at index_start) and
# promote() put the index in eax, fold base register r and the element
# size into one address: a constant index becomes a displacement, a
# register-resident index ('mov eax,R2' was the whole expression) the
# SIB index, 'R2 +/- c' (R3's register fold, the binop note) index plus
# displacement, and anything else scales eax in the SIB byte, or by a
# shift for a power of two past 8, or by the imul for an odd size. Every
# shape ends in addr_form, so the load or store that follows folds it.
# The index shapes, tested against the index expression's first byte:
# a constant (the imm note), a register read (the regload note), 'R +/-
# c' (R3's binop note with a register left operand and a constant) and
# a word-sized local load (the load note). Each returns 1 when the
# index is that shape and fills index_reg / index_disp (the load's
# displacement for the last one).
int index_reg
int index_disp

int index_is_constant(int index_start, int size):
	if ((imm_note_end == 0) || (imm_note_end != codepos) || (imm_note_start != index_start)): return 0
	if (fold_mul_fits(imm_note_value, size) == 0): return 0
	index_disp = imm_note_value * size
	return disp_fits(index_disp)

int index_is_register(int index_start, int size):
	if (scale_ok(size) == 0): return 0
	if ((regload_note_end != 0) && (regload_note_end == codepos) && (regload_note_start == index_start)):
		index_reg = regload_note_reg
		index_disp = 0
		return 1
	if ((binop_end == 0) || (binop_end != codepos) || (binop_start != index_start)): return 0
	if ((binop_left_reg == 0) || (binop_kind != 1)): return 0
	if ((binop_op != 0) && (binop_op != 5)): return 0
	if (fold_mul_fits(binop_value, size) == 0): return 0
	index_disp = binop_value * size
	if (binop_op == 5): index_disp = 0 - index_disp
	if (disp_fits(index_disp) == 0): return 0
	index_reg = binop_left_reg
	return 1

int index_is_local_load(int index_start, int size):
	if (scale_ok(size) == 0): return 0
	if ((load_note_end == 0) || (load_note_end != codepos) || (load_note_start != index_start)): return 0
	if (load_note_disp < word_size): return 0
	if (word_size == 8):
		if ((load_note_oplen != 2) || ((load_note_op[0] & 255) != 0x48) || ((load_note_op[1] & 255) != 0x8b)): return 0
	elif ((load_note_oplen != 1) || ((load_note_op[0] & 255) != 0x8b)): return 0
	index_disp = load_note_disp
	return 1

# The index is in eax, computed by the bytes from index_start, and the
# base is register r (never eax): fold the two and the element size
# into one address. A scale the SIB byte cannot carry is a shift for a
# power of two, the imul otherwise.
void subscript_index_eax(int base, int size):
	if (scale_ok(size)):
		addr_form(base, 0, size, 0)
		return
	int k = 0
	int s = size
	while ((s > 1) && ((s & 1) == 0)):
		s = s >> 1
		k = k + 1
	if (s == 1):
		emit_x64_opcode()
		emit_int8(0xc1)
		emit_int8(0xe0)
		emit_int8(k)
	else: imul_eax_int32(size)
	addr_form(base, 0, 1, 0)

# The register-resident base of A1: nothing was pushed, the index ran
# from index_start.
void subscript_reg_base(int r, int size, int index_start):
	if (addr_modes_disabled):
		if (size > 1): imul_eax_int32(size)
		add_eax_reg(r)
		return
	if (size < 1): size = 1
	if (index_is_constant(index_start, size)):
		int disp = index_disp
		peep_rollback(index_start)
		addr_form(r, -1, 1, disp)
		return
	if (index_is_register(index_start, size)):
		int reg = index_reg
		int rdisp = index_disp
		peep_rollback(index_start)
		addr_form(r, reg, size, rdisp)
		return
	subscript_index_eax(r, size)

# The base is parked on the stack (binary1 pushed it directly before
# index_start). A one-instruction index -- constant, register, 'R +/- c'
# or a word-sized local load (through ebx) -- rolls the push back and
# addresses from eax (the base) directly; otherwise the base is popped
# into ebx and the index in eax is the SIB index. Either way the base's
# stack word is gone when this returns (the caller drops it from
# stack_pos).
# A park was rolled back by a fold that goes on using the accumulator
# as the left operand: a folded park (A3) never put the operand there,
# so its one instruction comes back (nothing for an ordinary park or
# push: eax still holds the value).
void push_left_restore():
	if (push_left_reg != 0):
		if (push_left_start == push_note_start): mov_eax_reg(push_left_reg)
	elif (push_left_kind == 1): mov_eax_int(push_left_value)
	elif (push_left_kind == 2):
		if (word_size == 8): emit_esp_load(2, c"\x48\x8b", push_left_disp)
		else: emit_esp_load(1, c"\x8b", push_left_disp)
	elif (push_left_kind == 4): emit_mem_insn(word_size == 8, 1, c"\x8b", 0, push_left_base, push_left_index, push_left_scale, push_left_disp)

void subscript_stack_base(int size, int index_start):
	if (addr_modes_disabled):
		if (size > 1): imul_eax_int32(size)
		pop_ebx()
		alu_add()
		return
	if (size < 1): size = 1
	if ((push_note_end != 0) && (push_note_end == index_start) && (push_note_start < index_start)):
		int push_start = push_note_start
		if (index_is_constant(index_start, size)):
			int disp = index_disp
			peep_rollback(push_start)
			push_left_restore()
			addr_form(0, -1, 1, disp)
			return
		if (index_is_register(index_start, size)):
			int reg = index_reg
			int rdisp = index_disp
			peep_rollback(push_start)
			push_left_restore()
			addr_form(0, reg, size, rdisp)
			return
		if (index_is_local_load(index_start, size)):
			int ldisp = index_disp - word_size
			peep_rollback(push_start)
			push_left_restore()
			mov_ebx_esp_plus(ldisp)
			addr_form(0, 3, size, 0)
			return
	# A parked base (A3) is the address's base register itself
	int r = ers_pop_top()
	if (r != 0):
		subscript_index_eax(r, size)
		return
	pop_ebx()
	subscript_index_eax(3, size)

# --- stores ----------------------------------------------------------------
# mov [mem],eax at a width of 1, 2, 4 or word_size bytes.
void store_mem_eax(int size, int base, int index, int scale, int disp):
	if (size == 1): emit_mem_insn(0, 1, c"\x88", 0, base, index, scale, disp)
	elif (size == 2):
		emit(1, c"\x66")
		emit_mem_insn(0, 1, c"\x89", 0, base, index, scale, disp)
	elif (size == 4): emit_mem_insn(0, 1, c"\x89", 0, base, index, scale, disp)
	else: emit_mem_insn(word_size == 8, 1, c"\x89", 0, base, index, scale, disp)

# mov [mem],R: a byte store needs a byte register that the REX-free
# encoding can name (al, cl, dl, bl, r8b-r15b; esi/edi would read as
# dh/bh), so store_mem_reg_ok declines those.
int store_mem_reg_ok(int size, int r):
	if (size != 1): return 1
	return (r < 4) || (r >= 8)

void store_mem_reg(int size, int r, int base, int index, int scale, int disp):
	if (size == 1): emit_mem_insn(0, 1, c"\x88", r, base, index, scale, disp)
	elif (size == 2):
		emit(1, c"\x66")
		emit_mem_insn(0, 1, c"\x89", r, base, index, scale, disp)
	elif (size == 4): emit_mem_insn(0, 1, c"\x89", r, base, index, scale, disp)
	else: emit_mem_insn(word_size == 8, 1, c"\x89", r, base, index, scale, disp)

# mov [mem],imm: C6 /0 ib for a byte, 66 C7 /0 iw, C7 /0 id, REX.W C7 /0 id
# (sign-extended, so the word form takes a signed 32-bit value only:
# store_mem_imm_ok).
int store_mem_imm_ok(int size, int v):
	if (size < word_size): return 1
	if (word_size == 4): return 1
	return ((v >> 31) == 0) || ((v >> 31) == -1)

void store_mem_imm(int size, int v, int base, int index, int scale, int disp):
	if (size == 1):
		emit_mem_insn(0, 1, c"\xc6", 0, base, index, scale, disp)
		emit_int8(v)
	elif (size == 2):
		emit(1, c"\x66")
		emit_mem_insn(0, 1, c"\xc7", 0, base, index, scale, disp)
		emit_int8(v)
		emit_int8(v >> 8)
	elif (size == 4):
		emit_mem_insn(0, 1, c"\xc7", 0, base, index, scale, disp)
		emit_int32(v)
	else:
		emit_mem_insn(word_size == 8, 1, c"\xc7", 0, base, index, scale, disp)
		emit_int32(v)

# op [mem],imm / op [mem],R at the word width (ext as in emit_alu_reg_imm:
# 0 add, 1 or, 4 and, 5 sub, 6 xor, 7 cmp; never imul).
void alu_mem_imm_w(int w, int ext, int v, int base, int index, int scale, int disp):
	if ((v >= -128) && (v <= 127)):
		emit_mem_insn(w, 1, c"\x83", ext, base, index, scale, disp)
		emit_int8(v)
	else:
		emit_mem_insn(w, 1, c"\x81", ext, base, index, scale, disp)
		emit_int32(v)

void alu_mem_imm(int ext, int v, int base, int index, int scale, int disp):
	alu_mem_imm_w(word_size == 8, ext, v, base, index, scale, disp)

void alu_mem_reg(int ext, int r, int base, int index, int scale, int disp):
	char* op = c"\x01\x09\x11\x19\x21\x29\x31\x39" + ext
	emit_mem_insn(word_size == 8, 1, op, r, base, index, scale, disp)

# cmp byte [mem],imm8 (80 /7 ib)
void cmp_mem8_imm(int v, int base, int index, int scale, int disp):
	emit_mem_insn(0, 1, c"\x80", 7, base, index, scale, disp)
	emit_int8(v)

# cmp [mem],imm at width 1, 2, 4 or 8 (66 83/81 /7 for a word, 83/81 /7
# without REX.W for a dword on x64).
void cmp_mem_imm(int width, int v, int base, int index, int scale, int disp):
	if (width == 1): cmp_mem8_imm(v, base, index, scale, disp)
	elif (width == 2):
		emit(1, c"\x66")
		if ((v >= -128) && (v <= 127)):
			emit_mem_insn(0, 1, c"\x83", 7, base, index, scale, disp)
			emit_int8(v)
		else:
			emit_mem_insn(0, 1, c"\x81", 7, base, index, scale, disp)
			emit_int8(v)
			emit_int8(v >> 8)
	else: alu_mem_imm_w(width == 8, 7, v, base, index, scale, disp)

# The width at which 'cmp [mem],imm' reads the same as 'cmp rax,imm'
# after the noted load, or 0. Sign extension preserves both the signed
# and the unsigned order, so a sign-extending load (movsx, movsxd, the
# word load) folds for every condition and an immediate the narrow
# width holds; zero extension preserves only the unsigned order and
# equality, so a zero-extending load (movzx, the x64 dword load) folds
# for those conditions and an immediate in the width's unsigned range.
int memload_cmp_width(int setcc_opcode, int v):
	int unsigned_or_eq = (setcc_opcode == 0x94) || (setcc_opcode == 0x95) || (setcc_opcode == 0x92) || (setcc_opcode == 0x93) || (setcc_opcode == 0x96) || (setcc_opcode == 0x97)
	int first = memload_op[0] & 255
	if (memload_oplen == 2):
		if (first != 0x0f): return 0
		int second = memload_op[1] & 255
		if ((second == 0xbe) && (v >= -128) && (v <= 127)): return 1
		if ((second == 0xb6) && (v >= 0) && (v <= 255) && unsigned_or_eq): return 1
		if ((second == 0xbf) && (v >= -32768) && (v <= 32767)): return 2
		if ((second == 0xb7) && (v >= 0) && (v <= 65535) && unsigned_or_eq): return 2
		return 0
	if (memload_oplen != 1): return 0
	if (first == 0x8b):
		if (memload_is_word()): return word_size
		if ((v >= 0) && unsigned_or_eq): return 4
		return 0
	if (first == 0x63): return 4
	return 0

# --- the lvalue of a store (grammar/expression.w '=', grammar/increment.w
# 'op=' and '++'/'--', and their retained twins) -----------------------
# mem_lvalue_begin classifies what the accumulator holds right after the
# left side was parsed and returns the kind, copying the operand into
# mem_lv_* for the caller to keep in locals (a nested assignment on the
# right side runs this again):
#  0  no memory operand: the caller parks the address as before;
#  1  an address from registers alone ([R+R2*s+d], [esp+d] from the lea
#     note): nothing is parked, the right side runs with eax free and the
#     store addresses memory directly (tier A). An esp base is relative
#     to the stack depth at the '=' (mem_lv_pos, the caller's stack_pos):
#     the store re-adjusts the displacement by the words the right side
#     left parked;
#  2  an address that uses eax or ebx ([eax+d], [R+eax*s], [ebx+eax*s]):
#     the lea stays and is parked as before, but the store may still
#     roll back to it when the right side turned out to be one simple
#     instruction (mem_store_parked, tier B); mem_lv_start is where the
#     lea begins.
# The lvalue's registers are never written by the right side: a base or
# index name written there excludes itself from promotion
# (compiler/regalloc_scan.w, rs_store_line).
int mem_lv_base
int mem_lv_index
int mem_lv_scale
int mem_lv_disp
int mem_lv_pos
int mem_lv_start

int mem_lvalue_begin(int depth):
	if ((target_isa != 0) || addr_modes_disabled): return 0
	if ((lea_note_end != 0) && (lea_note_end == codepos)):
		mem_lv_base = 4
		mem_lv_index = -1
		mem_lv_scale = 1
		mem_lv_disp = lea_note_disp
		mem_lv_pos = depth
		peep_rollback(lea_note_start)
		return 1
	if ((addr_note_end == 0) || (addr_note_end != codepos)): return 0
	mem_lv_base = addr_note_base
	mem_lv_index = addr_note_index
	mem_lv_scale = addr_note_scale
	mem_lv_disp = addr_note_disp
	mem_lv_pos = depth
	mem_lv_start = addr_note_start
	if ((mem_lv_base == 0) || (mem_lv_index == 0) || (mem_lv_base == 3)): return 2
	peep_rollback(addr_note_start)
	addr_note_end = 0
	return 1

# Tier A, the load of the left value for a compound store: re-note the
# operand (nothing to emit) so promote() folds it into one load.
void mem_lvalue_renote(int base, int index, int scale, int disp):
	addr_note_start = codepos
	addr_note_end = codepos
	addr_note_base = base
	addr_note_index = index
	addr_note_scale = scale
	addr_note_disp = disp

# Tier A store of eax (the right side's value, already coerced) at
# 'size' bytes. In statement position (value_dead) a value that was just
# 'mov eax,R' or 'mov eax,imm' stores the register or the immediate
# itself. The esp-relative displacement follows the stack depth (pos at
# the '=', depth now).
void mem_store_eax(int size, int base, int index, int scale, int disp, int pos, int depth, int value_dead):
	if (base == 4): disp = disp + ((depth - pos) << word_size_log2)
	if (value_dead):
		if ((regload_note_end != 0) && (regload_note_end == codepos) && store_mem_reg_ok(size, regload_note_reg)):
			int r = regload_note_reg
			peep_rollback(regload_note_start)
			store_mem_reg(size, r, base, index, scale, disp)
			return
		if ((imm_note_end != 0) && (imm_note_end == codepos) && store_mem_imm_ok(size, imm_note_value)):
			int v = imm_note_value
			peep_rollback(imm_note_start)
			store_mem_imm(size, v, base, index, scale, disp)
			return
	store_mem_eax(size, base, index, scale, disp)

# Tier A compound store, statement position: eax was computed as
# '[mem] op X' -- the folded load directly followed by R3's register
# operand fold ('op eax,X', the binop note) -- so the whole sequence is
# one 'op [mem],X'. Returns 1 when it emitted that, 0 for the caller's
# mem_store_eax.
int mem_store_compound(int size, int base, int index, int scale, int disp, int pos, int depth):
	if (size != word_size): return 0
	if (base == 4): disp = disp + ((depth - pos) << word_size_log2)
	# K2 (--overflow=trap): the operator's flag check may stand between
	# it and this store; 'op [mem],X' sets the same overflow flag, so
	# the check is taken back and emitted again behind it
	int check_bytes = 0
	if (overflow_note_ready()): check_bytes = codepos - overflow_note_start
	if ((binop_end == 0) || (binop_end != codepos - check_bytes)): return 0
	if ((binop_left_reg != 0) || (binop_op == 8) || (binop_kind == 2)): return 0
	if ((memload_end == 0) || (memload_end != binop_start) || (memload_is_word() == 0)): return 0
	if ((memload_base != base) || (memload_index != index) || (memload_scale != scale) || (memload_disp != disp)): return 0
	if ((binop_kind == 1) && (word_size == 8) && (((binop_value >> 31) != 0) && ((binop_value >> 31) != -1))): return 0
	int checked = 0
	if (check_bytes): checked = overflow_note_take()
	int ext = binop_op
	int kind = binop_kind
	int value = binop_value
	int reg = binop_reg
	peep_rollback(memload_start)
	if (kind == 1): alu_mem_imm(ext, value, base, index, scale, disp)
	else: alu_mem_reg(ext, reg, base, index, scale, disp)
	if (checked): overflow_flag_check(checked)
	return 1

# Tier B: the lea (from mem_lv_start) was parked by the push that ended
# at push_end, and the right side has run. When it was exactly one
# simple instruction after the push -- a constant, a register read or a
# word-sized local load -- roll everything back to the lea and store the
# value straight into the operand (eax still holds the index, ebx the
# popped base): 'mov [R+eax*8],R2'. A local load goes through ebx when
# the operand does not use it. keep_eax re-materializes the value when
# the expression's result is used. Returns 1 when it stored, 0 when the
# caller must pop the address and store through ebx as before.
int mem_store_parked(int size, int base, int index, int scale, int disp, int start, int push_end, int keep_eax):
	if ((push_note_end == 0) || (push_note_end != push_end)): return 0
	if ((regload_note_end != 0) && (regload_note_end == codepos) && (regload_note_start == push_end)):
		int r = regload_note_reg
		if (store_mem_reg_ok(size, r) == 0): return 0
		peep_rollback(start)
		store_mem_reg(size, r, base, index, scale, disp)
		if (keep_eax): mov_eax_reg(r)
		return 1
	if ((imm_note_end != 0) && (imm_note_end == codepos) && (imm_note_start == push_end)):
		int v = imm_note_value
		if (store_mem_imm_ok(size, v) == 0): return 0
		peep_rollback(start)
		store_mem_imm(size, v, base, index, scale, disp)
		if (keep_eax): mov_eax_int(v)
		return 1
	if ((load_note_end != 0) && (load_note_end == codepos) && (load_note_start == push_end) && (load_note_disp >= word_size)):
		if ((base == 3) || (index == 3)): return 0
		int word_load = 0
		if (word_size == 8):
			if ((load_note_oplen == 2) && ((load_note_op[0] & 255) == 0x48) && ((load_note_op[1] & 255) == 0x8b)): word_load = 1
		elif ((load_note_oplen == 1) && ((load_note_op[0] & 255) == 0x8b)): word_load = 1
		if (word_load == 0): return 0
		int ldisp = load_note_disp - word_size
		peep_rollback(start)
		mov_ebx_esp_plus(ldisp)
		store_mem_reg(size, 3, base, index, scale, disp)
		if (keep_eax):
			emit_x64_opcode()
			emit(2, c"\x89\xd8") /* mov eax,ebx */
		return 1
	return 0

######################## end of memory operands (A2) #########################


# Park eax: the entry point of the grammar's parking sites (ers_slot in
# grammar/stack_slot.w). Leaves the notes push_eax leaves, so every
# fold keyed on the push (the register shuttle, the shift-by-constant
# fold, the subscript and store folds of A2) works on the park's bytes
# -- rolling them back drops the park. Without a free register, or
# with the mechanism off, it is a real push.
void ers_push_eax(int dead):
	if ((target_isa != 0) || (target_os != 0) || ers_disabled):
		push_eax()
		return
	int r = ers_pick()
	# O5: a register call's argument parks in its parameter's register
	# when nothing holds that one (grammar/stack_slot.w, ers_prefer)
	if ((ers_prefer != 0) && (((ers_used | regalloc_loop_owned) & (1 << ers_prefer)) == 0)): r = ers_prefer
	if (ers_count >= 8): r = 0
	if (r == 0):
		push_eax()
		return
	int park_bias = ers_bias()
	int carried = 0
	if ((imm_note_end != 0) && (imm_note_end == codepos)): carried = 1
	int start = imm_note_start
	int value = imm_note_value
	int wide = 0
	if ((wimm_note_end != 0) && (wimm_note_end == codepos)): wide = 1
	int wide_start = wimm_note_start
	push_left_reg = 0
	push_left_kind = 0
	int folded = 0
	if ((regload_note_end != 0) && (regload_note_end == codepos)):
		push_left_reg = regload_note_reg
		push_left_start = regload_note_start
	# The accumulator is dead after the park and the value came from
	# one instruction that can target the park register itself: a
	# register read, a constant, a word-sized local or memory load.
	# That instruction is re-emitted into R and eax never holds the
	# value; pop_ebx's shuttle and the store folds put it back.
	if (dead && (push_left_reg != 0)):
		int src = push_left_reg
		peep_rollback(push_left_start)
		push_note_start = codepos
		mov_reg_reg(r, src)
		folded = 1
	elif (dead && carried):
		peep_rollback(start)
		push_note_start = codepos
		mov_reg_imm(r, value)
		push_left_kind = 1
		push_left_value = value
		folded = 1
	elif (dead && (load_note_end != 0) && (load_note_end == codepos) && load_note_is_word()):
		int ldisp = load_note_disp
		peep_rollback(load_note_start)
		push_note_start = codepos
		emit_mem_insn(word_size == 8, 1, c"\x8b", r, 4, -1, 1, ldisp)
		push_left_kind = 2
		push_left_disp = ldisp
		folded = 1
	elif (dead && (memload_end != 0) && (memload_end == codepos) && memload_is_word()):
		int mbase = memload_base
		int mindex = memload_index
		int mscale = memload_scale
		int mdisp = memload_disp
		peep_rollback(memload_start)
		push_note_start = codepos
		emit_mem_insn(word_size == 8, 1, c"\x8b", r, mbase, mindex, mscale, mdisp)
		push_left_kind = 4
		push_left_base = mbase
		push_left_index = mindex
		push_left_scale = mscale
		push_left_disp = mdisp
		folded = 1
	if (folded == 0):
		push_note_start = codepos
		mov_reg_eax(r)
	push_note_end = codepos
	# where this park's trace begins, and how its operand got into r (O6)
	ers_xrt_anchor[ers_count] = codepos
	ers_xrt_start[ers_count] = push_note_start
	ers_xrt_reg[ers_count] = r
	ers_xrt_form[ers_count] = 0
	if (folded == 0): ers_xrt_form[ers_count] = 0
	elif (push_left_reg != 0):
		ers_xrt_form[ers_count] = 1
		ers_xrt_a[ers_count] = push_left_reg
	elif (push_left_kind == 1):
		ers_xrt_form[ers_count] = 2
		ers_xrt_a[ers_count] = push_left_value
	elif (push_left_kind == 2):
		ers_xrt_form[ers_count] = 3
		ers_xrt_a[ers_count] = push_left_disp - park_bias
	elif (push_left_kind == 4):
		ers_xrt_form[ers_count] = 4
		ers_xrt_a[ers_count] = push_left_base
		ers_xrt_b[ers_count] = push_left_index
		ers_xrt_c[ers_count] = push_left_scale
		ers_xrt_d[ers_count] = push_left_disp
		if (push_left_base == 4): ers_xrt_d[ers_count] = push_left_disp - park_bias
	ers_start[ers_count] = push_note_start
	ers_reg[ers_count] = r
	ers_count = ers_count + 1
	ers_used = ers_used | (1 << r)
	ers_parks = ers_parks + 1
	push_imm_end = 0
	push_wimm_end = 0
	if (carried):
		push_imm_start = start
		if (push_left_kind == 1): push_imm_start = push_note_start
		push_imm_end = codepos
		push_imm_value = value
	if (wide):
		push_wimm_start = wide_start
		push_wimm_end = codepos
		push_wimm_hi = wimm_note_hi
		push_wimm_lo = wimm_note_lo
	int top = ers_count - 1
	ers_kend[top] = 0
	if (carried):
		ers_kend[top] = codepos
		ers_kstart[top] = push_imm_start
		ers_khi[top] = value >> 31
		ers_klo[top] = value
	elif (wide):
		ers_kend[top] = codepos
		ers_kstart[top] = wide_start
		ers_khi[top] = wimm_note_hi
		ers_klo[top] = wimm_note_lo

################################# x86 opcodes #################################
# Each helper dispatches to its AArch64 twin (code_generator/arm64.w) when
# target_isa == 1; the x86/x64 byte sequences below are otherwise unchanged,
# so those targets stay byte-identical.

/* mov eax,[eax] */
void promote_eax():
	if (target_isa == 3): ptx_ld_ax(c".u64")
	elif (target_isa == 2): wasm_promote_eax_op(0x28)
	elif (target_isa == 1):
		# A register-resident local (#801): its "load" is 'mov x0,xR'
		if ((reg_lvalue_end != 0) && (reg_lvalue_end == codepos)):
			mov_eax_reg(regalloc_note_take())
			return
		arm64_promote_acc(op(0xf9, 0x400000))   # ldr x0,[x0]
	else:
		# A register-resident local: its "load" is a register move
		if ((reg_lvalue_end != 0) && (reg_lvalue_end == codepos)):
			mov_eax_reg(regalloc_note_take())
			return
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			if (word_size == 8): lea_load_fold(2, c"\x48\x8b")
			else: lea_load_fold(1, c"\x8b")
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			addr_load_fold(word_size == 8, 1, c"\x8b")
			return
		plain_load(word_size == 8, 1, c"\x8b")


/* mov ebx,[ebx] */
void promote_ebx():
	if (target_isa == 3): ptx_promote_bx()
	elif (target_isa == 2): wasm_promote_ebx()
	elif (target_isa == 1): a64(op(0xf9, 0x400021))   # ldr x1,[x1]
	else:
		emit_x64_opcode()
		emit(2, c"\x8b\x1b")


/* movsx eax, byte [eax] */
void promote_int8_eax():
	if (target_isa == 3): ptx_ld_ax(c".s8")
	elif (target_isa == 2): wasm_promote_eax_op(0x2c)
	elif (target_isa == 1): arm64_promote_acc(op(0x39, 0x800000))   # ldrsb x0,[x0]
	else:
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			if (word_size == 8): lea_load_fold(3, c"\x48\x0f\xbe")
			else: lea_load_fold(2, c"\x0f\xbe")
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			addr_load_fold(word_size == 8, 2, c"\x0f\xbe")
			return
		plain_load(word_size == 8, 2, c"\x0f\xbe")


/* movsx eax, word [eax] */
void promote_int16_eax():
	if (target_isa == 3): ptx_ld_ax(c".s16")
	elif (target_isa == 2): wasm_promote_eax_op(0x2e)
	elif (target_isa == 1): arm64_promote_acc(op(0x79, 0x800000))   # ldrsh x0,[x0]
	else:
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			if (word_size == 8): lea_load_fold(3, c"\x48\x0f\xbf")
			else: lea_load_fold(2, c"\x0f\xbf")
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			addr_load_fold(word_size == 8, 2, c"\x0f\xbf")
			return
		plain_load(word_size == 8, 2, c"\x0f\xbf")


/* x86: mov eax,[eax] ; x64: movsxd rax, dword [rax] (4-byte int32 load) */
void promote_int32_eax():
	if (target_isa == 3): ptx_ld_ax(c".s32")
	elif (target_isa == 2): wasm_promote_eax_op(0x28)
	elif (target_isa == 1): arm64_promote_acc(op(0xb9, 0x800000))   # ldrsw x0,[x0]
	else:
		# x86-32: 'int' is the 4-byte word, so a promoted int reads here
		if ((reg_lvalue_end != 0) && (reg_lvalue_end == codepos)):
			mov_eax_reg(regalloc_note_take())
			return
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			if (word_size == 8): lea_load_fold(2, c"\x48\x63")
			else: lea_load_fold(1, c"\x8b")
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			if (word_size == 8): addr_load_fold(1, 1, c"\x63")
			else: addr_load_fold(0, 1, c"\x8b")
			return
		if (word_size == 8): plain_load(1, 1, c"\x63")
		else: plain_load(0, 1, c"\x8b")


# The address came out of a parked register (A3's ebxreg note: 'mov
# ebx,R' is the last thing emitted): store through R itself instead.
int ebxreg_store(int size):
	if (ebxreg_current() == 0): return 0
	int r = ebxreg_reg
	peep_rollback(ebxreg_start)
	store_mem_eax(size, r, -1, 1, 0)
	return 1


/* mov %eax,(%ebx) */
void store_ebx_int32():
	if (target_isa == 3): ptx_st_bx(c".u32")
	elif (target_isa == 2): wasm_store_ebx_op(0x36)
	elif (target_isa == 1): a64(op(0xb9, 0x000020))   # str w0,[x1]
	else:
		if (ebxreg_store(4)): return
		if (seg_override != 0): emit_int8(seg_override)
		emit(2, c"\x89\x03")


/* mov [ebx],eax at the full word width (4 bytes on x86, 8 on x64) */
void store_ebx_word():
	if (target_isa == 3): ptx_st_bx(c".u64")
	elif (target_isa == 2): wasm_store_ebx_op(0x36)
	elif (target_isa == 1): a64(op(0xf9, 0x000020))   # str x0,[x1]
	else:
		if (ebxreg_store(word_size)): return
		if (seg_override != 0): emit_int8(seg_override)
		emit_x64_opcode()
		emit(2, c"\x89\x03")


/* mov %ax,(%ebx) */
void store_ebx_int16():
	if (target_isa == 3): ptx_st_bx(c".u16")
	elif (target_isa == 2): wasm_store_ebx_op(0x3b)
	elif (target_isa == 1): a64(op(0x79, 0x000020))   # strh w0,[x1]
	else:
		if (ebxreg_store(2)): return
		if (seg_override != 0): emit_int8(seg_override)
		emit(3, c"\x66\x89\x03")


/* mov %al,(%ebx) */
void store_ebx_int8():
	if (target_isa == 3): ptx_st_bx(c".u8")
	elif (target_isa == 2): wasm_store_ebx_op(0x3a)
	elif (target_isa == 1): a64(op(0x39, 0x000020))   # strb w0,[x1]
	else:
		if (ebxreg_store(1)): return
		if (seg_override != 0): emit_int8(seg_override)
		emit(2, c"\x88\x03")


# Constant folding (docs/projects/optimization.md's v0 window, same shape
# as the cmp_fuse_* note further down). mov_eax_int notes where it put an
# immediate and what the value was; a consumer running while the note is
# still CURRENT -- nothing emitted since, so imm_note_end == codepos --
# rolls the materialization back and folds its own operand into it.
#
# Only mov_eax_int sets the note, which is what makes this safe: the other
# producer of a 'mov $imm32,%eax' is be_addr_slot_emit (code_generator/
# arm64.w), whose immediate is a backpatch slot rewritten later, and it
# emits its own bytes without coming through here. No mov_eax_int caller
# patches its immediate.
#
# Everything is fail-closed. Any emission the fold did not expect advances
# codepos, the == check stops matching, and the plain path runs.
#
# ARM64 also notes literal materializations for its operand shuttle.
# Its move-wide sequences have no external patches and can be re-emitted;
# wasm remains stateful and does not participate.
# (imm_note_*, push_imm_* and binfold_* are declared with the other
# notes at the top of the file: the A2 memory-operand helpers read them.)

# Invalidate every note. Must be called wherever codepos moves backward
# (REPL/wdbg checkpoint rollback), exactly like be_cmp_note_reset: a stale
# note aliasing a later codepos would let a fold roll back over bytes that
# are not a constant materialization.
void be_imm_note_reset():
	imm_note_end = 0
	push_imm_end = 0
	binfold_end = 0
	lea_note_end = 0
	load_note_end = 0
	push_note_end = 0
	reg_lvalue_end = 0
	regload_note_end = 0
	shuttle_end = 0
	binop_end = 0
	addr_note_end = 0
	memload_end = 0
	ebxreg_end = 0
	wimm_note_end = 0
	push_wimm_end = 0
	cg_note_end = 0
	term_note_end = 0

# True when a * b does not overflow the compiler's own word. The fold has
# to produce the same constant whether this compiler is the 32-bit or the
# 64-bit self-host, or verify and verify_x64 stop agreeing, so a product
# that wraps here must fall back to the runtime imul. A target narrower
# than the host is not a hazard: mov_eax_int32 writes the low 32 bits,
# which is what a 32-bit imul would have produced anyway.
#
# -1 is rejected rather than checked: the division probe would have to
# evaluate INT_MIN / -1, which traps on x86 rather than wrapping.
int fold_mul_fits(int a, int b):
	if ((a == 0) || (b == 0)): return 1
	if ((a == -1) || (b == -1)): return 0
	int p = a * b
	if (p / b != a): return 0
	return p / a == b

# True when a + b does not overflow the compiler's own word, same reason.
int fold_add_fits(int a, int b):
	int sum = a + b
	if ((b > 0) && (sum < a)): return 0
	if ((b < 0) && (sum > a)): return 0
	return 1

# True when a - b does not overflow the compiler's own word, same reason.
int fold_sub_fits(int a, int b):
	int diff = a - b
	if ((b < 0) && (diff < a)): return 0
	if ((b > 0) && (diff > a)): return 0
	return 1

void mov_eax_int(int v);
void mov_rax_int64_halves(int lo, int hi);

######################## exact constant folding (O1) ##########################
# Integer constant expressions fold to the value the target computes, on
# either host: a fold result is a 64-bit two's-complement pair (k64_hi,
# k64_lo) of 32-bit halves, each held sign-extended in a host int, and
# every operation below works on 16-bit limbs, so the 32-bit and the
# 64-bit self-host compute the same bits (verify_x64 compares their
# output). The x86 target keeps the low half: its word arithmetic wraps
# at 32 bits, and the low 32 bits of a 64-bit add, sub, mul, and, or,
# xor or shl are the 32-bit results. A value that does not fit a signed
# 32-bit immediate (x64 only) is materialized with 'mov rax,imm64' and
# noted in the wide note, which the same folds read; the narrow
# immediate note (imm_note_*) only ever carries an int32-range value.
int k64_hi
int k64_lo
int k64_folds

# x sign-extended from its low 32 bits (identity on a 32-bit host).
int k64_wrap32(int x):
	int spare = __word_size__ * 8 - 32
	return (x << spare) >> spare

# (1 << n) - 1 for 1 <= n <= 31.
int k64_mask(int n): # overflow: wrap ((1 << 31) - 1 in a 32-bit host word)
	return (1 << n) - 1

int k64_join(int low16, int high16):
	return k64_wrap32((low16 & 65535) | ((high16 & 65535) << 16))

void k64_set(int hi, int lo):
	k64_hi = hi
	k64_lo = lo

void k64_add(int ahi, int alo, int bhi, int blo):
	int l0 = (alo & 65535) + (blo & 65535)
	int l1 = ((alo >> 16) & 65535) + ((blo >> 16) & 65535) + (l0 >> 16)
	int h0 = (ahi & 65535) + (bhi & 65535) + (l1 >> 16)
	int h1 = ((ahi >> 16) & 65535) + ((bhi >> 16) & 65535) + (h0 >> 16)
	k64_set(k64_join(h0, h1), k64_join(l0, l1))

void k64_sub(int ahi, int alo, int bhi, int blo):
	# a - b = a + ~b + 1
	k64_add(~bhi, ~blo, 0, 1)
	k64_add(ahi, alo, k64_hi, k64_lo)

# Limb i (0..3, 16 bits each) of the pair.
int k64_limb(int hi, int lo, int i):
	if (i == 0): return lo & 65535
	if (i == 1): return (lo >> 16) & 65535
	if (i == 2): return hi & 65535
	return (hi >> 16) & 65535

# The low 64 bits of a * b. A 16x16-bit limb product can exceed a 32-bit
# host's signed int, but its bit pattern is exact, and only its two
# 16-bit halves are used; each column sum stays far below 2^31.
void k64_mul(int ahi, int alo, int bhi, int blo): # overflow: wrap (a 16x16-bit limb product wraps in a 32-bit host word)
	int c0 = 0
	int c1 = 0
	int c2 = 0
	int c3 = 0
	int i = 0
	while (i < 4):
		int a = k64_limb(ahi, alo, i)
		int j = 0
		while (i + j < 4):
			int p = a * k64_limb(bhi, blo, j)
			int low = p & 65535
			int high = (p >> 16) & 65535
			int k = i + j
			if (k == 0):
				c0 = c0 + low
				c1 = c1 + high
			elif (k == 1):
				c1 = c1 + low
				c2 = c2 + high
			elif (k == 2):
				c2 = c2 + low
				c3 = c3 + high
			else: c3 = c3 + low
			j = j + 1
		i = i + 1
	c1 = c1 + (c0 >> 16)
	c2 = c2 + (c1 >> 16)
	c3 = c3 + (c2 >> 16)
	k64_set(k64_join(c2, c3), k64_join(c0, c1))

# Shifts by a count already masked to the target word (0..63 on x64).
# kind: 0 shl, 1 sar, 2 shr.
void k64_shift64(int kind, int hi, int lo, int c):
	if (c == 0):
		k64_set(hi, lo)
	elif (kind == 0):
		if (c < 32): k64_set(k64_wrap32((hi << c) | ((lo >> (32 - c)) & k64_mask(c))), k64_wrap32(lo << c))
		else: k64_set(k64_wrap32(lo << (c - 32)), 0)
	elif (c < 32):
		int low = k64_wrap32(((lo >> c) & k64_mask(32 - c)) | (hi << (32 - c)))
		if (kind == 1): k64_set(hi >> c, low)
		else: k64_set((hi >> c) & k64_mask(32 - c), low)
	elif (kind == 1):
		k64_set(hi >> 31, hi >> (c - 32))
	elif (c == 32):
		k64_set(0, hi)
	else: k64_set(0, (hi >> (c - 32)) & k64_mask(64 - c))

# Evaluate a op b at the target's word size into (k64_hi, k64_lo); 0 when
# the operation is not folded (a division by zero, the one quotient that
# traps, a wide operand of a division). op: '+', '-', '*', '&', '|',
# '^', 'L' shl, 'R' sar, 'U' shr, '/' and '%' (signed).
int k64_eval(int op, int ahi, int alo, int bhi, int blo):
	if (word_size == 4):
		# 32-bit target: the operands are their low halves
		ahi = alo >> 31
		bhi = blo >> 31
	if (op == '+'): k64_add(ahi, alo, bhi, blo)
	elif (op == '-'): k64_sub(ahi, alo, bhi, blo)
	elif (op == '*'): k64_mul(ahi, alo, bhi, blo)
	elif (op == '&'): k64_set(ahi & bhi, alo & blo)
	elif (op == '|'): k64_set(ahi | bhi, alo | blo)
	elif (op == '^'): k64_set(ahi ^ bhi, alo ^ blo)
	elif ((op == 'L') || (op == 'R') || (op == 'U')):
		int kind = 0
		if (op == 'R'): kind = 1
		if (op == 'U'): kind = 2
		if (word_size == 4):
			int c = blo & 31
			if ((kind == 2) && (c != 0)): k64_set(0, (alo >> c) & k64_mask(32 - c))
			elif (kind == 0): k64_set(0, k64_wrap32(alo << c))
			else: k64_set(0, alo >> c)
		else: k64_shift64(kind, ahi, alo, blo & 63)
	elif ((op == '/') || (op == '%')):
		# narrow operands only: host division is then exact on both hosts
		if ((ahi != (alo >> 31)) || (bhi != (blo >> 31))): return 0
		if (blo == 0): return 0
		if ((blo == -1) && (alo == 0 - 2147483647 - 1)): return 0
		if (op == '/'): k64_set(0, alo / blo)
		else: k64_set(0, alo % blo)
		k64_hi = k64_lo >> 31
	else: return 0
	if (word_size == 4): k64_hi = k64_lo >> 31
	k64_folds = k64_folds + 1
	return 1

# Put the folded constant (k64_hi, k64_lo) in the accumulator: the
# narrow mov_eax_int forms when it fits a signed 32-bit immediate (always
# on x86), else 'mov rax,imm64' with the wide note.
void k64_materialize():
	if ((word_size == 4) || (k64_hi == (k64_lo >> 31))):
		mov_eax_int(k64_lo)
		return
	int start = codepos
	int hi = k64_hi
	int lo = k64_lo
	if (hi == 0):
		# [2^31, 2^32): 'mov eax,imm32' zero-extends into rax
		emit(1, c"\xb8")
		emit_int32(lo)
	else: mov_rax_int64_halves(lo, hi)
	wimm_note_start = start
	wimm_note_end = codepos
	wimm_note_hi = hi
	wimm_note_lo = lo

# The accumulator's constant, when the instruction just emitted
# materialized one: 1 narrow (imm_note), 2 wide (wimm_note), 0 none. The
# constant itself is left in (k64_hi, k64_lo), its start in k64_note_start.
int k64_note_start
int k64_current():
	if ((imm_note_end != 0) && (imm_note_end == codepos)):
		k64_set(imm_note_value >> 31, imm_note_value)
		k64_note_start = imm_note_start
		return 1
	if ((wimm_note_end != 0) && (wimm_note_end == codepos)):
		k64_set(wimm_note_hi, wimm_note_lo)
		k64_note_start = wimm_note_start
		return 2
	return 0

# A two-operand fold whose left operand is the constant a push or park
# carried and whose right operand is the constant just materialized
# directly after that push: evaluate, roll everything back to the left
# constant and materialize the result. Returns 1 when it folded.
int k64_lstart
int k64_lhi
int k64_llo

# The left operand of a binary operator whose right operand starts at
# rstart, when it is a constant pushed or parked directly before rstart:
# 1 with its materialization's start and value in k64_lstart/lhi/llo.
int k64_left(int rstart):
	if ((push_note_end != 0) && (push_note_end == rstart)):
		if ((push_imm_end != 0) && (push_imm_end == rstart)):
			k64_lstart = push_imm_start
			k64_llo = push_imm_value
			k64_lhi = k64_llo >> 31
			return 1
		if ((push_wimm_end != 0) && (push_wimm_end == rstart)):
			k64_lstart = push_wimm_start
			k64_lhi = push_wimm_hi
			k64_llo = push_wimm_lo
			return 1
	# The top park's constant, which a fold inside the right operand
	# (whose rollback dropped the notes above) leaves in place
	if (ers_count != 0):
		int top = ers_count - 1
		if ((ers_kend[top] != 0) && (ers_kend[top] == rstart)):
			k64_lstart = ers_kstart[top]
			k64_lhi = ers_khi[top]
			k64_llo = ers_klo[top]
			return 1
	return 0

int k64_fold_pushed(int op):
	if (k64_current() == 0): return 0
	int rhi = k64_hi
	int rlo = k64_lo
	if (k64_left(k64_note_start) == 0): return 0
	int start = k64_lstart
	if (k64_eval(op, k64_lhi, k64_llo, rhi, rlo) == 0): return 0
	peep_rollback(start)
	k64_materialize()
	return 1

# Consume an armed two-operand fold (pop_ebx armed it): roll back over the
# left constant, the push and the right constant, and put op's result
# there instead. Callers test binfold_end themselves, so the common
# unarmed path costs two global reads and no call.
int binfold_op(int op):
	if (k64_eval(op, binfold_lhi, binfold_left, binfold_rhi, binfold_right) == 0): return 0
	peep_rollback(binfold_start)
	k64_materialize()
	return 1

# A one-operand fold of the accumulator's constant: '-' negate, '~' not,
# '+' add v, '*' multiply by v.
int k64_fold_unary(int op, int v):
	if (k64_current() == 0): return 0
	int hi = k64_hi
	int lo = k64_lo
	if (op == '~'): k64_set(~hi, ~lo)
	elif (op == '-'): k64_sub(0, 0, hi, lo)
	elif (k64_eval(op, hi, lo, v >> 31, v) == 0): return 0
	if (word_size == 4): k64_hi = k64_lo >> 31
	hi = k64_hi
	lo = k64_lo
	peep_rollback(k64_note_start)
	k64_set(hi, lo)
	k64_materialize()
	return 1


# ARM64 uses the same adjacency and rollback barriers as the x86 folds.
# Its load note stores the A64 opcode in load_note_oplen (load_note_op
# is unused); no note survives a target change or compiler checkpoint.
void arm64_lea_note(int start, int k):
	lea_note_start = start
	lea_note_end = codepos
	lea_note_disp = k


int arm64_add_local_offset(int v):
	if ((lea_note_end == 0) || (lea_note_end != codepos)): return 0
	if (fold_add_fits(lea_note_disp, v) == 0): return 0
	int disp = lea_note_disp + v
	peep_rollback(lea_note_start)
	arm64_lea_eax_esp_plus(disp)
	return 1


# Scaled unsigned-offset loads preserve the original signed/unsigned
# load opcode. Unaligned, negative, or out-of-range addresses keep the
# ordinary address materialization and load through x0.
int arm64_load_offset_fits(int instruction, int disp):
	int scale = (instruction >> 30) & 3
	if (disp < 0): return 0
	if ((disp & ((1 << scale) - 1)) != 0): return 0
	return (disp >> scale) <= 4095


void arm64_emit_local_load(int instruction, int disp):
	load_note_start = codepos
	a64(instruction | (28 << 5) | ((disp >> ((instruction >> 30) & 3)) << 10))
	load_note_end = codepos
	load_note_disp = disp
	load_note_oplen = instruction


void arm64_promote_acc(int instruction):
	if ((lea_note_end != 0) && (lea_note_end == codepos)):
		int disp = lea_note_disp
		if (arm64_load_offset_fits(instruction, disp)):
			peep_rollback(lea_note_start)
			arm64_emit_local_load(instruction, disp)
			return
	a64(instruction)


void arm64_push_acc():
	# The pushed value came straight from a register-resident local
	# ('mov x0,xR' directly before, #801): the shuttle below can take
	# the left operand from xR itself
	push_left_reg = 0
	if ((regload_note_end != 0) && (regload_note_end == codepos)):
		push_left_reg = regload_note_reg
		push_left_start = regload_note_start
	push_note_start = codepos
	a64(op(0xf8, 0x1f8f80))   # str x0,[x28,#-8]!
	push_note_end = codepos


# Replace push; literal/local load; pop with mov x1,x0; RHS. Only
# the known RHS may be crossed: calls, nested pushes and labels stop
# matching. Removing the push lowers a local's displacement by 8.
# With register-resident locals (#801) the right operand may also be a
# register read ('mov x0,xS', kind 3) and the left operand's 'mov
# x0,xL' before the push is folded into 'mov x1,xL'; such a shuttle is
# noted (shuttle_*, the x86 globals, unused on this target) so the
# operator after it can read the registers directly (arm64_shuttle_op).
void arm64_pop_secondary():
	if (push_note_end != 0):
		int kind = 0
		int value = imm_note_value
		int disp = load_note_disp - 8
		int instruction = load_note_oplen
		int reg = regload_note_reg
		if ((imm_note_end != 0) && (imm_note_end == codepos) && (imm_note_start == push_note_end)): kind = 1
		elif ((load_note_end != 0) && (load_note_end == codepos) && (load_note_start == push_note_end) && (load_note_disp >= 8)): kind = 2
		elif ((regload_note_end != 0) && (regload_note_end == codepos) && (regload_note_start == push_note_end)): kind = 3
		if (kind != 0):
			int left_reg = push_left_reg
			int left_start = push_left_start
			peep_rollback(push_note_start)
			if (left_reg != 0): peep_rollback(left_start)
			int start = codepos
			if (left_reg != 0): arm64_mov_reg_reg(1, left_reg)   # mov x1,xL
			else: a64(op(0xaa, 0x0003e1))   # mov x1,x0
			if (kind == 1): arm64_mov_rax_int64(value)
			elif (kind == 2): arm64_emit_local_load(instruction, disp)
			else: arm64_mov_reg_reg(0, reg)   # mov x0,xS
			# The RHS is no longer adjacent to any outstanding push.
			imm_note_end = 0
			push_note_end = 0
			if ((left_reg != 0) || (kind == 3)):
				shuttle_start = start
				shuttle_end = codepos
				shuttle_kind = kind
				shuttle_left_reg = left_reg
				shuttle_value = value
				shuttle_disp = disp
				shuttle_oplen = instruction
				shuttle_reg = reg
			return
	a64(op(0xf8, 0x408781))   # ldr x1,[x28],#8


# The register shuttle (#801): 'mov x1,<left>; <right into x0>' is
# current, with the left operand in register shuttle_left_reg (0: x0
# held it, and does again once the shuttle is rolled back). Roll it back
# and leave the right operand in a register -- its own (kind 3), or x9
# for a constant (kind 1) or a local load (kind 2) -- returning that
# register; -1 when the note is not current. The caller emits the
# operator on (left, right) in place of the x1/x0 form.
int arm64_shuttle_take():
	if ((shuttle_end == 0) || (shuttle_end != codepos)): return -1
	int kind = shuttle_kind
	int value = shuttle_value
	int disp = shuttle_disp
	int instruction = shuttle_oplen
	int reg = shuttle_reg
	peep_rollback(shuttle_start)
	if (kind == 3): return reg
	if (kind == 1): arm64_load_scratch(9, value)
	else: a64(instruction | 9 | (28 << 5) | ((disp >> ((instruction >> 30) & 3)) << 10))   # ldr x9,[x28,#disp]
	return 9


# The x0 definition note (#801): the instruction ending at binop_end
# (= codepos) is one data-processing instruction whose only effect is
# writing x0 (bits 4:0 hold its Rd), so a store of x0 into a register
# that follows directly may retarget it (arm64_reg_store).
void arm64_def_note():
	binop_start = codepos - 4
	binop_end = codepos


# A two-register ALU operator on the operands the pop left in x1 (left)
# and x0 (right): 'plain', the operator's usual instruction, or, on the
# shuttle's registers directly, 'op x0,xL,xR' (base: the encoding with
# zero register fields).
void arm64_alu_rr(int base, int plain):
	int left = shuttle_left_reg
	int right = arm64_shuttle_take()
	if (right < 0): a64(plain)
	else: a64(base | (right << 16) | (left << 5))   # op x0,xL,xR
	arm64_def_note()


# 'add x0,xL,#v' / 'sub x0,xL,#v' for a shuttled constant that fits the
# 12-bit immediate (negated for sub); otherwise arm64_alu_rr. sign is 1
# for add, -1 for sub.
void arm64_alu_addsub(int base, int plain, int sign):
	if ((shuttle_end != 0) && (shuttle_end == codepos) && (shuttle_kind == 1)):
		int v = shuttle_value * sign
		if ((v >= -4095) && (v <= 4095)):
			int left = shuttle_left_reg
			peep_rollback(shuttle_start)
			arm64_add_reg_imm(0, left, v)
			arm64_def_note()
			return
	arm64_alu_rr(base, plain)


# 'cmp x1,x0' for alu_cmp_set, or 'cmp xL,xR' / 'cmp xL,#v' / 'cmn
# xL,#-v' on the shuttle's operands.
void arm64_cmp_operands():
	if ((shuttle_end != 0) && (shuttle_end == codepos) && (shuttle_kind == 1)):
		int v = shuttle_value
		if ((v >= -4095) && (v <= 4095)):
			int left = shuttle_left_reg
			peep_rollback(shuttle_start)
			if (v >= 0): a64(op(0xf1, 0x00001f) | (v << 10) | (left << 5))   # cmp xL,#v
			else: a64(op(0xb1, 0x00001f) | ((0 - v) << 10) | (left << 5))   # cmn xL,#-v
			return
	int left_reg = shuttle_left_reg
	int right = arm64_shuttle_take()
	if (right < 0): a64(op(0xeb, 0x00003f))   # cmp x1,x0
	else: a64(op(0xeb, 0x00001f) | (right << 16) | (left_reg << 5))   # cmp xL,xR


# The arm64 store into register-resident local r (#801, the twin of
# regalloc_reg_store): 'mov xR,x0', except that with the value dead
# after the store (keep_eax 0) a constant materializes straight into xR
# and a register read ('mov x0,xS' just before) becomes 'mov xR,xS'.
void arm64_reg_store(int r, int keep_eax):
	if (keep_eax == 0):
		# 'op x0,...; mov xR,x0' is 'op xR,...' (the x0 definition note)
		if ((binop_end != 0) && (binop_end == codepos)):
			int word = load_int32(code + codepos - 4)
			if ((word & 31) == 0):
				save_int32(code + codepos - 4, word | r)
				binop_end = 0
				return
		if ((imm_note_end != 0) && (imm_note_end == codepos)):
			int v = imm_note_value
			peep_rollback(imm_note_start)
			arm64_load_scratch(r, v)
			return
		if ((regload_note_end != 0) && (regload_note_end == codepos)):
			int src = regload_note_reg
			peep_rollback(regload_note_start)
			arm64_mov_reg_reg(r, src)
			return
	arm64_mov_reg_reg(r, 0)   # mov xR,x0


/* mov eax, op(0x12, 0x345678); zero is 'xor eax,eax' (A2: two bytes,
   zero-extends on x64; it clobbers the flags, which no emitter keeps live
   across a value materialization) */
void mov_eax_int32(int v):
	if (target_isa == 3): ptx_mov_ax_int(v)
	elif (target_isa == 2): wasm_mov_eax_int(v)
	elif (target_isa == 1): arm64_mov_eax_int32(v)
	elif ((v == 0) && (addr_modes_disabled == 0)): emit(2, c"\x31\xc0")
	else:
		emit(1, c"\xb8")
		emit_int32(v)


/* mov rax, 0x1234567890123456 */
void mov_rax_int64(int v):
	if (target_isa == 3): ptx_mov_ax_int(v)
	elif (target_isa == 1): arm64_mov_rax_int64(v)
	else:
		emit_x64_opcode()
		emit(1, c"\xb8")
		emit_int64(v)


/* mov rax, imm64 with the immediate given as two 32-bit halves. The
   compiler itself may run as a 32-bit process, where a single int cannot
   carry a full 64-bit pattern (e.g. float64 literal bits). */
void mov_rax_int64_halves(int lo, int hi):
	if (target_isa == 3): ptx_mov_ax_int64_halves(lo, hi)
	elif (target_isa == 1): arm64_mov_rax_int64_halves(lo, hi)
	else:
		emit(2, c"\x48\xb8")
		emit_int32(lo)
		emit_int32(hi)


/* xor eax, imm32; on x64 this also zeroes the upper half of rax */
void xor_eax_int32(int v):
	if (target_isa == 3): ptx_xor_ax_int32(v)
	elif (target_isa == 2): wasm_ax_op_const(0x73, v)
	elif (target_isa == 1):
		# Only w9's low 32 bits reach the eor, but the scratch load spills
		# v into an 8-byte literal, and a bit-31 value (the float sign
		# mask) folds positive on a 64-bit host and negative on the 32-bit
		# seed — breaking the arm64 self-host fixpoint. Canonicalize to
		# the sign-extended-32 form both hosts can represent.
		int high = (v >> 31) & 1
		v = v & 2147483647
		if (high): v = v - 2147483647 - 1
		arm64_load_scratch(9, v)
		a64(op(0x4a, 0x090000))   # eor w0,w0,w9 (zero-extends upper half)
	else:
		emit(1, c"\x35")
		emit_int32(v)


/* movzx eax, byte [eax]: a zero-extending 8-bit load, for uint8 */
void promote_uint8_eax():
	if (target_isa == 3): ptx_ld_ax(c".u8")
	elif (target_isa == 2): wasm_promote_eax_op(0x2d)
	elif (target_isa == 1): arm64_promote_acc(op(0x39, 0x400000))   # ldrb w0,[x0]
	else:
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			lea_load_fold(2, c"\x0f\xb6")
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			addr_load_fold(0, 2, c"\x0f\xb6")
			return
		plain_load(0, 2, c"\x0f\xb6")


/* Zero-extending 32-bit load, for uint32: a plain 32-bit mov already
   zero-extends into rax on x64 (and is the full word on x86), where the
   promote_int32 path's movsxd would sign-extend a high-bit value. */
void promote_uint32_eax():
	if (target_isa == 3): ptx_ld_ax(c".u32")
	elif (target_isa == 2): wasm_promote_eax_op(0x28)
	elif (target_isa == 1): arm64_promote_acc(op(0xb9, 0x400000))   # ldr w0,[x0]
	else:
		if ((reg_lvalue_end != 0) && (reg_lvalue_end == codepos)):
			mov_eax_reg(regalloc_note_take())
			return
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			lea_load_fold(1, c"\x8b")
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			addr_load_fold(0, 1, c"\x8b")
			return
		plain_load(0, 1, c"\x8b")


/* movzx eax, word [eax]: a zero-extending 16-bit load. The promote_int16
   path sign-extends, which would corrupt float16 bit patterns. */
void promote_uint16_eax():
	if (target_isa == 3): ptx_ld_ax(c".u16")
	elif (target_isa == 2): wasm_promote_eax_op(0x2f)
	elif (target_isa == 1): arm64_promote_acc(op(0x79, 0x400000))   # ldrh w0,[x0]
	else:
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			lea_load_fold(2, c"\x0f\xb7")
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			addr_load_fold(0, 2, c"\x0f\xb7")
			return
		plain_load(0, 2, c"\x0f\xb7")


/* mov eax, imm32 -- on x64 too for a value in [0, 2^31), where the 32-bit
   write zero-extends into rax (5 bytes instead of the 10-byte movabs);
   anything else (negative, or past 2^31 on a 64-bit host) keeps the
   imm64 form. The test is host-independent: a 32-bit compiler cannot
   hold a value that the 64-bit one would classify differently, and the
   literals with bit 31 set are negative on both (CLAUDE.md). A negative
   value takes the 7-byte sign-extending simm32 form (REX.W C7 /0, A2;
   libs/asm decodes and re-encodes it byte-exact), the rest of the 64-bit
   range the movabs. */
void mov_eax_int(int v):
	if (target_isa == 2): wasm_mov_eax_int(v)
	elif (target_isa == 1):
		imm_note_start = codepos
		arm64_mov_rax_int64(v)
		imm_note_end = codepos
		imm_note_value = v
	else:
		int start = codepos
		# The note carries the value the target sees: the low 32 bits on
		# x86, and a value outside int32 (only a 64-bit host can pass one)
		# goes to the wide note, so both hosts fold the same constants
		if ((word_size == 4) && (target_isa == 0)): v = k64_wrap32(v)
		elif (target_isa == 0):
			if (((v >> 31) != 0) && ((v >> 31) != -1)):
				int hi = v >> 16
				hi = hi >> 16
				mov_rax_int64(v)
				wimm_note_start = start
				wimm_note_end = codepos
				wimm_note_hi = hi
				wimm_note_lo = k64_wrap32(v)
				return
		if ((word_size == 8) && ((v >> 31) == -1) && (addr_modes_disabled == 0)):
			# mov rax,simm32 (REX.W C7 /0 id): 7 bytes for a negative
			# value instead of the 10-byte movabs (A2; libs/asm decodes
			# C7 /0 since the unit)
			emit(3, c"\x48\xc7\xc0")
			emit_int32(v)
		elif ((word_size == 8) && ((v >> 31) != 0)): mov_rax_int64(v)
		else: mov_eax_int32(v)
		# PTX also reaches here (it has no early return above) but does not
		# advance codepos, so note it only for the x86 family. Every consumer
		# already early-returns on the other ISAs; this keeps the invariant
		# true where it is stated rather than only where it is enforced.
		if (target_isa == 0):
			imm_note_start = start
			imm_note_end = codepos
			imm_note_value = v
			if (ers_count != 0): xrt_add(start, 2, 0, v, 0, 0, 0, 0, 0, 0)


void add_eax_int32(int v):
	if (target_isa == 3): ptx_add_ax_int(v)
	elif (target_isa == 2): wasm_ax_op_const(0x6a, v)
	elif (target_isa == 1): arm64_add_eax_int32(v)
	else:
		if (k64_fold_unary('+', v)): return
		# Adding zero is a no-op; emitting nothing also keeps a current lea
		# or constant note current for the load that usually follows.
		if (v == 0): return
		# A constant offset from a local's address: fold it into the lea.
		if ((lea_note_end != 0) && (lea_note_end == codepos)):
			if (fold_add_fits(lea_note_disp, v)):
				int disp = lea_note_disp + v
				peep_rollback(lea_note_start)
				lea_eax_esp_plus(disp)
				return
		# A2: an offset from an address the note describes ('p.a.b',
		# 'a[i].f') grows its displacement; from a register-resident
		# pointer ('p.f', 'mov eax,R' directly before) it is one lea;
		# anything else keeps 'add eax,off', noted as [eax+off].
		if (addr_modes_disabled):
			emit_x64_opcode()
			emit(1, c"\x05") /* \x2d add eax,... */
			emit_int32(v)
			return
		if ((addr_note_end != 0) && (addr_note_end == codepos)):
			if (fold_add_fits(addr_note_disp, v) && disp_fits(addr_note_disp + v)):
				int abase = addr_note_base
				int aindex = addr_note_index
				int ascale = addr_note_scale
				int adisp = addr_note_disp + v
				peep_rollback(addr_note_start)
				addr_form(abase, aindex, ascale, adisp)
				return
		if ((regload_note_end != 0) && (regload_note_end == codepos)):
			int r = regload_note_reg
			peep_rollback(regload_note_start)
			addr_form(r, -1, 1, v)
			return
		addr_form(0, -1, 1, v)


/* imul eax, eax, imm32 */
void imul_eax_int32(int v):
	if (target_isa == 3): ptx_mul_ax_int(v)
	elif (target_isa == 2): wasm_ax_op_const(0x6c, v)
	elif (target_isa == 1): arm64_imul_eax_int32(v)
	else:
		if (k64_fold_unary('*', v)): return
		emit_x64_opcode()
		emit(2, c"\x69\xc0")
		emit_int32(v)


# Bumped once per machine call instruction actually emitted: by this
# function (every ordinary/indirect W call, and every builtin container
# op routed through grammar/stack_slot.w's rt_call_end, operator
# overload dispatch, generator resumption, or a 'new' allocation's
# implicit malloc — they all funnel through call_eax) and by
# code_generator/ffi.w's emit_ffi_call_inline (the one FFI call path
# that bypasses call_eax, used for variadic C imports). Declared here,
# ahead of grammar in the import order, so grammar/binary_op.w's
# operand_is_pure can read it: it snapshots this counter around an
# operand's parse to tell the '&'/'|' bool-bitwise condition hint
# whether the operand executed any call at all.
int emitted_call_count


void emit_x64_call_register(int reg);   /* below */
void emit_x64_ret();


void call_eax():
	if (target_isa == 3): error(c"gpu code cannot call functions")
	else:
		emitted_call_count = emitted_call_count + 1
		if (target_isa == 2):
			wasm_call_eax()
			return
		if (target_isa == 1):
			if (arm64_pac == 2):
				# pac=full: every W code pointer was paciza-signed at
				# materialization (be_code_ptr_sign), so authenticate and
				# branch. A forged pointer traps here on FPAC hardware.
				a64(op(0xd6, 0x3f081f))   # blraaz x0
				return
			a64(op(0xd6, 0x3f0000))   # blr x0
			return
		# Parked expression registers (A3) go to the real stack: the
		# callee may write any of them.
		ers_spill_all()
		# Loop-owned caller-saved registers survive the callee through
		# their homes (R3); nothing is emitted when no loop owns any.
		inline_real_calls = inline_real_calls + 1
		regalloc_call_spill()
		if (word_size == 8): emit_x64_call_register(0) /* call *%rax */
		else: emit(2, c"\xff\xd0") /* call *%eax */
		regalloc_call_reload()


void object_note_rel32(int pos);      /* code_generator/elf_object.w */
void object_rel32_rollback(int pos);


void call_relative32(int v):
	# The call pushes a real word (the string-literal emitters pop it
	# back): the parked words (A3) must be below it
	if (ers_count != 0): ers_spill_all()
	emit(1, c"\xe8")
	emit_int32(v)
	# --emit=obj splits code across sections: every call cell is a
	# candidate relocation (elf_object.w)
	if (elf_object): object_note_rel32(codepos - 4)


# Direct calls (docs/projects/codegen_gap_plan.md §2.4, unit A4): one
# `call rel32` to a W function whose arguments are already pushed, in
# place of call_eax's materialize/park/reload sequence. call_direct_to
# targets a code address that is known; call_direct_link leaves the
# displacement cell on a rel32 backpatch chain (the cell holds the
# previous cell's absolute address, code_offset ends the chain, exactly
# like the mov-imm chains of compiler/symbol_table.w) that
# rel_chain_patch resolves once the callee is defined. Both park the
# loop-owned registers around the call like call_eax and count for
# emitted_call_count. x86 family only: the callers check target_isa.
# Each returns the displacement cell -- its buffer offset for the known
# target, the new chain head (absolute) for the linked one -- so the
# REPL's late-binding registry can record it before the reload moves
# codepos on.
int call_direct_to(int v):
	emitted_call_count = emitted_call_count + 1
	ers_spill_all()
	inline_real_calls = inline_real_calls + 1
	regalloc_call_spill()
	call_relative32(v - (code_offset + codepos + 5))
	int slot = codepos - 4
	regalloc_call_reload()
	return slot


# A register call (unit O5, compiler/regalloc_scan.w's "register
# arguments" section): the n arguments' sources are in rc_src (a
# register, or 0 for the real stack word at rc_disp), their parameters'
# registers in rc_dst; no parked word is left (the caller consumed its
# parks). The loop-owned registers go to their homes first (a
# destination may be one of them), then the moves -- a parallel move,
# a cycle broken through ebx, which nothing holds between statements'
# operators -- and the stack loads, then `call rel32` to the entry.
int[8] rc_src
int[8] rc_disp
int[8] rc_dst
void regcall_moves(int n):
	int[8] pending
	int left = 0
	for j in range(n):
		pending[j] = (rc_src[j] != 0) && (rc_src[j] != rc_dst[j])
		if (pending[j]): left = left + 1
	while (left > 0):
		int moved = 0
		for a in range(n):
			if (pending[a] == 0): continue
			int blocked = 0
			for b in range(n):
				if (pending[b] && (b != a) && (rc_src[b] == rc_dst[a])): blocked = 1
			if (blocked): continue
			mov_reg_reg(rc_dst[a], rc_src[a])
			pending[a] = 0
			left = left - 1
			moved = 1
		if (moved == 0):
			int c = 0
			while (pending[c] == 0): c = c + 1
			mov_reg_reg(3, rc_dst[c])
			for d in range(n):
				if (pending[d] && (rc_src[d] == rc_dst[c])): rc_src[d] = 3
	for e in range(n):
		if (rc_src[e] == 0): emit_mem_insn(1, 1, c"\x8b", rc_dst[e], 4, -1, 1, rc_disp[e])

void call_regargs_to(int entry, int n):
	emitted_call_count = emitted_call_count + 1
	inline_real_calls = inline_real_calls + 1
	regalloc_call_spill()
	regcall_moves(n)
	call_relative32(entry - (code_offset + codepos + 5))
	regalloc_call_reload()


int call_direct_link(int head):
	if (head == 0): head = code_offset
	emitted_call_count = emitted_call_count + 1
	ers_spill_all()
	inline_real_calls = inline_real_calls + 1
	regalloc_call_spill()
	call_relative32(head)
	int slot = codepos + code_offset - 4
	regalloc_call_reload()
	return slot


void not_eax():
	if (target_isa == 3): ptx_not_ax()
	elif (target_isa == 2): wasm_not_eax()
	elif (target_isa == 1): a64(op(0xaa, 0x2003e0))   # mvn x0,x0
	else:
		# '~' of a constant is a constant (O1)
		if (k64_fold_unary('~', 0)): return
		int start = codepos
		emit_x64_opcode()
		emit(2, c"\xf7\xd0") /* not eax */
		if (ers_count != 0): xrt_add(start, 7, 0, 2, 0, 0, 0, 0, 0, 0)


/* push eax */
void push_eax():
	if (target_isa == 3): ptx_push_ax()
	elif (target_isa == 2): wasm_push_eax()
	elif (target_isa == 1): arm64_push_acc()
	else:
		# A real push: the parked registers (A3) must be below it, so
		# they go to the real stack first (nothing when none is parked)
		if (ers_count != 0): ers_spill_all()
		# Inlined rather than calling imm_note_current(): W has no inliner and
		# this is one of the hottest emitters in the compiler. target_isa == 0
		# is already established by the early returns above.
		int carried = 0
		if ((imm_note_end != 0) && (imm_note_end == codepos)): carried = 1
		int start = imm_note_start
		int value = imm_note_value
		# The pushed value came straight from a register-resident local
		# ('mov eax,R' is the instruction before the push): pop_ebx can
		# shuttle it as 'mov ebx,R' and an operator can read R itself.
		push_left_reg = 0
		push_left_kind = 0
		if ((regload_note_end != 0) && (regload_note_end == codepos)):
			push_left_reg = regload_note_reg
			push_left_start = regload_note_start
		int wide = 0
		if ((wimm_note_end != 0) && (wimm_note_end == codepos)): wide = 1
		push_note_start = codepos
		emit(1, c"\x50")
		push_note_end = codepos
		push_imm_end = 0
		push_wimm_end = 0
		if (carried):
			push_imm_start = start
			push_imm_end = codepos
			push_imm_value = value
		if (wide):
			push_wimm_start = wimm_note_start
			push_wimm_end = codepos
			push_wimm_hi = wimm_note_hi
			push_wimm_lo = wimm_note_lo


void push_ebx():
	if (target_isa == 3): ptx_push_bx()
	elif (target_isa == 2): wasm_push_ebx()
	elif (target_isa == 1): a64(op(0xf8, 0x1f8f81))   # str x1,[x28,#-8]!
	else:
		if (ers_count != 0): ers_spill_all()
		emit(1, c"\x53")


void pop_ebx():
	if (target_isa == 3): ptx_pop_bx()
	elif (target_isa == 2): wasm_pop_ebx()
	elif (target_isa == 1): arm64_pop_secondary()
	else:
		# Both operands constant, and the right one emitted EXACTLY one mov
		# directly after the push (push_imm_end == imm_note_start) -- so the
		# span from the left constant to here is mov, push, mov, and nothing
		# else can be hiding in it.
		# Either constant may also be a wide one (O1: the wide notes).
		int armed = 0
		int right = imm_note_value
		int left = push_imm_value
		int start = push_imm_start
		int rhi = 0
		int lhi = 0
		int rstart = -1
		if ((imm_note_end != 0) && (imm_note_end == codepos)):
			rstart = imm_note_start
			rhi = right >> 31
		elif ((wimm_note_end != 0) && (wimm_note_end == codepos)):
			rstart = wimm_note_start
			rhi = wimm_note_hi
			right = wimm_note_lo
		if ((rstart >= 0) && k64_left(rstart)):
			armed = 1
			start = k64_lstart
			lhi = k64_lhi
			left = k64_llo
		# Register shuttle: 'push eax; <one simple instruction>; pop ebx' --
		# the right operand a constant or a folded local load emitted directly
		# after the push -- becomes 'mov ebx,eax; <instruction>'. Without the
		# push the local's esp displacement shrinks by one word; a load of the
		# pushed temporary itself (disp < word_size) is left alone.
		if ((armed == 0) && (push_note_end != 0)):
			# Which simple right operand followed the push: 1 a constant
			# (one the x64 ALU immediate forms can carry: a signed
			# 32-bit value), 2 a local load, 3 a register read.
			int kind = 0
			int value = right
			int disp = load_note_disp - word_size
			int oplen = load_note_oplen
			char* op = load_note_op
			int reg = regload_note_reg
			if ((imm_note_end != 0) && (imm_note_end == codepos) && (imm_note_start == push_note_end)):
				kind = 1
			elif ((load_note_end != 0) && (load_note_end == codepos) && (load_note_start == push_note_end) && (load_note_disp >= word_size)):
				kind = 2
			elif ((regload_note_end != 0) && (regload_note_end == codepos) && (regload_note_start == push_note_end)):
				kind = 3
			# A narrow local load after a park is the retarget's (O6,
			# xrt_consume): 'mov ecx,[esp+d]; op eax,ecx', or 'op
			# eax,R' for a register left operand, instead of the shuttle's
			# 'mov ebx,eax; mov eax,[esp+d]; op eax,ebx'
			if ((kind == 2) && (load_note_is_word() == 0) && (ers_count != 0) && (ers_start[ers_count - 1] == push_note_start)): kind = 0
			if (kind != 0):
				int left_reg = push_left_reg
				int left_start = push_left_start
				int left_kind = push_left_kind
				peep_rollback(push_note_start)
				# The left operand read a register: shuttle it directly
				# (R3) instead of through the accumulator.
				if (left_reg != 0): peep_rollback(left_start)
				# A folded park (A3) never put the left operand in eax:
				# its one instruction comes back first (a register read
				# shuttles below without touching eax).
				if ((left_reg == 0) && (left_kind != 0)): push_left_restore()
				int start = codepos
				if (left_reg != 0): mov_ebx_reg(left_reg)
				else:
					emit_x64_opcode()
					emit(2, c"\x89\xc3") /* mov ebx,eax */
				if (kind == 1): mov_eax_int(value)
				elif (kind == 2): emit_esp_load(oplen, op, disp)
				else: mov_eax_reg(reg)
				imm_note_end = 0
				push_imm_end = 0
				binfold_end = 0
				shuttle_start = start
				shuttle_end = codepos
				shuttle_kind = kind
				shuttle_left_reg = left_reg
				shuttle_value = value
				shuttle_disp = disp
				shuttle_oplen = oplen
				shuttle_op = op
				shuttle_reg = reg
				# A 64-bit constant has no immediate ALU form
				if ((kind == 1) && (word_size == 8) && ((value >> 31) != 0) && ((value >> 31) != -1)): shuttle_end = 0
				# Only the word-sized load folds into an ALU operand
				if (kind == 2):
					if (word_size == 8):
						if ((oplen != 2) || ((op[0] & 255) != 0x48) || ((op[1] & 255) != 0x8b)): shuttle_end = 0
					elif ((oplen != 1) || ((op[0] & 255) != 0x8b)): shuttle_end = 0
				return
		# A parked left operand (A3) comes out of its register, noted so
		# the operator can read the register itself
		ers_pop_ebx()
		imm_note_end = 0
		push_imm_end = 0
		binfold_end = 0
		if (armed):
			binfold_start = start
			binfold_end = codepos
			binfold_left = left
			binfold_right = right
			binfold_lhi = lhi
			binfold_rhi = rhi


void pop_eax():
	if (target_isa == 3): ptx_pop_ax()
	elif (target_isa == 2): wasm_pop_eax()
	elif (target_isa == 1): a64(op(0xf8, 0x408780))   # ldr x0,[x28],#8
	else: ers_pop_eax()


/* mov eax, ebx */
void mov_eax_ebx():
	if (target_isa == 3): ptx_mov_ax_bx()
	elif (target_isa == 2): wasm_mov_eax_ebx()
	elif (target_isa == 1): a64(op(0xaa, 0x0103e0))   # mov x0,x1
	else:
		emit_x64_opcode()
		emit(2, c"\x89\xd8")


/* lea eax,[esp+disp], disp8 when it fits (the loads that fold this lea
   already pick the short form through emit_eax_esp_disp). The note
   records positions, not a length, so lea_load_fold and the add_eax_int32
   re-emission are unaffected by the width. */
void lea_eax_esp_plus(int v):
	if (target_isa == 3): ptx_lea_ax_sp(v)
	elif (target_isa == 2): wasm_lea_eax_esp_plus(v)
	elif (target_isa == 1): arm64_lea_eax_esp_plus(v)
	else:
		# The address of a parked word (A3): it has none until spilled
		if (ers_slot_reg(v) != 0): ers_spill_all()
		int start = codepos
		emit_x64_opcode()
		emit(1, c"\x8d")
		esp_lea_below = 1
		emit_eax_esp_disp(v)
		esp_lea_below = 0
		lea_note_start = start
		lea_note_end = codepos
		lea_note_disp = v


/* mov eax,[esp+op(0x12, 0x345678)] */
void mov_eax_esp_plus(int v):
	if (target_isa == 3): ptx_ld_ax_sp(v)
	elif (target_isa == 2): wasm_mov_eax_esp_plus(v)
	elif (target_isa == 1): arm64_ldr_reg_wsp(0, v)
	else:
		# Noted like a folded local load, so a slot read as the right
		# operand of a binary operator (a range loop's end slot against
		# its loop variable, say) takes pop_ebx's register shuttle too.
		if (word_size == 8): emit_esp_load(2, c"\x48\x8b", v)
		else: emit_esp_load(1, c"\x8b", v)


/* mov ebx,[esp] */
void mov_ebx_esp():
	if (target_isa == 3): ptx_ld_bx_sp(0)
	elif (target_isa == 2): wasm_mov_ebx_esp()
	elif (target_isa == 1): a64(op(0xf9, 0x400381))   # ldr x1,[x28]
	else:
		int r = ers_slot_reg(0)
		if (r != 0):
			ers_mov_ebx_reg(r)
			return
		emit_x64_opcode()
		emit(3, c"\x8b\x1c\x24")


/* mov ebx,[esp+op(0x12, 0x345678)] */
void mov_ebx_esp_plus(int v):
	if (target_isa == 3): ptx_ld_bx_sp(v)
	elif (target_isa == 2): wasm_mov_ebx_esp_plus(v)
	elif (target_isa == 1): arm64_ldr_reg_wsp(1, v)
	else:
		int r = ers_slot_reg(v)
		if (r != 0):
			ers_mov_ebx_reg(r)
			return
		emit_x64_opcode()
		emit(3, c"\x8b\x9c\x24")
		emit_int(esp_disp(v))


/* add ebx, op(0x12, 0x345678) */
void add_ebx_int32(int v):
	if (target_isa == 3): ptx_add_bx_int(v)
	elif (target_isa == 2): wasm_add_ebx_int(v)
	elif (target_isa == 1): arm64_add_ebx_int32(v)
	else:
		emit_x64_opcode()
		emit(2, c"\x81\xc3")
		emit_int32(v)


/* push dword [eax+op(0x12, 0x345678)] */
void push_eax_plus(int v):
	if (target_isa == 3): ptx_push_ax_plus(v)
	elif (target_isa == 2): wasm_push_eax_plus(v)
	elif (target_isa == 1): arm64_push_eax_plus(v)
	else:
		if (ers_count != 0): ers_spill_all()
		emit(2, c"\xff\xb0")
		emit_int32(v)


/* mov [esp+op(0x12, 0x345678)], eax */
void store_stack_var(int variable_offset):
	if (target_isa == 3): ptx_st_sp_ax(variable_offset)
	elif (target_isa == 2): wasm_store_stack_var(variable_offset)
	elif (target_isa == 1): arm64_str_reg_wsp(0, variable_offset)
	else:
		int r = ers_slot_reg(variable_offset)
		if (r != 0):
			mov_reg_eax(r)
			return
		emit_x64_opcode()
		emit(3, c"\x89\x84\x24")
		emit_int(esp_disp(variable_offset))


/* mov [esp+op(0x12, 0x345678)], ebx */
void store_ebx_stack_var(int variable_offset):
	if (target_isa == 3): ptx_st_sp_bx(variable_offset)
	elif (target_isa == 2): wasm_store_ebx_stack_var(variable_offset)
	elif (target_isa == 1): arm64_str_reg_wsp(1, variable_offset)
	else:
		int r = ers_slot_reg(variable_offset)
		if (r != 0):
			mov_reg_ebx(r)
			return
		emit_x64_opcode()
		emit(3, c"\x89\x9c\x24")
		emit_int(esp_disp(variable_offset))


/* add esp, (n * word_size). Popping nothing emits nothing: the block-end
   pop of a scope that held no locals was 'add esp,0' at 2.3% of the
   instructions in bin/wv3 (docs/projects/register_allocation_pgo.md
   §1.1, unit R1). The site may be a jump target, but an instruction that
   emits nothing only moves the label; the sp-relative notes above stay
   valid across it because the stack does not move. */
void be_pop(int n):
	if (n == 0): return
	# The parked words (A3) are the top ones: dropping one costs nothing
	while ((ers_count != 0) && (n > 0)):
		ers_pop_top()
		n = n - 1
	if (n == 0): return
	if (target_isa == 3): ptx_be_pop(n)
	elif (target_isa == 2): wasm_be_pop(n)
	elif (target_isa == 1): arm64_be_pop(n)
	else:
		# unreachable after a 'ret' or 'jmp' (O1)
		if (term_unreachable()): return
		emit_x64_opcode()
		emit(6, c"\x81\xc4....")
		save_int(code + codepos - 4, n << word_size_log2)


void jmp_zero_int32(int v):
	if (target_isa == 1): arm64_emit_cbz(v)   # cbz x0, <link/placeholder>
	else:
		if (ers_count != 0): ers_spill_all()
		emit_x64_opcode()
		emit(4, c"\x85\xc0\x0f\x84") /* test %eax,%eax ; je ... */
		emit_int32(v)


void jmp_nonzero_int32(int v):
	if (target_isa == 1): arm64_emit_cbnz(v)   # cbnz x0, <link/placeholder>
	else:
		if (ers_count != 0): ers_spill_all()
		emit_x64_opcode()
		emit(4, c"\x85\xc0\x0f\x85") /* test %eax,%eax ; jne ... */
		emit_int32(v)


void jmp_int32(int v):
	if (target_isa == 1): arm64_emit_b(v)   # b <link/placeholder>
	else:
		if (ers_count != 0): ers_spill_all()
		emit(1, c"\xe9") /* jmp ... */
		emit_int32(v)


########################### inline data blob regions ##########################
# A blob region wraps grammar-side emission of raw data words through the
# ordinary code helpers (grammar/json_builtin.w's to_json/from_json
# descriptor blobs). On the native targets the blob stays in the
# instruction stream behind an unconditional jump — byte-identical to the
# classic jmp_int32 + be_branch_patch pair. On wasm code is not readable
# memory, so the region instead redirects the emission cursor into the RW
# data buffer (code_generator/wasm.w) and no jump exists at all. Images
# the loader slides (ELF PIE, every Mach-O file) use the same cursor swap
# so descriptor pointers can be relocated; code_offset + codepos yields
# data addresses either way. In-process code runs at its final address,
# so its blobs stay in the instruction stream.

# 1 when the output is loaded at an address unknown at compile time.
int be_image_slides():
	return elf_pie || macho_image


int be_blob_in_data():
	return (target_isa == 2) || be_image_slides()


int be_blob_begin():
	if (be_blob_in_data()):
		be_notes_reset()
		wasm_blob_begin()
		return 0
	jmp_int32(1337030)
	return codepos


# A pointer word inside a descriptor blob. Slid images' blobs live in data;
# ordinary integers (lengths, kinds, offsets) must never be rebased.
void be_blob_pointer(int v):
	if (be_image_slides() && (v != 0)): rebase_note(code_offset + codepos)
	emit_target_word(v)


void be_blob_end(int p):
	if (be_blob_in_data()):
		wasm_blob_end()
		be_notes_reset()
	else:
		# The blob holds unaligned bytes; realign so the jump lands on an
		# instruction boundary (a no-op on x86).
		be_align_code()
		be_notes_reset()
		be_branch_patch(p, codepos)


###################### structured control-flow regions ########################
# The grammar's branch protocol (docs/projects/wasm_backend.md D3). Every
# forward jump the grammar emits targets the end of an enclosing region
# opened earlier, and every backward jump targets the start of an enclosing
# region — W has no goto, so this covers all of them. Expressing that
# structure explicitly is what lets a target without arbitrary branches
# (WebAssembly's block/loop/br) lower control flow at all; on x86/x64/arm64
# the helpers reproduce the original jump-and-patch bytes exactly, so those
# targets are unaffected.
#
# Protocol: be_ctrl_block() opens a forward-merge region whose branches land
# at its be_ctrl_end(); be_ctrl_loop() opens a backward region whose
# branches land at its start. be_br* branch to an open region by handle.
# Regions strictly nest: be_ctrl_end pops the most recently opened region
# (LIFO), which is what lets a wasm backend compute label depths at branch
# time. On x86/x64/arm64, block regions keep the classic patch chain
# (each site's displacement field holds the previous site's codepos, 0 ends
# the chain) resolved at be_ctrl_end; loop regions record their start and
# patch each branch immediately.

int* ctrl_kind_stack    # 0 = forward merge (block), 1 = backward (loop)
int* ctrl_val_stack     # block: patch-chain head; loop: start codepos
int* ctrl_tag_stack     # 0 = plain; 1 / 2 = a condition chain's false / true region (grammar/cond_branch.w)
int ctrl_stack_pos
int ctrl_stack_capacity

# Grown on demand so deeply nested control flow (an if whose body is
# another if, ...) is bounded by the tokenizer's nesting guard, not by a
# fixed array size. Entries are word-sized ints, so sizes use
# __word_size__ (not 4) -- the f13ab7f lesson: int-array byte counts halve
# a word-sized buffer on 64-bit hosts and corrupt the heap.
void ctrl_stack_reserve():
	if (ctrl_stack_capacity == 0):
		ctrl_stack_capacity = 256
		ctrl_kind_stack = cast(int*, malloc(ctrl_stack_capacity * __word_size__))
		ctrl_val_stack = cast(int*, malloc(ctrl_stack_capacity * __word_size__))
		ctrl_tag_stack = cast(int*, malloc(ctrl_stack_capacity * __word_size__))
		return
	if (ctrl_stack_pos >= ctrl_stack_capacity):
		int old = ctrl_stack_capacity * __word_size__
		ctrl_stack_capacity = ctrl_stack_capacity * 2
		int x = ctrl_stack_capacity * __word_size__
		ctrl_kind_stack = cast(int*, realloc(ctrl_kind_stack, old, x))
		ctrl_val_stack = cast(int*, realloc(ctrl_val_stack, old, x))
		ctrl_tag_stack = cast(int*, realloc(ctrl_tag_stack, old, x))

int be_ctrl_block():
	# A region's end is a jump target: no parked register (A3) may be
	# live inside it, so the open spills them
	if (ers_count != 0): ers_spill_all()
	ctrl_stack_reserve()
	ctrl_kind_stack[ctrl_stack_pos] = 0
	ctrl_val_stack[ctrl_stack_pos] = 0
	ctrl_tag_stack[ctrl_stack_pos] = 0
	ctrl_stack_pos = ctrl_stack_pos + 1
	if (target_isa == 3):
		# The region's value is a PTX label id; its "Ln:" line lands at
		# the merge point in be_ctrl_end.
		ctrl_val_stack[ctrl_stack_pos - 1] = ptx_new_label()
	if (target_isa == 2): wasm_ctrl_block()
	return ctrl_stack_pos - 1

# A block region tagged for a condition chain (grammar/cond_branch.w):
# 1 collects the branches taken when the chain is false, 2 those taken
# when it is true. The consumer merges or ends it by the tag.
int be_ctrl_block_tagged(int tag):
	int h = be_ctrl_block()
	ctrl_tag_stack[h] = tag
	return h

int be_ctrl_loop():
	if (ers_count != 0): ers_spill_all()
	be_notes_reset()
	ctrl_stack_reserve()
	ctrl_kind_stack[ctrl_stack_pos] = 1
	ctrl_val_stack[ctrl_stack_pos] = codepos
	ctrl_tag_stack[ctrl_stack_pos] = 0
	ctrl_stack_pos = ctrl_stack_pos + 1
	if (target_isa == 3):
		# Backward region: the label is placed at the loop start, here.
		int ptx_loop_label = ptx_new_label()
		ctrl_val_stack[ctrl_stack_pos - 1] = ptx_loop_label
		ptx_place_label(ptx_loop_label)
	if (target_isa == 2): wasm_ctrl_loop()
	return ctrl_stack_pos - 1

# A branch site just emitted with region h's chain head in its displacement
# field becomes the new chain head (no-op for loop regions, which patch
# immediately). The bounds-check helpers below use this to thread their
# condition-coded branches through the same protocol.
void be_ctrl_link(int h):
	if (ctrl_kind_stack[h] == 0): ctrl_val_stack[h] = codepos

# The displacement field a new branch into region h starts with, and
# the bookkeeping once it is emitted: a loop region patches the branch to
# its start at once, a block region threads it into its patch chain.
int be_br_link(int h):
	if (ctrl_kind_stack[h]): return 0
	return ctrl_val_stack[h]

void be_br_linked(int h):
	if (ctrl_kind_stack[h]): be_branch_patch(codepos, ctrl_val_stack[h])
	else: be_ctrl_link(h)

# A branch patched to target makes it a jump target: when that is
# codepos, the code emitted next is reachable again.
void term_note_land(int target):
	if (target == codepos): term_note_end = 0

# 1 when codepos is unreachable (O1, the terminator note): the last
# instruction was a 'ret' or an unconditional 'jmp' and no jump target
# has been placed since. Nothing is parked then (a park would have been
# spilled before the jump); the check keeps that a precondition.
int term_unreachable():
	if ((target_isa != 0) || (term_note_end == 0) || (term_note_end != codepos) || (ers_count != 0)): return 0
	term_notes_elided = term_notes_elided + 1
	return 1

# Branch to region h always (cond 0), or when the accumulator is zero
# (cond 1) or nonzero (cond 2).
void be_br_on(int cond, int h):
	if (target_isa == 3):
		if (cond == 0): ptx_bra(ctrl_val_stack[h])
		elif (cond == 1): ptx_bra_zero(ctrl_val_stack[h])
		else: ptx_bra_nonzero(ctrl_val_stack[h])
	elif (target_isa == 2): wasm_br_on(cond, ctrl_stack_pos - 1 - h)
	else:
		if (cond == 0):
			# An unconditional branch directly after a 'ret' or 'jmp' is
			# unreachable (O1): the 'jmp' past the else arms after a
			# 'return', a loop's back edge after a 'break'
			if (term_unreachable()): return
			jmp_int32(be_br_link(h))
			be_br_linked(h)
			if (target_isa == 0): term_note_end = codepos
			return
		elif (cond == 1): jmp_zero_int32(be_br_link(h))
		else: jmp_nonzero_int32(be_br_link(h))
		be_br_linked(h)

void be_br(int h):
	be_br_on(0, h)

void be_br_zero(int h):
	be_br_on(1, h)

void be_br_nonzero(int h):
	be_br_on(2, h)

# Comparison-branch fusion (docs/projects/optimization.md §1.3):
# alu_cmp_set notes where its setCC+movzx materialization begins and
# ends; a discard-context branch emitted while the note is current
# (nothing emitted in between) rolls the materialization back and
# branches on the cmp's flags directly — cmp;jCC instead of
# cmp;setCC;movzx;test;jCC on x86. ARM64 records its CSET instead,
# yielding CMP;B.cond rather than CMP;CSET;CBZ/CBNZ. Other ISAs take
# the plain path.
int cmp_fuse_start
int cmp_fuse_end
int cmp_fuse_cc

# Shared by the integer compare emitters; ARM64 records its CSET, x86
# records SETcc/MOVZX. The condition stays in the common setcc vocabulary.
void be_cmp_note_record(int start, int cc):
	cmp_fuse_start = start
	cmp_fuse_end = codepos
	cmp_fuse_cc = cc

# Invalidate the fusion note. Must be called wherever codepos moves
# backward (REPL/wdbg checkpoint rollback): a stale note aliasing a
# later codepos would otherwise let a discard branch roll back over
# bytes that are not a comparison.
void be_cmp_note_reset():
	cmp_fuse_end = 0

# Move codepos back to pos (a fold consuming the instructions after it)
# and drop every note that ended past pos: those notes described the
# bytes being discarded, and a stale end could otherwise alias a later
# codepos. Every fold's rollback goes through here.
void peep_rollback(int pos):
	codepos = pos
	if (elf_object): object_rel32_rollback(pos)
	# A park whose bytes are discarded is gone (A3): the accumulator holds
	# its value again, exactly as after rolling back a real push
	while ((ers_count != 0) && (ers_start[ers_count - 1] >= pos)): ers_pop_top()
	if ((ers_spill_end != 0) && (pos <= ers_spill_end)):
		# The last spill's pushes are discarded too (a rollback to
		# their end drops them as well: the parks were spilled for
		# the bytes being discarded): its parks are back in their
		# registers, which nothing has written since
		if ((pos > ers_spill_start) && (pos < ers_spill_end)): ers_internal(c"fold rolled back into a spill")
		if (pos > ers_spill_start): codepos = ers_spill_start
		if (ers_count != 0): ers_internal(c"fold rolled back over a spill with parks above it")
		int i = 0
		while (i < ers_spill_count):
			ers_reg[i] = ers_spill_reg[i]
			ers_start[i] = ers_spill_at[i]
			ers_kend[i] = 0
			ers_used = ers_used | (1 << ers_reg[i])
			i = i + 1
		ers_count = ers_spill_count
		ers_spills = ers_spills - ers_spill_count
		ers_spill_end = ers_spill_prev_end
		ers_spill_prev_end = 0
		if ((ers_spill_end != 0) && (pos < ers_spill_end)): ers_internal(c"fold rolled back across two spills")
	if (ebxreg_end > pos): ebxreg_end = 0
	if (imm_note_end > pos): imm_note_end = 0
	if (push_imm_end > pos): push_imm_end = 0
	if (wimm_note_end > pos): wimm_note_end = 0
	if (push_wimm_end > pos): push_wimm_end = 0
	if (cg_note_end > pos): cg_note_end = 0
	if (term_note_end > pos): term_note_end = 0
	if (binfold_end > pos): binfold_end = 0
	if (cmp_fuse_end > pos): cmp_fuse_end = 0
	if (lea_note_end > pos): lea_note_end = 0
	if (load_note_end > pos): load_note_end = 0
	if (push_note_end > pos): push_note_end = 0
	if (reg_lvalue_end > pos): reg_lvalue_end = 0
	if (direct_callee_end > pos): direct_callee_kind = 0
	if (regload_note_end > pos): regload_note_end = 0
	if (shuttle_end > pos): shuttle_end = 0
	if (binop_end > pos): binop_end = 0
	if (addr_note_end > pos): addr_note_end = 0
	if (memload_end > pos): memload_end = 0
	# the trace entries past the rollback (O6); codepos, not pos: a
	# spill rollback may have moved further back
	while ((xrt_n > 0) && (xrt_f[(xrt_n - 1) * 12 + 1] > codepos)): xrt_n = xrt_n - 1
	if (xrt_pop_end > codepos): xrt_pop_end = 0

# A jump target is about to be placed at codepos: no fold may reach back
# across it (a branch patched to land here would then point into, or
# past, the rewritten bytes).
void be_notes_reset():
	if (ers_count != 0): ers_assert_none()
	# nor may a fold undo a spill that lies behind it: the bytes that
	# follow belong to another statement or an inlined body, whose first
	# instruction a fold may well roll back (unit A5's site spill is
	# followed by the body's first byte, not by the push that caused it)
	ers_spill_end = 0
	ers_spill_prev_end = 0
	xrt_n = 0
	be_cmp_note_reset()
	be_imm_note_reset()

# jCC rel32 threading region h's chain protocol (the two cases of
# be_br_zero). x86 family only: callers have already checked target_isa.
void be_br_cc(int jcc_opcode, int h):
	if (ers_count != 0): ers_spill_all()
	emit_int8(15)
	emit_int8(jcc_opcode)
	emit_int32(be_br_link(h))
	be_br_linked(h)

# jCC condition codes pair via the low bit (0x84 je <-> 0x85 jne, ...)
int jcc_invert(int jcc_opcode):
	if (jcc_opcode & 1): return jcc_opcode - 1
	return jcc_opcode + 1

# A discard-context branch on a constant the immediately preceding
# mov_eax_int loaded ('while (1)', 'if (0)', the bottom test of a rotated
# constant-condition loop, docs/projects/codegen_gap_plan.md §2.5): the
# load is dropped and the branch becomes an unconditional jmp when the
# constant decides it is taken, or nothing at all when it never is. The
# accumulator is dead on both edges by the discard contract, so the
# dropped load is unobservable. x86 family only (the immediate note is),
# and part of unit A7: --no-loop-rotate keeps the test, so the opt-out
# emits exactly the pre-unit bytes. Returns 1 when it handled the branch.
int be_br_const_discard(int h, int on_nonzero):
	if ((target_isa != 0) || loop_rotate_disabled || (imm_note_end == 0) || (imm_note_end != codepos)): return 0
	int taken = (imm_note_value != 0) == on_nonzero
	peep_rollback(imm_note_start)
	imm_note_end = 0
	if (taken): be_br(h)
	return 1

# Discard-context twins of be_br_zero/be_br_nonzero for callers that
# never read the accumulator after the branch on either edge (if/while/
# for/switch/ternary conditions) — NOT &&/||, whose short-circuit edge
# carries the operand value in the accumulator to the booleanize step.
# When the accumulator holds a comparison materialized by the
# immediately preceding alu_cmp_set, drop the materialization and branch
# on the cmp's flags; a setCC opcode maps to its jCC twin by
# subtracting 0x10. ARM64 drops CSET and uses the same CMP flags in
# B.cond (the existing imm19 branch-link format).
void be_br_zero_discard(int h):
	if ((target_isa <= 1) && (cmp_fuse_end != 0) && (cmp_fuse_end == codepos)):
		int cc = cmp_fuse_cc
		peep_rollback(cmp_fuse_start)
		# this branch is taken when the condition is false: invert
		if (target_isa == 1):
			arm64_bounds_branch(jcc_invert(arm64_setcc_cond(cc)), be_br_link(h))
			be_br_linked(h)
		else: be_br_cc(jcc_invert(cc - 0x10), h)
		cmp_fuse_end = 0
		return
	if (be_br_const_discard(h, 0)): return
	be_br_zero(h)

void be_br_nonzero_discard(int h):
	if ((target_isa <= 1) && (cmp_fuse_end != 0) && (cmp_fuse_end == codepos)):
		int cc = cmp_fuse_cc
		peep_rollback(cmp_fuse_start)
		if (target_isa == 1):
			arm64_bounds_branch(arm64_setcc_cond(cc), be_br_link(h))
			be_br_linked(h)
		else: be_br_cc(cc - 0x10, h)
		cmp_fuse_end = 0
		return
	if (be_br_const_discard(h, 1)): return
	be_br_nonzero(h)

# A rotated loop (docs/projects/codegen_gap_plan.md §2.5, unit A7) enters
# by jumping over its body to the condition at the bottom: be_loop_entry
# emits the jump and returns its site, be_loop_entry_land resolves it to
# the current position, which is a jump target like any region end. The
# site is a plain forward branch outside the region protocol (it crosses
# the loop region, which the protocol's LIFO nesting cannot express).
# x86 family and arm64 only; the structured-control ISAs never rotate.
int be_loop_entry():
	jmp_int32(0)
	return codepos

void be_loop_entry_land(int site):
	be_notes_reset()
	be_branch_patch(site, codepos)

# Pop region h, which must be the top of the stack, and hand its
# pending branch sites to the open region target below it instead of
# resolving them here: a block target threads them into its own patch
# chain (they land wherever it ends), a loop target resolves them to
# its start now. This is how a condition chain's per-operand branches
# reach the enclosing if/while's false target (grammar/cond_branch.w).
# x86 family only: the chain lives in rel32 fields; the other ISAs never
# request a merge.
void be_ctrl_merge(int h, int target):
	if ((target_isa != 0) || (h != ctrl_stack_pos - 1) || (target >= h) || (target < 0)):
		error(c"internal error: be_ctrl_merge outside its protocol")
	ers_assert_none()
	ctrl_stack_pos = h
	int chain = ctrl_val_stack[h]
	if (chain == 0): return
	if (ctrl_kind_stack[target]):
		while (chain):
			int next_site = be_branch_link_get(chain)
			be_branch_patch(chain, ctrl_val_stack[target])
			chain = next_site
		return
	int tail = chain
	while (be_branch_link_get(tail)): tail = be_branch_link_get(tail)
	be_branch_link_set(tail, ctrl_val_stack[target])
	ctrl_val_stack[target] = chain

# Close the most recently opened region. Block regions resolve their patch
# chain to the current position (their merge point); loop regions have
# nothing to patch.
void be_ctrl_end(int h):
	# A forward region no branch entered is no jump target: code after
	# a 'ret' or 'jmp' stays unreachable across its end (O1), so a
	# 'break' folded into an 'if 1:' leaves no dead unwind behind it
	int term_end = term_note_end
	be_notes_reset()
	if ((target_isa == 0) && (ctrl_kind_stack[h] == 0) && (ctrl_val_stack[h] == 0)): term_note_end = term_end
	ctrl_stack_pos = ctrl_stack_pos - 1
	if (target_isa == 3):
		# Forward regions place their merge label here; backward regions
		# placed theirs at the loop start.
		if (ctrl_kind_stack[h] == 0): ptx_place_label(ctrl_val_stack[h])
	elif (target_isa == 2): wasm_ctrl_end()
	else:
		if (ctrl_kind_stack[h]): return
		int chain = ctrl_val_stack[h]
		while (chain):
			int next_site = be_branch_link_get(chain)
			be_branch_patch(chain, codepos)
			chain = next_site


void inc_dword_esp_plus(int v):
	if (target_isa == 3): ptx_inc_sp_slot(v)
	elif (target_isa == 2): wasm_inc_dword_esp_plus(v)
	elif (target_isa == 1): arm64_inc_dword_esp_plus(v)
	else:
		int r = ers_slot_reg(v)
		if (r != 0):
			add_reg_int8(r, 1)
			return
		emit_x64_opcode()
		emit(3, c"\xff\x84\x24") /* inc dword[esp+op(0x12, 0x345678)] */
		emit_int(esp_disp(v))


void overflow_neg();
void neg_eax():
	if (overflow_armed):
		overflow_neg()
		return
	if (target_isa == 3): ptx_neg_ax()
	elif (target_isa == 2): wasm_neg_eax()
	elif (target_isa == 1): a64(op(0xcb, 0x0003e0))   # neg x0,x0
	else:
		# 'mov eax,imm ; neg eax' is one negated constant (A2), which keeps
		# the immediate note for the folds after it; the exact fold (O1)
		# also negates a wide constant and the most negative int32.
		if ((addr_modes_disabled == 0) && k64_fold_unary('-', 0)): return
		int start = codepos
		emit_x64_opcode()
		emit(2, c"\xf7\xd8") /* neg %eax */
		if (ers_count != 0): xrt_add(start, 7, 0, 3, 0, 0, 0, 0, 0, 0)


void add_dword_esp_plus_eax(int v):
	if (target_isa == 3): ptx_add_sp_slot_ax(v)
	elif (target_isa == 2): wasm_add_dword_esp_plus_eax(v)
	elif (target_isa == 1): arm64_add_dword_esp_plus_eax(v)
	else:
		int r = ers_slot_reg(v)
		if (r != 0):
			add_reg_eax(r)
			return
		emit_x64_opcode()
		emit(3, c"\x01\x84\x24") /* add [esp+op(0x12, 0x345678)], eax */
		emit_int(esp_disp(v))


/* add word-sized [esp+offset], imm32 */
void add_stack_word_int32(int offset, int v):
	if (target_isa == 3): ptx_add_sp_slot_int(offset, v)
	elif (target_isa == 2): wasm_add_stack_word_int32(offset, v)
	elif (target_isa == 1): arm64_add_stack_word_int32(offset, v)
	else:
		int r = ers_slot_reg(offset)
		if (r != 0):
			emit_alu_reg_imm(0, r, v)
			return
		emit_x64_opcode()
		emit(3, c"\x81\x84\x24")
		emit_int(esp_disp(offset))
		emit_int32(v)


############################ word-width ALU helpers ############################
# Each helper emits one binary operator's code at the target word width:
# emit_x64_opcode() prefixes REX.W so 64-bit pointers are not truncated.

# The register-operand fold (R3): an ALU operator (ext as in
# emit_alu_reg_imm) whose operands came through the shuttle note rolls
# 'mov ebx,<left>; mov eax,X' back and emits '[mov eax,R_left;] op eax,X',
# noting the sequence for regalloc_reg_store. Returns 1 when it emitted
# the operator, 0 when the note is not current (the caller emits
# 'op eax,ebx'). x86 family only; callers have established target_isa.
int shuttle_alu(int ext):
	if ((shuttle_end == 0) || (shuttle_end != codepos)): return 0
	int kind = shuttle_kind
	int left_reg = shuttle_left_reg
	int value = shuttle_value
	int disp = shuttle_disp
	int reg = shuttle_reg
	peep_rollback(shuttle_start)
	int start = codepos
	if (left_reg != 0): mov_eax_reg(left_reg)
	int op_start = codepos
	emit_alu_reg_x(ext, 0, kind, value, disp, reg)
	if (ers_count != 0): xrt_add_alu(op_start, ext, kind, value, disp, reg)
	binop_start = start
	binop_end = codepos
	binop_op = ext
	binop_left_reg = left_reg
	binop_kind = kind
	binop_value = value
	binop_disp = disp
	binop_reg = reg
	return 1

# The compare twin: 'cmp eax,X', or 'cmp R_left,X' when the left operand
# is a register (its value need not pass through eax at all). Emits the
# cmp only; the caller materializes or fuses the flags, and passes the
# setCC byte it will use (alu_cmp_set): a load directly before the
# shuttle compared against a constant becomes 'cmp [mem],imm' at the
# load's width (A2, memload_cmp_width) — the compared value is dead
# after the compare, since the setCC or the fused branch is all that
# reads the flags.
int shuttle_cmp(int setcc_opcode):
	if ((shuttle_end == 0) || (shuttle_end != codepos)): return 0
	int kind = shuttle_kind
	int left_reg = shuttle_left_reg
	int value = shuttle_value
	int disp = shuttle_disp
	int reg = shuttle_reg
	if ((kind == 1) && (left_reg == 0) && (memload_end != 0) && (memload_end == shuttle_start) && (addr_modes_disabled == 0)):
		int width = memload_cmp_width(setcc_opcode, value)
		if (width != 0):
			int base = memload_base
			int index = memload_index
			int scale = memload_scale
			int mdisp = memload_disp
			peep_rollback(memload_start)
			cmp_mem_imm(width, value, base, index, scale, mdisp)
			return 1
	peep_rollback(shuttle_start)
	emit_alu_reg_x(7, left_reg, kind, value, disp, reg)
	return 1

# A store into register-resident local r of the accumulator (R3's
# consumer of the binop note): when eax was just computed as 'r op X'
# (or 'X op r' for a commutative op), the sequence becomes 'op r,X' in
# place; keep_eax asks for 'mov eax,r' after it (the expression's value
# is used), a statement-position store leaves eax dead. Otherwise the
# plain 'mov r,eax'. x86 family only.
void arm64_reg_store(int r, int keep_eax);
void regalloc_reg_store(int r, int keep_eax):
	if (target_isa == 1):
		arm64_reg_store(r, keep_eax)
		return
	int kind = regalloc_reg_kind(r)
	if ((imm_note_end != 0) && (imm_note_end == codepos) && (keep_eax == 0) && (addr_modes_disabled == 0)):
		# 'mov eax,imm ; mov R,eax' with eax dead: 'mov R,imm' (A2). The
		# 32-bit form zero-extends on x64; a negative value takes the
		# sign-extending REX.W C7 /0 form, a wider one keeps the detour.
		# A uint32 register (A8) takes the 32-bit form for every value:
		# its low 32 bits, zero-extended, are what the memory path's
		# store and load would leave; an int32 register keeps the two
		# word rules, which already sign-extend the low 32 bits.
		int v = imm_note_value
		if ((word_size == 4) || (kind == 1) || ((v >> 31) == 0)):
			peep_rollback(imm_note_start)
			if (r >= 8): emit(1, c"\x41")
			emit_int8(0xb8 | (r & 7))
			emit_int32(v)
			return
		if ((v >> 31) == -1):
			peep_rollback(imm_note_start)
			emit_rex_w_b(r)
			emit(1, c"\xc7")
			emit_int8(0xc0 | (r & 7))
			emit_int32(v)
			return
	if ((regload_note_end != 0) && (regload_note_end == codepos) && (keep_eax == 0) && (addr_modes_disabled == 0)):
		# 'mov eax,R2 ; mov R,eax' with eax dead: one register move
		# (A8: 'hh = g' in the sha256 round). The narrow forms extend
		# the source's low half exactly as a store from eax would.
		int src = regload_note_reg
		peep_rollback(regload_note_start)
		if (kind == 2):
			emit_rex(1, r, src)
			emit(1, c"\x63")
			emit_int8(0xc0 | ((r & 7) << 3) | (src & 7))
			return
		emit_rex(kind == 0, src, r)
		emit(1, c"\x89")
		emit_int8(0xc0 | ((src & 7) << 3) | (r & 7))
		return
	# K2 (--overflow=trap): the operator's flag check stands between it
	# and this store. When the fold below applies to a word register,
	# take the check back and emit it again behind the folded operator,
	# which sets the overflow flag exactly as the one it replaces did.
	int checked = 0
	if ((kind == 0) && overflow_note_ready()):
		int same_left = binop_left_reg == r
		int same_right = ((binop_op == 0) || (binop_op == 8)) && (binop_kind == 3) && (binop_reg == r)
		if (same_left || same_right): checked = overflow_note_take()
	if ((binop_end != 0) && (binop_end == codepos)):
		# A narrow register (A8) runs the operation at 32 bits -- the
		# truncation the memory path's store did -- and an int32 one
		# re-extends the result (movsxd R,R32), so the register again
		# holds the promoted value every reader expects
		int ext = binop_op
		int commutative = (ext == 0) || (ext == 1) || (ext == 4) || (ext == 6) || (ext == 8)
		if (binop_left_reg == r):
			peep_rollback(binop_start)
			emit_alu_reg_x_w(kind == 0, ext, r, binop_kind, binop_value, binop_disp, binop_reg)
			if (checked): overflow_flag_check(checked)
			if (kind == 2): regalloc_reg_sx(r)
			if (keep_eax): mov_eax_reg(r)
			return
		if (commutative && (binop_kind == 3) && (binop_reg == r)):
			peep_rollback(binop_start)
			if (binop_left_reg != 0): emit_alu_reg_reg_w(kind == 0, ext, r, binop_left_reg)
			else: emit_alu_reg_reg_w(kind == 0, ext, r, 0)
			if (checked): overflow_flag_check(checked)
			if (kind == 2): regalloc_reg_sx(r)
			if (keep_eax): mov_eax_reg(r)
			return
	mov_reg_eax(r)

########################## overflow checks (K2) ###########################
# --overflow=trap (docs/projects/overflow_trap.md). Under the flag, in a
# function not marked wrapping, these stop the program through a
# noreturn runtime helper (structures/w_list.w, __w_overflow_trap_*)
# that prints 'integer overflow: ...' and a stack trace and exits 1:
#   1 add, 2 sub, 3 mul  a signed word '+', '-' or '*' whose result
#          leaves the word;
#   4 neg  unary minus of the word's minimum value;
#   5 narrow  a computed value stored into a narrower integer type
#          that cannot hold it (grammar/promote.w, coerce);
#   6 shift  a shift count that is negative or not below the word's
#          width;
#   7 div  the minimum value divided by -1 (div_minus_one_x86 below,
#          wasm_idiv_guarded, alu_idiv's arm64 arm).
# The grammar arms an operator it has typed as a signed integer one
# (overflow_armed; grammar/binary_op.w), and the emitter that runs next
# takes the arm. x86 and x64 read the overflow flag the operator leaves
# ('jno' around the trap call): every form alu_add, alu_sub and alu_imul
# emit ends in the flag-setting instruction itself, and a fold of two
# constants is decided here, at compile time. arm64 turns the operator
# into its flag-setting twin (adds, subs, negs) and tests V, and
# multiplies through smulh; wasm computes the predicate explicitly
# (code_generator/wasm.w). With the mode off nothing below runs and the
# emitters produce the bytes they produced before the unit.
void overflow_trap_call(int kind);   /* grammar/postfix_expr.w */
void inline_exclude_bytes(int start);   /* compiler/inline_table.w */
void k64_add(int ahi, int alo, int bhi, int blo);
void k64_sub(int ahi, int alo, int bhi, int blo);
void k64_mul(int ahi, int alo, int bhi, int blo);
int arm64_shuttle_take();
void arm64_alu_addsub(int base, int plain, int sign);

# 1 while the code being compiled traps on overflow: the flag is on, the
# function is not marked '@wrapping' or '# overflow: wrap', and the code
# is not a GPU kernel's.
int overflow_on():
	if (overflow_mode == 0): return 0
	return (overflow_wrap_fn == 0) && (target_isa != 3)

# The tail of every check on x86, x64 and arm64: a short branch around
# the trap call, taken when the check passes (jcc: the x86 short jCC
# opcode; a64_branch: the arm64 conditional branch with a zero offset).
# start is where the check's own bytes begin: they are noted, so a store
# fold can take a flag check back (overflow_note_take), and left out of
# an inline capture's byte budget, like the division check's.
void overflow_skip_trap(int start, int jcc, int a64_branch, int kind):
	if (target_isa == 1):
		a64(a64_branch)
		int a64_site = codepos
		overflow_trap_call(kind)
		int word = load_int32(code + a64_site - 4)
		save_int32(code + a64_site - 4, word | (((codepos - a64_site + 4) >> 2) << 5))
	else:
		emit_int8(jcc)
		emit_int8(0)
		int site = codepos
		overflow_trap_call(kind)
		code[site - 1] = codepos - site
	overflow_note_start = start
	overflow_note_end = codepos
	overflow_note_kind = kind
	inline_exclude_bytes(start)

# The operator just emitted left its signed overflow in OF (x86, x64).
void overflow_flag_check(int kind):
	overflow_skip_trap(codepos, 0x71, 0, kind)   # jno

# The flag check that guards the operator ending at binop_end is the
# last thing emitted, and its trap call was a plain 'call rel32' to the
# defined helper: take it back, so the store fold that follows can
# rewrite the operator in place, and return its kind for
# overflow_flag_check to emit again behind the rewritten operator. 0
# when there is no such check.
void inline_restore_bytes(int count);   /* compiler/inline_table.w */
int overflow_note_ready():
	if ((overflow_note_end == 0) || (overflow_note_end != codepos)): return 0
	if ((binop_end == 0) || (binop_end != overflow_note_start)): return 0
	return overflow_note_simple

int overflow_note_take():
	if (overflow_note_ready() == 0): return 0
	inline_restore_bytes(codepos - overflow_note_start)
	inline_real_calls = inline_real_calls - 1
	inline_noreturn_calls = inline_noreturn_calls - 1
	int end = binop_end
	peep_rollback(overflow_note_start)
	binop_end = end
	overflow_note_end = 0
	return overflow_note_kind

# Whether a op b (kind 1 add, 2 sub, 3 mul) of two constants stays in
# the target word: 1 yes, 0 no, -1 not decided here (a product with an
# operand outside int32 on a 64-bit word; the run-time check decides).
# On a 32-bit word the limb arithmetic gives the exact 64-bit result of
# the two 32-bit operands; on a 64-bit word a sum or difference
# overflows when the operands' signs allow it and the result's sign is
# not the left operand's.
int overflow_const_fits(int kind, int ahi, int alo, int bhi, int blo):
	if (word_size == 4):
		ahi = alo >> 31
		bhi = blo >> 31
		if (kind == 1): k64_add(ahi, alo, bhi, blo)
		elif (kind == 2): k64_sub(ahi, alo, bhi, blo)
		else: k64_mul(ahi, alo, bhi, blo)
		return k64_hi == (k64_lo >> 31)
	if (kind == 3):
		if ((ahi == (alo >> 31)) && (bhi == (blo >> 31))): return 1
		return 0 - 1
	int left_sign = ahi >> 31
	int right_sign = bhi >> 31
	if (kind == 1):
		if (left_sign != right_sign): return 1
		k64_add(ahi, alo, bhi, blo)
	else:
		if (left_sign == right_sign): return 1
		k64_sub(ahi, alo, bhi, blo)
	return (k64_hi >> 31) == left_sign

void overflow_const_error():
	error(c"integer overflow in a constant expression under --overflow=trap; use wrap_add(), wrap_sub() or wrap_mul() where wraparound is intended")

void alu_add();
void alu_sub();
void alu_imul();

# An armed alu_add (kind 1), alu_sub (2) or alu_imul (3).
void overflow_alu(int kind):
	overflow_armed = 0
	if (target_isa == 2):
		wasm_overflow_alu(kind)
		return
	if (target_isa == 1):
		if (kind == 3):
			int left = shuttle_left_reg
			int right = arm64_shuttle_take()
			if (right < 0):
				# the pop left the left operand in x1, the right one in x0
				left = 1
				right = 0
			# x10 takes the high half: the right operand may be in x9
			int start = codepos
			a64(op(0x9b, 0x407c0a) | (right << 16) | (left << 5))   # smulh x10,xL,xR
			a64(op(0x9b, 0x007c00) | (right << 16) | (left << 5))   # mul x0,xL,xR
			a64(op(0xeb, 0x80fd5f))   # cmp x10,x0,asr #63
			overflow_skip_trap(start, 0, op(0x54, 0x000000), 3)   # b.eq
			return
		if (kind == 1): arm64_alu_addsub(op(0x8b, 0x000000), op(0x8b, 0x010000), 1)
		else: arm64_alu_addsub(op(0xcb, 0x000000), op(0xcb, 0x000020), -1)
		# the instruction just emitted, as its flag-setting twin (adds, subs)
		int word = load_int32(code + codepos - 4)
		save_int32(code + codepos - 4, word | (1 << 29))
		binop_end = 0
		overflow_skip_trap(codepos, 0, op(0x54, 0x000007), kind)   # b.vc
		return
	# Two constants fold here or not at all
	if ((binfold_end != 0) && (binfold_end == codepos)):
		int fits = overflow_const_fits(kind, binfold_lhi, binfold_left, binfold_rhi, binfold_right)
		if (fits == 0): overflow_const_error()
		if (fits < 0): binfold_end = 0
	int folds = k64_folds
	if (kind == 1): alu_add()
	elif (kind == 2): alu_sub()
	else: alu_imul()
	if (k64_folds == folds): overflow_flag_check(kind)

# An armed neg_eax: the negation of the minimum value.
void neg_eax();
int k64_current();
void overflow_neg():
	overflow_armed = 0
	if (target_isa == 2):
		wasm_overflow_neg()
		return
	if (target_isa == 1):
		# A constant in the int32 range (the only kind a 32-bit host can
		# note) other than its minimum negates exactly: load the result,
		# which also keeps it a noted constant for the store after it
		if ((imm_note_end != 0) && (imm_note_end == codepos) && (imm_note_value > 0 - 2147483647 - 1) && (((imm_note_value >> 31) == 0) || ((imm_note_value >> 31) == 0 - 1))):
			mov_eax_int(0 - imm_note_value)
			return
		a64(op(0xeb, 0x0003e0))   # negs x0,x0
		overflow_skip_trap(codepos, 0, op(0x54, 0x000007), 4)   # b.vc
		return
	if ((addr_modes_disabled == 0) && k64_current()):
		# a constant: only the word's minimum has no negation
		int minimum_hi = 0 - 2147483647 - 1
		if (word_size == 4):
			if (k64_lo == minimum_hi): overflow_const_error()
		elif ((k64_hi == minimum_hi) && (k64_lo == 0)): overflow_const_error()
		neg_eax()
		return
	emit_x64_opcode()
	emit(2, c"\xf7\xd8") /* neg %eax */
	overflow_flag_check(4)

# A value in the accumulator about to be stored into an integer type of
# size bytes, narrower than the word (grammar/promote.w, coerce). mode 0:
# a signed type, the value must equal its own sign extension from that
# width; 1: an unsigned type, the value must be within 0..2^bits-1; 2:
# char and byte, W's raw byte types, which take -128..255 as their
# literals do. ebx (x9 on arm64) is the scratch register.
#
# A value the last instruction materialized as a constant the type holds
# needs no check (overflow_narrow_const_fits). grammar/promote.w already
# skips a literal the streaming grammar just parsed; the AST lowering
# converts after the parse, where that test cannot see the literal, so
# the emitted instruction is what both front ends agree on.
int overflow_narrow_const_fits(int size, int mode):
	int v = 0
	if (target_isa == 2):
		if ((wasm_const_note_end == 0) || (wasm_const_note_end != codepos)): return 0
		v = wasm_const_note_value
	elif ((imm_note_end != 0) && (imm_note_end == codepos)): v = imm_note_value
	else: return 0
	# an int32 on a 64-bit word: the note only ever holds an int32
	if (size >= 4): return mode == 0
	int bits = size * 8
	if (mode == 1): return (v >= 0) && (v < (1 << bits))
	if (mode == 2): return (v >= 0 - 128) && (v <= 255)
	int half = 1 << (bits - 1)
	return (v >= 0 - half) && (v < half)


void overflow_narrow_check(int size, int mode):
	if (overflow_narrow_const_fits(size, mode)): return;
	if (target_isa == 2):
		wasm_overflow_narrow(size, mode)
		return
	int start = codepos
	int bits = size * 8
	if (target_isa == 1):
		if (mode == 1):
			a64(op(0xd3, 0x40fc09) | (bits << 16))   # lsr x9,x0,#bits
			overflow_skip_trap(start, 0, op(0xb4, 0x000009), 5)   # cbz x9
		elif (mode == 2):
			a64(op(0x91, 0x020009))   # add x9,x0,#128
			a64(op(0xf1, 0x05fd3f))   # cmp x9,#383
			overflow_skip_trap(start, 0, op(0x54, 0x000009), 5)   # b.ls
		else:
			a64(op(0x93, 0x400009) | ((bits - 1) << 10))   # sxtb / sxth / sxtw x9,w0
			a64(op(0xeb, 0x00013f))   # cmp x9,x0
			overflow_skip_trap(start, 0, op(0x54, 0x000000), 5)   # b.eq
		return
	if (mode == 1):
		emit_x64_opcode()
		emit(1, c"\x3d") /* cmp eax,imm32 */
		emit_int32((1 << bits) - 1)
		overflow_skip_trap(start, 0x76, 0, 5)   # jbe
	elif (mode == 2):
		emit_x64_opcode()
		emit(2, c"\x8d\x98") /* lea ebx,[eax+128] */
		emit_int32(128)
		emit_x64_opcode()
		emit(2, c"\x81\xfb") /* cmp ebx,383 */
		emit_int32(383)
		overflow_skip_trap(start, 0x76, 0, 5)   # jbe
	else:
		emit_x64_opcode()
		if (size == 1): emit(3, c"\x0f\xbe\xd8") /* movsx ebx,al */
		elif (size == 2): emit(3, c"\x0f\xbf\xd8") /* movsx ebx,ax */
		else: emit(2, c"\x63\xd8") /* movsxd rbx,eax */
		emit_x64_opcode()
		emit(2, c"\x39\xc3") /* cmp ebx,eax */
		overflow_skip_trap(start, 0x74, 0, 5)   # je

# An armed shift: the count is in the accumulator. A constant count
# within the word needs no check; any other count is compared with the
# word's width, unsigned, so a negative count fails too. A constant
# count outside the word keeps the run-time check instead of becoming a
# compile error: 'if (__word_size__ == 8): x = y << 40' is how W code
# selects by target, and that branch is never run on a 32-bit word.
void overflow_shift_check():
	overflow_armed = 0
	int limit = word_size * 8 - 1
	if (target_isa == 2):
		wasm_overflow_shift(limit)
		return
	if ((imm_note_end != 0) && (imm_note_end == codepos) && (imm_note_value >= 0) && (imm_note_value <= limit)): return
	int start = codepos
	if (target_isa == 1):
		a64(op(0xf1, 0x00001f) | (limit << 10))   # cmp x0,#limit
		overflow_skip_trap(start, 0, op(0x54, 0x000009), 6)   # b.ls
		return
	emit_x64_opcode()
	emit(2, c"\x83\xf8") /* cmp eax,imm8 */
	emit_int8(limit)
	overflow_skip_trap(start, 0x76, 0, 6)   # jbe


/* add %ebx,%eax */
void alu_add():
	if (overflow_armed):
		overflow_alu(1)
		return
	if (target_isa == 3): ptx_alu_ax_bx(c"add.s64")
	elif (target_isa == 2): wasm_ax_op_bx(0x6a)
	elif (target_isa == 1): arm64_alu_addsub(op(0x8b, 0x000000), op(0x8b, 0x010000), 1)   # add x0,x0,x1
	else:
		if (shuttle_alu(0)): return
		if ((binfold_end != 0) && (binfold_end == codepos)):
			if (binfold_op('+')): return
		if (ebxreg_alu(0)): return
		emit_x64_opcode()
		emit(2, c"\x01\xd8")


/* sub %eax,%ebx ; mov %ebx,%eax */
void alu_sub():
	if (overflow_armed):
		overflow_alu(2)
		return
	if (target_isa == 3): ptx_alu_sub()
	elif (target_isa == 2): wasm_bx_op_ax(0x6b)
	elif (target_isa == 1): arm64_alu_addsub(op(0xcb, 0x000000), op(0xcb, 0x000020), -1)   # sub x0,x1,x0
	else:
		if (shuttle_alu(5)): return
		if ((binfold_end != 0) && (binfold_end == codepos)):
			if (binfold_op('-')): return
		if (ebxreg_alu(5)): return
		emit_x64_opcode()
		emit(2, c"\x29\xc3")
		emit_x64_opcode()
		emit(2, c"\x89\xd8")


/* imul %ebx,%eax */
void alu_imul():
	if (overflow_armed):
		overflow_alu(3)
		return
	if (target_isa == 3): ptx_alu_ax_bx(c"mul.lo.s64")
	elif (target_isa == 2): wasm_ax_op_bx(0x6c)
	elif (target_isa == 1): arm64_alu_rr(op(0x9b, 0x007c00), op(0x9b, 0x017c00))   # mul x0,x0,x1
	else:
		if (shuttle_alu(8)): return
		if ((binfold_end != 0) && (binfold_end == codepos)):
			if (binfold_op('*')): return
		if (ebxreg_alu(8)): return
		emit_x64_opcode()
		emit(3, c"\x0f\xaf\xc3")


######################## integer division checks (K3) #########################
# --div-check=on (the default; docs/projects/division_check.md) gives
# integer division one behaviour on every target. A division's divisor is
# in the accumulator when its emitter runs, and the emitter asks div_guard
# what it must guard:
#   bit 0  a zero divisor: branch around a call of the noreturn runtime
#          helper __w_div_trap (structures/w_list.w), which prints
#          'division by zero' and a stack trace and exits 1, where the
#          hardware would raise SIGFPE (x86, x64), yield 0 (arm64) or
#          trap without a message (wasm);
#   bit 1  the divisor -1 of a signed division: the quotient is the
#          wrapped negation of the dividend and the remainder 0, where
#          idiv faults on INT_MIN / -1 (x86, x64) and i32.div_s traps
#          (wasm). arm64's sdiv already computes exactly that, so the bit
#          is never set there.
# A divisor the instruction just emitted materialized as a constant needs
# no check it cannot fail: a constant other than 0 and -1 returns 0, and
# the emitters then produce the bytes they produced before the unit. So
# does --div-check=off, and so does gpu code (grammar/kernel_decl.w).
void div_trap_call();   /* grammar/postfix_expr.w */
void inline_exclude_bytes(int start);   /* compiler/inline_table.w */

# 1 when the constant divisor's value is known, in div_const_value.
int div_const_value
int div_const_known():
	if (target_isa == 2):
		if ((wasm_const_note_end == 0) || (wasm_const_note_end != codepos)): return 0
		div_const_value = wasm_const_note_value
		return 1
	if ((imm_note_end != 0) && (imm_note_end == codepos)):
		div_const_value = imm_note_value
		return 1
	# 'mov rax,imm64' (x64) holds a value outside int32: neither 0 nor -1
	if ((target_isa == 0) && (wimm_note_end != 0) && (wimm_note_end == codepos)):
		div_const_value = 2
		return 1
	return 0

int div_guard(int is_signed):
	if (target_isa == 3): return 0
	int guard = 0
	if (div_check_mode):
		guard = 1
		if (is_signed && (target_isa != 1)): guard = 3
	# --overflow=trap (K2): the minimum value divided by -1 traps, on
	# arm64 too and whatever --div-check says
	if (is_signed && overflow_on()): guard = guard | 2
	if (guard == 0): return 0
	if (div_const_known()):
		if (div_const_value == 0): return guard & 1
		if (div_const_value != 0 - 1): return 0
		return guard & 2
	return guard

# The zero check: the divisor is in the accumulator and stays there.
# Reached only on the trap path, the call's register and stack state
# is disposable, like the bounds trap's (grammar/postfix_expr.w).
void div_zero_check():
	int start = codepos
	int h_nonzero = be_ctrl_block()
	be_br_nonzero(h_nonzero)
	div_trap_call()
	be_ctrl_end(h_nonzero)
	inline_exclude_bytes(start)

# A signed division on the x86 family whose divisor, in ebx, is -1 at
# run time, the dividend in eax: 'neg eax ; neg ebx' turns it into the
# division of the negated dividend by 1, which idiv cannot fault on, so
# INT_MIN / -1 is the wrapped INT_MIN and INT_MIN % -1 is 0. This arm is
# the one place the INT_MIN / -1 policy lives: under --overflow=trap
# (K2) it becomes 'cmp eax,INT_MIN' and a trap call instead.
void div_minus_one_x86():
	emit_x64_opcode()
	emit(2, c"\xf7\xd8")
	# K2: 'neg eax' overflows exactly when the dividend is the minimum
	if (overflow_on()):
		int check = codepos
		overflow_flag_check(7)
		# the caller leaves the whole arm out of the inline byte budget
		inline_restore_bytes(codepos - check)
	emit_x64_opcode()
	emit(2, c"\xf7\xdb")


# The arm64 twin (K2): the divisor is in x0, the dividend in x9. 'negs'
# sets V for the minimum dividend, and the conditional compare then
# leaves Z set only when the divisor is -1 as well.
void div_minimum_check_arm64():
	int start = codepos
	a64(op(0xeb, 0x0903ea))   # negs x10,x9
	a64(op(0xba, 0x416800))   # ccmn x0,#1,#0,vs
	overflow_skip_trap(start, 0, op(0x54, 0x000001), 7)   # b.ne


/* mov %eax,%ebx ; pop %eax ; cdq/cqo ; idiv %ebx (quotient in eax) */
void alu_idiv():
	if (target_isa == 3): ptx_alu_pop(c"div.s64")
	elif (target_isa == 2):
		int guard = div_guard(1)
		if (guard & 1): div_zero_check()
		if (guard & 2): wasm_idiv_guarded()
		else: wasm_pop_op_ax(0x6d)
	elif (target_isa == 1):
		int guard_a64 = div_guard(1)
		if (guard_a64 & 1): div_zero_check()
		a64(op(0xf8, 0x408789))   # ldr x9,[x28],#8   (pop left operand)
		if (guard_a64 & 2): div_minimum_check_arm64()
		a64(op(0x9a, 0xc00d20))   # sdiv x0,x9,x0
	else: alu_idiv_x86(0)


# The x86 family's signed division: the remainder variant keeps edx
# (mov eax,edx) before a loop-owned edx comes back (A9).
void alu_idiv_x86(int remainder):
	# Both operands constant (O1)
	int op = '/'
	if (remainder): op = '%'
	if (k64_fold_pushed(op)): return
	int guard = div_guard(1)
	if (guard & 1): div_zero_check()
	# cdq/cqo and idiv write edx: a park there goes to the stack first (A3)
	ers_hazard_regs(4)
	rl_hazard_begin(4)
	emit_x64_opcode()
	emit(2, c"\x89\xc3")
	ers_pop_eax()
	if (guard & 2):
		# cmp ebx,-1 ; jne idiv ; <the -1 arm>
		int guard_start = codepos
		emit_x64_opcode()
		emit(4, c"\x83\xfb\xff\x75")
		int not_minus_one = codepos
		emit_int8(0)
		div_minus_one_x86()
		code[not_minus_one] = codepos - not_minus_one - 1
		inline_exclude_bytes(guard_start)
	emit_x64_opcode()
	emit(1, c"\x99")
	emit_x64_opcode()
	emit(2, c"\xf7\xfb")
	if (remainder):
		emit_x64_opcode()
		emit(2, c"\x89\xd0")
	rl_hazard_end(4)


/* idiv, then mov %edx,%eax to keep the remainder */
void alu_imod():
	if (target_isa == 3): ptx_alu_pop(c"rem.s64")
	elif (target_isa == 2):
		# i32.rem_s of INT_MIN by -1 is 0 already: only the zero check,
		# and under --overflow=trap (K2) the trap for that pair
		int guard_wasm = div_guard(1)
		if (guard_wasm & 1): div_zero_check()
		if ((guard_wasm & 2) && overflow_on()): wasm_imod_trapping()
		else: wasm_pop_op_ax(0x6f)
	elif (target_isa == 1):
		int guard_a64 = div_guard(1)
		if (guard_a64 & 1): div_zero_check()
		a64(op(0xf8, 0x408789))   # ldr x9,[x28],#8   (pop left operand)
		if (guard_a64 & 2): div_minimum_check_arm64()
		a64(op(0x9a, 0xc00d2a))   # sdiv x10,x9,x0
		a64(op(0x9b, 0x00a540))   # msub x0,x10,x0,x9  (x0 = x9 - x10*x0)
	else: alu_idiv_x86(1)


/* mov %eax,%ebx ; pop %eax ; xor %edx,%edx ; div %ebx: the unsigned
   twin of alu_idiv, for an unsigned word operand
   (grammar/binary_op.w, unsigned_word_operand) */
void alu_udiv():
	if (target_isa == 3): ptx_alu_pop(c"div.u64")
	elif (target_isa == 2):
		if (div_guard(0)): div_zero_check()
		wasm_pop_op_ax(0x6e)   # i32.div_u
	elif (target_isa == 1):
		if (div_guard(0)): div_zero_check()
		a64(op(0xf8, 0x408789))   # ldr x9,[x28],#8   (pop left operand)
		a64(op(0x9a, 0xc00920))   # udiv x0,x9,x0
	else: alu_udiv_x86(0)


void alu_udiv_x86(int remainder):
	if (div_guard(0)): div_zero_check()
	ers_hazard_regs(4)
	rl_hazard_begin(4)
	emit_x64_opcode()
	emit(2, c"\x89\xc3")
	ers_pop_eax()
	# xor %edx,%edx: a 32-bit write zero-extends into rdx on x64
	emit(2, c"\x31\xd2")
	emit_x64_opcode()
	emit(2, c"\xf7\xf3")
	if (remainder):
		emit_x64_opcode()
		emit(2, c"\x89\xd0")
	rl_hazard_end(4)


/* div, then mov %edx,%eax to keep the unsigned remainder */
void alu_umod():
	if (target_isa == 3): ptx_alu_pop(c"rem.u64")
	elif (target_isa == 2):
		if (div_guard(0)): div_zero_check()
		wasm_pop_op_ax(0x70)   # i32.rem_u
	elif (target_isa == 1):
		if (div_guard(0)): div_zero_check()
		a64(op(0xf8, 0x408789))   # ldr x9,[x28],#8   (pop left operand)
		a64(op(0x9a, 0xc0092a))   # udiv x10,x9,x0
		a64(op(0x9b, 0x00a540))   # msub x0,x10,x0,x9  (x0 = x9 - x10*x0)
	else: alu_udiv_x86(1)


# Shift by a constant: 'push eax; mov eax,imm; mov ecx,eax; pop eax;
# shX eax,cl' becomes 'shX eax,imm8' when the count's mov directly
# follows the push. The count is masked by the hardware exactly as cl
# would be (5 bits, 6 with REX.W), so the low byte is all that matters.
# A count of 1 uses the two-byte 0xd1 form.
# modrm_ext is the ModRM byte selecting the operation on eax (0xe0 shl,
# 0xe8 shr, 0xf8 sar).
int shift_imm_fold(int modrm_ext):
	if ((imm_note_end == 0) || (imm_note_end != codepos)): return 0
	# A constant shifted by a constant is a constant (O1)
	int op = 'L'
	if (modrm_ext == 0xf8): op = 'R'
	if (modrm_ext == 0xe8): op = 'U'
	if (k64_fold_pushed(op)): return 1
	if ((push_note_end == 0) || (push_note_end != imm_note_start)): return 0
	int count = imm_note_value & 255
	peep_rollback(push_note_start)
	push_left_restore()
	int start = codepos
	emit_x64_opcode()
	if (count == 1):
		# The shorter by-one form (0xd1), which is also what the in-tree
		# assembler (libs/asm) picks for a count of 1.
		emit_int8(0xd1)
		emit_int8(modrm_ext)
		if (ers_count != 0): xrt_add(start, 6, 0, 1, (modrm_ext >> 3) & 7, count, 1, 0, 0, 0)
		return 1
	emit_int8(0xc1)
	emit_int8(modrm_ext)
	emit_int8(count)
	if (ers_count != 0): xrt_add(start, 6, 0, 1, (modrm_ext >> 3) & 7, count, 0, 0, 0, 0)
	return 1


/* mov %eax,%ecx ; pop %eax ; shl %cl,%eax */
void alu_shl():
	if (overflow_armed): overflow_shift_check()
	if (target_isa == 3): ptx_alu_shift(c"shl.b64")
	elif (target_isa == 2): wasm_pop_op_ax(0x74)
	elif (target_isa == 1):
		a64(op(0xf8, 0x408789))   # ldr x9,[x28],#8
		a64(op(0x9a, 0xc02120))   # lslv x0,x9,x0
	else:
		if (shift_imm_fold(0xe0)): return
		# the count goes to cl: a park in ecx goes to the stack first (A3)
		ers_hazard_regs(2)
		rl_hazard_begin(2)
		emit(2, c"\x89\xc1")
		ers_pop_eax()
		emit_x64_opcode()
		emit(2, c"\xd3\xe0")
		rl_hazard_end(2)


/* mov %eax,%ecx ; pop %eax ; sar %cl,%eax */
void alu_sar():
	if (overflow_armed): overflow_shift_check()
	if (target_isa == 3): ptx_alu_shift(c"shr.s64")
	elif (target_isa == 2): wasm_pop_op_ax(0x75)
	elif (target_isa == 1):
		a64(op(0xf8, 0x408789))   # ldr x9,[x28],#8
		a64(op(0x9a, 0xc02920))   # asrv x0,x9,x0
	else:
		if (shift_imm_fold(0xf8)): return
		ers_hazard_regs(2)
		rl_hazard_begin(2)
		emit(2, c"\x89\xc1")
		ers_pop_eax()
		emit_x64_opcode()
		emit(2, c"\xd3\xf8")
		rl_hazard_end(2)


/* mov %eax,%ecx ; pop %eax ; shr %cl,%eax: the logical (unsigned) twin
   of alu_sar, for an unsigned word left operand */
void alu_shr():
	if (overflow_armed): overflow_shift_check()
	if (target_isa == 3): ptx_alu_shift(c"shr.u64")
	elif (target_isa == 2): wasm_pop_op_ax(0x76)   # i32.shr_u
	elif (target_isa == 1):
		a64(op(0xf8, 0x408789))   # ldr x9,[x28],#8
		a64(op(0x9a, 0xc02520))   # lsrv x0,x9,x0
	else:
		if (shift_imm_fold(0xe8)): return
		ers_hazard_regs(2)
		rl_hazard_begin(2)
		emit(2, c"\x89\xc1")
		ers_pop_eax()
		emit_x64_opcode()
		emit(2, c"\xd3\xe8")
		rl_hazard_end(2)


/* and %ebx,%eax */
void alu_and():
	if (target_isa == 3): ptx_alu_ax_bx(c"and.b64")
	elif (target_isa == 2): wasm_ax_op_bx(0x71)
	elif (target_isa == 1): arm64_alu_rr(op(0x8a, 0x000000), op(0x8a, 0x010000))   # and x0,x0,x1
	else:
		if (shuttle_alu(4)): return
		if ((binfold_end != 0) && (binfold_end == codepos)):
			if (binfold_op('&')): return
		if (ebxreg_alu(4)): return
		emit_x64_opcode()
		emit(2, c"\x21\xd8")


/* or %ebx,%eax */
void alu_or():
	if (target_isa == 3): ptx_alu_ax_bx(c"or.b64")
	elif (target_isa == 2): wasm_ax_op_bx(0x72)
	elif (target_isa == 1): arm64_alu_rr(op(0xaa, 0x000000), op(0xaa, 0x010000))   # orr x0,x0,x1
	else:
		if (shuttle_alu(1)): return
		if ((binfold_end != 0) && (binfold_end == codepos)):
			if (binfold_op('|')): return
		if (ebxreg_alu(1)): return
		emit_x64_opcode()
		emit(2, c"\x09\xd8")


/* xor %ebx,%eax */
void alu_xor():
	if (target_isa == 3): ptx_alu_ax_bx(c"xor.b64")
	elif (target_isa == 2): wasm_ax_op_bx(0x73)
	elif (target_isa == 1): arm64_alu_rr(op(0xca, 0x000000), op(0xca, 0x010000))   # eor x0,x0,x1
	else:
		if (shuttle_alu(6)): return
		if ((binfold_end != 0) && (binfold_end == codepos)):
			if (binfold_op('^')): return
		if (ebxreg_alu(6)): return
		emit_x64_opcode()
		emit(2, c"\x31\xd8")


/* cmp %eax,%ebx ; setCC %al ; movzbl %al,%eax
   setcc_opcode is the second setCC byte: 0x9c setl, 0x9d setge, 0x9e setle,
   0x9f setg, 0x94 sete, 0x95 setne, and the unsigned 0x92 setb, 0x93 setae,
   0x96 setbe, 0x97 seta (grammar/binary_op.w, setcc_unsigned) */
void alu_cmp_set(int setcc_opcode):
	if (target_isa == 3): ptx_alu_cmp_set(setcc_opcode)
	elif (target_isa == 2): wasm_alu_cmp_set(setcc_opcode)
	elif (target_isa == 1): arm64_alu_cmp_set(setcc_opcode)
	else:
		if (shuttle_cmp(setcc_opcode) == 0):
			if (ebxreg_current()):
				# the parked left operand is still in its register (A3):
				# cmp R,eax instead of mov ebx,R ; cmp ebx,eax
				if (xrt_consume(7) == 0):
					int r = ebxreg_reg
					peep_rollback(ebxreg_start)
					emit_alu_reg_reg(7, r, 0)
			else:
				emit_x64_opcode()
				emit(2, c"\x39\xc3")
		cmp_fuse_start = codepos
		emit_int8(15)
		emit_int8(setcc_opcode)
		emit(4, c"\xc0\x0f\xb6\xc0")
		cmp_fuse_end = codepos
		cmp_fuse_cc = setcc_opcode


/* booleanize: test %eax,%eax ; setCC %al ; movzbl %al,%eax
   setcc_opcode: 0x94 sete (logical not), 0x95 setne (truth value) */
void alu_test_set(int setcc_opcode):
	if (target_isa == 3): ptx_alu_test_set(setcc_opcode)
	elif (target_isa == 2): wasm_alu_test_set(setcc_opcode)
	elif (target_isa == 1): arm64_alu_test_set(setcc_opcode)
	else:
		emit_x64_opcode()
		emit(2, c"\x85\xc0")
		emit_int8(15)
		emit_int8(setcc_opcode)
		emit(4, c"\xc0\x0f\xb6\xc0")


########################## 32-bit limb intrinsics ##########################
# Lowering for mul_hi/mul_wide/add_carry (grammar/limb_builtin.w, #213).
# All three read only the operands' low 32 bits, as unsigned, and produce
# results whose low 32 bits are the meaningful pattern (zero-extended on
# the 64-bit targets, like a `& mask32` result). On x86/x64 the 32-bit
# MUL/ADD forms are emitted without a REX.W prefix on purpose: they read
# only the low halves and their 32-bit register writes zero-extend on
# x64, so one byte sequence serves both word sizes. Only the operations
# touching the result pointer are word-sized. The device (PTX) twins in
# code_generator/ptx.w keep the same contract via 64-bit masked
# arithmetic.

/* mov ecx, eax at the full word width (a pointer operand) */
void mov_ecx_eax():
	if (target_isa == 3): ptx_mov_cx_ax()
	elif (target_isa == 2): wasm_mov_ecx_eax()
	elif (target_isa == 1): a64(op(0xaa, 0x0003e2))   # mov x2,x0
	else:
		ers_hazard_regs(2)
		# ecx lives across the operands the grammar emits next: a loop
		# owning it cannot be bracketed here (A9)
		inline_clobber_count = inline_clobber_count + 1
		regalloc_hazard_assert(2)
		emit_x64_opcode()
		emit(2, c"\x89\xc1")


/* mul %ebx (edx:eax = eax*ebx, unsigned 32x32) ; mov %edx,%eax */
void alu_mul_hi():
	if (target_isa == 3): ptx_alu_mul_hi()
	elif (target_isa == 2): wasm_alu_mul_hi()
	elif (target_isa == 1):
		a64(op(0x9b, 0xa07c20))   # umull x0,w1,w0
		a64(op(0xd3, 0x60fc00))   # lsr x0,x0,#32
	else:
		ers_hazard_regs(4)
		rl_hazard_begin(4)
		emit(2, c"\xf7\xe3")
		emit(2, c"\x89\xd0")
		rl_hazard_end(4)


/* mul %ebx ; mov [ecx],edx: low product half stays in eax, the high half
   is stored word-sized through the pointer in ecx */
void alu_mul_wide():
	if (target_isa == 3): ptx_alu_mul_wide()
	elif (target_isa == 2): wasm_alu_mul_wide()
	elif (target_isa == 1):
		a64(op(0x9b, 0xa07c20))   # umull x0,w1,w0
		a64(op(0xd3, 0x60fc09))   # lsr x9,x0,#32
		a64(op(0xf9, 0x000049))   # str x9,[x2]
		a64(op(0x2a, 0x0003e0))   # mov w0,w0 (zero-extend the low half)
	else:
		ers_hazard_regs(4)
		rl_hazard_begin(4)
		emit(2, c"\xf7\xe3")
		emit_x64_opcode()
		emit(2, c"\x89\x11")
		rl_hazard_end(4)


/* add %ebx,%eax (32-bit: CF = carry out of bit 31) ; mov edx,0 (flags
   preserved) ; adc edx,0 ; the carry is stored word-sized through the
   pointer in ecx and the wrapped sum stays in eax */
void alu_add_carry():
	if (target_isa == 3): ptx_alu_add_carry()
	elif (target_isa == 2): wasm_alu_add_carry()
	elif (target_isa == 1):
		a64(op(0x2a, 0x0003e0))   # mov w0,w0 (zero-extend the operands:
		a64(op(0x2a, 0x0103e1))   # mov w1,w1  the sum then fits 33 bits)
		a64(op(0x8b, 0x000020))   # add x0,x1,x0
		a64(op(0xd3, 0x60fc09))   # lsr x9,x0,#32
		a64(op(0xf9, 0x000049))   # str x9,[x2]
		a64(op(0x2a, 0x0003e0))   # mov w0,w0 (keep the wrapped low half)
	else:
		ers_hazard_regs(4)
		rl_hazard_begin(4)
		emit(2, c"\x01\xd8")
		emit(1, c"\xba")
		emit_int32(0)
		emit(3, c"\x83\xd2\x00")
		emit_x64_opcode()
		emit(2, c"\x89\x11")
		rl_hazard_end(4)

####################### end of 32-bit limb intrinsics ######################

########################### host atomic intrinsics ###########################
# Lowering for the host-side atomic_add/atomic_cas forms
# (grammar/atomic_builtin.w, docs/projects/threads.md): lock-prefixed
# x86 read-modify-writes at the FULL word width. Unlike the limb
# intrinsics above, these do take REX.W on x64 — an int is the word
# size, and a 4-byte form would update only half the pointee. The LOCK
# prefix (which precedes REX) makes each a full barrier on x86/x64.
# Other ISAs never reach these emitters: the grammar rejects host
# atomics for target_isa != 0 until the arm64 (LSE/ll-sc) and wasm
# (threads proposal) ports land, at which point they grow the same
# target_isa dispatch as the limb intrinsics.

# An atomic is a barrier for every note (main's #602). A3's expression
# parks are spilled first rather than asserted absent: a load or fence
# can be the right operand of a binary operator whose left operand is
# parked ('a + atomic_load(p)'); be_notes_reset's assertion is for a
# control-flow edge, which this is not. The forms with a second operand
# already spilled at their real 'push' of the pointer.
void atomic_notes_reset():
	if (ers_count != 0): ers_spill_all()
	be_notes_reset()


/* lock xadd [ebx],eax: eax = old *ebx, *ebx += eax's value; the
   fetched pre-update value is the intrinsic's result */
void alu_atomic_add():
	atomic_notes_reset()
	emit(1, c"\xf0")
	emit_x64_opcode()
	emit(3, c"\x0f\xc1\x03")


/* lock cmpxchg [ebx],ecx with eax = expected: *ebx == expected swaps
   in ecx (desired); eax ends holding the pre-update *ebx value either
   way (unchanged on success, reloaded on failure), which is the
   intrinsic's result */
void alu_atomic_cas():
	atomic_notes_reset()
	emit(1, c"\xf0")
	emit_x64_opcode()
	emit(3, c"\x0f\xb1\x0b")

# Naturally aligned word accesses only. Direct emission deliberately avoids
# ordinary load/store folding: these accesses and fences are observable
# ordering operations, including the relaxed forms. An optimizing backend
# must preserve these nodes and acquire/release/fence ordering.
void alu_atomic_load(int acquire):
	atomic_notes_reset()
	if (target_isa == 1):
		if (acquire): a64(op(0xc8, 0xdffc00))   # ldar x0,[x0]
		else: a64(op(0xf9, 0x400000))          # ldr x0,[x0]
	else:
		emit_x64_opcode()
		emit(2, c"\x8b\x00")               # mov eax,[eax]; TSO acquire


# Pointer in ebx/x1, value in eax/x0.
void alu_atomic_store(int release):
	atomic_notes_reset()
	if (target_isa == 1):
		if (release): a64(op(0xc8, 0x9ffc20))   # stlr x0,[x1]
		else: a64(op(0xf9, 0x000020))          # str x0,[x1]
	else:
		emit_x64_opcode()
		emit(2, c"\x89\x03")               # mov [ebx],eax; TSO release


void alu_atomic_fence():
	atomic_notes_reset()
	if (target_isa == 1): a64(op(0xd5, 0x033bbf))   # dmb ish
	else:
		# lock or dword [esp/rsp],0 is a full fence, without requiring
		# SSE2 on the 32-bit seed's baseline CPU. The live stack word
		# is unchanged and all value registers are preserved.
		emit(5, c"\xf0\x83\x0c\x24\x00")

####################### end of host atomic intrinsics ######################

######################## 32-bit bit-manipulation intrinsics ########################
# Lowering for shr/rotl/rotr/popcount/clz/ctz (grammar/bit_builtin.w, #249).
# All six read only the operands' low 32 bits, as unsigned, and produce
# results whose low 32 bits are the meaningful pattern (zero-extended on
# the 64-bit targets, like a `& mask32` result). Shift/rotate counts are
# masked to 5 bits (count mod 32) — the hardware behavior of the 32-bit
# x86 shifts and the A64 w-register LSRV/RORV. On x86/x64 every form is
# emitted without a REX.W prefix on purpose: the 32-bit register writes
# zero-extend on x64, so one byte sequence serves both word sizes.
# BSR/BSF are baseline ISA; POPCNT/LZCNT/TZCNT are not, so popcount is
# the classic SWAR reduction and the clz/ctz zero case (both defined to
# return 32) is an explicit branch around the undefined-on-zero BSR/BSF.
# The device (PTX) twins in code_generator/ptx.w use the native
# popc/clz/brev/shf forms.

/* two-operand entry: mov %eax,%ecx ; mov %ebx,%eax puts the value (from
   the popped left operand in ebx) into eax and the count into cl */
void alu_bit_operands():
	ers_hazard_regs(2)
	rl_hazard_begin(2)
	emit(2, c"\x89\xc1")
	emit(2, c"\x89\xd8")


# A constant count (unit A8, docs/projects/codegen_gap_plan.md §2.7):
# the operands arrived through pop_ebx's register shuttle as
# 'mov ebx,<left> ; mov eax,imm' (shuttle kind 1), so the five-
# instruction form above collapses to '[mov eax,R ;] rol/ror/shr
# eax,imm8' (C1 /0, /1, /5 ib, the count mod 32 as the hardware
# would take it), the value staying in eax where the shuttle's left
# operand was or coming from its register. Returns 1 when it emitted
# the operation, 0 when the note is not current (the caller emits the
# cl form). x86 family only.
int alu_bit_shuttle_imm(int ext):
	if ((shuttle_end == 0) || (shuttle_end != codepos)): return 0
	if (shuttle_kind != 1): return 0
	int left_reg = shuttle_left_reg
	int count = shuttle_value & 31
	peep_rollback(shuttle_start)
	if (left_reg != 0): mov_eax_reg(left_reg)
	int start = codepos
	emit(1, c"\xc1")
	emit_int8(0xc0 | (ext << 3))
	emit_int8(count)
	if (ers_count != 0): xrt_add(start, 6, 0, 0, ext, count, 0, 0, 0, 0)
	return 1


/* value in ebx, count in eax: shr %cl,%eax (logical right shift) */
void alu_shr32():
	if (target_isa == 3): ptx_alu_shr32()
	elif (target_isa == 2): wasm_alu_shr32()
	elif (target_isa == 1): a64(op(0x1a, 0xc02420))   # lsrv w0,w1,w0 (count mod 32, zero-extends)
	else:
		if (alu_bit_shuttle_imm(5)): return
		alu_bit_operands()
		emit(2, c"\xd3\xe8")
		rl_hazard_end(2)


/* value in ebx, count in eax: rol %cl,%eax */
void alu_rotl32():
	if (target_isa == 3): ptx_alu_rotl32()
	elif (target_isa == 2): wasm_alu_rotl32()
	elif (target_isa == 1):
		# A64 has no rotate-left: rotl(a,n) == rotr(a, (-n) mod 32)
		a64(op(0x4b, 0x0003e9))   # neg w9,w0
		a64(op(0x1a, 0xc92c20))   # rorv w0,w1,w9
	else:
		if (alu_bit_shuttle_imm(0)): return
		alu_bit_operands()
		emit(2, c"\xd3\xc0")
		rl_hazard_end(2)


/* value in ebx, count in eax: ror %cl,%eax */
void alu_rotr32():
	if (target_isa == 3): ptx_alu_rotr32()
	elif (target_isa == 2): wasm_alu_rotr32()
	elif (target_isa == 1): a64(op(0x1a, 0xc02c20))   # rorv w0,w1,w0
	else:
		if (alu_bit_shuttle_imm(1)): return
		alu_bit_operands()
		emit(2, c"\xd3\xc8")
		rl_hazard_end(2)


/* set-bit count of the low 32 bits of eax, via the SWAR reduction
   v -= (v>>1) & 0x55555555
   v = (v & 0x33333333) + ((v>>2) & 0x33333333)
   v = (v + (v>>4)) & 0x0f0f0f0f
   v = (v * 0x01010101) >> 24
   (POPCNT is not baseline ISA; the masks have bit 31 clear, so they are
   plain immediates) */
void alu_popcount32():
	if (target_isa == 3): ptx_alu_popcount32()
	elif (target_isa == 2): wasm_alu_popcount32()
	elif (target_isa == 1):
		a64(op(0x53, 0x017c09))   # lsr w9,w0,#1
		arm64_load_scratch(10, 0x55555555)
		a64(op(0x0a, 0x0a0129))   # and w9,w9,w10
		a64(op(0x4b, 0x090000))   # sub w0,w0,w9
		arm64_load_scratch(10, 0x33333333)
		a64(op(0x0a, 0x0a0009))   # and w9,w0,w10
		a64(op(0x53, 0x027c00))   # lsr w0,w0,#2
		a64(op(0x0a, 0x0a0000))   # and w0,w0,w10
		a64(op(0x0b, 0x090000))   # add w0,w0,w9
		a64(op(0x53, 0x047c09))   # lsr w9,w0,#4
		a64(op(0x0b, 0x090000))   # add w0,w0,w9
		arm64_load_scratch(10, 0x0f0f0f0f)
		a64(op(0x0a, 0x0a0000))   # and w0,w0,w10
		arm64_load_scratch(9, 0x01010101)
		a64(op(0x1b, 0x097c00))   # mul w0,w0,w9
		a64(op(0x53, 0x187c00))   # lsr w0,w0,#24 (zero-extends)
	else:
		ers_hazard_regs(4)
		rl_hazard_begin(4)
		emit(2, c"\x89\xc2")          # mov %eax,%edx
		emit(3, c"\xc1\xea\x01")      # shr $1,%edx
		emit(2, c"\x81\xe2")          # and $0x55555555,%edx
		emit_int32(0x55555555)
		emit(2, c"\x29\xd0")          # sub %edx,%eax
		emit(2, c"\x89\xc2")          # mov %eax,%edx
		emit(3, c"\xc1\xea\x02")      # shr $2,%edx
		emit(1, c"\x25")              # and $0x33333333,%eax
		emit_int32(0x33333333)
		emit(2, c"\x81\xe2")          # and $0x33333333,%edx
		emit_int32(0x33333333)
		emit(2, c"\x01\xd0")          # add %edx,%eax
		emit(2, c"\x89\xc2")          # mov %eax,%edx
		emit(3, c"\xc1\xea\x04")      # shr $4,%edx
		emit(2, c"\x01\xd0")          # add %edx,%eax
		emit(1, c"\x25")              # and $0x0f0f0f0f,%eax
		emit_int32(0x0f0f0f0f)
		emit(2, c"\x69\xc0")          # imul $0x01010101,%eax,%eax
		emit_int32(0x01010101)
		emit(3, c"\xc1\xe8\x18")      # shr $24,%eax
		rl_hazard_end(4)


/* leading-zero count of the low 32 bits of eax; clz(0) == 32.
   BSR leaves ZF set (and the destination undefined) on zero input, so
   the zero case branches over the 31-index conversion */
void alu_clz32():
	if (target_isa == 3): ptx_alu_clz32()
	elif (target_isa == 2): wasm_alu_clz32()
	elif (target_isa == 1): a64(op(0x5a, 0xc01000))   # clz w0,w0 (clz(0) == 32 in hardware)
	else:
		ers_hazard_regs(4)
		rl_hazard_begin(4)
		emit(3, c"\x0f\xbd\xd0")      # bsr %eax,%edx (ZF=1 when eax==0)
		emit(1, c"\xb8")              # mov $32,%eax (flags preserved)
		emit_int32(32)
		emit(2, c"\x74\x05")          # jz +5 (zero input: keep the 32)
		emit(3, c"\x83\xf2\x1f")      # xor $31,%edx (31 - highest set index)
		emit(2, c"\x89\xd0")          # mov %edx,%eax
		rl_hazard_end(4)


/* trailing-zero count of the low 32 bits of eax; ctz(0) == 32.
   BSF is undefined on zero input the same way BSR is */
void alu_ctz32():
	if (target_isa == 3): ptx_alu_ctz32()
	elif (target_isa == 2): wasm_alu_ctz32()
	elif (target_isa == 1):
		a64(op(0x5a, 0xc00000))   # rbit w0,w0
		a64(op(0x5a, 0xc01000))   # clz w0,w0
	else:
		ers_hazard_regs(4)
		rl_hazard_begin(4)
		emit(3, c"\x0f\xbc\xd0")      # bsf %eax,%edx (ZF=1 when eax==0)
		emit(1, c"\xb8")              # mov $32,%eax (flags preserved)
		emit_int32(32)
		emit(2, c"\x74\x02")          # jz +2 (zero input: keep the 32)
		emit(2, c"\x89\xd0")          # mov %edx,%eax
		rl_hazard_end(4)

#################### end of 32-bit bit-manipulation intrinsics ####################


void int3():
	if (target_isa == 3): ptx_trap()
	elif (target_isa == 2): wasm_int3()
	elif (target_isa == 1): a64(op(0xd4, 0x200000))   # brk #0
	else: emit(1, c"\xcc") /* int3 */


/* Bounds checks (issue #228): each helper emits a compare plus a
   conditional branch into control region h (a be_ctrl_block, threaded
   through the same patch-chain protocol be_br uses). The grammar layer
   (bounds_trap_call in grammar/postfix_expr.w) opens a region ending at a
   trap block that calls the runtime diagnostic helper for the
   bounds_branch_* sites, and a region past it for the bounds_skip_* sites,
   so a failed check reports the offending index and length instead of dying
   on a bare int3/brk #0. The in-bounds fall-through path clobbers only
   flags, like the old compare + skip + int3 form. */

void be_bounds_branch(int kind, int limit, int h):
	if (target_isa == 2):
		wasm_bounds_branch(kind, limit, ctrl_stack_pos - 1 - h)
		return
	if (target_isa == 1): arm64_bounds_branch_kind(kind, limit, ctrl_val_stack[h])
	else:
		if (ers_count != 0): ers_spill_all()
		emit_x64_opcode()
		if (kind == BOUNDS_EAX_NEG): emit(2, c"\x85\xc0") /* test eax,eax */
		elif (kind == BOUNDS_EBX_NEG): emit(2, c"\x85\xdb") /* test ebx,ebx */
		elif (kind == BOUNDS_EAX_LE_LIMIT):
			emit(1, c"\x3d") /* cmp imm32,eax */
			emit_int32(limit)
		else: emit(2, c"\x39\xc3") /* cmp eax,ebx */
		# js / js / jg / jl / jle / jle rel32 (chain link)
		emit(2, c"\x0f\x88\x0f\x88\x0f\x8f\x0f\x8c\x0f\x8e\x0f\x8e" + 2 * kind)
		emit_int32(ctrl_val_stack[h])
	be_ctrl_link(h)

void ret():
	if (target_isa == 3): ptx_ret()
	elif (target_isa == 2): wasm_ret()
	elif (target_isa == 1):
		a64(op(0xf8, 0x40879e))   # ldr x30,[x28],#8  (pop the return-address slot)
		if (arm64_pac): a64(op(0xda, 0xc1139e))   # autia x30, x28
		a64(op(0xd6, 0x5f03c0))   # ret
	else:
		if (ers_count != 0): ers_assert_none()
		wgrind_function_return()
		emit_x64_ret()


# A return in x86/x64 code: 'ret', or under --function-return=thunk-extern
# 'jmp __x86_return_thunk' (an object's PLT32 jump; elf_object.w reads
# the e9 cell against the import slot), which a kernel patches.
int static_link_import_slot(char* name);   /* code_generator/static_link.w */
void emit_x64_ret():
	if (return_thunk_mode == 0):
		emit(1, c"\xc3") /* ret */
		return
	int slot = static_link_import_slot(c"__x86_return_thunk")
	emit_int8(0xe9)
	static_note_address(codepos)
	emit_int32(slot - code_offset - codepos - 4)


# call through register reg (0 rax .. 15 r15): 'call reg', or under
# --indirect-branch=thunk-extern 'call __x86_indirect_thunk_<reg>'.
void emit_x64_call_register(int reg):
	if (indirect_thunk_mode == 0):
		if (reg >= 8): emit_int8(0x41)
		emit_int8(0xff)
		emit_int8(0xd0 | (reg & 7))
		return
	char* name = c"__x86_indirect_thunk_rax"
	if (reg == 11): name = c"__x86_indirect_thunk_r11"
	else if (reg != 0): error(c"internal error: no indirect thunk for this register")
	int slot = static_link_import_slot(name)
	emit_int8(0xe8)
	static_note_address(codepos)
	emit_int32(slot - code_offset - codepos - 4)

# Framed arm64 return: x28 = x29 drops the body's words, the pair pop
# restores the caller's x29 and the return address and leaves x28 as it
# was at entry, which is the modifier the prologue signed x30 with.
void be_arm64_frame_return():
	# the callee-saved registers of promoted locals (#801) come back
	# from their fp-relative slots first
	if (regalloc_saved_count != 0): arm64_regalloc_restore(regalloc_saved_mask)
	a64(op(0xaa, 0x1d03fc))   # mov x28, x29
	a64(op(0xa8, 0xc17b9d))   # ldp x29, x30, [x28], #16
	if (arm64_pac): a64(op(0xda, 0xc1139e))   # autia x30, x28
	a64(op(0xd6, 0x5f03c0))   # ret


void dwarf_leave_note();   /* dwarf.w: CFI for the framed return */
void be_frame_teardown();


# Function return from a body holding stack_words W stack words above
# the return-address slot: a framed function unwinds through its frame
# pointer ('leave' on x86/x64, be_arm64_frame_return on arm64), exact
# whatever stack_words is; everything else pops the words, as before
# frame pointers.
void be_return(int stack_words):
	if (be_frame_active && (target_isa == 1)):
		be_arm64_frame_return()
		return
	# A return directly after a 'ret' or 'jmp' is unreachable (O1)
	if (term_unreachable()): return
	if ((target_isa == 0) && be_frame_active): be_frame_teardown()
	else: be_pop(stack_words)
	ret()
	if (target_isa == 0): term_note_end = codepos


# x86/x64 frame teardown: 'leave', or, when the prologue pushed promoted
# registers, 'lea esp,[ebp-W*saved] ; pop ... ; pop ebp' (the CFI note
# marks the pop of the frame pointer in both shapes).
void be_frame_teardown():
	if (regalloc_epilogue_emit()):
		dwarf_leave_note()
		emit(1, c"\x5d") /* pop ebp */
	else:
		dwarf_leave_note()
		emit(1, c"\xc9") /* leave */


# Return from a body that holds nothing on the W stack beyond its
# frame: 'leave ; ret' in a framed x86/x64 function, the frame return on
# arm64, a bare ret otherwise (function fall-through ends, synthesized
# accessors).
void be_return_bare():
	if (be_frame_active && (target_isa == 1)):
		be_arm64_frame_return()
		return
	# The fall-through epilogue after a final 'return' is unreachable (O1)
	if (term_unreachable()): return
	if ((target_isa == 0) && be_frame_active): be_frame_teardown()
	ret()
	if (target_isa == 0): term_note_end = codepos

############################## end of x86 opcodes ##############################
