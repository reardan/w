char* last_identifier

# Declared return type of the most recently compiled call (-1 when the
# callee is unknown) and the code position right after its cleanup. Only
# the REPL reads these, to avoid echoing a void call's garbage result.
# Declared here (before grammar/generic.w) because both the ordinary
# call paths in postfix_expr.w and the inferred generic call path in
# generic.w record them.
int last_call_return_type
int last_call_end

# Nonzero while the controlling expression of an if or while statement is
# being parsed. bitwise_and_expr/bitwise_or_expr use it to warn when '&'
# or '|' joins two bool operands in a condition, where the non-short-
# circuiting evaluation is a recurring footgun. Declared here (before the
# expression ladder) so both the setters and the readers see it.
int condition_context

# Nonzero while the operand of a cast(T, ...) is being parsed. cast() is
# the documented escape hatch for conversions the checks would reject;
# int_literal() extends that to the bit-31 literal warning, so
# cast(int, 0xffffffff) spells "this bit pattern is intentional".
int cast_context


void var_coerce(int want, int got);

# Imported C bit-field member access (libs/extras/c_import/importer.w;
# the importer compiles after the grammar, so the side-table accessors
# are forward-declared here). A named bit-field member's field type is
# a zero-size access type; the accessors return the storage unit's byte
# offset (consumed by grammar/postfix_expr.w), the field's bit range
# within the loaded unit, the declared type's signedness, and the load
# width in bytes.
int ci_is_bit_field_access(int type_index);
int ci_bit_field_bit_offset(int type_index);
int ci_bit_field_width(int type_index);
int ci_bit_field_is_signed(int type_index);
int ci_bit_field_unit_size(int type_index);


# Load the storage unit whose address is in eax at the recorded width,
# zero-extending sub-word units into the word register.
void bit_field_load_unit(int unit_size):
	if (unit_size == 1): promote_uint8_eax()
	else if (unit_size == 2): promote_uint16_eax()
	else if (unit_size == 4): promote_uint32_eax()
	else: promote_eax()


# eax = ((1 << width) - 1) << shift, with width < the word's bit count.
# Built at run time: the compiler can be a 32-bit host targeting x64,
# so wide masks must not be computed in host arithmetic (the CLAUDE.md
# bit-31 literal gotcha, lib/sha256.w precedent).
void bit_field_emit_mask(int width, int shift):
	push_slot_int(1)
	mov_eax_int(width)
	alu_shl()
	stack_pos = stack_pos - 1
	add_eax_int32(-1)
	if (shift > 0):
		push_slot()
		mov_eax_int(shift)
		alu_shl()
		stack_pos = stack_pos - 1


# READ of an imported C bit-field member (the promote() branch): eax
# holds the storage unit's address; leave the extracted field value in
# eax. Signed fields sign-extend with the classic shift-left-then-
# arithmetic-shift-right pair; unsigned fields shift the field down and
# mask to width (the shift down may be arithmetic: any smeared sign
# bits sit at or above bit width after the shift, so the mask clears
# them, and a zero-extended sub-word unit has a clear top bit anyway).
# The result is a word-sized int value.
int bit_field_promote(int type):
	int width = ci_bit_field_width(type)
	int bit_offset = ci_bit_field_bit_offset(type)
	int reg_bits = word_size * 8
	bit_field_load_unit(ci_bit_field_unit_size(type))
	if (ci_bit_field_is_signed(type)):
		if (reg_bits - bit_offset - width > 0):
			push_slot()
			mov_eax_int(reg_bits - bit_offset - width)
			alu_shl()
			stack_pos = stack_pos - 1
		if (reg_bits - width > 0):
			push_slot()
			mov_eax_int(reg_bits - width)
			alu_sar()
			stack_pos = stack_pos - 1
	else:
		if (bit_offset > 0):
			push_slot()
			mov_eax_int(bit_offset)
			alu_sar()
			stack_pos = stack_pos - 1
		if (width < reg_bits):
			push_slot()
			bit_field_emit_mask(width, 0)
			pop_ebx_slot()
			alu_and()
	return type_lookup(c"int")


# WRITE of an imported C bit-field member (the assign_store() branch in
# grammar/expression.w): ebx holds the storage unit's address, eax the
# new value. Read-modify-write: truncate and position the value, clear
# the field's bits in the loaded unit, OR the value in, store the unit
# back. Leaves eax holding the incoming value, the result convention
# assignment expressions expect.
void bit_field_assign_store(int type):
	int width = ci_bit_field_width(type)
	int bit_offset = ci_bit_field_bit_offset(type)
	int unit_size = ci_bit_field_unit_size(type)
	int reg_bits = word_size * 8
	if (width >= reg_bits):
		# the field is the whole word-sized unit: a plain store
		store_ebx_word()
		return;
	push_ebx()
	stack_pos = stack_pos + 1
	push_slot()
	if (bit_offset > 0):
		push_slot()
		mov_eax_int(bit_offset)
		alu_shl()
		stack_pos = stack_pos - 1
	push_slot()
	bit_field_emit_mask(width, bit_offset)
	pop_ebx_slot()
	alu_and()  # eax = positioned field bits
	push_slot()
	bit_field_emit_mask(width, bit_offset)
	not_eax()  # eax = ~(mask << bit_offset)
	push_slot()
	mov_eax_esp_plus(3 * word_size)  # the saved unit address
	bit_field_load_unit(unit_size)
	pop_ebx_slot()
	alu_and()  # unit with the field's bits cleared
	pop_ebx_slot()
	alu_or()  # merged unit
	mov_ebx_esp_plus(word_size)  # the saved unit address
	if (unit_size == 1): store_ebx_int8()
	else if (unit_size == 2): store_ebx_int16()
	else if (unit_size == 4): store_ebx_int32()
	else: store_ebx_word()
	pop_eax_slot()  # the incoming value: assignment's result
	pop_ebx_slot()  # drop the saved address


# Print a type's name followed by its pointer stars, e.g. "char**"
void print_error_type(int type_index):
	type_index = type_real(type_index)
	diag_part(type_get_name(type_index))
	for int i in range(type_get_pointer_level(type_index)): diag_part(c"*")


# error(): prefix, the type's name, suffix.
void error_type(char* prefix, int type_index, char* suffix):
	diag_part(prefix)
	print_error_type(type_index)
	error(suffix)


# Writes lead, then "<want>', got '<got>" (lead ends in "expected '");
# the caller finishes the message.
void diag_expected_got(char* lead, int want, int got):
	diag_part(lead)
	print_error_type(want)
	diag_part(c"', got '")
	print_error_type(got)


# The 'gpu' pointer qualifier's diagnostics (docs/projects/cuda.md
# "Execution notes (gpu pointer qualifier)"). Crossing the host/device
# pointer boundary without a cast() is an ERROR, not the usual mismatch
# warning: the qualifier is new, so no legacy code depends on a lenient
# reading, and every silent crossing is a latent crash (a host deref of
# device memory, or a device deref of host memory). The caller has
# already written the construct ("initialization", "function 'f'
# argument 2", ...) with diag_part.
void gpu_domain_error_tail(int want, int got):
	diag_expected_got(c" mixes gpu and host pointers: expected '", want, got)
	error(c"'; use cast() to cross the host/device boundary")


void gpu_domain_check(char* context, int want, int got):
	if (types_gpu_domain_mismatch(want, got)):
		diag_part(context)
		gpu_domain_error_tail(want, got)


void gpu_domain_check_argument(char* callee_name, int arg_index, int want, int got):
	if (types_gpu_domain_mismatch(want, got)):
		diag_part(c"function '")
		diag_part(callee_name)
		diag_part(c"' argument ")
		diag_part(itoa(arg_index + 1))
		gpu_domain_error_tail(want, got)


# A load or store through a 'gpu T*' in host code: device memory
# (gpu_device_alloc) is not mapped into the host address space. Taking
# the element's address ('&p[i]', pointer arithmetic) stays legal.
void gpu_host_access_check(int type):
	if ((target_isa != 3) && type_is_gpu_object(type)):
		error(c"cannot dereference a gpu pointer in host code; copy the data with gpu_memcpy_from, or cast() to a host pointer for managed memory")


# Arms code_generator/x86.w's seg_override for the one load or store of
# a segment-space lvalue (promote, assign_store). The lvalue's offset is
# in eax (or the popped ebx): a stack slot or a register-resident local
# would be addressed relative to the segment base, so seg_storage_check
# (grammar/type_name.w) rejects segment-qualified locals and parameters.
void seg_access_begin(int type):
	if (ci_is_bit_field_access(type_strip_seg(type))): error(c"bit-fields in a segment address space are not supported")
	seg_override = type_seg_prefix(type)


# The type of field `field` of a struct lvalue typed `record`: in the
# record's segment address space when it has one (bit-fields and W
# buffers excepted: they keep their plain records, and a buffer field's
# descriptor is never read through the segment).
int seg_member_type(int record, int field):
	if (type_seg_prefix(record) == 0): return field
	if (ci_is_bit_field_access(field) || type_is_buffer(type_unqualified(field))): return field
	int kind = type_kind_seg_gs
	if (type_seg_prefix(record) == 0x64): kind = type_kind_seg_fs
	return type_get_seg(field, kind)


# An integer address cannot implicitly become a pointer.
int integer_pointer_conversion(int want, int got):
	want = type_unqualified(want)
	got = type_unqualified(got)
	if ((want < 0) || (got < 0) || (got == 3) || (got == 4)): return 0
	if (type_is_string(got)): return 0
	return (type_get_pointer_level(want) > 0) && (type_get_pointer_level(got) == 0) && type_var_boxable(got)


# Warn that 'got' does not convert to 'want'; context names the construct
# (assignment, initialization, return, ...)
void warn_type_mismatch(char* context, int want, int got):
	gpu_domain_check(context, want, got)
	if (integer_pointer_conversion(want, got) == 0): diag_part(c"warning: ")
	diag_part(context)
	diag_expected_got(c" type mismatch: expected '", want, got)
	if (integer_pointer_conversion(want, got)): type_error(c"'")
	else: warning(c"'")


# Lifetime spelling is erased by ABI checks; the retained safety pass
# proves normalized contracts before an executable can be published.
int function_contract_abi_type(int want, int got):
	want = type_unqualified(want)
	got = type_unqualified(got)
	if (type_is_safe_slice(want) || type_is_safe_slice(got)):
		if (type_get_kind(want) != type_get_kind(got)): return 0
		return type_record(want).alias_target == type_record(got).alias_target
	if (type_is_safe_record(want)): want = type_record(want).alias_target
	if (type_is_safe_record(got)): got = type_record(got).alias_target
	want = type_unqualified(type_safe_target(want))
	got = type_unqualified(type_safe_target(got))
	if ((type_checked_function_signature(want) >= 0) && (type_checked_function_signature(got) >= 0)): return 1
	return want == got


int function_signature_matches_record(int signature_type, int symbol):
	if (symbol < 0): return 0
	if (load_int(table + symbol + 10) != 2): return 0
	int checked = type_record(signature_type).fn_lifetime_order != 0
	int want = type_function_return(signature_type)
	int got = load_int(table + symbol + 6)
	if (checked):
		if (function_contract_abi_type(want, got) == 0): return 0
	else if (type_unqualified(want) != type_unqualified(got)): return 0
	int expected_args = type_function_param_count(signature_type)
	if (sym_num_args(symbol) != expected_args): return 0
	for i in range(expected_args):
		want = type_function_param_type(signature_type, i)
		got = sym_param_type(symbol, i)
		if (checked):
			if (function_contract_abi_type(want, got) == 0): return 0
		else if (type_unqualified(want) != type_unqualified(got)): return 0
	return 1


int function_signature_matches_symbol(int signature_type, char* function_name):
	return function_signature_matches_record(signature_type, sym_lookup(function_name))


int types_compatible_with_expression(int want, int got):
	# an imported C bit-field member reads and writes as a word int; on
	# the got side its access type only survives promote() as the value
	# an assignment expression yields ('x = (s.f = 3)')
	if (ci_is_bit_field_access(want)): want = type_lookup(c"int")
	if (ci_is_bit_field_access(got)): got = type_lookup(c"int")
	if (got == 4):
		int signature_type = type_function_pointer_signature(want)
		if (signature_type >= 0):
			return function_signature_matches_symbol(signature_type, last_identifier)
	if (type_decays_to_pointer(want, got)): return 1
	return types_compatible(want, got)


void coerce_cstr_to_string():
	push_slot()
	sym_get_global_value(c"str_from_cstr")
	push_slot()
	mov_eax_esp_plus(word_size)
	push_slot()
	mov_eax_esp_plus(word_size)
	call_eax()
	drop_slots(2)
	drop_slots(1)


void coerce_cstr_to_string_call_arg():
	coerce_cstr_to_string()


# Narrow floats are storage formats. A loaded value and a raw call result
# both enter expressions as float32, including arguments to another call.
int promote_narrow_float(int type):
	int base = type_unqualified(type)
	if (base == float16_type):
		movd_xmm0_eax()
		vcvtph2ps_xmm0()
		movd_eax_xmm0()
		return float32_value_type
	if (base == bfloat16_type):
		bfloat16_to_float32_eax()
		return float32_value_type
	return type


void coerce_narrow_float(int want):
	int base = type_unqualified(want)
	if (base == float16_type):
		movd_xmm0_eax()
		vcvtps2ph_xmm0()
		movd_eax_xmm0()
	if (base == bfloat16_type): float32_to_bfloat16_eax()


/*
Convert the lvalue address in eax into an rvalue, sized by its type.

Expression types follow one convention: a real type index means eax holds
the ADDRESS of a value of that type; "constant" (3) and "function" (4)
mean eax already holds the value. Structs are used by address, so they
are never loaded either.
*/
int promote(int type):
	# A condition chain left pending (grammar/cond_branch.w) is being
	# read as a value: give it its value form first
	if (cond_pending): cond_pending_materialize()
	if (hash_index_pending): return promote(hash_finish_pending_read())
	if (nd_index_pending): return promote(nd_finish_pending_read())
	if (verbosity >= 1):
		print2(itoa(line_number))
		print2(c": promote(")
		print2(itoa(type))
		print2(c"=")
		print2(type_get_name(type))
		print2(c", '")
		print2(last_identifier)
		println2(c"')")

	# A parameter bound to its call site's constant (grammar/inline_call.w,
	# inline_const_note): the 'lea' of its slot is the last instruction;
	# the immediate replaces it, so the operators that fold a constant
	# operand see one
	if ((inline_const_note_end != 0) && (inline_const_note_end == codepos) && (type == inline_const_note_type)):
		inline_const_note_end = 0
		peep_rollback(inline_const_note_start)
		mov_eax_int(inline_const_note_value)
		return type
	if (type_is_value(type)): return promote_narrow_float(type_strip_gpu(type_real(type)))
	# An lvalue in device global memory ('gpu T*' element): diagnosed in
	# host code; on device the load itself becomes ld.global
	# (code_generator/ptx.w, ptx_global_access).
	if (type_is_gpu_object(type)):
		gpu_host_access_check(type)
		ptx_global_access = 1
		int loaded = promote(type_strip_gpu(type))
		ptx_global_access = 0
		return loaded
	# A segment-space lvalue (compiler/type_table.w, '__seg_gs T'): eax
	# holds its offset in the segment; the one load gets the override
	# prefix (code_generator/x86.w, seg_override)
	if (type_seg_prefix(type)):
		# a struct keeps its address: its fields are segment lvalues
		# themselves (postfix_expr.w's member access)
		if (type_num_args(type) > 0): return type
		seg_access_begin(type)
		int seg_loaded = promote(type_strip_seg(type))
		seg_override = 0
		return seg_loaded
	if (type == 3): /* constant: already a value */
		return type
	if (type == 4): /* function: its address is its value */
		return type
	if (type == float32_value_type):
		return type
	if (type == float64_value_type):
		return type
	if (type == string_value_type):
		return type
	if (type == var_value_type):
		return type
	if (type_is_array(type)): return type_get_slice_value(type_get_element_type(type))
	if (type_num_args(type) > 0): /* struct: keep the address */
		return type
	if (type_get_kind(type) == type_kind_slice):
		promote_eax()
		return type_get_slice_value(type_get_element_type(type))
	if (type == string_type):
		promote_eax()
		return string_value_type
	if (type == var_type):
		promote_eax()
		return var_value_type
	if (type_get_pointer_level(type) > 0):
		promote_eax()
		return type
	if (ci_is_bit_field_access(type)): return bit_field_promote(type)
	# The address just materialized is a const integer global's or an
	# enum constant's (O1, cg_note_*): load its known value as an
	# immediate, which the constant folds then consume ('cmp r8,5').
	if ((cg_note_end != 0) && (cg_note_end == codepos) && (type == cg_note_type)):
		int value = cg_note_value
		int slot = cg_note_end - 4
		peep_rollback(cg_note_start)
		cg_note_end = 0
		if (elf_static): static_unnote_address(slot)
		mov_eax_int(value)
		const_global_reads_folded = const_global_reads_folded + 1
		return type

	int size = type_get_size(type)
	int unsigned_fixed = type_is_unsigned_fixed(type)
	if (size == 1):
		if (unsigned_fixed): promote_uint8_eax()
		else: promote_int8_eax()
	else if (size == 2):
		if (type_is_narrow_float(type)):
			promote_uint16_eax()
			return promote_narrow_float(type)
		else if (unsigned_fixed): promote_uint16_eax()
		else: promote_int16_eax()
	else if (size == 4):
		if (unsigned_fixed): promote_uint32_eax()
		else: promote_int32_eax()
	else if (size >= 4): promote_eax()
	/* size 0 (void): nothing to load */
	if (type_float_kind(type) == 1):
		return float32_value_type
	if (type_float_kind(type) == 2):
		return float64_value_type
	return type


######################## overflow checks (K2) #########################
# --overflow=trap (docs/projects/overflow_trap.md; the emitters are in
# code_generator/x86.w, "overflow checks").

# 1 when an operand of this expression type takes part in checked
# signed arithmetic: an integer that is not an unsigned word type (the
# untyped constant, int, char, byte, intN, an enum, bool, and uint8 and
# uint16, which promote to signed int). uint32 is an unsigned word type
# on the 32-bit targets, so it wraps on the 64-bit ones too; pointers
# (and the untyped 'pointer' word), floats, vars and records are not
# checked either.
int overflow_signed_operand(int type):
	int t = type_unqualified(type)
	if (t == 3): return 1
	if ((t <= 0) || (t == 4)): return 0
	if (type_get_pointer_level(t) > 0): return 0
	if (type_num_args(t) > 0): return 0
	if (type_float_kind(t) || type_is_narrow_float(t)): return 0
	if (type_is_var(t) || type_is_string(t)): return 0
	if (type_is_unsigned_word(t)): return 0
	if (type_is_unsigned_fixed(t) && (type_get_size(t) == 4)): return 0
	int kind = type_get_kind(t)
	if ((kind != 0) && (kind != type_kind_enum)): return 0
	return strcmp(type_get_name(t), c"pointer") != 0


# The alu_add, alu_sub, alu_imul or neg_eax the caller emits next works
# on operands of these types: arm its overflow check when both are
# signed integers and the code being compiled traps.
void overflow_arm(int left_type, int right_type):
	if (overflow_on() == 0): return;
	if (overflow_signed_operand(left_type) && overflow_signed_operand(right_type)): overflow_armed = 1


# The shift the caller emits next: every count is checked, whatever the
# left operand's type.
void overflow_arm_shift():
	if (overflow_on()): overflow_armed = 1


# Set around the coerce() of an explicit cast (the spelling for an
# intended truncation) and of a conditional expression's else arm (no
# store happens there): no narrowing check.
int overflow_narrow_off


# coerce() left a value of expression type got in the accumulator for a
# destination of type want (both canonical): when want is an integer
# type narrower than the word and the value may not fit it, check it.
# A literal was checked at compile time (grammar/type_check.w,
# check_constant_narrowing), and a source type whose every value fits
# needs no check. char and byte, W's raw byte types, take -128..255 as
# their literals do, and a char or byte stored into another 1-byte type
# is the same byte; a signed intN takes its signed range, uint8 and
# uint16 their unsigned range. uint32 on a 64-bit word keeps wrapping:
# it is an unsigned word type on the 32-bit targets, where the same
# store does not narrow.
void overflow_narrow(int want, int got):
	if (overflow_narrow_off || (overflow_on() == 0)): return;
	want = type_unqualified(want)
	if ((want <= 0) || (want == bool_type) || (want == 3) || (want == 4)): return;
	if ((type_get_pointer_level(want) > 0) || (type_num_args(want) > 0)): return;
	if (type_float_kind(want) || type_is_narrow_float(want)): return;
	if (type_is_var(want) || type_is_string(want) || type_is_array(want)): return;
	if (type_get_kind(want) != 0): return;
	int size = type_get_size(want)
	if (((size != 1) && (size != 2) && (size != 4)) || (size >= word_size)): return;
	int want_unsigned = type_is_unsigned_fixed(want)
	if (want_unsigned && (size == 4)): return;
	int want_byte = 0
	if (size == 1): want_byte = (strcmp(type_get_name(want), c"char") == 0) || (strcmp(type_get_name(want), c"byte") == 0)
	got = type_unqualified(got)
	if ((got < 0) || (got == 4) || (got == bool_type)): return;
	if (got == 3):
		if (const_note_current()): return;
	else:
		if ((type_get_pointer_level(got) > 0) || (type_num_args(got) > 0)): return;
		if (type_is_var(got) || type_is_string(got)): return;
		int got_kind = type_get_kind(got)
		if ((got_kind != 0) && (got_kind != type_kind_enum)): return;
		int got_size = type_get_size(got)
		if ((type_float_kind(got) == 0) && (type_is_narrow_float(got) == 0) && (got_size > 0) && (got_size < word_size)):
			# a narrower source: its loaded value is within its own range
			int got_unsigned = type_is_unsigned_fixed(got)
			if ((got_unsigned == want_unsigned) && (got_size <= size)): return;
			if (got_unsigned && (got_size < size)): return;
			if (want_byte && (got_size == 1)): return;
			# and a raw byte read back as any 1-byte type is the same byte
			if ((size == 1) && (got_size == 1) && ((strcmp(type_get_name(got), c"char") == 0) || (strcmp(type_get_name(got), c"byte") == 0))): return;
	int mode = 0
	if (want_unsigned): mode = 1
	if (want_byte): mode = 2
	overflow_narrow_check(size, mode)


void coerce(int want, int got):
	want = type_canonical(want)
	got = type_canonical(got)
	if (type_is_var(type_unqualified(want)) | type_is_var(type_unqualified(got))):
		var_coerce(type_unqualified(want), type_unqualified(got))
		return;
	if ((want == bool_type) && (got != bool_type)):
		# eax already holds the promoted value (callers promote before
		# coercing); loading it again would dereference the value (#525).
		alu_test_set(0x95) /* setne */
		return;
	int want_kind = type_float_kind(want)
	int got_kind = type_float_kind(got)
	if (want == 3): return;


	if (want == 4): return;
	if (got == 4): return;
	if (type_decays_to_pointer(want, got)):
		# Array-to-pointer decay: eax holds the descriptor's address, and
		# the descriptor's first word is the data pointer.
		promote_eax()
		return;
	if (type_is_string(want)):
		if (type_is_char_pointer(got)): coerce_cstr_to_string()
		return;
	if (want_kind == got_kind):
		if (type_is_narrow_float(want) && (type_unqualified(want) != type_unqualified(got))): coerce_narrow_float(want)
		else if (overflow_mode && (want_kind == 0)): overflow_narrow(want, got)
		return;

	if (want_kind == 1):
		if (got_kind == 2):
			movq_xmm0_rax()
			cvtsd2ss_xmm0()
			movd_eax_xmm0()
		else:
			cvtsi2ss_xmm0_eax()
			movd_eax_xmm0()
		coerce_narrow_float(want)
		return;

	if (want_kind == 2):
		if (word_size != 8): error(c"float64 requires the x64 target")
		if (got_kind == 1):
			movd_xmm0_eax()
			cvtss2sd_xmm0()
			movq_rax_xmm0()
		else:
			cvtsi2sd_xmm0_rax()
			movq_rax_xmm0()
		return;

	if ((got_kind == 1) & (type_get_pointer_level(want) == 0)):
		movd_xmm0_eax()
		cvttss2si_eax_xmm0()
		if (overflow_mode): overflow_narrow(want, got)
		return;
	if ((got_kind == 2) & (type_get_pointer_level(want) == 0)):
		movq_xmm0_rax()
		cvttsd2si_rax_xmm0()
		if (overflow_mode): overflow_narrow(want, got)


# coerce(), then the usual mismatch warning naming the construct.
void coerce_checked(int want, int got, char* context):
	check_value_conversion(context, 0, 0, want, got)
	coerce(want, got)
	if (types_compatible_with_expression(want, got) == 0): warn_type_mismatch(context, want, got)


# Parses an expression and coerces it to want (coerce_checked); returns
# the expression's own type.
int parse_coerced(int want, char* context):
	int got = promote(expression())
	coerce_checked(want, got, context)
	return got


# Conversions requested with cast(T, x). Casts silence the compatibility
# warnings but still reject conversions that cannot round-trip: address-sized
# values (pointers, function addresses and decayed array/slice values) only
# fit in word-sized integers. cast(T, arr) decays like every other pointer
# context: cast(int, arr) equals cast(int, arr.data), matching
# cast(char*, arr) — the descriptor's own address has no cast() spelling.
void coerce_narrow_integer(int want);


void coerce_explicit(int want, int got):
	script_profile_cast(want)
	int want_real = type_unqualified(want)
	int got_real = type_unqualified(got)
	int got_address_sized = type_get_pointer_level(got_real) > 0
	if (got_real == 4): got_address_sized = 1
	int got_decays = type_get_kind(got_real) == type_kind_slice_value
	if (got_decays): got_address_sized = 1
	if (got_address_sized & (type_get_pointer_level(want_real) == 0)):
		if ((type_num_args(want_real) == 0) & (type_float_kind(want_real) == 0)):
			int want_size = type_get_size(want_real)
			if ((want_size > 0) && (want_size < word_size)):
				error(c"cannot cast an address to a sub-word integer")
			if (got_decays & (type_get_kind(want_real) == 0)):
				# Word-sized integer target: decay to the data pointer,
				# the same value coerce() produces for pointer targets
				promote_eax()
	int outer_narrow_off = overflow_narrow_off
	overflow_narrow_off = 1
	coerce(want, got)
	overflow_narrow_off = outer_narrow_off
	if (type_canonical(want_real) != type_canonical(got_real)): coerce_narrow_integer(want_real)


# cast(T, x) to an integer type narrower than the word: truncate the
# value in eax to T's width and sign- or zero-extend it, as C's
# conversions do, so a cast value has the same representation as one
# loaded from a T variable. The word-width comparisons and arithmetic
# rely on that: on a 64-bit word a uint32 compares as a zero-extended
# word, so cast(uint32, -1) must be 0xffffffff, not -1. A shift left
# then an arithmetic (signed T) or logical (unsigned T) shift right by
# the bits above T; constant operands fold through the shift emitters.
void coerce_narrow_integer(int want):
	want = type_canonical(want)
	if ((want < 0) || (want == bool_type) || (want == 3) || (want == 4)): return
	if ((type_get_pointer_level(want) > 0) || (type_num_args(want) > 0)): return
	if (type_float_kind(want) || type_is_narrow_float(want)): return
	if (type_is_var(want) || type_is_string(want) || type_is_array(want)): return
	if (type_get_kind(want) != 0): return
	int size = type_get_size(want)
	if ((size != 1) && (size != 2) && (size != 4)): return
	int shift = (word_size - size) * 8
	if (shift <= 0): return
	push_slot()
	mov_eax_int(shift)
	alu_shl()
	stack_pos = stack_pos - 1
	push_slot()
	mov_eax_int(shift)
	if (type_is_unsigned_fixed(want)): alu_shr()
	else: alu_sar()
	stack_pos = stack_pos - 1
