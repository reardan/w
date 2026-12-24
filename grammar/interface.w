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
void interface_registry_reset_checks();


void interface_registry_truncate(int defs):
	interface_registry_reset_checks()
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
	if (generic_parsed_bounds != 0): error3(c"interface '", name, c"' takes an unbounded type parameter: 'interface NAME[T]:'")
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


############################ bounds ############################

# The tokenizer's position, swapped for a diagnostic at a recorded place
# of a file that may not be the current one: the use site of an
# instantiation, a bound in a header. The place's file is opened for the
# source excerpt.
struct interface_site:
	char* filename
	int file
	int byte_offset
	int line_number
	int diag_line
	int diag_column
	char* token
	int opened


# line and column are 1-based; text is what the excerpt underlines.
void interface_site_enter(interface_site* site, char* path, int line, int column, char* text):
	site.filename = filename
	site.file = file
	site.byte_offset = byte_offset
	site.line_number = line_number
	site.diag_line = diag_token_line
	site.diag_column = diag_token_column
	site.token = token
	site.opened = 0 - 1
	line_number = line - 1
	diag_token_line = line
	diag_token_column = column
	if (repl_recovery):
		# error() jumps back and the entry's tokenizer lexes on: the
		# token buffer stays, and no descriptor is opened that nothing
		# would close. The next entry sets filename and file again.
		if (strcmp(path, filename) != 0):
			filename = path
			file = 0 - 1
		return
	filename = path
	file = open(path, 0, 511)
	if (file >= 0): getchar_reset(file)
	site.opened = file
	byte_offset = 0
	token = text


void interface_site_leave(interface_site* site):
	if (site.opened >= 0): close(site.opened)
	filename = site.filename
	file = site.file
	byte_offset = site.byte_offset
	line_number = site.line_number
	diag_token_line = site.diag_line
	diag_token_column = site.diag_column
	token = site.token


# The k-th qualified name a bound's spelling can mean from its header:
# the member of the header's own namespace (a 'module private' file's),
# then of each 'using' namespace, then the name as written. 0 past the
# last. The caller frees it.
char* interface_bound_candidate(generic_bound_record* bound, int k):
	if (bound.scope != 0):
		if (k == 0): return strclone(ns_join_n(bound.scope, strlen(bound.scope), bound.name))
		k = k - 1
	if (k < bound.using_count):
		char* space = cast(char*, load_ptr(bound.using_names + k * __word_size__))
		return strclone(ns_join_n(space, strlen(space), bound.name))
	if (k == bound.using_count): return strclone(bound.name)
	return 0


# The interface a bound names, or -1. Two 'using' namespaces that both
# declare the name are ambiguous, as for every other name
# (compiler/namespace.w, ns_resolve).
int interface_bound_lookup(generic_bound_record* bound):
	int first_using = 0
	if (bound.scope != 0): first_using = 1
	int found = 0 - 1
	int found_at = 0
	int k = 0
	char* candidate = interface_bound_candidate(bound, k)
	while (candidate != 0):
		int index = interface_lookup(candidate)
		free(candidate)
		if (index >= 0):
			int from_using = (k >= first_using) && (k < first_using + bound.using_count)
			if (found < 0):
				found = index
				found_at = k
				if (from_using == 0): return found
			else if (from_using && (index != found)):
				ns_ambiguous_error(bound.name, cast(char*, load_ptr(bound.using_names + (found_at - first_using) * __word_size__)), cast(char*, load_ptr(bound.using_names + (k - first_using) * __word_size__)))
			else: return found
		k = k + 1
		candidate = interface_bound_candidate(bound, k)
	return found


# 1 when the bound's name is some other declaration: a type, a symbol or
# a generic.
int interface_bound_declared(generic_bound_record* bound):
	int declared = 0
	int k = 0
	char* candidate = interface_bound_candidate(bound, k)
	while (candidate != 0):
		if ((type_lookup_exact(candidate) >= 0) || (sym_lookup_quiet(candidate) >= 0)): declared = 1
		if ((generic_def_lookup(candidate, 0) >= 0) || (generic_def_lookup(candidate, 1) >= 0)): declared = 1
		free(candidate)
		k = k + 1
		candidate = interface_bound_candidate(bound, k)
	return declared


# "generic 'largest'" or "generic struct 'heap'" (a generic enum is a
# struct here too). The caller frees it.
char* interface_generic_label(int def):
	char* lead = c"generic '"
	if (generic_def_kind(def) == 1): lead = c"generic struct '"
	char* open = strjoin(lead, generic_def_name(def))
	char* label = strjoin(open, c"'")
	free(open)
	return label


# Resolve the names in the bounds of definition def, at the drain: every
# interface is declared by then. An error is reported at the bound.
void interface_resolve_bounds(int def):
	if (generic_defs[def].bounds_resolved): return
	generic_defs[def].bounds_resolved = 1
	generic_bound_record* bound = generic_def_bounds(def)
	while (bound != 0):
		interface_site site
		interface_site_enter(&site, generic_def_file(def), bound.line, bound.column, bound.name)
		int index = interface_bound_lookup(bound)
		if (index < 0):
			if (interface_bound_declared(bound)): error3(c"'", bound.name, c"' is not an interface")
			diag_suggest_begin(bound.name)
			for i in range(interface_count()): diag_suggest_consider(interface_name(i))
			diag_suggest_finish()
			error3(c"unknown interface '", bound.name, c"'")
		# A generic's name is global, so its bounds must be visible from
		# the global scope: a generic may not be more visible than the
		# interfaces it is bounded by.
		char* qualified = interface_name(index)
		int[3] ns_saved
		ns_scope_hide(&ns_saved)
		char* owner = ns_private_owner(qualified)
		ns_scope_restore(&ns_saved)
		if (owner != 0):
			char* member = qualified + strlen(owner) + 1
			if (ns_is_module(owner)):
				diag_part(c"exported generic '")
				diag_part(generic_def_name(def))
				diag_part(c"' is bounded by '")
				diag_part(member)
				error3(c"', which is private to module '", owner, c"'")
			diag_part(c"'")
			diag_part(member)
			error3(c"' is private to namespace '", owner, c"'")
		bound.interface = index
		interface_site_leave(&site)
		bound = bound.next


############################ the instantiation check ############################

/*
A type argument of a bounded generic must satisfy the parameter's
bounds: provide each requirement of each interface, by the rule the
instantiated body will use to resolve the same operator or method call.
The check runs at the drain (generic_finish_instantiations), before an
instantiation's body is compiled and for every struct and sum type
instance: a function that satisfies a requirement may be defined after
the use, like every function a generic body calls. A failure is reported
at the use, with notes at the requirement and at the bound, and the body
is not compiled for that type.
*/
struct interface_signature:
	int result
	int count
	int capacity
	int types         # int vector
	int names         # char* vector: clones; 0 for a parameter written without a name


void interface_signature_free(interface_signature* sig):
	for i in range(sig.count):
		char* name = cast(char*, load_ptr(sig.names + i * __word_size__))
		if (name != 0): free(name)
	free(cast(char*, sig.types))
	free(cast(char*, sig.names))
	free(cast(char*, sig))


int interface_signature_type(interface_signature* sig, int i):
	return load_ptr(sig.types + i * __word_size__)


# The requirement's signature for a concrete type: its prototype
# re-parsed from the source with the interface's parameter bound to the
# type, in the scope the interface was declared in. The declaration
# accepted the same tokens, so only a type the substitution makes
# invalid can be reported here. The caller frees it.
interface_signature* interface_requirement_signature(int iface, interface_requirement* requirement, int type):
	interface_record* rec = interface_records[iface]
	interface_signature* sig = new interface_signature
	sig.count = 0
	sig.capacity = 8
	sig.types = cast(int, malloc(sig.capacity * __word_size__))
	sig.names = cast(int, malloc(sig.capacity * __word_size__))
	char* save = generic_reparse_save()
	import_scope_hide(generic_def_file(rec.def))
	ns_current = rec.space
	ns_update_active()
	char* args = cast(char*, malloc(generic_max_params * __word_size__))
	save_ptr(args, type)
	char* old_subst = generic_subst_swap(generic_subst_make(rec.def, cast(int, args), 1))
	generic_reparse_open_at(rec.def, requirement.offset, requirement.line, requirement.column, 0 - 2)
	sig.result = type_name()
	if (requirement.kind == 0): get_token()   /* 'operator' */
	get_token()   /* the name, or the operator */
	expect(c"(")
	while ((peek(c")") == 0) && (token[0] != 0)):
		if (sig.count == sig.capacity):
			int bytes = sig.capacity * __word_size__
			sig.types = cast(int, realloc(cast(char*, sig.types), bytes, bytes * 2))
			sig.names = cast(int, realloc(cast(char*, sig.names), bytes, bytes * 2))
			sig.capacity = sig.capacity * 2
		save_ptr(sig.types + sig.count * __word_size__, type_name())
		char* name = 0
		if ((peek(c",") == 0) && (peek(c")") == 0)):
			name = strclone(token)
			get_token()
		save_ptr(sig.names + sig.count * __word_size__, cast(int, name))
		sig.count = sig.count + 1
		accept(c",")
	retained_source_reparse_close(file)
	free(generic_subst_swap(old_subst))
	free(args)
	import_scope_restore()
	generic_reparse_restore(save)
	return sig


# text + more, releasing text.
char* interface_text_add(char* text, char* more):
	char* joined = strjoin(text, more)
	free(text)
	return joined


# A type as source spells it: its name and one '*' per pointer level.
# The caller frees it.
char* interface_type_text(int type):
	int t = type_real(type)
	char* text = strclone(type_get_name(t))
	for i in range(type_get_pointer_level(t)): text = interface_text_add(text, c"*")
	return text


char* interface_text_add_type(char* text, int type):
	char* name = interface_type_text(type)
	char* joined = interface_text_add(text, name)
	free(name)
	return joined


# 'int area(blob* self)', 'bool operator<(point a, point b)': the
# requirement as it reads for the type. The caller frees it.
char* interface_signature_text(interface_signature* sig, interface_requirement* requirement):
	char* text = interface_type_text(sig.result)
	text = interface_text_add(text, c" ")
	if (requirement.kind == 0): text = interface_text_add(text, c"operator")
	text = interface_text_add(text, requirement.name)
	text = interface_text_add(text, c"(")
	for i in range(sig.count):
		if (i > 0): text = interface_text_add(text, c", ")
		text = interface_text_add_type(text, interface_signature_type(sig, i))
		char* name = cast(char*, load_ptr(sig.names + i * __word_size__))
		if (name != 0):
			text = interface_text_add(text, c" ")
			text = interface_text_add(text, name)
	return interface_text_add(text, c")")


# 'int blob_area(blob*, int)': a declared function as its symbol
# records it (parameter names are not kept). The caller frees it.
char* interface_function_text(int callee, char* shown):
	char* text = interface_type_text(load_int(table + callee + 6))
	text = interface_text_add(text, c" ")
	text = interface_text_add(text, shown)
	text = interface_text_add(text, c"(")
	for i in range(sym_num_args(callee)):
		if (i > 0): text = interface_text_add(text, c", ")
		int param = sym_param_type_wide(callee, i)
		if (param < 0): text = interface_text_add(text, c"?")
		else: text = interface_text_add_type(text, param)
	return interface_text_add(text, c")")


# Two declared types are the same type: no conversion is applied, so
# 'int' and 'bool', or 'T*' and 'T**', differ.
int interface_types_equal(int a, int b):
	a = type_canonical(a)
	b = type_canonical(b)
	if (a == b): return 1
	if ((a < 0) || (b < 0)): return 0
	if (type_get_kind(a) != type_get_kind(b)): return 0
	if (type_get_pointer_level(a) != type_get_pointer_level(b)): return 0
	return strcmp(type_get_name(a), type_get_name(b)) == 0


# 1 for the integer scalars: int, char, bool, uint, the sized integers
# and plain enums.
int interface_type_is_integer(int type):
	int t = type_unqualified(type)
	if (t < 0): return 0
	if ((type_get_pointer_level(t) > 0) || (type_num_args(t) > 0) || (type_float_kind(t) != 0)): return 0
	if (type_is_string(t) || type_is_var(t) || type_is_map(t) || type_is_set(t) || type_is_list(t)): return 0
	if (type_is_array(t) || type_is_slice(t) || type_is_buffer(t) || (type_get_kind(t) == type_kind_slice_value)): return 0
	if (type_is_function_signature(t) || (strcmp(type_get_name(t), c"pointer") == 0)): return 0
	return type_get_size(t) > 0


/*
The operators a type that is not a struct value has built in: the table
of docs/projects/bounded_generics.md ("How a type satisfies a
requirement"), which is the specification. It cannot be "whatever
expression compiles": the compiler accepts address arithmetic and
address ordering on every pointer-like type.

	integers, plain enums            <  ==  + - * /  %
	float, float64, var              <  ==  + - * /
	pointers other than char*        <  ==               (by address)
	char*, string                       ==               (ordering text by address is refused)
	containers, slices                  ==               (by identity)

Returns 1 when the type has the operator, 2 for '<' on text, else 0.
*/
int interface_builtin_operator(int type, int op):
	int t = type_unqualified(type)
	if (t < 0): return 0
	int comparison = (op == '<') || (op == '=')
	if (type_is_string(t) || type_is_char_pointer(t)):
		if (op == '='): return 1
		if (op == '<'): return 2
		return 0
	if (type_is_var(t) || (type_float_kind(t) != 0)): return op != '%'
	if (type_is_map(t) || type_is_set(t) || type_is_list(t) || type_is_slice(t) || type_is_buffer(t) || (type_get_kind(t) == type_kind_slice_value)):
		return op == '='
	if (type_is_array(t)): return 0
	if ((type_get_pointer_level(t) > 0) || (strcmp(type_get_name(t), c"pointer") == 0)): return comparison
	return interface_type_is_integer(t)


# The message tail for a function found under the right name with
# another signature. The caller frees it.
char* interface_mismatch_text(int callee, char* shown, char* required):
	char* text = strjoin(c"'", shown)
	text = interface_text_add(text, c"' is '")
	char* actual = interface_function_text(callee, shown)
	text = interface_text_add(text, actual)
	free(actual)
	text = interface_text_add(text, c"', required '")
	text = interface_text_add(text, required)
	return interface_text_add(text, c"'")


# Why the type does not provide an operator requirement, or 0 when it
# does. *found is the definition with the wrong result type, if any.
char* interface_operator_failure(interface_requirement* requirement, int type, interface_signature* sig, char* required, int* found):
	char* spelling = strjoin(c"operator", requirement.name)
	char* reason = 0
	if (operand_is_struct_value(type)):
		int callee = operator_resolve(requirement.op, type, type, 1)
		if (callee < 0):
			reason = strjoin(c"no '", required)
			reason = interface_text_add(reason, c"'")
		else:
			free(operator_resolved_name)
			if (interface_types_equal(load_int(table + callee + 6), sig.result) == 0):
				reason = interface_mismatch_text(callee, spelling, required)
				*found = callee
		free(spelling)
		return reason
	char* type_text = interface_type_text(type)
	int has = interface_builtin_operator(type, requirement.op)
	if (has == 2):
		reason = strjoin(c"'<' on '", type_text)
		reason = interface_text_add(reason, c"' compares addresses, not text; wrap the text in a struct with operator<, or use a comparator")
	else if (has == 0):
		reason = strjoin(c"no built-in '", requirement.name)
		reason = interface_text_add(reason, c"' on '")
		reason = interface_text_add(reason, type_text)
		reason = interface_text_add(reason, c"'")
	else if ((requirement.op != '<') && (requirement.op != '=')):
		# built-in arithmetic gives the operand's own type: an integer
		# for integers, a float for floats
		int same = interface_types_equal(sig.result, type)
		if (interface_type_is_integer(type) && interface_type_is_integer(sig.result)): same = 1
		if ((type_float_kind(type_unqualified(type)) != 0) && (type_float_kind(type_unqualified(sig.result)) != 0)): same = 1
		if (same == 0):
			reason = strjoin(c"'", spelling)
			reason = interface_text_add(reason, c"' on '")
			reason = interface_text_add(reason, type_text)
			reason = interface_text_add(reason, c"' is '")
			reason = interface_text_add(reason, type_text)
			reason = interface_text_add(reason, c"', required '")
			reason = interface_text_add(reason, required)
			reason = interface_text_add(reason, c"'")
	free(type_text)
	free(spelling)
	return reason


# 1 when the function's signature is the requirement's for the type.
int interface_signature_matches(interface_signature* sig, int callee):
	if (sym_num_args(callee) != sig.count): return 0
	if (sym_is_generator(callee) || (sym_variadic_fixed_args(callee) >= 0) || (sym_w_variadic_fixed_args(callee) >= 0)): return 0
	if (interface_types_equal(load_int(table + callee + 6), sig.result) == 0): return 0
	for i in range(sig.count):
		if (interface_types_equal(sym_param_type_wide(callee, i), interface_signature_type(sig, i)) == 0): return 0
	return 1


# "'rect_area' is private to namespace 'geo'" when the qualified name
# is hidden from a generic's body, which is compiled outside every
# namespace; else 0. The caller frees it.
char* interface_private_text(char* qualified):
	int[3] ns_saved
	ns_scope_hide(&ns_saved)
	char* owner = ns_private_owner(qualified)
	ns_scope_restore(&ns_saved)
	if (owner == 0): return 0
	char* text = strjoin(c"'", qualified + strlen(owner) + 1)
	if (ns_is_module(owner)): text = interface_text_add(text, c"' is private to module '")
	else: text = interface_text_add(text, c"' is private to namespace '")
	text = interface_text_add(text, owner)
	free(owner)
	return interface_text_add(text, c"'")


# The function the method sugar calls for 'x.name(...)' on a receiver of
# struct type (grammar/postfix_expr.w): 'TYPE_name', else an unprefixed
# function 'name' whose first parameter is a pointer to the struct. -1
# when there is none; *shown gets the name it was found under (a clone).
int interface_method_callee(int type, char* name, char** shown):
	char* prefix = strjoin(type_get_name(type), c"_")
	char* symbol = strjoin(prefix, name)
	free(prefix)
	int callee = sym_lookup_quiet(symbol)
	if ((callee >= 0) && (sym_num_args(callee) >= 0)):
		*shown = symbol
		return callee
	free(symbol)
	callee = sym_lookup_quiet(name)
	if (callee < 0): return 0 - 1
	if ((table[callee + 1] == 'L') || (table[callee + 1] == 'A')): return 0 - 1
	if ((sym_num_args(callee) < 1) || sym_is_generator(callee) || (sym_variadic_fixed_args(callee) >= 0)): return 0 - 1
	int param = sym_param_type(callee, 0)
	if ((param < 0) || (type_get_pointer_level(param) != 1)): return 0 - 1
	if (type_canonical(type_lookup_previous_pointer(param)) != type_canonical(type)): return 0 - 1
	*shown = strclone(name)
	return callee


# Why the type does not provide a method requirement, or 0 when it
# does. *found is the function with the wrong signature, if any.
char* interface_method_failure(interface_requirement* requirement, int type, interface_signature* sig, char* required, int* found):
	char* reason = 0
	if (operand_is_struct_value(type) == 0):
		# The method sugar takes struct receivers only
		char* type_text = interface_type_text(type)
		reason = strjoin(c"no method call on '", type_text)
		reason = interface_text_add(reason, c"' for '")
		reason = interface_text_add(reason, required)
		free(type_text)
		return interface_text_add(reason, c"'")
	int t = type_unqualified(type)
	char* shown = 0
	int callee = interface_method_callee(t, requirement.name, &shown)
	if (callee < 0):
		char* prefix = strjoin(type_get_name(t), c"_")
		char* symbol = strjoin(prefix, requirement.name)
		free(prefix)
		# an unexported method of a 'module private' file's exported type
		if (ns_module_count > 0):
			for m in range(ns_names.length):
				char* module_name = ns_names[m]
				if (ns_is_module(module_name) && (reason == 0)):
					if (sym_lookup_quiet(ns_join_n(module_name, strlen(module_name), symbol)) >= 0):
						reason = strjoin(c"'", symbol)
						reason = interface_text_add(reason, c"' is private to module '")
						reason = interface_text_add(reason, module_name)
						reason = interface_text_add(reason, c"'")
		if (reason == 0):
			reason = strjoin(c"no function '", symbol)
			reason = interface_text_add(reason, c"' for '")
			reason = interface_text_add(reason, required)
			reason = interface_text_add(reason, c"'")
		free(symbol)
		return reason
	reason = interface_private_text(shown)
	if ((reason == 0) && (interface_signature_matches(sig, callee) == 0)):
		char* local = shown
		# a namespaced type's method reads as its own name
		int dot = 0
		for i in range(strlen(shown)):
			if (shown[i] == '.'): dot = i + 1
		reason = interface_mismatch_text(callee, local + dot, required)
		*found = callee
	free(shown)
	return reason


# Why the type does not provide the requirement, or 0 when it does:
# the text after "type 'X' does not satisfy 'I': ". The caller frees it.
char* interface_requirement_failure(int iface, interface_requirement* requirement, int type, int* found):
	*found = 0 - 1
	interface_signature* sig = interface_requirement_signature(iface, requirement, type)
	char* required = interface_signature_text(sig, requirement)
	char* reason = 0
	int checked = type_unqualified(type)
	if (requirement.kind == 0): reason = interface_operator_failure(requirement, checked, sig, required, found)
	else: reason = interface_method_failure(requirement, checked, sig, required, found)
	free(required)
	interface_signature_free(sig)
	return reason


# The (interface, type) pairs already found satisfied. A type's index is
# only meaningful until a rollback (interface_registry_truncate).
list[int] interface_satisfied_interfaces
list[int] interface_satisfied_types


int interface_satisfied(int iface, int type):
	if (cast(int, interface_satisfied_types) == 0): return 0
	int i = interface_satisfied_types.length
	while (i > 0):
		i = i - 1
		if ((interface_satisfied_types[i] == type) && (interface_satisfied_interfaces[i] == iface)): return 1
	return 0


void interface_satisfied_note(int iface, int type):
	if (cast(int, interface_satisfied_types) == 0):
		interface_satisfied_types = new list[int]
		interface_satisfied_interfaces = new list[int]
	interface_satisfied_types.push(type)
	interface_satisfied_interfaces.push(iface)


# The definition check, below.
int interface_witness_index(int type);
int interface_witness_bounded_by(int w, int iface);
void interface_witness_unbounded(int w, int def, generic_bound_record* bound, char* use_file, int use_line, int use_column, char* use_token);


# 1 when the type provides every requirement of the interface; reports
# nothing.
int interface_type_satisfies(int iface, int type):
	type = type_canonical(type)
	int witness = interface_witness_index(type)
	if (witness >= 0): return interface_witness_bounded_by(witness, iface)
	if (interface_satisfied(iface, type)): return 1
	interface_requirement* requirement = interface_records[iface].first
	while (requirement != 0):
		int found = 0
		char* reason = interface_requirement_failure(iface, requirement, type, &found)
		if (reason != 0):
			free(reason)
			return 0
		requirement = requirement.next
	interface_satisfied_note(iface, type)
	return 1


# 1 when every type argument satisfies the bounds of its parameter of
# definition def; reports nothing ('w check' asks before it probes a
# bounded generic with 'int', grammar/generic.w).
int interface_arguments_satisfy(int def, int args):
	if (generic_def_bounded(def) == 0): return 1
	interface_resolve_bounds(def)
	generic_bound_record* bound = generic_def_bounds(def)
	while (bound != 0):
		if (interface_type_satisfies(bound.interface, load_ptr(args + bound.param * __word_size__)) == 0): return 0
		bound = bound.next
	return 1


# One bound of definition def against the type argument given for its
# parameter, used at use_file:use_line:use_column (token use_token), in
# the body of instantiation use_inst - 1 when that is not 0. Reports the
# first requirement the type does not provide, counts the others, and
# returns 0; returns 1 when the bound is satisfied.
int interface_check_bound(int def, generic_bound_record* bound, int type, char* use_file, int use_line, int use_column, char* use_token, int use_inst):
	int iface = bound.interface
	type = type_canonical(type)
	if (interface_satisfied(iface, type)): return 1
	interface_record* rec = interface_records[iface]
	int witness = interface_witness_index(type)
	if (witness >= 0):
		if (interface_witness_bounded_by(witness, iface)): return 1
		interface_witness_unbounded(witness, def, bound, use_file, use_line, use_column, use_token)
		return 0
	int failures = 0
	char* first_reason = 0
	interface_requirement* first = 0
	int first_found = 0 - 1
	char** more_reasons = cast(char**, malloc((rec.count + 1) * __word_size__))
	interface_requirement* requirement = rec.first
	while (requirement != 0):
		int found = 0
		char* reason = interface_requirement_failure(iface, requirement, type, &found)
		if (reason != 0):
			if (failures == 0):
				first_reason = reason
				first = requirement
				first_found = found
			else:
				char* lead = strjoin(c"'", rec.name)
				lead = interface_text_add(lead, c"' also requires '")
				lead = interface_text_add(lead, requirement.text)
				lead = interface_text_add(lead, c"': ")
				lead = interface_text_add(lead, reason)
				free(reason)
				more_reasons[failures - 1] = lead
			failures = failures + 1
		requirement = requirement.next
	if (failures == 0):
		free(cast(char*, more_reasons))
		interface_satisfied_note(iface, type)
		return 1
	char* interface_file = generic_def_file(rec.def)
	# notes: the requirement, the bound, the function with the wrong
	# signature, then the other requirements the type does not provide
	char* note = strjoin(c"'", rec.name)
	note = interface_text_add(note, c"' requires '")
	note = interface_text_add(note, first.text)
	note = interface_text_add(note, c"'")
	diag_related_add(interface_file, first.line + 1, first.column + 1, note)
	free(note)
	char* label = interface_generic_label(def)
	note = strjoin(c"required by '", generic_def_param_name(def, bound.param))
	note = interface_text_add(note, c": ")
	note = interface_text_add(note, bound.name)
	note = interface_text_add(note, c"' of ")
	note = interface_text_add(note, label)
	free(label)
	diag_related_add(generic_def_file(def), bound.line, bound.column, note)
	free(note)
	if (first_found >= 0):
		if (first.kind == 0): sym_note_related(first_found, c"'operator", first.name, c"' is declared here")
		else: sym_note_related(first_found, c"'", sym_record_name(first_found), c"' is declared here")
	int listed = 1
	requirement = first.next
	while (requirement != 0):
		int unused = 0
		char* again = interface_requirement_failure(iface, requirement, type, &unused)
		if (again != 0):
			free(again)
			diag_related_add(interface_file, requirement.line + 1, requirement.column + 1, more_reasons[listed - 1])
			free(more_reasons[listed - 1])
			listed = listed + 1
		requirement = requirement.next
	free(cast(char*, more_reasons))
	diag_ambient_note* old_ambient = diag_ambient
	diag_ambient_note* ambient = 0
	if (use_inst > 0): ambient = generic_inst_note(use_inst - 1)
	if (ambient != 0): diag_ambient = ambient
	char* type_text = interface_type_text(type)
	char* underline = use_token
	if (underline == 0): underline = c""
	interface_site site
	interface_site_enter(&site, use_file, use_line, use_column, underline)
	diag_part(c"type '")
	diag_part(type_text)
	diag_part(c"' does not satisfy '")
	diag_part(rec.name)
	diag_part(c"': ")
	diag_part(first_reason)
	if (failures == 2): diag_part(c" (and 1 more requirement)")
	if (failures > 2):
		diag_part(c" (and ")
		diag_part(itoa(failures - 1))
		diag_part(c" more requirements)")
	type_error(c"")
	interface_site_leave(&site)
	diag_ambient = old_ambient
	if (ambient != 0):
		free(ambient.message)
		free(cast(char*, ambient))
	free(type_text)
	free(first_reason)
	return 0


# Every bound of definition def against the type arguments args.
int interface_check_arguments(int def, int args, char* use_file, int use_line, int use_column, char* use_token, int use_inst):
	int satisfied = 1
	interface_resolve_bounds(def)
	generic_bound_record* bound = generic_def_bounds(def)
	while (bound != 0):
		if (interface_check_bound(def, bound, load_ptr(args + bound.param * __word_size__), use_file, use_line, use_column, use_token, use_inst) == 0): satisfied = 0
		bound = bound.next
	return satisfied


# The bounds of function instantiation inst, before its body is
# compiled: 1 when its type arguments satisfy them.
int interface_check_instantiation(int inst):
	int def = generic_inst_def(inst)
	if (generic_def_bounded(def) == 0): return 1
	return interface_check_arguments(def, generic_inst_args(inst), generic_insts[inst].use_file, generic_insts[inst].use_line, generic_insts[inst].use_column, generic_insts[inst].use_token, generic_insts[inst].use_inst)


# The bounds of the struct and sum type instances created since the
# last call. A record a speculative parse or a REPL rollback took back
# no longer names its type and is skipped (generic_struct_instance_lookup
# trusts an entry by the same test).
int interface_struct_instances_checked
# The instance records already checked: a record a speculative parse
# took back and the one that replaced it name the same type.
list[int] interface_struct_types_checked


void interface_check_struct_instances():
	if (cast(int, generic_struct_instance_types) == 0): return
	while (interface_struct_instances_checked < generic_struct_instance_types.length):
		int i = interface_struct_instances_checked
		interface_struct_instances_checked = i + 1
		int def = generic_struct_instance_defs[i]
		if ((def >= generic_def_count()) || (generic_struct_instance_files[i] == 0)): continue
		if ((generic_def_kind(def) != 1) || (generic_def_bounded(def) == 0)): continue
		int type = generic_struct_instance_types[i]
		int args = generic_struct_instance_args[i]
		int valid = (type >= 0) && (type < type_count())
		for j in range(generic_def_param_count(def)):
			int arg = load_ptr(args + j * __word_size__)
			if ((arg < 0) || (arg >= type_count())): valid = 0
		if (valid == 0): continue
		char* mangled = generic_mangle(generic_def_name(def), args, generic_def_param_count(def))
		int same = strcmp(mangled, type_get_name(type)) == 0
		free(mangled)
		if (same == 0): continue
		if (cast(int, interface_struct_types_checked) == 0): interface_struct_types_checked = new list[int]
		int seen = 0
		for k in range(interface_struct_types_checked.length):
			if (interface_struct_types_checked[k] == type): seen = 1
		if (seen): continue
		interface_struct_types_checked.push(type)
		interface_check_arguments(def, args, generic_struct_instance_files[i], generic_struct_instance_lines[i], generic_struct_instance_columns[i], generic_struct_instance_tokens[i], generic_struct_instance_insts[i])


# A rollback (repl/core.w) took type records back: an index a satisfied
# pair names may be another type's next, and the struct instances a
# failed entry created are gone.
void interface_registry_reset_checks():
	if (cast(int, interface_satisfied_types) != 0):
		while (interface_satisfied_types.length > 0):
			interface_satisfied_types.pop()
			interface_satisfied_interfaces.pop()
	if (cast(int, generic_struct_instance_types) != 0): interface_struct_instances_checked = generic_struct_instance_types.length
	if (cast(int, interface_struct_types_checked) != 0):
		while (interface_struct_types_checked.length > 0): interface_struct_types_checked.pop()


/*
The definition check (unit 5): the body of a generic function whose
every type parameter is bounded is compiled once with a witness type in
place of each parameter. A witness is an opaque record that has exactly
what the bounds require: a function for each requirement, declared for
the witness and given an empty body. The ordinary expression rules then
accept the provided operations and reject the rest; the hooks behind
witness_active (grammar/type_check.w) reword those rejections and refuse
what a record value would otherwise be let through with (a cast, a
literal, a condition).

The witness instantiation and the requirement functions are compiled
like any other code and nothing refers to them, so the check runs where
such code never reaches the output: under 'w check', which writes none,
and in a compile that drops unreached functions (code_generator/reloc.w:
the default for an x86 or x64 Linux executable). A generic with an
unbounded parameter is not checked here: nothing can stand for a type
that may be used in any way.
*/
struct interface_witness:
	int type      # the witness type
	int def       # the generic definition
	int param     # its parameter the type stands for


list[interface_witness] interface_witnesses
# The witnesses of the definition whose body is being compiled: the
# only ones a value in that body can have (first index, count).
int interface_witness_first
int interface_witness_count
# Definitions the check has looked at.
int interface_definitions_checked


# The witness record of a value of this type, or -1.
int interface_witness_index(int type):
	if (cast(int, interface_witnesses) == 0): return 0 - 1
	if ((type == 0 - 1) || (type == 3)): return 0 - 1
	int real = type_unqualified(type_real(type))
	if (real < 0): return 0 - 1
	if (type_get_pointer_level(real) > 0): return 0 - 1
	if (witness_active):
		for i in range(interface_witness_count):
			if (interface_witnesses[interface_witness_first + i].type == real): return interface_witness_first + i
		return 0 - 1
	for i in range(interface_witnesses.length):
		if (interface_witnesses[i].type == real): return i
	return 0 - 1


int witness_value(int type):
	if (witness_active == 0): return 0
	return interface_witness_index(type) >= 0


# 1 when the bounds of the witness's parameter include the interface.
int interface_witness_bounded_by(int w, int iface):
	generic_bound_record* bound = generic_def_bounds(interface_witnesses[w].def)
	while (bound != 0):
		if ((bound.param == interface_witnesses[w].param) && (bound.interface == iface)): return 1
		bound = bound.next
	return 0


char* interface_witness_param_name(int w):
	return generic_def_param_name(interface_witnesses[w].def, interface_witnesses[w].param)


# 'ordered' or 'ordered + shape': the bounds of the witness's parameter
# as its header spells them. Caller frees.
char* interface_witness_bounds_text(int w):
	char* text = strclone(c"")
	generic_bound_record* bound = generic_def_bounds(interface_witnesses[w].def)
	while (bound != 0):
		if (bound.param == interface_witnesses[w].param):
			if (text[0] != 0): text = interface_text_add(text, c" + ")
			text = interface_text_add(text, bound.name)
		bound = bound.next
	return text


# The note every definition check error carries: where the bound is.
void interface_witness_note(int w, char* advice):
	int def = interface_witnesses[w].def
	generic_bound_record* bound = generic_def_bounds(def)
	while ((bound != 0) && (bound.param != interface_witnesses[w].param)): bound = bound.next
	if (bound == 0): return
	char* bounds = interface_witness_bounds_text(w)
	char* note = strjoin(c"'", interface_witness_param_name(w))
	note = interface_text_add(note, c": ")
	note = interface_text_add(note, bounds)
	note = interface_text_add(note, c"' is declared here")
	note = interface_text_add(note, advice)
	diag_related_add(generic_def_file(def), bound.line, bound.column, note)
	free(note)
	free(bounds)


# "'T' is bounded by 'ordered', which does not provide " as the pending
# diagnostic text, with the note at the bound.
void interface_witness_missing(int w):
	char* bounds = interface_witness_bounds_text(w)
	char* advice = strjoin(c"; add a requirement to '", bounds)
	advice = interface_text_add(advice, c"' or another bound to '")
	advice = interface_text_add(advice, interface_witness_param_name(w))
	advice = interface_text_add(advice, c"'")
	interface_witness_note(w, advice)
	free(advice)
	diag_part(c"'")
	diag_part(interface_witness_param_name(w))
	diag_part(c"' is bounded by '")
	diag_part(bounds)
	diag_part(c"', which does not provide ")
	free(bounds)


# "'T' is a bounded type parameter: " likewise.
void interface_witness_opaque(int w):
	interface_witness_note(w, c"; a bounded generic's body uses its values only through the bound")
	diag_part(c"'")
	diag_part(interface_witness_param_name(w))
	diag_part(c"' is a bounded type parameter: ")


# Where the operand after an operator starts: the operator's error is
# raised once that operand has been read, by which time the current
# token is past the expression, often on the next line. An operator
# inside that operand notes its own operand over this one, so the place
# is the operator's, or one further into its right operand.
int witness_note_line_number
int witness_note_diag_line
int witness_note_diag_column
char* witness_note_token


void witness_operand_note():
	witness_note_line_number = line_number
	witness_note_diag_line = diag_token_line
	witness_note_diag_column = diag_token_column
	if (witness_note_token != 0): free(witness_note_token)
	witness_note_token = strclone(token)


# A type as a definition check message shows it: a witness by its
# parameter's name ('T*', not 'largest::T*'). Caller frees.
char* interface_witness_type_text(int type):
	char* text = interface_type_text(type)
	int i = 0
	while (text[i] != 0):
		if ((text[i] == ':') && (text[i + 1] == ':')):
			char* short = strclone(text + i + 2)
			free(text)
			return short
		i = i + 1
	return text


# The operator and, when its operands are not both the parameter type,
# what they are: a requirement is between two values of the type, and a
# loop over a 'list[T]' of records yields 'T*'.
void interface_witness_operator_part(int left_type, int right_type, char* spelling):
	diag_part(c"'")
	diag_part(spelling)
	diag_part(c"'")
	if (interface_witness_index(left_type) == interface_witness_index(right_type)): return
	char* left_text = interface_witness_type_text(left_type)
	char* right_text = interface_witness_type_text(right_type)
	diag_part(c" for '")
	diag_part(left_text)
	diag_part(c"' and '")
	diag_part(right_text)
	diag_part(c"'")
	free(left_text)
	free(right_text)


# An operator the bounds do not provide, on a witness operand.
void witness_binary(int left_type, int right_type, char* spelling):
	int w = interface_witness_index(left_type)
	if (w < 0): w = interface_witness_index(right_type)
	if (w < 0): return
	interface_witness_missing(w)
	interface_witness_operator_part(left_type, right_type, spelling)
	error_at(c"", witness_note_line_number, witness_note_diag_line, witness_note_diag_column, witness_note_token)


# The same for a comparison, reported at its operator like the error it
# replaces; 1 when it was reported.
int witness_compare(int left_type, int right_type, char* spelling, int op_line_number, int op_diag_line, int op_diag_column):
	int w = interface_witness_index(left_type)
	if (w < 0): w = interface_witness_index(right_type)
	if (w < 0): return 0
	interface_witness_missing(w)
	interface_witness_operator_part(left_type, right_type, spelling)
	type_error_at(c"", op_line_number, op_diag_line, op_diag_column, spelling)
	return 1


void witness_method(int type, char* name):
	int w = interface_witness_index(type)
	if (w < 0): return
	interface_witness_missing(w)
	error3(c"a method '", name, c"'")


void witness_field(int type, char* name):
	int w = interface_witness_index(type)
	if (w < 0): return
	diag_clear_help()
	interface_witness_opaque(w)
	error3(c"it has no field '", name, c"'")


# A use that needs to know the type: a cast, construction, a condition.
void witness_concrete(int type, char* what):
	int w = interface_witness_index(type)
	if (w < 0): return
	interface_witness_opaque(w)
	error2(what, c" needs a concrete type")


# A conversion between a witness value and anything else: only a value
# of the same parameter type converts. Fatal, so the mismatch the
# ordinary rules would report next, in the witness's own name, is not.
void witness_conversion(int want, int got):
	if ((want < 0) || (got < 0)): return
	int w = interface_witness_index(want)
	int g = interface_witness_index(got)
	if (w == g): return
	if (g >= 0):
		char* want_text = interface_type_text(want)
		interface_witness_opaque(g)
		diag_part(c"it does not convert to '")
		diag_part(want_text)
		error(c"'")
	interface_witness_opaque(w)
	if (const_note_current()): error_at(c"a literal needs a concrete type", const_note_line_number, const_note_diag_line, const_note_diag_column, itoa(const_note_value))
	if (got == 3): error(c"a literal needs a concrete type")
	diag_part(c"a value of type '")
	diag_part(interface_type_text(got))
	error(c"' does not convert to it")


# An empty body for a function nothing reachable calls: the definition
# check's code is dropped or never written, so it only has to exist.
void interface_stub_body(int symbol, char* name):
	be_function_define(symbol, name)
	be_function_prologue()
	int frame_words = be_frame_words()
	stack_pos = stack_pos + frame_words
	be_return_bare()
	be_function_epilogue()
	stack_pos = stack_pos - frame_words


# The function a requirement stands for when the type is a witness.
void interface_witness_requirement(int iface, interface_requirement* requirement, int type):
	interface_signature* sig = interface_requirement_signature(iface, requirement, type)
	char* name = 0
	if (requirement.kind == 0):
		char* left_name = operator_mangle_type_name(interface_signature_type(sig, 0))
		char* right_name = operator_mangle_type_name(interface_signature_type(sig, 1))
		name = operator_build_name(requirement.op, left_name, right_name)
		free(left_name)
		free(right_name)
	else:
		char* prefix = strjoin(type_get_name(type), c"_")
		name = strjoin(prefix, requirement.name)
		free(prefix)
	# two bounds of one parameter may require the same function
	if (sym_lookup_quiet(name) < 0):
		int symbol = sym_declare_global(name, sig.result, 2)
		save_int(table + symbol + 22, sig.count)
		for i in range(sig.count): sym_record_param_type(symbol, i + 1, interface_signature_type(sig, i))
		interface_stub_body(symbol, name)
	free(name)
	interface_signature_free(sig)


# The witness type of parameter param of definition def, with the
# functions its bounds require.
int interface_witness_make(int def, int param):
	char* prefix = strjoin(generic_def_name(def), c"::")
	char* name = strjoin(prefix, generic_def_param_name(def, param))
	free(prefix)
	int type = type_push_size(name, 0)
	type_add_arg(type, strclone(c"$witness"), type_lookup(c"int"))
	if (cast(int, interface_witnesses) == 0): interface_witnesses = new list[interface_witness]
	interface_witness rec
	rec.type = type_canonical(type)
	rec.def = def
	rec.param = param
	interface_witnesses.push(rec)
	generic_bound_record* bound = generic_def_bounds(def)
	while (bound != 0):
		if (bound.param == param):
			interface_requirement* requirement = interface_records[bound.interface].first
			while (requirement != 0):
				interface_witness_requirement(bound.interface, requirement, type)
				requirement = requirement.next
		bound = bound.next
	return type


# 1 when definition def is a function whose every parameter has a bound
# that names a declared interface.
int interface_definition_checkable(int def):
	if (generic_def_kind(def) != 0): return 0
	if (generic_def_bounded(def) == 0): return 0
	interface_resolve_bounds(def)
	for i in range(generic_def_param_count(def)):
		int bounded = 0
		generic_bound_record* bound = generic_def_bounds(def)
		while (bound != 0):
			if (bound.interface < 0): return 0
			if (bound.param == i): bounded = 1
			bound = bound.next
		if (bounded == 0): return 0
	return 1


# Called by link_impl once every file has compiled, before the drain:
# queue the witness instantiation of each definition the check covers.
# Under 'w check' this stands in for the [int] probe, which then finds
# the definition used.
void interface_definition_check_all():
	# The check compiles code nothing calls, so it runs where that code
	# is never written ('w check') or is dropped (reloc_dce).
	if ((generic_check_mode == 0) && (reloc_dce == 0)): return
	if (definition_check_disabled): return
	while (interface_definitions_checked < generic_def_count()):
		int def = interface_definitions_checked
		interface_definitions_checked = interface_definitions_checked + 1
		if (interface_definition_checkable(def) == 0): continue
		if (import_in_auto_closure(generic_def_file(def))): continue
		# With an instantiation of its own the body's warnings are
		# reported there; without one, only 'w check' reads the body
		# for warnings, as its [int] probe did.
		int quiet = generic_def_used(def) || (generic_check_mode == 0)
		int n = generic_def_param_count(def)
		int args = cast(int, malloc(generic_max_params * __word_size__))
		import_scope_hide(generic_def_file(def))
		# The requirements are read from their file, as the body will
		# be: a retained source serves a span from a copy of the whole
		# file (code_generator/retained_emit.w), which is the larger
		# cost of the two for a span this short.
		int old_emit = ast_emit_retained_mode
		ast_emit_retained_mode = 0
		for i in range(n): save_ptr(args + i * __word_size__, interface_witness_make(def, i))
		ast_emit_retained_mode = old_emit
		import_scope_restore()
		int inst = generic_inst_intern(def, args, n, generic_mangle(generic_def_name(def), args, n))
		generic_insts[inst].use_line = 0
		generic_insts[inst].witness = 1 + quiet


# The drain's compile of a witness instantiation: the streaming grammar
# (the hooks live there, and the tree front end hands every error to
# it), nothing kept of the body.
void interface_definition_compile(int inst):
	int old_expressions = ast_expressions_mode
	int old_retain = ast_retain_mode
	int old_emit = ast_emit_retained_mode
	int old_muted = warning_muted
	ast_expressions_mode = 0
	ast_retain_mode = 0
	ast_emit_retained_mode = 0
	if (generic_insts[inst].witness == 2): warning_muted = 1
	interface_witness_first = 0
	while (interface_witnesses[interface_witness_first].def != generic_inst_def(inst)): interface_witness_first = interface_witness_first + 1
	interface_witness_count = generic_inst_arg_count(inst)
	witness_note_diag_line = 0
	witness_active = witness_active + 1
	import_scope_hide(generic_def_file(generic_inst_def(inst)))
	int outer = generic_inst_compiling
	generic_inst_compiling = inst + 1
	generic_instantiate_function(inst)
	generic_inst_compiling = outer
	import_scope_restore()
	witness_active = witness_active - 1
	warning_muted = old_muted
	ast_expressions_mode = old_expressions
	ast_retain_mode = old_retain
	ast_emit_retained_mode = old_emit


# 1 when a type argument of the instantiation is, or is built from, a
# witness: a body the definition check asked for from inside a body.
int interface_witness_argument(int inst):
	if (cast(int, interface_witnesses) == 0): return 0
	char* mangled = generic_inst_mangled(inst)
	int i = 0
	while (mangled[i] != 0):
		if ((mangled[i] == ':') && (mangled[i + 1] == ':')): return 1
		i = i + 1
	return 0


# Such an instantiation gets no body of its own (the callee's definition
# check reads it); its call sites land on an empty function.
void interface_witness_stub(int inst):
	char* name = generic_inst_mangled(inst)
	int symbol = sym_declare_global(name, 4, 2)
	interface_stub_body(symbol, name)
	int address = sym_value_at(symbol)
	addr_chain_patch(generic_inst_chain(inst), address)
	rel_chain_patch(generic_insts[inst].rel_chain, address)
	generic_insts[inst].rel_chain = 0


# A value of bounded parameter w given to parameter bound.param of
# definition def, whose bound w's own bounds do not include.
void interface_witness_unbounded(int w, int def, generic_bound_record* bound, char* use_file, int use_line, int use_column, char* use_token):
	char* label = interface_generic_label(def)
	char* note = strjoin(c"'", generic_def_param_name(def, bound.param))
	note = interface_text_add(note, c": ")
	note = interface_text_add(note, bound.name)
	note = interface_text_add(note, c"' is declared here")
	diag_related_add(generic_def_file(def), bound.line, bound.column, note)
	free(note)
	interface_witness_note(w, c"")
	char* underline = use_token
	if (underline == 0): underline = c""
	interface_site site
	interface_site_enter(&site, use_file, use_line, use_column, underline)
	diag_part(c"'")
	diag_part(interface_witness_param_name(w))
	diag_part(c"' does not satisfy '")
	diag_part(bound.name)
	diag_part(c"' required by '")
	diag_part(generic_def_param_name(def, bound.param))
	diag_part(c"' of ")
	diag_part(label)
	diag_part(c"; add '")
	diag_part(bound.name)
	diag_part(c"' to the bound of '")
	diag_part(interface_witness_param_name(w))
	type_error(c"'")
	interface_site_leave(&site)
	free(label)
