/*
AArch64 (ARM64) instruction emitter — the A64 twin of code_generator/x86.w.

The cc500 stack-machine model is preserved with a fixed register map:

  x0  = accumulator          (the x86 backend's eax)
  x1  = secondary operand    (ebx)
  x2  = shift count scratch  (ecx)
  x9, x10 = general scratch for materialized immediates / addresses
  x28 = the W evaluation stack pointer (NOT the real sp)

AArch64 faults on sp-based accesses that are not 16-byte aligned, and W
pushes single 8-byte words constantly, so the real sp cannot be the W
stack. x28 holds it instead; the entry stub sets x28 = sp and the kernel's
sp is left for signal frames. Pushes are str x0,[x28,#-8]! and pops are
ldr x0,[x28],#8.

A64 has no hardware call stack: bl/blr leave the return address in x30.
To keep the x86 argument-addressing math (which counts a return-address
slot) unchanged, every W function's prologue pushes x30 onto the x28 stack
together with the caller's x29 and points x29 at the pair - a frame
chain like x86's push ebp ; mov ebp,esp (be_function_prologue) - and the
epilogue unwinds through it (be_return in x86.w). Frameless code (asm
stubs, generator bodies) pushes nothing and returns with ret(). Return
addresses are signed with PAC (pacia x30,x28) using the W stack pointer
at entry as the modifier, and authenticated before return (autia) — the
--pac=ret model.

All instructions are 4 bytes, emitted little-endian via emit_int32. Every
encoding here was checked against binutils' assembler output.

This file is compiled by the committed seed, so it uses only seed-known
syntax. Emission is gated on target_isa (0 = x86 family, 1 = arm64) which
the x86.w helpers branch on, so x86/x64 output stays byte-identical.
*/
import code_generator.code_emitter
import code_generator.reloc


void error(char* s);       /* from diagnostics.w */
void emit_x64_opcode();    /* from x86.w (used on the x86 path of be_lea) */
void lea_eax_esp_plus(int v);   /* from x86.w (the x86 path of be_lea_acc_wstack) */
void regalloc_prologue_emit();  /* from x86.w (register promotion pushes) */
void regalloc_function_end();   /* compiler/regalloc_scan.w */
void arm64_lea_note(int start, int k);   /* x86.w shared peephole notes */
int arm64_add_local_offset(int v);
void be_cmp_note_record(int start, int cc);   /* x86.w */
void sym_define_global(int current_symbol);          /* symbol_table.w */
void sym_define_global_at(int current_symbol, int v);
int sym_declare_global(char* s, int type, int symtype);
void dwarf_function_define(int symbol, char* name);     /* dwarf.w */
void dwarf_function_open(int start);
void dwarf_function_close();


void a64(int w):
	emit_int32(w)


# Compose a 32-bit A64 instruction word from its most-significant byte and
# the low 24 bits. Both operands are below 2^31, so the self-hosting
# compiler encodes them identically whether it runs as a 32- or 64-bit
# process; a bare 0x8....... literal would be negative on the 32-bit host and
# break the self-host fixpoint (see the "high-bit literal" note in
# grammar/unary_expression.w). The << 24 is a runtime shift, not a folded
# constant. Callers OR in wider fields (branch imm19/imm26) after this base.
int op(int msb, int low):
	return (msb << 24) | low


# Materialize a word with move-wide instructions, choosing zero or ones
# as the initial fill. Explicit 32-bit halves and at-most-16-bit shifts
# keep the instruction sequence identical on 32- and 64-bit hosts.
# MOVN handles negative small values in one instruction; MOVK fills only
# differing halfwords. Even the worst case is four instructions, the same
# size as the old ldr/branch/literal sequence without its memory access.
void arm64_mov_wide_halves(int reg, int lo, int hi, int wide):
	int lanes = 2
	if (wide): lanes = 4
	int zeros = 0
	int ones = 0
	int i = 0
	while (i < lanes):
		int part = lo
		if (i >= 2): part = hi
		if (i & 1): part = part >> 16
		part = part & 65535
		if (part != 0): zeros = zeros + 1
		if (part != 65535): ones = ones + 1
		i = i + 1
	int fill = 0
	int first = 0x52   # movz Wreg
	if (ones < zeros):
		fill = 65535
		first = 0x12   # movn Wreg
	if (wide): first = first + 128
	int emitted = 0
	i = 0
	while (i < lanes):
		int part = lo
		if (i >= 2): part = hi
		if (i & 1): part = part >> 16
		part = part & 65535
		if (part != fill):
			if (emitted == 0):
				int imm = part
				if (fill): imm = 65535 - part
				a64(op(first, 0x800000) | (i << 21) | (imm << 5) | reg)
			else:
				int keep = 0x72   # movk Wreg
				if (wide): keep = keep + 128
				a64(op(keep, 0x800000) | (i << 21) | (part << 5) | reg)
			emitted = emitted + 1
		i = i + 1
	if (emitted == 0): a64(op(first, 0x800000) | reg)


# A host word becomes a sign-extended 64-bit word on a 32-bit host.
# Two shifts avoid a shift by 32, whose meaning differs by host width.
void arm64_load_scratch(int reg, int v):
	if ((v >= 0) && (v <= 65535)):
		a64(op(0xd2, 0x800000) | (v << 5) | reg)
		return
	if ((v < 0) && (v >= -65536)):
		a64(op(0x92, 0x800000) | ((0 - (v + 1)) << 5) | reg)
		return
	arm64_mov_wide_halves(reg, v, (v >> 16) >> 16, 1)


# ldr/str Xrt,[x28, #k] with k a byte offset (always a multiple of 8 for
# stack slots). Uses the scaled unsigned-offset form when it fits, else a
# materialized register offset.
void arm64_ldr_reg_wsp(int rt, int k):
	int widx = k >> 3
	if ((k >= 0) && ((k & 7) == 0) && (widx <= 4095)):
		a64(op(0xf9, 0x400380) | (widx << 10) | rt)   # ldr Xrt,[x28,#k]
		return
	arm64_load_scratch(9, k)
	a64(op(0xf8, 0x696b80) | rt)   # ldr Xrt,[x28,x9]


void arm64_str_reg_wsp(int rt, int k):
	int widx = k >> 3
	if ((k >= 0) && ((k & 7) == 0) && (widx <= 4095)):
		a64(op(0xf9, 0x000380) | (widx << 10) | rt)   # str Xrt,[x28,#k]
		return
	arm64_load_scratch(9, k)
	a64(op(0xf8, 0x296b80) | rt)   # str Xrt,[x28,x9]


# add x9, x9, #imm (imm may be negative); used by the [esp+k] += imm helpers.
# The base words carry Rn=Rd=x9 only (0x129); until #174 they pre-set imm12
# bit 0 (0x529, copied from the +1 increment), so every even immediate
# OR'd in below encoded #(imm|1).
void arm64_add_x9_imm(int imm):
	if ((imm >= 0) && (imm <= 4095)):
		a64(op(0x91, 0x000129) | (imm << 10))   # add x9,x9,#imm
		return
	if ((imm < 0) && (0 - imm <= 4095)):
		a64(op(0xd1, 0x000129) | ((0 - imm) << 10))   # sub x9,x9,#(-imm)
		return
	arm64_load_scratch(10, imm)
	a64(op(0x8b, 0x0a0129))   # add x9,x9,x10


####################### immediates into the accumulator ######################

void arm64_mov_eax_int32(int v):
	# W-register writes must zero-extend even when v is negative.
	arm64_mov_wide_halves(0, v, 0, 0)


void arm64_mov_rax_int64(int v):
	arm64_load_scratch(0, v)


void arm64_mov_rax_int64_halves(int lo, int hi):
	arm64_mov_wide_halves(0, lo, hi, 1)


void arm64_add_eax_int32(int v):
	if (v == 0): return
	if (arm64_add_local_offset(v)): return
	if ((v >= 0) && (v <= 4095)):
		a64(op(0x91, 0x000000) | (v << 10))   # add x0,x0,#v
		return
	if ((v < 0) && (0 - v <= 4095)):
		a64(op(0xd1, 0x000000) | ((0 - v) << 10))   # sub x0,x0,#(-v)
		return
	arm64_load_scratch(9, v)
	a64(op(0x8b, 0x090000))   # add x0,x0,x9


void arm64_add_ebx_int32(int v):
	if ((v >= 0) && (v <= 4095)):
		a64(op(0x91, 0x000021) | (v << 10))   # add x1,x1,#v
		return
	if ((v < 0) && (0 - v <= 4095)):
		a64(op(0xd1, 0x000021) | ((0 - v) << 10))   # sub x1,x1,#(-v)
		return
	arm64_load_scratch(9, v)
	a64(op(0x8b, 0x090021))   # add x1,x1,x9


void arm64_imul_eax_int32(int v):
	arm64_load_scratch(9, v)
	a64(op(0x9b, 0x097c00))   # mul x0,x0,x9


######################### register-resident locals ##########################
# Function-scoped register promotion on arm64 Linux (issue #801,
# docs/projects/register_allocation_pgo.md §6 R4): the pre-scan
# (compiler/regalloc_scan.w) gives the hottest word-sized locals and
# arguments of a body the callee-saved registers x19-x27 (AAPCS64's
# callee-saved set minus x28, which is the W stack pointer). x0-x2, x9,
# x10, x16/x17 (FFI veneers), x28-x30 are the emitter's own; none of the
# emitter's sequences touches x19-x27, so a promoted register lives for
# the whole body. The prologue saves the registers it uses below the
# frame record (arm64_regalloc_save), every framed return restores them
# from fp-relative slots before unwinding (arm64_regalloc_restore).
# Register numbers are the hardware ones (19..27), so the masks, the
# symbol record's register field and DW_OP_reg<n> all agree.

# mov xD,xS (orr xD,xzr,xS)
void arm64_mov_reg_reg(int d, int s):
	a64(op(0xaa, 0x0003e0) | (s << 16) | d)


# add xD,xN,#v (sub for a negative v); |v| <= 4095 (add_reg_int8's
# int8 increments).
void arm64_add_reg_imm(int d, int n, int v):
	if (v >= 0): a64(op(0x91, 0x000000) | (v << 10) | (n << 5) | d)   # add xD,xN,#v
	else: a64(op(0xd1, 0x000000) | ((0 - v) << 10) | (n << 5) | d)   # sub xD,xN,#-v


# add xD,xN,xM
void arm64_add_reg_reg(int d, int n, int m):
	a64(op(0x8b, 0x000000) | (m << 16) | (n << 5) | d)


# ldr / str xT,[x29,#disp]: a promoted argument's home above the frame
# record (positive, scaled imm12), anything else through x9. load picks
# ldr (1) or str (0).
void arm64_fp_word(int load, int t, int disp):
	if ((disp >= 0) && ((disp & 7) == 0) && ((disp >> 3) <= 4095)):
		a64(op(0xf9, load << 22) | ((disp >> 3) << 10) | (29 << 5) | t)   # ldr/str xT,[x29,#disp]
		return
	arm64_load_scratch(9, disp)
	a64(op(0xf8, 0x296800 | (load << 22)) | (29 << 5) | t)   # ldr/str xT,[x29,x9]


# The prologue's share, right after 'stp x29,x30,[x28,#-16]! ; mov
# x29,x28': push the registers of mask in ascending pairs (an odd last
# one alone), so pair k sits at [x29 - 16(k+1)] and a lone last
# register at [x29 - 8n]. Returns the number of registers saved.
int arm64_regalloc_save(int mask):
	int saved = 0
	int pending = 0
	int r = 19
	while (r <= 27):
		if (mask & (1 << r)):
			if (pending != 0):
				a64(op(0xa9, 0xbf0380) | (r << 10) | pending)   # stp xP,xR,[x28,#-16]!
				pending = 0
			else: pending = r
			saved = saved + 1
		r = r + 1
	if (pending != 0): a64(op(0xf8, 0x1f8f80) | pending)   # str xP,[x28,#-8]!
	return saved


# The framed return's share, before 'mov x28,x29': reload the saved
# registers from their fp-relative slots (the layout above), whatever
# the W stack holds at this return.
void arm64_regalloc_restore(int mask):
	int pending = 0
	int pairs = 0
	int r = 19
	while (r <= 27):
		if (mask & (1 << r)):
			if (pending != 0):
				pairs = pairs + 1
				int imm7 = (0 - 2 * pairs) & 0x7f
				a64(op(0xa9, 0x400000) | (imm7 << 15) | (r << 10) | (29 << 5) | pending)   # ldp xP,xR,[x29,#-16k]
				pending = 0
			else: pending = r
		r = r + 1
	if (pending != 0):
		int imm9 = (0 - 16 * pairs - 8) & 0x1ff
		a64(op(0xf8, 0x400000) | (imm9 << 12) | (29 << 5) | pending)   # ldur xP,[x29,#-(16k+8)]


############################## stack machine ################################

void arm64_be_pop(int n):
	int b = n << 3
	if ((b >= 0) && (b <= 4095)):
		a64(op(0x91, 0x00039c) | (b << 10))   # add x28,x28,#b
		return
	arm64_load_scratch(9, b)
	a64(op(0x8b, 0x09039c))   # add x28,x28,x9


void arm64_lea_eax_esp_plus(int k):
	int start = codepos
	if ((k >= 0) && (k <= 4095)):
		a64(op(0x91, 0x000380) | (k << 10))   # add x0,x28,#k
	else:
		arm64_load_scratch(9, k)
		a64(op(0x8b, 0x090380))   # add x0,x28,x9
	arm64_lea_note(start, k)


void arm64_push_eax_plus(int v):
	int widx = v >> 3
	if ((v >= 0) && ((v & 7) == 0) && (widx <= 4095)):
		a64(op(0xf9, 0x400009) | (widx << 10))   # ldr x9,[x0,#v]
	else:
		arm64_load_scratch(10, v)
		a64(op(0xf8, 0x6a6809))   # ldr x9,[x0,x10]
	a64(op(0xf8, 0x1f8f89))   # str x9,[x28,#-8]!


void arm64_inc_dword_esp_plus(int v):
	arm64_ldr_reg_wsp(9, v)
	a64(op(0x91, 0x000529))   # add x9,x9,#1
	arm64_str_reg_wsp(9, v)


void arm64_add_dword_esp_plus_eax(int v):
	arm64_ldr_reg_wsp(9, v)
	a64(op(0x8b, 0x000129))   # add x9,x9,x0
	arm64_str_reg_wsp(9, v)


void arm64_add_stack_word_int32(int offset, int v):
	arm64_ldr_reg_wsp(9, offset)
	arm64_add_x9_imm(v)
	arm64_str_reg_wsp(9, offset)


################################## branches #################################
# Patchable branches keep the x86 protocol: the caller records the codepos
# right AFTER the branch as the patch "site", the instruction lives at
# site-4, and the pending link (for jump chains) or displacement is stored
# in the instruction's immediate field, scaled by 4. Unconditional jumps
# are `b` (imm26, +/-128MB); zero/nonzero tests fold into cbz/cbnz (imm19,
# +/-1MB, always intra-function here).
#
# A pending link is stored as the distance back to the previous site in
# the chain (0 ends the chain), not as that site's absolute codepos: the
# imm19 field holds only 2 MiB of absolute positions, and once an image
# grew past that (the arm64 compiler itself) the truncated links formed
# cycles and be_ctrl_end looped forever. Chains never leave a function,
# so the distance always fits.
int arm64_link_field(int v):
	if (v == 0): return 0
	return codepos + 4 - v


void arm64_emit_b(int v):
	v = arm64_link_field(v)
	a64(op(0x14, 0x000000) | ((v >> 2) & op(0x03, 0xffffff)))   # b (link/placeholder in imm26)


void arm64_emit_cbz(int v):
	v = arm64_link_field(v)
	a64(op(0xb4, 0x000000) | (((v >> 2) & 0x7ffff) << 5))   # cbz x0


void arm64_emit_cbnz(int v):
	v = arm64_link_field(v)
	a64(op(0xb5, 0x000000) | (((v >> 2) & 0x7ffff) << 5))   # cbnz x0


# Patch the branch at site-4 to jump to `target` (a codepos). Preserves the
# opcode and register fields, rewriting only the immediate.
void arm64_branch_patch(int site, int target):
	int word = load_int32(code + site - 4)
	int offset = target - (site - 4)
	int enc = offset >> 2
	int top6 = (word >> 26) & 0x3f
	if (top6 == 0x05):
		save_int32(code + site - 4, (word & op(0xfc, 0x000000)) | (enc & op(0x03, 0xffffff)))
	else: save_int32(code + site - 4, (word & op(0xff, 0x00001f)) | ((enc & 0x7ffff) << 5))


int arm64_branch_link_get(int site):
	int word = load_int32(code + site - 4)
	int top6 = (word >> 26) & 0x3f
	int distance = ((word >> 5) & 0x7ffff) << 2
	if (top6 == 0x05): distance = (word & op(0x03, 0xffffff)) << 2
	if (distance == 0): return 0
	return site - distance


################################ comparisons ################################
# x86 setcc opcode -> AArch64 condition code.
int arm64_setcc_cond(int setcc):
	if (setcc == 0x94): return 0    # eq
	if (setcc == 0x95): return 1    # ne
	if (setcc == 0x9c): return 11   # lt (signed <)
	if (setcc == 0x9d): return 10   # ge
	if (setcc == 0x9e): return 13   # le
	if (setcc == 0x9f): return 12   # gt
	if (setcc == 0x92): return 3    # lo (unsigned <)
	if (setcc == 0x93): return 2    # hs (unsigned >=)
	if (setcc == 0x96): return 9    # ls (unsigned <=)
	if (setcc == 0x97): return 8    # hi (unsigned >)
	error(c"arm64: unsupported setcc opcode")
	return 0


# CSET encodes the INVERTED condition (CSINC with Rn=Rm=xzr). Flip the low
# bit without the binary ^ operator, which the committed seed compiling
# this file does not know yet.
void arm64_cset(int cond):
	int inv = cond + 1 - 2 * (cond & 1)
	a64(op(0x9a, 0x9f07e0) | (inv << 12))   # cset x0, <cond>


# cmp x1,x0 ; cset x0,<cond>  (x1 is the left operand, x0 the right)
void arm64_cmp_operands();   /* x86.w: the register shuttle's compare (#801) */
void arm64_alu_cmp_set(int setcc):
	arm64_cmp_operands()   # cmp x1, x0
	int start = codepos
	arm64_cset(arm64_setcc_cond(setcc))
	be_cmp_note_record(start, setcc)


# cmp x0,#0 ; cset x0,<cond>
void arm64_alu_test_set(int setcc):
	a64(op(0xf1, 0x00001f))   # cmp x0, #0
	arm64_cset(arm64_setcc_cond(setcc))


############################### bounds checks ###############################
# Each check is a compare plus a b.cond threaded into a control-region patch
# chain (issue #228, docs/projects/wasm_backend.md D3): the caller passes the
# region's current chain head, which is encoded into the imm19 field exactly
# like the other chained branch forms, and records the new head (codepos)
# with be_ctrl_link. The grammar layer ends the failing branches' region at
# a trap block that calls the runtime diagnostic helper (see
# grammar/postfix_expr.w).

# b.cond with the chain link in its displacement field.
void arm64_bounds_branch(int cond, int link):
	link = arm64_link_field(link)
	a64(op(0x54, 0x000000) | cond | (((link >> 2) & 0x7ffff) << 5))


# The compare of a be_bounds_branch kind (x86.w), then b.lt/b.gt/b.le.
void arm64_bounds_branch_kind(int kind, int limit, int link):
	if (kind == BOUNDS_EAX_NEG): a64(op(0xf1, 0x00001f))   # cmp x0, #0
	elif (kind == BOUNDS_EBX_NEG): a64(op(0xf1, 0x00003f))   # cmp x1, #0
	elif (kind == BOUNDS_EAX_LE_LIMIT):
		arm64_load_scratch(9, limit)
		a64(op(0xeb, 0x09001f))   # cmp x0, x9
	else: a64(op(0xeb, 0x00003f))   # cmp x1, x0
	arm64_bounds_branch(11 + bounds_relation(kind), link)


############################## abstractions #################################
# These be_* helpers are called from symbol_table.w and the grammar. On the
# x86 family they reproduce the original bytes exactly; on arm64 they emit
# the A64 form. Kept here so all arch knowledge lives in one file.

# Pointer-authentication level for arm64: 0 = off, 1 = pac=ret (the
# default: sign return addresses), 2 = pac=full (additionally sign W
# function pointers at materialization with the IA key and zero
# discriminator; indirect calls authenticate with blraaz). Set in
# link_impl, whole-program (see the --pac pre-scan there).
int arm64_pac


# Emit an address slot: on x86 a `mov eax, imm32` whose imm32 doubles as a
# backpatch-chain cell; on x64 lea rax,[rip+disp32]; on arm64 an
# adrp+add pair. The latter two are PC-relative
# and therefore slide-proof (PIE groundwork for the Mach-O target — the
# kernel slides the image and nothing applies relocations, so absolute
# literals in code would break). The slot's stored value lives split
# across the two immediates; callers read and thread it through the
# be_addr_slot_read/write helpers at position codepos-4, the same
# convention the old contiguous 4-byte cell used (the "cell" is now the
# add instruction, with the adrp one word before it).
void be_addr_slot_emit():
	if (target_isa == 2): wasm_addr_slot_emit()
	elif (target_isa == 1):
		a64(op(0x90, 0x000000))   # adrp x0, . (page immediate patched)
		a64(op(0x91, 0x000000))   # add x0, x0, #0 (pageoff patched)
	elif (word_size == 8): emit(7, c"\x48\x8d\x05....")   # lea rax,[rip+disp32]
	else: emit(5, c"\xb8....")   # mov $imm32,%eax
	# The slot's bytes depend on where its target lives (code_generator/reloc.w)
	if (reloc_mode): reloc_note_slot(codepos - 4)


# Store value v (a vaddr or a backpatch-chain link) into
# the address slot whose add instruction sits at buffer offset pos. The
# adrp page immediate is the page delta from the adrp's own vaddr
# (immhi:immlo, signed 21 bits) and the add imm12 holds the low 12 bits,
# so any address within +/-4 GB round-trips through write+read, including
# native 64-bit JIT addresses above 4 GB — required
# because unfinished slots store chain links, not final addresses.
void arm64_addr_slot_write(int pos, int v):
	int adrp_vaddr = code_offset + pos - 4
	int delta = (v >> 12) - (adrp_vaddr >> 12)
	int immlo = delta & 3
	int immhi = (delta >> 2) & 0x7ffff
	save_int32(code + pos - 4, op(0x90 | (immlo << 5), immhi << 5))
	save_int32(code + pos, op(0x91, 0x000000) | ((v & 0xfff) << 10))


int arm64_addr_slot_read(int pos):
	int adrp_vaddr = code_offset + pos - 4
	int word = load_int32(code + pos - 4)
	int immlo = (word >> 29) & 3
	int immhi = (word >> 5) & 0x7ffff
	int delta = (immhi << 2) | immlo
	if (delta & 0x100000): delta = delta - 0x200000
	int page = (adrp_vaddr >> 12) + delta
	int addw = load_int32(code + pos)
	return (page << 12) | ((addw >> 10) & 0xfff)


# C3.5: address slots written so far. compiler/ast_opt.w removes a dead
# region only when none was written inside it: a slot points outside the
# region or threads a backpatch chain through it.
int be_addr_slot_writes


# Read/write the value threaded through an address slot. pos is the
# buffer offset of the slot's last 4 bytes (codepos-4 right after
# be_addr_slot_emit, or a recorded chain link minus code_offset). On the
# x86 target the slot is a plain imm32 cell; x64 reconstructs the
# address from RIP plus a signed disp32, and arm64 reassembles it
# from the adrp+add immediates.
void be_addr_slot_write(int pos, int v):
	be_addr_slot_writes = be_addr_slot_writes + 1
	if (cast(int, incomplete_global_addresses) != 0): incomplete_global_note_slot(pos, v)
	if (target_isa == 2): wasm_addr_slot_write(pos, v)
	elif (target_isa == 1): arm64_addr_slot_write(pos, v)
	elif (word_size == 8):
		static_note_address(pos)
		save_int32(code + pos, v - code_offset - pos - 4)
	else: save_int(code + pos, v)


int be_addr_slot_read(int pos):
	if (target_isa == 2): return wasm_addr_slot_read(pos)
	if (target_isa == 1): return arm64_addr_slot_read(pos)
	if (word_size == 8): return code_offset + pos + 4 + load_int(code + pos)
	return load_int(code + pos)


# Leave the address of the W-stack slot at byte offset k in the accumulator.
# Accumulator = address of the current thread's copy of a thread_local
# global at byte offset k in the TLS block (docs/projects/thread_local.md).
# The register is the one libc leaves alone -- gs on x64, fs on x86 -- so
# thread_local also works in programs that load libc. The block's word 0
# holds its own address, so one segment-relative load
# plus an add yields a plain pointer that loads, stores and '&' treat
# like any other global's address. x86 family only: grammar/program.w
# rejects thread_local declarations on every other target.
void be_tls_address(int k):
	if (word_size == 8):
		# mov rax,gs:[0] ; add rax,imm32
		emit(9, c"\x65\x48\x8b\x04\x25\x00\x00\x00\x00")
		emit(2, c"\x48\x05")
	else:
		# mov eax,fs:[0] ; add eax,imm32
		emit(6, c"\x64\xa1\x00\x00\x00\x00")
		emit(1, c"\x05")
	emit_int(0)
	save_int32(code + codepos - 4, k)


# On x86 this is lea_eax_esp_plus(k), which also notes the lea so a load
# that follows can fold it (code_generator/x86.w, local-slot load fusion).
void be_lea_acc_wstack(int k):
	if (target_isa == 3): ptx_lea_ax_sp(k)
	elif (target_isa == 2): wasm_lea_eax_esp_plus(k)
	elif (target_isa == 1): arm64_lea_eax_esp_plus(k)
	else: lea_eax_esp_plus(k)


void term_note_land(int target);   /* code_generator/x86.w */


# Patch a recorded branch site to the current position (or a given target).
void be_branch_patch(int site, int target):
	term_note_land(target)
	if (target_isa == 1): arm64_branch_patch(site, target)
	else: save_int32(code + site - 4, target - site)


int be_branch_link_get(int site):
	if (target_isa == 1): return arm64_branch_link_get(site)
	return load_int32(code + site - 4)


# Thread site onto another patch chain: its displacement field becomes
# the raw link prev (be_ctrl_merge, code_generator/x86.w). x86 family
# only; the merge is never requested for the other ISAs.
void be_branch_link_set(int site, int prev):
	if (target_isa == 1): error(c"internal error: be_branch_link_set on arm64")
	save_int32(code + site - 4, prev)


# Round the code cursor up to a 4-byte boundary on arm64 (a no-op on x86).
# Called after inline data (string bytes, descriptor blobs) so the next
# instruction stays aligned, which AArch64 requires.
void be_align_code():
	if (target_isa == 1):
		while ((codepos & 3) != 0): emit_int8(0)


# Sign the code pointer in the accumulator (IA key, zero discriminator).
# Called by sym_get_value when a function's address becomes a value; the
# matching authentication is the blraaz in call_eax. Zero discriminator
# keeps signed function pointers position-independent (struct moves and
# equality compares keep working) — W's own convention, see arm64.md D6.
void be_code_ptr_sign():
	if (target_isa == 1):
		if (arm64_pac == 2): a64(op(0xda, 0xc123e0))   # paciza x0


# Function prologue: sign the return address and push it onto the W stack so
# the callee has the same [return-slot | args...] layout the x86 backend
# relies on. Emitted right after the function's symbol address is fixed.
# Define a function symbol at the position be_function_prologue is about
# to open. On the native targets a function's address is its code
# position; on wasm it is its table index (the prologue's
# wasm_function_begin assigns the next one). Nothing may emit between
# this call and the prologue.
# An asm-bodied function whose block branches to its portable body
# (grammar/asm_function.w) has already defined its symbol at the asm
# entry; the portable body's own be_function_define must keep it there.
int asm_entry_symbol
int asm_entry_pending
void c_abi_function_entry(int t);   /* code_generator/c_abi.w */


void stack_usage_define(int symbol);   /* code_generator/stack_usage.w */
void stack_usage_begin();
void stack_usage_end();
void be_function_define(int current_symbol, char* name):
	wgrind_function_define(current_symbol, name)
	if (stack_usage_mode): stack_usage_define(current_symbol)
	if (asm_entry_pending && (asm_entry_symbol == current_symbol)):
		asm_entry_pending = 0
		return
	# The function's bytes start here (code_generator/reloc.w)
	if (reloc_mode): reloc_function_begin(current_symbol)
	# --c-abi: the System V entry stub sits right before the W entry
	if (c_abi_mode): c_abi_function_entry(current_symbol)
	dwarf_function_define(current_symbol, name)
	if (target_isa == 2):
		sym_define_global_at(current_symbol, wasm_func_count + 1)
		wasm_func_name_note(wasm_func_count + 1, name)
	else: sym_define_global(current_symbol)


# declare + define in one step (runtime-synthesized functions like
# __w_test_main; the sym_define_declare_global_function twin that is
# function-table aware).
int be_function_define_declare(char* name):
	int t = sym_declare_global(name, 4, 2)
	be_function_define(t, name)
	return t


# 1 while compiling the body of a function whose prologue pushed a
# frame pointer (x86/x64: push ebp ; mov ebp,esp; arm64: stp x29,x30
# onto the W stack ; mov x29,x28). The saved frame pointer is one extra
# W stack word above the return-address slot, so the grammar counts it
# in stack_pos (be_frame_words) and every return unwinds through the
# frame (be_return in x86.w: 'leave' on x86/x64, mov x28,x29 ; ldp on
# arm64) instead of popping stack_pos words. The chain [fp] -> caller's
# fp, [fp + word] -> return address lets lib/stack_trace.w walk every
# frame exactly. Functions without this prologue (generator bodies,
# REPL entries, asm stubs) leave the frame pointer untouched.
int be_frame_active


# Words the current function's prologue pushed beyond the return slot:
# the frame pointer, plus the callee-saved registers promoted locals
# live in (x86/x64, and arm64 Linux below x29; regalloc_prologue_emit).
int be_frame_words():
	return be_frame_active + regalloc_saved_count + rg_homes


# Close a function body: on wasm the unit's `end` opcode plus the body
# size patch; nothing on the native targets. Called right after the
# body's final ret().
void regargs_close(int framed);   /* compiler/regalloc_scan.w (unit O5) */
void be_function_epilogue():
	if (be_frame_active): dwarf_function_close()
	if (stack_usage_active): stack_usage_end()
	# x64: the register entry (O5), after the body and outside its
	# .debug_frame range; nothing unless the body qualifies
	if (target_isa == 0): regargs_close(be_frame_active)
	be_frame_active = 0
	regalloc_function_end()
	if (target_isa == 2): wasm_function_end()
	if (reloc_mode): reloc_function_end()


void be_function_prologue():
	be_frame_active = 0
	int prologue_start = codepos
	wgrind_function_enter()
	if (target_isa == 2): wasm_function_begin()
	elif (target_isa == 1):
		# Sign x30 with the W stack pointer at entry; the framed return
		# pops back to that same x28 before autia.
		if (arm64_pac): a64(op(0xda, 0xc1039e))   # pacia x30, x28
		# [x28] = caller's x29, [x28 + 8] = return address: the same
		# [fp] / [fp + word] layout as x86's push ebp.
		a64(op(0xa9, 0xbf7b9d))   # stp x29, x30, [x28, #-16]!
		a64(op(0xaa, 0x1c03fd))   # mov x29, x28
		be_frame_active = 1
		# arm64 Linux (#801): save the callee-saved registers promoted
		# locals of this body live in below the frame record; nothing
		# when the pre-scan promoted nothing (every other arm64 target)
		regalloc_prologue_emit()
	elif (target_isa == 0):
		if (stack_usage_mode): stack_usage_begin()
		emit(1, c"\x55")   # push ebp / push rbp
		emit_x64_opcode()
		emit(2, c"\x89\xe5")   # mov ebp,esp / mov rbp,rsp
		be_frame_active = 1
		# push the registers promoted locals of this body live in
		# (docs/projects/register_allocation_pgo.md §2.2); nothing when
		# the pre-scan promoted nothing, so the bytes above are unchanged
		regalloc_prologue_emit()
	# DWARF subprogram + CFI notes (code_generator/dwarf.w)
	if (be_frame_active): dwarf_function_open(prologue_start)
