import compiler.diagnostics
import compiler.retained_ast
import lib.env
import lib.termios

# tokenizer
int nextc
char* token
int token_size
int token_newline
int tab_level

# One more than the tab_level of the line the innermost statement being
# parsed starts on (grammar/statement.w sets it around each statement);
# 0 outside any statement. A '(' that opens its line at or left of that
# indentation starts the next statement instead of continuing the
# previous line's expression as a call (newline_starts_statement).
int statement_line_tab
int line_number
int column_number
int bounds_mode
# --div-check=on|off (K3, docs/projects/division_check.md): 1 when integer
# '/' and '%' check their divisor (code_generator/x86.w, div_guard)
int div_check_mode
# --contracts=on|off (K1, docs/projects/contracts.md): 1 when 'requires'
# and 'ensures' clauses are compiled into checks (grammar/contract.w);
# 0 skips their tokens like a comment's
int contracts_mode
# 'w symbols --json': the symbol record being printed (contract_notes_json)
int contract_note_symbol
# --stats: clause checks compiled ('ensures' counts once per exit)
int contract_checks_emitted
# --overflow=wrap|trap (K2, docs/projects/overflow_trap.md): 1 under trap,
# when signed '+ - *', a narrowing store, a shift count and INT_MIN / -1
# stop the program instead of wrapping. overflow_wrap_fn is 1 while the
# code being compiled belongs to a function marked '@wrapping' or
# '# overflow: wrap' (the comment directly after its header's ':'), which
# keeps wrapping; overflow_def_serial is the token serial of that ':',
# so the comment skip below can tell a definition-line mark from any
# other comment.
int overflow_mode
int overflow_wrap_fn
int overflow_def_serial
# '@wrapping' was parsed for the function definition that follows
# (grammar/object_attributes.w); function_definition takes it.
int attribute_wrapping

# Namespaces (compiler/namespace.w, docs/projects/namespaces.md): the
# number of declared namespaces (0 in every program without one, which
# keeps the tokenizer's qualified-name merge off), and whether unqualified
# symbol and type lookups currently search namespaces (inside a
# 'namespace' block or under 'using'). ns_token_absorb_hook is
# compiler/namespace.w's ns_token_absorb, installed with the first
# namespace (programs that import the tokenizer alone never set it).
int ns_count
int ns_lookup_active
int ns_token_absorb_hook
type __ns_token_absorb_callback = fn(int) -> void

# Byte position in the current file: the number of characters read from
# the file descriptor so far, reset per file like line_number (see
# compile_attempt / compile_save). Because of the one-character lookahead
# in nextc, the offset of nextc itself is byte_offset - 1.
int byte_offset

# Byte offset of the first character of the current token, recorded by
# get_token() after skipping whitespace and comments. Generic
# definitions (grammar/generic.w) use it to re-parse a recorded source
# span later with type parameters bound.
int token_start_offset

# Number of get_token() calls so far. 'w check --lint' (compiler/lint.w)
# diffs it around a subexpression to tell whether that subexpression was
# a single token.
int token_serial

# --strict: count warnings during compilation; link_impl() fails the build
# when any fired. The count is advisory outside strict mode.
int strict_mode
int warning_count
# Recoverable type errors are collected, but never produce an executable.
int type_error_count

# 'w defhash' recording: while defhash_mode is set, the grammar rules that
# recognize a top-level definition (struct/union/enum/type-alias in their
# own grammar/*.w files, function/global in grammar/program.w) call
# defhash_note() (compiler/compiler.w) with the definition's name, kind
# and byte span; defhash_note itself checks this flag and is a no-op
# when it is unset, so those call sites are unconditional. Declared here,
# next to strict_mode/warning_count, only because this is where that
# kind of whole-compile mode flag already lives -- everything else
# defhash-specific (defhash_note, the recorded-definition arrays,
# defhash_dump) lives in compiler/compiler.w next to the analogous
# deps_mode machinery.
int defhash_mode

# Re-tokenizing an already-compiled byte span (defhash_span_hash in
# compiler/compiler.w) replays bytes the real compile already lexed
# without error, so any lexer warning it would fire (e.g. the
# space-indentation hint) was already reported once. defhash_rehash_mode
# tells warning() below to stay silent while the replay is in progress.
int defhash_rehash_mode

# Inlining of small leaf callees (compiler/inline_table.w,
# grammar/inline_call.w; docs/projects/codegen_gap_plan.md §2.4, unit
# A5). Whole-compile state declared here, next to the other mode flags,
# because the tokenizer, the symbol table, the backend and the grammar
# all read it and this is the first module every one of them imports:
# --no-inline and --inline (compiler/inline_table.w's inline_enabled
# decides, with --profile-use); the nesting depth of bodies being emitted in place (0 =
# an ordinary parse); whether sym_lookup reports its results to a body
# capture (inline_note_lookup); and the facts the capture takes deltas
# of -- call instructions emitted (code_generator/x86.w), loops opened
# (compiler/regalloc_scan.w's regalloc_loop_enter) and constructs a
# re-parse in place cannot reproduce (the grammar's hazard sites).
int inline_disabled
int inline_requested
int inline_depth
int inline_capture_active
int inline_real_calls
int inline_noreturn_calls
# Set around a call that never returns and is reached only on a trap
# path (the division check's __w_div_trap, K3): the loop-owned registers
# need neither their homes written before it nor a reload after it, so
# regalloc_call_spill / _reload (compiler/regalloc_scan.w) emit nothing.
int call_noreturn_cold
# The code position after the last overflow check's trap call (K2): the
# check's bytes are overflow_note_start..overflow_note_end and guard
# the operator that ends at overflow_note_start, so a fold that would
# have rewritten that operator can take the check back and emit it
# again (code_generator/x86.w, overflow_note_take).
int overflow_note_start
int overflow_note_end
int overflow_note_kind
int overflow_note_simple
# Set by the grammar for the alu_add, alu_sub, alu_imul, neg_eax or
# shift emitter it calls next: a signed integer operation (a shift: any)
# that is checked (grammar/binary_op.w, overflow_arm).
int overflow_armed
int inline_loop_count
int inline_hazard_count
# Sequences that write ecx/edx on x86 (code_generator/x86.w, the shift,
# division, limb and bit emitters): a body with one is no leaf for a
# loop that owns those registers (unit A9, inline_name_is_leaf).
int inline_clobber_count
# Parameters of a body being emitted in place that are bound to the
# integer constant their call site pushed (grammar/inline_call.w): how
# many are in scope, and the note sym_emit_value leaves on the 'lea' of
# one, which promote() (grammar/promote.w) turns into the immediate.
int inline_const_count
int inline_const_note_start
int inline_const_note_end
int inline_const_note_value
int inline_const_note_type

# Recursive-descent nesting guards (docs/projects/ai_tooling_next_steps.md,
# "No recursion-depth guard in the recursive-descent parser"): thousands
# of nested parens, calls, subscripts, ternaries or statement blocks
# recurse the parser's own call stack until it SIGSEGVs with no
# diagnostic at all -- confirmed by direct measurement (a paren or call
# chain crashes native between ~40000 and ~60000 levels deep; the
# smaller-frame ternary/unary/assignment cycles by ~2 million).
# expr_nesting_depth is incremented/checked/decremented at three sites
# that together cover every expression-grammar cycle: the entry of
# grammar/unary_expression.w's unary_expression() (the one function
# every operand-position recursion -- '(' grouping, call arguments,
# index subscripts, stacked unary operators, cast/constructor/literal
# arguments -- descends through per nesting level while its enclosing
# frames are still live), the ternary branch of
# grammar/conditional_expr.w (ternary chains recurse above the operand
# level, after each level's condition operand has returned), and the
# assignment branches of grammar/expression.w ('a = b = ...' chains
# recurse expression() directly the same way). stmt_nesting_depth wraps
# the whole body of grammar/statement.w's statement() (the single
# function every nested block/if/while/for/switch body recurses back
# through, so guarding it once there covers every statement-level
# recursion path without touching each caller).
# stmt_nesting_depth's limit is far smaller than expr_nesting_depth's,
# but still has to clear the tree's longest legitimate 'else if' dispatch
# chain (lib/lib.w's errno-to-string table, 132 branches deep -- each
# 'else if' recurses statement() once, same as true block nesting) --
# see grammar/statement.w for the exact number and its relationship to
# code_generator/x86.w's separate fixed-size int[256] ctrl_kind_stack/
# ctrl_val_stack (a pre-existing, lower bound on *true* nested if/while/
# for/switch specifically, already logged in
# docs/projects/ai_tooling_next_steps.md rather than fixed here).
# Reset to 0 at the start of every compile (compiler/compiler.w's
# compile_attempt) and every REPL entry (repl/core.w's
# repl_compile_entry) so a REPL error longjmp -- which unwinds past every
# pending decrement below -- can never leave a stale count from a failed
# entry poisoning the next one.
int expr_nesting_depth
int stmt_nesting_depth

# file reading
int file
char* filename

# used for keeping track of current position in token
# todo: rename this
int token_i


/*
Python-style source context under human-readable diagnostics (#377):
after the frozen '<message> in <file>:<line>' line, warning() below also
prints the offending source line and a caret aligned under the
diagnostic's column. The compiler never holds a whole source file in
memory -- the tokenizer streams bytes through lib/lib.w's buffered
per-fd getchar -- so the line is re-read from the current fd: seek to
the file start, count newlines up to diag_token_line, collect that line,
and seek back to the tokenizer's own position (byte_offset is the fd's
exact logical offset; every path that repositions the fd -- compile_
attempt, compile_save, the generic reparse -- re-derives both together).
The context block is skipped gracefully whenever the line cannot be
trusted or delivered: the diagnostic does not point at the tokenizer's
current line (diag_token_line was restored from a recorded span, or a
failed open's missing_file_reset zeroed it -- the named file's bytes
are not what the current fd would deliver), the fd cannot produce the
line (closed, read error, EOF before the line), or the line overflows
the collection buffer.
*/
const int diag_context_capacity = 512


char* diag_context_buffer


# Re-read line diag_token_line of the current file into
# diag_context_buffer (NUL-terminated, newline excluded). Returns its
# length in bytes, or -1 when the line cannot be delivered. Reads
# through getchar()/getchar_seek() directly, NOT getc(): a read failure
# here must skip the context, never recurse into error().
int diag_context_collect():
	if (file < 0): return (-1)
	int saved_position = byte_offset
	getchar_seek(file, 0)
	int scan_line = 1
	int c = getchar(file)
	while ((scan_line < diag_token_line) && (c >= 0)):
		if (c == 10): scan_line = scan_line + 1
		c = getchar(file)
	if (diag_context_buffer == 0): diag_context_buffer = cast(char*, malloc(diag_context_capacity + 1))
	int length = 0
	int failed = 0
	if (c < 0):
		# EOF (or a read error) before the line's first character
		failed = 1
	while ((failed == 0) && (c >= 0) && (c != 10)):
		if (length >= diag_context_capacity): failed = 1
		else:
			diag_context_buffer[length] = c
			length = length + 1
			c = getchar(file)
	getchar_seek(file, saved_position)
	if (failed): return (-1)
	diag_context_buffer[length] = 0
	return length


/*
Human-readable diagnostic layout (#377), modeled on rustc -- the
format gcc and clang converged on for the location line, plus rustc's
line-number gutter and whole-token underline, plus Python 3.10+'s
did-you-mean hints (compiler/diagnostics.w's suggester):

	error: Cannot find symbol: 'countr'
	  --> tests/foo.w:12:9
	   |
	12 |	return countr + 1
	   |	       ^^^^^^
	   = help: did you mean 'counter'?

The first line leads with the severity; the message text itself is
unchanged (fixtures pin it). The location line is 'file:line:col', a
form terminals and editors turn into a jump-to link; the line number is
the same one the old '<message> in <file>:<line>' header printed, and
the column is added only when the diagnostic points at the tokenizer's
current line (the same condition the source context below needs).
When stderr is a terminal the labels, gutter and underline are colored
the way rustc colors them; NO_COLOR disables that and FORCE_COLOR (or
CLICOLOR_FORCE) forces it for a pipe (see https://no-color.org).
*/
int diag_color_state


int diag_env_set(char* name):
	char* value = env_get(name)
	if (value == 0): return 0
	if (value[0] == 0): return 0
	if ((value[0] == '0') && (value[1] == 0)): return 0
	return 1


int diag_color():
	if (diag_color_state == 0):
		diag_color_state = 2
		if (diag_env_set(c"NO_COLOR")): diag_color_state = 2
		else if (diag_env_set(c"FORCE_COLOR") || diag_env_set(c"CLICOLOR_FORCE")):
			diag_color_state = 1
		else if (term_isatty(2)): diag_color_state = 1
	return diag_color_state == 1


void diag_out(char* s):
	print_error(str_from_cstr(s))


# ANSI SGR sequence 'ESC [ code m', only when color is on.
void diag_style(char* code):
	if (diag_color()):
		put_error(27)
		put_error('[')
		diag_out(code)
		put_error('m')


void diag_reset():
	diag_style(c"0")


# Bold red for errors, bold yellow for warnings; bold blue for the
# gutter and location arrow; bold cyan for help (rustc's palette).
void diag_severity_style(char* severity):
	if (severity[0] == 'e'): diag_style(c"1;31")
	else: diag_style(c"1;33")


int diag_digit_count(int n):
	int digits = 1
	while (n >= 10):
		n = n / 10
		digits = digits + 1
	return digits


void diag_spaces(int n):
	while (n > 0):
		put_error(' ')
		n = n - 1


# '<pad> |' -- an empty gutter row, or the start of the underline row
void diag_gutter(int width):
	diag_style(c"1;34")
	diag_spaces(width + 1)
	put_error('|')
	diag_reset()


# 1 when the diagnostic's column belongs to the tokenizer's current line,
# the only line the source context can be re-read for.
int diag_on_current_line():
	if (diag_token_line < 1): return 0
	if (diag_token_line != line_number + 1): return 0
	return diag_token_column >= 1


# Codepoints in s (UTF-8 continuation bytes do not count)
int diag_codepoints(char* s):
	int count = 0
	int i = 0
	while (s[i] != 0):
		if ((s[i] & 192) != 128): count = count + 1
		i = i + 1
	return count


# Source line and underline under the gutter. The underline pad
# advances one character per CODEPOINT (diag_token_column counts
# codepoints, not bytes -- #287), replaying the line's own tabs verbatim
# so terminal tab stops keep the underline under the token; every other
# codepoint pads as a single space (approximate for double-width glyphs,
# exact everywhere else). The underline spans the current token when the
# source at the column really spells it, and is a single caret
# otherwise (a repositioned diagnostic, a string token, end of file).
void diag_context_print(char* severity, int width):
	if (diag_on_current_line() == 0): return
	int length = diag_context_collect()
	if (length < 0): return
	diag_gutter(width)
	put_error(10)
	diag_style(c"1;34")
	diag_out(itoa(diag_token_line))
	diag_spaces(width - diag_digit_count(diag_token_line) + 1)
	put_error('|')
	diag_reset()
	put_error(' ')
	int i = 0
	while (i < length):
		put_error(diag_context_buffer[i] & 255)
		i = i + 1
	put_error(10)
	diag_gutter(width)
	put_error(' ')
	int column = 1
	i = 0
	while (column < diag_token_column):
		if (i < length):
			if (diag_context_buffer[i] == 9): put_error(9)
			else: put_error(' ')
			i = i + 1
			while ((i < length) && ((diag_context_buffer[i] & 192) == 128)): i = i + 1
		else: put_error(' ')
		column = column + 1
	int marks = 1
	if (token != 0):
		int j = 0
		while ((token[j] != 0) && (i + j < length) && (diag_context_buffer[i + j] == token[j])):
			j = j + 1
		if ((j > 0) && (token[j] == 0)): marks = diag_codepoints(token)
	diag_severity_style(severity)
	while (marks > 0):
		put_error('^')
		marks = marks - 1
	diag_reset()
	put_error(10)


void diag_human(char* severity, char* s):
	diag_append(s)
	char* message = diag_buffer
	int label_length = strlen(severity)
	if (starts_with(message, severity) && (message[label_length] == ':') && (message[label_length + 1] == ' ')):
		message = message + label_length + 2
	int line = line_number + 1
	int width = diag_digit_count(line)
	diag_severity_style(severity)
	diag_out(severity)
	diag_reset()
	diag_style(c"1")
	diag_out(c": ")
	diag_out(message)
	diag_reset()
	put_error(10)
	diag_spaces(width)
	diag_style(c"1;34")
	diag_out(c"--> ")
	diag_reset()
	diag_out(filename)
	put_error(':')
	diag_out(itoa(line))
	if (diag_on_current_line()):
		put_error(':')
		diag_out(itoa(diag_token_column))
	put_error(10)
	diag_context_print(severity, width)
	if (diag_help_text != 0):
		diag_style(c"1;34")
		diag_spaces(width + 1)
		put_error('=')
		diag_reset()
		diag_style(c"1")
		diag_out(c" help")
		diag_reset()
		diag_out(c": ")
		diag_out(diag_help_text)
		put_error(10)
	diag_clear()
	diag_clear_help()


int analysis_probe_depth
int analysis_probe_error_status


void warning(char* s):
	if (analysis_probe_depth):
		diag_clear()
		diag_clear_help()
		return
	if (defhash_rehash_mode):
		diag_clear()
		diag_clear_help()
		return
	warning_count = warning_count + 1
	if (diag_json):
		diag_append(s)
		diag_emit(c"warning", filename, diag_token_line, diag_token_column, token)
	else: diag_human(c"warning", s)


# REPL error recovery: when repl_recovery is nonzero, error() reports the
# problem and jumps back to the checkpoint in repl_jump_buffer instead of
# exiting the process. repl_error_jump holds the repl_longjmp stub as a
# function pointer: the seed compiler that bootstraps this file predates
# the stub, so its name cannot be referenced here directly.
int repl_recovery
int repl_jump_buffer
int repl_error_jump

type __repl_error_jump_callback = fn(int, int) -> void


type __analysis_probe_error_status_callback = fn() -> int


# The -o path while link_impl holds it open and not yet complete: an
# error after the open (the profile map, the image writers) removes it,
# so a failed compile never leaves an empty or truncated executable that
# a shell would happily run.
char* partial_output_path


void error(char* s):
	if (partial_output_path != 0):
		unlink(partial_output_path)
		partial_output_path = 0
	if (diag_json):
		diag_append(s)
		diag_emit(c"error", filename, diag_token_line, diag_token_column, token)
	else: diag_human(c"error", s)
	if (repl_recovery):
		diag_clear()
		__repl_error_jump_callback* jump = cast(__repl_error_jump_callback*, repl_error_jump)
		jump(repl_jump_buffer, 1)
	if (analysis_probe_error_status): exit((cast(__analysis_probe_error_status_callback*, analysis_probe_error_status))())
	exit(1)


# These checks leave parser state valid, so report all of them in one
# pass. Interactive evaluation must unwind immediately before executing
# the invalid expression. Speculative parses discard diagnostics.
void type_error(char* message):
	if (analysis_probe_depth || defhash_rehash_mode):
		diag_clear()
		diag_clear_help()
		return
	if (repl_recovery): error(message)
	type_error_count = type_error_count + 1
	if (diag_json):
		diag_append(message)
		diag_emit(c"error", filename, diag_token_line, diag_token_column, token)
	else: diag_human(c"error", message)


# error()/warning() with the message's leading parts (diag_part) given
# as arguments.
void error2(char* a, char* b):
	diag_part(a)
	error(b)


void error3(char* a, char* b, char* c):
	diag_part(a)
	diag_part(b)
	error(c)


void type_error3(char* a, char* b, char* c):
	diag_part(a)
	diag_part(b)
	type_error(c)


void warning3(char* a, char* b, char* c):
	diag_part(a)
	diag_part(b)
	warning(c)


# A descriptor that reads end of file at once and forever: the read end
# of a pipe whose write end is closed here. The in-memory source windows
# of the inliner and the retained re-parse (grammar/inline_call.w,
# code_generator/retained_emit.w) sit on one, so getchar's refill at a
# window's end reads nothing. /dev/null is only the fallback: where it
# is a regular file that other processes write to (a container whose
# /dev/null was deleted and recreated by an O_CREAT open), that refill
# read their bytes as source, and up to 8 KiB of them into the inliner's
# body-sized window, past its end into the heap.
# empty_stream_is tells the register pre-scan (compiler/regalloc_scan.w)
# that the descriptor it cannot seek is such a stream, not a piped
# source; empty_stream_forget drops the mark before the number is closed.
int[256] empty_stream_marks


int empty_stream_open():
	char* ends = cast(char*, malloc(8))
	int fd = -1
	if (pipe(cast(int*, ends)) == 0):
		# the kernel writes two 32-bit descriptors on every target
		fd = load_int32(ends)
		close(load_int32(ends + 4))
	free(ends)
	if ((fd >= 0) && (fd < 256)): empty_stream_marks[fd] = 1
	if (fd < 0): fd = open(c"/dev/null", 0, 511)
	return fd


int empty_stream_is(int fd):
	if ((fd < 0) || (fd >= 256)): return 0
	return empty_stream_marks[fd]


void empty_stream_forget(int fd):
	if ((fd >= 0) && (fd < 256)): empty_stream_marks[fd] = 0


int getc():
	# Inline fast path of lib/lib.w's getchar_checked(): take the next
	# byte straight from the per-fd buffer while it is non-empty, and
	# fall back to the full function (refill, EOF, read error, unbuffered
	# high fds) otherwise. The lexer calls this once per source byte.
	int c
	if ((file >= 0) && (file < 256) && (getchar_pos[file] < getchar_limit[file])):
		char* getc_buffer = cast(char*, getchar_buf_addr[file])
		int pos = getchar_pos[file]
		c = getc_buffer[pos] & 255
		getchar_pos[file] = pos + 1
		# P1.2b: a byte the retained version has not recorded yet records
		# the rest of the window (compiler/retained_ast.w,
		# retained_source_window); every other byte costs one comparison.
		if (ast_retain_mode && ((byte_offset >= retained_append_next) || (filename != retained_append_path))):
			if (retained_source_window(filename, byte_offset, getc_buffer + pos, getchar_limit[file] - pos) == 0): error(c"source changed during retained AST traversal")
		byte_offset = byte_offset + 1
		return c
	c = getchar_checked(file)
	# A failed read() is not end of file: stopping here with a diagnostic
	# beats silently truncating the source and reporting a misleadingly
	# positioned parse error later (docs/projects/ai_tooling_next_steps.md).
	# Every caller of get_character()/get_token() -- compile_attempt for
	# the root and each import, the generic/defer reparses, the defhash
	# rehash, the REPL entry loader -- points filename at the file it is
	# reading before the first read, so the message names the right file.
	# GETCHAR_EOF() keeps the legacy -1 value, so every nextc == -1 check
	# downstream is unaffected.
	if (c == GETCHAR_READ_ERROR()):
		diag_token_line = line_number + 1
		diag_token_column = column_number + 1
		# The priming read of the very first file can fail before
		# get_token() has ever allocated the token buffer; error() prints
		# and emits token, so point it at something live (mirrors
		# compiler/compiler.w's missing_file_reset, #190)
		if (token == 0): token = filename
		error3(c"read error while reading '", filename, c"'")
	# EOF consumes nothing, so the offset only advances for real bytes
	if (c != -1):
		if (ast_retain_mode):
			# A refilled window is checked or recorded whole (P1.2b).
			int refilled = 0
			if ((file >= 0) && (file < 256)):
				if (getchar_pos[file] == 1): refilled = 1
			if (refilled):
				if (retained_source_window(filename, byte_offset, cast(char*, getchar_buf_addr[file]), getchar_limit[file]) == 0): error(c"source changed during retained AST traversal")
			else if (retained_source_byte(filename, byte_offset, c) == 0): error(c"source changed during retained AST traversal")
		byte_offset = byte_offset + 1
	return c


int get_character():
	int c = getc()

	# Handle Newline
	if (nextc == 10):
		tab_level = 0
		line_number = line_number + 1
		column_number = 0
	else if ((nextc != 0) && (nextc != -1)):
		# Columns count codepoints, not bytes: a UTF-8 continuation
		# byte (10xxxxxx) extends the previous character, so it does
		# not advance the column. Identical to byte counting for
		# all-ASCII lines; byte_offset stays byte-exact regardless
		# (grammar/generic.w re-seeks by it). (#287)
		if ((nextc & 192) != 128): column_number = column_number + 1

	# Handle Tab
	if (nextc == 9): tab_level = tab_level + 1

	# A last line without a newline is invisible to tab_level-based scoping
	# and can end an indented block with a confusing parse error, so flag it.
	# nextc is the final character of the file when getc() first reports EOF.
	if (c == -1):
		if ((nextc != 10) && (nextc != -1) && (nextc != 0)):
			diag_token_line = line_number + 1
			diag_token_column = column_number + 1
			warning(c"warning: file does not end with a newline")

	return c


void takechar():
	if (token_size <= token_i + 1):
		int x = (token_i + 10) << 1
		token = realloc(token, token_size, x)
		token_size = x

	token[token_i] = nextc
	token_i = token_i + 1
	nextc = get_character()


# Identifier character classes (#287 stage 2). ASCII letters, digits and
# '_' as before, plus raw UTF-8: a lead byte (0xC2-0xF4) can start or
# continue an identifier and take_utf8_ident_char() consumes the whole
# sequence, so a continuation byte (0x80-0xBF) never reaches the loop
# on its own. Byte values are masked because char is sign-extended.
# grammar/*.w's "is this token an identifier" gates share these so a
# UTF-8 name is recognised everywhere the tokenizer accepts it.
int is_utf8_lead_byte(int c):
	c = c & 255
	return (c >= 194) & (c <= 244)


int is_ident_start_byte(int c):
	c = c & 255
	return (('a' <= c) & (c <= 'z')) | (('A' <= c) & (c <= 'Z')) | (c == '_') | is_utf8_lead_byte(c)


int is_ident_part_byte(int c):
	c = c & 255
	return is_ident_start_byte(c) | (('0' <= c) & (c <= '9'))


# The identifier security floor: codepoints that are well-formed UTF-8
# but must not appear in a name because they are invisible, control the
# display order of the surrounding text (Trojan Source, CVE-2021-42574),
# look like whitespace, or are plain punctuation. Everything else above
# U+007F is accepted; there are no Unicode category tables in the seed-
# compiled tokenizer (docs/projects/utf8_source.md). Returns a message
# fragment naming the reason, or 0 when the codepoint is allowed.
char* ident_codepoint_rejection(int cp):
	# C1 controls, NBSP, soft hyphen, Latin-1 punctuation and symbols
	# (keeping the letters U+00AA, U+00B5, U+00BA)
	if ((cp >= 128) && (cp <= 159)): return c"a control character"
	if (cp == 160): return c"a whitespace character"
	if (cp == 173): return c"an invisible character"
	if ((cp >= 161) && (cp <= 191) && (cp != 170) && (cp != 181) && (cp != 186)):
		return c"a punctuation character"
	if ((cp == 215) || (cp == 247)): return c"a punctuation character"
	# Generic combining diacritics: a decomposed spelling (e + U+0301)
	# would otherwise be a silently different symbol from the
	# precomposed one, so it is rejected instead of normalised
	if (((cp >= 768) && (cp <= 879)) || ((cp >= 6832) && (cp <= 6911)) ||
			((cp >= 7616) && (cp <= 7679)) || ((cp >= 8400) && (cp <= 8447)) ||
			((cp >= 65056) && (cp <= 65071))):
		return c"a combining mark (use the precomposed spelling)"
	# Arabic letter mark, Mongolian vowel separator, Ogham space
	if ((cp == 1564) || (cp == 6158) || (cp == 5760)): return c"an invisible character"
	# General Punctuation block U+2000-U+206F: spaces, dashes, quotes,
	# zero-width characters, bidi embeddings/overrides/isolates and the
	# invisible operators all live here
	if ((cp >= 8192) && (cp <= 8303)):
		if ((cp <= 8202) || (cp == 8232) || (cp == 8233) || (cp == 8239) || (cp == 8287)):
			return c"a whitespace character"
		if (((cp >= 8203) && (cp <= 8207)) || ((cp >= 8234) && (cp <= 8238)) ||
				((cp >= 8288) && (cp <= 8303))):
			return c"an invisible or bidirectional control character"
		return c"a punctuation character"
	# Ideographic space and CJK punctuation
	if ((cp >= 12288) && (cp <= 12291)):
		if (cp == 12288): return c"a whitespace character"
		return c"a punctuation character"
	if (((cp >= 12296) && (cp <= 12305)) || ((cp >= 12308) && (cp <= 12319))):
		return c"a punctuation character"
	# Variation selectors, BOM/ZWNBSP, interlinear annotations,
	# noncharacters, tag characters
	if (((cp >= 65024) && (cp <= 65039)) || (cp == 65279) ||
			((cp >= 65529) && (cp <= 65531)) || (cp >= 917504) && (cp <= 917631)):
		return c"an invisible character"
	if ((cp == 65534) || (cp == 65535)): return c"a noncharacter"
	return 0


# Uppercase hex spelling of a codepoint, at least four digits (U+00E9)
char* ident_codepoint_hex(int cp):
	char* out = cast(char*, malloc(8))
	int n = 0
	int v = cp
	while ((v > 0) || (n < 4)):
		int d = v & 15
		if (d < 10): out[n] = d + '0'
		else: out[n] = d - 10 + 'A'
		v = v >> 4
		n = n + 1
	char* text = cast(char*, malloc(n + 1))
	for i in range(n): text[i] = out[n - 1 - i]
	text[n] = 0
	return text


# Consume one raw UTF-8 sequence inside an identifier: nextc holds the
# lead byte. Validates the encoding (the same rules as
# grammar/string_literal.w's validate_utf8_literal) and the security
# floor above, then appends every byte to the token.
void take_utf8_ident_char():
	int c = nextc & 255
	int need = 1
	int cp = c & 31
	if (c >= 240):
		need = 3
		cp = c & 7
	else if (c >= 224):
		need = 2
		cp = c & 15
	takechar()
	for j in range(need):
		int d = nextc & 255
		if ((nextc == -1) || (d < 128) || (d > 191)): error(c"invalid UTF-8 sequence in identifier")
		cp = (cp << 6) | (d & 63)
		takechar()
	if (((need == 2) && (cp < 2048)) || ((need == 3) && (cp < 65536))):
		error(c"invalid UTF-8 sequence in identifier")
	if (((cp >= 55296) && (cp <= 57343)) || (cp > 1114111)):
		error(c"invalid UTF-8 sequence in identifier")
	char* why = ident_codepoint_rejection(cp)
	if (why != 0):
		token[token_i] = 0
		diag_part(c"identifier '")
		diag_part(token)
		diag_part(c"' contains ")
		error3(why, c": U+", ident_codepoint_hex(cp))


# Byte class table for take_ident_run(), filled once from the
# is_ident_part_byte()/is_utf8_lead_byte() predicates above (so it cannot
# drift from them): 0 = not an identifier byte, 1 = ASCII identifier
# byte, 2 = UTF-8 lead byte. Replaces three nested predicate calls per
# identifier byte with one load.
int[256] ident_byte_class
int ident_byte_class_ready


void ident_byte_class_init():
	for c in range(256):
		if (is_utf8_lead_byte(c)): ident_byte_class[c] = 2
		else if (is_ident_part_byte(c)): ident_byte_class[c] = 1
		else: ident_byte_class[c] = 0
	ident_byte_class_ready = 1


# Scan an identifier (or keyword / integer-literal prefix) run
void take_ident_run():
	if (ident_byte_class_ready == 0): ident_byte_class_init()
	while (nextc != -1):
		int k = ident_byte_class[nextc & 255]
		if (k == 0): return;
		if (k == 2): take_utf8_ident_char()
		else: takechar()


# Read UNTIL end of line or end of file
# (but NOT the newline itself)
# Also append a 0 so the string is zero terminated
void read_until_end():
	while ((nextc != 10) && (nextc != 0) && (nextc != -1)): takechar()

	token[token_i] = 0
	token_i = token_i + 1


int spaces_warned_line


/*
Scan one f"..." template string chunk into the token buffer, starting at
the current token_i. The chunk is the raw literal text up to and
including its terminator: the closing '"' or a single '{' that opens an
embedded expression. Doubled braces ('{{' and '}}') stay doubled in the
token; grammar/template_string.w collapses them while decoding escapes.
A backslash escapes the next character, exactly like the other string
forms, so escaped quotes and braces never terminate the chunk.
*/
void take_template_chunk():
	int done = 0
	while (done == 0):
		if (nextc == -1): error(c"unterminated template string literal")
		else if (nextc == '"'):
			takechar()
			done = 1
		else if (nextc == '{'):
			takechar()
			if (nextc == '{'): takechar()
			else: done = 1
		else if (nextc == '}'):
			takechar()
			if (nextc == '}'): takechar()
			else: error(c"single '}' in template string; use '}}'")
		else:
			if (nextc == 92):
				takechar()
				if (nextc == -1): error(c"unterminated template string literal")
			takechar()


# Resume an f-string after an embedded expression: replace the current
# token (the '}' that closed the expression) with the next literal chunk,
# which starts at the character right after that '}'. Called only by the
# template string grammar; ordinary tokens keep flowing through
# get_token() while the expression itself is parsed.
void get_token_template_chunk():
	token_i = 0
	token_newline = 0
	diag_token_line = line_number + 1
	diag_token_column = column_number + 1
	take_template_chunk()
	token[token_i] = 0


# Whether the current token is the first one on its line and sits no
# deeper than the enclosing statement's own first line: a '(' there is
# the next statement, not a call tail of the expression before it. A
# deeper-indented '(' (an explicit continuation line) still continues.
int newline_starts_statement():
	return token_newline && (statement_line_tab > 0) && (tab_level < statement_line_tab)


# The comment after a function header's ':' (K2): nextc is the byte
# after its '#'. '# overflow: wrap', with anything after it, marks the
# function wrapping under --overflow=trap, as '@wrapping' does; the
# seed, which rejects unknown attributes, reads it as a comment. Leaves
# nextc inside the comment for the caller's skip.
void overflow_comment_scan():
	char* word = c"overflow: wrap"
	while (nextc == ' '): nextc = get_character()
	int i = 0
	while ((word[i] != 0) && (nextc == word[i])):
		nextc = get_character()
		i = i + 1
	if (word[i] == 0): overflow_wrap_fn = 1


void get_token():
	token_serial = token_serial + 1
	if (token_size == 0):
		token_size = 20
		token = cast(char*, malloc(token_size))
	token_newline = 0
	# A member name after '.' never starts a qualified namespace name
	int after_dot = 0
	if (ns_count > 0):
		if ((token[0] == '.') && (token[1] == 0)): after_dot = 1
	int w = 1
	int prev_whitespace
	while (w):
		w = 0
		while ((nextc == ' ') || (nextc == 9) || (nextc == 10)):
			prev_whitespace = nextc
			if (nextc == 10): token_newline = 1

			nextc = get_character()

			# Space indentation is invisible to tab_level-based scoping
			if ((prev_whitespace == 10) && (nextc == ' ')):
				if (spaces_warned_line != line_number):
					spaces_warned_line = line_number
					diag_token_line = line_number + 1
					diag_token_column = column_number + 1
					warning(c"warning: line indented with spaces instead of tabs")

		token_i = 0
		diag_token_line = line_number + 1
		diag_token_column = column_number + 1
		token_start_offset = byte_offset - 1
		take_ident_run()

		# A backslash outside a literal is never W: most often it is a
		# C-style escaped quote inside f-string braces, f"{g(c\"x\")}",
		# which used to surface as "Cannot find symbol: 'c'". The braces
		# hold plain source, so their quotes are written unescaped.
		if ((nextc == 92) && ((token_i == 0) || ((token_i == 1) && ((token[0] == 's') || (token[0] == 'c'))))):
			error(c"unexpected '\\' outside a string literal; inside f-string braces write nested quotes unescaped, e.g. f\"{name(c\"x\")}\"")

		# Prefixed string literals: s"..." is a UTF-8 string descriptor,
		# c"..." is the legacy char* literal spelling.
		if (token_i == 1):
			if (((token[0] == 's') || (token[0] == 'c')) && (nextc == '"')):
				takechar()
				while (nextc != '"'):
					# EOF inside a prefixed literal used to spin the
					# tokenizer forever (nextc pinned at -1 never
					# matches '"'), consuming memory instead of
					# reporting the truncation.
					if (nextc == -1): error(c"unterminated string literal")
					if (nextc == 92):
						takechar()
						if (nextc == -1): error(c"unterminated string literal")
					takechar()
				takechar()

			# f"..." template string: the token carries the opening chunk,
			# up to the first embedded '{' expression or the closing quote.
			else if ((token[0] == 'f') && (nextc == '"')):
				takechar()
				take_template_chunk()

		# Float literals: a digit-leading token absorbs a fraction ('3.25')
		# and a signed exponent ('1.5e-3', '2E+10') into one token.
		# Identifiers cannot start with a digit, so nothing else is affected.
		if (token_i > 0):
			if (('0' <= token[0]) && (token[0] <= '9')):
				if (nextc == '.'):
					takechar()
					while ((('a' <= nextc) && (nextc <= 'z')) ||
								 (('A' <= nextc) && (nextc <= 'Z')) ||
								 (('0' <= nextc) && (nextc <= '9')) || (nextc == '_')):
						takechar()
				# '0x1e - 2' must stay a hex literal minus 2, so hex tokens
				# never absorb an exponent sign
				if ((token[1] != 'x') &&
						((token[token_i - 1] == 'e') || (token[token_i - 1] == 'E'))):
					if ((nextc == '+') || (nextc == '-')):
						takechar()
						while (('0' <= nextc) && (nextc <= '9')): takechar()

		if (token_i == 0):
			while ((nextc == '<') || (nextc == '=') || (nextc == '>') ||
						 (nextc == '|') || (nextc == '&') || (nextc == '!')):
				takechar()

		# Compound assignment operators: '+' '-' '*' '%' '^' merge with a
		# directly following '=' into one token ('+=', '-=', ...). '/=' is
		# merged in the comment branch below; '&=', '|=', '<<=' and '>>='
		# already merge in the loop above. A directly following '+' after
		# '+' (or '-' after '-') merges the same way into the '++'/'--'
		# increment/decrement statement tokens (grammar/increment.w);
		# spaced spellings ('+ +', '- -') keep lexing as two tokens.
		if (token_i == 0):
			if ((nextc == '+') || (nextc == '-') || (nextc == '*') ||
					(nextc == '%') || (nextc == '^')):
				takechar()
				if (nextc == '='): takechar()
				else if ((token[0] == '+') && (nextc == '+')): takechar()
				else if ((token[0] == '-') && (nextc == '-')): takechar()

		# ':=' inferred declaration: ':' merges with a directly following
		# '='. A bare ':' (blocks, slices, map literals, ternary) never has
		# '=' directly after it, so those keep lexing as single-char tokens.
		if (token_i == 0):
			if (nextc == ':'):
				takechar()
				if (nextc == '='): takechar()

		if (token_i == 0):
			if (nextc == 39):
				takechar()
				while (nextc != 39):
					if (nextc == -1): error(c"unterminated char literal")
					# A backslash escapes the next character (e.g. '\'')
					if (nextc == 92):
						takechar()
						if (nextc == -1): error(c"unterminated char literal")
					takechar()
				takechar()

			else if (nextc == '"'):
				takechar()
				while (nextc != '"'):
					if (nextc == -1): error(c"unterminated string literal")
					# A backslash escapes the next character (e.g. \")
					if (nextc == 92):
						takechar()
						if (nextc == -1): error(c"unterminated string literal")
					takechar()
				takechar()

			/* Block Comments (bail out on EOF so truncated comments can't hang) */
			else if (nextc == '/') {
				takechar()
				if (nextc == '*'):
					nextc = get_character()
					while ((nextc != '/') && (nextc != -1)):
						while ((nextc != '*') && (nextc != -1)): nextc = get_character()
						nextc = get_character()

					nextc = get_character()
					w = 1

				# '/=' compound assignment
				else if (nextc == '='): takechar()
			}
			# Line Comments
			else if (nextc == '#'):
				takechar()
				# K2: '# overflow: wrap' directly after a function header's ':'
				if ((token_newline == 0) && (token_serial == overflow_def_serial + 1)): overflow_comment_scan()
				else: nextc = get_character()
				while ((nextc != 10) && (nextc != -1)): nextc = get_character()

				# nextc = get_character()
				w = 1

			else if (nextc != -1): takechar()

		token[token_i] = 0
	# 'ns.name': merge a namespace's qualified spelling into one token
	if (ns_count > 0):
		if (nextc == '.'):
			__ns_token_absorb_callback* absorb = cast(__ns_token_absorb_callback*, ns_token_absorb_hook)
			absorb(after_dot)
	# print_string("token: ", token)


# P1.1 tokenizer snapshots for the AST expression probe. The same lexer
# globals as grammar/generic.w's generic_reparse_save block (except the
# grammar-level pointer_indirection), plus token_serial, held in caller
# storage: no allocation and no token clone. The token text is supplied
# separately so callers can keep it in an arena they already own.
struct tokenizer_snapshot:
	char* filename
	int file
	int nextc
	int line_number
	int column_number
	int tab_level
	int token_newline
	int byte_offset
	int diag_token_line
	int diag_token_column
	int token_start_offset
	int token_i
	int token_serial


void tokenizer_snapshot_save(tokenizer_snapshot* s):
	s.filename = filename
	s.file = file
	s.nextc = nextc
	s.line_number = line_number
	s.column_number = column_number
	s.tab_level = tab_level
	s.token_newline = token_newline
	s.byte_offset = byte_offset
	s.diag_token_line = diag_token_line
	s.diag_token_column = diag_token_column
	s.token_start_offset = token_start_offset
	s.token_i = token_i
	s.token_serial = token_serial


# Replace the token buffer's contents with length bytes and a terminator.
void tokenizer_set_token_text(char* text, int length):
	if (token_size <= length + 1):
		int x = (length + 10) << 1
		token = realloc(token, token_size, x)
		token_size = x
	for i in range(length): token[i] = text[i]
	token[length] = 0


# Restore every lexer global except the token buffer's contents.
void tokenizer_snapshot_restore_fields(tokenizer_snapshot* s):
	filename = s.filename
	file = s.file
	nextc = s.nextc
	line_number = s.line_number
	column_number = s.column_number
	tab_level = s.tab_level
	token_newline = s.token_newline
	byte_offset = s.byte_offset
	diag_token_line = s.diag_token_line
	diag_token_column = s.diag_token_column
	token_start_offset = s.token_start_offset
	token_i = s.token_i
	token_serial = s.token_serial


# Restore every lexer global. The token text is copied like
# generic_reparse_restore's strcpy: up to its first NUL byte.
void tokenizer_snapshot_restore(tokenizer_snapshot* s, char* text):
	tokenizer_set_token_text(text, strlen(text))
	tokenizer_snapshot_restore_fields(s)


# The grammar tries alternatives in sequence (accept("&"), accept("*"),
# ...), so almost every call mismatches on the first byte: reject that
# case before entering the compare loop.
int peek(char* s):
	int c = s[0]
	if (c != token[0]): return 0
	if (c == 0): return 1
	int i = 1
	while ((s[i] == token[i]) && (s[i] != 0)): i = i + 1

	return s[i] == token[i]


int accept(char* s):
	# Same first-byte rejection as peek(), without the extra call
	if (s[0] != token[0]): return 0
	if (peek(s)):
		get_token()
		return 1

	else: return 0


void expect(char* s):
	if (accept(s) == 0):
		diag_part(c"'")
		diag_part(s)
		diag_part(c"' expected, found '")
		error3(token, c"'", c"")


void expect_or_newline(char* s):
	# End of file also ends the statement, like a newline would
	if ((accept(s) == 0) & (token_newline == 0) & (token[0] != 0)):
		diag_part(c"'")
		diag_part(s)
		diag_part(c"' expected, found '")
		error3(token, c"'", c"")
