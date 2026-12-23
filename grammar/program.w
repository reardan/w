/*
 * program:
 *     declaration
 *     declaration program
 *
 * declaration:
 *     type-name identifier ;
 *     type-name identifier ( parameter-list ) ;
 *     type-name identifier ( parameter-list ) statement
 *
 * parameter-list:
 *     parameter-declaration
 *     parameter-list, parameter-declaration
 *
 * parameter-declaration:
 *     type-name identifier-opt
 */
# Forward declaration: defhash_note is defined in compiler/compiler.w,
# which compiles after grammar/.
void defhash_note(char* name, char* kind, int file_index, int line, int column, int start_offset, int end_offset);


# Compile-time constant expressions: global initializers, parameter
# defaults and enum values. The C integer-constant-expression subset
#
#   or    := xor ('|' xor)*          xor   := and ('^' and)*
#   and   := shift ('&' shift)*      shift := add (('<<' | '>>') add)*
#   add   := mul (('+' | '-') mul)*  mul   := unary (('*' | '/' | '%') unary)*
#   unary := ('-' | '+' | '~') unary | primary
#   primary := int literal (decimal, hex, binary) | char literal
#            | true | false | enum constant | const-qualified global
#            | sizeof(T) | __word_size__ | '(' or ')'
#
# folds in 32-bit signed arithmetic (the int-literal convention, so a
# 32- and a 64-bit-hosted compiler agree): a result that does not fit,
# a shift count outside 0..31 and division by zero are errors. A
# binary operator on a new line ends the expression (the next
# declaration or script statement starts there). const_what/const_name
# name the construct in diagnostics.
char* const_what
char* const_name
int const_paren_depth


void const_error_prefix():
	diag_part(const_what)
	if (const_name):
		diag_part(c" '")
		diag_part(const_name)
		diag_part(c"'")


void const_error(char* why):
	const_error_prefix()
	error2(c": ", why)


# 32-bit two's-complement range check on a 64-bit host (always true on
# a 32-bit host, where the sign checks below catch the wrap).
int const_fits32(int v):
	return (v >= -2147483647 - 1) && (v <= 2147483647)


int const_checked(int v, int overflowed):
	if (overflowed || (const_fits32(v) == 0)): const_error(c"constant expression overflows 32 bits")
	return v


# Where enum constant t's int32 lives: in the code stream on the native
# targets, in the data segment on wasm and in an object's .rodata
# (enum_declaration.w).
char* enum_constant_bytes(int t):
	int addr = sym_value_at(t)
	if ((target_isa == 2) || elf_object): return data + (addr - data_offset)
	return code + addr - code_offset


# An object's enum constant: its int32 in .rodata (elf_object.w); returns
# the vaddr.
int object_rodata_bytes(char* bytes, int n);

int enum_rodata_value(int value):
	char* bytes = cast(char*, malloc(4))
	save_int32(bytes, value)
	int vaddr = object_rodata_bytes(bytes, 4)
	free(bytes)
	return vaddr


# The int32 stored at a defined enum constant's or const global's
# address (the enum declaration and write_global_initial_value put
# them there), or error when the symbol is neither.
int const_symbol_value(int t):
	int is_object = 0
	if (t >= 0): is_object = (table[t + 1] == 'D') && (load_int(table + t + 10) == 1)
	if (is_object):
		int type = load_int(table + t + 6)
		int addr = sym_value_at(t)
		if (sym_is_enum_constant(t)): return load_int32(enum_constant_bytes(t))
		int t_real = type_unqualified(type)
		if (type_is_const(type) && (value_class(t_real) == VC_INT)):
			char* p = code + addr - code_offset
			if (data_split): p = data + (addr - data_offset)
			int size = type_get_size(t_real)
			if (size == 1):
				if (type_is_unsigned_fixed(t_real)): return p[0] & 255
				return p[0]
			if (size == 2):
				int v = (p[0] & 255) | (p[1] << 8)
				if (type_is_unsigned_fixed(t_real)): return v & 65535
				return v
			return load_int32(p)
	const_error_prefix()
	error3(c" must be a compile-time constant, got '", token, c"'")
	return 0


# Const globals whose storage this compilation wrote (O1): symbol offset
# -> storage address. A const object the loader fills (an 'extern' data
# import) is never in it, so its reads keep loading from memory.
map[int, int] const_global_addresses


void const_global_define(int t, int type):
	if (type_is_const(type) == 0): return
	if (cast(int, const_global_addresses) == 0): const_global_addresses = new map[int, int]
	const_global_addresses[t] = sym_value_at(t)


# sym_emit_value just materialized the address of global object t,
# starting at start (x86 family only): when t is an enum constant or a
# const integer global with a known value no wider than a word, note it,
# so promote() can load that value as an immediate (code_generator/
# x86.w, cg_note_*). The value is read back from the image exactly as
# const_symbol_value does, at the width and signedness the load would
# use.
void const_global_note(int t, int start):
	int type = load_int(table + t + 6)
	int t_real = type_unqualified(type)
	char* p = 0
	if (sym_is_enum_constant(t)):
		p = enum_constant_bytes(t)
		t_real = type
	else:
		if (type_is_const(type) == 0): return
		if (value_class(t_real) != VC_INT): return
		if (cast(int, const_global_addresses) == 0): return
		int addr = sym_value_at(t)
		if (const_global_addresses.get(t, -1) != addr): return
		p = code + addr - code_offset
		if (data_split): p = data + (addr - data_offset)
	int size = type_get_size(t_real)
	int value = 0
	if (size == 1):
		value = p[0]
		if (type_is_unsigned_fixed(t_real)): value = value & 255
	else if (size == 2):
		value = (p[0] & 255) | (p[1] << 8)
		if (type_is_unsigned_fixed(t_real)): value = value & 65535
	else if (size == 4):
		value = load_int32(p)
		# a zero-extending load of a bit-31 value is wider than int32
		if ((word_size == 8) && type_is_unsigned_fixed(t_real) && (value < 0)): return
	else if ((size == 8) && (word_size == 8)):
		# word-sized: the initializer stored a sign-extended int32
		value = load_int32(p)
		if (load_int32(p + 4) != (value >> 31)): return
	else: return
	cg_note_start = start
	cg_note_end = codepos
	cg_note_type = type
	cg_note_value = value


int const_or();


int const_primary():
	int value = 0
	if (accept(c"(")):
		const_paren_depth = const_paren_depth + 1
		value = const_or()
		const_paren_depth = const_paren_depth - 1
		if (peek(c")") == 0): const_error(c"')' expected in constant expression")
	else if (accept(c"sizeof")):
		expect(c"(")
		value = type_get_size(type_name())
		if (peek(c")") == 0): const_error(c"')' expected after sizeof type")
	else if (peek(c"__word_size__")): value = word_size
	else if (peek(c"true")): value = 1
	else if (peek(c"false")): value = 0
	# char literal e.g. 'c', '\n' or '\x41'; grammar/string_literal.w
	# decodes and validates the token
	else if (token[0] == 39): value = char_literal_value()
	else if ((token[0] == '0') && ((token[1] == 'x') || (token[1] == 'b'))):
		int_literal_width_check()
		if (token[1] == 'x'): value = from_hex(token + 2)
		else:
			int i = 2
			while (token[i]):
				value = (value << 1) + token[i] - '0'
				i = i + 1
		value = int_literal_wrap32(value)
	else if (('0' <= token[0]) && (token[0] <= '9')):
		int_literal_decimal_check()
		value = int_literal_wrap32(int_literal_decimal(token))
	else: value = const_symbol_value(sym_lookup(token))
	get_token()
	return value


int const_unary():
	if (accept(c"-")):
		int v = const_unary()
		return const_checked(0 - v, (v != 0) && (v == 0 - v))
	if (accept(c"+")): return const_unary()
	if (accept(c"~")): return ~const_unary()
	return const_primary()


# 1 when the current token is binary operator op and continues the
# expression (not the start of the next line outside parentheses).
int const_binary(char* op):
	if (token_newline && (const_paren_depth == 0)): return 0
	return accept(op)


int const_min32():
	return -2147483647 - 1


int const_mul():
	int a = const_unary()
	while (1):
		int b
		if (const_binary(c"*")):
			b = const_unary()
			int r = a * b
			# r / a never runs as MIN / -1, which traps on a 32-bit host
			int overflowed = 0
			if (a != 0):
				if (((a == -1) && (b == const_min32())) || ((b == -1) && (a == const_min32()))):
					overflowed = 1
				else: overflowed = r / a != b
			a = const_checked(r, overflowed)
		else if (const_binary(c"/")):
			b = const_unary()
			if (b == 0): const_error(c"division by zero in constant expression")
			a = const_checked(a / b, (a == const_min32()) && (b == -1))
		else if (const_binary(c"%")):
			b = const_unary()
			if (b == 0): const_error(c"division by zero in constant expression")
			if (b == -1): a = 0
			else: a = a % b
		else:
			return a


int const_add():
	int a = const_mul()
	while (1):
		int b
		int r
		if (const_binary(c"+")):
			b = const_mul()
			r = a + b
			a = const_checked(r, ((a ^ r) & (b ^ r)) < 0)
		else if (const_binary(c"-")):
			b = const_mul()
			r = a - b
			a = const_checked(r, ((a ^ b) & (a ^ r)) < 0)
		else:
			return a


int const_shift_count():
	int n = const_add()
	if ((n < 0) || (n > 31)): const_error(c"shift count must be 0..31 in a constant expression")
	return n


int const_shift():
	int a = const_add()
	while (1):
		int n
		if (const_binary(c"<<")):
			n = const_shift_count()
			int r = a << n
			a = const_checked(r, (r >> n) != a)
		else if (const_binary(c">>")):
			n = const_shift_count()
			a = a >> n
		else:
			return a


int const_and():
	int a = const_shift()
	while (const_binary(c"&")): a = a & const_shift()
	return a


int const_xor():
	int a = const_and()
	while (const_binary(c"^")): a = a ^ const_and()
	return a


int const_or():
	int a = const_xor()
	while (const_binary(c"|")): a = a | const_xor()
	return a


import compiler.constant_ast
import grammar.ast_constant


# Parse and fold the constant expression at the current token; `what`
# (and `name`, when nonzero) name the construct in diagnostics. Leaves
# the token after the expression current.
int parse_constant_literal(char* what, char* name):
	char* outer_what = const_what
	char* outer_name = const_name
	int outer_depth = const_paren_depth
	const_what = what
	const_name = name
	const_paren_depth = 0
	int value
	if (ast_expressions_mode >= 2):
		constant_ast root = ast_const_or()
		value = root.value
		ast_constants_folded = ast_constants_folded + 1
	else: value = const_or()
	const_what = outer_what
	const_name = outer_name
	const_paren_depth = outer_depth
	return value


# Parse the compile-time constant after '=' in a parameter declaration.
int parse_constant_default():
	int value = parse_constant_literal(c"default value for parameter", 0)
	if ((peek(c",") == 0) & (peek(c")") == 0)):
		error(c"default value for parameter must be a single compile-time constant")
	return value


# Records the constant after a parameter's '=' (already consumed) as the
# default of parameter param_count (1-based) of the function at
# current_symbol; returns the new saw_default (1). The first default of
# a declaration replaces any recorded earlier (a definition overrides
# its prototype).
int param_default_record(int current_symbol, int param_count, int saw_default):
	if (param_count > sym_max_param_slots):
		error(c"default values are only supported on the first 10 parameters")
	int default_value = parse_constant_default()
	if (saw_default == 0): sym_clear_param_defaults(current_symbol)
	sym_set_param_default(current_symbol, param_count - 1, default_value)
	return 1


# Parses "parameter-list ) [; | body]" for the function symbol at table
# offset current_symbol; the opening "(" has already been consumed.
# Shared by program() and the REPL's entry dispatcher.
void ast_function_body(int binding, int code_start, int kind, int written_return_type, int retained_line, int retained_column, int* lifetime_order);
void ast_script_main();


# Outlives clauses are contextual: `where a > b, b > c`. Labels must
# occur on borrowed parameter/result types. Normalize to a transitive
# relation on signature positions so spellings and redundant edges do not
# participate in declaration identity. Storage belongs to the retained arena.
char* function_lifetime_label(int* parameters, int result, int count, int slot):
	for i in range(count):
		int width = type_lifetime_count(parameters[i])
		if (slot < width): return type_lifetime_at(parameters[i], slot)
		slot = slot - width
	return type_lifetime_at(result, slot)


int function_lifetime_slot(int* parameters, int result, int count):
	int slots = type_contract_slots(parameters, result, count)
	if (is_ident_start_byte(token[0]) == 0): error(c"outlives clause requires a lifetime label")
	for i in range(slots):
		char* name = function_lifetime_label(parameters, result, count, i)
		if ((name != 0) && (strcmp(name, token) == 0)):
			get_token()
			return i
	error(c"outlives clause names no borrowed parameter or result lifetime")
	return -1


int* function_lifetime_identity(int* parameters, int result, int count):
	int slots = type_contract_slots(parameters, result, count)
	if (slots > 32): error(c"checked contracts support at most 32 expanded lifetime slots")
	int* order = cast(int*, retained_arena_alloc(slots * __word_size__))
	for i in range(slots):
		order[i] = 0
		char* left = function_lifetime_label(parameters, result, count, i)
		if (left == 0): continue
		for j in range(slots):
			char* right = function_lifetime_label(parameters, result, count, j)
			if ((right != 0) && (strcmp(left, right) == 0)): order[i] = order[i] | (1 << j)
	return order


int* function_lifetime_order_types(int* parameters, int result, int count):
	if (accept(c"where") == 0): return 0
	if ((ast_retain_mode == 0) || (retained_semantic_mode == 0) || (type_safe_entrypoint == 0)):
		error(c"outlives clauses require the retained checked frontend")
	if (count > sym_max_param_slots): error(c"outlives clauses support at most 10 parameters")
	int slots = type_contract_slots(parameters, result, count)
	int* order = function_lifetime_identity(parameters, result, count)
	while (1):
		int longer = function_lifetime_slot(parameters, result, count)
		expect(c">")
		int shorter = function_lifetime_slot(parameters, result, count)
		order[longer] = order[longer] | (1 << shorter)
		if (accept(c",") == 0): break
	for k in range(slots):
		for i in range(slots):
			if (order[i] & (1 << k)): order[i] = order[i] | order[k]
	return order


int* function_lifetime_order(int symbol, int result, int count):
	if (peek(c"where") == 0): return 0
	int[10] parameters
	for i in range(min(count, 10)): parameters[i] = sym_param_type(symbol, i)
	return function_lifetime_order_types(&parameters[0], result, count)


void function_definition(int current_symbol):
	int retained_start = token_start_offset
	int retained_line = diag_token_line
	int retained_column = diag_token_column
	table[current_symbol + 10] = 2 /* store function type */
	int n = table_pos
	# number_of_args counts stack WORDS (struct values span several);
	# param_count counts declared parameters for arity checks.
	number_of_args = 0
	int declared_return_type = load_int(table + current_symbol + 6)
	int written_return_type = flow_written_return_type(current_symbol)
	# A definition's labels are scoped to its own signature. Preserve the
	# already-retained prototype, but capture this written result alongside
	# the new parameter types instead of mixing two label namespaces.
	if (type_safe_kind(declared_return_type) || type_safe_kind(written_return_type)):
		declared_return_type = written_return_type
		save_int(table + current_symbol + 6, declared_return_type)
	if (type_num_args(declared_return_type) > 0): number_of_args = 1
	int param_count = 0
	int saw_default = 0
	int is_w_variadic = 0
	int function_start = codepos /* keep track of start for length comp */
	dwarf_params_begin(current_symbol) /* DWARF: parameters precede the prologue */
	# Inlining (unit A5, compiler/inline_table.w): a record of this
	# definition, filled by the parameters and the body below
	inline_definition_begin(current_symbol, last_global_declaration, declared_return_type)
	# Effect set (unit F1, compiler/effects.w): the record the body's
	# calls and stores fill, checked against the declaration's marks
	effects_definition_begin(current_symbol, last_global_declaration)
	int is_c_variadic = 0
	while (accept(c")") == 0):
		if (is_w_variadic): error(c"variadic parameter must be the last parameter")
		param_count = param_count + 1
		number_of_args = number_of_args + 1
		# A trailing '...' (optionally named) declares a C-variadic
		# definition for --c-abi: the name is a void* parameter holding
		# the System V va_list its entry builds for the call
		# (code_generator/c_abi.w, lib/c_va.w).
		if (accept(c".")):
			expect(c".")
			expect(c".")
			int va_type = type_lookup_pointer(c"void", 1)
			sym_record_param_type(current_symbol, param_count, va_type)
			if (peek(c")") == 0):
				sym_declare(token, va_type, 'A', number_of_args, 1)
				inline_note_parameter(token, va_type)
				pointer_indirection = 0
				get_token()
			else: inline_note_parameter(0, va_type)
			expect(c")")
			is_c_variadic = 1
			break
		int type = type_name()
		seg_storage_check(type, c"a parameter")
		# "T... name" declares a W variadic function: the callee sees the
		# trailing arguments as a T[] slice parameter.
		if (accept(c".")):
			expect(c".")
			expect(c".")
			if (saw_default):
				error(c"a variadic parameter cannot follow parameters with default values")
			if (param_count > sym_max_param_slots):
				error(c"variadic functions support at most 10 parameters")
			int elem = type_unqualified(type)
			if ((type_num_args(elem) > 0) | type_is_array(elem) | type_is_slice(elem) |
					type_is_map(elem) | type_is_set(elem) | type_is_list(elem) |
					(type_get_size(elem) != word_size)):
				error(c"variadic parameter element type must be word-sized")
			if (type_is_var(elem)): error(c"variadic parameter element type cannot be var")
			type = type_get_slice(type)
			is_w_variadic = 1
		if (type_is_array(type)):
			error(c"fixed array parameter is not implemented; use T[] instead")
		# Record the declared type so call sites can check arguments
		sym_record_param_type(current_symbol, param_count, type)
		/* this seems stupid, you could just have (typename) with no identifier */
		if (peek(c")") == 0):
			sym_declare(token, type, 'A', number_of_args, 1)
			inline_note_parameter(token, type)
			pointer_indirection = 0
			get_token()
		else: inline_note_parameter(0, type)

		# A by-value aggregate occupies several stack words; later
		# parameters address past all of them
		int arg_words = type_stack_words(type)
		if (arg_words > 1): number_of_args = number_of_args + arg_words - 1

		# "= constant" records a default; call sites push it for missing
		# trailing arguments. Once one parameter has a default, all that
		# follow must too.
		if (accept(c"=")):
			if (is_w_variadic): error(c"a variadic parameter cannot have a default value")
			if (type_is_var(type_unqualified(type))):
				error(c"default values are not supported on var parameters")
			saw_default = param_default_record(current_symbol, param_count, saw_default)
		else if (saw_default):
			error(c"parameter without a default follows a parameter with a default")

		accept(c",") /* ignore trailing comma */

	# Record the arity for call-site checks (definitions overwrite
	# whatever an earlier prototype recorded)
	save_int(table + current_symbol + 22, param_count)
	if (is_w_variadic): sym_set_w_variadic(current_symbol, param_count - 1)
	else: sym_set_w_variadic(current_symbol, -1)
	if (is_c_variadic): c_variadic_definition_note(current_symbol, param_count - 1)

	int* lifetime_order = function_lifetime_order(current_symbol, declared_return_type, param_count)
	# K2 (--overflow=trap): the body wraps when the definition carries
	# '@wrapping' (grammar/object_attributes.w) or, for sources the seed
	# compiles, the comment '# overflow: wrap' directly after the ':'
	# below, which the tokenizer reports through overflow_def_serial
	int outer_wrap_fn = overflow_wrap_fn
	int outer_def_serial = overflow_def_serial
	overflow_wrap_fn = attribute_wrapping
	attribute_wrapping = 0
	overflow_def_serial = token_serial
	if (accept(c";")):
		# a prototype compiles no body: the mark belongs on the definition
		if (overflow_wrap_fn):
			overflow_wrap_fn = outer_wrap_fn
			error(c"'@wrapping' must precede a function definition")
		overflow_wrap_fn = outer_wrap_fn
		overflow_def_serial = outer_def_serial
		inline_definition_abandon()
		effects_definition_prototype()
		if (ast_retain_mode):
			int prototype = retained_enter(retained_function, filename, retained_start, retained_line, retained_column, last_global_declaration)
			retained_function_prototype_parameters(current_symbol, written_return_type, lifetime_order)
			retained_leave(prototype, token_start_offset)
	else:
		# 'asm <isa>:' blocks opening the body (grammar/asm_function.w): 1
		# when the target's block is the whole function, else the token is
		# the ':' of the portable body, compiled below as usual.
		int asm_body = asm_function_body(current_symbol, last_global_declaration)
		if (asm_body): effects_note_construct(effect_reason_asm_body)
		if (asm_body && retained_semantic_mode):
			int binding = retained_binding_note(current_symbol, retained_parent)
			if (binding >= 0): retained_bindings[binding].assembly_body = 1
		# The body's span and the counters its inlining facts are deltas
		# of (compiler/inline_table.w), before anything of it is read
		inline_body_begin(is_w_variadic, generic_subst_block != 0, asm_body != 0, 0)
		# Register promotion (compiler/regalloc_scan.w): look ahead over
		# the body for the locals worth a callee-saved register, so the
		# prologue below (either path) can push them. A whole-asm function
		# has no W body to scan.
		if (asm_body == 1): regalloc_function_end()
		else:
			# an asm block's entry is the symbol: no register entry (O5)
			rg_asm_body = asm_body != 0
			regalloc_function_scan(current_symbol, is_w_variadic)
			rg_asm_body = 0
		if (asm_body == 1): save_int(table + current_symbol + 14, codepos - function_start)
		else if (ast_expressions_mode >= 2): ast_function_body(current_symbol, function_start, ast_function_native, written_return_type, retained_line, retained_column, lifetime_order)
		else:
			be_function_define(current_symbol, last_global_declaration)
			# On arm64 sign and push the return address (x30) onto the W stack
			# so the callee has the same [return-slot | args] layout the x86
			# backend relies on. On x86/x64 push ebp ; mov ebp,esp to keep the
			# frame-pointer chain lib/stack_trace.w walks. On wasm this opens
			# the function's size-prefixed code-section unit.
			be_function_prologue()
			profile_function_enter(current_symbol, last_global_declaration)   # P1: --profile-generate
			# x86/x64: the saved frame pointer is one more word on the W stack
			int frame_words = be_frame_words()
			stack_pos = stack_pos + frame_words
			current_function_symbol = current_symbol
			enclosing_tab_level = 0
			# Record the argument word count for the debugger's
			# runtime argument addressing
			debug_func_note(function_start, number_of_args)
			# Fall-through defers are emitted when the body block closes,
			# while its locals are still in scope: arm the flag statement()
			# consumes when it opens the body block.
			defer_reset()
			defer_function_body_pending = 1
			contract_body_pending = 1
			int outer_label_base = goto_label_base
			int outer_pending_base = goto_pending_base
			goto_scope_begin()
			char* function_name = strclone(last_global_declaration)
			int outer_saw_return = flow_saw_return
			flow_saw_return = 0
			statement()
			check_missing_return(written_return_type, function_name, retained_line, retained_column)
			flow_function_finished(function_name)
			flow_saw_return = outer_saw_return
			free(function_name)
			goto_scope_end(outer_label_base, outer_pending_base)
			defer_reset()
			be_return_bare()
			be_function_epilogue()
			stack_pos = stack_pos - frame_words
			# Store length to symbol table:
			save_int(table + current_symbol + 14, codepos - function_start)
		inline_body_end()
		effects_definition_end(function_is_noreturn(effects_cur_name))
		overflow_wrap_fn = outer_wrap_fn
		overflow_def_serial = outer_def_serial

	table_pos = n


void ast_global_declaration(int binding, int type, char* init_name);
void ast_thread_local_declaration(int binding, int type);
void emit_global_type_storage(int type);
void emit_global_storage(int type);
void emit_data_global_storage(int type, int base_vaddr);


# A record of size 0 (one nesting only empty records) still gets a word:
# every global keeps an address of its own, so it never shares a vaddr
# -- or, in an object, a section -- with the next declaration. So does
# the payload of a fixed array of empty records, which would otherwise
# start where the next declaration does (its descriptor header comes
# first).
int global_storage_size(int type):
	int bytes = word_size
	int declared_size = type_get_size(type)
	if ((type_num_args(type) > 0) | (declared_size > word_size)): bytes = declared_size
	if (bytes < 1): bytes = word_size
	if (type_is_array(type_canonical(type)) && (declared_size <= 2 * word_size)): bytes = 2 * word_size + word_size
	return ((bytes + word_size - 1) >> word_size_log2) << word_size_log2


# Globals declared while their record type had no fields yet: C's
# 'static struct s x;' ahead of the struct body. Their word-sized
# reservation (incomplete_global_addresses, code_generator/
# code_emitter.w) is too small once the body adds fields, so when the
# type completes the record moves to fresh storage of its full size;
# the address slots and pointer cells that took its address meanwhile
# are retargeted (the type had no fields, so they all hold its start).
list[int] incomplete_global_symbols
list[int] incomplete_global_types


int incomplete_global_type(int type):
	int t = type_canonical(type)
	if (type_get_pointer_level(t) != 0): return 0
	if ((type_get_kind(t) != 0) && (type_get_kind(t) != type_kind_union)): return 0
	return (type_num_args(t) == 0) && (type_get_size(t) == 0)


void incomplete_global_note(int t, int type):
	if ((data_split == 0) || (incomplete_global_type(type) == 0)): return;
	if (cast(int, incomplete_global_symbols) == 0):
		incomplete_global_symbols = new list[int]
		incomplete_global_types = new list[int]
		incomplete_global_addresses = new list[int]
		incomplete_global_slots = new list[int]
	incomplete_global_symbols.push(t)
	incomplete_global_types.push(type)
	incomplete_global_addresses.push(sym_value_at(t))


void incomplete_global_move(int t, int type, int old):
	int bytes = global_storage_size(type)
	if (bytes <= word_size): return;
	int moved = emit_data_zeros(bytes)
	emit_data_global_storage(type, moved)
	sym_set_value_at(t, moved)
	for i in range(incomplete_global_slots.length):
		int pos = incomplete_global_slots[i]
		if ((pos >= 0) && (pos <= codepos - 4) && (be_addr_slot_read(pos) == old)): be_addr_slot_write(pos, moved)
	for r in range(rebase_count):
		int cell = load_i(rebase_table + r * 8, 8) - data_offset
		if ((cell >= 0) && (cell <= datapos - word_size) && (load_i(data + cell, word_size) == old)): save_i(data + cell, moved, word_size)
	if ((cast(int, const_global_addresses) != 0) && (const_global_addresses.get(t, -1) == old)): const_global_addresses[t] = moved


# The record type type_index just got its fields.
void incomplete_global_complete(int type_index):
	if (cast(int, incomplete_global_symbols) == 0): return;
	int canonical = type_canonical(type_index)
	int i = 0
	while (i < incomplete_global_symbols.length):
		if (type_canonical(incomplete_global_types[i]) == canonical):
			incomplete_global_move(incomplete_global_symbols[i], incomplete_global_types[i], incomplete_global_addresses[i])
			int last = incomplete_global_symbols.length - 1
			incomplete_global_symbols[i] = incomplete_global_symbols[last]
			incomplete_global_types[i] = incomplete_global_types[last]
			incomplete_global_addresses[i] = incomplete_global_addresses[last]
			incomplete_global_symbols.pop()
			incomplete_global_types.pop()
			incomplete_global_addresses.pop()
		else: i = i + 1


# Define a mutable global variable's symbol and reserve its storage. With
# the W^X split active (data_split, set for every file target), storage
# goes into the RW data segment so the executable image stays read-execute;
# otherwise (the Linux in-process REPL/wdbg path) it stays inline in the single
# executed buffer, as before. Read-only globals (enum constants,
# string/JSON blobs) keep using the code segment.
void define_global_variable(int current_symbol, int decl_type):
	if (data_split == 0):
		# arm64 in process (repl/jit_arm64.w): an atomic on a misaligned word faults
		if (target_isa == 1): emit_zeros((8 - (codepos & 7)) & 7)
		inline_global_pad()
		sym_define_global(current_symbol)
		emit_global_storage(decl_type)
		inline_global_pad()
		return
	# Reserve the whole record up front so the symbol's address is the data
	# segment vaddr of its first byte, then fill in the fields.
	int bytes = global_storage_size(decl_type)
	int base_vaddr = emit_data_zeros(bytes)
	sym_define_global_at(current_symbol, base_vaddr)
	emit_data_global_storage(decl_type, base_vaddr)


# Initialize array descriptors inside an already-zeroed data-segment record
# at virtual address `vaddr`. Mirrors emit_global_type_storage's recursion:
# a fixed array gets its {data-pointer, length} header (the payload sits
# right after it), and a struct recurses into each field at its layout
# offset. Scalars stay zero. base_vaddr - data_offset maps a vaddr back to
# the data buffer.
void emit_data_global_storage(int type, int vaddr):
	if (type_is_array(type)):
		save_i(data + (vaddr - data_offset), vaddr + 2 * word_size, word_size)
		save_i(data + (vaddr - data_offset + word_size), type_get_array_length(type), word_size)
		# The header's data pointer is an absolute vaddr in the RW data
		# segment: record it so the entry stub slides it under PIE. Only
		# the arm64 writers emit the table; for the fixed-base x86/x64/
		# win64 splits the note is a harmless no-op (nothing walks it).
		rebase_note(vaddr)
		# Elements that hold arrays carry their own headers (issue #701)
		int element_type = type_get_element_type(type)
		if (type_has_array_field(element_type)):
			int element_size = type_get_size(element_type)
			for e in range(type_get_array_length(type)):
				emit_data_global_storage(element_type, vaddr + 2 * word_size + e * element_size)
	else if (type_num_args(type) > 0):
		int i = 0
		while (i < type_num_args(type)):
			emit_data_global_storage(type_get_field_type_at(type, i), vaddr + type_get_field_offset_at(type, i))
			i = i + 1


# Store a top-level declaration's constant initializer into the storage
# define_global_variable just reserved. The symbol's recorded address is
# a vaddr in whichever segment holds it — the data segment under the W^X
# split, the code image otherwise (the same two cases
# parse_constant_literal reads an enum constant back from).
void write_global_initial_value(int current_symbol, int type, int value):
	int addr = sym_value_at(current_symbol)
	int bytes = word_size
	int declared_size = type_get_size(type)
	if ((type_get_pointer_level(type) == 0) & (declared_size > 0) & (declared_size < word_size)):
		bytes = declared_size
	if (data_split): save_i(data + (addr - data_offset), value, bytes)
	else: save_i(code + (addr - code_offset), value, bytes)


# Reject value shapes whose storage is not a single scalar word: their
# initializer would have to run code (descriptors, element copies), which
# a top-level declaration has no place to run.
void global_initializer_check_type(char* name, int type):
	int t = type_canonical(type)
	int ok = 1
	if (type_num_args(t) > 0): ok = 0
	if (type_is_array(t) | type_is_slice(t)): ok = 0
	if (type_is_map(t) | type_is_set(t) | type_is_list(t)): ok = 0
	if (type_is_string(t)): ok = 0
	if (type_float_kind(t)): ok = 0
	if (ok): return;
	diag_part(c"cannot initialize global '")
	diag_part(name)
	error_type(c"' of type '", type, c"' at its declaration; assign it inside a function")


# Address initializers at file scope, the static pointer tables C code
# translates to: 'int* p = &g' (a global object), 'int fp = f' (a
# function), 'char* s = c"text"' (bytes placed in the code image). The
# word holds the target's linked address and is a rebase cell, so PIE
# startup, dynamic RELATIVE relocations and --emit=obj R_X86_64_64
# records all cover it. A function still only prototyped is resolved
# once the whole program is compiled (global_address_finish).
list[int] global_address_cells
list[int] global_address_symbols
# Forward references by name (symbol -1 above): a global or function not
# yet declared where the initializer names it, so cyclic static data
# ('a' holding &b while 'b' holds &a) needs no ordering. Names are
# strclone'd char* kept as words; offsets add to a global's address.
list[int] global_address_names
list[int] global_address_offsets


void global_address_store(int cell, int value):
	if (data_split): save_i(data + (cell - data_offset), value, word_size)
	else: save_i(code + (cell - code_offset), value, word_size)
	rebase_note(cell)


int global_is_address_target(int t):
	return (t >= 0) && (table[t + 1] == 'D') && (load_int(table + t + 10) == 1) && (sym_is_thread_local(t) == 0)


# The address '&g' stores: a fixed array's elements (past its {data,
# length} header), as in C, where the array's name is its first element.
# An 'extern T[] g' name is a pointer cell: '&g' is the C array itself,
# the placeholder space the cell points at.
int global_address_of(int t):
	if (data_split && object_symbol_is_extern_pointer(t)): return load_i(data + (sym_value_at(t) - data_offset), word_size)
	if (type_is_array(type_canonical(load_int(table + t + 6)))): return sym_value_at(t) + 2 * word_size
	return sym_value_at(t)


# Under --emit=obj, the cell holding '&t' or '&t + n' relocates against
# t (its piece, or an extern's symbol), whatever the offset.
void global_address_note_extern(int cell, int t):
	if (elf_object): object_note_address_base(cell, global_address_of(t))


void global_address_finish():
	if (cast(int, global_address_cells) == 0): return;
	for i in range(global_address_cells.length):
		int t = global_address_symbols[i]
		int value = 0
		char* name = cast(char*, global_address_names[i])
		if (t < 0):
			t = sym_lookup(name)
			if (global_address_offsets[i] >= 0):
				# '&name': a global variable declared after the initializer
				if (global_is_address_target(t) == 0):
					error3(c"'&' in a global initializer needs a global variable, got '", name, c"'")
				global_address_note_extern(global_address_cells[i], t)
				global_address_store(global_address_cells[i], global_address_of(t) + global_address_offsets[i] - 1)
				continue
			if ((t < 0) || (load_int(table + t + 10) != 2)):
				error3(c"function '", name, c"' used in a global initializer is never defined")
		if (table[t + 1] != 'D'):
			error3(c"function '", sym_record_name(t), c"' used in a global initializer is never defined")
		value = sym_value_at(t)
		if (c_abi_mode): value = c_abi_static_function_value(t, global_address_cells[i])
		global_address_store(global_address_cells[i], value)
	global_address_cells = 0
	global_address_symbols = 0
	global_address_names = 0
	global_address_offsets = 0


# Defer the word at cell until the whole program is compiled: symbol t
# (a prototyped function), or, with t = -1, the name -- a function, or
# with offset >= 0 a global variable whose address plus offset - 1 the
# word receives (offset -1 marks a function name).
void global_address_defer(int cell, int t, char* name, int offset):
	if (data_split == 0):
		if (offset < 0): error3(c"function '", name, c"' must be defined before a global initializer takes its address")
		error3(c"global '", name, c"' must be defined before a global initializer takes its address")
	if (cast(int, global_address_cells) == 0):
		global_address_cells = new list[int]
		global_address_symbols = new list[int]
		global_address_names = new list[int]
		global_address_offsets = new list[int]
	global_address_cells.push(cell)
	global_address_symbols.push(t)
	global_address_names.push(cast(int, strclone(name)))
	global_address_offsets.push(offset)


# 1 when the current token opens an address form: '&global', a c"..."
# literal, or the name of a function. With forward set (brace
# initializers), an identifier that names nothing yet is a function
# defined later.
int global_address_form_ahead(int forward):
	if (peek(c"&") || ((token[0] == 'c') && (token[1] == '"'))): return 1
	int t = sym_lookup(token)
	if (t >= 0): return load_int(table + t + 10) == 2
	if ((forward == 0) || (is_ident_start_byte(token[0]) == 0) || (nextc == '.')): return 0
	if ((type_lookup(token) >= 0) || peek(c"const") || peek(c"fn") || generic_type_starts_here()): return 0
	return 1


# Parse the address form at the current token (global_address_form_ahead
# said there is one) and store the address into the word at cell.
# '&global' may carry a constant byte offset ('&table + 16', '&s - 8'),
# the C '&a[i]' / '&s.field' forms with the offset folded in; the global
# may be declared later in the program.
void global_address_form(char* name, int cell):
	if (target_isa == 2): error(c"address initializers for globals are not supported on the wasm target")
	int t = -1
	int value = 0
	if (accept(c"&")):
		t = sym_lookup(token)
		if ((t >= 0) && (global_is_address_target(t) == 0)):
			error3(c"'&' in a global initializer needs a global variable, got '", token, c"'")
		if ((t < 0) && (is_ident_start_byte(token[0]) == 0)):
			error3(c"'&' in a global initializer needs a global variable, got '", token, c"'")
		char* target = strclone(token)
		if (t >= 0):
			retained_initializer_note(name, retained_initializer_global, 0, t, 0, 0)
			value = global_address_of(t)
		get_token()
		int offset = 0
		if (accept(c"+")): offset = parse_constant_literal(c"address offset in initializer for global", name)
		else if (accept(c"-")): offset = 0 - parse_constant_literal(c"address offset in initializer for global", name)
		if (t < 0):
			global_address_defer(cell, -1, target, offset + 1)
			free(target)
			return
		free(target)
		global_address_note_extern(cell, t)
		value = value + offset
	else if ((token[0] == 'c') && (token[1] == '"')):
		int length = process_prefixed_string_literal()
		retained_initializer_note(name, retained_initializer_string, 0, -1, token, length)
		if (elf_object):
			token[length] = 0
			value = object_rodata_bytes(token, length + 1)
		else:
			value = code_offset + codepos
			emit(length, token)
			emit_int8(0)
			be_align_code()
		get_token()
	else:
		t = sym_lookup(token)
		if (t < 0):
			# A function defined later (brace initializers only)
			global_address_defer(cell, -1, token, -1)
			get_token()
			return
		retained_initializer_note(name, retained_initializer_function, 0, t, 0, 0)
		get_token()
		if (peek(c"(")):
			# 'int g = f()' is a call, not an address: report it as the
			# non-constant initializer it is.
			diag_part(c"initializer for global '")
			diag_part(name)
			error3(c"' must be a compile-time constant, got '", sym_record_name(t), c"'")
		if (table[t + 1] != 'D'):
			if (data_split == 0): error3(c"function '", sym_record_name(t), c"' must be defined before a global initializer takes its address")
			global_address_defer(cell, t, sym_record_name(t), -1)
			return
		value = sym_value_at(t)
		if (c_abi_mode): value = c_abi_static_function_value(t, cell)
	global_address_store(cell, value)


# 1 when the initializer at the current token is an address form, which
# it then consumes and stores into the global at cell.
int global_address_initializer(char* name, int cell, int type):
	if (global_address_form_ahead(0) == 0): return 0
	if ((type_get_pointer_level(type) == 0) && (type_get_size(type) != word_size)):
		diag_part(c"global '")
		diag_part(name)
		error_type(c"' holds an address and needs a pointer or word-sized type, not '", type, c"'")
	global_address_form(name, cell)
	return 1


# Store the low `width` bytes of value at a global's address, in whichever
# segment holds it (see write_global_initial_value).
void global_data_store(int addr, int value, int width):
	if (data_split): save_i(data + (addr - data_offset), value, width)
	else: save_i(code + (addr - code_offset), value, width)


void global_data_overflow(char* name, int type):
	diag_part(c"brace initializer for global '")
	diag_part(name)
	error_type(c"' does not fit in its type '", type, c"'")


# 'T name = {item, ...}' at file scope: static data laid out byte for byte
# in the global's storage, so a struct, a fixed array (its elements) or a
# scalar can hold C-layout data that is in the image at link time,
# with no code run before main -- what C translators and kernels need for
# ops tables, page tables and string tables. Items are placed one after
# another with no implicit alignment:
#
#	'int32 5', 'uint8 -1'      an integer of the named type's width
#	'&g', '&g + 8', 'f', c"s"  an address word (also after a word-sized
#	                           type: 'char* c"s"')
#	'pad 8'                    that many zero bytes
#
# Bytes after the last item stay zero. Values are 32-bit constants
# sign-extended to the item's width; wider values are spelled as two
# 'uint32' halves (low first). Address words are rebase cells, so PIE
# executables and --emit=obj relocations (R_X86_64_64) cover them.
int global_brace_initializer(char* name, int addr, int type):
	if (peek(c"{") == 0): return 0
	int t = type_canonical(type)
	int size = type_get_size(t)
	if (type_is_array(t)):
		# A fixed array's items fill its elements, after the header
		if (type_has_array_field(type_get_element_type(t)) == 0):
			addr = addr + 2 * word_size
			size = size - 2 * word_size
			t = type_get_element_type(t)
	if (type_is_array(t) || type_is_slice(t) || type_has_array_field(t) || type_is_map(t) || type_is_set(t) || type_is_list(t) || type_is_string(t)):
		diag_part(c"brace initializer for global '")
		diag_part(name)
		error_type(c"' needs a type without nested array headers or runtime storage, not '", type, c"'")
	if ((type_get_pointer_level(type) > 0) || (size < 1)): size = word_size
	get_token()
	int pos = 0
	while (peek(c"}") == 0):
		if (peek(c"pad") && (type_lookup(c"pad") < 0)):
			get_token()
			int n = parse_constant_literal(c"padding in initializer for global", name)
			if (n < 0): error(c"padding size must not be negative")
			if (pos + n > size): global_data_overflow(name, type)
			pos = pos + n
		else:
			int width = word_size
			if (global_address_form_ahead(1) == 0):
				int item_type = type_name()
				if (type_get_pointer_level(item_type) == 0):
					width = type_get_size(item_type)
					if ((type_num_args(item_type) > 0) || type_float_kind(item_type) || ((width != 1) && (width != 2) && (width != 4) && (width != 8))):
						error_type(c"brace initializer items must be integer or pointer types, not '", item_type, c"'")
			if (pos + width > size): global_data_overflow(name, type)
			if (global_address_form_ahead(1)):
				if (width != word_size): error(c"an address item in a brace initializer needs a word-sized type")
				global_address_form(name, addr + pos)
			else: global_data_store(addr + pos, parse_constant_literal(c"initializer for global", name), width)
			pos = pos + width
		if (accept(c",") == 0): break
	expect(c"}")
	return 1


# 'int x = 5' at file scope: a global declaration carrying a compile-time
# constant initializer, stored straight into the global's reserved bytes
# (the C model — no init code runs before main). This exists so a REPL
# session's own spelling round-trips: ':save' writes the entries verbatim
# and the saved file has to compile standalone (docs/projects/repl.md).
# Non-constant initializers are rejected here with a diagnostic naming
# the global, instead of the bare "valid primary expression" parse error
# the '=' used to produce.
void global_initializer(char* name, int current_symbol, int decl_type):
	if (global_brace_initializer(name, sym_value_at(current_symbol), decl_type)): return;
	global_initializer_check_type(name, decl_type)
	if (global_address_initializer(name, sym_value_at(current_symbol), decl_type)): return;
	int value = parse_constant_literal(c"initializer for global", name)
	retained_initializer_note(name, retained_initializer_constant, value, -1, 0, 0)
	write_global_initial_value(current_symbol, decl_type, value)


void emit_global_storage(int type):
	int bytes = global_storage_size(type)
	int start = codepos
	emit_global_type_storage(type)
	emit_zeros(bytes - (codepos - start))


void emit_global_type_storage(int type):
	if (type_is_array(type)):
		emit_target_word(code_offset + codepos + 2 * word_size)
		emit_target_word(type_get_array_length(type))
		int element_type = type_get_element_type(type)
		if (type_has_array_field(element_type) == 0):
			emit_zeros(type_get_size(type) - 2 * word_size)
			return
		# Elements that hold arrays carry their own headers (issue #701)
		for e in range(type_get_array_length(type)):
			emit_global_type_storage(element_type)
	else if (type_has_array_field(type)):
		int start = codepos
		int i = 0
		while (i < type_num_args(type)):
			# Pad up to the field's layout offset, then to the record's size
			emit_zeros(start + type_get_field_offset_at(type, i) - codepos)
			emit_global_type_storage(type_get_field_type_at(type, i))
			i = i + 1
		emit_zeros(start + type_get_size(type) - codepos)
	else: emit_zeros(type_get_size(type))


# 1 when the current top-level token cannot open a declaration, so it
# must begin script mode's implicit main (docs/projects/golf_ergonomics.md).
# Everything a declaration can start with stays on the declaration path:
# type names (including const/container/generic-struct types), generator
# definitions and the 'name name' / 'name* name' shape of a definition
# whose return type is not yet known (generic type parameters like
# 'T identity[T](T x)'). Statement keywords, calls, assignments and
# 'name :=' declarations all fall through to script mode.
int script_statement_starts_here():
	if (peek(c"const") || safe_qualifier_ahead()): return 0
	if (peek(c"map") & (nextc == '[')): return 0
	if (peek(c"set") & (nextc == '[')): return 0
	if (peek(c"list") & (nextc == '[')): return 0
	if (type_lookup(token) >= 0): return 0
	if (generic_type_starts_here()): return 0
	# 'alias.TypeName name' opens a declaration through the qualified
	# type spelling (grammar/import_statement.w)
	if (import_alias_type_ahead(0) >= 0): return 0
	if (peek(c"generator") & (nextc != '*')): return 0
	# Statement keywords are never declaration starts
	if (peek(c"if") | peek(c"while") | peek(c"for") | peek(c"switch") |
			peek(c"return") | peek(c"break") | peek(c"continue") | peek(c"yield") |
			peek(c"pass") | peek(c"debugger") | peek(c"defer")):
		return 1
	int c0 = token[0]
	int is_ident = is_ident_start_byte(c0)
	if (is_ident == 0): return 1
	# 'name name' or 'name * name' is the shape of a declaration whose
	# type this pass cannot know yet (a generic definition's return type
	# parameter); no statement juxtaposes two identifiers, so scan one
	# step ahead with the reparse save/seek/restore trick.
	char* save = generic_reparse_save()
	get_token()
	while (accept(c"*")) { }
	int c1 = token[0]
	int next_is_ident = is_ident_start_byte(c1)
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	if (next_is_ident): return 0
	return 1


# 1 for tokens that always open a declaration; script mode rejects them
# after the first top-level statement with a clear error instead of the
# confusing expression-parse failure they would produce.
int script_declaration_keyword():
	if (peek(c"import") | peek(c"struct") | peek(c"union") | peek(c"enum")): return 1
	if (peek(c"extern") | peek(c"c_lib") | peek(c"c_import")): return 1
	# 'message Name:' (grammar/protobuf_builtin.w), unless shadowed
	if (peek(c"message") & (nextc == ' ')):
		if ((type_lookup(token) < 0) & (sym_lookup(token) < 0)): return 1
	if (peek(c"generator") & (nextc != '*')): return 1
	# 'kernel name(...)' is a declaration unless a user type or symbol
	# named 'kernel' shadows the marker (e.g. 'kernel = 5' assigning to
	# a global of that name stays a statement).
	if (peek(c"kernel")):
		if ((type_lookup(token) < 0) & (sym_lookup(token) < 0)): return 1
	return 0


# 1 when the upcoming statement has the 'type stars name (' shape of a
# function definition, which cannot appear after the first top-level
# statement; the scan-ahead gives it a clear diagnostic instead of the
# statement parser's confusing "';' expected, found '('".
int script_function_definition_ahead():
	if ((peek(c"const") | safe_qualifier_ahead() | (type_lookup(token) >= 0) | generic_type_starts_here()) == 0): return 0
	char* save = generic_reparse_save()
	get_token()
	while (accept(c"*")) { }
	int c1 = token[0]
	int next_is_ident = is_ident_start_byte(c1)
	int is_definition = 0
	if (next_is_ident):
		if (nextc == '('): is_definition = 1
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	return is_definition


# An 'export'-marked definition registers its typed signature for a host
# ABI adapter: wasm module exports or x64 --shared/--static functions.
# Ordinary native executable builds accept the marker without changing
# their internal W calling convention.
void export_function_note(int t, char* name, int ret_type):
	if ((target_isa != 2) && (elf_shared == 0) && (elf_static == 0)): return;
	if (sym_w_variadic_fixed_args(t) >= 0): error(c"cannot export a variadic function")
	int n = sym_num_args(t)
	if (n > sym_max_param_slots): error(c"exported functions support at most 10 parameters")
	if ((type_num_args(ret_type) > 0) & (type_get_pointer_level(ret_type) == 0)):
		error(c"cannot export a function returning a struct by value")
	int ret_kind = 1
	if (ffi_type_class(ret_type) == 1): ret_kind = 2
	if ((elf_shared || elf_static) && (ffi_type_class(ret_type) == 2)): ret_kind = 3
	if (type_get_pointer_level(ret_type) == 0):
		if (strcmp(type_get_name(ret_type), c"void") == 0): ret_kind = 0
	char* classes = cast(char*, malloc(n + 1))
	for i in range(n):
		int ptype = sym_param_type(t, i)
		if ((type_stack_words(ptype) != 1) || ((elf_shared || elf_static) && (type_num_args(ptype) > 0) && (type_get_pointer_level(ptype) == 0))):
			error(c"exported function parameters must be single words")
		classes[i] = 0
		if (ffi_type_class(ptype) == 1): classes[i] = 1
		if ((elf_shared || elf_static) && (ffi_type_class(ptype) == 2)): classes[i] = 2
	wasm_export_add(t, name, n, classes, ret_kind)
	free(classes)


/*
Script mode: top-level statements compile into an implicit

	int main():

so tiny programs need no entry-point boilerplate. The first top-level
token that cannot start a declaration opens the function; every
remaining token in the file must belong to a statement (v1 keeps the
single-pass emitter simple: declarations must come before the first
top-level statement). The implicit main plugs into the normal entry
chain: lib.lib's _main calls it when the prelude or an import pulled
lib.lib in, and the ELF entry's direct 'main' fallback covers programs
that never imported anything.
*/
void script_main():
	if (ast_expressions_mode >= 2):
		ast_script_main()
		return
	int int_type = type_lookup(c"int")
	int current_symbol = sym_declare_global(c"main", int_type, 2)
	int n = table_pos
	number_of_args = 0
	int function_start = codepos
	save_int(table + current_symbol + 22, 0) /* param_count */
	sym_set_w_variadic(current_symbol, -1)
	be_function_define(current_symbol, c"main")
	be_function_prologue()
	profile_function_enter(current_symbol, c"main")   # P1: --profile-generate
	stack_pos = stack_pos + be_frame_words()
	current_function_symbol = current_symbol
	enclosing_tab_level = 0
	debug_func_note(function_start, number_of_args)
	defer_reset()
	int outer_label_base = goto_label_base
	int outer_pending_base = goto_pending_base
	goto_scope_begin()
	while (token[0] != 0):
		if (script_declaration_keyword()):
			error(c"declarations must come before the first top-level statement")
		if (script_function_definition_ahead()):
			error(c"declarations must come before the first top-level statement")
		statement()
	goto_scope_end(outer_label_base, outer_pending_base)
	# Fall-through exit: run deferred statements, then return 0
	defer_emit_all()
	defer_reset()
	if (be_frame_words()):
		mov_eax_int(0)
		be_return(stack_pos)
	else:
		be_pop(stack_pos)
		mov_eax_int(0)
		ret()
	stack_pos = 0
	be_function_epilogue()
	save_int(table + current_symbol + 14, codepos - function_start)
	table_pos = n


# 1 when a thread_local of this type would need storage initialized at
# startup: a fixed array's {data, length} header points into the
# variable's own storage, which differs per thread. Scalars, pointers and
# structs of them are all-zero at startup, which is what a fresh TLS
# block holds.
int thread_local_type_needs_init(int type):
	if (type_is_array(type)): return 1
	int i = 0
	while (i < type_num_args(type)):
		if (thread_local_type_needs_init(type_get_field_type_at(type, i))): return 1
		i = i + 1
	return 0


# 'thread_local type name' at top level (docs/projects/thread_local.md):
# every thread gets its own zero-initialized copy. The variable's
# symbol value is its byte offset in the per-thread TLS block (word 0 is
# the block's self pointer); sym_get_value turns it into an address
# through gs (x64) / fs (x86), the register libc leaves alone. The main thread's block lives in the data
# segment and is installed by the entry thunk elf_finish_entry_patch
# emits; lib/thread.w installs one per spawned thread.
void thread_local_declaration():
	if ((target_isa != 0) || (target_os != 0)):
		error(c"thread_local is only supported on the x86 and x64 Linux targets")
	if ((data_split == 0) && (tls_inprocess_capacity == 0)): error(c"thread_local is not supported in in-process compiles outside the REPL and wdbg")
	int start = token_start_offset
	int decl_type = type_name()
	if (thread_local_type_needs_init(decl_type)):
		error(c"thread_local fixed arrays are not supported; use a pointer")
	ns_qualify_token()
	char* name = strclone(token)
	int line = diag_token_line
	int column = diag_token_column
	int current_symbol = sym_declare_global(token, decl_type, 1)
	get_token()
	if (peek(c"(")): error(c"thread_local applies to variables, not functions")
	if (peek(c"=")): error(c"thread_local variables cannot have an initializer; they start zeroed")
	accept(c";")
	if (ast_expressions_mode >= 2): ast_thread_local_declaration(current_symbol, decl_type)
	else:
		int offset = tls_reserve(global_storage_size(decl_type))
		sym_define_global_at(current_symbol, offset)
		sym_set_thread_local(current_symbol)
	defhash_note(name, c"global", decl_file_index(), line, column, start, token_start_offset)


void global_variable_declaration(int binding, int type, char* init_name):
	if (ast_expressions_mode >= 2):
		ast_global_declaration(binding, type, init_name)
	else:
		define_global_variable(binding, type)
		if (init_name): global_initializer(init_name, binding, type)
	const_global_define(binding, type)
	incomplete_global_note(binding, type)


# Attributes ('@section(...)', '@weak', ...; grammar/object_attributes.w)
# prefix the declaration that follows; one the item did not consume is an
# error.
void program_declaration();


# A global declared without an initializer; '@alias' reserves no storage.
void program_global(int current_symbol, int decl_type, char* init_name, char* name):
	if (object_attributes_global_alias(current_symbol, name, 0)): return
	global_variable_declaration(current_symbol, decl_type, init_name)
	object_attributes_global(current_symbol, name)


void program_item():
	attribute_count = 0
	if (peek(c"@")): object_attributes_parse()
	program_declaration()
	object_attributes_unconsumed()


void program_declaration():
	int current_symbol
	if (analysis_mode && peek(c"}")): error(c"unmatched '}' at module scope")
	if (import_statement()): return
	if (c_import_statement()): return
	if (namespace_declaration()): return
	if (using_statement()): return
	if (type_alias_declaration()): return
	if (struct_declaration()): return
	if (union_declaration()): return
	if (enum_declaration()): return
	if (message_declaration()): return
	if (extern_statement()):
		object_attributes_extern(extern_last_name)
		return

	# Imports/structs may have consumed the rest of the file
	if (token[0] == 0): return;
	if ((token[0] == 'r') || (token[0] == 'e')): contract_clause_stray()

	# 'export' marks the next function definition as a host-callable
	# module export with its real typed signature on the wasm target
	# (export_function_note above); ordinary native executables accept and
	# ignore the marker, so one source compiles everywhere. Contextual
	# like 'kernel': a type or symbol named 'export' keeps the
	# identifier meaning.
	int export_pending = 0
	if (peek(c"export")):
		if ((type_lookup(token) < 0) & (sym_lookup(token) < 0)):
			get_token()
			export_pending = 1
			if ((peek(c"const") | safe_qualifier_ahead() | (type_lookup(token) >= 0)) == 0):
				error(c"'export' must be followed by a function definition")

	# 'static' marks the next function or global file-local, like C's:
	# a local symbol in an --emit=obj object (code_generator/c_abi.w);
	# other outputs accept and ignore it. Contextual like 'export'.
	int static_pending = 0
	if (peek(c"static")):
		if ((type_lookup(token) < 0) & (sym_lookup(token) < 0)):
			get_token()
			static_pending = 1
			if ((peek(c"const") | safe_qualifier_ahead() | (type_lookup(token) >= 0)) == 0):
				error(c"'static' must be followed by a function or global definition")

	# Script mode: a token that cannot start a declaration begins
	# the implicit main; it consumes the rest of the file
	if (script_statement_starts_here()):
		if (ns_current != 0): error3(c"statements are not allowed inside a namespace (found '", token, c"')")
		script_main()
		return;

	# 'defer' is only meaningful inside a function body
	if (peek(c"defer")): error(c"'defer' outside of a function")

	# 'thread_local type name': contextual like 'kernel', so a type
	# or symbol named thread_local keeps the identifier meaning.
	if (peek(c"thread_local")):
		if ((type_lookup(token) < 0) & (sym_lookup(token) < 0)):
			get_token()
			thread_local_declaration()
			return;

	# generator declarations: "generator type-name identifier (".
	# "generator*" is the struct type in a variable declaration, so
	# only a bare 'generator' token marks a declaration.
	if (peek(c"generator")):
		if (nextc != '*'):
			generator_declaration()
			return;

	# Captured here, before the generic scan-ahead, so it is the true
	# start of the declaration in both of generic_declaration_scan's
	# outcomes: a real generic (which 'continue's below, never
	# reaching defhash_note) or a plain declaration whose return type
	# it already scanned into generic_scanned_type (in which case
	# token itself has moved on to the declared name, so capturing
	# this any later would miss the return-type tokens).
	int defhash_start = token_start_offset
	profile_use_definition_start = defhash_start   # P2: --profile-use hashes the span from here
	# kernel declarations: "kernel identifier (" (implicit void
	# return). A user type or symbol named 'kernel' shadows the
	# marker, like the limb-intrinsic shadowing rule. Like generics,
	# kernel declarations 'continue' without reaching defhash_note.
	if (peek(c"kernel")):
		if ((type_lookup(token) < 0) & (sym_lookup(token) < 0)):
			kernel_declaration()
			return;

	# Generic function definitions ('T max[T](T a, T b):'): the scan
	# looks ahead past the return type for 'name[', capturing and
	# skipping the definition when it matches. When it does not, the
	# scanned tokens are rebuilt into generic_scanned_type and the
	# declared name is the current token (see grammar/generic.w).
	if (generic_declaration_scan()):
		object_attributes_generic(generic_def_count() - 1)
		if (ns_current != 0): error(c"generic declarations are not supported inside a namespace")
		if (export_pending): error(c"'export' is not supported on generic functions")
		if (static_pending): error(c"'static' is not supported on generic functions")
		return;

	# Now global variables + functions
	# TODO: variables THEN functions, not both
	int decl_type = generic_scanned_type
	if (decl_type < 0): decl_type = type_name()
	# defhash (docs/projects/build_system_next.md 4a): name/line/column
	# of the plain declaration below; the 'operator' overload branch
	# sets its own (wave plan C task 4f) since the real declared
	# symbol name, "operator", is shared by every overload in the
	# file and cannot be the recorded defhash name -- see
	# operator_definition's synthetic name (grammar/operator_overload.w).
	char* defhash_name = 0
	int defhash_line = 0
	int defhash_column = 0
	# 'operator' is a contextual keyword: followed by an operator
	# token it defines an overload (grammar/operator_overload.w);
	# otherwise it stays an ordinary declared name.
	if (peek(c"operator")):
		defhash_line = diag_token_line
		defhash_column = diag_token_column
		get_token()
		if (operator_definition_starts_here()):
			if (export_pending): error(c"'export' is not supported on operator overloads")
			if (static_pending): error(c"'static' is not supported on operator overloads")
			char* defhash_op_name = operator_definition(decl_type)
			defhash_note(defhash_op_name, c"operator", decl_file_index(), defhash_line, defhash_column, defhash_start, token_start_offset)
			return;
		# An ordinary declaration named operator is recorded (and retained)
		# like any other: it cannot collide with the overloads' names.
		defhash_name = strclone(c"operator")
		current_symbol = sym_declare_global(c"operator", decl_type, 1)
	else:
		ns_qualify_token()
		defhash_name = strclone(token)
		defhash_line = diag_token_line
		defhash_column = diag_token_column
		current_symbol = sym_declare_global(token, decl_type, 1)
		sym_claim_enum_name(current_symbol, decl_type)
		get_token()
	if (accept(c";")):
		if (export_pending): error(c"only functions can be exported")
		if (static_pending): object_note_static(current_symbol)
		program_global(current_symbol, decl_type, 0, defhash_name)
		if (defhash_name != 0):
			defhash_note(defhash_name, c"global", decl_file_index(), defhash_line, defhash_column, defhash_start, token_start_offset)

	else if (accept(c"(")):
		flow_definition_type = decl_type
		flow_definition_type_set = 1
		int code_start = codepos
		function_definition(current_symbol)
		object_attributes_function(current_symbol, defhash_name, code_start, codepos)
		if (c_abi_mode): c_abi_definition_note(current_symbol, defhash_name, export_pending, static_pending)
		else if (export_pending):
			export_function_note(current_symbol, defhash_name, decl_type)
		if (static_pending): object_note_static(current_symbol)
		if (defhash_name != 0):
			defhash_note(defhash_name, c"function", decl_file_index(), defhash_line, defhash_column, defhash_start, token_start_offset)

	else if (accept(c"=")):
		if (export_pending): error(c"only functions can be exported")
		if (static_pending): object_note_static(current_symbol)
		if (object_attributes_global_alias(current_symbol, defhash_name, 1) == 0):
			global_variable_declaration(current_symbol, decl_type, defhash_name)
			object_attributes_global(current_symbol, defhash_name)
		if (defhash_name != 0):
			defhash_note(defhash_name, c"global", decl_file_index(), defhash_line, defhash_column, defhash_start, token_start_offset)

	else:
		/*error(8)*/
		if (export_pending): error(c"only functions can be exported")
		if (static_pending): object_note_static(current_symbol)
		program_global(current_symbol, decl_type, 0, defhash_name)
		if (defhash_name != 0):
			defhash_note(defhash_name, c"global", decl_file_index(), defhash_line, defhash_column, defhash_start, token_start_offset)


void program():
	while (token[0]):
		# Imported modules establish their own declaration boundaries. Keep
		# their successful declarations available even if a sibling failed.
		# An unreadable import is structural and still stops analysis.
		if (analysis_mode && peek(c"import")): program_item()
		else: analysis_run(cast(int, program_item), 1)
