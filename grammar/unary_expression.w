int multiplicative_expr();
void zero_runtime_object(int bytes);
void init_array_field_descriptors(int type);
void init_array_element_descriptors(int element_type, int offset);
void assign_store_struct(int type); /* defined in expression */
int increment_op(); /* defined in increment */
void increment_expression_error(); /* defined in increment */
# Import-alias support lives in grammar/import_statement.w, which is
# compiled after this file; see the definitions there.
int import_alias_lookup(char* name);
int import_alias_type_ahead(int require_call);
int import_alias_type_member(int alias_index);


# eax = address of the runtime's 'new' allocator (structures/w_list.w
# __w_new_object: zeroed, traps on out of memory). Declared on first use
# like the bounds-trap helpers, in case it has not been parsed yet.
void new_object_helper():
	if (sym_lookup(c"__w_new_object") < 0): sym_declare_global(c"__w_new_object", 4, 2)
	sym_get_value(c"__w_new_object")


# Store the constructor argument in eax into field field_index of the
# object whose address is saved on the stack. leaked_words counts stack
# words the argument's own expression left parked above that saved
# address (a struct-value argument parks its temp buffer there, issue
# #270), so the address is read esp-relative past the leak; the caller
# pops the leak afterwards. A struct-typed argument leaves the value's
# address in eax and is copied into the field like struct assignment;
# scalars store by the field's width. Out-of-range indexes emit
# nothing; the caller warns about the argument count.
void new_store_field(int base_type, int field_index, int arg_type, int leaked_words):
	if (field_index >= type_num_args(base_type)): return;
	int field_type = type_get_field_type_at(base_type, field_index)
	if (type_has_array_field(field_type)):
		error(c"cannot initialize fixed-array field in constructor")
	if (types_compatible_with_expression(field_type, arg_type) == 0):
		warn_type_mismatch(c"constructor argument", field_type, arg_type)
	coerce(field_type, arg_type)
	if (leaked_words > 0): mov_ebx_esp_plus(leaked_words << word_size_log2)
	else: mov_ebx_esp()
	add_ebx_int32(type_get_field_offset_at(base_type, field_index))
	if (type_is_safe_slice(field_type) || ((type_num_args(field_type) > 0) && (type_num_args(arg_type) > 0))):
		assign_store_struct(field_type)
		return;
	int field_size = type_get_size(field_type)
	if (field_size == 1): store_ebx_int8()
	else if (field_size == 2): store_ebx_int16()
	else if (field_size == 4): store_ebx_int32()
	else: store_ebx_word()


# Constructor arguments after '(' for 'T(...)' and 'new T(...)', with
# the object's address in eax and parked on top of the stack. Positional
# arguments fill the fields in declaration order; 'name: value'
# arguments (golf ergonomics wave 5) fill the named fields in any order,
# and a named constructor zeroes the object first so every field it
# leaves out reads 0. The two forms do not mix. Each argument is stored
# as it is evaluated; an argument that parks a temp on the stack (a
# struct-value constructor or a struct-returning call) buries the saved
# address, so the store reads it esp-relative and the leak is popped.
# Returns the positional argument count, or -1 for the named form;
# leaves ')' current.
int ctor_field_args(int base):
	int arg_entry = stack_pos
	int named = is_ident_start_byte(token[0]) && (nextc == ':')
	if (named): zero_runtime_object(type_get_size(base))
	int field_index = 0
	while (1):
		int target = field_index
		if (is_ident_start_byte(token[0]) && (nextc == ':')):
			if (named == 0): error(c"cannot mix positional and named constructor arguments")
			char* name = strclone(token)
			target = type_get_arg(base, name)
			if (target < 0):
				type_suggest_fields(name, base)
				error3(c"struct field '", name, c"' not found")
			free(name)
			get_token()
			expect(c":")
		else if (named): error(c"cannot mix positional and named constructor arguments")
		int arg_type = expression()
		arg_type = promote(arg_type)
		new_store_field(base, target, arg_type, stack_pos - arg_entry)
		if (stack_pos > arg_entry): pop_to(arg_entry)
		field_index = field_index + 1
		if (accept(c",") == 0):
			if (named): return 0 - 1
			return field_index


void zero_stack_count_bytes():
	int h_done = be_ctrl_block()
	int h_top = be_ctrl_loop()
	mov_eax_esp_plus(word_size)
	be_br_zero(h_done)
	mov_ebx_esp()
	mov_eax_int(0)
	store_ebx_int8()
	add_stack_word_int32(0, 1)
	add_stack_word_int32(word_size, -1)
	be_br(h_top)
	be_ctrl_end(h_top)
	be_ctrl_end(h_done)


int struct_value_ctor_fields(int base);


# 'T(a, b)' where T names a struct or union type is a struct value
# constructor (issue #270): it builds the value in a stack temp and
# yields the temp's address, typed as a T value. Recognized by
# primary_expr before plain identifiers; the current token is the type
# name and nextc its '('. Type names shadow symbols here, matching the
# declaration grammar, and function-signature types are excluded so an
# alias like 'type cb = fn(int) -> int' never claims a call.
int struct_value_ctor_ready():
	int c = token[0]
	if (is_ident_start_byte(c) == 0): return 0
	int base = -1
	if (nextc == '.'):
		# 'alias.T(a, b)': the qualified constructor spelling. The
		# lookahead only matches a member that names a type declared in
		# the aliased module with '(' directly after it, so value
		# accesses ('alias.name') fall through to identifier().
		base = import_alias_type_ahead(1)
		if (base < 0): return 0
	else:
		if (nextc != '('): return 0
		base = type_lookup(token)
	if (base < 0): return 0
	if (type_get_pointer_level(base) > 0): return 0
	if (type_is_function_signature(base)): return 0
	if (type_num_args(base) <= 0): return 0
	return 1


# Emit a struct value constructor expression. The temp stays parked on
# the stack (counted in stack_pos) exactly like a struct-returning
# call's return buffer, so every consumer that already handles by-value
# returns — argument sliding, assignment, declaration initializers, the
# 'new' constructor path — handles this the same way. Leaves the
# closing ')' as the current token for primary_expr's trailing
# get_token().
int struct_value_ctor_expr():
	# 'alias.T(a, b)': consume the alias qualifier so the type name is
	# the current token (struct_value_ctor_ready validated the shape)
	if (nextc == '.'):
		get_token()
		expect(c".")
	int base = type_lookup(token)
	get_token()
	return struct_value_ctor_fields(base)


# 'Pair[int](a, b)': a generic record application followed by its
# constructor arguments builds a value like 'T(a, b)'. The name is not
# a generic function or a symbol (those keep their call forms).
int generic_record_ctor_ready():
	if (is_ident_start_byte(token[0]) == 0): return 0
	if (nextc != '['): return 0
	if ((sym_lookup(token) >= 0) || (type_lookup(token) >= 0)): return 0
	if (generic_def_lookup(token, 0) >= 0): return 0
	return generic_def_lookup(token, 1) >= 0


int sum_type_is(int type);   /* grammar/sum_type.w */
int sum_ctor_after_type(int base);


int generic_record_ctor_expr():
	int base = generic_struct_type()
	# 'option[int].some(5)': a generic sum type's variant
	if (peek(c".") && sum_type_is(base)): return sum_ctor_after_type(base)
	return struct_value_ctor_fields(base)


# The constructor's '(' is the current token.
int struct_value_ctor_fields(int base):
	expect(c"(")
	int size = type_get_size(base)
	int words = (size + word_size - 1) >> word_size_log2
	for j in range(words): push_eax()
	stack_pos = stack_pos + words
	lea_eax_esp_plus(0)
	if (type_has_array_field(base)):
		zero_runtime_object(size)
		init_array_field_descriptors(base)
	# Park the temp's address below the buffer while the field
	# initializers run, mirroring the 'new' constructor path.
	push_slot()
	if (peek(c")") == 0):
		int field_index = ctor_field_args(base)
		if (peek(c")") == 0): error(c"')' expected in constructor")
		if ((field_index >= 0) && (field_index != type_num_args(base))):
			diag_part(c"")
			diag_part(type_get_name(base))
			diag_part(c" constructor expects ")
			type_error3(itoa(type_num_args(base)), c" arguments, got ", itoa(field_index))
	pop_eax_slot()
	return type_value(base)


/*
unary-operator
& * + - ! ~

unary-expression
	postfix-expression
	unary-operator unary-expression

Unary operators bind tighter than any binary operator, so -a * b
means (-a) * b and unary operators can stack: !!a, -*p, *&x, ~-a.
*/
int unary_expression_operand();


# Recursion-depth guard (compiler/tokenizer.w): every operand-position
# recursion in the expression grammar -- '(' grouping, call arguments,
# index subscripts, stacked unary operators, cast/constructor/'new'
# arguments, nested container and template-string literals -- descends
# through unary_expression() once per source nesting level while its
# enclosing frames are still on the native stack, so counting entry into
# this one function bounds all of those shapes with a single choke
# point. Ternary chains recurse ABOVE this level (each level's condition
# operand returns before the arms recurse) and carry their own increment
# in grammar/conditional_expr.w, as do flat assignment chains in
# grammar/expression.w; all three sites share this counter, limit and
# message.
int unary_expression():
	expr_nesting_depth = expr_nesting_depth + 1
	if (expr_nesting_depth > 1000): error(c"expression nesting too deep")
	int type = unary_expression_operand()
	expr_nesting_depth = expr_nesting_depth - 1
	return type


int unary_expression_operand():
	int type
	# Most operands are identifiers or literals: when the token starts
	# with an identifier byte (compiler/tokenizer.w's class table), none
	# of the operator spellings below can match, so skip their accept()s.
	int op = ident_byte_class[token[0] & 255] == 0
	if (op && accept(c"&")):
		# A literal has no storage: '&7' used to hand back the literal's
		# value as an address (and the store through it segfaulted)
		if (((token[0] >= '0') && (token[0] <= '9')) || (token[0] == 39)): error(c"cannot take the address of a literal")
		type = unary_expression()
		# A register-resident local has no address: the pre-scan excludes
		# address-taken names, so this is a compiler bug, reported here
		# rather than by the emit() guard at some later instruction
		if (regalloc_note_current()): regalloc_guard_fail()
		# eax already holds the lvalue address; that address is the value
		# here, an untyped word whose pointee an index can still read
		# (grammar/type_check.w, addr_note)
		addr_note(address_pointee_type(type))
		return 3 /* constant */
	else if (op && accept(c"*")):
		type = unary_expression()
		if (verbosity >= 1):
			print_error(itoa(line_number))
			print_error(c": unary * type: ")
			print_error(itoa(type))
			print_error(c", last symbol: ")
			print_error(last_global_declaration)
			print_error(c"\x0a")
		if (witness_active): witness_concrete(type, c"'*'")
		promote(type) /* load the pointer; eax becomes the element's address */
		if (type_get_pointer_level(type) > 0): return type_lookup_previous_pointer(type)
		return 1 /* deref of a plain int: word-sized lvalue */
	else if (op && (peek(c"!!") || peek(c"!"))):
		# The tokenizer scans "!!" as one token; it booleanizes like !(!x)
		int toggle = peek(c"!")
		# In condition context (grammar/cond_branch.w) the operand is
		# in discard position too: the consumer branches on it in the
		# inverted sense instead of this booleanizing it
		int discard = cond_discard_match()
		get_token()
		if (discard):
			cond_discard_arm()
			int base = ctrl_stack_pos
			type = unary_expression()
			if (witness_active): witness_concrete(type, c"a condition")
			cond_negate_pending(base, type, toggle)
			return type_value(bool_type)
		type = unary_expression()
		if (witness_active): witness_concrete(type, c"a condition")
		promote(type)
		if (toggle): alu_test_set(0x94) /* sete */
		else: alu_test_set(0x95) /* setne */
		return type_value(bool_type)
	else if (op && accept(c"~")):
		if (witness_active): witness_operand_note()
		type = unary_expression()
		if (witness_active): witness_binary(type, type, c"~")
		type = promote(type)
		if (type_is_var(type_unqualified(type))): error(c"var operands do not support ~")
		if (type_float_kind(type)): error(c"float operands do not support ~")
		not_eax()
		return integer_result_type(type, 3)
	else if (op && accept(c"-")):
		if (witness_active): witness_operand_note()
		type = unary_expression()
		if (witness_active): witness_binary(type, type, c"-")
		type = promote(type)
		int kind = type_float_kind(type)
		if (kind == 1):
			# Avoid a high-bit literal here: x86 and x64 self-hosts parse it
			# with different signedness, but xor_eax_int32 only needs low bits.
			xor_eax_int32(1 << 31)
			return float32_value_type
		else if (kind == 2):
			btc_rax_63()
			return float64_value_type
		else:
			# '-300' stays a known constant for the conversion checks
			# (grammar/type_check.w) when the operand was a bare literal
			int negated_literal = (type == 3) && const_note_current()
			neg_eax()
			if (negated_literal):
				const_note_value = 0 - const_note_value
				const_note_codepos = codepos
			return integer_result_type(type, 3)
	else if (op && accept(c"+")):
		# unary plus: load the operand's value, no code beyond the promote
		type = unary_expression()
		type = promote(type)
		if (type_float_kind(type) == 2):
			return float64_value_type
		if (type_float_kind(type) == 1):
			return float32_value_type
		return 3
	else if (op && increment_op()):
		# '++x'/'--x' in expression position: '++'/'--' are statements
		# with no value (grammar/increment.w). This also catches the
		# pre-#103 double-unary reading of '++x', which lexes as one
		# token now; spaced '+ +x' / '- -x' still stack as two unaries.
		increment_expression_error()
		return 3
	else if (accept(c"cast")):
		expect(c"(")
		int want = type_name()
		expect(c",")
		int allocator_call = peek(c"malloc")
		int outer_cast = cast_context
		cast_context = 1
		type = expression()
		cast_context = outer_cast
		type = promote(type)
		if (witness_active):
			witness_concrete(want, c"'cast'")
			witness_concrete(type, c"'cast'")
		if (type_num_args(want) > 0): error(c"cannot cast to a struct value")
		# An array/slice operand promotes to a slice VALUE: eax holds the
		# address of the {data, length} descriptor (a T[N] local's 2-word
		# header), not the element data. Casting that to the element's own
		# pointer, to void* or to a word-sized integer decays to the data
		# pointer in coerce_explicit/coerce, but a MISMATCHED pointer
		# target skips the decay and the cast silently addresses the
		# header -- a store through it clobbers the descriptor and crashes
		# far from the bug. Warn instead of changing codegen so the
		# descriptor address keeps a spelling (issue: ai_tooling_next_steps
		# 2026-07-25 protobuf hardening).
		if ((type_get_kind(type_unqualified(type)) == type_kind_slice_value) &
				(type_get_pointer_level(type_unqualified(want)) > 0) &
				(type_decays_to_pointer(want, type) == 0)):
			warning(c"warning: cast of array to pointer addresses the array header, not its data; index or let it decay instead")
		if (cast_malloc_lacks_array_descriptors(want, allocator_call)): warning(cast_malloc_array_warning())
		coerce_explicit(want, type)
		expect(c")")
		# cast(T*, p)[i], cast(T*, p).f and cast(fp*, x)(args) take the
		# ordinary postfix suffixes (grammar/postfix_expr.w)
		return postfix_suffixes(type_value(want), 0, 0)
	else if (accept(c"sizeof")):
		# sizeof(type-name): the type's size in bytes as a compile-time
		# int constant, C-style (issue #434). Struct sizes include
		# padding, pointers are word-sized, so 'malloc(n * sizeof(T))'
		# matches what '&p[n]' indexing strides by. Only type names are
		# accepted: a single-pass compiler cannot size an expression
		# without emitting its code.
		expect(c"(")
		int sized = type_name()
		expect(c")")
		mov_eax_int(type_get_size(sized))
		return 3
	else if (peek(c"new")):
		if (freestanding_mode): error(c"'new' needs the W runtime allocator, which --freestanding excludes")
		get_token()
		# new type-name — allocates sizeof(type) and yields a type*.
		# new type-name ( args ) also initializes the struct's fields from
		# the arguments in declaration order.
		if ((peek(c"map") & (nextc == '[')) | (peek(c"set") & (nextc == '['))):
			int container_type = type_name()
			hash_emit_new_container(container_type)
			if (type_is_map(container_type)):
				# new map[K, V](default): opt-in missing-key default
				# (grammar/hash_builtin.w, issue #327)
				hash_map_default_suffix(container_type)
			return type_value(container_type)
		if (peek(c"list") & (nextc == '[')):
			int list_container_type = type_name()
			list_emit_new_container(list_container_type)
			return type_value(list_container_type)
		int base = -1
		int generic_record = 0
		# 'new alias.T': the qualified type spelling; the member must be
		# a type declared in the aliased module (import_statement.w)
		if (nextc == '.'):
			int new_alias = import_alias_lookup(token)
			if (new_alias >= 0): base = import_alias_type_member(new_alias)
		if (base < 0):
			base = generic_subst_lookup(token)
			# 'new Pair[int]' / 'new Pair[T](...)': a generic record
			# application names its (possibly new) instance, as in a
			# declaration's type_name(); generic_struct_type consumes
			# through the closing ']'
			if ((base < 0) && (nextc == '[') && (generic_def_lookup(token, 1) >= 0)):
				base = generic_struct_type()
				generic_record = 1
			if (base < 0): base = type_lookup(token)
			if (base < 0):
				type_suggest_names(token)
				error3(c"unknown type after new: '", token, c"'")
		if (generic_record == 0): get_token()
		if (accept(c"[")):
			int element_size = type_get_size(base)
			if (element_size <= 0): error(c"cannot allocate array of zero-sized type")
			int len_type = expression()
			promote(len_type)
			if (bounds_mode != 0):
				# eax = requested element count: trap through the
				# runtime helper unless 0 <= count <= the per-type
				# limit (issue #228). The trap block shuffles the
				# count into ebx and the limit into eax, the
				# bounds_trap_call convention; the in-bounds path
				# leaves eax untouched.
				int alloc_limit = 1073741823 / element_size
				int h_in_bounds = be_ctrl_block()
				int h_trap = be_ctrl_block()
				be_bounds_branch(BOUNDS_EAX_NEG, 0, h_trap)
				be_bounds_branch(BOUNDS_EAX_LE_LIMIT, alloc_limit, h_in_bounds)
				be_ctrl_end(h_trap)
				push_eax()
				mov_eax_int(alloc_limit)
				pop_ebx()
				bounds_trap_call(c"__w_alloc_trap")
				be_ctrl_end(h_in_bounds)
			expect(c"]")
			push_slot()

			# __w_new_object(2 * word_size + length * sizeof(base)):
			# zeroed, and an out-of-memory trap instead of a null
			# (structures/w_list.w, issue #530)
			new_object_helper()
			push_slot()
			mov_eax_esp_plus(word_size)
			if (element_size > 1): imul_eax_int32(element_size)
			add_eax_int32(2 * word_size)
			push_slot()
			mov_eax_esp_plus(word_size)
			call_eax()
			drop_slots(2)

			# descriptor.data = descriptor + header
			push_slot()
			add_eax_int32(2 * word_size)
			mov_ebx_esp()
			store_ebx_word()

			# descriptor.length = saved length
			mov_eax_esp_plus(word_size)
			mov_ebx_esp()
			add_ebx_int32(word_size)
			store_ebx_word()

			pop_eax_slot()
			drop_slots(1)
			init_array_element_descriptors(base, 0)
			return type_get_slice_value(base)

		int has_parens = accept(c"(")

		# __w_new_object(size): zeroed memory, never null (issue #530),
		# using the same callee-first stack layout as postfix calls
		new_object_helper()
		push_slot()
		push_slot_int(type_get_size(base))
		mov_eax_esp_plus(1 << word_size_log2)
		call_eax()
		drop_slots(2)
		if (type_has_array_field(base)): init_array_field_descriptors(base)

		if (has_parens):
			if (accept(c")") == 0):
				# Keep the allocation address on the stack while the
				# field initializers run
				push_slot()
				int field_index = ctor_field_args(base)
				# reported while ')' is still the current token, so the
				# diagnostic points at this expression's own line
				if (peek(c")") && (field_index >= 0) && (field_index != type_num_args(base))):
					diag_part(c"new ")
					diag_part(type_get_name(base))
					diag_part(c" expects ")
					type_error3(itoa(type_num_args(base)), c" arguments, got ", itoa(field_index))
				expect(c")")
				pop_eax_slot()

		# eax holds the allocation's address; the expression's type is the
		# pointer to the allocated type, so mismatched stores warn.
		return type_value(type_get_next_pointer(base))
	else: return postfix_expr()
