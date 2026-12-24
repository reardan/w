/*
 * equality-expr:
 *         relational-expr
 *         equality-expr == relational-expr
 *         equality-expr != relational-expr
 */

# fn_name(ebx, eax) for an always-imported runtime helper (the
# auto-imported container runtime); the result stays in eax.
void emit_runtime_call_ebx_eax(char* fn_name):
	int base_stack = stack_pos
	int right_slot = push_slot()
	mov_eax_ebx()
	int left_slot = push_slot()
	int s = rt_call_begin(fn_name)
	push_slot_copy(left_slot)
	push_slot_copy(right_slot)
	rt_call_end(s)
	pop_to(base_stack)


# == / != on two string operands (variables, literals, f-strings)
# compare contents: __w_string_equal (structures/hash_table.w, always
# imported) is null-safe, a null descriptor equals only null. A string
# against anything else (the constant 0 of a null check, a char*) keeps
# the word comparison. Left operand in ebx, right in eax. Returns the
# bool value type, or 0 when the operands are not both strings.
int string_binary_compare_eq(int left_type, int right_type, int negate):
	if ((type_is_string(type_unqualified(left_type)) && type_is_string(type_unqualified(right_type))) == 0):
		return 0
	emit_runtime_call_ebx_eax(c"__w_string_equal")
	if (negate):
		alu_test_set(0x94) /* sete: invert the 0/1 result */
	return type_value(bool_type)


# Shared lowering for == and !=: cc is the sete/setne byte used by the
# float and integer layers; negate tells the var layer to invert the
# __w_var_eq result for !=.
int equality_op(int type, int negate, int cc, int base, int op_line_number, int op_diag_line, int op_diag_column):
	int left_type = binary1(type)
	int left_slot = stack_pos
	int right_type = promote(relational_expr())
	# A struct-value operand dispatches to the user's operator==
	# (grammar/operator_overload.w; '!=' derives from it), which consumes
	# the pushed left word in place. Struct values are used by address,
	# so with no definition the word comparison below would compare
	# where the two structs live, not their fields: an error (#532).
	int overload_type = operator_overload_compare(left_type, right_type, cc, left_slot, base, op_line_number, op_diag_line, op_diag_column)
	if (overload_type):
		return overload_type
	pop_ebx_slot()
	int result_type = var_binary_compare_eq(left_type, right_type, negate)
	if (result_type == 0): result_type = string_binary_compare_eq(left_type, right_type, negate)
	if (result_type == 0): result_type = float_binary_compare(left_type, right_type, cc, 0)
	if (result_type):
		return result_type
	alu_cmp_set(cc)
	return type_value(bool_type)


int equality_expr():
	# Below any temporaries the left operand leaks: an operator
	# definition's call is their last reader (operator_emit_binary)
	int base = stack_pos
	int type = relational_expr()
	while (1):
		int op_line_number = line_number
		int op_diag_line = diag_token_line
		int op_diag_column = diag_token_column
		if (accept(c"==")):
			type = equality_op(type, 0, 0x94, base, op_line_number, op_diag_line, op_diag_column) /* sete */

		else if (accept(c"!=")):
			type = equality_op(type, 1, 0x95, base, op_line_number, op_diag_line, op_diag_column) /* setne */

		else:
			return type
