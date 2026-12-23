/*
Contract clauses (unit K1 of docs/projects/rattle_gap_plan.md; the
design note is docs/projects/contracts.md).

	int isqrt(int n):
		requires n >= 0
		ensures result * result <= n
		int r = 0
		while ((r + 1) * (r + 1) <= n): r = r + 1
		return r

A clause is a line at the head of a function body, before its first
statement. 'requires e' is checked right there, after the prologue, with
the parameters in scope. 'ensures e' is checked at every exit of the
body -- each 'return', each '?' that propagates an error, and the
fall-through end -- after the deferred statements have run, with
'result' naming the value being returned. A clause that fails calls the
noreturn runtime helper __w_contract_trap (structures/w_list.w) with a
message built at compile time: the clause's kind and source text, the
function, the file and the clause's line.

How it is compiled. The head of the body is read lexically: each
clause's tokens are skipped and its span recorded (contract_clause_parse),
which is all --contracts=off does, so an off build emits exactly the
bytes of the same source with its clause lines blanked. With the checks
on, a span is compiled by seeking the lexer back to it inside the same
stream (the file, a retained source window, the copy of a body being
inlined), parsing the expression with whichever front end is active
(contract_guard) and returning the lexer to where it was: once for a
'requires', once per exit for an 'ensures'. Nothing is reopened or
copied, and a body emitted in place of a call (grammar/inline_call.w)
checks its clauses at the call site like any other.

Names in an 'ensures' clause resolve as they would at the head of the
body, wherever the exit is: the locals the body declared are hidden
while the clause is parsed (sym_hide_from / sym_hide_to,
compiler/symbol_table.w), so a clause can only speak about parameters,
globals and 'result', which is what a caller can see.

The checks follow the division check's pattern (K3,
docs/projects/division_check.md): the trap call is a cold noreturn call
(no register spill or reload around it, not a call for the inline
table), and a check's bytes are left out of the body's inline budget.

This file is compiled by the committed seed: only seed-understood
syntax here, and no clauses.
*/

int expression();
int ast_contract_guard(int target);
void be_emit_inline_cstr(int len, char* s);
void emit_typed_local_storage(int type, int has_initializer);
int inline_source_copy(int offset, int end, char** out);
int import_alias_lookup(char* name);
char* inline_body_name();
int inline_body_clause_end();


struct contract_clause:
	int ensures       # 0 'requires', 1 'ensures'
	int offset        # byte offset of the expression's first token
	int line          # 0-based line of that token
	int column        # 0-based column
	int end           # offset of the token after the clause, -1 at the end of the input
	int tab           # indentation of the clause's line
	int at_line       # 1-based line and column of the keyword
	int at_column
	int uses_result   # the clause names the returned value
	char* text        # the expression as written (owned)


# The 'ensures' clauses of the bodies being compiled, innermost last (a
# body inlined at a call site, or a generic function instantiated inside
# an expression, nests in its caller's). contract_base is the first one
# of the innermost body, contract_scope the symbol-table position its
# block opened at, contract_function its name; contract_frames holds
# the enclosing bodies' three values.
list[contract_clause] contract_clauses
list[int] contract_frames
int contract_base
int contract_scope
char* contract_function

# contract_body_pending (declared in grammar/statement.w, which reads
# it first) is armed by function_definition, ast_function_body and
# inline_emit_call right before they parse a body; the block the next
# statement() opens consumes it.

# Offset of the token after the clauses at the head of the body opened
# last, -1 when it had none.
int contract_head_end

# 'w symbols --json': each clause of each function, by symbol record.
list[int] contract_note_syms
list[int] contract_note_ensures
list[char*] contract_note_texts


int contract_count():
	if (cast(int, contract_clauses) == 0): return 0
	return contract_clauses.length


int contract_frame_count():
	if (cast(int, contract_frames) == 0): return 0
	return contract_frames.length


# Roll the registry back to an earlier state (compiler/analysis_state.w:
# a statement that failed under 'check --all-errors').
void contract_truncate(int clauses, int frames, int base, int scope, char* function):
	while (contract_count() > clauses):
		free(contract_clauses[contract_clauses.length - 1].text)
		contract_clauses.pop()
	while (contract_frame_count() > frames): contract_frames.pop()
	contract_base = base
	contract_scope = scope
	contract_function = function


char* contract_word(int ensures):
	if (ensures): return c"ensures"
	return c"requires"


# 'requires' and 'ensures' are contextual: a program that has a
# variable, function, type, generic or import alias of that name in
# scope keeps its meaning, and the word never starts a clause there.
int contract_name_taken(char* name):
	if (sym_probe(name) >= 0): return 1
	if (type_lookup(name) >= 0): return 1
	if (generic_def_lookup(name, 0) >= 0): return 1
	if (generic_def_lookup(name, 1) >= 0): return 1
	return import_alias_lookup(name) >= 0


# 0 when the current token does not start a clause, 1 for 'requires', 2
# for 'ensures'. The word must be free (contract_name_taken) and must
# not be followed by ':' or '=' ('requires := 1', 'ensures = x', a
# label): those keep declaring, assigning and labelling.
int contract_clause_ahead():
	if ((token[0] != 'r') && (token[0] != 'e')): return 0
	int kind = 0
	if (strcmp(token, c"requires") == 0): kind = 1
	else if (strcmp(token, c"ensures") == 0): kind = 2
	if (kind == 0): return 0
	if ((nextc == ':') || (nextc == '=')): return 0
	if (contract_name_taken(token)): return 0
	if ((nextc == ' ') || (nextc == 9)):
		# One token of look-ahead, restored (the save/seek/restore of
		# grammar/statement.w's coverage_statement_is_label)
		char* saved = generic_reparse_save()
		int muted = analysis_probe_depth
		analysis_probe_depth = 1
		get_token()
		analysis_probe_depth = muted
		int assigns = (token[0] == ':') || (token[0] == '=')
		getchar_seek(file, load_ptr(saved + 7 * __word_size__))
		generic_reparse_restore(saved)
		if (assigns): return 0
	return kind


# The register pre-scan's twin of contract_clause_ahead
# (compiler/regalloc_scan.w): name is the first word of a line at the
# head of the body, next the first byte after it and the blanks that
# follow.
int contract_scan_clause(char* name, int next):
	if ((name[0] != 'r') && (name[0] != 'e')): return 0
	if ((strcmp(name, c"requires") != 0) && (strcmp(name, c"ensures") != 0)): return 0
	if ((next == ':') || (next == '=')): return 0
	return contract_name_taken(name) == 0


# A copy of the source bytes from..to with every run of white space
# that holds a line break folded to one space, so a clause written over
# several lines is one line of the report.
char* contract_text(int from, int to, char* fallback):
	char* raw = 0
	int length = inline_source_copy(from, to, &raw)
	if (length <= 0): return strclone(fallback)
	length = length - 1   # the newline inline_source_copy appends
	char* text = cast(char*, malloc(length + 1))
	int n = 0
	int i = 0
	while (i < length):
		int c = raw[i] & 255
		if ((c == ' ') || (c == 9) || (c == 10) || (c == 13)):
			int j = i
			int breaks = 0
			while ((j < length) && ((raw[j] == ' ') || (raw[j] == 9) || (raw[j] == 10) || (raw[j] == 13))):
				if (raw[j] == 10): breaks = 1
				j = j + 1
			if (breaks):
				text[n] = ' '
				n = n + 1
				i = j
				continue
		text[n] = c
		n = n + 1
		i = i + 1
	text[n] = 0
	free(raw)
	return text


# Point the next (fatal) diagnostic at a clause's keyword rather than at
# the token the lexer has reached.
void contract_error_at(int line, int column):
	line_number = line - 1
	diag_token_line = line
	diag_token_column = column


void contract_note(int ensures, char* text):
	if (inline_depth != 0): return;
	if (cast(int, contract_note_syms) == 0):
		contract_note_syms = new list[int]
		contract_note_ensures = new list[int]
		contract_note_texts = new list[char*]
	contract_note_syms.push(current_function_symbol)
	contract_note_ensures.push(ensures)
	contract_note_texts.push(strclone(text))


# 'w symbols --json': the ', "requires": [...]' and ', "ensures": [...]'
# members of the record of symbol contract_note_symbol, each the clause
# texts in source order. A function without clauses of a kind has no
# such member.
void contract_notes_array(int ensures):
	int found = 0
	for i in range(contract_note_syms.length):
		if ((contract_note_syms[i] != contract_note_symbol) || (contract_note_ensures[i] != ensures)): continue
		if (found == 0):
			diag_write_cstr(c", ")
			diag_write_json_string(contract_word(ensures))
			diag_write_cstr(c": [")
		else: diag_write_cstr(c", ")
		diag_write_json_string(contract_note_texts[i])
		found = 1
	if (found): diag_write_cstr(c"]")


void contract_notes_json():
	if (cast(int, contract_note_syms) == 0): return;
	contract_notes_array(0)
	contract_notes_array(1)


# 1 when a struct or safe slice is returned through the caller's buffer.
int contract_returns_aggregate(int declared):
	return type_is_safe_slice(declared) || (type_num_args(declared) > 0)


# The function a clause belongs to, for its report.
char* contract_function_name():
	if (contract_function != 0): return contract_function
	# --contracts=off keeps no frame: a diagnostic names the definition
	return last_global_declaration


# Call __w_contract_trap(message), found and declared like the bounds
# and division helpers (grammar/postfix_expr.w). The message is the
# clause's whole report, so the trap path is three instructions: the
# inline literal, a push and the call.
void contract_trap_call(int i):
	int ensures = contract_clauses[i].ensures
	char* helper_name = c"__w_contract_trap"
	int t = sym_lookup(helper_name)
	# --freestanding (x64 objects only): the same ud2 as a failed bounds
	# check, unless the object defined the helper above
	if (freestanding_mode && (t < 0)):
		emit(2, c"\x0f\x0b")
		return;
	if (t < 0): t = sym_declare_global(helper_name, 4, 2)
	char* line = itoa(contract_clauses[i].at_line)
	char* a = strjoin(contract_word(ensures), c" failed: ")
	char* b = strjoin(a, contract_clauses[i].text)
	char* c = strjoin(b, c"\x0a  in ")
	char* d = strjoin(c, contract_function_name())
	char* e = strjoin(d, c" (")
	char* f = strjoin(e, filename)
	char* g = strjoin(f, c":")
	char* h = strjoin(g, line)
	char* message = strjoin(h, c")")
	int calls = inline_real_calls
	be_emit_inline_cstr(strlen(message), message)
	push_eax()
	call_noreturn_cold = 1
	call_symbol(t, helper_name)
	call_noreturn_cold = 0
	inline_noreturn_calls = inline_noreturn_calls + inline_real_calls - calls
	free(line)
	free(a)
	free(b)
	free(c)
	free(d)
	free(e)
	free(f)
	free(g)
	free(h)
	free(message)


# A clause's value must be something a branch can test: an integer, a
# bool, a char, an enum or a pointer. -1 is a condition chain ('&&',
# '||', '!'), which is one by construction.
int contract_type_ok(int type):
	if (type == -1): return 1
	if (type == 3): return 1
	if (type == 4): return 0
	int t = type_unqualified(type)
	if (t < 0): return 0
	if (type_get_pointer_level(t) > 0): return 1
	if (type_num_args(t) > 0): return 0
	int kind = value_class(type)
	return (kind == VC_INT) || (kind == VC_CHAR)


# Parse the clause expression at the current token and branch to target
# when it is true. Returns its promoted type, -1 for a condition chain.
# Both front ends: the retained one builds and lowers a tree
# (grammar/ast_statement.w), the streaming one emits as it parses, the
# condition in discard position either way (grammar/cond_branch.w).
int contract_guard(int target):
	int type = ast_contract_guard(target)
	if (type != -2): return type
	cond_discard_arm()
	type = expression()
	cond_discard_clear()
	if (cond_pending): type = -1
	else: type = promote(type)
	cond_branch_consume(target, 1)
	return type


# Emit the check of clause i at the current code position: seek the
# lexer to the clause inside the stream being read, compile 'if the
# expression is false, trap', and put the lexer back.
void contract_check(int i):
	int start = codepos
	int capture = inline_exclude_begin()
	int ensures = contract_clauses[i].ensures
	char* save = generic_reparse_save()
	int outer_line_tab = statement_line_tab
	getchar_seek(file, contract_clauses[i].offset)
	byte_offset = contract_clauses[i].offset
	line_number = contract_clauses[i].line
	column_number = contract_clauses[i].column
	tab_level = contract_clauses[i].tab
	token_newline = 0
	# nextc = 0 keeps get_character() from counting the outer parse's
	# stale lookahead character into the new position
	nextc = 0
	nextc = get_character()
	get_token()
	# A line at the clause's own indentation is the next clause or the
	# first statement, never a call tail of this expression
	statement_line_tab = contract_clauses[i].tab + 1
	int node = retained_enter(retained_statement, filename, token_start_offset, diag_token_line, diag_token_column, contract_word(ensures))
	int outer_condition = condition_context
	condition_context = 1
	int h = be_ctrl_block()
	int type = contract_guard(h)
	condition_context = outer_condition
	int end = contract_clauses[i].end
	if ((end >= 0) && (token[0] != 0) && (token_start_offset < end)):
		diag_part(c"unexpected '")
		diag_part(token)
		error3(c"' after the expression of a '", contract_word(ensures), c"' clause")
	if (((end < 0) && (token[0] != 0)) || ((end >= 0) && ((token[0] == 0) || (token_start_offset != end)))):
		contract_error_at(contract_clauses[i].at_line, contract_clauses[i].at_column)
		error3(c"'", contract_word(ensures), c"' clause continues past its last line; indent continuation lines deeper than the clause")
	if (contract_type_ok(type) == 0):
		contract_error_at(contract_clauses[i].at_line, contract_clauses[i].at_column)
		diag_part(c"'")
		diag_part(contract_word(ensures))
		value_type_error(c"' clause must be an integer, bool or pointer expression, got", type)
	contract_trap_call(i)
	be_ctrl_end(h)
	retained_leave(node, token_start_offset)
	statement_line_tab = outer_line_tab
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	inline_exclude_end(capture, start)
	contract_checks_emitted = contract_checks_emitted + 1


# A function exit: the value being returned is in the accumulator (a
# struct's or a safe slice's is already in the caller's buffer), the
# deferred statements have run. Checks every 'ensures' clause of the
# body being compiled and leaves the accumulator as it found it.
#
# 'result' is a local declared for the duration over the slot that
# saves the accumulator (an aggregate is copied from the caller's
# buffer first), outside register promotion and the debugger's local
# notes, like the parameters of an inlined body. The body's own locals
# are hidden meanwhile, so the clause reads what it read at the head.
void contract_ensures_emit():
	if (contract_count() <= contract_base): return;
	int start = codepos
	int capture = inline_exclude_begin()
	int n = table_pos
	int s = stack_pos
	push_slot()
	int declared = load_int(table + current_function_symbol + 6)
	int bind = 0
	for i in range(contract_base, contract_count()):
		if (contract_clauses[i].uses_result): bind = 1
	if (bind):
		# A local's record holds the stack depth below its storage
		# (grammar/variable_declaration.w)
		int home = stack_pos - 1
		if (contract_returns_aggregate(declared)):
			home = stack_pos
			mov_eax_esp_plus((stack_pos + number_of_args) << word_size_log2)
			emit_typed_local_storage(declared, 1)
		int saved_indirection = pointer_indirection
		pointer_indirection = 0
		inline_depth = inline_depth + 1
		sym_declare(c"result", declared, 'L', home, 1)
		inline_depth = inline_depth - 1
		pointer_indirection = saved_indirection
	int outer_from = sym_hide_from
	int outer_to = sym_hide_to
	sym_hide_from = contract_scope
	sym_hide_to = n
	for i in range(contract_base, contract_count()): contract_check(i)
	sym_hide_from = outer_from
	sym_hide_to = outer_to
	table_pos = n
	if (stack_pos > s + 1): drop_slots(stack_pos - s - 1)
	pop_eax_slot()
	inline_exclude_end(capture, start)


# One clause, with its keyword current: skip its tokens, record the
# span, and compile it now ('requires') or keep it for the exits
# ('ensures'). The clause runs to the end of its line; lines indented
# deeper than it continue it, and in a brace body a ';' or the closing
# '}' outside any bracket ends it.
void contract_clause_parse(int kind):
	int ensures = kind == 2
	char* word = contract_word(ensures)
	int at_line = diag_token_line
	int at_column = diag_token_column
	int tab = tab_level
	int keyword_offset = token_start_offset
	get_token()
	if (token_newline || (token[0] == 0) || peek(c";") || peek(c"}")):
		contract_error_at(at_line, at_column)
		error3(c"'", word, c"' clause needs an expression")
	contract_clause rec
	rec.ensures = ensures
	rec.offset = token_start_offset
	rec.line = diag_token_line - 1
	rec.column = diag_token_column - 1
	rec.tab = tab
	rec.at_line = at_line
	rec.at_column = at_column
	rec.uses_result = 0
	rec.text = 0
	# The tokens joined by blanks stand in for the text when the source
	# bytes are not at hand (a pipe)
	char* joined = strclone(c"")
	int depth = 0
	int after_dot = 0
	int last_end = byte_offset - 1
	int first = 1
	while (token[0] != 0):
		if ((first == 0) && token_newline && (tab_level <= tab)): break
		if ((depth == 0) && (peek(c";") || peek(c"}"))): break
		if (token[1] == 0):
			if ((token[0] == '(') || (token[0] == '[') || (token[0] == '{')): depth = depth + 1
			if ((token[0] == ')') || (token[0] == ']') || (token[0] == '}')): depth = depth - 1
		if ((after_dot == 0) && peek(c"result")): rec.uses_result = 1
		after_dot = peek(c".")
		char* longer = strjoin(joined, token)
		free(joined)
		joined = strjoin(longer, c" ")
		free(longer)
		last_end = byte_offset - 1
		first = 0
		get_token()
	rec.end = -1
	if (token[0] != 0): rec.end = token_start_offset
	int next_line = diag_token_line
	int next_column = diag_token_column
	if (strlen(joined) > 0): joined[strlen(joined) - 1] = 0
	rec.text = contract_text(rec.offset, last_end, joined)
	free(joined)
	# In a brace body the ';' that ends the clause goes with it
	int noted_end = last_end
	if (peek(c";")): noted_end = byte_offset - 1
	inline_note_clauses(keyword_offset, noted_end)
	# What 'result' names. An inlined body's clauses were checked when
	# its definition compiled; only the binding is decided again.
	int declared = load_int(table + current_function_symbol + 6)
	int returns_nothing = type_unqualified(declared) == 0
	if (rec.uses_result):
		int existing = sym_probe(c"result")
		if (ensures == 0):
			if ((existing < 0) && (inline_depth == 0)):
				contract_error_at(at_line, at_column)
				error(c"'result' is not available in a 'requires' clause: it names the value an 'ensures' clause checks")
			rec.uses_result = 0
		else if (inline_depth == 0):
			if ((existing >= 0) && (table[existing + 1] == 'A')):
				contract_error_at(at_line, at_column)
				error3(c"'result' in an 'ensures' clause is ambiguous: function '", contract_function_name(), c"' has a parameter named 'result'")
			if (returns_nothing):
				if (existing < 0):
					contract_error_at(at_line, at_column)
					error3(c"function '", contract_function_name(), c"' returns nothing: 'result' is not available in its 'ensures' clause")
				rec.uses_result = 0
		else if (returns_nothing): rec.uses_result = 0
	contract_note(ensures, rec.text)
	if (contracts_mode == 0):
		free(rec.text)
		accept(c";")
		return;
	if (cast(int, contract_clauses) == 0): contract_clauses = new list[contract_clause]
	contract_clauses.push(rec)
	if (ensures == 0):
		# The check's code belongs to the clause's line: a trap's frame
		# names it (code_generator/dwarf.w)
		be_notes_reset()
		debug_line_note_at(at_line, stack_pos)
		contract_check(contract_clauses.length - 1)
		free(contract_clauses[contract_clauses.length - 1].text)
		contract_clauses.pop()
		diag_token_line = next_line
		diag_token_column = next_column
	accept(c";")


# The next clause of a body whose lines are indented body_tab deep (-1:
# a brace body, any line), or 0.
int contract_clause_next(int body_tab):
	if ((token[0] != 'r') && (token[0] != 'e')): return 0
	if ((body_tab >= 0) && (tab_level < body_tab)): return 0
	# A body emitted in place of a call: its definition decided
	if (inline_depth != 0):
		if (token_start_offset >= inline_body_clause_end()): return 0
		if (strcmp(token, c"ensures") == 0): return 2
		return 1
	int kind = contract_clause_ahead()
	if (kind && (token_newline == 0)): error3(c"'", contract_word(kind == 2), c"' clause needs a line of its own at the head of an indented or braced function body")
	return kind


# The block that is a function's body has just opened and its first
# token is current. body_tab is the indentation of its lines, -1 for a
# brace body, -2 for a body on the signature's own line, which cannot
# hold a clause. Reads the clause lines at the head; returns 1 when
# contract_body_end must follow at the block's close.
int contract_body_begin(int body_tab):
	int kind = contract_clause_next(-1)
	contract_head_end = -1
	if (contracts_mode == 0):
		while (kind):
			contract_clause_parse(kind)
			kind = contract_clause_next(body_tab)
			contract_head_end = token_start_offset
		return 0
	if (cast(int, contract_frames) == 0): contract_frames = new list[int]
	contract_frames.push(contract_base)
	contract_frames.push(contract_scope)
	contract_frames.push(cast(int, contract_function))
	contract_base = contract_count()
	contract_scope = table_pos
	if (inline_depth != 0): contract_function = inline_body_name()
	else: contract_function = strclone(last_global_declaration)
	while (kind):
		contract_clause_parse(kind)
		kind = contract_clause_next(body_tab)
		contract_head_end = token_start_offset
	return 1


# The body's block is closing, after its fall-through 'ensures' checks:
# drop its clauses and return to the enclosing body's.
void contract_body_end():
	while (contract_count() > contract_base):
		free(contract_clauses[contract_clauses.length - 1].text)
		contract_clauses.pop()
	if (inline_depth == 0): free(contract_function)
	contract_function = cast(char*, contract_frames.pop())
	contract_scope = contract_frames.pop()
	contract_base = contract_frames.pop()


# A statement begins with a free 'requires' or 'ensures': a clause
# where none may stand. Returns 0 otherwise, the lexer untouched.
int contract_clause_misplaced():
	int kind = contract_clause_ahead()
	if (kind == 0): return 0
	if (target_isa == 3): error(c"contract clauses are not allowed on a GPU kernel")
	if (in_generator_body): error(c"contract clauses are not allowed on a generator function")
	error3(c"'", contract_word(kind == 2), c"' clause must come before the first statement of the function body")
	return 1


# A declaration begins with a free 'requires' or 'ensures': the line
# after an extern declaration or a prototype, which have no body to
# open.
void contract_clause_stray():
	if (contract_clause_ahead() == 0): return;
	error(c"contract clauses belong at the head of a function body: an extern declaration or a prototype cannot carry them")


# An 'asm <isa>:' block where none may stand (grammar/asm_function.w):
# when it directly follows the clauses at the head of a body, the
# clauses are what is out of place.
void contract_clause_before_asm():
	if (token_start_offset != contract_head_end): return;
	error3(c"contract clauses are not allowed on asm function '", last_global_declaration, c"'")


# The portable body of a function with asm blocks is about to be
# compiled or skipped (grammar/asm_function.w), its first token current.
void contract_clause_asm(char* name):
	if (contract_clause_ahead() == 0): return;
	error3(c"contract clauses are not allowed on asm function '", name, c"'")
