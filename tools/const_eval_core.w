/*
The evaluator of the compile-time evaluation prototype
(docs/projects/compile_time_evaluation.md, unit S1 of
docs/projects/rattle_gap_plan.md).

It interprets the whole-function tree that
grammar/ast_function_record.w records (function_ast.owned_body, the
function_node_ast kinds of compiler/function_record_ast.w) for a NAMED
target word size, on any host. That is the point of the prototype: the
compiler that evaluates a constant may be a 32-bit program building a
64-bit target or the reverse, and the value must be the one the target
computes.

Value model. A value is eight ints, each a byte 0..255, least significant
first: the 64-bit two's complement sign extension of the target's word.
No arithmetic here depends on the host's int being 32 or 64 bits: sums
and products of bytes stay far below 2^31. After every operation the
result is cut to the target word (ce_fit) and sign-extended again, which
is the wraparound the target's add, sub and imul perform. Under
--overflow=trap a cut that loses bits is an error instead, as the same
operation would trap at run time.

	+ - *      wrap at the word, or fail under trap
	/ %        truncate toward zero like idiv; a zero divisor fails;
	           INT_MIN / -1 wraps to INT_MIN (--div-check=on) or fails
	           under trap; INT_MIN % -1 is 0
	< > <= >= == !=   signed, 1 or 0
	&& || !    short-circuit, 1 or 0

Every node visited costs one step. Running out of steps is an error, so
evaluation always ends.

This file has no driver and prints nothing: tools/wconsteval.w feeds it
recorded functions. It is written in syntax the pinned seed accepts, so it
could move into compiler/ as it is.
*/
import compiler.function_record_ast


const int ce_ok = 0
const int ce_fail_steps = 1
const int ce_fail_divide = 2
const int ce_fail_overflow = 3
const int ce_fail_no_return = 4
const int ce_fail_node = 5


struct ce_state:
	int word        # the target's word size in bytes: 4 or 8
	int trap        # 1: --overflow=trap, an overflow fails the evaluation
	int steps       # steps left
	int steps_used
	int failure     # ce_ok, or the first ce_fail_* reached
	int fail_line   # 0-based source line of the failing node
	int fail_op     # its operator, when it has one
	function_body_ast* body
	int* slots      # parameters, then locals: 8 ints each
	int* result


char* ce_failure_text(int failure):
	if (failure == ce_fail_steps): return c"step limit exceeded"
	if (failure == ce_fail_divide): return c"division by zero"
	if (failure == ce_fail_overflow): return c"integer overflow"
	if (failure == ce_fail_no_return): return c"function ended without a return"
	if (failure == ce_fail_node): return c"construct the evaluator does not support"
	return c"no failure"


/* ---- values ---- */

# n is a host int; an arithmetic shift fills with the sign on either host.
void ce_set_int(int* v, int n):
	int i = 0
	while (i < 8):
		v[i] = n & 255
		n = n >> 8
		i = i + 1


void ce_copy(int* dst, int* src):
	int i = 0
	while (i < 8):
		dst[i] = src[i]
		i = i + 1


int ce_is_negative(int* v):
	return v[7] >= 128


int ce_is_zero(int* v):
	int i = 0
	while (i < 8):
		if (v[i] != 0): return 0
		i = i + 1
	return 1


# v = -v in 64 bits (the magnitude of the most negative value is itself)
void ce_negate(int* v):
	int carry = 1
	int i = 0
	while (i < 8):
		int t = (255 - v[i]) + carry
		v[i] = t & 255
		carry = t >> 8
		i = i + 1


void ce_add_into(int* a, int* b):
	int carry = 0
	int i = 0
	while (i < 8):
		int t = a[i] + b[i] + carry
		a[i] = t & 255
		carry = t >> 8
		i = i + 1


# -1, 0 or 1 for two magnitudes (unsigned 64-bit)
int ce_compare_unsigned(int* a, int* b):
	int i = 7
	while (i >= 0):
		if (a[i] < b[i]): return -1
		if (a[i] > b[i]): return 1
		i = i - 1
	return 0


int ce_compare(int* a, int* b):
	int na = ce_is_negative(a)
	int nb = ce_is_negative(b)
	if (na != nb):
		if (na): return -1
		return 1
	return ce_compare_unsigned(a, b)


# Cut v to the target word and sign-extend it again. Returns 1 when that
# changed the value: the operation overflowed a 4-byte word. (An 8-byte
# word's overflow is found by the operation itself.)
int ce_fit(ce_state* state, int* v):
	if (state.word == 8): return 0
	int extension = 0
	if (v[3] >= 128): extension = 255
	int changed = 0
	int i = 4
	while (i < 8):
		if (v[i] != extension): changed = 1
		v[i] = extension
		i = i + 1
	return changed


# The value as a host int, when it fits 31 bits and is not negative; else -1
int ce_small(int* v):
	if (v[4] || v[5] || v[6] || v[7] || (v[3] >= 128)): return -1
	return v[0] + v[1] * 256 + v[2] * 65536 + v[3] * 16777216


void ce_fail(ce_state* state, int failure, function_node_ast* node):
	if (state.failure != ce_ok): return
	state.failure = failure
	state.fail_line = node.line
	state.fail_op = node.op


# out = a + b, or a - b when subtract is set; reports overflow of the word
int ce_add(ce_state* state, int* a, int* b, int subtract, int* out):
	int[8] rhs
	ce_copy(&rhs[0], b)
	int sign_a = ce_is_negative(a)
	# the sign the right operand must have for the 64-bit result to overflow
	int sign_b = ce_is_negative(b)
	if (subtract):
		ce_negate(&rhs[0])
		sign_b = sign_b == 0
	ce_copy(out, a)
	ce_add_into(out, &rhs[0])
	int overflow = (sign_a == sign_b) && (ce_is_negative(out) != sign_a)
	if (ce_fit(state, out)): overflow = 1
	return overflow


# out = a * b; reports overflow of the word
int ce_multiply(ce_state* state, int* a, int* b, int* out):
	int[8] ma
	int[8] mb
	int[16] product
	ce_copy(&ma[0], a)
	ce_copy(&mb[0], b)
	int negative = ce_is_negative(a) != ce_is_negative(b)
	if (ce_is_negative(a)): ce_negate(&ma[0])
	if (ce_is_negative(b)): ce_negate(&mb[0])
	int i = 0
	while (i < 16):
		product[i] = 0
		i = i + 1
	i = 0
	while (i < 8):
		int carry = 0
		int j = 0
		while (j < 8):
			int t = product[i + j] + ma[i] * mb[j] + carry
			product[i + j] = t & 255
			carry = t >> 8
			j = j + 1
		product[i + 8] = carry
		i = i + 1
	# the magnitude must fit 63 bits, or be exactly 2^63 for a negative result
	int overflow = 0
	i = 8
	while (i < 16):
		if (product[i] != 0): overflow = 1
		i = i + 1
	if (product[7] >= 128):
		int exact_min = negative && (product[7] == 128)
		i = 0
		while (i < 7):
			if (product[i] != 0): exact_min = 0
			i = i + 1
		if (exact_min == 0): overflow = 1
	ce_copy(out, &product[0])
	if (negative): ce_negate(out)
	if (ce_fit(state, out)): overflow = 1
	return overflow


# quotient and remainder of two magnitudes, one bit at a time
void ce_divide_unsigned(int* a, int* b, int* quotient, int* remainder):
	ce_set_int(quotient, 0)
	ce_set_int(remainder, 0)
	int bit = 63
	while (bit >= 0):
		# remainder = remainder * 2 + the next bit of a
		int carry = (a[bit >> 3] >> (bit & 7)) & 1
		int i = 0
		while (i < 8):
			int t = remainder[i] * 2 + carry
			remainder[i] = t & 255
			carry = t >> 8
			i = i + 1
		if (ce_compare_unsigned(remainder, b) >= 0):
			int borrow = 0
			i = 0
			while (i < 8):
				int t = remainder[i] - b[i] - borrow
				borrow = 0
				if (t < 0):
					t = t + 256
					borrow = 1
				remainder[i] = t
				i = i + 1
			quotient[bit >> 3] = quotient[bit >> 3] | (1 << (bit & 7))
		bit = bit - 1


# out = a / b (want_remainder 0) or a % b, truncating toward zero. The
# divisor is not zero. Reports overflow: the most negative value over -1.
int ce_divide(ce_state* state, int* a, int* b, int want_remainder, int* out):
	int small_a = ce_small(a)
	int small_b = ce_small(b)
	if ((small_a >= 0) && (small_b > 0)):
		if (want_remainder): ce_set_int(out, small_a % small_b)
		else: ce_set_int(out, small_a / small_b)
		return 0
	int[8] ma
	int[8] mb
	int[8] quotient
	int[8] remainder
	ce_copy(&ma[0], a)
	ce_copy(&mb[0], b)
	if (ce_is_negative(a)): ce_negate(&ma[0])
	if (ce_is_negative(b)): ce_negate(&mb[0])
	ce_divide_unsigned(&ma[0], &mb[0], &quotient[0], &remainder[0])
	if (want_remainder):
		ce_copy(out, &remainder[0])
		if (ce_is_negative(a)): ce_negate(out)
		ce_fit(state, out)
		return 0
	int negative = ce_is_negative(a) != ce_is_negative(b)
	ce_copy(out, &quotient[0])
	# a quotient of 2^63 (or 2^31) with a positive sign does not fit
	int overflow = (negative == 0) && (quotient[7] >= 128)
	if (negative): ce_negate(out)
	if (ce_fit(state, out)): overflow = 1
	return overflow


/* ---- the tree walk ---- */

int* ce_slot(ce_state* state, function_local_ast* binding):
	int index = state.body.parameter_count + binding.id
	if (binding.parameter): index = binding.id - 1
	return &state.slots[index * 8]


# 1 when the evaluation may go on: a step was left and nothing failed
int ce_step(ce_state* state, function_node_ast* node):
	if (state.failure != ce_ok): return 0
	if (state.steps <= 0):
		ce_fail(state, ce_fail_steps, node)
		return 0
	state.steps = state.steps - 1
	state.steps_used = state.steps_used + 1
	return 1


void ce_overflowed(ce_state* state, function_node_ast* node, int overflow):
	if (overflow && state.trap): ce_fail(state, ce_fail_overflow, node)


void ce_expression(ce_state* state, function_node_ast* node, int* out):
	if (ce_step(state, node) == 0): return
	if (node.kind == function_record_literal):
		ce_set_int(out, node.value)
		return
	if (node.kind == function_record_reference):
		ce_copy(out, ce_slot(state, node.binding))
		return
	int[8] left
	int[8] right
	if (node.kind == function_record_unary):
		ce_expression(state, node.left, &left[0])
		if (state.failure != ce_ok): return
		if (node.op == '-'):
			ce_set_int(&right[0], 0)
			ce_overflowed(state, node, ce_add(state, &right[0], &left[0], 1, out))
		else if (node.op == '!'): ce_set_int(out, ce_is_zero(&left[0]))
		else: ce_copy(out, &left[0])
		return
	if (node.kind != function_record_binary):
		ce_fail(state, ce_fail_node, node)
		return
	int op = node.op
	ce_expression(state, node.left, &left[0])
	if (state.failure != ce_ok): return
	if ((op == function_record_and) || (op == function_record_or)):
		int truth = ce_is_zero(&left[0]) == 0
		if ((op == function_record_and) == truth):
			# the left operand did not decide it
			ce_expression(state, node.right, &right[0])
			if (state.failure != ce_ok): return
			truth = ce_is_zero(&right[0]) == 0
		ce_set_int(out, truth)
		return
	ce_expression(state, node.right, &right[0])
	if (state.failure != ce_ok): return
	if (op == '+'): ce_overflowed(state, node, ce_add(state, &left[0], &right[0], 0, out))
	else if (op == '-'): ce_overflowed(state, node, ce_add(state, &left[0], &right[0], 1, out))
	else if (op == '*'): ce_overflowed(state, node, ce_multiply(state, &left[0], &right[0], out))
	else if ((op == '/') || (op == '%')):
		if (ce_is_zero(&right[0])):
			ce_fail(state, ce_fail_divide, node)
			return
		ce_overflowed(state, node, ce_divide(state, &left[0], &right[0], op == '%', out))
	else:
		int order = ce_compare(&left[0], &right[0])
		int truth = 0
		if (op == '<'): truth = order < 0
		else if (op == '>'): truth = order > 0
		else if (op == function_record_le): truth = order <= 0
		else if (op == function_record_ge): truth = order >= 0
		else if (op == function_record_eq): truth = order == 0
		else if (op == function_record_ne): truth = order != 0
		else: ce_fail(state, ce_fail_node, node)
		ce_set_int(out, truth)


# Runs a statement list. Returns 1 when a return was executed (its value
# is in state.result) or the evaluation failed: either way the caller
# stops.
int ce_statements(ce_state* state, function_node_ast* node):
	int[8] value
	int[8] one
	while (node != 0):
		if (ce_step(state, node) == 0): return 1
		if ((node.kind == function_record_local) || (node.kind == function_record_assign)):
			int* slot = ce_slot(state, node.binding)
			ce_expression(state, node.left, &value[0])
			if (state.failure != ce_ok): return 1
			if (node.op == '+'): ce_overflowed(state, node, ce_add(state, slot, &value[0], 0, slot))
			else if (node.op == '-'): ce_overflowed(state, node, ce_add(state, slot, &value[0], 1, slot))
			else if (node.op == '*'):
				ce_copy(&one[0], slot)
				ce_overflowed(state, node, ce_multiply(state, &one[0], &value[0], slot))
			else: ce_copy(slot, &value[0])
		else if (node.kind == function_record_return):
			ce_expression(state, node.left, state.result)
			return 1
		else if (node.kind == function_record_if):
			ce_expression(state, node.left, &value[0])
			if (state.failure != ce_ok): return 1
			if (ce_is_zero(&value[0])):
				if (ce_statements(state, node.otherwise)): return 1
			else if (ce_statements(state, node.body)): return 1
		else if (node.kind == function_record_while):
			while (1):
				ce_expression(state, node.left, &value[0])
				if (state.failure != ce_ok): return 1
				if (ce_is_zero(&value[0])): break
				if (ce_statements(state, node.body)): return 1
				if (ce_step(state, node) == 0): return 1
		else if (node.kind == function_record_for):
			# the bound is evaluated once, into its own anonymous local
			int* counter = ce_slot(state, node.binding)
			int* bound = &state.slots[(state.body.parameter_count + node.value) * 8]
			ce_expression(state, node.left, counter)
			if (state.failure != ce_ok): return 1
			ce_expression(state, node.right, bound)
			if (state.failure != ce_ok): return 1
			ce_set_int(&one[0], 1)
			while (ce_compare(counter, bound) < 0):
				if (ce_statements(state, node.body)): return 1
				if (ce_step(state, node) == 0): return 1
				ce_overflowed(state, node, ce_add(state, counter, &one[0], 0, counter))
		else:
			ce_fail(state, ce_fail_node, node)
			return 1
		if (state.failure != ce_ok): return 1
		node = node.next
	return 0


# Evaluate the recorded function with the given arguments (8 ints each,
# argument_count of them) for a target with word-byte words. result
# receives the returned value. Returns ce_ok or the failure; the state
# says where.
int ce_call(ce_state* state, function_body_ast* body, int* arguments, int argument_count, int* result):
	int slot_count = body.parameter_count + body.local_count
	state.body = body
	state.slots = cast(int*, malloc(slot_count * 8 * __word_size__ + __word_size__))
	state.result = result
	state.failure = ce_ok
	int i = 0
	while (i < slot_count * 8):
		state.slots[i] = 0
		i = i + 1
	i = 0
	while ((i < argument_count * 8) && (i < body.parameter_count * 8)):
		state.slots[i] = arguments[i]
		i = i + 1
	i = 0
	while (i < body.parameter_count):
		ce_fit(state, &state.slots[i * 8])
		i = i + 1
	if (ce_statements(state, body.statements) == 0):
		# ran off the end: the recorded subset needs a return on every path
		if (state.failure == ce_ok): state.failure = ce_fail_no_return
	free(cast(char*, state.slots))
	state.slots = 0
	return state.failure
