# Operator overloading v1 (docs/projects/operator_overloading.md):
# 'vec3 operator+(vec3 a, vec3 b):' defines what the binary arithmetic
# operators + - * / % mean for struct values. A definition is an
# ordinary function under a mangled name ('op$+$vec3$vec3'); the
# additive and multiplicative lowering layers dispatch to it when at
# least one operand is a struct VALUE (pointer level 0). Struct
# pointers keep pointer arithmetic and scalars never change meaning;
# a struct-value operand with no matching definition is a compile
# error instead of today's silent address arithmetic.
#
# Comparisons (rust_gap_plan B5): 'bool operator<(T a, T b)' and
# 'bool operator==(T a, T b)' are the two definable comparison
# operators ('op$<$T$T', 'op$=$T$T'). The other four are derived at
# the use site, never defined: 'a > b' calls operator<(b, a),
# 'a <= b' is !operator<(b, a), 'a >= b' is !operator<(a, b) and
# 'a != b' is !operator==(a, b). The operands are still evaluated left
# to right; only the argument order of the call is swapped
# (operator_flag_swap) and the bool result inverted
# (operator_flag_negate).
#
# defhash coverage (wave plan C task 4f, compiler/compiler.w's
# defhash_main doc comment): unlike a generic definition, an operator
# overload is compiled immediately (function_definition runs right
# here, not deferred through a scan-ahead/re-parse registry), so there
# is no separately recorded span to reuse -- operator_definition()
# instead returns a freshly built synthetic defhash name and
# grammar/program.w calls defhash_note() with it, using the same
# defhash_start/token_start_offset span an ordinary function/global
# declaration uses. Every overload of the same operator SPELLING
# declares the same real symbol name ("operator", program.w's
# operator branch) before mangling, so a plain "operator" defhash name
# would collide across every overload in a file; operator_defhash_name()
# instead builds "operator<spelling>(<left>, <right>)" from the same
# operand-type spellings the real mangled name uses (operator_mangle_type_name),
# which is unique within a file for exactly the same reason the real
# mangled name is.

void function_definition(int current_symbol); /* grammar/program.w */
void check_call_argument(int callee, int signature_type, char* callee_name, int arg_index, int arg_type); /* grammar/postfix_expr.w */
void coerce_call_argument(int param_type, int arg_type); /* grammar/postfix_expr.w */
void push_call_argument(int arg_type); /* grammar/postfix_expr.w */
int finish_call(int callee_type, int s, int expected_args, int callee_sym, char* callee_name, int declared_return, int passed_args, int has_return_buffer, int w_variadic_fixed); /* grammar/postfix_expr.w */
# Forward declaration: defhash_note is defined in compiler/compiler.w,
# which compiles after grammar/.
void defhash_note(char* name, char* kind, int file_index, int line, int column, int start_offset, int end_offset);
int var_binary_operands(int left_type, int right_type); /* grammar/var_builtin.w */


# 1 when an operand of type t is a struct (or union) value: overloads
# are consulted only for these. Pointers to structs keep today's
# pointer arithmetic, exactly like C++.
int operand_is_struct_value(int t):
	t = type_unqualified(t)
	if (t < 0): return 0
	if (type_get_pointer_level(t) > 0): return 0
	return type_num_args(t) > 0


# The operand-type component of a mangled operator name. Declared
# parameter types and promoted use-site expression types must map to
# the same string: constants read as 'int', every float32-kind type
# (float, float32, float16 and their value forms) as 'float', float64
# as 'float64', strings and vars by their base name, slice values by
# their storage slice record ('int[]'), and everything else as the
# type's name plus one '*' per pointer level (generic_mangle_arg's
# scheme).
char* operator_mangle_type_name(int t):
	t = type_unqualified(t)
	if (t == 3): return strclone(c"int")
	int kind = type_float_kind(t)
	if (kind == 1): return strclone(c"float")
	if (kind == 2): return strclone(c"float64")
	if (type_is_string(t)): return strclone(c"string")
	if (type_is_var(t)): return strclone(c"var")
	# A slice value (the 'int[] value' record promote gives a use-site
	# slice or array expression) mangles as its storage slice record,
	# the spelling a declared 'int[]' parameter maps to.
	if (type_get_kind(t) == type_kind_slice_value): t = type_get_slice(type_get_element_type(t))
	char* name = strclone(type_get_name(t))
	int stars = type_get_pointer_level(t)
	while (stars > 0):
		char* with_star = strjoin(name, c"*")
		free(name)
		name = with_star
		stars = stars - 1
	return name


# Build 'op$<spelling>$<left>$<right>' from the operand component
# strings. '$' is not a valid identifier character, so no user symbol
# can collide (the generic_mangle precedent).
char* operator_build_name(int op, char* left_name, char* right_name):
	char* name = cast(char*, malloc(strlen(left_name) + strlen(right_name) + 8))
	name[0] = 'o'
	name[1] = 'p'
	name[2] = '$'
	name[3] = op
	name[4] = '$'
	int i = 5
	int j = 0
	while (left_name[j] != 0):
		name[i] = left_name[j]
		i = i + 1
		j = j + 1
	name[i] = '$'
	i = i + 1
	j = 0
	while (right_name[j] != 0):
		name[i] = right_name[j]
		i = i + 1
		j = j + 1
	name[i] = 0
	return name


char* operator_mangled_name(int op, int left_type, int right_type):
	char* left_name = operator_mangle_type_name(left_type)
	char* right_name = operator_mangle_type_name(right_type)
	char* name = operator_build_name(op, left_name, right_name)
	free(left_name)
	free(right_name)
	return name


# Use-site lowering flags for a derived comparison: pass the operands
# to the definition in swapped order, and invert its bool result.
const int operator_flag_swap = 1
const int operator_flag_negate = 2


# The source spelling of a definable operator from its mangled-name
# character: '==' mangles as '=', every other one as itself.
char* operator_spelling(int op):
	if (op == '+'): return c"+"
	if (op == '-'): return c"-"
	if (op == '*'): return c"*"
	if (op == '/'): return c"/"
	if (op == '%'): return c"%"
	if (op == '<'): return c"<"
	return c"=="


# Synthetic defhash name for one operator overload: 'operator<spelling>
# (<left>, <right>)', e.g. 'operator+(vec3, vec3)' -- built from the same
# operand-type spellings the real mangled name uses (operator_mangle_type_name),
# so it stays unique within a file for the same reason the mangled name
# does, while reading like the source ('op$+$vec3$vec3''s '$' separators
# are unreadable in defhash's plain-text 'name' field). Every overload of
# a given SPELLING declares the same real symbol name ("operator",
# grammar/program.w's operator branch) before mangling, so defhash needs
# this instead of reusing that shared pre-mangling name.
char* operator_defhash_name(int op, char* left_name, char* right_name):
	char* with_prefix = strjoin(c"operator", operator_spelling(op))
	char* with_paren = strjoin(with_prefix, c"(")
	free(with_prefix)
	char* with_left = strjoin(with_paren, left_name)
	free(with_paren)
	char* with_sep = strjoin(with_left, c", ")
	free(with_left)
	char* with_right = strjoin(with_sep, right_name)
	free(with_sep)
	char* name = strjoin(with_right, c")")
	free(with_right)
	return name


# 1 when the token following 'operator' in declaration position looks
# like an operator spelling, claiming the declaration for
# operator_definition (which then validates the overloadable five and
# rejects the rest with a clear error). A bare '=' stays an ordinary
# declaration of a global named 'operator'.
int operator_definition_starts_here():
	int c0 = token[0]
	int is_op = (c0 == '+') | (c0 == '-') | (c0 == '*') | (c0 == '/') |
			(c0 == '%') | (c0 == '<') | (c0 == '>') | (c0 == '!') |
			(c0 == '&') | (c0 == '|') | (c0 == '^') | (c0 == '~') | (c0 == '=')
	if (is_op == 0): return 0
	if ((c0 == '=') && (token[1] == 0)): return 0
	return 1


# Parse 'type operator<op>(T a, U b) [; | body]'. program() consumed
# the 'operator' word; the current token is the operator spelling.
# The definition becomes an ordinary function under the mangled name,
# so prototypes, bodies, imports and call emission all reuse the
# existing machinery (duplicate definitions fall out of the normal
# symbol-redefinition error via the mangled name). Returns a freshly
# built synthetic defhash name (operator_defhash_name) for the caller
# (grammar/program.w) to pass to defhash_note -- unlike a generic
# definition's registry entry, nothing else needs to remember this
# name, so it is not stored anywhere here.
char* operator_definition(int decl_type):
	int op = token[0]
	int overloadable = (op == '+') | (op == '-') | (op == '*') | (op == '/') | (op == '%') | (op == '<')
	if (token[1] != 0): overloadable = 0
	# '==' mangles as '='; the four derived comparisons are never defined
	if (peek(c"==")):
		op = '='
		overloadable = 1
	if (peek(c">") || peek(c"<=") || peek(c">=")):
		error3(c"operator '", token, c"' is derived from operator '<' and cannot be defined; define 'bool operator<' instead")
	if (peek(c"!=")):
		error3(c"operator '", token, c"' is derived from operator '==' and cannot be defined; define 'bool operator==' instead")
	if (overloadable == 0): error3(c"operator '", token, c"' cannot be overloaded")
	if (((op == '<') || (op == '=')) && (type_unqualified(decl_type) != bool_type)):
		error3(c"operator '", token, c"' must return bool")
	get_token()
	expect(c"(")
	# Pre-scan the parameter types to build the mangled name, then
	# rewind so function_definition parses the list normally (the
	# save/seek/restore lookahead of grammar/generic.w).
	char* save = generic_reparse_save()
	int left_type = -1
	int right_type = -1
	int param_count = 0
	while ((peek(c")") == 0) & (token[0] != 0)):
		int t = type_name()
		# 'T... rest' (the w-variadic marker function_definition accepts
		# after a parameter type) never fits an operator: use sites
		# always pass exactly two operands. Reject it here, before the
		# rewind hands the list to function_definition.
		if (accept(c".")): error(c"operator definitions do not support variadic parameters")
		if (param_count == 0): left_type = t
		if (param_count == 1): right_type = t
		param_count = param_count + 1
		# Skip the parameter name and any default value
		while ((peek(c",") == 0) & (peek(c")") == 0) & (token[0] != 0)): get_token()
		accept(c",")
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	if (param_count != 2): error(c"operator definition takes 2 parameters")
	if ((operand_is_struct_value(left_type) == 0) & (operand_is_struct_value(right_type) == 0)):
		error(c"operator parameters require a struct type")
	char* name = operator_mangled_name(op, left_type, right_type)
	int current_symbol = sym_declare_global(name, decl_type, 1)
	free(name)
	function_definition(current_symbol)
	char* left_name = operator_mangle_type_name(left_type)
	char* right_name = operator_mangle_type_name(right_type)
	char* defhash_name = operator_defhash_name(op, left_name, right_name)
	free(left_name)
	free(right_name)
	return defhash_name


# Emit an already-resolved overload. Takes ownership of the mangled name;
# operands and return buffers follow the shared call/compaction ABI below.
# flags (operator_flag_*) lower a derived comparison: both operands were
# evaluated in source order, swap only passes them to the definition in
# the opposite order, and negate inverts the bool the call returned.
# base is stack_pos from before the left operand was evaluated: the
# words between it and left_slot are temporaries the left operand
# leaked (a struct-returning call parks its return buffer there), and
# the call is their last reader, so the compaction below takes them
# too. That keeps 'while (next() != end)' stack-neutral.
int operator_emit_binary(int left_type, int right_type, int left_slot, int callee, char* name, int flags, int base):
	int declared_return = load_int(table + callee + 6)
	int has_return_buffer = 0
	int buf_words = 0
	if (declared_return >= 0):
		if (type_num_args(declared_return) > 0):
			buf_words = (type_get_size(declared_return) + word_size - 1) >> word_size_log2
			for j in range(buf_words): push_eax()
			stack_pos = stack_pos + buf_words
			has_return_buffer = 1
	# Save the right operand's word while materializing the callee
	int right_slot = push_slot()
	int s = rt_call_begin(name)
	if (has_return_buffer):
		# Hidden return-buffer argument: the buffer's lowest word sits
		# right below the right-operand save
		lea_slot(right_slot - 1)
		push_slot()
	# Left operand: reload its saved word and push it as argument 0
	# (a swapped comparison passes the right operand first instead)
	int first_slot = left_slot
	int first_type = left_type
	int second_slot = right_slot
	int second_type = right_type
	if (flags & operator_flag_swap):
		first_slot = right_slot
		first_type = right_type
		second_slot = left_slot
		second_type = left_type
	load_slot(first_slot)
	check_call_argument(callee, -1, name, 0, first_type)
	int param0 = sym_param_type(callee, 0)
	if (param0 >= 0): coerce_call_argument(param0, first_type)
	push_call_argument(first_type)
	# Right operand: reload its save and push it as argument 1
	load_slot(second_slot)
	check_call_argument(callee, -1, name, 1, second_type)
	int param1 = sym_param_type(callee, 1)
	if (param1 >= 0): coerce_call_argument(param1, second_type)
	push_call_argument(second_type)
	# The shared call tail frees name
	int result = finish_call(4, s, sym_num_args(callee), callee, name, declared_return, 2, has_return_buffer, -1)
	# Post-call compaction. Top to bottom the stack still holds the
	# right-operand save, the return buffer (struct returns only), any
	# temporaries the right side leaked, the left-operand save and any
	# temporaries the left side leaked, down to base.
	if (has_return_buffer == 0):
		# Scalar result: pop all of it in one go (be_pop preserves eax)
		pop_to(base)
		if (flags & operator_flag_negate):
			alu_test_set(0x94) /* sete: invert the 0/1 result */
			result = type_value(bool_type)
		return result
	# Struct result: drop the right-operand save, then slide the buffer
	# down over the junk words below it -- highest word first, the
	# overlap-safe order push_call_argument_compact uses
	drop_slots(1)
	int excess = stack_pos - buf_words - base
	if (excess > 0):
		int i = buf_words - 1
		while (i >= 0):
			mov_eax_esp_plus(i << word_size_log2)
			store_stack_var((i + excess) << word_size_log2)
			i = i - 1
		drop_slots(excess)
	# finish_call's return-buffer lea ran before the compaction; redo
	# it now that the buffer sits at the top of the stack
	lea_eax_esp_plus(0)
	result = type_value(declared_return)
	return result


# Look up the definition of op for the two operand types: the exact
# mangled name first, then with a float64 operand folded to 'float'
# (x64 float literals are float64; the per-argument coerce narrows the
# value). Returns the callee symbol, or -1. On a hit the mangled name is
# left in operator_resolved_name for the caller to own. probe selects
# sym_probe, which does not mark the symbol used (the AST parse).
char* operator_resolved_name


int operator_resolve_lookup(char* name, int probe):
	if (probe): return sym_probe(name)
	return sym_lookup(name)


int operator_resolve(int op, int left_type, int right_type, int probe):
	char* left_name = operator_mangle_type_name(left_type)
	char* right_name = operator_mangle_type_name(right_type)
	char* name = operator_build_name(op, left_name, right_name)
	int callee = operator_resolve_lookup(name, probe)
	if ((callee < 0) && (strcmp(right_name, c"float64") == 0)):
		char* right_folded = operator_build_name(op, left_name, c"float")
		callee = operator_resolve_lookup(right_folded, probe)
		if (callee >= 0):
			free(name)
			name = right_folded
		else: free(right_folded)
	if ((callee < 0) && (strcmp(left_name, c"float64") == 0)):
		char* left_folded = operator_build_name(op, c"float", right_name)
		callee = operator_resolve_lookup(left_folded, probe)
		if (callee >= 0):
			free(name)
			name = left_folded
		else: free(left_folded)
	free(left_name)
	free(right_name)
	operator_resolved_name = 0
	if (callee < 0):
		free(name)
		return 0 - 1
	operator_resolved_name = name
	return callee


# Dispatch + call emission for 'left <op> right' (op one of + - * / %).
# Entry state (additive_expr.w / multiplicative_expr.w): the promoted
# left operand's word was pushed at left_slot by binary1, the promoted
# right operand's word is in eax, and stack_pos includes any
# temporaries the right side leaked (struct-returning calls park their
# return buffers on the stack). base is stack_pos from before the left
# operand was parsed, below any temporaries the left side leaked. Declines with 0 -- emitting nothing --
# unless at least one operand is a struct value; a struct-value
# operand with no matching overload is a compile error. On a hit the
# emission mirrors the struct-method branch in grammar/postfix_expr.w:
# save the right word, park a return buffer for a struct-returning
# operator, push the callee, the hidden return-buffer argument and
# both operands, then run the shared call tail and compact the stack.
# A scalar result pops the operand saves and both sides' leaked
# temporaries, so the expression is stack-neutral like every other
# scalar expression; a struct result slides its return buffer down
# over them, so the expression leaks exactly the buffer words --
# identical to a plain struct-returning call, which every consumer
# already handles.
int operator_overload_binary(int left_type, int right_type, int op, int left_slot, int base):
	if ((operand_is_struct_value(left_type) == 0) & (operand_is_struct_value(right_type) == 0)):
		return 0
	int callee = operator_resolve(op, left_type, right_type, 0)
	if (callee < 0):
		if (witness_active): witness_binary(left_type, right_type, operator_spelling(op))
		char* left_name = operator_mangle_type_name(left_type)
		char* right_name = operator_mangle_type_name(right_type)
		diag_part(c"no operator '")
		diag_part(operator_spelling(op))
		diag_part(c"' for operands '")
		diag_part(left_name)
		error3(c"', '", right_name, c"'")
	return operator_emit_binary(left_type, right_type, left_slot, callee, operator_resolved_name, 0, base)


# The definition and lowering flags behind comparison setcc byte cc:
# '<' and '==' call their definition directly, the rest derive from it.
int operator_compare_op(int cc):
	if ((cc == 0x94) || (cc == 0x95)): return '='
	return '<'


int operator_compare_flags(int cc):
	if (cc == 0x95): return operator_flag_negate               # a != b: !(a == b)
	if (cc == 0x9f): return operator_flag_swap                 # a > b: b < a
	if (cc == 0x9e): return operator_flag_swap | operator_flag_negate   # a <= b: !(b < a)
	if (cc == 0x9d): return operator_flag_negate               # a >= b: !(a < b)
	return 0


char* operator_compare_spelling(int cc):
	if (cc == 0x94): return c"=="
	if (cc == 0x95): return c"!="
	if (cc == 0x9c): return c"<"
	if (cc == 0x9e): return c"<="
	if (cc == 0x9f): return c">"
	return c">="


# The comparison layer's gate: a struct value on either side, unless a
# var operand sends the pair to the var layer (which boxes or rejects
# the struct itself).
int operator_compare_operands(int left_type, int right_type):
	if ((operand_is_struct_value(left_type) == 0) && (operand_is_struct_value(right_type) == 0)): return 0
	return var_binary_operands(left_type, right_type) == 0


# A comparison on struct values with no definition to call (W0402 for
# '==' and '!=', W0440 for the ordered four), reported at the operator.
# The message names the one definition that would make this use
# compile, with the operand order the derivation needs.
void operator_compare_missing(int left_type, int right_type, int cc, int op_line_number, int op_diag_line, int op_diag_column):
	if (witness_active):
		if (witness_compare(left_type, right_type, operator_compare_spelling(cc), op_line_number, op_diag_line, op_diag_column)): return
	int first = left_type
	int second = right_type
	if (operator_compare_flags(cc) & operator_flag_swap):
		first = right_type
		second = left_type
	char* first_name = operator_mangle_type_name(first)
	char* second_name = operator_mangle_type_name(second)
	diag_part(c"'")
	diag_part(operator_compare_spelling(cc))
	diag_part(c"' on struct values needs 'bool operator")
	diag_part(operator_spelling(operator_compare_op(cc)))
	diag_part(c"(")
	diag_part(first_name)
	diag_part(c" a, ")
	diag_part(second_name)
	if (operator_compare_op(cc) == '='):
		type_error_at(c" b)' ('!=' derives from operator==); define it, or take '&' of both sides to compare addresses", op_line_number, op_diag_line, op_diag_column, operator_compare_spelling(cc))
	else:
		type_error_at(c" b)' (the four ordered comparisons derive from operator<); define it, or take '&' of both sides to compare addresses", op_line_number, op_diag_line, op_diag_column, operator_compare_spelling(cc))
	free(first_name)
	free(second_name)


# Dispatch + call emission for a comparison (cc its setcc byte) with a
# struct-value operand: the same entry state and stack discipline as
# operator_overload_binary. Returns the bool value type, or 0 -- having
# emitted nothing and left the stack alone -- when the comparison is
# not this layer's (operator_compare_operands) or, after reporting the
# missing definition, so the caller's word comparison keeps the stack
# balanced for the rest of the parse.
int operator_overload_compare(int left_type, int right_type, int cc, int left_slot, int base, int op_line_number, int op_diag_line, int op_diag_column):
	if (operator_compare_operands(left_type, right_type) == 0): return 0
	int flags = operator_compare_flags(cc)
	int callee
	if (flags & operator_flag_swap): callee = operator_resolve(operator_compare_op(cc), right_type, left_type, 0)
	else: callee = operator_resolve(operator_compare_op(cc), left_type, right_type, 0)
	if (callee < 0):
		operator_compare_missing(left_type, right_type, cc, op_line_number, op_diag_line, op_diag_column)
		return 0
	operator_emit_binary(left_type, right_type, left_slot, callee, operator_resolved_name, flags, base)
	return type_value(bool_type)
