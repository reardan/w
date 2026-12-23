/*
Interfaces (docs/projects/bounded_generics.md): a named set of functions
a type parameter must provide.

interface_declaration:
	'interface' NAME '[' PARAM ']' ':' INDENT requirement+ DEDENT
requirement:
	type_name 'operator' OP '(' PARAM name ',' PARAM name ')'
	type_name NAME '(' PARAM '*' name (',' type_name name)* ')'

examples:
	interface ordered[T]:
		bool operator<(T a, T b)

	interface shape[T]:
		int area(T* self)
		char* name(T* self)

'interface' is a contextual word, like 'namespace': a type or symbol
named 'interface' keeps its meaning, and so does a field or parameter.

A requirement is never compiled. It is recorded as a source span, like a
generic definition (grammar/generic.w), and an interface is a record of
the generics registry of kind 2, so the registry's re-parse machinery
and the REPL's rollback cover it. The body is parsed once here, with the
type parameter bound to a placeholder type, only to report what is wrong
with it where it is written.

This file is compiled by the committed seed: only seed-understood
syntax here.
*/
# Forward declaration: defhash_note is defined in compiler/compiler.w,
# which compiles after grammar/.
void defhash_note(char* name, char* kind, int file_index, int line, int column, int start_offset, int end_offset);


struct interface_requirement:
	int kind          # 0 operator, 1 method
	char* name        # the method's name; an operator's spelling ('<', '==')
	int op            # an operator's mangled-name character ('=' for '=='), 0 for a method
	char* text        # the prototype as written, in the canonical spacing
	int offset        # byte offset of the prototype's first token
	int line          # 0-based, like a generic definition's
	int column        # 0-based
	interface_requirement* next


struct interface_record:
	char* name        # qualified ('geo.shape')
	int def           # generics registry index (kind 2): file, parameter name
	char* space       # the namespace the body was declared in, 0 outside any
	int file_index
	int line          # 1-based, of the name
	int column
	int count
	interface_requirement* first
	interface_requirement* last


list[interface_record*] interface_records


int interface_count():
	if (cast(int, interface_records) == 0): return 0
	return interface_records.length


# The interface with this qualified name, or -1.
int interface_lookup(char* name):
	for i in range(interface_count()):
		if (strcmp(interface_records[i].name, name) == 0): return i
	return 0 - 1


char* interface_name(int index):
	return interface_records[index].name


char* interface_param_name(int index):
	return generic_def_param_name(interface_records[index].def, 0)


# The registry rolled back to defs definitions (repl/core.w): forget the
# interfaces declared after that.
void interface_registry_truncate(int defs):
	while (interface_count() > 0):
		interface_record* last = interface_records[interface_records.length - 1]
		if (last.def < defs): return
		interface_requirement* requirement = last.first
		while (requirement != 0):
			interface_requirement* next = requirement.next
			free(requirement.name)
			free(requirement.text)
			free(cast(char*, requirement))
			requirement = next
		free(last.name)
		free(cast(char*, last))
		interface_records.pop()


# The rest of the current line as written, with each run of whitespace
# between two tokens as one space: read ahead and rewound (the lookahead
# of operator_definition, grammar/operator_overload.w). A prototype's
# closing ';' is not part of its text. The caller frees it.
char* interface_line_text():
	char* save = generic_reparse_save()
	char* text = strclone(token)
	int end = token_start_offset + strlen(token)
	get_token()
	while ((token_newline == 0) && (token[0] != 0)):
		if (peek(c";") == 0):
			char* spaced = text
			if (token_start_offset > end):
				spaced = strjoin(text, c" ")
				free(text)
			text = strjoin(spaced, token)
			free(spaced)
		end = token_start_offset + strlen(token)
		get_token()
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	return text


# error() at the start of a requirement's line. A REPL entry lexes again
# after error() jumps back, into the token buffer: only a compile that
# ends here may swap it for the underline's text (the rule of
# grammar/postfix_expr.w's field error).
void interface_line_error(char* message, int at_line_number, int at_diag_line, int at_diag_column, char* at_token):
	line_number = at_line_number
	diag_token_line = at_diag_line
	diag_token_column = at_diag_column
	if (repl_recovery == 0): token = at_token
	error(message)


void interface_prototype_error(char* text):
	error3(c"an interface body holds function prototypes (found '", text, c"')")


# 1 when the type is the interface's parameter itself: the placeholder
# it is bound to while the body is parsed, at pointer depth 'depth'.
int interface_type_is_param(int type, int placeholder, int depth):
	int t = type
	if (type_safe_kind(t)): t = type_safe_target(t)
	t = type_unqualified(t)
	if (type_get_pointer_level(t) != depth): return 0
	return strcmp(type_get_name(t), type_get_name(placeholder)) == 0


# One body line, current token its first: check it and record its span.
void interface_requirement_parse(interface_record* rec, int placeholder):
	char* param = interface_param_name(interface_records.length - 1)
	char* text = interface_line_text()
	int offset = token_start_offset
	int line = diag_token_line - 1
	int column = diag_token_column - 1
	# The line's start, for the errors about the requirement as a whole
	int at_line_number = line_number
	int at_diag_line = diag_token_line
	int at_diag_column = diag_token_column
	char* at_token = strclone(token)
	if (peek(c"pass") && (strcmp(text, c"pass") == 0)):
		# an explicit empty body
		get_token()
		free(text)
		free(at_token)
		return
	int c0 = token[0]
	if (is_ident_start_byte(c0) == 0): interface_prototype_error(text)
	int result = type_name()
	int mentions = generic_infer_mentions_placeholder(result)
	int kind = 1
	int op = 0
	char* name = 0
	if (peek(c"operator") && (nextc != '(')):
		kind = 0
		get_token()
		op = token[0]
		int definable = (op == '+') | (op == '-') | (op == '*') | (op == '/') | (op == '%') | (op == '<')
		if (token[1] != 0): definable = 0
		if (peek(c"==")):
			op = '='
			definable = 1
		if (peek(c">") || peek(c"<=") || peek(c">=")):
			error3(c"operator '", token, c"' is derived from operator '<'; require 'bool operator<' instead")
		if (peek(c"!=")):
			error3(c"operator '", token, c"' is derived from operator '=='; require 'bool operator==' instead")
		if (definable == 0): error3(c"operator '", token, c"' cannot be overloaded")
		if (((op == '<') || (op == '=')) && (type_unqualified(result) != bool_type)):
			error3(c"operator '", token, c"' must return bool")
		name = strclone(token)
	else:
		int c1 = token[0]
		if ((is_ident_start_byte(c1) == 0) || (nextc != '(')): interface_prototype_error(text)
		name = strclone(token)
	get_token()
	if (peek(c"(") == 0): interface_prototype_error(text)
	get_token()
	int count = 0
	int receiver = 0
	int both_param = 1
	while ((peek(c")") == 0) && (token[0] != 0)):
		if ((token_newline != 0) || (is_ident_start_byte(token[0]) == 0)): interface_prototype_error(text)
		int type = type_name()
		if (generic_infer_mentions_placeholder(type)): mentions = 1
		if ((count == 0) && interface_type_is_param(type, placeholder, 1)): receiver = 1
		if (interface_type_is_param(type, placeholder, 0) == 0): both_param = 0
		count = count + 1
		# the parameter's name is documentation
		if ((peek(c",") == 0) && (peek(c")") == 0)):
			if ((token_newline != 0) || (is_ident_start_byte(token[0]) == 0)): interface_prototype_error(text)
			get_token()
		if (peek(c")") == 0):
			if ((token_newline != 0) || (peek(c",") == 0)): interface_prototype_error(text)
			get_token()
	if ((peek(c")") == 0) || (token_newline != 0)): interface_prototype_error(text)
	get_token()
	if ((token[0] != 0) && (token_newline == 0)):
		# a trailing ';' is the prototype's own; anything else (a body's
		# ':') is not a prototype
		if (peek(c";") == 0): interface_prototype_error(text)
		get_token()
		if ((token[0] != 0) && (token_newline == 0)): interface_prototype_error(text)
	if (kind == 0):
		if ((count != 2) || (both_param == 0)):
			diag_part(c"an operator requirement takes two parameters of type '")
			diag_part(param)
			diag_part(c"': '")
			diag_part(text)
			interface_line_error(c"'", at_line_number, at_diag_line, at_diag_column, at_token)
	else:
		if (mentions == 0):
			diag_part(c"requirement '")
			diag_part(text)
			diag_part(c"' does not mention '")
			diag_part(param)
			interface_line_error(c"'", at_line_number, at_diag_line, at_diag_column, at_token)
		if (receiver == 0):
			diag_part(c"a method requirement takes '")
			diag_part(param)
			diag_part(c"*' first: '")
			diag_part(text)
			interface_line_error(c"' (method calls pass the receiver's address)", at_line_number, at_diag_line, at_diag_column, at_token)
	interface_requirement* seen = rec.first
	while (seen != 0):
		if ((seen.kind == kind) && (strcmp(seen.name, name) == 0)):
			diag_part(c"interface '")
			diag_part(rec.name)
			diag_part(c"' already requires '")
			if (kind == 0): diag_part(c"operator")
			diag_part(name)
			interface_line_error(c"'", at_line_number, at_diag_line, at_diag_column, at_token)
		seen = seen.next
	free(at_token)
	interface_requirement* requirement = new interface_requirement
	requirement.kind = kind
	requirement.name = name
	requirement.op = op
	requirement.text = text
	requirement.offset = offset
	requirement.line = line
	requirement.column = column
	requirement.next = 0
	if (rec.last == 0): rec.first = requirement
	else: rec.last.next = requirement
	rec.last = requirement
	rec.count = rec.count + 1


int interface_declaration():
	if (namespace_word_ahead(c"interface") == 0): return 0
	int start_tab_level = tab_level
	int start = token_start_offset
	get_token()
	int c = token[0]
	if (is_ident_start_byte(c) == 0): error(c"interface name expected after 'interface'")
	ns_qualify_token()
	char* name = strclone(token)
	int offset = token_start_offset
	int line = diag_token_line
	int column = diag_token_column
	int previous = interface_lookup(name)
	if (previous >= 0):
		# the first declaration, as a related note
		char* lead = strjoin(c"previous declaration of interface '", name)
		char* note = strjoin(lead, c"' is here")
		diag_related_add(generic_def_file(interface_records[previous].def), interface_records[previous].line, interface_records[previous].column, note)
		free(lead)
		free(note)
		error3(c"interface '", name, c"' redefined")
	if (nextc != '['): error3(c"interface '", name, c"' takes exactly one type parameter: 'interface NAME[T]:'")
	get_token()
	int params = cast(int, malloc(generic_max_params * __word_size__))
	int n = generic_parse_param_names(params)
	if (n != 1): error3(c"interface '", name, c"' takes exactly one type parameter: 'interface NAME[T]:'")
	if (peek(c":") == 0): expect(c":")
	int def = generic_def_add(name, 2, strclone(filename), offset, line - 1, column - 1, n, params)
	interface_record* rec = new interface_record
	rec.name = name
	rec.def = def
	rec.space = ns_current
	rec.file_index = decl_file_index()
	rec.line = line
	rec.column = column
	rec.count = 0
	rec.first = 0
	rec.last = 0
	if (cast(int, interface_records) == 0): interface_records = new list[interface_record*]
	interface_records.push(rec)
	# The body's types are read with the parameter bound to a placeholder
	# (the one inference shapes use, grammar/generic.w)
	int placeholder = generic_infer_placeholder(0)
	char* args = cast(char*, malloc(generic_max_params * __word_size__))
	save_ptr(args, placeholder)
	char* old_subst = generic_subst_swap(generic_subst_make(def, cast(int, args), 1))
	get_token()
	if ((token_newline == 0) && (token[0] != 0)):
		error(c"an interface body starts on a new, indented line")
	while ((token[0] != 0) && (tab_level > start_tab_level)): interface_requirement_parse(rec, placeholder)
	free(generic_subst_swap(old_subst))
	free(args)
	defhash_note(name, c"interface", rec.file_index, line, column, start, token_start_offset)
	return 1
