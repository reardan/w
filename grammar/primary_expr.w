int expression();
int ast_expression_try(int group_offset);
int struct_value_ctor_ready(); /* defined in unary_expression */
int struct_value_ctor_expr(); /* defined in unary_expression */
int generic_record_ctor_ready(); /* defined in unary_expression */
int generic_record_ctor_expr(); /* defined in unary_expression */
int sum_ctor_ready(); /* grammar/sum_type.w */
int sum_ctor_expr();
int protobuf_to_proto_expr(); /* defined in protobuf_builtin */
int protobuf_from_proto_expr(); /* defined in protobuf_builtin */
int protobuf_descriptor_expr(); /* defined in protobuf_builtin */
int hash_literal_type


void hash_literal_call_map_set(int container_slot, int key_slot, int value_slot, int value_is_struct):
	char* fn = c"__w_map_set"
	if (value_is_struct): fn = c"__w_map_set_bytes"
	int s = rt_call_begin(fn)
	push_slot_copy(container_slot)
	push_slot_copy(key_slot)
	push_slot_copy(value_slot)
	rt_call_end(s)


void hash_literal_call_set_add(int container_slot, int key_slot):
	int s = rt_call_begin(c"__w_set_add")
	push_slot_copy(container_slot)
	push_slot_copy(key_slot)
	rt_call_end(s)


void hash_literal_parse_map_entry(int container_type, int container_slot):
	int base_stack = stack_pos
	int key_type = type_map_key_type(container_type)
	int value_type = type_map_value_type(container_type)
	int got_key_type = parse_coerced(key_type, c"map literal key")
	int key_slot = push_slot()
	expect(c":")
	int got_value_type = parse_coerced(value_type, c"map literal value")
	int value_slot = push_slot()
	int value_is_struct = (type_num_args(value_type) > 0) & (type_num_args(type_real(got_value_type)) > 0)
	hash_literal_call_map_set(container_slot, key_slot, value_slot, value_is_struct)
	pop_to(base_stack)


void hash_literal_parse_set_entry(int container_type, int container_slot):
	int base_stack = stack_pos
	int key_type = type_set_key_type(container_type)
	int got_key_type = parse_coerced(key_type, c"set literal key")
	int key_slot = push_slot()
	hash_literal_call_set_add(container_slot, key_slot)
	pop_to(base_stack)


int hash_typed_literal():
	if (((peek(c"map") & (nextc == '[')) == 0) & ((peek(c"set") & (nextc == '[')) == 0)): return 0
	int container_type = type_name()
	if ((type_is_map(container_type) == 0) & (type_is_set(container_type) == 0)): return 0
	expect(c"{")
	hash_emit_new_container(container_type)
	int container_slot = push_slot()
	if (peek(c"}") == 0):
		if (type_is_map(container_type)):
			hash_literal_parse_map_entry(container_type, container_slot)
		else: hash_literal_parse_set_entry(container_type, container_slot)
		while (accept(c",")):
			if (peek(c"}")): break
			if (type_is_map(container_type)):
				hash_literal_parse_map_entry(container_type, container_slot)
			else: hash_literal_parse_set_entry(container_type, container_slot)
	if (peek(c"}") == 0): error(c"'}' expected in hash literal")
	pop_eax_slot()
	hash_literal_type = type_value(container_type)
	return 1

/*
 * primary-expr:
 *     identifier
 *     constant
 *     ( expression )
 */
int primary_expr():
	int type
	int new_type
	# Where a '(' group would start (compiler/lint.w, assign-in-condition)
	int group_offset = token_start_offset
	# Serial of this primary's first token (direct_callee_keep)
	int start_serial = token_serial
	# Float literal (must run before int_literal, which only checks the first
	# character before decoding the whole token)
	int literal_type = float_literal()
	if (literal_type): type = literal_type

	# Bool literals
	else if (peek(c"true")):
		flow_true_serial = token_serial
		mov_eax_int(1)
		type = type_value(bool_type)

	else if (peek(c"false")):
		mov_eax_int(0)
		type = type_value(bool_type)

	# Integer literal
	else if (int_literal()):
		type = 3 /* constant */

	# Compile-time constant: the target's word size in bytes (4 or 8),
	# baked in when the enclosing file is compiled
	else if (peek(c"__word_size__")):
		mov_eax_int(word_size)
		type = 3 /* constant */

	# Compile-time constant: the target instruction set (0 = x86 family,
	# 1 = arm64). Runtime code that must diverge per ISA reads this, e.g.
	# the generator context switch saves a different register set.
	else if (peek(c"__target_isa__")):
		mov_eax_int(target_isa)
		type = 3 /* constant */

	else if (utf8_string_literal()): type = string_value_type

	else if (c_char_pointer_literal()): type = type_value(type_lookup_pointer(c"char", 1))

	# "..." and f"..." literals decay to char* (string_literal_type)
	else if (template_string_literal()): type = string_literal_type

	else if (hash_typed_literal()): type = hash_literal_type

	else if (list_typed_literal()): type = list_literal_type

	else if (peek(c"to_json") & (nextc == '(')): type = json_to_json_expr()

	else if (peek(c"from_json") & (nextc == '(')): type = json_from_json_expr()

	# Protobuf message builtins (grammar/protobuf_builtin.w); a user
	# symbol of the same name keeps the call meaning.
	else if (peek(c"to_proto") & (nextc == '(') & (sym_lookup(c"to_proto") < 0)):
		type = protobuf_to_proto_expr()

	else if (peek(c"from_proto") & (nextc == '(') & (sym_lookup(c"from_proto") < 0)):
		type = protobuf_from_proto_expr()

	else if (peek(c"proto_descriptor") & (nextc == '(') & (sym_lookup(c"proto_descriptor") < 0)):
		type = protobuf_descriptor_expr()

	# Polymorphic print/println builtin (grammar/print_builtin.w)
	else if (peek(c"print") & (nextc == '(')): type = print_builtin_expr(0)

	else if (peek(c"println") & (nextc == '(')): type = print_builtin_expr(1)

	# input()/read_all()/ints() prelude helpers, import-free unless a
	# user symbol shadows the name (grammar/print_builtin.w)
	else if (prelude_input_ready()): type = prelude_input_expr()

	# max/min/abs/len prelude math helpers, shadowed the same way
	# (grammar/print_builtin.w)
	else if (prelude_math_ready()): type = prelude_math_expr()

	# mul_hi/mul_wide/add_carry 32-bit limb intrinsics, shadowed the same
	# way by user symbols (grammar/limb_builtin.w)
	else if (limb_builtin_ready()): type = limb_builtin_expr()

	# shr/rotl/rotr/popcount/clz/ctz bit-manipulation intrinsics,
	# shadowed the same way by user symbols (grammar/bit_builtin.w)
	else if (bit_builtin_ready()): type = bit_builtin_expr()

	# thread_idx/block_idx/block_dim/grid_dim, device (PTX) bodies only,
	# shadowed the same way by user symbols (grammar/gpu_builtin.w)
	else if (gpu_builtin_ready()): type = gpu_builtin_expr()

	# atomic_add/atomic_min/atomic_max gpu atomics, shadowed the same
	# way by user symbols (grammar/atomic_builtin.w)
	else if (atomic_builtin_ready()): type = atomic_builtin_expr()

	# gpu_exp/gpu_log device transcendentals, shadowed the same way by
	# user symbols (grammar/gpu_math_builtin.w)
	else if (gpu_math_builtin_ready()): type = gpu_math_builtin_expr()

	# gpu_shared_f32/gpu_barrier shared-memory builtins, shadowed the
	# same way by user symbols (grammar/gpu_shared_builtin.w)
	else if (gpu_shared_builtin_ready()): type = gpu_shared_builtin_expr()

	# Sum type construction: 'shape.circle(r)', 'shape.empty' or a bare
	# variant name (grammar/sum_type.w)
	else if (sum_ctor_ready()): type = sum_ctor_expr()

	# Generic function instantiation: 'max[int](...)'
	else if (generic_call_ready()): type = generic_call_expr()

	# Generic record value constructor: 'Pair[int](a, b)'
	else if (generic_record_ctor_ready()): type = generic_record_ctor_expr()

	# 'name[...' where nothing knows the name: speculatively a call to a
	# generic defined later in the file (or a later import); resolved -
	# or reported - at the end-of-compilation drain
	else if (generic_forward_call_ready()): type = generic_forward_call_expr()

	# Struct value constructor: 'T(a, b)' where T names a struct type
	# builds the value in a stack temp (grammar/unary_expression.w)
	else if (struct_value_ctor_ready()): type = struct_value_ctor_expr()

	# An inferred generic alias call may return a value-encoded type
	# (negative), so it cannot use identifier()'s nonnegative sentinel.
	else if ((nextc == '.') && (import_alias_lookup(token) >= 0)):
		type = import_alias_member(import_alias_lookup(token))

	# Identifier
	else if ((new_type = identifier()) >= 0) {
		type = new_type
	}
	# ( expression )
	else if (accept(c"(")) {
		lint_condition_group(group_offset)
		# A group in discard position passes it on to its expression
		# (grammar/cond_branch.w): '(a || b) && c' branches per operand
		if (cond_discard_mark == group_offset + 1): cond_discard_arm()
		# Recursion-depth guard: '(' grouping re-enters expression() while
		# this primary_expr and its enclosing operand frames are still on
		# the native stack, and the descent back down to the nested
		# operand passes through unary_expression() -- whose entry guard
		# (grammar/unary_expression.w) counts it, one shared choke point
		# for every operand-position recursion. No separate counter here:
		# a second increment would double-count each paren level and halve
		# the effective limit.
		int outer_group = direct_callee_group
		direct_callee_group = start_serial
		type = -1
		if (ast_expressions_mode): type = ast_expression_try(group_offset)
		if (type == -1): type = expression()
		direct_callee_group = outer_group
		if (peek(c")") == 0): error(c"No closing parenthesis")
	}
	# char literal e.g. 'c', '\n', '\x41' or 'é' (value = Unicode codepoint);
	# grammar/string_literal.w decodes and validates the token
	else if (token[0] == 39):
		int char_value = char_literal_value()
		mov_eax_int(char_value)
		const_note(char_value)
		lit_note(char_value, 0)
		type = 3 /* constant */

	else if (char_pointer_literal()): type = string_literal_type

	else: error2(c"Could not find a valid primary expression, token: ", token)

	get_token()
	# A noted direct callee (grammar/identifier.w, grammar/generic.w)
	# that no call suffix will consume is an ordinary function value
	if (direct_callee_current()):
		if (direct_callee_keep(start_serial) == 0): direct_callee_materialize_value()
	return type
