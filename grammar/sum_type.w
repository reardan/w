/*
Sum types: 'enum' declarations with payload variants, their construction
and the 'match' statement (docs/projects/sum_types.md).

	enum shape:
		circle(float r)
		rect(float w, float h)
		empty

An enum whose body has a variant followed by '(' is a sum type; every
other enum stays a plain integer enum (grammar/enum_declaration.w). A
sum type is an ordinary struct in the type table, so locals, fields,
parameters, returns, copies and pointers need nothing new:

	struct shape:              # word-sized storage, explicit layout
		int tag                # offset 0: the variant's index, 0..n-1
		shape$payload payload  # offset __word_size__

	union shape$payload:       # max variant size, rounded up to words
		shape$circle circle
		shape$rect rect        # unit variants have no member

	struct shape$circle:       # one packed struct per payload variant
		float r

'$' cannot appear in a source identifier, so the generated names never
collide with user types (the generic mangling's rule, grammar/generic.w).

Construction is 'shape.circle(1.5)', 'shape.rect(w: 2, h: 3)' and
'shape.empty', or the bare variant name when no symbol or type of that
name is in scope and exactly one non-generic sum type has the variant.
A generic enum ('enum option[T]:') instantiates like a generic struct,
and 'option[int].some(5)' constructs one. Both front ends build the
value in a stack temp like the struct value constructor
'T(a, b)' (grammar/unary_expression.w): the streaming grammar emits it
here, the AST front end retains it as nested constructor nodes
(grammar/ast_expression.w, ast_expression_sum_constructor).

	match s:
		case circle(r): ...
		case rect(w, _): ...
		case empty: ...

'match' is a shared statement rule in the way 'unsafe:' blocks are: the
scrutinee and the arm bodies go through expression() and statement(),
which take whichever front end is active, so under the AST front end
they are AST roots and AST statements. The scrutinee (a sum value or a
pointer to one) is evaluated once; arms test the tag in source order;
bindings are fresh locals holding copies of the payload fields. A match
without 'default' must name every variant. 'break' and 'continue' in an
arm act on the enclosing loop (or switch), as in Rust: a match is not a
break target, which keeps the streaming and retained-walk resolution of
'break' (grammar/ast_statement.w, ast_jump_resolve_retained) identical.
*/

void statement();
int expression();
int type_name();
int ctor_field_args(int base);            /* grammar/unary_expression.w */
void zero_runtime_object(int bytes);      /* grammar/array_field_init.w */
void incomplete_global_complete(int type_index);   /* grammar/program.w */
void type_redefine(int type_index, int size);      /* grammar/type_redefine.w */
void defhash_note(char* name, char* kind, int file_index, int line, int column, int start_offset, int end_offset);
void emit_inferred_local_storage(int type);        /* code_generator/statement_ast.w */
void emit_switch_case_compare(int scrutinee_type, int value_type);


# One record per sum type (an instance of a generic enum included).
struct sum_type_info:
	int type              # the sum's type-table index
	char* name            # its type name: validates the entry after a REPL rollback
	int payload           # the payload union
	int generic           # 1 for an instance of a generic enum
	list[int] names       # char* variant names, in tag order
	list[int] fields      # variant struct type, -1 for a unit variant


list[int] sum_types   # sum_type_info*


int sum_type_count():
	if (cast(int, sum_types) == 0): return 0
	return sum_types.length


# The sum record of a type: a sum value, lvalue or alias of one. Newest
# first, so a redefinition (REPL) shadows the older record.
sum_type_info* sum_info_of(int type):
	int t = type_unqualified(type)
	if ((t < 0) || (t >= type_count())): return 0
	int i = sum_type_count()
	while (i > 0):
		i = i - 1
		sum_type_info* info = cast(sum_type_info*, sum_types[i])
		if (info.type == t):
			if (strcmp(type_get_name(t), info.name) == 0): return info
			return 0
	return 0


int sum_type_is(int type):
	return cast(int, sum_info_of(type)) != 0


int sum_variant_count(sum_type_info* info):
	return info.names.length


char* sum_variant_name(sum_type_info* info, int v):
	return cast(char*, info.names[v])


int sum_variant_type(sum_type_info* info, int v):
	return info.fields[v]


int sum_variant_field_count(sum_type_info* info, int v):
	int t = info.fields[v]
	if (t < 0): return 0
	return type_num_args(t)


int sum_variant_find(sum_type_info* info, char* name):
	for v in range(info.names.length):
		if (strcmp(cast(char*, info.names[v]), name) == 0): return v
	return -1


# "'shape' has no variant 'x'", with a did-you-mean over its variants.
void sum_unknown_variant(sum_type_info* info, char* name):
	diag_suggest_begin(name)
	for v in range(info.names.length): diag_suggest_consider(cast(char*, info.names[v]))
	diag_suggest_finish()
	diag_part(c"'")
	diag_part(info.name)
	diag_part(c"' has no variant '")
	diag_part(name)
	error(c"'")


# A bare variant name: the non-generic sum declaring it when exactly one
# does (variant index in *out), 0 when none does. Two or more is an
# error that asks for the qualified spelling.
sum_type_info* sum_bare_variant(char* name, int* out):
	sum_type_info* found = 0
	int i = sum_type_count()
	while (i > 0):
		i = i - 1
		sum_type_info* info = cast(sum_type_info*, sum_types[i])
		if (info.generic): continue
		if (sum_info_of(info.type) != info): continue
		int v = sum_variant_find(info, name)
		if (v < 0): continue
		if ((found != 0) && (found != info)):
			diag_part(c"variant '")
			diag_part(name)
			diag_part(c"' is ambiguous: qualify it as '")
			diag_part(found.name)
			diag_part(c".")
			diag_part(name)
			diag_part(c"' or '")
			diag_part(info.name)
			diag_part(c".")
			diag_part(name)
			error(c"'")
		found = info
		out[0] = v
	return found


# "variant 'v' of 'T' takes N field(s), got M"
void sum_arity_error(sum_type_info* info, int v, int got):
	diag_part(c"variant '")
	diag_part(sum_variant_name(info, v))
	diag_part(c"' of '")
	diag_part(info.name)
	diag_part(c"' takes ")
	diag_part(itoa(sum_variant_field_count(info, v)))
	diag_part(c" field(s), got ")
	error(itoa(got))


############################ declaration ############################

# With 'enum' consumed and the enum's name current: 1 when the body
# declares a sum type, i.e. some line starts with a name followed by
# '(' (or the enum is generic). Scans ahead and rewinds like
# inferred_declaration (grammar/variable_declaration.w).
int sum_declaration_ahead(int start_tab_level):
	if (nextc == '['): return 1
	char* save = generic_reparse_save()
	int found = 0
	get_token()
	if (peek(c":")):
		get_token()
		while ((found == 0) && (tab_level > start_tab_level) && (token[0] != 0)):
			int first = token_newline
			get_token()
			if (first && (tab_level > start_tab_level) && peek(c"(")): found = 1
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	return found


char* sum_join3(char* a, char* b, char* c):
	char* ab = strjoin(a, b)
	char* abc = strjoin(ab, c)
	free(ab)
	return abc


# One variant's field list, '(' consumed: fills the variant struct and
# leaves ')' current. Unnamed fields ('some(int)', the translators'
# tuple variants) are named _0, _1, ...
void sum_parse_fields(int sum_type, int variant_type, char* variant_name):
	int i = 0
	while (1):
		int field_type = type_name()
		seg_storage_check(field_type, c"a sum type field")
		if (type_has_array_field(field_type)): error(c"fixed array fields are not implemented in sum type variants")
		char* field_name = 0
		if (peek(c",") || peek(c")")): field_name = strjoin(c"_", itoa(i))
		else:
			if (is_ident_start_byte(token[0]) == 0): error(c"field name expected in a sum type variant")
			field_name = strclone(token)
			get_token()
		if (type_get_arg(variant_type, field_name) >= 0):
			diag_part(c"duplicate field '")
			diag_part(field_name)
			diag_part(c"' in variant '")
			diag_part(variant_name)
			error(c"'")
		type_add_arg(variant_type, field_name, field_type)
		if (type_embeds_depth(field_type, sum_type, 0)):
			error(c"recursive sum type: a variant field embeds the enum by value")
		pointer_indirection = 0
		i = i + 1
		if (accept(c",") == 0): return


# The variant lines of a sum type whose record type_index (named
# base_name) was just pushed or reset, current token the first variant.
# Shared by the declaration and by generic instantiation (generic is 1
# there), so it only builds types: no code, no symbols.
void sum_parse_variants(int type_index, char* base_name, int start_tab_level, int generic):
	sum_type_info* info = new sum_type_info
	info.type = type_index
	info.name = strclone(base_name)
	info.generic = generic
	info.names = new list[int]
	info.fields = new list[int]
	type_set_kind(type_index, 0)
	char* payload_name = strjoin(base_name, c"$payload")
	int payload = type_lookup(payload_name)
	if (payload < 0): payload = type_push_size(payload_name, 0)
	else:
		type_redefine(payload, 0)
		free(payload_name)
	type_set_decl_location(payload, decl_file_index(), diag_token_line, diag_token_column)
	type_set_kind(payload, type_kind_union)
	info.payload = payload
	while ((tab_level > start_tab_level) && (token[0] != 0)):
		if (is_ident_start_byte(token[0]) == 0):
			diag_part(c"variant name expected in enum '")
			diag_part(base_name)
			error(c"'")
		char* variant_name = strclone(token)
		if (sum_variant_find(info, variant_name) >= 0):
			diag_part(c"duplicate variant '")
			diag_part(variant_name)
			diag_part(c"' in enum '")
			diag_part(base_name)
			error(c"'")
		int variant_line = diag_token_line
		int variant_column = diag_token_column
		get_token()
		int variant_type = -1
		if (peek(c"=")): error(c"sum type variants cannot have explicit values")
		if (accept(c"(")):
			if (peek(c")") == 0):
				char* variant_type_name = sum_join3(base_name, c"$", variant_name)
				variant_type = type_lookup(variant_type_name)
				if (variant_type < 0): variant_type = type_push_size(variant_type_name, 0)
				else:
					type_redefine(variant_type, 0)
					free(variant_type_name)
				type_set_decl_location(variant_type, decl_file_index(), variant_line, variant_column)
				type_set_kind(variant_type, 0)
				sum_parse_fields(type_index, variant_type, variant_name)
			expect(c")")
			if (variant_type >= 0): type_add_arg(payload, variant_name, variant_type)
		info.names.push(cast(int, variant_name))
		info.fields.push(variant_type)
		pointer_indirection = 0
		if ((tab_level > start_tab_level) && (token[0] != 0) && (token_newline == 0)):
			diag_part(c"one variant per line expected in enum '")
			diag_part(base_name)
			error(c"'")
	if (type_num_args(payload) == 0):
		diag_part(c"enum '")
		diag_part(base_name)
		error(c"' has no variant with fields")
	int words = (type_get_size(payload) + word_size - 1) >> word_size_log2
	type_set_size(payload, words << word_size_log2)
	type_add_arg(type_index, strclone(c"tag"), type_lookup(c"int"))
	type_add_arg(type_index, strclone(c"payload"), payload)
	if (cast(int, sum_types) == 0): sum_types = new list[int]
	sum_types.push(cast(int, info))


# 'enum name:' with a sum body, 'enum' consumed and the name current
# (enum_declaration decided with sum_declaration_ahead). A generic enum
# registers like a generic struct and is instantiated by
# generic_instantiate_struct (grammar/generic.w), which calls
# sum_parse_variants under the substitution.
void sum_declaration(int start_tab_level, int defhash_start):
	if (nextc == '['):
		if (ns_current != 0): error(c"generic declarations are not supported inside a namespace")
		generic_register_struct()
		int def = generic_def_count() - 1
		generic_defs[def].sum_type = 1
		generic_defs[def].fields_captured = 0
		return
	ns_qualify_token()
	char* name = strclone(token)
	int line = diag_token_line
	int column = diag_token_column
	int type_index = type_lookup_exact(token)
	if (type_index < 0): type_index = type_push_size(strclone(token), 0)
	else:
		type_redefine(type_index, 0)
		enum_forget_constants(type_index)
	type_set_decl_location(type_index, decl_file_index(), diag_token_line, diag_token_column)
	sym_declare_global(token, type_index, 1)
	get_token()
	expect(c":")
	sum_parse_variants(type_index, name, start_tab_level, 0)
	incomplete_global_complete(type_index)
	defhash_note(name, c"enum", decl_file_index(), line, column, defhash_start, token_start_offset)


############################ construction ############################

# Is the current token the start of a sum construction? 'T.variant' with
# T a sum type (a local or parameter named T keeps its meaning), or a
# bare variant name nothing else claims.
int sum_ctor_ready():
	if (is_ident_start_byte(token[0]) == 0): return 0
	if (sum_type_count() == 0): return 0
	int sym = sym_lookup(token)
	if (sym >= 0):
		int visibility = table[sym + 1]
		if ((visibility == 'L') || (visibility == 'A')): return 0
	if (nextc == '.'):
		int t = type_lookup(token)
		if (t < 0): return 0
		return sum_type_is(t)
	if ((sym >= 0) || (type_lookup(token) >= 0)): return 0
	int v = 0
	return cast(int, sum_bare_variant(token, &v)) != 0


# Build the value of variant v in a stack temp, the variant's name
# current: the struct value constructor's protocol (the temp stays
# parked, the result is its address typed as a value). Leaves the last
# token of the construction current for primary_expr's trailing
# get_token().
int sum_ctor_emit(sum_type_info* info, int v):
	int base = info.type
	int size = type_get_size(base)
	int words = (size + word_size - 1) >> word_size_log2
	for j in range(words): push_eax()
	stack_pos = stack_pos + words
	lea_eax_esp_plus(0)
	zero_runtime_object(size)
	push_slot()
	mov_eax_int(v)
	mov_ebx_esp()
	store_ebx_word()
	int variant_type = sum_variant_type(info, v)
	int expected = sum_variant_field_count(info, v)
	if (nextc == '('):
		get_token()
		get_token()
		if (peek(c")")):
			if (expected != 0): sum_arity_error(info, v, 0)
		else:
			if (variant_type < 0): sum_arity_error(info, v, 1)
			# the payload's address is parked for the field stores
			pop_eax_slot()
			add_eax_int32(word_size)
			push_slot()
			int got = ctor_field_args(variant_type)
			if (peek(c")") == 0): error(c"')' expected in constructor")
			if ((got >= 0) && (got != expected)): sum_arity_error(info, v, got)
			pop_eax_slot()
			add_eax_int32(0 - word_size)
			return type_value(base)
	else if (expected != 0): sum_arity_error(info, v, 0)
	pop_eax_slot()
	return type_value(base)


# 'T.variant(...)', 'T.variant' or a bare variant (sum_ctor_ready).
int sum_ctor_expr():
	sum_type_info* info = 0
	int v = 0
	if (nextc == '.'):
		info = sum_info_of(type_lookup(token))
		get_token()
		expect(c".")
		v = sum_variant_find(info, token)
		if (v < 0): sum_unknown_variant(info, token)
	else: info = sum_bare_variant(token, &v)
	return sum_ctor_emit(info, v)


# 'option[int].some(5)': the generic record application is parsed (base
# is its instance), '.' current.
int sum_ctor_after_type(int base):
	sum_type_info* info = sum_info_of(base)
	expect(c".")
	int v = sum_variant_find(info, token)
	if (v < 0): sum_unknown_variant(info, token)
	return sum_ctor_emit(info, v)


############################ match ############################

# The sum record behind a match scrutinee type: a sum value or lvalue,
# or a pointer to one.
sum_type_info* sum_scrutinee_info(int type):
	sum_type_info* info = sum_info_of(type)
	if (info != 0): return info
	int t = type_unqualified(type)
	if ((t < 0) || (type_get_pointer_level(t) != 1)): return 0
	int base = type_lookup_previous_pointer(t)
	if (base < 0): return 0
	return sum_info_of(base)


# One pattern's variant, current token its name: compare the tag and
# mark the variant matched. Leaves the comparison result for the
# caller's branch.
int sum_case_variant(sum_type_info* info, int* seen, int tag_slot):
	if (is_ident_start_byte(token[0]) == 0): error(c"variant name expected after 'case'")
	int v = sum_variant_find(info, token)
	if (v < 0): sum_unknown_variant(info, token)
	if (seen[v]):
		diag_part(c"variant '")
		diag_part(token)
		error(c"' is already matched")
	seen[v] = 1
	int int_type = type_lookup(c"int")
	push_slot_copy(tag_slot)
	mov_eax_int(v)
	emit_switch_case_compare(int_type, int_type)
	get_token()
	return v


# 'case v(a, b, _)': with '(' consumed, declare one local per named
# binding holding a copy of its payload field. The locals stay off the
# register pre-scan's books (compiler/regalloc_scan.w never saw these
# declarations), so they always live on the stack.
void sum_case_bindings(sum_type_info* info, int v, int address_slot):
	int variant_type = sum_variant_type(info, v)
	int expected = sum_variant_field_count(info, v)
	if (expected == 0):
		diag_part(c"variant '")
		diag_part(sum_variant_name(info, v))
		diag_part(c"' of '")
		diag_part(info.name)
		error(c"' has no fields to bind")
	int count = 0
	int first_binding = table_pos
	while (1):
		if (is_ident_start_byte(token[0]) == 0): error(c"binding name expected in a match pattern")
		if (count < expected):
			if (strcmp(token, c"_") != 0):
				int existing = sym_lookup(token)
				if ((existing >= first_binding) && (existing >= 0)):
					diag_part(c"duplicate binding '")
					diag_part(token)
					error(c"' in a match pattern")
				int field_type = type_get_field_type_at(variant_type, count)
				load_slot(address_slot)
				add_eax_int32(word_size + type_get_field_offset_at(variant_type, count))
				promote(field_type)
				pointer_indirection = 0
				int saved_regalloc = regalloc_active
				regalloc_active = 0
				sym_declare(token, field_type, 'L', stack_pos, 1)
				regalloc_active = saved_regalloc
				emit_inferred_local_storage(field_type)
		count = count + 1
		get_token()
		if (accept(c",") == 0): break
	if (count != expected):
		diag_part(c"variant '")
		diag_part(sum_variant_name(info, v))
		diag_part(c"' of '")
		diag_part(info.name)
		diag_part(c"' has ")
		diag_part(itoa(expected))
		diag_part(c" field(s), but the pattern binds ")
		error(itoa(count))
	expect(c")")


int match_statement():
	if (peek(c"match") == 0): return 0
	if ((nextc != ' ') && (nextc != 9) && (nextc != '(')): return 0
	if (sym_lookup(c"match") >= 0): return 0
	int match_tab_level = tab_level
	int match_line = line_number
	int match_diag_line = diag_token_line
	int match_diag_column = diag_token_column
	get_token()
	# The arms push binding storage the retained layout cursor does not
	# model (compiler/statement_ast.w): this statement opts out of it,
	# like an aggregate expression does
	if (ast_expressions_mode >= 2): ast_body_layout_suspend()
	int entry_stack = stack_pos
	int scrutinee_type = promote(expression())
	sum_type_info* info = sum_scrutinee_info(scrutinee_type)
	if (info == 0): error_type(c"match requires a sum type value, got '", scrutinee_type, c"'")
	# eax holds the value's address (a pointer scrutinee's value is one)
	int address_slot = push_slot()
	promote_eax()
	int tag_slot = push_slot()
	expect(c":")
	if ((token_newline == 0) && (token[0] != 0)): error(c"match body must start on a new line")

	int count = sum_variant_count(info)
	int* seen = cast(int*, malloc((count + 1) * __word_size__))
	for i in range(count): seen[i] = 0
	int seen_default = 0
	int clauses = 0
	int every_arm_terminates = 1
	int end_chain = be_ctrl_block()
	while ((tab_level > match_tab_level) && (token[0] != 0)):
		int label_tab_level = tab_level
		int clause = retained_enter(retained_statement, filename, token_start_offset, diag_token_line, diag_token_column, token)
		if (seen_default): error(c"'default' must be the last clause in a match")
		int h_next = be_ctrl_block()
		int binding_table = table_pos
		int binding_stack = stack_pos
		dwarf_block_begin()
		if (accept(c"case")):
			int v = sum_case_variant(info, seen, tag_slot)
			if (peek(c",")):
				# several variants share the arm; none of them binds
				int h_body = be_ctrl_block()
				be_br_nonzero_discard(h_body)
				while (accept(c",")):
					sum_case_variant(info, seen, tag_slot)
					if (peek(c"(")): error(c"a case with several variants cannot bind fields")
					if (peek(c",")): be_br_nonzero_discard(h_body)
					else: be_br_zero_discard(h_next)
				be_ctrl_end(h_body)
			else:
				be_br_zero_discard(h_next)
				if (accept(c"(")): sum_case_bindings(info, v, address_slot)
		else if (peek(c"default")):
			seen_default = 1
			int unmatched = 0
			for i in range(count):
				if (seen[i] == 0): unmatched = 1
			if (unmatched == 0):
				diag_part(c"'default' is unreachable: every variant of '")
				diag_part(info.name)
				warning(c"' is matched")
			get_token()
		else: error(c"'case' or 'default' expected in match body")
		enclosing_tab_level = label_tab_level
		statement()
		if (flow_terminates == 0): every_arm_terminates = 0
		dwarf_block_end()
		table_pos = binding_table
		pop_to(binding_stack)
		retained_leave(clause, token_start_offset)
		be_br(end_chain)
		be_ctrl_end(h_next)
		clauses = clauses + 1
	be_ctrl_end(end_chain)

	int missing = 0
	for i in range(count):
		if (seen[i] == 0): missing = missing + 1
	if ((missing > 0) && (seen_default == 0)):
		diag_part(c"match on '")
		diag_part(info.name)
		diag_part(c"' is not exhaustive: missing ")
		int listed = 0
		for i in range(count):
			if (seen[i] == 0):
				if (listed): diag_part(c", ")
				diag_part(c"'")
				diag_part(sum_variant_name(info, i))
				diag_part(c"'")
				listed = 1
		type_error_at(c"", match_line, match_diag_line, match_diag_column, c"match")
	free(cast(char*, seen))
	pop_to(entry_stack)
	flow_terminates = (clauses > 0) && every_arm_terminates
	return 1
