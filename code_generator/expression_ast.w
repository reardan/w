# A record-returning call owns a caller-provided buffer above its saved
# callee slot. Keep the same allocation order as postfix_expr().
int emit_ast_return_buffer(int type):
	if ((type < 0) || (type_num_args(type) == 0)): return 0
	int words = (type_get_size(type) + word_size - 1) >> word_size_log2
	for j in range(words): push_eax()
	stack_pos = stack_pos + words
	return 1


void emit_ast_map_call(char* helper, int map_slot, int key_slot, int value_slot):
	int s = rt_call_begin(helper)
	push_slot_copy(map_slot)
	push_slot_copy(key_slot)
	if (value_slot): push_slot_copy(value_slot)
	rt_call_end(s)


void emit_expression_ast(expression_ast* tree, int id);

# 1 + the root node of the statement-position tree being emitted (an
# assignment there leaves its value unread), 0 while no such tree is
# open: grammar/expression.w's stmt_context for the '=' visitor, set by
# emit_expression_ast_root.
int ast_statement_root1


# Emitter work arrays outlive diagnostic recovery. As with parse slabs,
# active owners form a stack ordered by their native frame addresses;
# binding at or above an abandoned owner recycles its storage. Retained
# expression views have no parse slab, so emission owns a separate pool.
struct ast_emission_scratch:
	int owner
	int index
	int capacity
	int* words


int ast_emission_scratch_depth
int ast_emission_scratch_total
int ast_emission_scratch_room
int* ast_emission_scratch_pool


void ast_emission_scratch_reserve(ast_emission_scratch* scratch, int used, int extra):
	if ((extra >= 0) && (extra <= scratch.capacity - used)): return
	int room = expression_ast_room(scratch.capacity, used, extra, __word_size__)
	scratch.words = expression_ast_grow_array(scratch.words, used, room)
	scratch.capacity = room


ast_emission_scratch* ast_emission_scratch_bind(int owner, int words):
	while (ast_emission_scratch_depth > 0):
		ast_emission_scratch* top = cast(ast_emission_scratch*, ast_emission_scratch_pool[ast_emission_scratch_depth - 1])
		if (expression_ast_address_below_or_at(top.owner, owner) == 0): break
		ast_emission_scratch_depth = ast_emission_scratch_depth - 1
	int index = ast_emission_scratch_depth
	if (index == ast_emission_scratch_total):
		if (index == ast_emission_scratch_room):
			ast_emission_scratch_room = expression_ast_room(ast_emission_scratch_room, index, 1, __word_size__)
			ast_emission_scratch_pool = expression_ast_grow_array(ast_emission_scratch_pool, index, ast_emission_scratch_room)
		ast_emission_scratch* added = cast(ast_emission_scratch*, expression_ast_allocate(sizeof(ast_emission_scratch)))
		added.index = index
		added.capacity = 0
		added.words = 0
		ast_emission_scratch_pool[index] = cast(int, added)
		ast_emission_scratch_total = index + 1
	ast_emission_scratch* scratch = cast(ast_emission_scratch*, ast_emission_scratch_pool[index])
	scratch.owner = owner
	ast_emission_scratch_depth = index + 1
	ast_emission_scratch_reserve(scratch, 0, words)
	return scratch


void ast_emission_scratch_release(ast_emission_scratch* scratch):
	ast_emission_scratch_depth = scratch.index


# The symbol an assignment target begins at, for the global-write
# effect (compiler/effects.w): the tree's left links lead from the
# target down to its first operand ('g.f[i]' to 'g'). A call's left link
# is its first argument, not what it calls, so the walk stops there, as
# the streaming grammar's first identifier is the callee. -1 when the
# target does not begin at a symbol.
int ast_store_target_symbol(expression_ast* tree, int id):
	while (id >= 0):
		int op = tree.op[id]
		if (op == 'v'):
			if (tree.binding_name[id] >= 0): return -1
			return tree.symbol[id]
		if ((op == 'C') || (op == 'X')): return -1
		id = tree.left[id]
	return -1


# Parallel stores need slots for every pair, but ordinary recursive
# expression emission must not reserve these arrays on every frame.
void emit_ast_parallel(expression_ast* tree, int id):
	expression_is_assignment = 1
	int room = expression_ast_room(0, tree.count, 0, 3 * __word_size__)
	int owner = 0
	ast_emission_scratch* scratch = ast_emission_scratch_bind(cast(int, &owner), room * 3)
	int* lhs_slots = scratch.words
	int* rhs_slots = &lhs_slots[room]
	int* lhs_regs = &rhs_slots[room]
	int entry_stack = stack_pos
	int pair = tree.left[id]
	while (pair >= 0):
		effects_note_store(ast_store_target_symbol(tree, tree.left[pair]))
		emit_expression_ast(tree, tree.left[pair])
		if (pair == tree.left[id]): entry_stack = stack_pos
		# A register-resident target has no address to park (the
		# register lvalue note, grammar/multi_assign.w does the same):
		# remember the register and park a dummy word
		lhs_regs[pair] = 0
		if (regalloc_note_current()): lhs_regs[pair] = regalloc_note_take()
		lhs_slots[pair] = push_slot()
		pair = tree.next_arg[pair]
	pair = tree.left[id]
	while (pair >= 0):
		int rhs = tree.right[pair]
		emit_expression_ast(tree, rhs)
		int got = promote(tree.result_type[rhs])
		coerce(tree.result_type[tree.left[pair]], got)
		rhs_slots[pair] = push_slot()
		pair = tree.next_arg[pair]
	pair = tree.left[id]
	while (pair >= 0):
		mov_eax_esp_plus((stack_pos - rhs_slots[pair]) << word_size_log2)
		if (lhs_regs[pair] != 0): mov_reg_eax(lhs_regs[pair])
		else:
			mov_ebx_esp_plus((stack_pos - lhs_slots[pair]) << word_size_log2)
			assign_store(tree.result_type[tree.left[pair]])
		pair = tree.next_arg[pair]
	pop_to(entry_stack)
	ast_emission_scratch_release(scratch)


# Emit fixed/default arguments and W variadic tails for a saved callee.
# Method calls have already pushed their receiver and start at argument 1.
int emit_ast_direct_arguments(expression_ast* tree, int id, int s, int passed):
	int sym = tree.symbol[id]
	int variadic = sym_w_variadic_fixed_args(sym)
	int element = -1
	if (variadic >= 0): element = type_get_element_type(type_unqualified(sym_param_type(sym, variadic)))
	int variadic_values = 0
	int fixed_words_end = -1
	int arg = tree.left[id]
	int count = passed
	while (arg >= 0):
		int is_tail = (variadic >= 0) && (count >= variadic)
		if (is_tail && (variadic_values == 0)): fixed_words_end = stack_pos
		int arg_stack = stack_pos
		emit_expression_ast(tree, arg)
		int got = promote(tree.result_type[arg])
		int param_type = sym_param_type(sym, count)
		if (is_tail): param_type = element
		if (param_type >= 0): coerce_call_argument(param_type, got)
		safe_owner_move(tree, arg, param_type)
		if (is_tail):
			push_slot()
			variadic_values = variadic_values + 1
		else:
			if (type_is_safe_slice(param_type)): got = param_type
			push_call_argument_at(s, got, stack_pos - arg_stack)
		count = count + 1
		arg = tree.next_arg[arg]
	if (variadic >= 0): finish_w_variadic_arguments(s, fixed_words_end, variadic_values)
	return count


# Walk the completed, decoded scalar tree in source evaluation order.
# Reuse the production backend dispatch and stack accounting; the same
# peepholes, target word size and runtime division behavior still apply.
# The condition-chain twin of logical_and_cond / logical_or_cond
# (grammar/cond_branch.w): every operand is in discard position, each
# but the last branches to the chain's tagged region, the last stays
# pending with the regions for the consumer. Same bytes as the
# streaming grammar: regions emit nothing, and a grouped sub-chain is
# a nested node here exactly where it is a '(' group there.
void emit_cond_chain_ast(expression_ast* tree, int id):
	int is_or = tree.op[id] == 'o'
	int base = ctrl_stack_pos
	int tag = 1
	if (is_or): tag = 2
	int h = be_ctrl_block_tagged(tag)
	int child = tree.left[id]
	int type = -1
	while (child >= 0):
		int next = tree.next_arg[child]
		ast_cond_discard = 1
		emit_expression_ast(tree, child)
		type = tree.result_type[child]
		if (next >= 0): cond_operand_branch(type, h, is_or)
		child = next
	cond_chain_finish(base, type)


# Discard position passes from a node to its first child when that
# child starts at the node's own first token, where the streaming
# grammar's '(' and '!' forwarding can reach it: every postfix and
# binary form, not the prefix operators, casts or assignments.
int cond_ast_forwards(int op):
	if ((op == 'n') || (op == 'p') || (op == '~') || (op == 'K') || (op == 'r') || (op == 'd')): return 0
	if ((op == '=') || (op == 'U')): return 0
	return 1


# Ordinary binary tails have no control regions to open before visiting
# their left operand. Walk the left spine explicitly: its length is not
# expression nesting (a flat sum can contain arbitrarily many terms).
int emit_ast_plain_binary(int op):
	if ((op == '+') || (op == '-') || (op == '*') || (op == '/') || (op == '%')): return 1
	if ((op == 'L') || (op == 'R') || (op == '&') || (op == '|') || (op == '^') || (op == 'l')): return 1
	return (op >= 0x94) && (op <= 0x9f)


void emit_ast_binary_tail(expression_ast* tree, int id):
	int op = tree.op[id]
	int left_type = binary1(tree.result_type[tree.left[id]])
	int left_slot = stack_pos
	emit_expression_ast(tree, tree.right[id])
	int right_type = promote(tree.result_type[tree.right[id]])
	if (op == 'l'):
		operator_emit_binary(left_type, right_type, left_slot, tree.symbol[id], strclone(table + tree.value[id]))
		return
	if ((op == 'L') || (op == 'R')):
		stack_pos = stack_pos - 1
		overflow_arm_shift()
		if (op == 'L'): alu_shl()
		else if (type_is_unsigned_word(left_type)): alu_shr()
		else: alu_sar()
		return
	if ((op == '&') || (op == '|') || (op == '^')):
		pop_ebx_slot()
		if (op == '&'): alu_and()
		else if (op == '|'): alu_or()
		else: alu_xor()
		return
	if (op >= 0x90):
		pop_ebx_slot()
		int cc = op
		int swap = 0
		if ((op == 0x9c) || (op == 0x9e)): swap = 1
		if ((op == 0x9c) || (op == 0x9f)): cc = 0x97
		if ((op == 0x9e) || (op == 0x9d)): cc = 0x93
		int result = 0
		if ((op == 0x94) || (op == 0x95)): result = var_binary_compare_eq(left_type, right_type, op == 0x95)
		else: result = var_binary_compare_order(left_type, right_type, op)
		if ((result == 0) && ((op == 0x94) || (op == 0x95))): result = string_binary_compare_eq(left_type, right_type, op == 0x95)
		if (result == 0): result = float_binary_compare(left_type, right_type, cc, swap)
		if (result == 0):
			if (unsigned_word_operand(left_type, right_type) >= 0): op = setcc_unsigned(op)
			alu_cmp_set(op)
		return
	if (var_binary_operands(left_type, right_type)):
		pop_ebx_slot()
		var_binary_arithmetic(left_type, right_type, op)
		return
	if (binary_float_kind(left_type, right_type)):
		pop_ebx_slot()
		float_binary_arithmetic(left_type, right_type, op)
		return
	if ((op == '+') || (op == '-') || (op == '*')):
		pop_ebx_slot()
		overflow_arm(left_type, right_type)
		if (op == '+'): alu_add()
		else if (op == '-'): alu_sub()
		else: alu_imul()
	else:
		int is_unsigned = unsigned_word_operand(left_type, right_type) >= 0
		if (op == '/'):
			if (is_unsigned): alu_udiv()
			else: alu_idiv()
		else:
			if (is_unsigned): alu_umod()
			else: alu_imod()
		stack_pos = stack_pos - 1


void emit_expression_ast_node(expression_ast* tree, int id, int left_ready);


# These nodes begin by visiting their receiver/left operand with no
# preceding backend effects. Calls with setup before their receiver are
# deliberately excluded; skipping that setup would change evaluation order.
int emit_ast_spine_child(expression_ast* tree, int id):
	int op = tree.op[id]
	if (emit_ast_plain_binary(op)): return tree.left[id]
	if (op == 'z'): return tree.right[id]
	# O7: a subscript an induction pointer addresses has no operands
	if ((op == 'i') && ivopt_live && (ivopt_subscript_register(tree, id) != 0)): return -1
	if ((op == '.') || (op == 'B') || (op == 'i') || (op == 'j') || (op == 'J') || (op == 'Z') || (op == 'M') || (op == 'I') || (op == 'F')): return tree.left[id]
	if ((op == ast_propagate) || (op == ast_list_it) || (op == 'm') || (op == 'q') || (op == ast_nd_read) || (op == ast_nd_index)): return tree.left[id]
	return -1


int emit_ast_spine_discard(int op, int discard):
	if ((op == ast_propagate) || (op == ast_list_it) || (op == 'm') || (op == 'q') || (op == 'z') || (op == ast_nd_read) || (op == ast_nd_index)): return 0
	return discard


void emit_ast_left_spine(expression_ast* tree, int id):
	int owner = 0
	ast_emission_scratch* scratch = ast_emission_scratch_bind(cast(int, &owner), 128)
	int capacity = scratch.capacity / 2
	int* pending = scratch.words
	int count = 0
	int child = emit_ast_spine_child(tree, id)
	int discard = ast_cond_discard
	while (child >= 0):
		if (count == capacity):
			ast_emission_scratch_reserve(scratch, count * 2, 2)
			capacity = scratch.capacity / 2
			pending = scratch.words
		pending[count * 2] = id
		pending[count * 2 + 1] = discard
		count = count + 1
		discard = emit_ast_spine_discard(tree.op[id], discard)
		id = child
		child = emit_ast_spine_child(tree, id)
	ast_cond_discard = discard
	emit_expression_ast_node(tree, id, 0)
	while (count > 0):
		count = count - 1
		ast_cond_discard = pending[count * 2 + 1]
		emit_expression_ast_node(tree, pending[count * 2], 1)
	ast_emission_scratch_release(scratch)


# Nested operands are parser-depth bounded; flat postfix chains use
# the spine walk, including method receivers and indirect callees. Keep
# a defensive backend guard for malformed trees supplied by API callers.
int ast_expression_emit_depth
int ast_expression_root_owner


void emit_expression_ast(expression_ast* tree, int id):
	if (ast_expression_emit_depth >= 4096): error(c"expression emission exceeds safe recursive depth")
	ast_expression_emit_depth = ast_expression_emit_depth + 1
	int child = emit_ast_spine_child(tree, id)
	if ((child >= 0) && (emit_ast_spine_child(tree, child) >= 0)): emit_ast_left_spine(tree, id)
	else: emit_expression_ast_node(tree, id, 0)
	ast_expression_emit_depth = ast_expression_emit_depth - 1


void emit_expression_ast_node(expression_ast* tree, int id, int left_ready):
	int op = tree.op[id]
	# Discard position (grammar/cond_branch.w): consumed here, passed on
	# below only where the streaming grammar would
	int discard = ast_cond_discard
	ast_cond_discard = 0
	# O7 (compiler/ivopt.w): the address an induction pointer holds,
	# noted like any register-based subscript for the load or store
	if ((op == 'i') && (left_ready == 0) && ivopt_live):
		int iv_reg = ivopt_subscript_register(tree, id)
		if (iv_reg != 0):
			addr_form(iv_reg, -1, 1, 0)
			return
	if (emit_ast_plain_binary(op)):
		if (left_ready == 0):
			ast_cond_discard = discard
			emit_expression_ast(tree, tree.left[id])
		emit_ast_binary_tail(tree, id)
		lint_note_operator()
		return
	if (op == ast_propagate):
		int child = tree.left[id]
		if (left_ready == 0): emit_expression_ast(tree, child)
		result_propagate_suffix(tree.result_type[child])
		return
	if (op == ast_forward_generic):
		if (cast(int, generic_forwards) == 0): generic_forwards = new list[generic_forward_record]
		generic_forward_record rec
		rec.name = strclone(&tree.type_names[tree.value[id]])
		rec.args = cast(int, malloc(generic_max_params * __word_size__))
		rec.arg_count = tree.high[id]
		int argument = tree.left[id]
		for i in range(rec.arg_count):
			save_ptr(rec.args + i * __word_size__, tree.value[argument])
			argument = tree.next_arg[argument]
		rec.chain = addr_chain_link(0)
		effects_note_named(rec.name, effect_name_generic, effect_base)
		rec.call_file = strclone(filename)
		rec.call_line = tree.symbol[id]
		generic_forwards.push(rec)
		strcpy(last_identifier, c"$forward generic call$")
		return
	if (op == ast_list_it_value):
		strcpy(last_identifier, c"it")
		be_lea_acc_wstack((stack_pos - tree.it_slot[tree.symbol[id]]) << word_size_log2)
		return
	if (op == ast_list_it):
		int receiver = tree.left[id]
		if (left_ready == 0): emit_expression_ast(tree, receiver)
		int element = type_list_element_type(type_unqualified(tree.result_type[receiver]))
		char* value_fn = c"__w_list_iter_value"
		if (type_num_args(type_unqualified(element)) > 0): value_fn = c"__w_list_addr"
		promote(tree.result_type[receiver])
		int base_stack = stack_pos
		int list_slot = push_slot()
		mov_eax_int(0)
		int cursor_slot = push_slot()
		int keys_slot = push_slot()
		int it_slot = push_slot()
		tree.it_slot[id] = it_slot
		# Reproduce the hidden local's instruction boundary and debugger
		# metadata; its references have already been bound to this node.
		pointer_indirection = 0
		be_notes_reset()
		debug_local_note(c"it", it_slot - 1, 'L', tree.high[id])
		int exit = be_ctrl_block()
		int top = be_ctrl_loop()
		push_slot_copy(cursor_slot)
		load_slot(list_slot)
		add_eax_int32(word_size)
		promote_eax()
		pop_ebx_slot()
		alu_cmp_set(0x9c)
		be_br_zero_discard(exit)
		for_iter_call(value_fn, list_slot, cursor_slot)
		store_stack_var((stack_pos - it_slot) << word_size_log2)
		int body = tree.right[id]
		emit_expression_ast(tree, body)
		promote(tree.result_type[body])
		int key_type = tree.symbol[id]
		int key_size = list_element_slot_size(key_type)
		push_slot()
		list_it_call(c"__w_list_push_lazy", keys_slot, stack_pos, key_size)
		store_stack_var((stack_pos - keys_slot) << word_size_log2)
		drop_slots(1)
		inc_dword_esp_plus((stack_pos - cursor_slot) << word_size_log2)
		be_br(top)
		be_ctrl_end(top)
		be_ctrl_end(exit)
		list_it_call(c"__w_list_or_new", keys_slot, 0, key_size)
		store_stack_var((stack_pos - keys_slot) << word_size_log2)
		int mode = tree.value[id]
		int kind = tree.generic_arity[id]
		if (mode == 1): list_it_call(c"__w_list_filter_keys", list_slot, keys_slot, -1)
		else if ((mode >= 2) && (mode <= 5)): list_it_call(c"__w_list_truth", keys_slot, 0, mode - 2)
		else if ((mode >= 6) && (mode <= 8)):
			char* helper = c"__w_list_sum"
			if (mode == 7): helper = c"__w_list_min"
			if (mode == 8): helper = c"__w_list_max"
			list_it_call(helper, keys_slot, 0, -1)
		else if (mode == 9): list_it_call(c"__w_list_sort_keys", list_slot, keys_slot, kind)
		else if (mode == 10): list_it_call(c"__w_list_sorted_keys", list_slot, keys_slot, kind)
		else if (mode >= 11):
			list_it_call(c"__w_list_best_key", keys_slot, 0, kind | ((mode - 11) << 2))
			push_slot()
			list_it_call(c"__w_list_addr", list_slot, stack_pos, -1)
		pop_to(base_stack)
		return
	if (op == 'E'):
		int base_stack = stack_pos
		int s = template_call_begin(0)
		rt_call_end(s)
		int builder_slot = push_slot()
		int part = tree.left[id]
		int spec = -1
		while (part >= 0):
			if (tree.op[part] == 't'):
				spec = tree.right[part]
				if (tree.high[part] > 0):
					char* saved_token = token
					token = &tree.text[0]
					token = token + tree.value[part]
					template_emit_chunk_append(tree.high[part], builder_slot)
					token = saved_token
			else:
				emit_expression_ast(tree, part)
				int got = promote(tree.result_type[part])
				template_spec_present = 0
				if (spec >= 0):
					template_spec_present = tree.result_type[spec]
					if (template_spec_present):
						template_spec_width = tree.left[spec]
						template_spec_precision = tree.right[spec]
						template_spec_fill = tree.value[spec]
						template_spec_align = tree.high[spec]
						template_spec_type = tree.symbol[spec]
				template_emit_value_append(got, builder_slot)
			part = tree.next_arg[part]
		s = template_call_begin(5)
		push_slot_copy(builder_slot)
		rt_call_end(s)
		pop_to(base_stack)
		return
	if (op == ast_device_builtin):
		int kind = tree.value[id]
		if (kind <= 4): ptx_special_reg(kind)
		else if (kind <= 6):
			int child = tree.left[id]
			emit_expression_ast(tree, child)
			coerce(float32_type, promote(tree.result_type[child]))
			if (kind == 5): ptx_gpu_exp()
			else: ptx_gpu_log()
		else if (kind == 7): ptx_shared_f32(tree.high[id])
		else:
			ptx_barrier()
			mov_eax_int(0)
		return
	if (op == 'k'):
		int kind = tree.value[id]
		if (kind == 7):
			alu_atomic_fence()
			return
		int argument = tree.left[id]
		emit_expression_ast(tree, argument)
		int pointer = promote(tree.result_type[argument])
		if (target_isa != 3): coerce(tree.symbol[id], pointer)
		if ((kind == 5) || (kind == 8)):
			alu_atomic_load(kind == 5)
			return
		push_slot()
		argument = tree.next_arg[argument]
		emit_expression_ast(tree, argument)
		coerce(tree.high[id], promote(tree.result_type[argument]))
		if ((kind == 6) || (kind == 9)):
			pop_ebx_slot()
			alu_atomic_store(kind == 6)
		else if (tree.value[id] == 4):
			push_slot()
			argument = tree.next_arg[argument]
			emit_expression_ast(tree, argument)
			coerce(tree.high[id], promote(tree.result_type[argument]))
			mov_ecx_eax()
			pop_eax()
			pop_ebx()
			stack_pos = stack_pos - 2
			alu_atomic_cas()
		else:
			pop_ebx_slot()
			if (target_isa == 3):
				if (tree.high[id] == float32_type): ptx_atomic_add_f32()
				else: ptx_atomic_int(tree.value[id])
			else: alu_atomic_add()
		return
	if (op == 'Q'):
		int kind = tree.value[id]
		int argument = tree.left[id]
		emit_expression_ast(tree, argument)
		coerce(tree.high[id], promote(tree.result_type[argument]))
		if ((kind >= 7) && (kind < 10)):
			if (kind == 7): alu_popcount32()
			else if (kind == 8): alu_clz32()
			else: alu_ctz32()
			return
		push_slot()
		argument = tree.next_arg[argument]
		emit_expression_ast(tree, argument)
		coerce(tree.high[id], promote(tree.result_type[argument]))
		if ((kind == 2) || (kind == 3)):
			push_slot()
			argument = tree.next_arg[argument]
			emit_expression_ast(tree, argument)
			coerce(tree.symbol[id], promote(tree.result_type[argument]))
			mov_ecx_eax()
			pop_eax()
			pop_ebx()
			stack_pos = stack_pos - 2
			if (kind == 2): alu_mul_wide()
			else: alu_add_carry()
		else:
			pop_ebx_slot()
			if (kind == 1): alu_mul_hi()
			else if (kind == 10): alu_add()
			else if (kind == 11): alu_sub()
			else if (kind == 12): alu_imul()
			else if (kind == 4): alu_shr32()
			else if (kind == 5): alu_rotl32()
			else: alu_rotr32()
		return
	if (op == 'W'):
		# Inference resolved the complete layout before emission, so
		# reserve aggregate storage before evaluating any argument.
		int has_return_buffer = emit_ast_return_buffer(tree.high[id])
		int s = stack_pos
		if (has_return_buffer):
			lea_slot(s)
			push_slot()
		int argument = tree.left[id]
		int position = 0
		while (argument >= 0):
			int arg_stack = stack_pos
			emit_expression_ast(tree, argument)
			int got = promote(tree.result_type[argument])
			if (tree.infer_coercion[argument] == 1): coerce(tree.infer_want[argument], got)
			if (tree.infer_coercion[argument] == 2): coerce_call_argument(tree.infer_want[argument], got)
			int want = type_function_param_type(tree.generic_signature[id], position)
			if (tree.symbol[id] >= 0): want = sym_param_type(tree.symbol[id], position)
			safe_owner_move(tree, argument, want)
			if (type_is_safe_slice(want)): got = want
			push_call_argument_compact(got, stack_pos - arg_stack)
			argument = tree.next_arg[argument]
			position = position + 1
		int sym = tree.symbol[id]
		if (sym >= 0):
			int[8] types
			int count = generic_def_param_count(tree.value[id])
			argument = tree.right[id]
			for i in range(count):
				types[i] = tree.value[argument]
				argument = tree.next_arg[argument]
			char* name = generic_mangle(generic_def_name(tree.value[id]), cast(int, &types[0]), count)
			call_symbol(sym, name)
			free(name)
		elif (direct_generic_ok()): generic_inst_emit_call(tree.generic_instance[id])
		else:
			generic_inst_emit_callee(tree.generic_instance[id])
			call_eax()
		pop_to(s)
		if (has_return_buffer): lea_eax_esp_plus(0)
		safe_foreign_owner_result(tree.high[id])
		last_call_return_type = tree.high[id]
		last_call_end = codepos
		lint_note_call(generic_def_name(tree.value[id]), -1, tree.high[id])
		return
	if (op == ast_generic_reference):
		int sym = tree.symbol[id]
		if (sym >= 0):
			int count = generic_def_param_count(tree.value[id])
			int[8] types
			int argument = tree.right[id]
			for i in range(count):
				types[i] = tree.value[argument]
				argument = tree.next_arg[argument]
			char* name = generic_mangle(generic_def_name(tree.value[id]), cast(int, &types[0]), count)
			strcpy(last_identifier, name)
			if (c_abi_mode): error(c"--c-abi does not support taking the address of a generic function yet")
			sym_emit_value(sym, name)
			free(name)
		else:
			if (c_abi_mode): error(c"--c-abi does not support taking the address of a generic function yet")
			generic_inst_emit_callee(tree.generic_instance[id])
		return
	if (op == 'G'):
		int sym = tree.symbol[id]
		int signature = tree.generic_signature[id]
		int direct = 0
		if (sym >= 0):
			# The symbol table has a stable name immediately before its
			# record, but queued instances already retain their mangling.
			int count = generic_def_param_count(tree.value[id])
			int[8] types
			int argument = tree.right[id]
			for i in range(count):
				types[i] = tree.value[argument]
				argument = tree.next_arg[argument]
			char* name = generic_mangle(generic_def_name(tree.value[id]), cast(int, &types[0]), count)
			strcpy(last_identifier, name)
			# A direct call (unit A4) records the callee instead of
			# materializing and parking it (grammar/stack_slot.w)
			if (direct_callee_ok(sym)): direct = 1
			else: sym_emit_value(sym, name)
			free(name)
		elif (direct_generic_ok()): direct = 2
		else: generic_inst_emit_callee(tree.generic_instance[id])
		int result = tree.high[id]
		int has_return_buffer = emit_ast_return_buffer(result)
		int s = stack_pos
		if (direct == 1): direct_call_record_sym(s, sym)
		elif (direct == 2): direct_call_record(s, 2, tree.generic_instance[id])
		else:
			push_slot()
			direct_call_record(s, 0, 0)
		if (has_return_buffer):
			lea_slot(s)
			push_slot()
		int arg = tree.left[id]
		int count = 0
		while (arg >= 0):
			int arg_stack = stack_pos
			emit_expression_ast(tree, arg)
			int got = promote(tree.result_type[arg])
			int want = -1
			if (sym >= 0): want = sym_param_type(sym, count)
			else: want = type_function_param_type(signature, count)
			if (want >= 0): coerce_call_argument(want, got)
			safe_owner_move(tree, arg, want)
			if (type_is_safe_slice(want)): got = want
			push_call_argument_at(s, got, stack_pos - arg_stack)
			count = count + 1
			arg = tree.next_arg[arg]
		finish_call(4, s, count, sym, 0, result, count, has_return_buffer, -1)
		lint_note_call(generic_def_name(tree.value[id]), sym, result)
		return
	if (op == 'A'):
		emit_ast_parallel(tree, id)
		return
	if ((op == ast_nd_index) || (op == ast_nd_store) || (op == ast_nd_read)):
		int index = id
		if (op == ast_nd_store): index = tree.left[id]
		int receiver = tree.left[index]
		if (left_ready == 0): emit_expression_ast(tree, receiver)
		binary1(tree.result_type[receiver])
		int* park = park_new(stack_pos - 1, tree.high[index] + 1)
		park[2] = stack_pos
		int arg = tree.right[index]
		int i = 3
		while (arg >= 0):
			emit_expression_ast(tree, arg)
			int got = promote(tree.result_type[arg])
			coerce(type_lookup(c"int"), got)
			park[i] = push_slot()
			i = i + 1
			arg = tree.next_arg[arg]
		char* get_name = ndarray_accessor_name_for(tree.value[index], tree.high[index], c"_at")
		sym_lookup(get_name)
		if (op == ast_nd_store):
			expression_is_assignment = 1
			effects_note_store(ast_store_target_symbol(tree, receiver))
			char* set_name = ndarray_accessor_name_for(tree.value[index], tree.high[index], c"_set")
			sym_lookup(set_name)
			int subop = tree.value[id]
			int loaded = tree.result_type[index]
			if (subop):
				park_call(park, get_name, 0)
				loaded = promote(type_value(loaded))
				ers_slot()
			int right = tree.right[id]
			emit_expression_ast(tree, right)
			int got = promote(tree.result_type[right])
			if (subop): got = compound_assign_apply(subop, loaded, got)
			coerce(tree.high[id], got)
			int value_slot = push_slot()
			park_store(park, set_name, value_slot, tree.high[id])
			free(set_name)
		else: park_load(park, get_name)
		free(get_name)
		return
	if ((op == 'm') || (op == 'q') || (op == 'w')):
		int index = id
		if (op == 'w'): index = tree.left[id]
		int receiver = tree.left[index]
		if (left_ready == 0): emit_expression_ast(tree, receiver)
		promote(tree.result_type[receiver])
		int base_stack = stack_pos
		int map_slot = push_slot()
		int key = tree.right[index]
		emit_expression_ast(tree, key)
		int key_type = promote(tree.result_type[key])
		int map_type = tree.value[index]
		coerce(type_map_key_type(map_type), key_type)
		int key_slot = push_slot()
		int element = type_map_value_type(map_type)
		if (op == 'w'):
			expression_is_assignment = 1
			effects_note_store(ast_store_target_symbol(tree, receiver))
			int subop = tree.value[id]
			int loaded = type_value(element)
			if (subop):
				emit_ast_map_call(c"__w_map_get", map_slot, key_slot, 0)
				loaded = promote(loaded)
				ers_slot()
			int right = tree.right[id]
			emit_expression_ast(tree, right)
			int got = promote(tree.result_type[right])
			if (subop): got = compound_assign_apply(subop, loaded, got)
			coerce(element, got)
			int value_slot = push_slot()
			char* helper = c"__w_map_set"
			if ((type_num_args(element) > 0) && (type_num_args(got) > 0)): helper = c"__w_map_set_bytes"
			emit_ast_map_call(helper, map_slot, key_slot, value_slot)
			load_slot(value_slot)
		else:
			char* helper = c"__w_map_get"
			if (type_num_args(element) > 0): helper = c"__w_map_get_addr"
			emit_ast_map_call(helper, map_slot, key_slot, 0)
		pop_to(base_stack)
		return
	if (op == 'O'):
		int type = tree.value[id]
		int list = type_is_list(type)
		int map = type_is_map(type)
		if (list): list_emit_new_container(type)
		else: hash_emit_new_container(type)
		int container_slot = push_slot()
		int entry = tree.left[id]
		while (entry >= 0):
			int base_stack = stack_pos
			int first = tree.left[entry]
			emit_expression_ast(tree, first)
			int got = promote(tree.result_type[first])
			int want = type_set_key_type(type)
			if (list): want = type_list_element_type(type)
			if (map): want = type_map_key_type(type)
			coerce(want, got)
			int first_slot = push_slot()
			if (map):
				int second = tree.right[entry]
				emit_expression_ast(tree, second)
				got = promote(tree.result_type[second])
				coerce(type_map_value_type(type), got)
				int second_slot = push_slot()
				hash_literal_call_map_set(container_slot, first_slot, second_slot, tree.value[entry])
			else if (list):
				char* helper = c"__w_list_push"
				if (tree.value[entry]): helper = c"__w_list_push_bytes"
				int s = rt_call_begin(helper)
				push_slot_copy(container_slot)
				push_slot_copy(first_slot)
				rt_call_end(s)
			else: hash_literal_call_set_add(container_slot, first_slot)
			pop_to(base_stack)
			entry = tree.next_arg[entry]
		pop_eax_slot()
		return
	if (op == 'V'):
		int type = tree.value[id]
		if (type_is_list(type)): list_emit_new_container(type)
		else: hash_emit_new_container(type)
		if (tree.high[id]):
			int base_stack = stack_pos
			int map_slot = push_slot()
			if (tree.high[id] == 3): mov_eax_int(tree.symbol[id])
			else:
				int argument = tree.left[id]
				emit_expression_ast(tree, argument)
				int got = promote(tree.result_type[argument])
				if (tree.high[id] == 1): coerce(type_map_value_type(type), got)
			int value_slot = push_slot()
			int s = rt_call_begin(c"__w_map_set_default")
			push_slot_copy(map_slot)
			push_slot_int(tree.high[id])
			push_slot_copy(value_slot)
			rt_call_end(s)
			load_slot(map_slot)
			pop_to(base_stack)
		return
	if (op == 'Y'):
		int length = tree.left[id]
		emit_expression_ast(tree, length)
		promote(tree.result_type[length])
		int element_size = type_get_size(tree.value[id])
		if (bounds_mode != 0):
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
		push_slot()
		new_object_helper()
		push_slot()
		mov_eax_esp_plus(word_size)
		if (element_size > 1): imul_eax_int32(element_size)
		add_eax_int32(2 * word_size)
		push_slot()
		mov_eax_esp_plus(word_size)
		call_eax()
		drop_slots(2)
		push_slot()
		add_eax_int32(2 * word_size)
		mov_ebx_esp()
		store_ebx_word()
		mov_eax_esp_plus(word_size)
		mov_ebx_esp()
		add_ebx_int32(word_size)
		store_ebx_word()
		pop_eax_slot()
		drop_slots(1)
		init_array_element_descriptors(tree.value[id], 0)
		return
	if (op == 'D'):
		int base = tree.value[id]
		int heap = tree.high[id]
		if (heap):
			new_object_helper()
			push_slot()
			push_slot_int(type_get_size(base))
			mov_eax_esp_plus(word_size)
			call_eax()
			drop_slots(2)
		else:
			int words = (type_get_size(base) + word_size - 1) >> word_size_log2
			for j in range(words): push_eax()
			stack_pos = stack_pos + words
			lea_eax_esp_plus(0)
		if (type_has_array_field(base)):
			# __w_new_object already zeroed heap storage
			if (heap == 0): zero_runtime_object(type_get_size(base))
			init_array_field_descriptors(base)
		if ((heap == 0) || (tree.left[id] >= 0)):
			push_slot()
			int entry_stack = stack_pos
			if (tree.symbol[id]): zero_runtime_object(type_get_size(base))
			int entry = tree.left[id]
			while (entry >= 0):
				int argument = tree.left[entry]
				emit_expression_ast(tree, argument)
				int got = promote(tree.result_type[argument])
				new_store_field(base, tree.value[entry], got, stack_pos - entry_stack)
				safe_owner_move(tree, argument, type_get_field_type_at(base, tree.value[entry]))
				if (stack_pos > entry_stack): pop_to(entry_stack)
				entry = tree.next_arg[entry]
			pop_eax_slot()
		return
	if (op == 'N'):
		int base = tree.value[id]
		new_object_helper()
		push_slot()
		push_slot_int(type_get_size(base))
		mov_eax_esp_plus(word_size)
		call_eax()
		drop_slots(2)
		if (type_has_array_field(base)): init_array_field_descriptors(base)
		return
	if ((op == 'x') && (tree.value[id] >= 2)):
		int kind = tree.value[id]
		int descriptor = 0
		if (kind != 2): descriptor = protobuf_descriptor(tree.high[id])
		if (kind == 5):
			be_addr_slot_emit()
			be_addr_slot_write(codepos - 4, descriptor)
			return
		int base_stack = stack_pos
		int arg = tree.left[id]
		emit_expression_ast(tree, arg)
		promote(tree.result_type[arg])
		if (kind == 2): base_stack = stack_pos
		int arg_slot = push_slot()
		char* helper = c"pb_from_bytes"
		int count = 1
		if (kind == 2):
			descriptor = protobuf_descriptor(tree.high[id])
			helper = c"pb_to_bytes"
		if (kind == 4):
			int length = tree.right[id]
			emit_expression_ast(tree, length)
			promote(tree.result_type[length])
			push_slot()
			helper = c"pb_from_data"
			count = 2
		protobuf_emit_call(helper, descriptor, arg_slot, count)
		pop_to(base_stack)
		return
	if (op == 'x'):
		int descriptor = 0
		if (tree.value[id]): descriptor = json_codec_descriptor(tree.high[id])
		int arg = tree.left[id]
		emit_expression_ast(tree, arg)
		promote(tree.result_type[arg])
		int base_stack = stack_pos
		int arg_slot = push_slot()
		if (tree.value[id] == 0): descriptor = json_codec_descriptor(tree.high[id])
		json_codec_emit_call(tree.value[id], descriptor, arg_slot)
		pop_to(base_stack)
		return
	if (op == 'y'):
		int base_stack = stack_pos
		int helper = tree.value[id]
		int arg = tree.left[id]
		if ((helper == 20) || (helper == 21)):
			emit_expression_ast(tree, arg)
			promote(tree.result_type[arg])
			if (helper == 20): prelude_emit_enum_name(tree.high[id], base_stack)
			else if (tree.high[id]):
				push_slot()
				print_emit_call1(12, stack_pos)
				pop_to(base_stack)
			else:
				add_eax_int32(word_size)
				promote_eax()
			return
		print_call_begin(helper)
		while (arg >= 0):
			emit_expression_ast(tree, arg)
			promote(tree.result_type[arg])
			push_slot()
			if ((helper == 18) && (arg == tree.left[id])):
				push_slot_int(tree.high[id])
				if (tree.next_arg[arg] < 0): push_slot_int(0)
			arg = tree.next_arg[arg]
		if (helper == 19): push_slot_int(tree.high[id])
		rt_call_end(base_stack)
		return
	if (op == 'P'):
		int base_stack = stack_pos
		int arg = tree.left[id]
		if (arg >= 0):
			emit_expression_ast(tree, arg)
			int got = promote(tree.result_type[arg])
			if (type_is_var(type_unqualified(got))): var_emit_to_cstr()
			int value_slot = push_slot()
			if (tree.high[id] == 4): print_emit_call_list(value_slot, tree.symbol[id])
			else: print_emit_call1(tree.high[id], value_slot)
		if (tree.value[id]): print_emit_nl()
		if (arg >= 0): pop_to(base_stack)
		return
	if ((op == 0) || (op == 'c') || (op == 'h')):
		mov_eax_int(tree.value[id])
		return
	if ((op == 's') || (op == 'S')):
		char* bytes = &tree.text[0]
		bytes = bytes + tree.value[id]
		if (op == 's'): be_emit_inline_cstr(tree.high[id], bytes)
		else:
			# The shared descriptor encoder still takes its bytes via
			# token. Decoding/validation already ran at the source token.
			char* saved_token = token
			token = bytes
			emit_utf8_string_descriptor(tree.high[id])
			token = saved_token
		return
	if (op == 'f'):
		sse_kernel_reject()
		if (word_size == 8): mov_rax_int64_halves(tree.value[id], tree.high[id])
		else: mov_eax_int32(tree.value[id])
		return
	if (op == 'z'):
		int receiver = tree.right[id]
		if (left_ready == 0): emit_expression_ast(tree, receiver)
		if (type_num_args(type_real(tree.result_type[receiver])) == 0): promote(tree.result_type[receiver])
		int result = tree.high[id]
		int has_return_buffer = emit_ast_return_buffer(result)
		push_slot()
		int sym = tree.symbol[id]
		int s = rt_call_begin(table + tree.value[id])
		# The receiver's save is the base slot; the return buffer's
		# lowest word sits right below it
		if (has_return_buffer):
			lea_slot(s - 1)
			push_slot()
		load_slot(s)
		int got = tree.call_receiver_type[id]
		coerce(sym_param_type(sym, 0), got)
		push_call_argument(got)
		int count = emit_ast_direct_arguments(tree, id, s, 1)
		finish_call(4, s, count, sym, 0, result, count, has_return_buffer, sym_w_variadic_fixed_args(sym))
		drop_slots(1)
		# finish_call popped all arguments and their temporary buffers
		# to s; removing the saved receiver exposes its buffer again.
		# A scalar method result no longer refers to its temporary
		# by-value receiver, just like a scalar field read. Keep the
		# receiver alive for pointer and aggregate results, which can
		# borrow its storage. In particular a scalar guard must not
		# leave this buffer on every trip around a while back edge.
		int receiver_type = tree.result_type[receiver]
		if (type_is_value(receiver_type) && (type_num_args(type_real(receiver_type)) > 0)):
			if ((result >= 0) && (type_num_args(result) == 0) && (type_get_pointer_level(result) == 0)):
				drop_slots((type_get_size(type_real(receiver_type)) + word_size - 1) >> word_size_log2)
		if (has_return_buffer): lea_eax_esp_plus(0)
		lint_note_call_tail()
		return
	if ((op == 'v') || (op == 'C') || (op == 'X')):
		char* name = table + tree.value[id]
		if (tree.binding_name[id] >= 0): name = &tree.text[tree.binding_name[id]]
		strcpy(last_identifier, name)
		int sym = tree.symbol[id]
		# A streaming assignment whose target holds this group: its
		# first identifier (compiler/effects.w)
		if (effects_target_first == -2):
			effects_target_first = sym
			if (tree.binding_name[id] >= 0): effects_target_first = -1
		# A direct call (unit A4) neither materializes nor parks the
		# callee: the record below stands in for the callee word. A C
		# variadic import's inline ABI path never read the value either.
		int direct = 0
		if ((op == 'C') && (tree.binding_name[id] < 0) && (target_isa != 3)): direct = direct_callee_ok(sym)
		if (tree.binding_name[id] >= 0):
			# Verbose table inspection remains a live compiler trace;
			# actual address lowering uses the operand's owned binding.
			if (verbosity >= 2):
				print_error(name)
				print_error(c": ")
				sym_info(sym)
			# A register-resident local has no stack address: the same
			# register lvalue note sym_emit_value sets
			int reg = regalloc_sym_register(sym)
			if (reg != 0):
				reg_lvalue = reg
				reg_lvalue_end = codepos
				reg_lvalue_sym = sym
			else:
				# O5: an argument's stack word (compiler/regalloc_scan.w)
				if (table[sym + 1] == 'A'): rg_touch = rg_touch + 1
				be_lea_acc_wstack((stack_pos + tree.binding_offset[id]) << word_size_log2)
		else if (target_isa == 3): gpu_sym_get_value(name)
		# --c-abi: a function's name as a value is its System V entry
		else if (c_abi_mode && (op == 'v') && (load_int(table + sym + 10) == 2)): c_abi_function_value(sym, name)
		else if ((direct == 0) && (op == 'C') && c_abi_calls_through_symbol(sym)): c_abi_function_value(sym, name)
		else if (direct == 0): sym_emit_value(sym, name)
		if (op == 'X'):
			int s = stack_pos
			push_slot()
			int arg = tree.left[id]
			int count = 0
			while (arg >= 0):
				emit_expression_ast(tree, arg)
				int got = promote(tree.result_type[arg])
				int want = sym_param_type(sym, count)
				if (want >= 0): coerce_call_argument(want, got)
				push_slot()
				count = count + 1
				arg = tree.next_arg[arg]
			sym_get_value(c"__w_gen_create")
			push_slot()
			mov_eax_esp_plus((count + 1) << word_size_log2)
			push_slot()
			lea_eax_esp_plus(2 << word_size_log2)
			push_slot()
			mov_eax_int(count)
			push_slot()
			mov_eax_esp_plus(3 << word_size_log2)
			call_eax()
			pop_to(s)
			last_call_return_type = tree.high[id]
			last_call_end = codepos
			return
		if (op == 'C'):
			int declared_return = load_int(table + sym + 6)
			if (declared_return == 4): declared_return = -1
			int c_variadic = sym_variadic_fixed_args(sym)
			if (c_variadic >= 0):
				int s = stack_pos
				char* classes = cast(char*, malloc(extern_max_params))
				int* outer_record_types = c_variadic_record_types
				c_variadic_record_types = cast(int*, malloc(extern_max_params * __word_size__))
				int arg = tree.left[id]
				int count = 0
				while (arg >= 0):
					emit_expression_ast(tree, arg)
					int got = promote(tree.result_type[arg])
					classes[count] = push_c_variadic_argument(sym, table + tree.value[id], count, c_variadic, got)
					count = count + 1
					arg = tree.next_arg[arg]
				c_variadic_call_emit(sym, count, classes, declared_return)
				free(classes)
				free(cast(char*, c_variadic_record_types))
				c_variadic_record_types = outer_record_types
				pop_to(s)
				last_call_return_type = declared_return
				last_call_end = codepos
				lint_note_call(0, sym, declared_return)
				return
			int has_return_buffer = emit_ast_return_buffer(declared_return)
			int s = stack_pos
			# The same inlining decision as grammar/postfix_expr.w (unit A5)
			inline_note_call(table + tree.value[id])
			if (direct && inline_call_site_ok(sym)): direct_call_record(s, 4, inline_site_record)
			elif (direct): direct_call_record_sym(s, sym)
			else:
				push_slot()
				direct_call_record(s, 0, 0)
			if (has_return_buffer):
				lea_slot(s)
				push_slot()
			int count = emit_ast_direct_arguments(tree, id, s, 0)
			finish_call(4, s, count, sym, 0, declared_return, count, has_return_buffer, sym_w_variadic_fixed_args(sym))
		return
	int cond_join = -1
	int cond_stub = -1
	int cond_else = -1
	if (discard):
		if ((op == 'a') || (op == 'o')):
			emit_cond_chain_ast(tree, id)
			return
		if ((op == '!') || (op == 'b')):
			int not_base = ctrl_stack_pos
			ast_cond_discard = 1
			emit_expression_ast(tree, tree.left[id])
			cond_negate_pending(not_base, tree.result_type[tree.left[id]], op == '!')
			return
		if (op == '?'):
			# The condition's chain leaves its regions open above these
			# (conditional_expr opens them first for the same reason)
			cond_join = be_ctrl_block()
			cond_stub = be_ctrl_block()
			cond_else = be_ctrl_block()
		if (cond_ast_forwards(op) && (left_ready == 0)): ast_cond_discard = 1
	if (left_ready == 0): emit_expression_ast(tree, tree.left[id])
	int left_type = tree.result_type[tree.left[id]]
	if (op == 'U'):
		expression_is_assignment = 1
		effects_note_store(ast_store_target_symbol(tree, tree.left[id]))
		compound_assign_scalar(tree.value[id], left_type, 1, 1)
		return
	if (op == 'H'):
		int key_type = binary1(left_type)
		int key_slot = stack_pos
		int base_stack = key_slot - 1
		int right = tree.right[id]
		emit_expression_ast(tree, right)
		int container = type_unqualified(promote(tree.result_type[right]))
		int want = type_list_element_type(container)
		if (type_is_map(container)): want = type_map_key_type(container)
		else if (type_is_set(container)): want = type_set_key_type(container)
		if (type_decays_to_pointer(want, key_type)):
			push_slot()
			load_slot(key_slot)
			promote_eax()
			store_stack_var((stack_pos - key_slot) << word_size_log2)
			pop_eax_slot()
		int container_slot = push_slot()
		emit_ast_map_call(ast_expression_contains_helper(tree.value[id]), container_slot, key_slot, 0)
		pop_to(base_stack)
		return
	if (op == 'M'):
		promote(left_type)
		int base_stack = stack_pos
		int receiver_slot = push_slot()
		int first_slot = 0
		int second_slot = 0
		int arg = tree.right[id]
		int method = tree.value[id] & 127
		int count = 0
		while (arg >= 0):
			emit_expression_ast(tree, arg)
			int got = promote(tree.result_type[arg])
			if ((method == 1) || ((method == 3) && (count == 1))): coerce(tree.high[id], got)
			if ((((method >= 11) && (method <= 18)) || (method == 27) || (method == 28)) && (count == 0)): coerce(tree.high[id], got)
			if (((method == 15) || (method == 18)) && (count == 1)): coerce(tree.symbol[id], got)
			int slot = push_slot()
			if (count == 0): first_slot = slot
			else: second_slot = slot
			count = count + 1
			arg = tree.next_arg[arg]
		if ((method == 18) && (second_slot == 0)):
			mov_eax_int(1)
			if (type_float_kind(tree.symbol[id])): coerce(tree.symbol[id], 3)
			second_slot = push_slot()
		if ((method == 18) && type_float_kind(tree.symbol[id])):
			int s = rt_call_begin(c"__w_map_get_or")
			push_slot_copy(receiver_slot)
			push_slot_copy(first_slot)
			push_slot_int(0)
			rt_call_end(s)
			push_slot()
			load_slot(second_slot)
			pop_ebx_slot()
			int value_type = type_value(tree.symbol[id])
			float_binary_arithmetic(value_type, value_type, '+')
			int sum_slot = push_slot()
			emit_ast_map_call(c"__w_map_set", receiver_slot, first_slot, sum_slot)
			load_slot(sum_slot)
			pop_to(base_stack)
			return
		int s = rt_call_begin(ast_expression_method_helper(tree.value[id]))
		push_slot_copy(receiver_slot)
		if (first_slot): push_slot_copy(first_slot)
		if (second_slot): push_slot_copy(second_slot)
		if ((method == 16) || (method == 17)): push_slot_int(tree.high[id])
		if ((method == 20) || (method == 21) || (method == 27) || (method == 28) || (method == 32)): push_slot_int(tree.symbol[id])
		rt_call_end(s)
		pop_to(base_stack)
		return
	if (op == 'F'):
		int has_return_buffer = emit_ast_return_buffer(tree.high[id])
		int s = stack_pos
		push_slot()
		direct_call_record(s, 0, 0)
		if (has_return_buffer):
			lea_slot(s)
			push_slot()
		int signature = tree.value[id]
		int arg = tree.right[id]
		int count = 0
		while (arg >= 0):
			int arg_stack = stack_pos
			emit_expression_ast(tree, arg)
			int got = promote(tree.result_type[arg])
			if (signature >= 0):
				int parameter = type_function_param_type(signature, count)
				coerce_call_argument(parameter, got)
				safe_owner_move(tree, arg, parameter)
				if (type_is_safe_slice(parameter)): got = parameter
			push_call_argument_compact(got, stack_pos - arg_stack)
			count = count + 1
			arg = tree.next_arg[arg]
		int arity = -1
		if (signature >= 0): arity = type_function_param_count(signature)
		finish_call(left_type, s, arity, -1, 0, tree.high[id], count, has_return_buffer, -1)
		return
	if (op == '='):
		expression_is_assignment = 1
		effects_note_store(ast_store_target_symbol(tree, tree.left[id]))
		int subop = tree.value[id]
		if (type_safe_kind(left_type) == 1):
			int left = tree.left[id]
			if ((subop == 0) && (tree.op[left] == '.')):
				# Keep the already evaluated field address across the RHS and
				# recursive drop. Neither receiver nor replacement is replayed.
				regalloc_note_take()
				int address = push_slot()
				emit_expression_ast(tree, tree.right[id])
				int got = promote(tree.result_type[tree.right[id]])
				coerce(left_type, got)
				safe_owner_move(tree, tree.right[id], left_type)
				int replacement = push_slot()
				load_slot(address)
				promote(left_type)
				int remaining = 256
				safe_owner_drop_value(left_type, 0, &remaining)
				load_slot(replacement)
				mov_ebx_esp_plus((stack_pos - address) << word_size_log2)
				assign_store(left_type)
				drop_slots(2)
				return
			if ((subop != 0) || (tree.op[left] != 'v') || (tree.binding_name[left] < 0)):
				error(c"safe: owner assignment requires a plain local or parameter")
			regalloc_note_take()
			int slot = 0 - tree.binding_offset[left]
			emit_expression_ast(tree, tree.right[id])
			int got = promote(tree.result_type[tree.right[id]])
			coerce(left_type, got)
			safe_owner_move(tree, tree.right[id], left_type)
			push_slot()
			safe_owner_drop_slot(slot, left_type)
			pop_eax_slot()
			store_stack_var((stack_pos - slot) << word_size_log2)
			return
		# The statement's own assignment leaves its value unread (R3:
		# the register store may then drop the trailing 'mov eax,R').
		# A parenthesised '(a = b)' is the tree's root but not the
		# statement's own expression() call (tree.high, set by
		# grammar/ast_expression.w's assignment), and keeps the value
		# exactly as the streaming stmt_context does.
		int keep_eax = ((id + 1) != ast_statement_root1) || (tree.high[id] == 0)
		# A register-resident left side (grammar/expression.w's '=',
		# grammar/increment.w's compound form): no parked address, the
		# store is a register move or an in-place 'op R,X'
		int lhs_reg = 0
		if (regalloc_note_current()): lhs_reg = reg_lvalue
		if ((lhs_reg != 0) && (subop == 0)):
			regalloc_note_take()
			emit_expression_ast(tree, tree.right[id])
			int reg_rt = promote(tree.result_type[tree.right[id]])
			coerce(left_type, reg_rt)
			regalloc_reg_store(lhs_reg, keep_eax)
			return
		if (lhs_reg != 0):
			int reg_loaded = promote(left_type)   # mov eax,R
			ers_slot()
			emit_expression_ast(tree, tree.right[id])
			int reg_rt2 = promote(tree.result_type[tree.right[id]])
			reg_rt2 = compound_assign_apply(subop, reg_loaded, reg_rt2)
			coerce(left_type, reg_rt2)
			regalloc_reg_store(lhs_reg, keep_eax)
			return
		# A memory operand on the left (A2): the twin of
		# grammar/expression.w's '=' and grammar/increment.w's
		# compound_assign_scalar, through the same mem_lvalue_* helpers
		int mem_kind = 0
		int mem_size = assign_mem_size(left_type)
		int mem_base = 0
		int mem_index = 0
		int mem_scale = 0
		int mem_disp = 0
		int mem_pos = 0
		int mem_start = 0
		int mem_push_end = 0
		if (mem_size): mem_kind = mem_lvalue_begin(stack_pos)
		if ((mem_kind == 2) && subop): mem_kind = 0
		if (mem_kind):
			mem_base = mem_lv_base
			mem_index = mem_lv_index
			mem_scale = mem_lv_scale
			mem_disp = mem_lv_disp
			mem_pos = mem_lv_pos
			mem_start = mem_lv_start
		int lhs_slot = stack_pos
		if (mem_kind != 1):
			if (subop || (mem_kind == 2)): lhs_slot = ers_slot_keep()
			else: lhs_slot = ers_slot()
			mem_push_end = push_note_end
		int loaded = left_type
		if (subop):
			if (mem_kind == 1): mem_lvalue_renote(mem_base, mem_index, mem_scale, mem_disp)
			loaded = promote(left_type)
			ers_slot()
		emit_expression_ast(tree, tree.right[id])
		int rt = promote(tree.result_type[tree.right[id]])
		if (subop): rt = compound_assign_apply(subop, loaded, rt)
		coerce(left_type, rt)
		if (mem_kind == 1):
			if (subop && (keep_eax == 0) && mem_store_compound(mem_size, mem_base, mem_index, mem_scale, mem_disp, mem_pos, stack_pos)): return
			mem_store_eax(mem_size, mem_base, mem_index, mem_scale, mem_disp, mem_pos, stack_pos, keep_eax == 0)
			return
		int lhs_buried = stack_pos - lhs_slot
		if ((mem_kind == 2) && (lhs_buried == 0)):
			if (mem_store_parked(mem_size, mem_base, mem_index, mem_scale, mem_disp, mem_start, mem_push_end, keep_eax)):
				stack_pos = stack_pos - 1
				return
		if (subop): pop_ebx_slot()
		else if (lhs_buried > 0): mov_ebx_esp_plus(lhs_buried << word_size_log2)
		else: pop_ebx()
		if (type_num_args(left_type) > 0): assign_store_struct(left_type)
		else: assign_store(left_type)
		if ((subop == 0) && (lhs_buried == 0)): stack_pos = stack_pos - 1
		return
	if ((op == 'a') || (op == 'o')):
		promote(left_type)
		int h = be_ctrl_block()
		int child = tree.next_arg[tree.left[id]]
		while (child >= 0):
			if (op == 'a'): be_br_zero(h)
			else: be_br_nonzero(h)
			emit_expression_ast(tree, child)
			promote(tree.result_type[child])
			child = tree.next_arg[child]
		be_ctrl_end(h)
		alu_test_set(0x95)
		return
	if (op == 'K'):
		int got = promote(left_type)
		coerce_explicit(tree.value[id], got)
		return
	if (op == '?'):
		if (cond_pending == 0): promote(left_type)
		int h_join = cond_join
		int h_stub = cond_stub
		int h_else = cond_else
		if (cond_else < 0):
			h_join = be_ctrl_block()
			h_stub = be_ctrl_block()
			h_else = be_ctrl_block()
		cond_branch_consume(h_else, 0)
		emit_expression_ast(tree, tree.right[id])
		int yt = promote(tree.result_type[tree.right[id]])
		be_br(h_stub)
		be_ctrl_end(h_else)
		emit_expression_ast(tree, tree.high[id])
		int nt = promote(tree.result_type[tree.high[id]])
		int decay = tree.value[id]
		if (decay == 1): promote_eax()
		else if (decay == 2): be_br(h_join)
		else if (yt != 3):
			overflow_narrow_off = overflow_narrow_off + 1
			coerce(yt, nt)
			overflow_narrow_off = overflow_narrow_off - 1
		be_ctrl_end(h_stub)
		if (decay == 2): promote_eax()
		be_ctrl_end(h_join)
		lint_note_join()
		return
	if (op == 'r'): return
	if (op == 'd'):
		promote(left_type)
		return
	if (op == '.'):
		if (tree.high[id] > 0): promote(left_type)
		add_eax_int32(tree.value[id])
		if (tree.high[id] < 0):
			promote(tree.symbol[id])
			drop_slots(0 - tree.high[id])
		return
	if (op == 'B'):
		promote(left_type)
		if (tree.value[id]): add_eax_int32(tree.value[id])
		return
	if (op == 'J'):
		promote(left_type)
		int base_stack = stack_pos
		int list_slot = push_slot()
		int start = tree.right[id]
		if (start < 0): mov_eax_int(0)
		else:
			emit_expression_ast(tree, start)
			promote(tree.result_type[start])
		int start_slot = push_slot()
		int end = tree.high[id]
		if (end < 0): mov_eax_int(0)
		else:
			emit_expression_ast(tree, end)
			promote(tree.result_type[end])
		int end_slot = push_slot()
		int s = rt_call_begin(c"__w_list_slice")
		push_slot_copy(list_slot)
		push_slot_copy(start_slot)
		push_slot_copy(end_slot)
		push_slot_int(end >= 0)
		rt_call_end(s)
		pop_to(base_stack)
		return
	if (op == 'Z'):
		promote(left_type)
		push_slot()
		int start = tree.right[id]
		if (start < 0): mov_eax_int(0)
		else:
			emit_expression_ast(tree, start)
			promote(tree.result_type[start])
		push_slot()
		int end = tree.high[id]
		if (end < 0):
			mov_eax_esp_plus(word_size)
			add_eax_int32(word_size)
			promote_eax()
		else:
			emit_expression_ast(tree, end)
			promote(tree.result_type[end])
		push_slot()
		buffer_range_bounds_check()
		buffer_push_range_descriptor(left_type, start < 0)
		return
	if (op == 'j'):
		promote(left_type)
		int base_stack = stack_pos
		int list_slot = push_slot()
		emit_expression_ast(tree, tree.right[id])
		promote(tree.result_type[tree.right[id]])
		int index_slot = push_slot()
		int s = rt_call_begin(c"__w_list_addr")
		push_slot_copy(list_slot)
		push_slot_copy(index_slot)
		rt_call_end(s)
		pop_to(base_stack)
		expression_lhs_readonly = 0
		return
	if (op == 'I'):
		promote(left_type)
		push_slot()
		emit_expression_ast(tree, tree.right[id])
		promote(tree.result_type[tree.right[id]])
		buffer_bounds_check()
		if (tree.value[id] > 1): imul_eax_int32(tree.value[id])
		pop_ebx()
		promote_ebx()
		alu_add()
		stack_pos = stack_pos - 1
		expression_lhs_readonly = 0
		return
	if ((op == 'n') || (op == 'p') || (op == '~') || (op == '!') || (op == 'b')):
		int kind = type_float_kind(promote(left_type))
		if (op == 'n'):
			if (kind == 1): xor_eax_int32(1 << 31)
			else if (kind == 2): btc_rax_63()
			else:
				overflow_arm(left_type, 3)
				neg_eax()
		if (op == '~'): not_eax()
		if (op == '!'): alu_test_set(0x94)
		if (op == 'b'): alu_test_set(0x95)
		return
	if (op == 'i'):
		# Pointer subscript: a register-resident base (the register
		# lvalue note) is added to the scaled index directly, the
		# streaming twin of grammar/postfix_expr.w's '[' (A1,
		# docs/projects/codegen_gap_plan.md §2.1).
		int base_reg = 0
		if (regalloc_note_current()): base_reg = regalloc_note_take()
		else: binary1(left_type)
		int index_start = codepos
		emit_expression_ast(tree, tree.right[id])
		promote(tree.result_type[tree.right[id]])
		# One address from base, index and element size (A2): the
		# address note of code_generator/x86.w, as in the streaming
		# twin; the other ISAs keep the scale-and-add sequence.
		int element_size = tree.value[id]
		if (element_size < 1): element_size = 1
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
		return
	emit_ast_binary_tail(tree, id)


# Emit a tree's root with ast_statement_root1 marking it when the tree
# is a whole statement (grammar/expression.w's stmt_context twin, read by
# the '=' visitor); the outer marker is restored afterwards.
void emit_expression_ast_root(expression_ast* tree, int root):
	int outer_root = ast_statement_root1
	int outer_depth = ast_expression_emit_depth
	int outer_owner = ast_expression_root_owner
	int owner = 0
	# A longjmp can abandon the previous root without restoring its
	# depth. Preserve counters only for a still-live enclosing frame.
	if ((outer_owner == 0) || expression_ast_address_below_or_at(outer_owner, cast(int, &owner))):
		outer_depth = 0
		outer_owner = 0
		outer_root = 0
	ast_expression_root_owner = cast(int, &owner)
	ast_expression_emit_depth = 0
	ast_statement_root1 = 0
	if (tree.whole_expression > 1): ast_statement_root1 = root + 1
	emit_expression_ast(tree, root)
	ast_statement_root1 = outer_root
	ast_expression_emit_depth = outer_depth
	ast_expression_root_owner = outer_owner

# Emit an already prepared expression without advancing its source lexer.
# The grammar completes its virtual terminator and trailing diagnostics.
# S2.5: an AST compile always retains the expression and lowers the retained
# group (retained_emit_lower, code_generator/retained_emit.w; P1.2b: the
# visitor reads the group's columns in place). The temporary parse is
# lowered directly only under --streaming --ast-expressions, which retains
# no forest, or by an in-process caller that sets ast_retain_mode alone (it
# is still noted).
int emit_prepared_expression_ast(expression_ast* tree, int root):
	if (ast_emit_retained_mode):
		retained_init()
		int group = retained_node_count()
		retained_expression_note(tree, root)
		int retained_root = retained_emit_lower(tree, group)
		assert1(retained_root == root)
	else:
		retained_expression_note(tree, root)
		emit_expression_ast_root(tree, root)
	expression_lhs_readonly = tree.readonly
	return tree.result_type[root]
