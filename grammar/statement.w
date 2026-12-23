/*
 * statement:
 *     { statement-list-opt }
 *     : statement-list-tab-scoped
 *     type-name identifier ;
 *     type-name identifier = expression;
 *     if expression statement                (parentheses optional)
 *     if expression statement else statement (parentheses optional)
 *     if expression statement elif expression statement ...
 *                                            ('elif' is sugar for 'else if')
 *     while expression statement             (parentheses optional)
 *     for type-name identifier in range args statement
 *     switch expression : case-clauses       (parentheses optional)
 *     match expression : case-clauses        (grammar/sum_type.w)
 *     break ;
 *     continue ;
 *     goto identifier ;                      (grammar/goto_statement.w)
 *     identifier :                           (label)
 *     return ;
 *     return expression ;
 *     debugger ;
 *     pass ;
 *     expression ;
 */
int ast_statement_simple(int* jumps);
int ast_statement_value(int* jumps);
int ast_statement_expression(int prefix_only);
void statement();
void ivopt_step(int offset);   /* compiler/ivopt.w (unit O7) */
void ast_if_statement_tail();
int ast_statement_block();
int asm_block_misplaced();   /* grammar/asm_function.w */
int inline_asm_statement();   /* grammar/inline_asm_stmt.w */
int match_statement();   /* grammar/sum_type.w */


# Table offset of the function whose body is being parsed; return
# statements check their expression against its declared return type.
int current_function_symbol


# For compiler/lint.w, which is compiled before this file.
int lint_current_function():
	return current_function_symbol


# Whether the expression statement being checked held an assignment
# (grammar/expression.w and code_generator/expression_ast.w set the flag
# where they emit one; the statement resets it before its expression).
int lint_statement_assigns():
	return expression_is_assignment

# Set once the first 'debugger' statement is parsed, anywhere in the
# compiled program (reachable or not) -- a static proxy for "this program
# can pause itself without --break_start". Read by debugger/wdbg.w.
int saw_debugger_statement

# 1 while compiling a generator body (grammar/generator_decl.w): yield
# is only legal then, and return must not carry a value.
int in_generator_body
void emit_generator_yield_call(); /* defined in generator_decl */
void emit_generator_finish_call(); /* defined in generator_decl */
int launch_statement(); /* defined in kernel_decl */
int gpu_for_statement(); /* defined in gpu_for */
void inline_return(); /* grammar/inline_call.w (unit A5) */
# Contract clauses (grammar/contract.w, K1): 1 when the next block a
# statement() opens is a function's body, whose head may hold clauses
int contract_body_pending
int contract_body_begin(int body_tab);
void contract_body_end();
void contract_ensures_emit();
int contract_clause_misplaced();


void copy_struct_return_value(int declared_type):
	mov_ebx_esp_plus((stack_pos + number_of_args) << word_size_log2)
	struct_copy_eax_to_ebx(declared_type)

# Postfix '?' error propagation (docs/error_results.txt). The operand
# must be a wresult[T]* — a pointer to an instantiated generic struct
# whose type-table name starts with 'wresult$' (grammar/generic.w's
# mangling; '$' cannot appear in a source identifier, so user structs
# can never alias the prefix).

# Struct type index behind a wresult[T]* expression type, or -1 when
# the type is not a pointer to a wresult instantiation.
int result_propagate_struct(int type):
	int operand = type_unqualified(type)
	if (operand < 0): return -1
	if (type_get_pointer_level(operand) != 1): return -1
	int base = type_lookup_previous_pointer(operand)
	if (base < 0): return -1
	if (type_num_args(base) <= 0): return -1
	if (starts_with(type_get_name(base), c"wresult$") == 0): return -1
	return base


# 'expr?' with the operand's lvalue/value in eax. Ok results evaluate
# to the address of the payload field ('value'), typed as the payload
# (the usual lvalue convention, so later postfix ops chain). Error
# results make the enclosing function return the operand pointer as its
# own wresult[U]* result: 'ok'/'code' sit at the same offsets in every
# instantiation and an error's payload is never read, so the
# reinterpretation is layout-safe.
int result_propagate_suffix(int type):
	if (target_isa == 3): error(c"'?' is not supported in gpu code")
	inline_hazard_count = inline_hazard_count + 1   # a function exit of its own (unit A5)
	if (in_generator_body): error(c"'?' is not supported in generator bodies")
	if (current_function_symbol < 0): error(c"'?' outside of a function")
	type = promote(type)
	int base = result_propagate_struct(type)
	if (base < 0): error_type(c"'?' requires a wresult[...]* operand, got '", type, c"'")
	int declared_type = load_int(table + current_function_symbol + 6)
	if (result_propagate_struct(declared_type) < 0):
		error_type(c"'?' requires the enclosing function to return a wresult[...]*, got '", declared_type, c"'")
	int payload_type = type_get_field_type(base, c"value")
	if (payload_type < 0): error(c"'?' operand struct has no 'value' field")
	# eax holds the wresult pointer; keep it while testing the ok flag
	push_slot()
	promote_eax() /* load r.ok: an int at field offset 0 */
	int h_ok = be_ctrl_block()
	be_br_nonzero(h_ok)
	# Error path: '?' is a function exit like any 'return'. Enclosing
	# for-in loops over generators free their suspended generator first
	# (the operand pointer is reloaded from the stack afterwards), then
	# the operand returns as the function's own result, unwinding block
	# locals and expression temporaries exactly like the 'return'
	# statement does (stack_pos already counts the slot pushed above).
	# Deferred statements run with the result pointer saved around them.
	for_cleanup_emit_all()
	mov_eax_esp_plus(0)
	defer_emit_returning()
	contract_ensures_emit()
	be_return(stack_pos)
	be_ctrl_end(h_ok)
	# Ok path: eax = address of the payload field
	pop_eax_slot()
	int value_offset = type_get_field_offset(base, c"value")
	if (value_offset > 0): add_eax_int32(value_offset)
	return payload_type


# 'if' has been consumed; parse the condition, the branch body and any
# 'elif'/'else' continuation at the same indent level. 'elif cond:' is
# pure sugar for 'else if cond:' (issue #360): each elif recurses here,
# so the chain compiles exactly like the spelled-out nesting.
void if_statement_tail():
	if (ast_expressions_mode >= 2):
		ast_if_statement_tail()
		return
	int if_tab_level = tab_level
	int outer_condition = condition_context
	condition_context = 1
	int p1 = be_ctrl_block() /* ends after the whole if/elif/else */
	int p2 = be_ctrl_block() /* ends at the elif/else branch */
	statement_guard(p2, outer_condition, 0)
	enclosing_tab_level = if_tab_level
	statement()
	# Whether the whole if/elif/else cannot complete normally: every arm
	# terminates and an else arm exists (grammar/type_check.w)
	int arms_terminate = flow_terminates
	int has_else = 0
	be_br(p1)
	be_ctrl_end(p2)
	# An 'elif'/'else' only binds to an 'if' at the same indent level
	if (peek(c"elif") && (tab_level == if_tab_level)):
		profile_coverage_branch_head()
		get_token()
		# The recursion mirrors the statement() recursion a spelled-out
		# 'else if' chain makes, so the nesting guard bounds elif chains
		# the same way (see the comment in statement() below)
		stmt_nesting_depth = stmt_nesting_depth + 1
		if (stmt_nesting_depth > 200): error(c"statement nesting too deep")
		if_statement_tail()
		stmt_nesting_depth = stmt_nesting_depth - 1
		has_else = 1
		arms_terminate = arms_terminate && flow_terminates
	else if (peek(c"else")):
		if (tab_level == if_tab_level):
			get_token()
			enclosing_tab_level = if_tab_level
			statement()
			has_else = 1
			arms_terminate = arms_terminate && flow_terminates
	be_ctrl_end(p1)
	flow_terminates = has_else && arms_terminate


# A 'return' value about to draw a type-mismatch warning: point the
# --json record's related note at the enclosing function's declaration
# (C3.2). Only when the warning is certain to follow, so the note can
# never attach to some later diagnostic instead.
void return_mismatch_note(int declared_type, int return_type):
	if ((diag_json == 0) || (current_function_symbol < 0)): return
	if (types_compatible_with_expression(declared_type, return_type)): return
	char* name = sym_record_name(current_function_symbol)
	if (name == 0): return
	sym_note_related(current_function_symbol, c"function '", name, c"' is declared here")


void return_statement_tail(int return_line_number, int return_diag_line, int return_diag_column):
	# Each 'gpu for' iteration is one GPU thread: there is no host
	# frame to return from inside the outlined body.
	if (in_gpu_for_body): error(c"'return' is not supported in 'gpu for'")
	# A newline (or end of file) after 'return' means no return value.
	if ((peek(c";") == 0) & (token_newline == 0) & (token[0] != 0)):
		if (in_generator_body): error(c"generators cannot return a value; use yield")
		int return_type = expression()
		return_type = promote(return_type)
		int declared_type = load_int(table + current_function_symbol + 6)
		return_mismatch_note(declared_type, return_type)
		if (type_is_safe_slice(declared_type) || ((type_num_args(declared_type) > 0) && (type_num_args(return_type) > 0))):
			if (types_compatible_with_expression(declared_type, return_type) == 0):
				warn_type_mismatch(c"return", declared_type, return_type)
			copy_struct_return_value(declared_type)
		else:
			check_void_return(declared_type, return_type, return_line_number, return_diag_line, return_diag_column)
			coerce_checked(declared_type, return_type, c"return")
	expect_or_newline(c";")
	# A body emitted in place of a call (unit A5, grammar/inline_call.w)
	# leaves the value in eax and jumps to its end: the caller's
	# deferred statements and generator cleanups are not its to run
	if (inline_depth > 0):
		contract_ensures_emit()
		inline_return()
	elif (in_generator_body):
		# Free the suspended generators of enclosing for-in loops
		# (eax is dead: generators return bare), then finish:
		# __w_gen_return switches back to the consumer permanently,
		# so no ret / stack unwinding is needed
		for_cleanup_emit_all()
		emit_generator_finish_call()
	else:
		# Enclosing for-in loops over generators free their suspended
		# generator first — 'return' bypasses the loop exit edges that
		# normally do it — then deferred statements run before the
		# frame unwinds, both with the already-evaluated return value
		# saved around them
		for_cleanup_emit_returning()
		defer_emit_returning()
		contract_ensures_emit()
		be_return(stack_pos)


void yield_statement_tail():
	if (in_generator_body == 0): error(c"'yield' outside of a generator body")
	inline_hazard_count = inline_hazard_count + 1
	int yield_type = expression()
	yield_type = promote(yield_type)
	int declared_yield_type = load_int(table + current_function_symbol + 6)
	coerce_checked(declared_yield_type, yield_type, c"yield")
	expect_or_newline(c";")
	emit_generator_yield_call()


# A compact inferred declaration uses ':=' where a goto label uses ':'.
# Look ahead only in coverage mode, restoring the tokenizer exactly as the
# label parser does, so both forms get the correct executable-line set.
int coverage_statement_is_label():
	if ((nextc != ':') || (is_ident_start_byte(token[0]) == 0)): return 0
	char* saved = generic_reparse_save()
	get_token()
	int is_label = peek(c":")
	getchar_seek(file, load_ptr(saved + 7 * __word_size__))
	generic_reparse_restore(saved)
	return is_label


void statement_impl():
	int retained = retained_enter(retained_statement, filename, token_start_offset, diag_token_line, diag_token_column, token)
	ast_body_statement_begin(retained)
	# Recursion-depth guard (compiler/tokenizer.w): every nested block body
	# ('{...}', a tab-scoped ':' block, or an if/while/for/switch body)
	# recurses back through this same function, so wrapping its one entry
	# and (at the bottom) its one fall-through exit is the single choke
	# point that catches every deeply nested statement before the real
	# call stack overflows -- no per-caller instrumentation needed.
	#
	# The limit is far below expr_nesting_depth's. It has to clear the
	# tree's deepest legitimate 'else if' dispatch chain -- lib/lib.w's
	# errno-to-string table, 132 branches, each recursing statement()
	# through the 'else' arm exactly like true block nesting does -- and
	# 200 clears that real chain with margin. It stays far short of the
	# real call-stack limit (measured empirically at 40000-60000 nested
	# parens; statement()'s bigger frame lowers its own native ceiling,
	# but nowhere near 200). Historical note: when this guard was added,
	# code_generator/x86.w's ctrl_kind_stack/ctrl_val_stack were fixed
	# int[256] arrays (every open if/while/for/switch region holds 1-3 of
	# its slots until closed), which separately bounded 'else if' chains
	# at 256 branches and for-nests at 86 levels with a bounds-trap; the
	# stacks now grow dynamically (ctrl_stack_reserve), so this guard is
	# the only nesting bound. A genuinely nested if/while/for level costs
	# 2 units here, not 1 (the statement and its ':' block each recurse
	# statement()), so 200 permits ~99 truly nested levels alongside 200
	# chain branches; deep_nesting_test (generated by
	# tools/gen_nesting_fixtures.w) pins the deep shapes.
	stmt_nesting_depth = stmt_nesting_depth + 1
	if (stmt_nesting_depth > 200): error(c"statement nesting too deep")
	# A loop statement's keyword offset keys its pre-scan record
	# (grammar/while_statement.w, loop_enter)
	loop_stmt_offset = token_start_offset
	# O7 (compiler/ivopt.w): a whole-line induction step is followed by
	# the pointer increments of the loop it steps
	int ivopt_offset = token_start_offset
	# Set by the return/break/continue/goto arms below; published through
	# lint_last_stmt_jumps at the bottom (compiler/lint.w, unreachable)
	int jumps = 0
	# Whether this statement cannot complete normally; published through
	# flow_terminates at the bottom (grammar/type_check.w)
	int terminates = 0
	# An expression statement starting with a call to exit(), error()
	# or another noreturn function never completes (grammar/type_check.w)
	int starts_noreturn = flow_statement_starts_noreturn()

	# DWARF line info: the code emitted next belongs to this source line.
	# The line table and wdbg breakpoints address the statement's first
	# byte, so no emission-time fold may reach back across it. The
	# terminator note looks only forward and survives: a statement start
	# is no jump target, so the code after a 'jmp' or 'ret' stays
	# unreachable until a label or region end (O1).
	int term_end = term_note_end
	be_notes_reset()
	term_note_end = term_end
	debug_line_note(stack_pos)
	if (coverage_generate_mode && (peek(c":") == 0) && (peek(c"{") == 0) && (peek(c"}") == 0)):
		if (coverage_statement_is_label() == 0): profile_coverage_statement()

	# { statement-list-opt }
	if (ast_statement_block()): terminates = flow_terminates
	else if (accept(c"{")) {
		int n = table_pos
		int s = stack_pos
		dwarf_block_begin()
		int is_function_body = defer_function_body_pending
		defer_function_body_pending = 0
		# K1: the clause lines at the head of a function's body
		int contract_body = contract_body_pending
		contract_body_pending = 0
		if (contract_body): contract_body = contract_body_begin(-1)
		int brace_after_jump = 0
		while (accept(c"}") == 0):
			lint_unreachable_check(brace_after_jump)
			if ((nextc == ':') && is_ident_start_byte(token[0])): terminates = 0
			statement()
			brace_after_jump = lint_last_stmt_jumps
			if (flow_terminates): terminates = 1
		# The function body block closing is the fall-through exit: run
		# the deferred statements (LIFO) while the body's locals are
		# still in scope
		if (is_function_body): defer_emit_all()
		if (contract_body):
			if (terminates == 0): contract_ensures_emit()
			contract_body_end()
		lint_scope_exit(n)
		dwarf_block_end()
		table_pos = n
		pop_to(s)
	}

	# : statement-list-tab-scoped
	else if (peek(c":")):
		int block_tab_level = enclosing_tab_level
		get_token()
		int n = table_pos
		int s = stack_pos
		dwarf_block_begin()
		int start_tab_level = tab_level
		print_int_v1(c"starting stack_pos: ", stack_pos)
		int is_function_body = defer_function_body_pending
		defer_function_body_pending = 0
		int contract_body = contract_body_pending
		contract_body_pending = 0
		int same_line = 0
		if (token_newline == 0):
			# Same-line body: exactly one statement, e.g. "if (x): return"
			same_line = 1
			if (contract_body): contract_body = contract_body_begin(-2)
			if (token[0] != 0):
				statement()
				terminates = flow_terminates
		# K1: the clause lines at the head of a function's body
		else if (contract_body):
			if (start_tab_level > block_tab_level): contract_body = contract_body_begin(start_tab_level)
			else: contract_body = 0
		if (same_line == 0):
			# An un-indented next line means the block is empty (like 'pass')
			if (start_tab_level > block_tab_level):
				int after_jump = 0
				while (start_tab_level <= tab_level):
					lint_unreachable_check(after_jump)
					# a 'name:' goto label makes what follows reachable
					if ((nextc == ':') && is_ident_start_byte(token[0])): terminates = 0
					statement()
					after_jump = lint_last_stmt_jumps
					if (flow_terminates): terminates = 1
		# The function body block closing is the fall-through exit: run
		# the deferred statements (LIFO) while the body's locals are
		# still in scope
		if (is_function_body): defer_emit_all()
		if (contract_body):
			if (terminates == 0): contract_ensures_emit()
			contract_body_end()
		lint_scope_exit(n)
		dwarf_block_end()
		table_pos = n
		print_int_v1(c"ending stack_pos: ", stack_pos)
		pop_to(s)

	# An explicit raw-operation boundary. Keep it contextual like a label;
	# an existing symbol named unsafe retains its ordinary meaning.
	else if (peek(c"unsafe") && (nextc == ':') && (sym_lookup(c"unsafe") < 0)):
		script_profile_reject(c"script profile: unsafe blocks are not allowed")
		if (retained >= 0): retained_record_at(retained).name = retained_intern(c"unsafe block")
		enclosing_tab_level = tab_level
		get_token()
		statement()
		terminates = flow_terminates

	# asm_native: -- a native inline assembly statement. Checked here,
	# before the expression-statement rules read 'asm_native' as an
	# identifier and before labeled_statement treats it as a goto label
	# (grammar/inline_asm_stmt.w).
	else if (inline_asm_statement()): inline_hazard_count = inline_hazard_count + 1

	# A free 'requires' or 'ensures' past the head of the function body
	# (grammar/contract.w): an error, never an expression statement
	else if (((token[0] == 'r') || (token[0] == 'e')) && contract_clause_misplaced()) { }

	# type-name identifier
	else if (variable_declaration() >= 0): expect_or_newline(c";")

	# if expression statement [elif/else ...] (parentheses optional)
	else if (accept(c"if")):
		if_statement_tail()
		terminates = flow_terminates

	else if (while_statement()): terminates = flow_terminates
	else if (gpu_for_statement()): inline_hazard_count = inline_hazard_count + 1
	else if (for_statement()) { }
	else if (switch_statement()): terminates = flow_terminates
	else if (match_statement()): terminates = flow_terminates
	else if (ast_statement_simple(&jumps)) { }
	else if (ast_statement_value(&jumps)) { }

	# 'break' targets the innermost breakable construct: a switch when
	# break_in_switch is set (grammar/while_statement.w), a loop otherwise
	else if (accept(c"break")):
		jumps = 1
		expect_or_newline(c";")
		if ((loop_depth == 0) && (switch_depth == 0)): error(c"'break' outside of a loop or switch")
		if (break_in_switch): flow_switch_break = 1
		else: flow_loop_break = 1
		if (break_in_switch):
			# Unwind block locals pushed since the switch started
			if (stack_pos > switch_stack_pos): be_pop(stack_pos - switch_stack_pos)
			be_br(switch_break_chain)
		else:
			# Unwind block locals pushed since the loop started
			if (stack_pos > loop_stack_pos): be_pop(stack_pos - loop_stack_pos)
			be_br(loop_break_chain)

	else if (goto_statement()):
		jumps = 1
		inline_hazard_count = inline_hazard_count + 1

	else if (accept(c"continue")):
		jumps = 1
		expect_or_newline(c";")
		if (loop_depth == 0): error(c"'continue' outside of a loop")
		if (stack_pos > loop_stack_pos): be_pop(stack_pos - loop_stack_pos)
		be_br(loop_continue_chain)

	else if (peek(c"return")):
		int return_line_number = line_number
		int return_diag_line = diag_token_line
		int return_diag_column = diag_token_column
		get_token()
		jumps = 1
		flow_saw_return = 1
		return_statement_tail(return_line_number, return_diag_line, return_diag_column)

	# yield expression: store the value into the generator object and
	# switch back to the consumer until the next gen_next
	else if (accept(c"yield")): yield_statement_tail()

	else if (peek(c"debugger")):
		# int3 is not a fault the engine's window recovers (scripting.md §5.2)
		script_profile_reject(c"script profile: debugger statements are not allowed")
		get_token()
		# wdbg reads this to know whether the program can pause itself
		# without --break_start (see wdbg_main in debugger/wdbg.w).
		saw_debugger_statement = 1
		int3()
		expect_or_newline(c";")

	# Explicit no-op, for spelling out an intentionally empty block
	else if (accept(c"pass")): expect_or_newline(c";")

	# '++x' / '--x' — prefix increment/decrement statement
	# (grammar/increment.w, docs/projects/increment_decrement.md)
	else if (ast_statement_expression(1)): terminates = starts_noreturn
	else if (increment_prefix_statement()): expect_or_newline(c";")

	# defer <simple-statement>: record the span; it re-parses and runs
	# at every function exit, LIFO (grammar/defer.w)
	else if (accept(c"defer")):
		if (target_isa == 3): error(c"'defer' is not supported in gpu code")
		if (in_generator_body): error(c"'defer' is not supported in generator bodies")
		inline_hazard_count = inline_hazard_count + 1
		defer_register()

	else if (raw_asm_literal()):
		inline_hazard_count = inline_hazard_count + 1
		expect_or_newline(c";")
	else if (asm_block_misplaced()) { }

	# launch kernel[grid, block](args...) (grammar/kernel_decl.w)
	else if (launch_statement()):
		inline_hazard_count = inline_hazard_count + 1
		expect_or_newline(c";")

	# name := expression (type-inferred local declaration)
	else if (inferred_declaration()): expect_or_newline(c";")

	# name: -- a goto target (grammar/goto_statement.w)
	else if (labeled_statement()): inline_hazard_count = inline_hazard_count + 1
	else if (ast_statement_expression(0)): terminates = starts_noreturn

	else:
		# Postfix 'x++'/'x--' are only recognized at true statement
		# position: expression() consumes this flag on entry, so nested
		# expression parses never see it (grammar/increment.w)
		increment_statement_context = 1
		int discard_start = codepos
		expression_is_assignment = 0
		int discard_line = diag_token_line
		int discard_column = diag_token_column
		expression()
		lint_unused_result_check(discard_start, discard_line, discard_column)
		terminates = starts_noreturn
		expect_or_newline(c";")

	# Matches the increment at the top: every path through the if/else-if
	# chain above falls through to here (none of them return early), so
	# this single decrement is reached on every normal exit.
	stmt_nesting_depth = stmt_nesting_depth - 1
	if (ivopt_live): ivopt_step(ivopt_offset)
	lint_unused_result_report()
	lint_last_stmt_jumps = jumps
	flow_terminates = terminates || jumps
	ast_body_statement_end(retained)
	retained_leave(retained, token_start_offset)


void statement():
	# The statement's own indentation bounds cross-line call tails
	# (compiler/tokenizer.w, newline_starts_statement); restored after,
	# so an inline expansion's statements leave the caller's intact.
	int outer_line_tab = statement_line_tab
	statement_line_tab = tab_level + 1
	analysis_run(cast(int, statement_impl), 0)
	statement_line_tab = outer_line_tab
