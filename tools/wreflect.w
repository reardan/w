# wbuild: binary=wreflect
# wbuild: target=field_reflection_test tag=tests dep=wv2 dep=wreflect dep=wfmt input=tests/field_reflection/derive.w.txt input=tests/field_reflection/shapes.w
# wbuild: step="bin/wfmt --check tests/field_reflection/derive.w.txt"
# wbuild: step="bin/wv2 symbols --json --layout --quiet tests/field_reflection/shapes.w" stdout_file="bin/field_reflection_layout_64.ndjson"
# wbuild: step="bin/wreflect --layout=bin/field_reflection_layout_64.ndjson -o bin/field_reflection_expanded.w tests/field_reflection/derive.w.txt"
# wbuild: step="bin/wfmt --check bin/field_reflection_expanded.w"
# wbuild: step="bin/wv2 --strict bin/field_reflection_expanded.w -o bin/field_reflection_expanded"
# wbuild: step="bin/field_reflection_expanded" expect_stdout="field_reflection OK"
# wbuild: step="bin/wv2 --strict --streaming bin/field_reflection_expanded.w -o bin/field_reflection_expanded_streaming"
# wbuild: step="bin/field_reflection_expanded_streaming" expect_stdout="field_reflection OK"
# wbuild: step="bin/wv2 x86 symbols --json --layout --quiet tests/field_reflection/shapes.w" stdout_file="bin/field_reflection_layout_32.ndjson"
# wbuild: step="bin/wreflect --layout=bin/field_reflection_layout_32.ndjson -o bin/field_reflection_expanded_32.w tests/field_reflection/derive.w.txt"
# wbuild: step="bin/wv2 x86 --strict bin/field_reflection_expanded_32.w -o bin/field_reflection_expanded_32"
# wbuild: step="bin/field_reflection_expanded_32" expect_stdout="field_reflection OK"
/*
wreflect: the prototype of compile-time field reflection
(docs/projects/field_reflection.md, unit S3 of
docs/projects/rattle_gap_plan.md).

	bin/wreflect --layout=types.ndjson -o out.w template

It is a source-to-source expander, not part of the compiler. It reads a
template written in the proposed syntax, expands every generic function
in it for each instantiation the file requests, and writes plain W that
today's compiler accepts. The struct field lists come from
'bin/wv2 symbols --json --layout' run on the module that declares the
structs, saved to the --layout file.

What it implements of the proposal:

	for f in fields(T):           the body is copied once per field of T
	f.name  f.type  f.index  f.offset
	field(value, f)               value.<the field's name>
	T.pointee  T.element          type projections, also after f.type
	is_struct(T) is_pointer(T) is_array(T) is_integer(T)
	same_type(A, B) array_length(T)
	if / else if / else           an arm whose condition is built only
	                              from the queries above, field indexes
	                              and integer literals is resolved here:
	                              the arms not taken are dropped
	compile_error(c"text", T)     reaching one in a kept arm is an error
	name[TYPE](...)               a call of a template generic: the
	                              instance is expanded on demand

The compiler would do all of this while it re-parses a generic's body
for an instantiation (grammar/generic.w); the document says where. The
tool exists to test the surface against real functions (equals, hash,
compare, describe, to_json and from_json in
tests/field_reflection/derive.w.txt) and to measure the code they
compile to. It is line based and knows only what those functions need:
one type parameter per generic, block-form 'for f in fields(...)' loops,
parenthesised 'if' conditions and '#' comments.
*/
import lib.lib
import lib.file
import lib.str
import structures.string
import structures.json


struct wr_struct:
	char* name
	list[char*] field_names
	list[char*] field_types
	list[int] field_offsets


# One generic function of the template: its name, its type parameter and
# the lines [first, last) of its definition (the header is line first).
struct wr_generic:
	char* name
	char* param
	int first
	int last


# What a rewrite knows: the bound type parameter (param is 0 outside a
# generic) and the enclosing field loops, innermost last.
struct wr_env:
	char* param
	char* arg
	list[char*] loop_names
	list[wr_struct*] loop_structs
	list[int] loop_fields


list[wr_struct*] wr_structs
list[wr_generic*] wr_generics
list[char*] wr_lines
# Requested instances, in request order: generic index and type argument
list[int] wr_inst_generics
list[char*] wr_inst_args
char* wr_template_path
int wr_current_line


void wr_fail(char* message, char* detail):
	string_builder* text = string_new()
	string_append(text, wr_template_path)
	string_append(text, c":")
	string_append_int(text, wr_current_line + 1)
	string_append(text, c": error: ")
	string_append(text, message)
	string_append(text, detail)
	string_append(text, c"\n")
	_ := write(2, text.data, text.length)
	exit(1)


int wr_ident_start(int c):
	return ((c >= 'a') && (c <= 'z')) || ((c >= 'A') && (c <= 'Z')) || (c == '_')


int wr_ident_part(int c):
	return wr_ident_start(c) || ((c >= '0') && (c <= '9'))


int wr_skip_spaces(char* s, int i):
	while ((s[i] == ' ') || (s[i] == '\t')): i = i + 1
	return i


# The index just past the string or character literal that opens at s[i]
int wr_skip_literal(char* s, int i):
	int quote = s[i]
	i = i + 1
	while ((s[i] != 0) && (s[i] != quote)):
		if ((s[i] == '\\') && (s[i + 1] != 0)): i = i + 1
		i = i + 1
	if (s[i] == quote): i = i + 1
	return i


# The index of the bracket that closes the one at s[open], or -1
int wr_match(char* s, int open):
	int depth = 0
	int i = open
	while (s[i] != 0):
		int c = s[i]
		if ((c == '"') || (c == '\'')):
			i = wr_skip_literal(s, i)
			continue
		if ((c == '(') || (c == '[')): depth = depth + 1
		if ((c == ')') || (c == ']')):
			depth = depth - 1
			if (depth == 0): return i
		i = i + 1
	return -1


char* wr_trim(char* s):
	int start = wr_skip_spaces(s, 0)
	int end = strlen(s)
	while ((end > start) && ((s[end - 1] == ' ') || (s[end - 1] == '\t'))): end = end - 1
	return substring(s, start, end)


# The top-level comma that splits a two-argument list, or -1
int wr_split_comma(char* s):
	int depth = 0
	int i = 0
	while (s[i] != 0):
		int c = s[i]
		if ((c == '"') || (c == '\'')):
			i = wr_skip_literal(s, i)
			continue
		if ((c == '(') || (c == '[')): depth = depth + 1
		if ((c == ')') || (c == ']')): depth = depth - 1
		if ((c == ',') && (depth == 0)): return i
		i = i + 1
	return -1


/* ---- types, as the spellings 'symbols --layout' prints ---- */

wr_struct* wr_struct_lookup(char* name):
	for wr_struct* s in wr_structs:
		if (strcmp(s.name, name) == 0): return s
	return 0


int wr_type_is_pointer(char* t):
	int n = strlen(t)
	return (n > 0) && (t[n - 1] == '*')


int wr_type_is_array(char* t):
	int n = strlen(t)
	return (n > 0) && (t[n - 1] == ']')


int wr_type_is_integer(char* t):
	list[char*] names = split(c"int int8 int16 int32 int64 uint8 uint16 uint32 uint64 char byte", ' ')
	for char* name in names:
		if (strcmp(name, t) == 0): return 1
	return 0


# c"" stands for "no such type": the projection of a type that has none.
# A query on it is false, so 'is_pointer(T) && same_type(T.pointee, char)'
# needs no nesting; using it as a type is an error.
char* wr_type_pointee(char* t):
	if (wr_type_is_pointer(t) == 0): return c""
	return substring(t, 0, strlen(t) - 1)


char* wr_type_element(char* t):
	if (wr_type_is_array(t) == 0): return c""
	return substring(t, 0, rindex_of(t, c"["))


int wr_type_array_length(char* t):
	if (wr_type_is_array(t) == 0): return 0
	return atoi(t + rindex_of(t, c"[") + 1)


int wr_env_loop(wr_env* env, char* name):
	int i = env.loop_names.length - 1
	while (i >= 0):
		if (strcmp(env.loop_names[i], name) == 0): return i
		i = i - 1
	return -1


# A type expression: a spelled type, the type parameter or 'f.type',
# followed by any number of '.pointee' / '.element' projections.
char* wr_resolve_type(char* text, wr_env* env):
	char* s = wr_trim(text)
	int i = 0
	while (wr_ident_part(s[i])): i = i + 1
	char* head = substring(s, 0, i)
	char* t = 0
	int loop = wr_env_loop(env, head)
	if (loop >= 0):
		if (starts_with(s + i, c".type") == 0): wr_fail(c"expected '.type' after the loop variable in ", s)
		i = i + 5
		t = env.loop_structs[loop].field_types[env.loop_fields[loop]]
	else if ((env.param != 0) && (strcmp(head, env.param) == 0)): t = env.arg
	else:
		# a spelled type: everything up to a projection
		while ((s[i] != 0) && (starts_with(s + i, c".pointee") == 0) && (starts_with(s + i, c".element") == 0)): i = i + 1
		t = wr_trim(substring(s, 0, i))
	while (s[i] != 0):
		if (starts_with(s + i, c".pointee")):
			t = wr_type_pointee(t)
			i = i + 8
		else if (starts_with(s + i, c".element")):
			t = wr_type_element(t)
			i = i + 8
		else: wr_fail(c"unknown type projection in ", s)
	return t


char* wr_mangle(char* name, char* type):
	string_builder* out = string_new()
	string_append(out, name)
	string_append(out, c"__")
	int i = 0
	while (type[i] != 0):
		int c = type[i]
		if (wr_ident_part(c)): string_append_char(out, c)
		else if (c == '*'): string_append(out, c"_p")
		else if (c == '['): string_append(out, c"_a")
		else if (c != ']'): string_append_char(out, '_')
		i = i + 1
	return out.data


int wr_generic_lookup(char* name):
	for i in range(wr_generics.length):
		if (strcmp(wr_generics[i].name, name) == 0): return i
	return -1


void wr_request(int generic, char* type):
	if (type[0] == 0): wr_fail(c"instantiation with no type: ", wr_generics[generic].name)
	for i in range(wr_inst_generics.length):
		if ((wr_inst_generics[i] == generic) && (strcmp(wr_inst_args[i], type) == 0)): return
	wr_inst_generics.push(generic)
	wr_inst_args.push(type)


/* ---- the rewrite of one line's code ---- */

char* wr_rewrite(char* s, wr_env* env);


# A query call 'name(args)' at s[i] (the name ends at s[open] == '('):
# appends its value and returns the index after ')', or -1 when name is
# not a query.
int wr_rewrite_query(char* name, char* s, int open, wr_env* env, string_builder* out):
	int kind = 0
	if (strcmp(name, c"is_struct") == 0): kind = 1
	else if (strcmp(name, c"is_pointer") == 0): kind = 2
	else if (strcmp(name, c"is_array") == 0): kind = 3
	else if (strcmp(name, c"is_integer") == 0): kind = 4
	else if (strcmp(name, c"array_length") == 0): kind = 5
	else if (strcmp(name, c"same_type") == 0): kind = 6
	if (kind == 0): return -1
	int close = wr_match(s, open)
	if (close < 0): wr_fail(c"unclosed '(' after ", name)
	char* args = substring(s, open + 1, close)
	int value = 0
	if (kind == 6):
		int comma = wr_split_comma(args)
		if (comma < 0): wr_fail(c"same_type takes two types: ", args)
		char* left = wr_resolve_type(substring(args, 0, comma), env)
		char* right = wr_resolve_type(args + comma + 1, env)
		value = (left[0] != 0) && (strcmp(left, right) == 0)
	else:
		char* t = wr_resolve_type(args, env)
		if (kind == 1): value = wr_struct_lookup(t) != 0
		if (kind == 2): value = wr_type_is_pointer(t)
		if (kind == 3): value = wr_type_is_array(t)
		if (kind == 4): value = wr_type_is_integer(t)
		if (kind == 5): value = wr_type_array_length(t)
	string_append_int(out, value)
	return close + 1


# 1 when a member access can follow the expression text directly
int wr_simple_operand(char* e):
	int i = 0
	while (e[i] != 0):
		int c = e[i]
		if ((wr_ident_part(c) == 0) && (c != '.') && (c != '[') && (c != ']')): return 0
		i = i + 1
	return 1


char* wr_rewrite(char* s, wr_env* env):
	string_builder* out = string_new()
	int i = 0
	while (s[i] != 0):
		int c = s[i]
		if (c == '#'):
			string_append(out, s + i)
			break
		if ((c == '"') || (c == '\'')):
			int end = wr_skip_literal(s, i)
			string_append_bytes(out, s + i, end - i)
			i = end
			continue
		if (wr_ident_start(c) == 0):
			string_append_char(out, c)
			i = i + 1
			# a number's suffix letters are not an identifier
			while (((c >= '0') && (c <= '9')) && wr_ident_part(s[i])):
				string_append_char(out, s[i])
				i = i + 1
			continue
		int start = i
		while (wr_ident_part(s[i])): i = i + 1
		char* name = substring(s, start, i)
		int member = (start > 0) && (s[start - 1] == '.')
		int loop = -1
		if (member == 0): loop = wr_env_loop(env, name)
		if (loop >= 0):
			# f.name, f.index, f.offset, or a type expression from f.type
			wr_struct* st = env.loop_structs[loop]
			int field = env.loop_fields[loop]
			if (starts_with(s + i, c".name") && (wr_ident_part(s[i + 5]) == 0)):
				string_append(out, c"c\"")
				string_append(out, st.field_names[field])
				string_append(out, c"\"")
				i = i + 5
			else if (starts_with(s + i, c".index") && (wr_ident_part(s[i + 6]) == 0)):
				string_append_int(out, field)
				i = i + 6
			else if (starts_with(s + i, c".offset") && (wr_ident_part(s[i + 7]) == 0)):
				string_append_int(out, st.field_offsets[field])
				i = i + 7
			else if (starts_with(s + i, c".type")):
				int end = i + 5
				while (starts_with(s + end, c".pointee") || starts_with(s + end, c".element")): end = end + 8
				char* t = wr_resolve_type(substring(s, start, end), env)
				if (t[0] == 0): wr_fail(c"no such type: ", substring(s, start, end))
				string_append(out, t)
				i = end
			else: wr_fail(c"a field loop variable has .name, .type, .index and .offset: ", name)
			continue
		if ((member == 0) && (env.param != 0) && (strcmp(name, env.param) == 0)):
			int end = i
			while (starts_with(s + end, c".pointee") || starts_with(s + end, c".element")): end = end + 8
			char* t = wr_resolve_type(substring(s, start, end), env)
			if (t[0] == 0): wr_fail(c"no such type: ", substring(s, start, end))
			string_append(out, t)
			i = end
			continue
		if ((member == 0) && (s[i] == '(')):
			int after = wr_rewrite_query(name, s, i, env, out)
			if (after >= 0):
				i = after
				continue
			if (strcmp(name, c"field") == 0):
				int close = wr_match(s, i)
				if (close < 0): wr_fail(c"unclosed '(' after ", name)
				char* args = substring(s, i + 1, close)
				int comma = wr_split_comma(args)
				if (comma < 0): wr_fail(c"field takes a value and a loop variable: ", args)
				int which = wr_env_loop(env, wr_trim(args + comma + 1))
				if (which < 0): wr_fail(c"field's second argument is not a field loop variable: ", args)
				char* value = wr_rewrite(wr_trim(substring(args, 0, comma)), env)
				if (wr_simple_operand(value)): string_append(out, value)
				else:
					string_append(out, c"(")
					string_append(out, value)
					string_append(out, c")")
				string_append(out, c".")
				string_append(out, env.loop_structs[which].field_names[env.loop_fields[which]])
				i = close + 1
				continue
			if (strcmp(name, c"compile_error") == 0):
				int close = wr_match(s, i)
				wr_fail(c"compile_error reached: ", wr_rewrite(substring(s, i + 1, close), env))
		if ((member == 0) && (s[i] == '[')):
			int generic = wr_generic_lookup(name)
			if (generic >= 0):
				int close = wr_match(s, i)
				if (close < 0): wr_fail(c"unclosed '[' after ", name)
				char* t = wr_resolve_type(substring(s, i + 1, close), env)
				wr_request(generic, t)
				string_append(out, wr_mangle(name, t))
				i = close + 1
				continue
		string_append(out, name)
	return out.data


/* ---- conditions resolved at expansion ---- */

# 1 when the rewritten condition holds only integer literals, the
# operators below and parentheses: nothing left for the program to compute.
int wr_condition_is_static(char* cond):
	int i = 0
	while (cond[i] != 0):
		if (index_of(c"0123456789 \t()!&|=<>", substring(cond, i, i + 1)) < 0): return 0
		i = i + 1
	return 1


char* wr_cond_text
int wr_cond_at

int wr_cond_or();


int wr_cond_accept(char* op):
	wr_cond_at = wr_skip_spaces(wr_cond_text, wr_cond_at)
	if (starts_with(wr_cond_text + wr_cond_at, op) == 0): return 0
	wr_cond_at = wr_cond_at + strlen(op)
	return 1


int wr_cond_primary():
	if (wr_cond_accept(c"!")): return wr_cond_primary() == 0
	if (wr_cond_accept(c"(")):
		int inner = wr_cond_or()
		if (wr_cond_accept(c")") == 0): wr_fail(c"')' expected in condition ", wr_cond_text)
		return inner
	wr_cond_at = wr_skip_spaces(wr_cond_text, wr_cond_at)
	int value = 0
	int digits = 0
	while ((wr_cond_text[wr_cond_at] >= '0') && (wr_cond_text[wr_cond_at] <= '9')):
		value = value * 10 + (wr_cond_text[wr_cond_at] - '0')
		wr_cond_at = wr_cond_at + 1
		digits = digits + 1
	if (digits == 0): wr_fail(c"number expected in condition ", wr_cond_text)
	return value


int wr_cond_compare():
	int left = wr_cond_primary()
	if (wr_cond_accept(c"==")): return left == wr_cond_primary()
	if (wr_cond_accept(c"!=")): return left != wr_cond_primary()
	if (wr_cond_accept(c"<=")): return left <= wr_cond_primary()
	if (wr_cond_accept(c">=")): return left >= wr_cond_primary()
	if (wr_cond_accept(c"<")): return left < wr_cond_primary()
	if (wr_cond_accept(c">")): return left > wr_cond_primary()
	return left


int wr_cond_and():
	int value = wr_cond_compare()
	while (wr_cond_accept(c"&&")):
		int right = wr_cond_compare()
		value = (value != 0) && (right != 0)
	return value


int wr_cond_or():
	int value = wr_cond_and()
	while (wr_cond_accept(c"||")):
		int right = wr_cond_and()
		value = (value != 0) || (right != 0)
	return value


int wr_condition_value(char* cond):
	wr_cond_text = cond
	wr_cond_at = 0
	return wr_cond_or() != 0


/* ---- block expansion ---- */

int wr_indent(char* line):
	int i = 0
	while (line[i] == '\t'): i = i + 1
	return i


int wr_blank(char* line):
	int i = wr_skip_spaces(line, 0)
	return (line[i] == 0) || (line[i] == '#')


void wr_emit(string_builder* out, int indent, char* code):
	for i in range(indent): string_append_char(out, '\t')
	string_append(out, code)
	string_append_char(out, '\n')


# The first line after line i that is not deeper than it: the end of the
# block line i opens. Blank and comment lines belong to the block they
# are followed by.
int wr_block_end(int i, int last):
	int level = wr_indent(wr_lines[i])
	int j = i + 1
	int end = j
	while (j < last):
		if (wr_blank(wr_lines[j]) == 0):
			if (wr_indent(wr_lines[j]) <= level): break
			end = j + 1
		j = j + 1
	return end


# 1 when a line of [first, last) declares a local: two names in a row
# ('int c = ...', 'json_value* items = ...')
int wr_block_declares(int first, int last):
	for i in range(first, last):
		char* line = wr_lines[i]
		if (wr_blank(line)): continue
		int at = wr_indent(line)
		int start = at
		while (wr_ident_part(line[at])): at = at + 1
		if (at == start): continue
		char* word = substring(line, start, at)
		if (index_of(c" return if else for while switch case break continue defer ", strjoin(strjoin(c" ", word), c" ")) >= 0): continue
		while (line[at] == '*'): at = at + 1
		if ((line[at] == ' ') && wr_ident_start(line[at + 1])): return 1
	return 0


void wr_expand(int first, int last, int delta, wr_env* env, string_builder* out);


# The header of an arm at wr_lines[i]: sets the outputs and returns 1 for
# 'if (cond):' / 'else if (cond):' / 'else:', 0 for any other line.
# *cond is 0 for a bare else; *rest is the statement after the ':' on the
# same line, or 0 for a block arm.
int wr_arm(int i, int want_else, char** cond, char** rest):
	char* code = wr_lines[i] + wr_indent(wr_lines[i])
	int at = 0
	if (want_else):
		if (starts_with(code, c"else") == 0): return 0
		at = wr_skip_spaces(code, 4)
		if (code[at] == ':'):
			*cond = 0
			char* tail = wr_trim(code + at + 1)
			*rest = 0
			if (tail[0] != 0): *rest = tail
			return 1
	if ((starts_with(code + at, c"if") == 0) || wr_ident_part(code[at + 2])): return 0
	at = wr_skip_spaces(code, at + 2)
	if (code[at] != '('): wr_fail(c"the prototype needs a parenthesised condition: ", code)
	int close = wr_match(code, at)
	if ((close < 0) || (code[close + 1] != ':')): wr_fail(c"'if (condition):' expected: ", code)
	*cond = substring(code, at + 1, close)
	char* tail = wr_trim(code + close + 2)
	*rest = 0
	if (tail[0] != 0): *rest = tail
	return 1


# Emit an arm's body: its one-line statement, or its block.
void wr_arm_body(int i, char* rest, int end, int indent, int delta, wr_env* env, string_builder* out):
	if (rest != 0): wr_emit(out, indent, wr_rewrite(rest, env))
	else: wr_expand(i + 1, end, delta, env, out)


# An if / else if / else chain starting at line i. Arms whose condition
# is resolved here vanish: a false one with its body, a true one leaving
# only its body (and ending the chain). Returns the line after the chain.
int wr_expand_chain(int i, int last, int delta, wr_env* env, string_builder* out):
	int level = wr_indent(wr_lines[i])
	int kept = 0
	int done = 0
	int first = 1
	while (i < last):
		char* cond = 0
		char* rest = 0
		wr_current_line = i
		if (wr_blank(wr_lines[i]) || (wr_indent(wr_lines[i]) != level)): break
		if (wr_arm(i, first == 0, &cond, &rest) == 0): break
		int end = wr_block_end(i, last)
		first = 0
		if (done == 0):
			char* text = 0
			int fixed = 0
			int value = 1
			if (cond != 0):
				text = wr_rewrite(cond, env)
				fixed = wr_condition_is_static(text)
				if (fixed): value = wr_condition_value(text)
			else: fixed = 1
			if (fixed == 0):
				string_builder* header = string_new()
				if (kept): string_append(header, c"else ")
				string_append(header, c"if (")
				string_append(header, text)
				string_append(header, c"):")
				if (rest != 0):
					string_append(header, c" ")
					string_append(header, wr_rewrite(rest, env))
					wr_emit(out, level + delta, header.data)
				else:
					wr_emit(out, level + delta, header.data)
					wr_expand(i + 1, end, delta, env, out)
				kept = kept + 1
			else if (value):
				# taken for certain: the chain ends with this arm's body
				if (kept):
					wr_emit(out, level + delta, c"else:")
					wr_arm_body(i, rest, end, level + delta + 1, delta, env, out)
				else: wr_arm_body(i, rest, end, level + delta, delta - 1, env, out)
				done = 1
		i = end
	return i


# 'for NAME in fields(TYPE):' at line i: the body once per field
int wr_expand_fields_loop(int i, int last, int delta, wr_env* env, string_builder* out):
	char* code = wr_lines[i] + wr_indent(wr_lines[i])
	int level = wr_indent(wr_lines[i])
	int at = wr_skip_spaces(code, 3)
	int start = at
	while (wr_ident_part(code[at])): at = at + 1
	char* name = substring(code, start, at)
	int open = index_of(code, c"fields(") + 6
	int close = wr_match(code, open)
	if ((close < 0) || (code[close + 1] != ':') || (wr_trim(code + close + 2)[0] != 0)):
		wr_fail(c"'for f in fields(T):' with an indented body expected: ", code)
	char* type = wr_resolve_type(substring(code, open + 1, close), env)
	wr_struct* st = wr_struct_lookup(type)
	if (st == 0): wr_fail(c"fields() of a type that is not a struct: ", type)
	int end = wr_block_end(i, last)
	int scoped = wr_block_declares(i + 1, end)
	env.loop_names.push(name)
	env.loop_structs.push(st)
	env.loop_fields.push(0)
	int top = env.loop_fields.length - 1
	for k in range(st.field_names.length):
		env.loop_fields[top] = k
		if (scoped):
			# each copy is its own scope, as it is in the proposal
			wr_emit(out, level + delta, c"if (1):")
			wr_expand(i + 1, end, delta, env, out)
		else: wr_expand(i + 1, end, delta - 1, env, out)
	_ := env.loop_names.pop()
	_ := env.loop_structs.pop()
	_ := env.loop_fields.pop()
	return end


int wr_is_fields_loop(char* code):
	if (starts_with(code, c"for ") == 0): return 0
	return index_of(code, c" in fields(") > 0


void wr_expand(int first, int last, int delta, wr_env* env, string_builder* out):
	int i = first
	while (i < last):
		char* line = wr_lines[i]
		wr_current_line = i
		if (wr_blank(line)):
			if (wr_skip_spaces(line, 0) == strlen(line)): string_append_char(out, '\n')
			else: wr_emit(out, wr_indent(line) + delta, line + wr_indent(line))
			i = i + 1
			continue
		char* code = line + wr_indent(line)
		char* cond = 0
		char* rest = 0
		if (wr_is_fields_loop(code)): i = wr_expand_fields_loop(i, last, delta, env, out)
		else if (wr_arm(i, 0, &cond, &rest)): i = wr_expand_chain(i, last, delta, env, out)
		else:
			wr_emit(out, wr_indent(line) + delta, wr_rewrite(code, env))
			i = i + 1


/* ---- the template ---- */

# A top-level 'TYPE name[T](...):' line: returns the index of the name
# within the line, or -1.
int wr_generic_header(char* line, char** name, char** param):
	if ((wr_indent(line) != 0) || wr_blank(line)): return -1
	int n = strlen(line)
	if (line[n - 1] != ':'): return -1
	int paren = index_of(line, c"(")
	if ((paren < 4) || (line[paren - 1] != ']')): return -1
	int open = paren - 2
	while ((open > 0) && wr_ident_part(line[open])): open = open - 1
	if (line[open] != '['): return -1
	int start = open
	while ((start > 0) && wr_ident_part(line[start - 1])): start = start - 1
	if (start == open): return -1
	*name = substring(line, start, open)
	*param = substring(line, open + 1, paren - 1)
	return start


void wr_scan_generics():
	int i = 0
	while (i < wr_lines.length):
		char* name = 0
		char* param = 0
		if (wr_generic_header(wr_lines[i], &name, &param) >= 0):
			wr_generic* g = new wr_generic()
			g.name = name
			g.param = param
			g.first = i
			g.last = wr_block_end(i, wr_lines.length)
			wr_generics.push(g)
			i = g.last
		else: i = i + 1


wr_env* wr_env_new(char* param, char* arg):
	wr_env* env = new wr_env()
	env.param = param
	env.arg = arg
	env.loop_names = new list[char*]
	env.loop_structs = new list[wr_struct*]
	env.loop_fields = new list[int]
	return env


# The header of an instance: 'TYPE name__mangled(params)' with no ':'
char* wr_instance_header(int generic, char* type):
	wr_generic* g = wr_generics[generic]
	wr_current_line = g.first
	char* line = wr_rewrite(wr_lines[g.first], wr_env_new(g.param, type))
	return substring(line, 0, strlen(line) - 1)


void wr_load_layout(char* path):
	char* text = file_read_text(path)
	if (text == 0):
		wr_template_path = path
		wr_fail(c"cannot read the layout file", c"")
	for char* row in split(text, '\n'):
		if (index_of(row, c"\"kind\": \"struct\"") < 0): continue
		json_value* record = json_parse(row)
		if (record == 0): continue
		json_value* fields = json_object_get(record, c"fields")
		if (fields == 0): continue
		wr_struct* st = new wr_struct()
		st.name = json_object_get(record, c"name").string_value
		st.field_names = new list[char*]
		st.field_types = new list[char*]
		st.field_offsets = new list[int]
		for i in range(json_array_length(fields)):
			json_value* field = json_array_get(fields, i)
			st.field_names.push(json_object_get(field, c"name").string_value)
			st.field_types.push(json_object_get(field, c"type").string_value)
			st.field_offsets.push(json_object_get(field, c"offset").int_value)
		wr_structs.push(st)


int main(int argc, int argv):
	char* layout = 0
	char* output = 0
	char* template = 0
	int i = 1
	while (i < argc):
		char** slot = argv + i * __word_size__
		char* arg = *slot
		if (starts_with(arg, c"--layout=")): layout = arg + 9
		else if ((strcmp(arg, c"-o") == 0) && (i + 1 < argc)):
			i = i + 1
			slot = argv + i * __word_size__
			output = *slot
		else: template = arg
		i = i + 1
	if ((layout == 0) || (output == 0) || (template == 0)):
		println(c"usage: wreflect --layout=types.ndjson -o out.w template")
		return 2
	wr_structs = new list[wr_struct*]
	wr_generics = new list[wr_generic*]
	wr_inst_generics = new list[int]
	wr_inst_args = new list[char*]
	wr_load_layout(layout)
	wr_template_path = template
	char* text = file_read_text(template)
	if (text == 0): wr_fail(c"cannot read the template", c"")
	wr_lines = split(text, '\n')
	if ((wr_lines.length > 0) && (wr_lines[wr_lines.length - 1][0] == 0)): _ := wr_lines.pop()
	wr_scan_generics()

	# The plain parts of the file, before and after the generics. Their
	# calls of a generic request the first instances.
	wr_env* plain = wr_env_new(0, 0)
	string_builder* head = string_new()
	string_builder* tail = string_new()
	int at = 0
	for g in range(wr_generics.length + 1):
		# a segment ends before the comment lines that lead the next generic
		int end = wr_lines.length
		if (g < wr_generics.length):
			end = wr_generics[g].first
			while ((end > at) && wr_blank(wr_lines[end - 1])): end = end - 1
		while ((g > 0) && (at < end) && wr_blank(wr_lines[at])): at = at + 1
		if (g == 0): wr_expand(at, end, 0, plain, head)
		else: wr_expand(at, end, 0, plain, tail)
		if (g < wr_generics.length): at = wr_generics[g].last

	# Instances, in request order; a body may request more.
	string_builder* bodies = string_new()
	int next = 0
	while (next < wr_inst_generics.length):
		int generic = wr_inst_generics[next]
		char* type = wr_inst_args[next]
		wr_generic* g = wr_generics[generic]
		string_append(bodies, c"\n\n# ")
		string_append(bodies, g.name)
		string_append(bodies, c"[")
		string_append(bodies, type)
		string_append(bodies, c"]\n")
		string_append(bodies, wr_instance_header(generic, type))
		string_append(bodies, c":\n")
		wr_expand(g.first + 1, g.last, 0, wr_env_new(g.param, type), bodies)
		next = next + 1

	string_builder* out = string_new()
	string_append(out, c"# Generated by bin/wreflect from ")
	string_append(out, template)
	string_append(out, c". Do not edit.\n")
	string_append(out, head.data)
	string_append(out, c"\n\n")
	for k in range(wr_inst_generics.length):
		string_append(out, wr_instance_header(wr_inst_generics[k], wr_inst_args[k]))
		string_append(out, c";\n")
	string_append(out, bodies.data)
	string_append(out, c"\n\n")
	string_append(out, tail.data)
	if (file_write_text(output, out.data) == 0):
		wr_template_path = output
		wr_fail(c"cannot write the output", c"")
	return 0
