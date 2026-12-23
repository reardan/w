/*
 * conditional-expr (C-style ternary, docs/projects/golf_ergonomics.md):
 *         logical-or-expr
 *         logical-or-expr ? expression : conditional-expr
 *
 * The postfix '?' on wresult[T]* operands binds tighter and is claimed
 * by postfix_expr before this layer ever sees the token, so ternaries
 * and error propagation coexist. The else arm recurses into this layer,
 * making chained conditionals right-associative like C.
 *
 * The then arm decides the result type (an untyped constant arm defers
 * to the else arm); the else arm is coerced to it inside its own branch,
 * before the join point, so both paths deliver the same representation.
 * One exception mirrors that coercion the other way: an array/slice
 * value in the then arm decays to an else arm's pointer type (or, when
 * the else arm is a bare constant, to its own element pointer) through
 * a stub spliced in after the else arm, since the then arm's code is
 * already emitted when the else arm's type becomes known. An array/
 * slice value in the else arm likewise decays against a constant then
 * arm, so the join never carries a slice-value type whose constant path
 * would be read through by an outer decay load.
 *
 * This file is compiled by the committed seed: only seed-understood
 * syntax here.
 */

int expression();


# 1 for the promote() pseudo-types whose value already sits in eax with
# a representation of its own (floats, strings, vars, slices): those must
# not be re-encoded with type_value().
int conditional_arm_is_value(int t):
	if ((t == 3) || (t == 4)): return 1
	if ((t == float32_value_type) || (t == float64_value_type)): return 1
	if ((t == string_value_type) || (t == string_literal_type) || (t == var_value_type)): return 1
	if (type_get_kind(t) == type_kind_slice_value): return 1
	return 0


# A struct-returning call leaves its return buffer on the stack (the
# arm's value is its address), so the two arms can end at different
# stack depths: 'c ? a : f(b)' pushes words on the else path only. The
# arm that left fewer words pushes filler words (eax, which holds its
# value, is untouched) so both paths reach the join at the same depth.
void conditional_pad(int words):
	while (words > 0):
		push_eax()
		words = words - 1


# Ends the then arm's stub region, padding the then path by words first
# (the else path jumps over the padding to the join).
void conditional_then_stub(int h_join, int h_stub, int words):
	if (words > 0): be_br(h_join)
	be_ctrl_end(h_stub)
	conditional_pad(words)


int conditional_expr():
	# In condition context (grammar/cond_branch.w) the condition's chain
	# leaves its regions open above ours, so the three regions below are
	# opened first; without a '?' they are empty and join the chain's
	# pending set, which drops them.
	int discard = cond_discard_match()
	int base = ctrl_stack_pos
	int h_join = -1
	int h_stub = -1
	int h_else = -1
	if (discard):
		h_join = be_ctrl_block()
		h_stub = be_ctrl_block()
		h_else = be_ctrl_block()
	int type = logical_or_expr()
	if (peek(c"?") == 0):
		if (discard):
			if (cond_pending == 0): error(c"internal error: condition chain left nothing pending")
			cond_pending_base = base
		return type
	get_token() /* consume '?' */
	# Recursion-depth guard (compiler/tokenizer.w): ternary chains recurse
	# this layer directly -- the then arm through expression(), the else
	# arm through conditional_expr() -- and each level's condition operand
	# has already returned by this point, so unary_expression()'s entry
	# guard never sees the chain grow. Count each open ternary here
	# instead; same counter, limit and message as the operand-level guard.
	expr_nesting_depth = expr_nesting_depth + 1
	if (expr_nesting_depth > 1000): error(c"expression nesting too deep")
	if (cond_pending == 0): promote(type)
	# Three regions: h_join ends at the join point, h_stub ends where the
	# then arm's code resumes (usually also the join, but a decay stub can
	# be spliced in below once the else arm's type is known), h_else ends
	# where the else arm starts.
	if (discard == 0):
		h_join = be_ctrl_block()
		h_stub = be_ctrl_block()
		h_else = be_ctrl_block()
	cond_branch_consume(h_else, 0)
	int arm_base = stack_pos
	int then_type = expression()
	# '(c ? &a : &b)[i]' keeps the arms' common pointee (addr_note)
	int then_pointee = -1
	if (then_type == 3): then_pointee = addr_note_current()
	then_type = promote(then_type)
	int then_words = stack_pos - arm_base
	expect(c":")
	be_br(h_stub)
	be_ctrl_end(h_else)
	# the else path starts without the then arm's words
	stack_pos = arm_base
	int else_type = conditional_expr()
	int else_pointee = -1
	if (else_type == 3): else_pointee = addr_note_current()
	else_type = promote(else_type)
	int arm_words = stack_pos - arm_base
	int then_pad = 0
	if (then_words > arm_words): conditional_pad(then_words - arm_words)
	else: then_pad = arm_words - then_words
	if (then_words > arm_words): arm_words = then_words
	# An untyped constant then-arm takes the else arm's type ('c ? 1 : x')
	int result = then_type
	int then_is_slice_value = type_get_kind(type_unqualified(then_type)) == type_kind_slice_value
	int else_is_slice_value = type_get_kind(type_unqualified(else_type)) == type_kind_slice_value
	if (then_type == 3):
		result = else_type
		if (else_is_slice_value):
			# 'c ? 0 : arr': the constant arm is already a bare word (a
			# null pointer, usually), so decay the array/slice arm to its
			# element pointer in-branch. A joined slice-value type would
			# make an outer decay load read through the constant.
			promote_eax()
			result = type_get_next_pointer(type_unqualified(type_get_element_type(type_unqualified(else_type))))
		# The then arm resumes directly at the join (an empty stub region)
		conditional_then_stub(h_join, h_stub, then_pad)
	else if (type_decays_to_pointer(else_type, then_type) | (then_is_slice_value & (else_type == 3))):
		# 'c ? arr : ptr' joins at the else arm's pointer type,
		# 'c ? arr : 0' at the element pointer. The then arm's code is
		# already emitted, so end its region at a stub that loads the
		# descriptor's first word (the data pointer); the else path
		# jumps over the stub to the join point.
		result = else_type
		if (else_type == 3):
			result = type_get_next_pointer(type_unqualified(type_get_element_type(type_unqualified(then_type))))
		be_br(h_join)
		be_ctrl_end(h_stub)
		promote_eax()
		conditional_pad(then_pad)
	else:
		# Convert the else value to the then arm's representation while
		# still on the else path, ahead of the join point; the then arm
		# resumes directly at the join (an empty stub region)
		overflow_narrow_off = overflow_narrow_off + 1
		coerce(then_type, else_type)
		overflow_narrow_off = overflow_narrow_off - 1
		conditional_then_stub(h_join, h_stub, then_pad)
	int arms_compatible = types_compatible(type_real(result), type_real(else_type))
	if (arms_compatible == 0):
		# 'c ? ptr : arr': coerce just decayed the else arm in-branch
		arms_compatible = type_decays_to_pointer(type_real(result), type_real(else_type))
	if (arms_compatible == 0): warn_type_mismatch(c"conditional arms", then_type, else_type)
	be_ctrl_end(h_join)
	lint_note_join()
	stack_pos = arm_base + arm_words
	expr_nesting_depth = expr_nesting_depth - 1
	if ((then_pointee >= 0) && (then_pointee == else_pointee) && (result == 3)): addr_note(then_pointee)
	# Only a join of two literals keeps the literal's char* decay
	if ((result == string_literal_type) && (else_type != string_literal_type)):
		result = string_value_type
	if (conditional_arm_is_value(result)):
		return result
	if (type_is_value(result)):
		return result
	# Structs stay by-address (the promote convention); scalars become
	# rvalues so the ternary result is never an assignment target
	if (type_num_args(type_real(result)) > 0):
		return result
	return type_value(type_real(result))
