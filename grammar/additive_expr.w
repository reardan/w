/*
 * additive-expr:
 *         multiplicative-expr
 *         additive-expr + multiplicative-expr
 *         additive-expr - multiplicative-expr
 */

# Pure result typing shared with the production expression AST.
int additive_scalar_result_type(int left_type, int right_type, int op):
	# Pointer arithmetic keeps the pointer's type (as a value: eax holds
	# the computed pointer itself), so a later dereference or index knows
	# the element width instead of falling back to a word-sized deref /
	# byte-sized index. The offset stays a raw byte offset either way.
	# Pointer minus pointer is a plain integer difference.
	int left_level = type_get_pointer_level(type_unqualified(left_type))
	int right_level = type_get_pointer_level(type_unqualified(right_type))
	if ((left_level > 0) && (right_level == 0)): return type_value(type_unqualified(left_type))
	if ((op == '+') && (right_level > 0) && (left_level == 0)):
		return type_value(type_unqualified(right_type))
	return integer_result_type(left_type, right_type)


# Shared lowering for + and -: try the operator-overload layer, then
# the var layer, then the float layer, then fall back to the integer
# ALU.
int additive_op(int type, int op, int base):
	int left_type = binary1(type)
	int left_slot = stack_pos
	int right_type = promote(multiplicative_expr())
	# A struct-value operand dispatches to a user operator definition
	# (grammar/operator_overload.w); it consumes the pushed left word
	# in place, so only take it into ebx on the ordinary path.
	int overload_type = operator_overload_binary(left_type, right_type, op, left_slot, base)
	if (overload_type):
		return overload_type
	pop_ebx_slot()
	int result_type = var_binary_arithmetic(left_type, right_type, op)
	if (result_type == 0): result_type = float_binary_arithmetic(left_type, right_type, op)
	if (result_type):
		return result_type
	if (op == '+'): alu_add()
	else: alu_sub()
	return additive_scalar_result_type(left_type, right_type, op)


int additive_expr():
	# Below any temporaries the left operand leaks: an operator
	# definition's call is their last reader (operator_emit_binary)
	int base = stack_pos
	int type = multiplicative_expr()
	while (1):
		if (accept(c"+")): type = additive_op(type, '+', base)

		else if (accept(c"-")): type = additive_op(type, '-', base)

		else:
			return type
