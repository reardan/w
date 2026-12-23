int expression_lhs_readonly

int ffi_type_class(int type);
int ffi_push_promoted_float32();
int ci_is_bit_field_access(int type_index); /* defined in libs/extras/c_import/importer */
int ci_bit_field_unit_offset(int type_index);
int ci_bit_field_unit_size(int type_index);
void emit_ffi_call_inline(int n, char* classes, int ret_class, int got_vaddr);
int generator_call_suffix(int callee_sym, char* callee_name, int expected_args); /* defined in generator_decl */
int result_propagate_suffix(int type); /* defined in statement */
int result_propagate_struct(int type); /* defined in statement */
int inline_call_site_ok(int sym); /* grammar/inline_call.w (unit A5) */
void inline_emit_call(int r, int s, int passed_args);


int buffer_element_type(int type):
	if (type_is_string(type)): return type_lookup(c"char")
	if (type_is_array(type) | type_is_slice(type)): return type_get_element_type(type)
	return type_lookup(c"char")


int buffer_result_type(int type):
	if (type_is_safe_slice(type)): return type_unqualified(type)
	if (type_is_string(type)):
		return string_value_type
	return type_get_slice_value(buffer_element_type(type))


void safe_foreign_owner_result(int type);


# Emit the bounds-trap block: call helper_name(ebx, eax) — the offending
# index in ebx, the length/limit it violated in eax (issue #228). Reached
# only on the trap path, so register state and the machine stack are
# disposable (the helper prints its one-line diagnostic and exits) and
# stack_pos stays untouched. The helpers live in structures/w_list.w, which
# every program auto-imports — but bounds-checked code can compile BEFORE
# the runtime defines them (the auto-imported runtime itself and anything
# it imports), so a missing symbol is declared as an undefined global here
# and the later definition patches the reference chain, like any forward
# reference.
void bounds_trap_call(char* helper_name):
	int t = sym_lookup(helper_name)
	# --freestanding has no diagnostic helper unless the program defines
	# one: a failed check stops on ud2.
	if (freestanding_mode && (t < 0)):
		emit(2, c"\x0f\x0b")
		return;
	if (t < 0): t = sym_declare_global(helper_name, 4, 2)
	push_ebx()
	push_eax()
	# A trap path is not an effect of the function (compiler/effects.w)
	effects_suspend()
	call_symbol(t, helper_name)
	effects_resume()


# The division check's trap path (K3, code_generator/x86.w's
# div_zero_check): call the noreturn __w_div_trap(), found and declared
# like the bounds helpers above. The inline table counts the call
# instruction as one that never returns, so a body whose only call is
# this trap keeps its call-free fast path and can still be inlined
# (compiler/inline_table.w, inline_body_end).
void div_trap_call():
	char* helper_name = c"__w_div_trap"
	int t = sym_lookup(helper_name)
	# --freestanding (x64 objects only): the same ud2 as a failed
	# bounds check, unless the object defined the helper above
	if (freestanding_mode && (t < 0)):
		emit(2, c"\x0f\x0b")
		return;
	if (t < 0): t = sym_declare_global(helper_name, 4, 2)
	int calls = inline_real_calls
	call_noreturn_cold = 1
	effects_suspend()
	call_symbol(t, helper_name)
	effects_resume()
	call_noreturn_cold = 0
	inline_noreturn_calls = inline_noreturn_calls + inline_real_calls - calls


# The overflow checks' trap path (K2, --overflow=trap:
# code_generator/x86.w "overflow checks"): call the noreturn runtime
# helper for the check's kind (structures/w_list.w), found, declared
# and counted like __w_div_trap above. Reached only when the check
# failed, so nothing it would do for a call that returns is done: no
# parked register is spilled (code_generator/x86.w, ers_spill_all), no
# loop-owned register saved, and the call does not make its operand
# impure for the bool-bitwise hint (emitted_call_count).
char* overflow_trap_name(int kind):
	if (kind == 1): return c"__w_overflow_trap_add"
	if (kind == 2): return c"__w_overflow_trap_sub"
	if (kind == 3): return c"__w_overflow_trap_mul"
	if (kind == 4): return c"__w_overflow_trap_neg"
	if (kind == 5): return c"__w_overflow_trap_narrow"
	if (kind == 6): return c"__w_overflow_trap_shift"
	return c"__w_overflow_trap_div"


# Declare every runtime helper that compiled code calls without the
# source naming it, before the runtime itself is imported (link_impl,
# the REPL). The modules compiled ahead of structures/w_list.w, where
# the helpers are defined (the allocator, lib/stack_trace.w), are
# checked like any other code, and a declaration first made inside one
# of their function bodies would be dropped with the body's scope,
# leaving the call unpatched (compiler/symbol_table.w,
# sym_scope_drop_check). Declared without a source location, so the
# definition supplies it together with the real return type.
void runtime_helper_declare(char* name):
	if (sym_lookup(name) >= 0): return;
	int t = sym_declare_global(name, 4, 2)
	sym_set_decl_location(t, -1, 0, 0)


void runtime_helpers_declare():
	runtime_helper_declare(c"__w_bounds_trap")
	runtime_helper_declare(c"__w_div_trap")
	runtime_helper_declare(c"__w_contract_trap")
	runtime_helper_declare(c"__w_new_object")
	for kind in range(1, 8): runtime_helper_declare(overflow_trap_name(kind))


void overflow_trap_call(int kind):
	char* helper_name = overflow_trap_name(kind)
	int t = sym_lookup(helper_name)
	overflow_note_simple = 0
	# --freestanding: ud2, unless the object defined the helper above
	if (freestanding_mode && (t < 0)):
		emit(2, c"\x0f\x0b")
		return;
	if (t < 0): t = sym_declare_global(helper_name, 4, 2)
	int calls = inline_real_calls
	int emitted = emitted_call_count
	int start = codepos
	call_noreturn_cold = 2
	call_symbol(t, helper_name)
	call_noreturn_cold = 0
	emitted_call_count = emitted
	inline_noreturn_calls = inline_noreturn_calls + inline_real_calls - calls
	# one 'call rel32' to the defined helper: a store fold may take the
	# check back and emit it again (overflow_note_take)
	if ((target_isa == 0) && (table[t + 1] == 'D') && (codepos - start == 5) && (inline_real_calls - calls == 1)): overflow_note_simple = 1


void buffer_bounds_check():
	if (bounds_mode == 0): return;
	# eax = index, stack top = the buffer descriptor. Load the length
	# first so the trap block can report both values; the descriptor is
	# valid whatever the index is.
	push_slot()
	mov_eax_esp_plus(word_size)
	add_eax_int32(word_size)
	promote_eax()
	pop_ebx_slot()
	# ebx = index, eax = length: trap unless 0 <= index < length
	int h_in_bounds = be_ctrl_block()
	int h_trap = be_ctrl_block()
	be_bounds_branch(BOUNDS_EBX_NEG, 0, h_trap)
	be_bounds_branch(BOUNDS_EBX_LT_EAX, 0, h_in_bounds)
	be_ctrl_end(h_trap)
	bounds_trap_call(c"__w_bounds_trap")
	be_ctrl_end(h_in_bounds)
	mov_eax_ebx()


void buffer_range_bounds_check():
	if (bounds_mode == 0): return;
	# stack top before this helper: end, start, descriptor. Every failing
	# branch lands on one shared trap block with ebx = the offending bound
	# and eax = the limit it violated (the length, or the end bound for
	# the start <= end check).
	mov_eax_esp_plus(2 * word_size)
	add_eax_int32(word_size)
	promote_eax()
	int h_ordered = be_ctrl_block()
	int h_trap = be_ctrl_block()
	mov_ebx_esp_plus(word_size)
	be_bounds_branch(BOUNDS_EBX_NEG, 0, h_trap)
	mov_ebx_esp_plus(0)
	be_bounds_branch(BOUNDS_EBX_NEG, 0, h_trap)
	be_bounds_branch(BOUNDS_EBX_GT_EAX, 0, h_trap)
	mov_eax_esp_plus(0)
	mov_ebx_esp_plus(word_size)
	be_bounds_branch(BOUNDS_EBX_LE_EAX, 0, h_ordered)
	be_ctrl_end(h_trap)
	bounds_trap_call(c"__w_bounds_trap")
	be_ctrl_end(h_ordered)


void buffer_push_range_descriptor(int base_type, int start_was_omitted):
	int element_type = buffer_element_type(base_type)
	int element_size = type_get_size(element_type)
	# A checked range owns an inline stack descriptor. Consume the three
	# input words and leave two result words; call argument compaction and
	# lexical stack unwinding already account for aggregate temporaries.
	if (type_is_safe_slice(base_type)):
		mov_eax_esp_plus(word_size)
		if (element_size > 1): imul_eax_int32(element_size)
		mov_ebx_esp_plus(2 * word_size)
		promote_ebx()
		alu_add()
		store_stack_var(2 * word_size)
		mov_eax_esp_plus(word_size)
		mov_ebx_esp()
		alu_sub()
		store_stack_var(0)
		mov_eax_esp_plus(2 * word_size)
		store_stack_var(word_size)
		mov_eax_esp_plus(0)
		store_stack_var(2 * word_size)
		drop_slots(1)
		lea_eax_esp_plus(0)
		return
	# Legacy ranges retain their existing descriptor-pointer ABI.
	# stack top before this helper: end, start, descriptor
	sym_get_global_value(c"malloc")
	push_slot()
	push_slot_int(2 * word_size)
	mov_eax_esp_plus(word_size)
	call_eax()
	drop_slots(2)

	push_slot()
	mov_eax_esp_plus(2 * word_size)
	mov_ebx_esp_plus(word_size)
	alu_sub()
	mov_ebx_esp()
	add_ebx_int32(word_size)
	store_ebx_word()

	mov_eax_esp_plus(2 * word_size)
	if (element_size > 1): imul_eax_int32(element_size)
	mov_ebx_esp_plus(3 * word_size)
	promote_ebx()
	alu_add()
	mov_ebx_esp()
	store_ebx_word()

	pop_eax_slot()
	drop_slots(3)


# Warn when a call argument's type conflicts with the callee's declared
# parameter type. callee is the callee's symbol table offset (< 0 when the
# callee is unknown, e.g. calls through pointers); arg_index is 0-based.
void check_call_argument(int callee, int signature_type, char* callee_name, int arg_index, int arg_type):
	int param_type = -1
	if (signature_type >= 0): param_type = type_function_param_type(signature_type, arg_index)
	else if (callee >= 0): param_type = sym_param_type(callee, arg_index)
	if (param_type < 0): return;
	check_value_conversion(c"call argument", callee_name, arg_index, param_type, arg_type)
	# A kernel's plain pointer parameter means "any device-accessible
	# pointer" (managed or gpu_device_alloc memory), so launching with a
	# 'gpu T*' checks against its host twin; the reverse direction (a
	# plain pointer for a 'gpu T*' parameter) still needs a cast.
	if (callee >= 0):
		if (sym_is_kernel(callee) && (type_is_gpu_pointer(param_type) == 0)):
			arg_type = type_gpu_pointer_host_twin(arg_type)
	if (types_compatible_with_expression(param_type, arg_type) == 0):
		sym_note_related(callee, c"function '", callee_name, c"' is declared here")
		gpu_domain_check_argument(callee_name, arg_index, param_type, arg_type)
		if (integer_pointer_conversion(param_type, arg_type) == 0): diag_part(c"warning: ")
		diag_part(c"function '")
		diag_part(callee_name)
		diag_part(c"' argument ")
		diag_part(itoa(arg_index + 1))
		diag_expected_got(c" type mismatch: expected '", param_type, arg_type)
		if (integer_pointer_conversion(param_type, arg_type)): type_error(c"'")
		else: warning(c"'")


void init_array_field_descriptors(int type);
void coerce_cstr_to_string_call_arg();


void coerce_call_argument(int param_type, int arg_type):
	if (type_is_string(param_type) & type_is_char_pointer(arg_type)):
		coerce_cstr_to_string_call_arg()
	else: coerce(param_type, arg_type)


# Push a call argument onto the stack. Struct values are copied word by
# word, highest field offset first so field 0 lands at the lowest address
# (the layout parameter access expects); everything else is the one word
# in eax. Structs always take the copy path: even for a struct that fits
# in a single word (e.g. two float32 fields on x64), eax holds the
# struct's address (promote keeps structs as addresses), never its bytes.
#
# leaked_words counts stack words the argument's own expression left
# behind (a struct-returning call parks its return buffer on the stack).
# The callee addresses its parameters as one contiguous block, so the
# freshly pushed words slide down over the leak and the gap is popped.
void push_call_argument_compact(int arg_type, int leaked_words):
	int is_struct = 0
	int arg_words = 1
	if (type_num_args(arg_type) > 0):
		is_struct = 1
		arg_words = (type_get_size(arg_type) + word_size - 1) >> word_size_log2
	# The word about to be pushed is an immediate (the last instruction
	# is mov eax,imm; the push may spill parked registers first, which
	# leaves eax alone): an inlined callee may bind its parameter to it
	int is_const = (target_isa == 0) && (is_struct == 0) && (leaked_words == 0) && (imm_note_end != 0) && (imm_note_end == codepos)
	int const_value = imm_note_value
	if (is_struct == 0): push_eax()
	else:
		int j = arg_words - 1
		while (j >= 0):
			push_eax_plus(j << word_size_log2)
			j = j - 1
	stack_pos = stack_pos + arg_words
	if (leaked_words > 0):
		# Slide highest word first: the regions overlap when the leak is
		# smaller than the argument.
		int i = arg_words - 1
		while (i >= 0):
			mov_eax_esp_plus(i << word_size_log2)
			store_stack_var((i + leaked_words) << word_size_log2)
			i = i - 1
		drop_slots(leaked_words)
	# Every argument word a call pushes is noted where it ends up,
	# constant or not (compiler/inline_table.w, inline_note_argument)
	for w in range(arg_words): inline_note_argument(stack_pos - w, is_const && (w == 0), const_value)
	if (is_struct):
		if (type_has_array_field(arg_type)):
			lea_eax_esp_plus(0)
			init_array_field_descriptors(arg_type)


void push_call_argument(int arg_type):
	push_call_argument_compact(arg_type, 0)


# One fixed (declared) argument of a call: check it against the declared
# parameter type, coerce, and push it. An argument expression that is
# itself a struct-returning call leaves its return buffer on the stack;
# push_call_argument_compact slides the pushed argument down over that
# leak so the callee's parameter block stays contiguous.
void parse_fixed_call_argument(int s, int callee_sym, int signature_type, char* callee_name, int arg_index):
	int entry_stack_pos = stack_pos
	int arg_type = expression()
	arg_type = promote(arg_type)
	check_call_argument(callee_sym, signature_type, callee_name, arg_index, arg_type)
	if ((callee_sym >= 0) || (signature_type >= 0)):
		int param_type = -1
		if (callee_sym >= 0): param_type = sym_param_type(callee_sym, arg_index)
		if (signature_type >= 0): param_type = type_function_param_type(signature_type, arg_index)
		if (param_type >= 0): coerce_call_argument(param_type, arg_type)
		if (type_is_safe_slice(param_type)): arg_type = param_type
	push_call_argument_at(s, arg_type, stack_pos - entry_stack_pos)


# One trailing argument of a call to a W variadic function: checked and
# coerced against the variadic parameter's element type, then pushed as a
# hidden stack slot of the argument buffer (element types are word-sized).
void parse_variadic_element_argument(char* callee_name, int element_type, int arg_index):
	int arg_type = expression()
	arg_type = promote(arg_type)
	if (types_compatible_with_expression(element_type, arg_type) == 0):
		gpu_domain_check_argument(callee_name, arg_index, element_type, arg_type)
		diag_part(c"warning: function '")
		diag_part(callee_name)
		diag_part(c"' argument ")
		diag_part(itoa(arg_index + 1))
		diag_expected_got(c" type mismatch: expected '", element_type, arg_type)
		warning(c"'")
	coerce_call_argument(element_type, arg_type)
	push_slot()


# Finish a call whose callee and arguments are already pushed: the arity
# check, the call itself and the stack cleanup. Shared by
# parse_call_suffix (arguments parsed from source) and the operator
# overload lowering (arguments pushed by grammar/operator_overload.w,
# which has no argument list to parse). passed_args is the final
# argument count; frees callee_name.
int finish_call(int callee_type, int s, int expected_args, int callee_sym, char* callee_name, int declared_return, int passed_args, int has_return_buffer, int w_variadic_fixed):
	if ((expected_args >= 0) && (w_variadic_fixed < 0)):
		if (passed_args != expected_args):
			# Asm runtime stubs that record an arity (syscall, syscall7)
			# load their arguments from fixed stack slots, so a call with
			# the wrong argument count silently reads garbage words: reject
			# it outright instead of warning.
			int callee_is_stub = 0
			if (callee_sym >= 0): callee_is_stub = sym_is_asm_stub(callee_sym)
			if (callee_is_stub): diag_part(c"function '")
			else: diag_part(c"function '")
			diag_part(callee_name)
			diag_part(c"' expects ")
			diag_part(itoa(expected_args))
			diag_part(c" arguments, got ")
			if (callee_is_stub): error(itoa(passed_args))
			else: type_error(itoa(passed_args))
	# A callee that is not a function's name: a function pointer, whose
	# target no effect set can be read from (compiler/effects.w)
	if (callee_type != 4): effects_note_construct(effect_reason_indirect)

	# A known W callee (the call record for this base, unit A4) is one
	# `call rel32` -- or, for a small leaf callee (kind 4, unit A5), its
	# body emitted here in place of the call; otherwise reload the
	# parked callee word -- a function's address is its value, other
	# callees hold a pointer
	if (direct_call_take(s)):
		if (direct_call_taken_kind == 4): inline_emit_call(direct_call_taken_id, s, passed_args)
		elif (direct_call_taken_rc != 0): regcall_emit_taken(s, passed_args)
		else: direct_call_emit_taken()
	else:
		load_slot(s + 1)
		if (callee_type != 4): promote(callee_type)
		# --c-abi: a function-pointer value is a System V entry, as is the
		# value of a weak function called through its symbol
		if (c_abi_mode && ((callee_type != 4) || c_abi_calls_through_symbol(callee_sym))): c_abi_indirect_call(callee_type, callee_sym, s, passed_args, has_return_buffer, declared_return)
		else: call_eax()
	pop_to(s)
	safe_foreign_owner_result(declared_return)
	int type = 3  # call results are plain values
	last_call_return_type = declared_return
	last_call_end = codepos
	if (has_return_buffer):
		lea_eax_esp_plus(0)
		type = type_value(declared_return)
	else if (declared_return >= 0): type = type_value(declared_return)
	# unused-result (compiler/lint.w): the callee's name outlives an
	# inlined body's own calls, so it is freed only here
	lint_note_call(callee_name, callee_sym, declared_return)
	if (callee_name != 0): free(callee_name)
	return type


# Complete the W variadic argument buffer after values have been emitted.
# Both streaming calls and AST calls use this exact stack layout.
void finish_w_variadic_arguments(int s, int fixed_words_end, int variadic_values):
	if (fixed_words_end < 0): fixed_words_end = stack_pos
	# The variadic values were pushed left to right, so they sit in
	# reverse order in memory; reverse them in place so the first
	# value lands at the lowest address (ordinary slice layout).
	int i = 0
	while ((i << 1) < (variadic_values - 1)):
		mov_eax_esp_plus(i << word_size_log2)
		mov_ebx_esp_plus((variadic_values - 1 - i) << word_size_log2)
		store_stack_var((variadic_values - 1 - i) << word_size_log2)
		store_ebx_stack_var(i << word_size_log2)
		i = i + 1
	# Push the {data, length} slice descriptor just below the values
	push_slot_int(variadic_values)
	lea_eax_esp_plus(word_size)
	int descriptor_slot = push_slot()
	# The values and descriptor sit between the fixed arguments and
	# the slice argument, but the callee addresses its parameters as
	# one contiguous block above the return address: re-push copies
	# of the fixed argument words so the block it sees is contiguous.
	# The fixed words start right above the base, or above the callee
	# word when the call parked one (unit A4).
	int callee_words = 1 - direct_call_pending(s)
	int fixed_words = fixed_words_end - s - callee_words
	for j in range(1, fixed_words + 1): push_slot_copy(s + callee_words + j)
	# The variadic slice parameter: a pointer to the descriptor
	lea_eax_esp_plus((stack_pos - descriptor_slot) << word_size_log2)
	push_slot()


# Parse arguments for a call whose callee address has already been pushed.
# passed_args lets callers account for hidden arguments, such as a method
# receiver. callee_type is 4 for direct functions, and a pointer type for
# indirect calls through function-pointer values. w_variadic_fixed is the
# number of fixed parameters of a W variadic callee, or -1 (see the
# variadic lowering notes in docs/projects/default_args_variadics.md).
int parse_call_suffix(int callee_type, int s, int expected_args, int callee_sym, int signature_type, char* callee_name, int declared_return, int passed_args, int has_return_buffer, int w_variadic_fixed):
	int variadic_element_type = -1
	int variadic_values = 0
	int fixed_words_end = -1
	if (w_variadic_fixed >= 0):
		variadic_element_type = type_get_element_type(type_unqualified(sym_param_type(callee_sym, w_variadic_fixed)))
	if (accept(c")") == 0):
		int more_args = 1
		while (more_args):
			if ((w_variadic_fixed >= 0) && (passed_args >= w_variadic_fixed)):
				if (variadic_values == 0): fixed_words_end = stack_pos
				parse_variadic_element_argument(callee_name, variadic_element_type, passed_args)
				variadic_values = variadic_values + 1
			else: parse_fixed_call_argument(s, callee_sym, signature_type, callee_name, passed_args)
			passed_args = passed_args + 1
			more_args = accept(c",")

		expect(c")")

	if (w_variadic_fixed >= 0):
		if (passed_args - variadic_values < w_variadic_fixed):
			diag_part(c"function '")
			diag_part(callee_name)
			diag_part(c"' expects at least ")
			type_error3(itoa(w_variadic_fixed), c" arguments, got ", itoa(passed_args - variadic_values))
		finish_w_variadic_arguments(s, fixed_words_end, variadic_values)

	# Missing trailing arguments whose parameters all carry defaults are
	# filled in with the recorded constants (direct calls only: indirect
	# calls have no symbol to read the defaults from).
	if ((w_variadic_fixed < 0) && (callee_sym >= 0) && (expected_args > passed_args)):
		int missing_all_defaulted = 1
		for check_index in range(passed_args, expected_args):
			if (sym_param_has_default(callee_sym, check_index) == 0): missing_all_defaulted = 0
		if (missing_all_defaulted):
			while (passed_args < expected_args):
				mov_eax_int(sym_param_default(callee_sym, passed_args))
				int default_param_type = sym_param_type(callee_sym, passed_args)
				if (default_param_type >= 0): coerce(default_param_type, 3)
				push_call_argument_at(s, 3, 0)
				passed_args = passed_args + 1

	return finish_call(callee_type, s, expected_args, callee_sym, callee_name, declared_return, passed_args, has_return_buffer, w_variadic_fixed)


# Emit one already-promoted argument of a variadic C import. Fixed arguments
# follow the declared parameter types; the variadic tail gets the C
# default argument promotions (float32 widens to float64). Returns the
# argument's ABI class (see ffi_type_class).
# A struct or union argument (fixed or in the variadic tail) is pushed as
# its words and classified at the call (x64 System V only): its class is
# 3, its type goes to c_variadic_record_types (code_generator/c_abi.w).
int push_c_variadic_argument(int callee_sym, char* callee_name, int passed_args, int fixed_args, int arg_type):
	if (type_num_args(type_real(arg_type)) > 0):
		if ((target_isa != 0) || (word_size != 8) || (target_os == 2) || (c_variadic_record_types == 0)):
			error(c"struct arguments are not supported in variadic C calls")
		if (passed_args < fixed_args): check_call_argument(callee_sym, -1, callee_name, passed_args, arg_type)
		push_call_argument_compact(arg_type, 0)
		c_variadic_record_types[passed_args] = type_unqualified(arg_type)
		return 3
	if (passed_args < fixed_args):
		check_call_argument(callee_sym, -1, callee_name, passed_args, arg_type)
		int param_type = sym_param_type(callee_sym, passed_args)
		int arg_class = type_float_kind(arg_type)
		if (param_type >= 0):
			coerce_call_argument(param_type, arg_type)
			arg_class = ffi_type_class(param_type)
		push_slot()
		return arg_class
	# Variadic tail: C default argument promotions
	if ((type_get_kind(type_unqualified(arg_type)) == type_kind_slice_value) || (type_unqualified(arg_type) == string_literal_type)):
		# Arrays, slices and "..." literals decay unconditionally in a C variadic tail,
		# exactly like C: load the descriptor's first word so the callee
		# receives the data pointer, not the descriptor's address.
		promote_eax()
		push_slot()
		return 0
	int kind = type_float_kind(arg_type)
	if (kind == 1):
		# The promoted float64 spans two 32-bit stack words on x86
		stack_pos = stack_pos + ffi_push_promoted_float32()
		return 2
	push_slot()
	if (kind == 2): return 2
	return 0


int parse_variadic_call_argument(int callee_sym, char* callee_name, int passed_args, int fixed_args):
	int arg_type = expression()
	return push_c_variadic_argument(callee_sym, callee_name, passed_args, fixed_args, promote(arg_type))


# Direct call of a variadic C import: parse the arguments, then emit the
# platform C ABI conversion inline. No per-function stub can cover these
# calls because the float argument classes differ per call site (on x64
# they select xmm registers and set al).
int parse_variadic_call_suffix(int s, int callee_sym, char* callee_name, int declared_return, int fixed_args):
	char* arg_classes = cast(char*, malloc(extern_max_params))
	int* outer_record_types = c_variadic_record_types
	c_variadic_record_types = cast(int*, malloc(extern_max_params * __word_size__))
	int passed_args = 0
	if (accept(c")") == 0):
		arg_classes[passed_args] = parse_variadic_call_argument(callee_sym, callee_name, passed_args, fixed_args)
		passed_args = passed_args + 1
		while (accept(c",")):
			if (passed_args >= extern_max_params): error(c"too many arguments in variadic call")
			arg_classes[passed_args] = parse_variadic_call_argument(callee_sym, callee_name, passed_args, fixed_args)
			passed_args = passed_args + 1
		expect(c")")

	if (passed_args < fixed_args):
		diag_part(c"function '")
		diag_part(callee_name)
		diag_part(c"' expects at least ")
		type_error3(itoa(fixed_args), c" arguments, got ", itoa(passed_args))
	if (callee_name != 0): free(callee_name)

	c_variadic_call_emit(callee_sym, passed_args, arg_classes, declared_return)
	free(arg_classes)
	free(cast(char*, c_variadic_record_types))
	c_variadic_record_types = outer_record_types
	pop_to(s)
	lint_note_call(0, callee_sym, declared_return)
	int type = 3  # call results are plain values
	last_call_return_type = declared_return
	last_call_end = codepos
	if (declared_return >= 0): type = type_value(declared_return)
	return type


/*
postfix-expr:
	primary-expr
	postfix-expr [ expression ]
	postfix-expr ( expression-list-opt )
	postfix-expr . identifier

 */
int ivopt_stream_subscript();   /* compiler/ivopt.w (unit O7) */
int postfix_suffixes(int type, int generic_sig, char* generic_callee);


int postfix_expr():
	# O7 (compiler/ivopt.w): a subscript an induction pointer holds is
	# the pointer register's address, like the AST emitter's 'i' node
	int type = -1
	if (ivopt_live): type = ivopt_stream_subscript()
	if (type >= 0): expression_lhs_readonly = 0
	else: type = primary_expr()
	# A pending generic instantiation from primary_expr: consume the
	# signature immediately so nested expressions cannot pick it up.
	int generic_sig = generic_pending_call_signature
	char* generic_callee = generic_pending_call_name
	generic_pending_call_signature = 0
	generic_pending_call_name = 0
	return postfix_suffixes(type, generic_sig, generic_callee)


# The index, call, member and "?" suffixes after an operand: a primary
# expression, or a finished cast(T, x) (grammar/unary_expression.w), so
# cast(T*, p)[i] and cast(T*, p).f read like any pointer value.
int postfix_suffixes(int type, int generic_sig, char* generic_callee):
	while (1):
		if (accept(c"[")):
			expression_lhs_readonly = 0
			if (type_is_map(type)):
				int map_type = type_unqualified(type)
				# promote before anchoring the slots: finishing a pending
				# map read (chained h[k1][k2]) pops the read's hidden
				# stack slots (list_index_suffix precedent)
				type = promote(type)
				int map_elem_map_slot = push_slot()
				int want_key_type = type_map_key_type(map_type)
				int got_key_type = parse_coerced(want_key_type, c"map key")
				int map_elem_key_slot = push_slot()
				expect(c"]")
				# Commit the pending state only now: the key expression
				# above may itself have parked and finalized a nested
				# pending map element (m[h[k]]), and these globals must
				# describe THIS element when the consumer reads them
				# (grammar/ndarray_index.w precedent).
				hash_index_base_stack = map_elem_map_slot - 1
				hash_index_map_slot = map_elem_map_slot
				hash_index_key_slot = map_elem_key_slot
				hash_index_map_type = map_type
				hash_index_pending = 1
				type = type_map_value_type(map_type)
			else if (type_is_list(type)): type = list_index_suffix(type)
			else if (type_is_buffer(type)):
				type = promote(type)
				if (accept(c":")):
					push_slot()
					push_slot_int(0)
					if (accept(c"]")):
						mov_eax_esp_plus(word_size)
						add_eax_int32(word_size)
						promote_eax()
					else:
						promote(expression())
						expect(c"]")
					push_slot()
					buffer_range_bounds_check()
					buffer_push_range_descriptor(type, 1)
					type = buffer_result_type(type)
					expression_lhs_readonly = 1
				else:
					push_slot()
					int element_type = buffer_element_type(type)
					int element_size = type_get_size(element_type)
					promote(expression())
					if (accept(c":")):
						push_slot()
						if (accept(c"]")):
							mov_eax_esp_plus(word_size)
							add_eax_int32(word_size)
							promote_eax()
						else:
							promote(expression())
							expect(c"]")
						push_slot()
						buffer_range_bounds_check()
						buffer_push_range_descriptor(type, 0)
						type = buffer_result_type(type)
						expression_lhs_readonly = 1
					else:
						buffer_bounds_check()
						if (element_size > 1): imul_eax_int32(element_size)
						pop_ebx()
						promote_ebx()
						alu_add()
						stack_pos = stack_pos - 1
						expect(c"]")
						type = element_type
						expression_lhs_readonly = 0
			else:
				# '(&x)[i]': the untyped address keeps x's type as its
				# element (grammar/type_check.w, addr_note); read before
				# the base push below emits code
				int noted_pointee = -1
				if (type == 3): noted_pointee = addr_note_current()
				index_base_check(type)
				# A register-resident base (the register lvalue note of
				# compiler/regalloc_scan.w's promotion, A1 of
				# docs/projects/codegen_gap_plan.md): nothing to load or
				# park, the index expression runs and the register is
				# added to the scaled index at the end (add_eax_reg).
				# The scan excludes a base written inside its own
				# subscript, so the register still holds the base there.
				# An ndarray's comma index needs the receiver parked for
				# its accessor call, so it keeps the stack path.
				int base_reg = 0
				if (regalloc_note_current() && (ndarray_index_struct(type) < 0)): base_reg = regalloc_note_take()
				else: binary1(type) /* load the base pointer and push it */
				int nd_recv_slot = stack_pos
				# The element type drives both index scaling and the load width
				int element_type = 2 /* char: byte elements by default */
				if (type_get_pointer_level(type) > 0):
					int previous_type = type_lookup_previous_pointer(type)
					if (previous_type >= 0): element_type = previous_type
				if (noted_pointee >= 0): element_type = noted_pointee
				int element_size = type_get_size(element_type)
				int index_start = codepos
				int first_index_type = promote(expression())
				if (peek(c",")):
					# base[i, j(, ...)]: the ndarray comma-index sugar
					# (grammar/ndarray_index.w). The word binary1 pushed
					# above is the struct's address -- the accessors'
					# ndX* receiver argument.
					type = ndarray_index_suffix(type, nd_recv_slot, first_index_type)
				else:
					# One address from base, index and element size (A2,
					# docs/projects/codegen_gap_plan.md §2.2): the load or
					# store that follows folds it into its operand
					# (code_generator/x86.w, the address note). The
					# other ISAs keep the scale-and-add sequence.
					if (target_isa != 0):
						if (element_size > 1): imul_eax_int32(element_size)
						if (base_reg != 0): add_eax_reg(base_reg)
						else:
							pop_ebx()
							alu_add()
							stack_pos = stack_pos - 1
					elif (base_reg != 0): subscript_reg_base(base_reg, element_size, index_start)
					else:
						subscript_stack_base(element_size, index_start)
						stack_pos = stack_pos - 1
					expect(c"]")
					type = element_type
					expression_lhs_readonly = 0

		else if (peek(c"(") && (newline_starts_statement() == 0)):
			# A '(' that opens its own line at the statement's indentation
			# (or left of it) starts the next statement, so '(*p).x = 1'
			# after any line is its own statement (newline_starts_statement,
			# compiler/tokenizer.w). A '(' on a DEEPER-indented next line
			# is still absorbed as a call tail of the expression before it
			# -- but that silent merge is exactly the trap that hides a
			# real syntax mistake behind a confusing downstream error, so
			# make the absorption visible. A multi-line ARGUMENT LIST is
			# unaffected: the '(' itself is what is checked here, and it
			# sits on the callee's own line in that case.
			if (token_newline): warning(c"warning: call arguments continue from the previous line")
			get_token()
			# Remember the callee's declared arity now; parsing the arguments
			# below overwrites last_identifier.
			int expected_args = -1
			int callee_sym = -1
			int signature_type = -1
			char* callee_name = 0
			int declared_return = -1
			int variadic_fixed = -1
			int w_variadic_fixed = -1
			if (type == 4):
				if (generic_sig > 0):
					# A not-yet-compiled generic instantiation: the parsed
					# signature drives the argument checks and return type
					signature_type = generic_sig
					declared_return = type_function_return(generic_sig)
					expected_args = type_function_param_count(generic_sig)
					callee_name = strclone(generic_callee)
					generic_sig = 0
				else:
					int callee = sym_lookup(last_identifier)
					if (callee >= 0):
						declared_return = load_int(table + callee + 6)
						# asm runtime stubs are declared with the 'function'
						# pseudo-type: their call results are untyped words
						if (declared_return == 4): declared_return = -1
						expected_args = sym_num_args(callee)
						if (expected_args >= 0):
							callee_sym = callee
							callee_name = strclone(last_identifier)
							variadic_fixed = sym_variadic_fixed_args(callee)
							w_variadic_fixed = sym_w_variadic_fixed_args(callee)
			else if (type_get_pointer_level(type) > 0):
				int base_type = type_lookup_previous_pointer(type)
				if ((base_type >= 0) & (type_is_function_signature(base_type))):
					signature_type = base_type
					declared_return = type_function_return(base_type)
					expected_args = type_function_param_count(base_type)
					callee_name = strclone(c"function pointer")
			check_untyped_callee(type)

			int callee_is_generator = 0
			if (callee_sym >= 0): callee_is_generator = sym_is_generator(callee_sym)

			if (callee_is_generator):
				# Calling a generator creates the generator object
				# instead of running the body; the result is generator*,
				# built from the function's address
				if (direct_callee_current()): direct_callee_materialize()
				type = generator_call_suffix(callee_sym, callee_name, expected_args)
			else if (variadic_fixed >= 0):
				# Direct call of a variadic C import: the callee is reached
				# through its GOT slot, so its address in eax is not pushed
				# (and a noted callee is simply dropped).
				direct_callee_kind = 0
				type = parse_variadic_call_suffix(stack_pos, callee_sym, callee_name, declared_return, variadic_fixed)
			else:
				int has_return_buffer = 0
				int words = 0
				if (declared_return >= 0):
					if (type_num_args(declared_return) > 0):
						words = (type_get_size(declared_return) + word_size - 1) >> word_size_log2
						has_return_buffer = 1
				int s = stack_pos + words
				# A noted direct callee (unit A4): record the call for
				# this base and push no callee word -- as kind 4 when the
				# callee's body is to be emitted in place (unit A5);
				# otherwise the callee's address is in eax and is parked
				# above the base
				int direct = direct_callee_current()
				if (callee_sym >= 0): inline_note_call(callee_name)
				if (direct && (direct_callee_kind == 1) && inline_call_site_ok(direct_callee_id)):
					direct_call_record(s, 4, inline_site_record)
					direct_callee_kind = 0
				elif (direct): direct_callee_to_record(s)
				else: direct_call_record(s, 0, 0)
				for j in range(words): push_eax()
				stack_pos = stack_pos + words
				if (direct == 0): push_slot()
				if (has_return_buffer):
					lea_slot(s)
					push_slot()
				type = parse_call_suffix(type, s, expected_args, callee_sym, signature_type, callee_name, declared_return, 0, has_return_buffer, w_variadic_fixed)

		else if (accept(c".")):
			expression_lhs_readonly = 0
			# Built-in containers and buffers share the length word at
			# container + word_size
			if ((type_is_map(type) | type_is_set(type) | type_is_list(type) | type_is_buffer(type)) && peek(c"length")):
				get_token()
				type = promote(type)
				add_eax_int32(word_size)
				type = type_lookup(c"int")
				expression_lhs_readonly = 1
			else if (type_is_map(type) | type_is_set(type)): type = hash_method(type)
			else if (type_is_list(type)): type = list_method(type)
			else if (type_is_buffer(type)):
				if (peek(c"data")):
					get_token()
					type = promote(type)
					int element_type = buffer_element_type(type)
					type = type_get_next_pointer(element_type)
					expression_lhs_readonly = 1
				else if ((nextc == '(') && (ufcs_callee(token) >= 0)): type = ufcs_call(type)
				else: error3(c"buffer field '", token, c"' not found")
			else:
				# A pending map read whose value is a struct must emit the
				# get call now so eax holds the stored struct's address.
				type = hash_finalize_pending_read_if_needed(type)
				# Same for a pending ndarray element (its value is always
				# scalar, so '.' then reports the non-struct error).
				type = nd_finalize_pending_read_if_needed(type)
				int receiver_struct_value_words = 0
				int receiver_was_value = type_is_value(type)
				if (receiver_was_value):
					int receiver_real_type = type_real(type)
					if (type_num_args(receiver_real_type) > 0):
						receiver_struct_value_words = (type_get_size(receiver_real_type) + word_size - 1) >> word_size_log2
					type = promote(type)

				# Struct pointers are loaded first so fields work through them
				if (type_get_pointer_level(type) > 0):
					int element = type_lookup_previous_pointer(type)
					if (element >= 0):
						if (type_num_args(element) > 0):
							if (receiver_was_value == 0): promote(type)
							type = element

				# For structures, find offset of field name
				int num_args = type_num_args(type)
				if (num_args > 0):
					char* member_name = strclone(token)
					int arg = type_get_arg(type, member_name)
					# The member's own position, so a not-found error
					# below points at it rather than at the token after
					# it (#377)
					int member_line_number = line_number
					int member_diag_line = diag_token_line
					int member_diag_column = diag_token_column
					get_token()

					if (arg >= 0):
						int member_type = type_get_field_type(type, member_name)
						# A scalar field of a struct in device memory
						# ('gpu vec*' receiver) is itself a device lvalue:
						# re-wrap it so the load/store stays global and
						# host derefs are diagnosed. Pointer fields keep
						# their record (a gpu-object record over a pointer
						# would collide with the name-keyed pointer records).
						if (type_is_gpu_object(type) && (ci_is_bit_field_access(member_type) == 0)):
							if ((type_get_pointer_level(member_type) == 0) && (type_num_args(member_type) == 0) && (type_is_buffer(member_type) == 0)):
								member_type = type_get_gpu(member_type)
						# A field of a struct in a segment address space
						# ('__seg_gs hot*' receiver, a '__seg_gs hot'
						# global) is in that space too: scalars, pointers
						# and nested structs alike (segment records are
						# named apart from pointer records).
						member_type = seg_member_type(type, member_type)
						# An imported C bit-field member: the field's type
						# is a zero-size access type whose side table
						# records the storage unit and bit range the SysV
						# allocator computed (libs/extras/c_import/
						# importer.w, ci_bit_field_access_type). Step eax
						# to the storage unit; promote() extracts on read
						# and assign_store() read-modify-writes. A unit
						# size of 0 marks an i386 'long long' field no
						# word-sized load covers: reject the access, not
						# the import.
						if (ci_is_bit_field_access(member_type)):
							if (ci_bit_field_unit_size(member_type) == 0):
								error3(c"struct field '", member_name, c"' is an imported C bit-field that spans more than a word on this target; member access is not supported")
							add_eax_int32(ci_bit_field_unit_offset(member_type))
						else:
							# Return right side field type instead of struct pointer
							add_eax_int32(type_get_field_offset(type, member_name))

						# Use child type insted of struct type:
						type = member_type
						if (type < 0): error3(c"child field not found: '", itoa(type), c"")
						if (verbosity >= 1):
							print2(itoa(line_number))
							print_string0(c": using child type: ", type_get_name(type))
							print_int(c": ", type)
						if (receiver_struct_value_words > 0):
							if (type_num_args(type) == 0):
								type = promote(type)
								drop_slots(receiver_struct_value_words)
								type = type_value(type)
					else if (peek(c"(")):
						char* prefix = strjoin(type_get_name(type), c"_")
						char* method_symbol = strjoin(prefix, member_name)
						free(prefix)
						if ((sym_lookup(method_symbol) < 0) && ufcs_struct_receiver(member_name, type)):
							free(method_symbol)
							method_symbol = strclone(member_name)
						int callee = sym_lookup(method_symbol)
						if (callee < 0):
							diag_part(c"struct method '")
							diag_part(type_get_name(type))
							diag_part(c".")
							diag_part(member_name)
							error3(c"' not found; expected function '", method_symbol, c"'")

						int expected_args = sym_num_args(callee)
						int callee_sym = -1
						int signature_type = -1
						char* callee_name = 0
						int w_variadic_fixed = -1
						if (expected_args >= 0):
							callee_sym = callee
							callee_name = strclone(method_symbol)
							w_variadic_fixed = sym_w_variadic_fixed_args(callee)
						int declared_return = load_int(table + callee + 6)

						int has_return_buffer = 0
						int return_words = 0
						if (declared_return >= 0):
							if (type_num_args(declared_return) > 0):
								return_words = (type_get_size(declared_return) + word_size - 1) >> word_size_log2
								for j in range(return_words): push_eax()
								stack_pos = stack_pos + return_words
								has_return_buffer = 1

						# Save the receiver address while resolving the method
						# symbol, then push it as the hidden first source argument.
						push_slot()
						int s = rt_call_begin(method_symbol)
						# The receiver's save is the base slot; the return
						# buffer's lowest word sits right below it
						if (has_return_buffer):
							lea_slot(s - 1)
							push_slot()
						load_slot(s)

						int receiver_type = type_lookup_next_pointer(type)
						check_call_argument(callee_sym, signature_type, callee_name, 0, receiver_type)
						if (callee_sym >= 0):
							int param_type = sym_param_type(callee_sym, 0)
							if (param_type >= 0): coerce(param_type, receiver_type)
						push_call_argument(receiver_type)

						accept(c"(")
						type = parse_call_suffix(4, s, expected_args, callee_sym, signature_type, callee_name, declared_return, 1, has_return_buffer, w_variadic_fixed)
						drop_slots(1)
						# Match scalar field reads: a non-pointer scalar
						# result cannot borrow the receiver's buffer.
						if ((receiver_struct_value_words > 0) && (declared_return >= 0)):
							if ((type_num_args(declared_return) == 0) && (type_get_pointer_level(declared_return) == 0)):
								drop_slots(receiver_struct_value_words)
						if (has_return_buffer):
							lea_eax_esp_plus(0)
							type = type_value(declared_return)
						lint_note_call_tail()
						free(method_symbol)
					else:
						type_suggest_fields(member_name, type)
						line_number = member_line_number
						diag_token_line = member_diag_line
						diag_token_column = member_diag_column
						# error() exits, so the token buffer is only
						# swapped for the underline when no REPL entry
						# will lex again after the jump back
						if (repl_recovery == 0): token = member_name
						error3(c"struct field '", member_name, c"' not found")
					free(member_name)

				else if ((nextc == '(') && (ufcs_callee(token) >= 0)):
					if (receiver_was_value): type = type_value(type)
					type = ufcs_call(type)
				else:
					# cc500 heritage: '.member' on a non-struct expression
					# used to be silently ignored, so a typo'd field or a
					# method chained onto a non-struct result (for example
					# an int- or void-returning call) compiled into a call
					# through a garbage receiver and crashed at runtime.
					diag_part(c"member '")
					diag_part(token)
					error_type(c"' on non-struct type '", type, c"'")

		# expr? : unwrap a wresult[T]* or propagate the error to the
		# caller (see result_propagate_suffix in grammar/statement.w).
		# Only a wresult operand claims the '?' here; any other type
		# leaves it for the conditional expression layer
		# (grammar/conditional_expr.w).
		else if (peek(c"?") & (result_propagate_struct(type_real(type)) >= 0)):
			get_token()
			expression_lhs_readonly = 0
			type = result_propagate_suffix(type)

		else:
			return type
