int ast_expression_quoted_end_nested(char* bytes, int start, int limit, int depth);


# P1.1 preflight byte classes: 1 for ASCII word bytes and the operator
# bytes that can neither end a root nor start a comment or quoted token
# (".+-*=<>&|!~^%"), 2 for blanks. A run of either only advances the
# scans' previous/significant bytes. A '*' never follows a '/' here: the
# '/' already took the block-comment branch.
int[256] ast_preflight_class


# Validate one identifier codepoint without entering the tokenizer. A
# malformed or prohibited codepoint must diagnose only after rollback.
# -2 requests more buffered input; -1 declines the speculative parse.
int ast_expression_identifier_end(char* bytes, int start, int limit):
	int lead = bytes[start] & 255
	if (is_utf8_lead_byte(lead) == 0): return -1
	int need = 1
	int cp = lead & 31
	if (lead >= 240):
		need = 3
		cp = lead & 7
	else if (lead >= 224):
		need = 2
		cp = lead & 15
	if (start + need >= limit): return -2
	for i in range(1, need + 1):
		int part = bytes[start + i] & 255
		if ((part < 128) || (part > 191)): return -1
		cp = (cp << 6) | (part & 63)
	if (((need == 2) && (cp < 2048)) || ((need == 3) && (cp < 65536))): return -1
	if (((cp >= 55296) && (cp <= 57343)) || (cp > 1114111)): return -1
	if (ident_codepoint_rejection(cp) != 0): return -1
	return start + need + 1


# Preflight all literal chunks and embedded expressions before entering
# the template tokenizer, whose malformed-brace errors must not escape a
# speculative parse. Raw formatting specs are skipped to their closing brace.
int ast_expression_template_end(char* bytes, int start, int limit, int depth):
	if (depth > 96): return -1
	int i = start + 1
	int braces = 0
	int parens = 0
	int brackets = 0
	int ternaries = 0
	while (i < limit):
		int ch = bytes[i] & 255
		if (ch == 10): return -1
		if (braces):
			if (ch >= 128):
				int after = ast_expression_identifier_end(bytes, i, limit)
				if (after < 0): return after
				i = after
				continue
			if ((ch == 34) || (ch == 39)):
				int end = ast_expression_quoted_end_nested(bytes, i, limit, depth + 1)
				if (end < 0): return end
				i = end + 1
				continue
			if ((braces == 1) && (parens == 0) && (brackets == 0)):
				if (ch == '?'): ternaries = ternaries + 1
				if (ch == ':'):
					if (ternaries): ternaries = ternaries - 1
					else:
						# A raw spec is not tokenized as an expression. Its
						# fill may itself be punctuation, including '#'.
						i = i + 1
						while ((i < limit) && (bytes[i] != '}')):
							if ((bytes[i] == 10) || (bytes[i] == 34)): return -1
							i = i + 1
						if (i >= limit): return -2
						braces = 0
						i = i + 1
						continue
			if (ch == '('): parens = parens + 1
			if (ch == ')'): parens = parens - 1
			if (ch == '['): brackets = brackets + 1
			if (ch == ']'): brackets = brackets - 1
			if (ch == '#'): return -1
			if ((ch == '/') && (i + 1 < limit) && (bytes[i + 1] == '*')): return -1
			if (ch == '{'): braces = braces + 1
			if (ch == '}'): braces = braces - 1
		else:
			if (ch == 34): return i
			if (ch == 92):
				i = i + 1
				if (i >= limit): return -2
				if (bytes[i] == 10): return -1
			else if ((ch == '{') || (ch == '}')):
				if (i + 1 >= limit): return -2
				if (bytes[i + 1] == ch): i = i + 1
				else if (ch == '{'): braces = 1
				else: return -1
		i = i + 1
	return -2


# Return a closing quote without decoding escapes or changing lexer state.
int ast_expression_quoted_end_nested(char* bytes, int start, int limit, int depth):
	if (depth > 96): return -1
	if ((bytes[start] == 34) && (start > 0) && (bytes[start - 1] == 'f')):
		return ast_expression_template_end(bytes, start, limit, depth + 1)
	int quote = bytes[start]
	int i = start + 1
	while (i < limit):
		if (bytes[i] == 10): return -1
		if (bytes[i] == quote): return i
		if (bytes[i] == 92):
			i = i + 1
			if (i >= limit): return -2
			if (bytes[i] == 10): return -1
		i = i + 1
	return -2


int ast_expression_quoted_end(char* bytes, int start, int limit):
	return ast_expression_quoted_end_nested(bytes, start, limit, 0)


# Return the byte after a closed block comment. Expression preflight and
# boundary lookahead may skip multiline comments without tokenizing them.
# Decline the legacy lexer's special '/*/' shape instead of guessing its
# continuation.
int ast_expression_comment_end(char* bytes, int start, int limit, int multiline):
	int i = start + 2
	if (i >= limit): return -2
	if (bytes[i] == '/'): return -1
	while (i + 1 < limit):
		if ((bytes[i] == 10) && (multiline == 0)): return -1
		if ((bytes[i] == '*') && (bytes[i + 1] == '/')): return i + 2
		i = i + 1
	return -2


# Only probe closed groups with a small alphabet. In particular space
# indentation and unterminated comments or quoted tokens cannot reach
# the speculative tokenizer, so it cannot diagnose or run past the
# closing ')'. A -2 result requests more buffered bytes; -1 declines
# unsupported syntax. No tokenizer or diagnostic state changes here.
# Syntax safety is checked here; recursive nesting is checked by the parser.
int ast_expression_end(int start):
	if ((file < 0) || (file >= GETCHAR_MAX_FD)): return -1
	int window_start = getchar_kernel_pos[file] - getchar_limit[file]
	int index = start - window_start
	if ((index < 0) || (index >= getchar_limit[file])): return -1
	char* bytes = cast(char*, getchar_buf_addr[file])
	int depth = 0
	int previous = 0
	int end = -1
	int i = 0
	int limit = getchar_limit[file]
	while ((index + i + 1 < limit)):
		int ch = bytes[index + i] & 255
		# P1.1 fast path: a run of word bytes (or blanks) has no effect
		# but advancing previous; the general cases below are unchanged.
		if (ast_preflight_class[ch]):
			while ((index + i + 2 < limit) && ast_preflight_class[bytes[index + i + 1] & 255]): i = i + 1
			previous = bytes[index + i] & 255
			i = i + 1
			continue
		if (ch == '#'):
			while ((index + i < getchar_limit[file]) && (bytes[index + i] != 10)): i = i + 1
			previous = 0
			continue
		if (ch == 10):
			if (bytes[index + i + 1] == ' '): return -1
			previous = 0
			i = i + 1
			continue
		if ((ch == '/') && (bytes[index + i + 1] == '*')):
			int after = ast_expression_comment_end(bytes, index + i, getchar_limit[file] - 1, 1)
			if (after < 0): return after
			i = after - index
			previous = 0
			continue
		if ((ch == 39) || (ch == '"')):
			int quoted = ast_expression_quoted_end(bytes, index + i, getchar_limit[file] - 1)
			if (quoted < 0): return quoted
			i = quoted - index + 1
			previous = 0
			continue
		if (ch >= 128):
			int after = ast_expression_identifier_end(bytes, index + i, getchar_limit[file])
			if (after < 0): return after
			i = after - index
			previous = 0
			continue
		int allowed = (ch >= '0') && (ch <= '9')
		if ((ch >= 'a') && (ch <= 'z')): allowed = 1
		if ((ch >= 'A') && (ch <= 'Z')): allowed = 1
		if ((ch == '_') || (ch == ' ') || (ch == 9)): allowed = 1
		if ((ch == '!') || (ch == '~') || (ch == '.') || (ch == ',')): allowed = 1
		if ((ch == '+') || (ch == '-') || (ch == '*') || (ch == '/') || (ch == '%')): allowed = 1
		if ((ch == '<') || (ch == '>') || (ch == '=') || (ch == '&') || (ch == '|')): allowed = 1
		if ((ch == '[') || (ch == ']') || (ch == '^') || (ch == '?') || (ch == ':') || (ch == '{') || (ch == '}')): allowed = 1
		if (ch == '('):
			allowed = 1
			depth = depth + 1
		if (ch == ')'):
			allowed = 1
			depth = depth - 1
			if (depth == 0):
				# The loop leaves one byte for lexing ')'s lookahead,
				# so even a missing-final-newline warning cannot fire.
				end = start + i
				break
		if (allowed == 0): break
		if ((previous == '/') && ((ch == '*') || (ch == '/'))): break
		previous = ch
		i = i + 1
	if ((end < 0) && (index + i + 1 >= getchar_limit[file])): return -2
	return end


# A newline is not necessarily an expression boundary: postfix tails and
# infix operators on the next line still belong to the streaming expression.
# A bare '*' or prefix increment starts a fresh statement, matching the
# streaming grammar's token_newline guards. Other tails continue the root.
int ast_expression_line_boundary(char* bytes, int index, int limit, int eof):
	while (index < limit):
		int ch = bytes[index] & 255
		if ((ch == '/') && (index + 1 < limit) && (bytes[index + 1] == '*')):
			index = ast_expression_comment_end(bytes, index, limit, 1)
			if ((index == -2) && (eof == 0)): return -2
			if (index < 0): return 0
			continue
		if (ch == '#'):
			while ((index < limit) && (bytes[index] != 10)): index = index + 1
			continue
		if ((ch == ' ') || (ch == 9) || (ch == 10) || (ch == 13)):
			index = index + 1
			continue
		if ((ch == '*') || (ch == '+') || (ch == '-')):
			if (index + 1 >= limit):
				if (eof == 0): return -2
				if (ch == '*'): return 1
			else:
				if ((ch == '*') && (bytes[index + 1] != '=')): return 1
				if ((ch != '*') && (bytes[index + 1] == ch)): return 1
		char* tails = c"([.+-*/%<>=&|^?"
		for j in range(15):
			if (tails[j] == ch): return 0
		if (ch == 'i'):
			if (index + 1 >= limit):
				if (eof == 0): return -2
			else if (bytes[index + 1] == 'n'):
				if (index + 2 >= limit):
					if (eof): return 0
					return -2
				if (is_ident_part_byte(bytes[index + 2]) == 0): return 0
		return 1
	if (eof): return 1
	return -2


# A complete scalar expression in the buffered window. The terminator is
# left for the enclosing grammar. Unsupported characters
# decline the whole root. No lexing or I/O happens in this preflight.
int ast_expression_root_end(int eof, int statement):
	if ((file < 0) || (file >= GETCHAR_MAX_FD)): return -1
	int window_start = getchar_kernel_pos[file] - getchar_limit[file]
	int index = token_start_offset - window_start
	if ((index < 0) || (index >= getchar_limit[file])): return -1
	char* bytes = cast(char*, getchar_buf_addr[file])
	int parens = 0
	int brackets = 0
	int braces = 0
	int significant = 0
	int ternaries = 0
	int previous = 0
	int i = 0
	int limit = getchar_limit[file]
	while ((index + i < limit)):
		int ch = bytes[index + i] & 255
		# P1.1 fast path: word bytes only update significant/previous and
		# blanks only previous; none of them can end or decline a root.
		int run = ast_preflight_class[ch]
		if (run):
			while ((index + i + 1 < limit) && (ast_preflight_class[bytes[index + i + 1] & 255] == run)): i = i + 1
			previous = bytes[index + i] & 255
			if (run == 1): significant = previous
			i = i + 1
			continue
		if ((ch == '/') && (index + i + 1 < getchar_limit[file]) && (bytes[index + i + 1] == '*')):
			int after = ast_expression_comment_end(bytes, index + i, getchar_limit[file] - 1, 1)
			if (after < 0): return after
			i = after - index
			previous = 0
			continue
		if ((ch == 39) || (ch == '"')):
			int quoted = ast_expression_quoted_end(bytes, index + i, getchar_limit[file] - 1)
			if (quoted < 0): return quoted
			i = quoted - index + 1
			significant = 34
			previous = 0
			continue
		if ((parens == 0) && (brackets == 0) && (braces == 0)):
			if ((ch == ')') || (ch == ']') || ((ch == ',') && (statement == 0)) || (ch == ';') || (ch == '}') || ((ch == '{') && (significant != ']'))):
				return window_start + index + i
			if ((ch == '#') || (ch == 10)):
				# An infix operator still needs its right operand, even
				# when that operand begins on the following line.
				int can_end = 1
				char* unfinished = c"+-*/%&|^!=<>.,:"
				for j in range(15):
					if (significant == unfinished[j]): can_end = 0
				# Statement-only postfix ++/-- are complete expressions.
				if (statement && ((significant == '+') || (significant == '-'))):
					int last = index + i - 1
					while ((last >= index) && ((bytes[last] == ' ') || (bytes[last] == 9))): last = last - 1
					if ((last > index) && (bytes[last] == significant) && (bytes[last - 1] == significant)): can_end = 1
				int boundary = 0
				if (can_end): boundary = ast_expression_line_boundary(bytes, index + i, getchar_limit[file], eof)
				if (boundary == -2): return -2
				if (boundary):
					return window_start + index + i
			if ((ch == ':') && (ternaries == 0)): return window_start + index + i
			if (ch == '?'): ternaries = ternaries + 1
			if (ch == ':'): ternaries = ternaries - 1
		if (ch == '#'):
			while ((index + i < getchar_limit[file]) && (bytes[index + i] != 10)): i = i + 1
			previous = 0
			continue
		if (ch == 10):
			if (index + i + 1 >= getchar_limit[file]): return -2
			if (bytes[index + i + 1] == ' '): return -1
			previous = 0
			i = i + 1
			continue
		if (ch >= 128):
			int after = ast_expression_identifier_end(bytes, index + i, getchar_limit[file])
			if (after < 0): return after
			i = after - index
			previous = 0
			significant = 128
			continue
		int allowed = (ch >= '0') && (ch <= '9')
		if ((ch >= 'a') && (ch <= 'z')): allowed = 1
		if ((ch >= 'A') && (ch <= 'Z')): allowed = 1
		if ((ch == '_') || (ch == ' ') || (ch == 9)): allowed = 1
		if ((ch == '!') || (ch == '~') || (ch == '.') || (ch == ',')): allowed = 1
		if ((ch == '+') || (ch == '-') || (ch == '*') || (ch == '/') || (ch == '%')): allowed = 1
		if ((ch == '<') || (ch == '>') || (ch == '=') || (ch == '&') || (ch == '|')): allowed = 1
		if ((ch == '^') || (ch == '?') || (ch == ':')): allowed = 1
		if (ch == '('):
			parens = parens + 1
			allowed = 1
		if (ch == ')'):
			parens = parens - 1
			allowed = 1
		if (ch == '['):
			brackets = brackets + 1
			allowed = 1
		if (ch == ']'):
			brackets = brackets - 1
			allowed = 1
		if (ch == '{'):
			braces = braces + 1
			allowed = 1
		if (ch == '}'):
			braces = braces - 1
			allowed = 1
		if (allowed == 0): return -1
		if ((previous == '/') && ((ch == '/') || (ch == '*'))): return -1
		if ((ch != ' ') && (ch != 9)): significant = ch
		previous = ch
		i = i + 1
	if ((eof == 0)): return -2
	return -1


# Retain the candidate and lookahead while extending getchar's window.
# Compaction changes only the physical buffer position, never the logical
# lexer position. Reads happen before taking the speculative snapshot, and
# no seek is needed (including for pipes). EOF is learned from read(), not
# inferred from a short read. An unavailable prefix still declines safely.
int ast_expression_refill(int start):
	if ((file < 0) || (file >= GETCHAR_MAX_FD)): return -1
	# S2.5: a retained window on /dev/null is already the whole source a
	# re-parse can read (code_generator/retained_emit.w).
	if (retained_window_complete(file)): return 0
	int index = start - (getchar_kernel_pos[file] - getchar_limit[file])
	if ((index < 0) || (index > getchar_pos[file])): return -1
	int kept = getchar_limit[file] - index
	if (kept < 0): return -1
	char* bytes = cast(char*, getchar_buf_addr[file])
	int room = GETCHAR_BUF_CAPACITY - kept
	if (room <= 0):
		char* old = bytes
		int capacity = expression_ast_room(GETCHAR_BUF_CAPACITY, kept, GETCHAR_BUF_CAPACITY, 1)
		bytes = expression_ast_allocate(capacity)
		for i in range(kept): bytes[i] = old[index + i]
		getchar_buf_addr[file] = cast(int, bytes)
		free(old)
		room = capacity - kept
	else:
		for i in range(kept): bytes[i] = bytes[index + i]
	getchar_pos[file] = getchar_pos[file] - index
	getchar_limit[file] = kept
	# P1.2b: the read below is recorded at the window's end, so the kept
	# bytes must already be recorded through it (retained_source_window_tail).
	if (retained_source_window_tail(filename, getchar_kernel_pos[file] - kept, bytes, kept) == 0): error(c"source changed during retained AST traversal")
	int count = read(file, bytes + kept, room)
	if (count <= 0): return count
	if (count > 2147483584 - getchar_kernel_pos[file]): error(c"expression source exceeds addressable offsets")
	# P1.2b: bytes read from the file are recorded or checked as they
	# enter the window (compiler/retained_ast.w, retained_source_window).
	if (retained_source_window(filename, getchar_kernel_pos[file], bytes + kept, count) == 0): error(c"source changed during retained AST traversal")
	getchar_limit[file] = kept + count
	getchar_kernel_pos[file] = getchar_kernel_pos[file] + count
	return 1


# A token may itself have crossed getchar's refill before expression()
# starts. Recover its discarded prefix from the still-raw token spelling.
# Keep every already-read byte (including pipe input) in a larger owned
# buffer; the ordinary reader can reuse it for its usual 8 KiB refills.
void ast_expression_retain_token():
	if ((file < 0) || (file >= GETCHAR_MAX_FD)): return
	int missing = getchar_kernel_pos[file] - getchar_limit[file] - token_start_offset
	if (missing <= 0): return
	if ((missing > token_i + 1) || (nextc < 0)): return
	if (byte_offset - 1 - token_start_offset != token_i): return
	int length = getchar_limit[file]
	char* old = cast(char*, getchar_buf_addr[file])
	int capacity = expression_ast_room(GETCHAR_BUF_CAPACITY, length, missing, 1)
	char* bytes = expression_ast_allocate(capacity)
	# A speculative declaration lookahead can seek back to the byte
	# after nextc, leaving both the raw token and nextc outside the new
	# window. The tokenizer still owns that one lookahead byte.
	int prefix = missing
	if (prefix > token_i): prefix = token_i
	for i in range(prefix): bytes[i] = token[i]
	if (missing > token_i): bytes[token_i] = cast(char, nextc)
	for i in range(length): bytes[missing + i] = old[i]
	getchar_buf_addr[file] = cast(int, bytes)
	getchar_limit[file] = missing + length
	getchar_pos[file] = missing + getchar_pos[file]
	free(old)


int ast_expression_boundary(int start, int whole):
	if (ast_preflight_class[' '] == 0):
		char* operators = c".+-*=<>&|!~^%"
		for c in range(256):
			int word = ((c >= '0') && (c <= '9')) || ((c >= 'a') && (c <= 'z')) || ((c >= 'A') && (c <= 'Z')) || (c == '_')
			for j in range(13):
				if (operators[j] == c): word = 1
			if (word): ast_preflight_class[c] = 1
			else if ((c == ' ') || (c == 9)): ast_preflight_class[c] = 2
	if (whole): ast_expression_retain_token()
	while (1):
		int end
		if (whole): end = ast_expression_root_end(0, whole > 1)
		else: end = ast_expression_end(start)
		if (end >= 0): ast_preflight_bytes = ast_preflight_bytes + end - start
		if (end != -2): return end
		int more = ast_expression_refill(start)
		if (more < 0): return -1
		if (more == 0):
			if (whole): end = ast_expression_root_end(1, whole > 1)
			if (end < 0): return -1
			return end
	return -1


# Stop at a virtual end token before lexing the next statement. In
# particular, an indentation/EOF diagnostic must never escape a probe.
# The committed visitor runs before the one real get_token at the end.
void ast_expression_advance(expression_ast* tree):
	if (tree.whole_expression):
		int pos = byte_offset - 1
		int window_start = getchar_kernel_pos[file] - getchar_limit[file]
		char* bytes = cast(char*, getchar_buf_addr[file])
		while (pos < tree.end_offset):
			int ch = bytes[pos - window_start] & 255
			if ((ch == '/') && (bytes[pos - window_start + 1] == '*')):
				int after = ast_expression_comment_end(bytes, pos - window_start, getchar_limit[file], 1)
				if (after < 0): break
				pos = window_start + after
				continue
			if ((ch != ' ') && (ch != 9)): break
			pos = pos + 1
		if (pos >= tree.end_offset):
			# Keep the final token spelling: whitespace diagnostics in
			# the next real get_token refer to that preceding token.
			tree.final_token_offset = token_start_offset
			token_start_offset = tree.end_offset
			return
	get_token()
	# P1.1: record each new probe token once (a lookahead that rewinds
	# lexes the same tokens from the same state again).
	if (tree.recording && (token_start_offset < tree.end_offset)):
		if (token_start_offset > tree.tokens[(tree.token_count - 1) * expression_ast_token_fields]): expression_ast_record_token(tree)


int ast_expression_accept(expression_ast* tree, char* spelling):
	if (tree.whole_expression && (token_start_offset >= tree.end_offset)): return 0
	if (peek(spelling) == 0): return 0
	ast_expression_advance(tree)
	return 1


int ast_expression_conditional(expression_ast* tree, int depth);
int ast_expression_assignment(expression_ast* tree, int depth);


# Type predicates also see the arena's temporary pointer records. No heap
# type records, imports, symbol uses or diagnostics are committed by a probe.
int ast_expression_scalar_type(int type):
	if (type_is_gpu_object(type) && (target_isa != 3)): return 0
	# Segment-space lvalues (__seg_gs/__seg_fs) lower on the streaming
	# path, whose promote/assign_store emit the override prefix
	if (type_seg_prefix(type)): return 0
	int base = type_unqualified(type)
	if (type_get_pointer_level(base) > 0): return 1
	# P1.1: one kind lookup serves every type_is_<kind> predicate.
	int kind = type_get_kind(base)
	if ((kind == type_kind_string) || (kind == type_kind_var)): return 1
	if (ci_is_bit_field_access(base)): return ci_bit_field_unit_size(base) > 0
	if ((kind == type_kind_map) || (kind == type_kind_set) || (kind == type_kind_list)): return 1
	if (type_num_args(base) > 0): return 0
	if ((kind != 0) && (kind != type_kind_enum) && (kind != type_kind_function)): return 0
	int size = type_get_size(base)
	if (size > word_size): return 0
	return (size == 1) || (size == 2) || (size == 4) || (size == 8)


int ast_expression_scalar_value(int type):
	if (type_is_value(type)): type = type_real(type)
	if ((type == 3) || (type == 4) || (type == float32_value_type) || (type == float64_value_type) || (type == string_value_type) || (type == string_literal_type)): return 1
	return ast_expression_scalar_type(type)


# Record lvalues can expose fields; record values can also flow through
# copies and calls without a load. Keep those two predicates separate.
int ast_expression_record_type(int type):
	if (type_is_value(type)): return 0
	if (type_is_gpu_object(type) && (target_isa != 3)): return 0
	if (type_seg_prefix(type)): return 0
	int base = type_unqualified(type)
	int kind = type_get_kind(base)
	if ((kind != 0) && (kind != type_kind_union) && (kind != type_kind_safe_record) && (kind != type_kind_safe_recordmut)): return 0
	return type_num_args(base) > 0


int ast_expression_record_value(int type):
	return ast_expression_record_type(type_real(type))


int ast_expression_data_value(int type):
	# Void calls still carry the return register; legacy code may pass it
	# onward (notably the runtime entry point for void main).
	if (type == type_value(0)): return 1
	return ast_expression_scalar_value(type) || ast_expression_record_value(type) || ((type_is_array(type) || type_is_slice(type)) && (type_is_gpu_object(type) == 0))


# A record with no fields yet (declared ahead of its body, or empty):
# its storage still has an address, which '&' takes.
int ast_expression_empty_record(int type):
	if (type_is_value(type) || (type_get_pointer_level(type) != 0)): return 0
	int base = type_unqualified(type)
	int kind = type_get_kind(base)
	if ((kind != 0) && (kind != type_kind_union)): return 0
	return (type_num_args(base) == 0) && (type_get_size(base) == 0) && (strcmp(type_get_name(base), c"void") != 0)


int ast_expression_storage_type(int type):
	# Building an lvalue computes its address. Host reads are still
	# rejected by the value predicates when that lvalue is consumed.
	if (type_is_gpu_object(type)): type = type_strip_gpu(type)
	if (type_seg_prefix(type)): return 0
	if (type_is_buffer(type) || type_is_list(type)): return 1
	return ast_expression_scalar_type(type) || ast_expression_record_type(type)


# The type-only half of promote(), restricted to this arena's scalar
# types. Value-encoded call results differ from loaded float lvalues.
int ast_expression_promoted_type(int type):
	if (type == string_type): return string_value_type
	if (type == var_type): return var_value_type
	if (type_is_value(type)):
		int value = type_strip_gpu(type_real(type))
		if (type_is_narrow_float(value)): return float32_value_type
		return value
	if (type_is_gpu_object(type)): return ast_expression_promoted_type(type_strip_gpu(type))
	if (ci_is_bit_field_access(type)): return type_lookup(c"int")
	if (type_is_array(type) || (type_get_kind(type) == type_kind_slice)):
		int promoted = type_lookup_slice_value(type_get_element_type(type))
		if (promoted >= 0): return promoted
	int kind = type_float_kind(type)
	if (kind): return float_binary_result_type(kind)
	return type


# Validate conversions before committed emission can invoke the lazy var
# runtime. Explicit casts preserve the same supported boxing/unboxing set.
int ast_expression_var_coercion(int want, int got):
	want = type_unqualified(type_canonical(want))
	got = type_unqualified(type_canonical(got))
	if ((type_is_var(want) && type_is_var(got)) || (want == 3) || (want == 4)): return 1
	if (type_is_var(want)): return var_box_helper_for_type(got) >= 0
	if (type_is_var(got)):
		if (type_is_string(want) || type_is_char_pointer(want) || type_is_void_pointer(want)): return 1
		return var_box_helper_for_type(want) == 0
	return 1


int ast_expression_var_coercion_calls(int want, int got):
	want = type_unqualified(want)
	got = type_unqualified(got)
	if ((want == 3) || (want == 4)): return 0
	if (type_is_var(want)): return type_is_var(got) == 0
	return type_is_var(got) && (type_is_void_pointer(want) == 0)


int ast_expression_var_pair(int left, int right):
	if ((type_is_var(type_unqualified(left)) == 0) && (var_box_helper_for_type(left) < 0)): return 0
	if ((type_is_var(type_unqualified(right)) == 0) && (var_box_helper_for_type(right) < 0)): return 0
	return 1


int ast_expression_argument_compatible(expression_ast* tree, int want, int id):
	if (ast_expression_prepare_value(tree, tree.result_type[id], token_start_offset) == 0): return 0
	int got = ast_expression_promoted_type(tree.result_type[id])
	if (got == 4):
		int signature = type_function_pointer_signature(want)
		if ((signature < 0) || (tree.op[id] != 'v')): return 0
		return function_signature_matches_record(signature, tree.symbol[id])
	return types_compatible_with_expression(want, got)


# Compatibility warnings are committed source events, never probe effects.
# Keep conversions with their own semantic errors on the fallback path.
int ast_expression_warning_safe(int want, int got):
	if (want == 4): return 0
	if (type_is_gpu_pointer(want) || type_is_gpu_pointer(got)): return 0
	if (type_is_gpu_object(want) || type_is_gpu_object(got)): return 0
	if (type_seg_prefix(want) || type_seg_prefix(got)): return 0
	if (type_is_var(want) || type_is_var(got)): return 0
	if (ast_expression_record_type(want) && ast_expression_record_type(got)): return 1
	if (got == 4): return ast_expression_scalar_type(want)
	if (ast_expression_scalar_type(want) == 0): return 0
	if (ast_expression_scalar_type(got) == 0): return 0
	return 1


int ast_expression_warning(expression_ast* tree, char* context, int want, int got):
	if (ast_expression_warning_safe(want, got) == 0): return 0
	int event = expression_ast_add(tree, ast_warning, want, got)
	if (event < 0): return 0
	tree.value[event] = cast(int, context)
	tree.high[event] = 0
	return 1


int ast_expression_conversion(expression_ast* tree, char* context, int callee, int index, int want, int got, int id);


# coerce_checked: the conversion checks, then the mismatch warning
int ast_expression_checked_argument(expression_ast* tree, char* context, int want, int id):
	if (ast_expression_prepare_value(tree, tree.result_type[id], token_start_offset) == 0): return 0
	int got = ast_expression_promoted_type(tree.result_type[id])
	if (ast_expression_conversion(tree, context, -1, 0, want, got, id) == 0): return 0
	if (ast_expression_argument_compatible(tree, want, id)): return 1
	if ((got == 4) && (tree.op[id] != 'v')): return 0
	return ast_expression_warning(tree, context, want, got)


int ast_expression_intrinsic_argument(expression_ast* tree, char* name, int index, int want, int id):
	if (ast_expression_prepare_value(tree, tree.result_type[id], token_start_offset) == 0): return 0
	if (ast_expression_argument_compatible(tree, want, id)): return 1
	int got = ast_expression_promoted_type(tree.result_type[id])
	if ((got == 4) && (tree.op[id] != 'v')): return 0
	if (ast_expression_warning_safe(want, got) == 0): return 0
	int event = expression_ast_add(tree, ast_warning, want, got)
	if (event < 0): return 0
	tree.high[event] = 6
	tree.value[event] = cast(int, name)
	tree.symbol[event] = index
	return 1


int ast_expression_warning_message(expression_ast* tree, char* message):
	int event = expression_ast_add(tree, ast_warning, -1, -1)
	if (event < 0): return 0
	tree.high[event] = 7
	tree.value[event] = cast(int, message)
	return 1


# grammar/type_check.w's conversion checks (#532) read the literal the
# streaming grammar just parsed (const_note_current): it stays noted
# through a unary '-' or '+' and a conditional's else arm, which emit no
# code after it, so '300', '-300', 'c' and 'x ? 1 : 300' count but not
# '(300)' or '200 + 100'. The next node on that path from id, or -1.
int ast_expression_literal_step(expression_ast* tree, int id):
	if ((tree.op[id] == 'n') || (tree.op[id] == 'p')): return tree.left[id]
	if (tree.op[id] == '?'): return tree.high[id]
	return -1


# Here the converted node id qualifies when that path ends at an integer
# or char literal whose token is the last one before the conversion
# point at; returns id or -1.
int ast_expression_literal_before(expression_ast* tree, int id, int at):
	int literal = id
	while (ast_expression_literal_step(tree, literal) >= 0): literal = ast_expression_literal_step(tree, literal)
	if ((tree.op[literal] != 0) && (tree.op[literal] != 'h')): return -1
	int k = expression_ast_token_at(tree, tree.offset[literal])
	if (k < 0): return -1
	if ((k + 1 < tree.token_count) && (expression_ast_token_row(tree, k + 1)[0] < at)): return -1
	return id


# Stand const_note in for the decoded literal under id (from
# ast_expression_literal_before; -1 for none) while a replayed check
# runs. The caller clears const_note_override afterwards.
void ast_expression_note_constant(expression_ast* tree, int id):
	const_note_override = -1
	if (id < 0): return
	int literal = id
	int negate = 0
	while (ast_expression_literal_step(tree, literal) >= 0):
		if (tree.op[literal] == 'n'): negate = 1 - negate
		literal = ast_expression_literal_step(tree, literal)
	const_note_value = tree.value[literal]
	if (negate): const_note_value = 0 - const_note_value
	int token_index = expression_ast_token_at(tree, tree.offset[literal])
	assert1(token_index >= 0)
	int* row = expression_ast_token_row(tree, token_index)
	const_note_line_number = row[3]
	const_note_diag_line = row[1]
	const_note_diag_column = row[2]
	const_note_override = 1


# The note for a prepared root converted after its emission
# (initialization, return, yield): its virtual end is the conversion point.
void ast_expression_note_root(expression_ast* tree, int root):
	ast_expression_note_constant(tree, ast_expression_literal_before(tree, root, tree.end_offset))


# The instance a forward generic reference (ast_forward_generic) names
# once its declaration is drained: the reference's spelling and type
# arguments, mangled. The caller frees it.
char* ast_expression_forward_callee(expression_ast* tree, int id):
	int count = tree.high[id]
	int args = cast(int, malloc((count + 1) * __word_size__))
	int argument = tree.left[id]
	for i in range(count):
		save_ptr(args + i * __word_size__, tree.value[argument])
		argument = tree.next_arg[argument]
	char* mangled = generic_mangle(&tree.type_names[tree.value[id]], args, count)
	free(cast(char*, args))
	return mangled


# The mangled callee name of generic call node id ('G' or 'W'), as its
# committed instantiation (ast_expression_commit_generic) spells it.
# The caller frees it.
char* ast_expression_generic_callee(expression_ast* tree, int id):
	if (tree.op[id] == ast_forward_generic): return ast_expression_forward_callee(tree, id)
	if (tree.generic_instance[id] >= 0): return strclone(generic_inst_mangled(tree.generic_instance[id]))
	int count = generic_def_param_count(tree.value[id])
	int args = cast(int, malloc(count * __word_size__))
	int argument = tree.right[id]
	for i in range(count):
		save_ptr(args + i * __word_size__, tree.value[argument])
		argument = tree.next_arg[argument]
	char* mangled = generic_mangle(generic_def_name(tree.value[id]), args, count)
	free(cast(char*, args))
	return mangled


# Record check_value_conversion for value id (got, promoted) converted to
# want at the current token, where the streaming grammar checks it.
# callee is the callee name's symbol-table offset, -2 for a call through
# a function pointer, -3 - g for generic call node g, or -1 when context
# names the construct. Only conversions a check can report are recorded.
int ast_expression_conversion(expression_ast* tree, char* context, int callee, int index, int want, int got, int id):
	if (conversion_check_relevant(want, got) == 0): return 1
	int event = expression_ast_add(tree, ast_warning, want, got)
	if (event < 0): return 0
	tree.high[event] = 8
	tree.value[event] = cast(int, context)
	tree.symbol[event] = callee
	tree.generic_arity[event] = index
	# it_slot holds the noted literal's id + 1 (0: none) on these events
	if (id >= 0): tree.it_slot[event] = ast_expression_literal_before(tree, id, token_start_offset) + 1
	return 1


void ast_expression_replay_warning(expression_ast* tree, int id):
	if (tree.high[id] == 1):
		ast_expression_note_constant(tree, tree.it_slot[id] - 1)
		check_call_argument(tree.symbol[id], -1, table + tree.value[id], tree.generic_arity[id], tree.right[id])
		const_note_override = 0
	else if (tree.high[id] == 8):
		char* callee_name = 0
		if (tree.symbol[id] >= 0): callee_name = table + tree.symbol[id]
		if (tree.symbol[id] == -2): callee_name = c"function pointer"
		char* generic_name = 0
		if (tree.symbol[id] <= -3):
			generic_name = ast_expression_generic_callee(tree, -3 - tree.symbol[id])
			callee_name = generic_name
		ast_expression_note_constant(tree, tree.it_slot[id] - 1)
		check_value_conversion(cast(char*, tree.value[id]), callee_name, tree.generic_arity[id], tree.left[id], tree.right[id])
		const_note_override = 0
		if (generic_name): free(generic_name)
	else if (tree.high[id] == 9): check_untyped_callee(tree.left[id])
	else if (tree.high[id] == 2):
		diag_part(c"function '")
		diag_part(table + tree.value[id])
		diag_part(c"' expects ")
		diag_part(itoa(tree.left[id]))
		diag_part(c" arguments, got ")
		type_error(itoa(tree.right[id]))
	else if (tree.high[id] == 3):
		char* message = c"warning: bitwise '&' on bool operands in a condition does not short-circuit; did you mean '&&'?"
		char* spelling = c"&"
		if (tree.left[id] == '|'):
			message = c"warning: bitwise '|' on bool operands in a condition does not short-circuit; did you mean '||'?"
			spelling = c"|"
		# equality_op's and relational_op's struct-value comparison with
		# no operator definition (#532, rust_gap_plan W0.5)
		if ((tree.left[id] >= 0x94) && (tree.left[id] <= 0x9f)):
			int left_type = ast_expression_promoted_type(tree.result_type[tree.value[id]])
			int right_type = ast_expression_promoted_type(tree.result_type[tree.it_slot[id]])
			operator_compare_missing(left_type, right_type, tree.left[id], tree.symbol[id], tree.right[id], tree.generic_arity[id])
		else: warn_bool_bitwise_at(message, tree.symbol[id], tree.right[id], tree.generic_arity[id], spelling)
	else if (tree.high[id] == 4):
		int saved_depth = expr_nesting_depth
		int saved_group = lint_cond_paren_depth
		expr_nesting_depth = tree.value[id]
		lint_cond_paren_depth = tree.symbol[id]
		lint_check_condition_assign(tree.left[id], tree.right[id])
		expr_nesting_depth = saved_depth
		lint_cond_paren_depth = saved_group
	else if (tree.high[id] == 5):
		if (lint_file_active()):
			char* name = c"it"
			if (tree.symbol[id] == 0): name = table + tree.value[id]
			lint_self_assign_end(strclone(name), 1, tree.left[id], tree.right[id])
	else if (tree.high[id] == 6): limb_builtin_check_argument(cast(char*, tree.value[id]), tree.symbol[id], tree.left[id], tree.right[id])
	else if (tree.high[id] == 7): warning(cast(char*, tree.value[id]))
	else: warn_type_mismatch(cast(char*, tree.value[id]), tree.left[id], tree.right[id])


int ast_expression_call(expression_ast* tree, int id, int depth):
	if (token_newline):
		if (ast_expression_warning_message(tree, c"warning: call arguments continue from the previous line") == 0): return -1
	int method = tree.op[id] == 'z'
	int sym = tree.symbol[id]
	int arity = sym_num_args(sym)
	int c_variadic = sym_variadic_fixed_args(sym)
	int variadic = sym_w_variadic_fixed_args(sym)
	int element = -1
	if (variadic >= 0): element = type_get_element_type(type_unqualified(sym_param_type(sym, variadic)))
	int generator = sym_is_generator(sym)
	if (generator && ((variadic >= 0) || (c_variadic >= 0))): return -1
	if (sym_is_kernel(sym)): return -1
	if (method && (generator || (c_variadic >= 0))): return -1
	int result = load_int(table + sym + 6)
	if (method && (result == 4)): return -1
	if ((result != 0) && (result != 4) && (ast_expression_data_value(result) == 0)): return -1
	if ((c_variadic >= 0) && (type_num_args(result) > 0)): return -1
	if (ast_expression_accept(tree, c"(") == 0): return -1
	if (generator):
		int base = type_lookup(c"generator")
		if ((base < 0) || (sym_probe(c"__w_gen_create") < 0)): return -1
		result = ast_expression_pointer_type(tree, base, token_start_offset)
		if (result < 0): return -1
	int count = method
	int previous = -1
	while (peek(c")") == 0):
		if ((c_variadic >= 0) && (count >= extern_max_params)): return -1
		int param = sym_param_type(sym, count)
		if ((c_variadic >= 0) && (count >= c_variadic)): param = -1
		if ((variadic >= 0) && (count >= variadic)): param = element
		if ((param >= 0) && (ast_expression_data_value(param) == 0)): return -1
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		if (ast_expression_data_value(tree.result_type[arg]) == 0): return -1
		if (ast_expression_prepare_value(tree, tree.result_type[arg], token_start_offset) == 0): return -1
		int got = ast_expression_promoted_type(tree.result_type[arg])
		# a record in a C-variadic call: x64 System V only (push_c_variadic_argument)
		int c_variadic_records = (target_isa == 0) && (word_size == 8) && (target_os != 2)
		if ((generator || ((c_variadic >= 0) && (c_variadic_records == 0))) && (type_num_args(type_real(got)) > 0)): return -1
		if ((param >= 0) && type_is_string(param) && type_is_char_pointer(got)):
			if (sym_probe(c"str_from_cstr") < 0): return -1
		if ((param >= 0) && (ast_expression_argument_compatible(tree, param, arg) == 0)):
			if (generator || (variadic >= 0) || (c_variadic >= 0)): return -1
			if ((got == 4) && (tree.op[arg] != 'v')): return -1
			if (ast_expression_warning_safe(param, got) == 0): return -1
			int event = expression_ast_add(tree, ast_warning, param, got)
			if (event < 0): return -1
			tree.high[event] = 1
			tree.symbol[event] = sym
			tree.value[event] = tree.value[id]
			tree.generic_arity[event] = count
			tree.it_slot[event] = ast_expression_literal_before(tree, arg, token_start_offset) + 1
		else if ((param >= 0) && ((variadic < 0) || (count < variadic))):
			# parse_fixed_call_argument's check_call_argument
			if (ast_expression_conversion(tree, c"call argument", tree.value[id], count, param, got, arg) == 0): return -1
		if (previous < 0): tree.left[id] = arg
		else: tree.next_arg[previous] = arg
		previous = arg
		count = count + 1
		if (ast_expression_accept(tree, c",") == 0): break
		if (peek(c")")): return -1
	if (peek(c")") == 0): return -1
	if (token_start_offset >= tree.end_offset): return -1
	if (variadic >= 0):
		if (count < variadic): return -1
		arity = count
	if (c_variadic >= 0):
		if (count < c_variadic): return -1
		arity = count
	# Defaults are declaration-time constants, with no source-token replay.
	# Check the entire missing suffix before adding synthetic arguments.
	int defaulted = 1
	for i in range(count, arity):
		if (sym_param_has_default(sym, i) == 0): defaulted = 0
	if ((defaulted == 0) && (generator || sym_is_asm_stub(sym))): return -1
	if (defaulted):
		for i in range(count, arity):
			int param = sym_param_type(sym, i)
			if ((param >= 0) && (ast_expression_scalar_type(param) == 0)): return -1
	while (defaulted && (count < arity)):
		int arg = expression_ast_add(tree, 'c', -1, -1)
		if (arg < 0): return -1
		tree.value[arg] = sym_param_default(sym, count)
		if (previous < 0): tree.left[id] = arg
		else: tree.next_arg[previous] = arg
		previous = arg
		count = count + 1

	# Recorded while ')' is still the current token, so the replayed
	# diagnostic points at the call it closes and not at whatever token
	# follows it (often the next statement's first).
	if ((arity >= 0) && (count != arity)):
		int event = expression_ast_add(tree, ast_warning, arity, count)
		if (event < 0): return -1
		tree.high[event] = 2
		tree.value[event] = tree.value[id]
	ast_expression_advance(tree)
	tree.op[id] = 'C'
	if (method): tree.op[id] = 'z'
	if (generator): tree.op[id] = 'X'
	tree.high[id] = result
	tree.result_type[id] = type_value(result)
	if (result == 4): tree.result_type[id] = 3
	return id


int ast_expression_indirect_call(expression_ast* tree, int callee, int depth):
	int type = tree.result_type[callee]
	if ((type == 4) && (tree.op[callee] == 'v')): return ast_expression_call(tree, callee, depth)
	if (token_newline):
		if (ast_expression_warning_message(tree, c"warning: call arguments continue from the previous line") == 0): return -1
	if (ast_expression_scalar_value(type) == 0): return -1
	if (type_float_kind(type) || type_is_string(type)): return -1
	int signature = type_function_pointer_signature(type)
	int arity = -1
	int result = -1
	if (signature >= 0):
		arity = type_function_param_count(signature)
		result = type_function_return(signature)
		if ((arity < 0) || (arity > 10)): return -1
		if ((result != 0) && (ast_expression_data_value(result) == 0)): return -1
	int id = expression_ast_add(tree, 'F', callee, -1)
	if (id < 0): return -1
	tree.value[id] = signature
	tree.high[id] = result
	tree.result_type[id] = 3
	if (result >= 0): tree.result_type[id] = type_value(result)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	# Replay postfix_expr's callee check in every mode.
	int event = expression_ast_add(tree, ast_warning, type, -1)
	if (event < 0): return -1
	tree.high[event] = 9
	int count = 0
	int previous = -1
	while (peek(c")") == 0):
		if ((arity >= 0) && (count >= arity)): return -1
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		if (ast_expression_data_value(tree.result_type[arg]) == 0): return -1
		if (ast_expression_prepare_value(tree, tree.result_type[arg], token_start_offset) == 0): return -1
		if (signature >= 0):
			int param = type_function_param_type(signature, count)
			if (ast_expression_data_value(param) == 0): return -1
			if (ast_expression_argument_compatible(tree, param, arg) == 0): return -1
			if (ast_expression_conversion(tree, c"call argument", -2, count, param, ast_expression_promoted_type(tree.result_type[arg]), arg) == 0): return -1
			if (type_is_string(param) && type_is_char_pointer(ast_expression_promoted_type(tree.result_type[arg]))):
				if (sym_probe(c"str_from_cstr") < 0): return -1
		if (previous < 0): tree.right[id] = arg
		else: tree.next_arg[previous] = arg
		previous = arg
		count = count + 1
		if (ast_expression_accept(tree, c",") == 0): break
		if (peek(c")")): return -1
	if ((arity >= 0) && (count != arity)): return -1
	if ((peek(c")") == 0) || (token_start_offset >= tree.end_offset)): return -1
	ast_expression_advance(tree)
	return id


# Pure UFCS lookup: local values, generators and C variadic imports do
# not participate. A record's prefixed method takes precedence over UFCS.
int ast_expression_ufcs_probe(char* name):
	int callee = sym_probe(name)
	if (callee < 0): return -1
	if ((table[callee + 1] == 'L') || (table[callee + 1] == 'A')): return -1
	if ((sym_num_args(callee) < 1) || sym_is_generator(callee) || (sym_variadic_fixed_args(callee) >= 0)): return -1
	return callee


int safe_check_requested();
int ast_expression_address_pointee(expression_ast* tree, int id);


int ast_expression_generic_call_bound(expression_ast* tree, int depth, int def, int receiver, int record);
int ast_expression_generic_infer_bound(expression_ast* tree, int depth, int def, int receiver, int record);


int ast_expression_method_call(expression_ast* tree, int receiver, int record, int depth):
	if ((nextc != '(') && (nextc != '[')): return -1
	# Generic method syntax lowers to a specialized call with the receiver
	# first. A record-prefixed ordinary definition keeps its precedence.
	int generic_def = -1
	int prefixed_symbol = -1
	if (record >= 0):
		int nominal = type_unqualified(record)
		if (type_is_safe_record(nominal)): nominal = type_record(nominal).alias_target
		char* prefix = strjoin(type_get_name(nominal), c"_")
		char* name = strjoin(prefix, token)
		free(prefix)
		prefixed_symbol = sym_probe(name)
		if ((nextc == '[') || (prefixed_symbol < 0)): generic_def = generic_def_lookup(name, 0)
		free(name)
	if ((generic_def < 0) && ((nextc == '[') || ((prefixed_symbol < 0) && (ast_expression_ufcs_probe(token) < 0)))): generic_def = generic_def_lookup(token, 0)
	if (generic_def >= 0):
		if (nextc == '['): return ast_expression_generic_call_bound(tree, depth, generic_def, receiver, record)
		return ast_expression_generic_infer_bound(tree, depth, generic_def, receiver, record)
	if (nextc == '['): return -1
	if ((record >= 0) && type_safe_kind(tree.result_type[receiver])): record = type_unqualified(record)
	int callee = -1
	int name_offset = -1
	if (record >= 0):
		char* prefix = strjoin(type_get_name(record), c"_")
		char* name = strjoin(prefix, token)
		free(prefix)
		callee = sym_probe(name)
		if (callee >= 0): name_offset = callee - strlen(name)
		free(name)
	if (callee < 0):
		callee = ast_expression_ufcs_probe(token)
		if (callee < 0): return -1
		if (record >= 0):
			int param = sym_param_type(callee, 0)
			if ((param < 0) || (type_get_pointer_level(param) != 1)): return -1
			if (type_canonical(type_lookup_previous_pointer(param)) != type_canonical(record)): return -1
		name_offset = callee - strlen(token)
	if (load_int(table + callee + 10) != 2): return -1
	int want = sym_param_type(callee, 0)
	if ((want < 0) || (ast_expression_data_value(want) == 0)): return -1
	int got = -1
	if (record >= 0):
		got = type_lookup_next_pointer(record)
		if ((got < 0) || (types_compatible_with_expression(want, got) == 0)): return -1
	else:
		if (ast_expression_data_value(tree.result_type[receiver]) == 0): return -1
		if (ast_expression_argument_compatible(tree, want, receiver) == 0): return -1
		got = ast_expression_promoted_type(tree.result_type[receiver])
	if (type_is_string(want) && type_is_char_pointer(got)):
		if (sym_probe(c"str_from_cstr") < 0): return -1
	int id = expression_ast_add(tree, 'z', -1, receiver)
	if (id < 0): return -1
	tree.symbol[id] = callee
	tree.value[id] = name_offset
	tree.call_receiver_type[id] = got
	ast_expression_advance(tree)
	# The receiver's check_call_argument (ufcs_call, the method sugar).
	# Call setup is emitted before it, so no literal note is current.
	if (ast_expression_conversion(tree, c"call argument", name_offset, 0, want, got, -1) == 0): return -1
	int call = ast_expression_call(tree, id, depth)
	if (call < 0): return -1
	# Checked method sugar must use the same ordered argument evaluation,
	# owner transfer and retained contract as its spelled-out direct call.
	# A value record contributes its address; pointer/scalar UFCS receivers
	# already have the argument representation the direct call expects.
	if (safe_check_requested()):
		int argument = receiver
		if ((record >= 0) && (type_get_pointer_level(tree.result_type[receiver]) == 0)):
			argument = expression_ast_add(tree, 'r', receiver, -1)
			if (argument < 0): return -1
			tree.result_type[argument] = type_value(got)
			tree.offset[argument] = tree.offset[receiver]
		tree.next_arg[argument] = tree.left[id]
		tree.left[id] = argument
		tree.right[id] = -1
		tree.op[id] = 'C'
	return call


# '&c' of a char renders as char*, as the streaming grammar's
# address_render_type decides: an explicit cast node gives the untyped
# address that type.
int ast_expression_address_render(expression_ast* tree, int id):
	if (tree.result_type[id] != 3): return id
	int pointee = ast_expression_address_pointee(tree, id)
	if ((pointee < 0) || (type_is_char(pointee) == 0)): return id
	int want = type_get_next_pointer(pointee)
	int cast_id = expression_ast_add(tree, 'K', id, -1)
	if (cast_id < 0): return -1
	tree.value[cast_id] = want
	tree.result_type[cast_id] = type_value(want)
	return cast_id


int ast_expression_print(expression_ast* tree, int depth):
	int newline = peek(c"println")
	int id = expression_ast_add(tree, 'P', -1, -1)
	if (id < 0): return -1
	tree.value[id] = newline
	tree.result_type[id] = type_value(0)
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	if (peek(c")")):
		if (newline == 0): return -1
	else:
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		arg = ast_expression_address_render(tree, arg)
		if (arg < 0): return -1
		int vc = value_class(ast_expression_promoted_type(tree.result_type[arg]))
		int helper = -1
		if (vc == VC_INT): helper = 0
		if ((vc == VC_CSTR) || (vc == VC_VAR)): helper = 1
		if (vc == VC_STRING): helper = 2
		if (vc == VC_F32): helper = 3
		if (vc == VC_CHAR): helper = 13
		if (vc == VC_LIST):
			int element = type_unqualified(type_list_element_type(type_unqualified(ast_expression_promoted_type(tree.result_type[arg]))))
			int kind = 3
			if (type_is_string(element)): kind = 4
			else if (type_is_char_pointer(element)): kind = 2
			else if (type_num_args(element) || type_float_kind(element) || type_is_map(element) || type_is_set(element) || type_is_list(element) || type_get_pointer_level(element)): return -1
			helper = 4
			tree.symbol[id] = kind
		if (helper < 0): return -1
		tree.left[id] = arg
		tree.high[id] = helper
	if ((peek(c")") == 0) || (token_start_offset >= tree.end_offset)): return -1
	ast_expression_advance(tree)
	return id


# Prelude calls keep argument order and runtime helper selection in the
# tree. Helper 21 is the polymorphic len operation (12 is strlen).
int ast_expression_prelude(expression_ast* tree, int helper, int depth):
	int id = expression_ast_add(tree, 'y', -1, -1)
	if (id < 0): return -1
	tree.value[id] = helper
	tree.high[id] = 0
	tree.result_type[id] = type_value(type_lookup(c"int"))
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int count = 1
	if ((helper == 6) || (helper == 7) || (helper == 8) || (helper == 16) || (helper == 17)): count = 0
	if ((helper == 9) || (helper == 10) || (helper == 19)): count = 2
	int previous = -1
	int i = 0
	while (i < count):
		if (i && (ast_expression_accept(tree, c",") == 0)): return -1
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		if (ast_expression_data_value(tree.result_type[arg]) == 0): return -1
		if (ast_expression_prepare_value(tree, tree.result_type[arg], token_start_offset) == 0): return -1
		int got = ast_expression_promoted_type(tree.result_type[arg])
		int t = type_unqualified(got)
		if ((helper == 9) || (helper == 10) || (helper == 11) || ((helper == 18) && i)):
			if (value_class_is_int_like(value_class(got)) == 0): return -1
		else if ((helper == 14) || (helper == 15)):
			if (type_is_list(t) == 0): return -1
			if (value_class_is_int_like(value_class(type_list_element_type(t))) == 0): return -1
		else if (helper == 21):
			if (type_is_char_pointer(t)): tree.high[id] = 12
			else if ((type_is_list(t) || type_is_map(t) || type_is_set(t) || type_is_buffer(t)) == 0): return -1
		else if (helper == 20):
			if ((got == 3) || (got == 4) || (type_get_kind(type_canonical(t)) != type_kind_enum)): return -1
			tree.high[id] = type_canonical(t)
		else if (helper == 18):
			int kind = prelude_text_kind(got)
			if (kind == 0): return -1
			tree.high[id] = kind == 3
			if (peek(c",")): count = 2
		else if (helper == 19):
			int kind = 0
			if (i): kind = prelude_text_kind(got)
			else if (type_is_list(t)): kind = prelude_text_kind(type_list_element_type(t))
			if (kind == 0): return -1
			tree.high[id] = tree.high[id] | ((kind == 3) << i)
		if (previous < 0): tree.left[id] = arg
		else: tree.next_arg[previous] = arg
		previous = arg
		i = i + 1
	if ((peek(c")") == 0) || (token_start_offset >= tree.end_offset)): return -1
	int result = type_lookup(c"int")
	if (helper == 6): result = string_type
	if ((helper == 7) || (helper == 16) || (helper == 17) || (helper == 18) || (helper == 19) || (helper == 20)):
		result = type_lookup_pointer(c"char", 1)
		if (result < 0): return -1
	if ((helper == 8) || (helper == 16) || (helper == 17) || (helper == 18)):
		result = ast_expression_composite_type(tree, type_kind_list, result, -1, token_start_offset)
		if (result < 0): return -1
	tree.result_type[id] = type_value(result)
	ast_expression_advance(tree)
	return id


int ast_expression_named_type(expression_ast* tree, int scalar, int depth);
int ast_expression_generic_record(expression_ast* tree, int depth);
# Set when a probe declined at a generic record application with no
# instance yet ('new Pair[char](...)' before any declaration names it).
int ast_generic_record_missing
int ast_generic_record_retry


# Descriptor validation is pure: unsupported fields decline before the
# committed emitter writes a blob or initializes the lazy codec runtime.
int ast_expression_json_type(int t, int depth):
	if (depth > 96): return 0
	t = type_unqualified(t)
	if (type_is_string(t) || type_is_char_pointer(t)): return 1
	if (type_is_list(t)): return ast_expression_json_type(type_list_element_type(t), depth + 1)
	if (type_is_map(t)):
		if (hash_key_kind_for_type(type_map_key_type(t)) == 1): return 0
		return ast_expression_json_type(type_map_value_type(t), depth + 1)
	if (type_is_set(t) || type_is_array(t) || type_is_slice(t) || type_get_pointer_level(t)): return 0
	int kind = type_float_kind(t)
	if (kind): return ((kind == 1) && (type_get_size(t) == 4)) || ((kind == 2) && (word_size == 8))
	if (type_get_kind(t) == type_kind_union): return 0
	int fields = type_num_args(t)
	if (fields):
		for i in range(fields):
			if (ast_expression_json_type(type_get_field_type_at(t, i), depth + 1) == 0): return 0
		return 1
	if (t == type_unqualified(bool_type)): return 1
	int size = type_get_size(t)
	return (size == 1) || (size == 2) || (size == 4) || (size == 8)


int ast_expression_json(expression_ast* tree, int depth):
	int decode = peek(c"from_json")
	int json = type_lookup(c"json_value")
	if (json < 0): return -1
	int id = expression_ast_add(tree, 'x', -1, -1)
	if (id < 0): return -1
	tree.value[id] = decode
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int t = -1
	if (decode):
		t = ast_expression_named_type(tree, 0, depth + 1)
		if (t < 0): return -1
		t = type_unqualified(t)
		if ((type_num_args(t) == 0) || type_get_pointer_level(t) || (type_get_kind(t) == type_kind_union)): return -1
		if (ast_expression_accept(tree, c",") == 0): return -1
	int arg = ast_expression_assignment(tree, depth + 1)
	if ((arg < 0) || (peek(c")") == 0)): return -1
	if (ast_expression_data_value(tree.result_type[arg]) == 0): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[arg], token_start_offset) == 0): return -1
	int got = ast_expression_promoted_type(tree.result_type[arg])
	if (decode == 0):
		t = type_unqualified(got)
		if (type_get_pointer_level(t) == 1):
			int base = type_lookup_previous_pointer(t)
			if ((base >= 0) && (type_num_args(base) > 0)): t = type_unqualified(base)
		if ((type_num_args(t) == 0) || (type_get_kind(t) == type_kind_union)): return -1
	if (ast_expression_json_type(t, 0) == 0): return -1
	int result = ast_expression_pointer_type(tree, json, token_start_offset)
	if (result < 0): return -1
	if (decode):
		if (types_compatible_with_expression(result, got) == 0): return -1
		result = ast_expression_pointer_type(tree, t, token_start_offset)
		if (result < 0): return -1
	tree.left[id] = arg
	tree.high[id] = t
	tree.result_type[id] = type_value(result)
	if (ast_expression_accept(tree, c")") == 0): return -1
	return id


# Walk message definitions without filling the descriptor cache. A local
# visited set accepts cycles and catches undefined forward declarations.
int ast_expression_protobuf_type(int t):
	int[400] pending
	pending[0] = type_canonical(type_unqualified(t))
	int count = 1
	int at = 0
	while (at < count):
		int current = pending[at]
		char* info = protobuf_message_info(current)
		if ((info == 0) || (load_int(info) < 0)): return 0
		int fields = load_int(info)
		for i in range(fields):
			int kind = load_int(info + 8 + i * 12)
			int element = load_int(info + 12 + i * 12)
			if ((kind == protobuf_kind_message) || (element == protobuf_kind_message)):
				int nested = protobuf_field_message_type(type_get_field_type_at(current, i), kind)
				if (nested < 0): return 0
				nested = type_canonical(type_unqualified(nested))
				int found = 0
				for j in range(count):
					if (pending[j] == nested): found = 1
				if (found == 0):
					if (count == 400): return 0
					pending[count] = nested
					count = count + 1
		at = at + 1
	return 1


# Codec node kinds 2/3/4/5 are protobuf encode, decode-bytes, decode-data
# and descriptor address; 0/1 remain JSON encode/decode.
int ast_expression_protobuf(expression_ast* tree, int kind, int depth):
	int bytes = type_lookup(c"pb_bytes")
	int descriptor = type_lookup(c"pb_message_desc")
	if ((bytes < 0) || (descriptor < 0)): return -1
	int id = expression_ast_add(tree, 'x', -1, -1)
	if (id < 0): return -1
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int t = -1
	if (kind != 2):
		t = ast_expression_named_type(tree, 0, depth + 1)
		if ((t < 0) || (protobuf_is_message(t) == 0)): return -1
		t = type_unqualified(t)
		if ((kind != 5) && (ast_expression_accept(tree, c",") == 0)): return -1
	if (kind != 5):
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		if (ast_expression_data_value(tree.result_type[arg]) == 0): return -1
		if (ast_expression_prepare_value(tree, tree.result_type[arg], token_start_offset) == 0): return -1
		int got = ast_expression_promoted_type(tree.result_type[arg])
		tree.left[id] = arg
		if (kind == 2):
			t = type_unqualified(got)
			if (type_get_pointer_level(t) == 1):
				int base = type_lookup_previous_pointer(t)
				if ((base >= 0) && protobuf_is_message(base)): t = base
			if (protobuf_is_message(t) == 0): return -1
		else:
			int want = -1
			if (ast_expression_accept(tree, c",")):
				kind = 4
				want = ast_expression_pointer_type(tree, type_lookup(c"char"), token_start_offset)
				if ((want < 0) || (types_compatible_with_expression(want, got) == 0)): return -1
				int length = ast_expression_assignment(tree, depth + 1)
				if (length < 0): return -1
				if (ast_expression_data_value(tree.result_type[length]) == 0): return -1
				if (ast_expression_prepare_value(tree, tree.result_type[length], token_start_offset) == 0): return -1
				tree.right[id] = length
			else:
				want = ast_expression_pointer_type(tree, bytes, token_start_offset)
				if ((want < 0) || (types_compatible_with_expression(want, got) == 0)): return -1
	if ((peek(c")") == 0) || (ast_expression_protobuf_type(t) == 0)): return -1
	if ((kind == 2) && (sym_probe(c"pb_to_bytes") < 0)): return -1
	if ((kind == 3) && (sym_probe(c"pb_from_bytes") < 0)): return -1
	if ((kind == 4) && (sym_probe(c"pb_from_data") < 0)): return -1
	int result = t
	if (kind == 2): result = bytes
	if (kind == 5): result = descriptor
	result = ast_expression_pointer_type(tree, result, token_start_offset)
	if (result < 0): return -1
	tree.value[id] = kind
	tree.high[id] = t
	tree.result_type[id] = type_value(result)
	if (ast_expression_accept(tree, c")") == 0): return -1
	return id


# Bind captured signature syntax against explicit type arguments. Derived
# container/slice and pointer records are staged at the closing bracket;
# generic struct applications still require an existing instantiation.
int ast_expression_bind_generic_type(expression_ast* tree, int id, generic_type_ast* node):
	int type = -1
	int def = tree.value[id]
	int argument = tree.right[id]
	int i = 0
	while (argument >= 0):
		if (strcmp(node.name, generic_def_param_name(def, i)) == 0): type = tree.value[argument]
		argument = tree.next_arg[argument]
		i = i + 1
	if (node.application == 2):
		int element = ast_expression_bind_generic_type(tree, id, node.first)
		if (element < 0): return -1
		type = ast_expression_composite_type(tree, type_kind_slice, element, -1, tree.generic_offset[id])
	else if (node.application == 1):
		int shape_def = generic_def_lookup(node.name, 1)
		if (shape_def < 0): return -1
		int[8] arguments
		int count = 0
		generic_type_ast* argument = node.first
		while (argument != 0):
			if (count == generic_max_params): return -1
			int bound = ast_expression_bind_generic_type(tree, id, argument)
			if (bound < 0): return -1
			arguments[count] = bound
			count = count + 1
			argument = argument.next
		if (count != generic_def_param_count(shape_def)): return -1
		char* name = generic_mangle(node.name, cast(int, &arguments[0]), count)
		type = type_lookup(name)
		free(name)
	else if (node.first != 0):
		int first = ast_expression_bind_generic_type(tree, id, node.first)
		if (first < 0): return -1
		if (strcmp(node.name, c"map") == 0):
			int second = ast_expression_bind_generic_type(tree, id, node.second)
			if (second < 0): return -1
			type = ast_expression_checked_composite_type(tree, type_kind_map, first, second, tree.generic_offset[id])
		else if (strcmp(node.name, c"set") == 0): type = ast_expression_checked_composite_type(tree, type_kind_set, first, -1, tree.generic_offset[id])
		else: type = ast_expression_checked_composite_type(tree, type_kind_list, first, -1, tree.generic_offset[id])
	else if (type < 0): type = type_lookup(node.name)
	if (type < 0): return -1
	int base = type_unqualified(type)
	if ((word_size != 8) && ((base == float64_type) || (base == int64_type) || (base == uint64_type))): return -1
	for j in range(node.stars):
		type = ast_expression_pointer_type(tree, type, tree.generic_offset[id])
		if (type < 0): return -1
	if (node.safety):
		if (type_is_array(type) || type_is_gpu_pointer(type)): return -1
		int lifetime = -1
		if (node.lifetime != 0):
			int length = strlen(node.lifetime) + 1
			expression_ast_type_names_reserve(tree, length)
			lifetime = tree.type_names_used
			strcpy(tree.type_names + lifetime, node.lifetime)
			tree.type_names_used = tree.type_names_used + length
		type = ast_expression_safe_shape_type(tree, type, node.safety, lifetime, tree.generic_offset[id])
	return type


int ast_expression_generic_same(expression_ast* tree, int first, int second):
	if (tree.value[first] != tree.value[second]): return 0
	int a = tree.right[first]
	int b = tree.right[second]
	while ((a >= 0) && (b >= 0)):
		if (type_canonical(tree.value[a]) != type_canonical(tree.value[b])): return 0
		a = tree.next_arg[a]
		b = tree.next_arg[b]
	return a == b


int ast_expression_generic_parameter(expression_ast* tree, int id, int index):
	if (tree.symbol[id] >= 0): return sym_param_type(tree.symbol[id], index)
	int parameter = tree.generic_parameters[id]
	if (parameter < 0): return type_function_param_type(tree.generic_signature[id], index)
	for i in range(index): parameter = tree.next_arg[parameter]
	return tree.value[parameter]


# Explicit and inferred calls share signature binding and reservation;
# their argument evaluation and callee placement remain distinct.
int ast_expression_generic_resolve(expression_ast* tree, int id, int args, int count):
	int def = tree.value[id]
	char* mangled = generic_mangle(generic_def_name(def), args, count)
	int sym = sym_probe(mangled)
	int inst = generic_inst_lookup(mangled)
	free(mangled)
	tree.symbol[id] = sym
	int arity = -1
	int result = -1
	if (sym >= 0):
		arity = sym_num_args(sym)
		result = load_int(table + sym + 6)
	else:
		int signature = -1
		if (inst >= 0): signature = generic_insts[inst].signature
		if (signature >= 0):
			tree.generic_signature[id] = signature
			arity = type_function_param_count(signature)
			result = type_function_return(signature)
		else:
			# A nested inferred call resolves before its outer node, even
			# though its arena index is later. Share any completed signature.
			for previous in range(tree.count):
				if (previous == id): continue
				if (((tree.op[previous] == 'G') || (tree.op[previous] == 'W')) && (tree.generic_signature[previous] >= 0) && ast_expression_generic_same(tree, previous, id)):
					tree.generic_signature[id] = tree.generic_signature[previous]
					tree.generic_parameters[id] = tree.generic_parameters[previous]
					arity = tree.generic_arity[previous]
					result = tree.high[previous]
			if (tree.generic_signature[id] < 0):
				generic_signature_ast* syntax = generic_defs[def].signature_ast
				if ((syntax == 0) || tree.pending_buffer_types): return -1
				arity = syntax.count
				if (arity > 10): return -1
				result = ast_expression_bind_generic_type(tree, id, syntax.result)
				if (result < 0): return -1
				generic_type_ast* parameter = syntax.parameters
				int tail = -1
				while (parameter != 0):
					int type = ast_expression_bind_generic_type(tree, id, parameter)
					if (type < 0): return -1
					int bound = expression_ast_add(tree, 'g', -1, -1)
					if (bound < 0): return -1
					tree.value[bound] = type
					if (tail < 0): tree.generic_parameters[id] = bound
					else: tree.next_arg[tail] = bound
					tail = bound
					parameter = parameter.next
				tree.generic_signature[id] = ast_expression_reserve_signature(tree, id, result, arity)
				if (tree.generic_signature[id] < 0): return -1
	if ((arity < 0) || (arity > 10)): return -1
	if ((result != 0) && (ast_expression_data_value(result) == 0)): return -1
	tree.high[id] = result
	tree.generic_arity[id] = arity
	tree.result_type[id] = type_value(result)
	return arity


int ast_expression_generic_call_bound(expression_ast* tree, int depth, int def, int receiver, int record):
	if (nextc != '['): return -1
	int id = expression_ast_add(tree, 'G', -1, -1)
	if (id < 0): return -1
	tree.value[id] = def
	tree.generic_parameters[id] = -1
	tree.generic_signature[id] = -1
	tree.generic_instance[id] = -1
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"[") == 0): return -1
	int[8] types
	int count = 0
	int tail = -1
	while (1):
		if (count == generic_max_params): return -1
		int type = ast_expression_named_type(tree, 0, depth + 1)
		if (type < 0): return -1
		int argument = expression_ast_add(tree, 'g', -1, -1)
		if (argument < 0): return -1
		tree.value[argument] = type
		if (tail < 0): tree.right[id] = argument
		else: tree.next_arg[tail] = argument
		tail = argument
		types[count] = type
		count = count + 1
		if (ast_expression_accept(tree, c",") == 0): break
	if ((peek(c"]") == 0) || (count != generic_def_param_count(def))): return -1
	tree.generic_offset[id] = token_start_offset
	int arity = ast_expression_generic_resolve(tree, id, cast(int, &types[0]), count)
	if (arity < 0): return -1
	ast_expression_advance(tree)
	if (token_newline || (peek(c"(") == 0)):
		if (receiver >= 0): return -1
		tree.op[id] = ast_generic_reference
		tree.result_type[id] = 4
		return id
	ast_expression_accept(tree, c"(")
	count = 0
	tail = -1
	if (receiver >= 0):
		if (arity < 1): return -1
		int want = ast_expression_generic_parameter(tree, id, 0)
		int got = tree.result_type[receiver]
		if ((record >= 0) && (type_get_pointer_level(want) == 1) && (type_get_pointer_level(got) == 0)):
			int address_type = ast_expression_pointer_type(tree, type_real(got), tree.offset[receiver])
			if (address_type < 0): return -1
			int address = expression_ast_add(tree, 'r', receiver, -1)
			if (address < 0): return -1
			tree.result_type[address] = type_value(address_type)
			tree.offset[address] = tree.offset[receiver]
			receiver = address
		if (ast_expression_data_value(want) == 0): return -1
		if (ast_expression_argument_compatible(tree, want, receiver) == 0): return -1
		if (ast_expression_conversion(tree, c"call argument", -3 - id, 0, want, ast_expression_promoted_type(tree.result_type[receiver]), receiver) == 0): return -1
		tree.left[id] = receiver
		tail = receiver
		count = 1
	while (peek(c")") == 0):
		if (count >= arity): return -1
		int want = ast_expression_generic_parameter(tree, id, count)
		if (ast_expression_data_value(want) == 0): return -1
		int argument = ast_expression_assignment(tree, depth + 1)
		if (argument < 0): return -1
		if (ast_expression_data_value(tree.result_type[argument]) == 0): return -1
		if (ast_expression_argument_compatible(tree, want, argument) == 0): return -1
		if (ast_expression_conversion(tree, c"call argument", -3 - id, count, want, ast_expression_promoted_type(tree.result_type[argument]), argument) == 0): return -1
		if (type_is_string(want) && type_is_char_pointer(ast_expression_promoted_type(tree.result_type[argument]))):
			if (sym_probe(c"str_from_cstr") < 0): return -1
		if (tail < 0): tree.left[id] = argument
		else: tree.next_arg[tail] = argument
		tail = argument
		count = count + 1
		if (ast_expression_accept(tree, c",") == 0): break
		if (peek(c")")): return -1
	if ((count != arity) || (ast_expression_accept(tree, c")") == 0)): return -1
	return id


int ast_expression_generic_call(expression_ast* tree, int depth):
	return ast_expression_generic_call_bound(tree, depth, generic_def_lookup(token, 0), -1, -1)


# A captured concrete pointer parameter need not have been interned yet.
# Stage its ordinary shape transactionally before receiver inference.
int ast_expression_generic_shape(expression_ast* tree, int def, generic_type_ast* node, int* data):
	int kind = generic_infer_ast_shape(def, node, data)
	if (kind != -3): return kind
	if ((node == 0) || node.application || (node.first != 0) || (node.stars == 0)): return -3
	int type = type_lookup(node.name)
	if (type < 0): return -3
	int base = type_unqualified(type)
	if ((word_size != 8) && ((base == float64_type) || (base == int64_type) || (base == uint64_type))): return -3
	for i in range(node.stars):
		type = ast_expression_pointer_type(tree, type, token_start_offset)
		if (type < 0): return -3
	*data = type
	return -1


# Inference over captured signatures is transactional. Each value
# argument records the coercion performed at its own binding point, rather
# than re-coercing it against the final signature after all arguments.
int ast_expression_generic_infer_bound(expression_ast* tree, int depth, int def, int receiver, int record):
	if (nextc != '('): return -1
	generic_signature_ast* syntax = generic_defs[def].signature_ast
	if ((syntax == 0) || (syntax.count > 10)): return -1
	int data = 0
	if (ast_expression_generic_shape(tree, def, syntax.result, &data) == -3): return -1
	int[10] kinds
	int[10] shapes
	# Invert only the admitted borrowed record/slice wrapper. The
	# final concrete signature still checks access and lifetime effects.
	int[10] borrowed_shapes
	# An opaque 'Name[T]*' parameter binds T from its argument's instance.
	int[10] applications
	generic_type_ast* parameter = syntax.parameters
	int count = 0
	while (parameter != 0):
		int kind = ast_expression_generic_shape(tree, def, parameter, &data)
		if ((kind == -3) || (count == 10)): return -1
		borrowed_shapes[count] = 0
		applications[count] = 0
		if ((kind == -2) && (parameter.application == 1)):
			applications[count] = cast(int, parameter)
			# 'ref[a] View[T]': a borrowed generic record value binds T
			# from its underlying instance, like a borrowed whole 'T'
			if ((parameter.stars == 0) && ((parameter.safety == 2) || (parameter.safety == 3))): borrowed_shapes[count] = 3
		if ((parameter.safety == 2) || (parameter.safety == 3)):
			if ((kind >= 0) && (parameter.stars == 0)):
				borrowed_shapes[count] = 1
			else if ((parameter.application == 2) && (parameter.first != 0)):
				int element_depth = 0
				int element_kind = generic_infer_ast_shape(def, parameter.first, &element_depth)
				if ((element_kind >= 0) && (element_depth == 0)):
					kind = element_kind
					data = 0
					borrowed_shapes[count] = 2
		kinds[count] = kind
		shapes[count] = data
		count = count + 1
		parameter = parameter.next
	if ((receiver >= 0) && (syntax.count == 0)): return -1
	if ((receiver >= 0) && (record >= 0) && ((syntax.parameters.stars == 1) || ((kinds[0] == -1) && (type_get_pointer_level(shapes[0]) == 1))) && (type_get_pointer_level(tree.result_type[receiver]) == 0)):
		int address_type = ast_expression_pointer_type(tree, type_real(tree.result_type[receiver]), tree.offset[receiver])
		if (address_type < 0): return -1
		int address = expression_ast_add(tree, 'r', receiver, -1)
		if (address < 0): return -1
		tree.result_type[address] = type_value(address_type)
		tree.offset[address] = tree.offset[receiver]
		receiver = address
	int id = expression_ast_add(tree, 'W', -1, -1)
	if (id < 0): return -1
	tree.value[id] = def
	tree.generic_parameters[id] = -1
	tree.generic_signature[id] = -1
	tree.generic_instance[id] = -1
	tree.generic_arity[id] = -1
	int[8] types
	int arity = generic_def_param_count(def)
	for i in range(arity): types[i] = -1
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	count = 0
	int tail = -1
	while ((receiver >= 0) || (peek(c")") == 0)):
		if (count >= syntax.count): return -1
		int receiver_argument = receiver >= 0
		int argument = receiver
		if (receiver_argument): receiver = -1
		else: argument = ast_expression_assignment(tree, depth + 1)
		if (argument < 0): return -1
		int type = tree.result_type[argument]
		if (ast_expression_data_value(type) == 0): return -1
		if (ast_expression_prepare_value(tree, type, token_start_offset) == 0): return -1
		int got = ast_expression_promoted_type(type)
		tree.infer_coercion[argument] = 0
		tree.infer_want[argument] = -1
		int kind = kinds[count]
		if (kind >= 0):
			int bound = types[kind]
			if ((got == 3) && (shapes[count] == 0)):
				if (bound < 0): types[kind] = type_lookup(c"int")
				else:
					tree.infer_coercion[argument] = 1
					tree.infer_want[argument] = bound
			else:
				if (got == 4): return -1
				int inferred = got
				if (borrowed_shapes[count] == 1):
					if (type_is_safe_record(got) == 0): return -1
					inferred = type_record(type_unqualified(got)).alias_target
				else if (borrowed_shapes[count] == 2):
					if (type_is_safe_slice(got)): inferred = type_get_element_type(got)
					else if (type_is_array(type_real(type))): inferred = type_get_element_type(type_real(type))
					else: return -1
				else if ((got == string_value_type) || (got == string_literal_type)): inferred = string_type
				else if (got == var_value_type): inferred = var_type
				else if (got == float32_value_type): inferred = float32_type
				else if (got == float64_value_type): inferred = float64_type
				else if (type_get_kind(got) == type_kind_slice_value):
					inferred = ast_expression_composite_type(tree, type_kind_slice, type_get_element_type(got), -1, token_start_offset)
					if (inferred < 0): return -1
				for level in range(shapes[count]):
					if (type_get_pointer_level(inferred) == 0): return -1
					# A shared pointee's const record is not needed here (the
					# result is unqualified below) and must not be pushed
					# mid-probe, where it would shift the reserved signature.
					if (type_safe_kind(inferred) == 2): inferred = type_safe_target(inferred)
					inferred = type_lookup_previous_pointer(inferred)
					if (inferred < 0): return -1
				inferred = type_unqualified(inferred)
				if ((bound >= 0) && (bound != inferred)): return -1
				types[kind] = inferred
		else if (applications[count]):
			int applied = got
			if (borrowed_shapes[count] == 3):
				if (type_is_safe_record(got) == 0): return -1
				applied = type_record(type_unqualified(got)).alias_target
			if (generic_infer_bind_application(def, cast(generic_type_ast*, applications[count]), applied, cast(char*, &types[0])) == 0): return -1
		else if (kind == -1):
			int want = shapes[count]
			if (ast_expression_data_value(want) == 0): return -1
			if (ast_expression_argument_compatible(tree, want, argument) == 0): return -1
			if (type_is_string(want) && type_is_char_pointer(got)):
				if (sym_probe(c"str_from_cstr") < 0): return -1
			tree.infer_coercion[argument] = 2
			tree.infer_want[argument] = want
		if (tail < 0): tree.left[id] = argument
		else: tree.next_arg[tail] = argument
		tail = argument
		count = count + 1
		if (receiver_argument): continue
		if (ast_expression_accept(tree, c",") == 0): break
		if (peek(c")")): return -1
	if ((count != syntax.count) || (peek(c")") == 0)): return -1
	tail = -1
	for i in range(arity):
		if (types[i] < 0): return -1
		int argument = expression_ast_add(tree, 'g', -1, -1)
		if (argument < 0): return -1
		tree.value[argument] = types[i]
		if (tail < 0): tree.right[id] = argument
		else: tree.next_arg[tail] = argument
		tail = argument
	tree.generic_offset[id] = token_start_offset
	if (ast_expression_generic_resolve(tree, id, cast(int, &types[0]), arity) != count): return -1
	int argument = tree.left[id]
	for i in range(count):
		if ((kinds[i] == -2) || borrowed_shapes[i]):
			int want = ast_expression_generic_parameter(tree, id, i)
			if (ast_expression_argument_compatible(tree, want, argument) == 0): return -1
			# generic_call_infer_expr's post-binding check_call_argument;
			# the pushed arguments leave no literal note current
			if (ast_expression_conversion(tree, c"call argument", -3 - id, i, want, ast_expression_promoted_type(tree.result_type[argument]), -1) == 0): return -1
			if (borrowed_shapes[i]):
				tree.infer_coercion[argument] = 2
				tree.infer_want[argument] = want
		argument = tree.next_arg[argument]
	ast_expression_advance(tree)
	return id


int ast_expression_generic_infer(expression_ast* tree, int depth):
	return ast_expression_generic_infer_bound(tree, depth, generic_def_lookup(token, 0), -1, -1)


# All speculative records have been removed before this runs. Ordinary
# instantiation commits its signature at the original closing bracket;
# the reserved slot verifies that no hidden registration reordered it.
void ast_expression_commit_generic(expression_ast* tree, int id):
	int count = generic_def_param_count(tree.value[id])
	int args = cast(int, malloc(count * __word_size__))
	int argument = tree.right[id]
	for i in range(count):
		save_ptr(args + i * __word_size__, tree.value[argument])
		argument = tree.next_arg[argument]
	char* mangled = generic_mangle(generic_def_name(tree.value[id]), args, count)
	int sym = sym_lookup(mangled)
	if (sym >= 0):
		assert1(sym == tree.symbol[id])
		strcpy(last_identifier, mangled)
		free(mangled)
		free(cast(char*, args))
		return
	int inst = generic_inst_intern(tree.value[id], args, count, mangled)
	int signature = generic_inst_signature(inst)
	assert1(signature == tree.generic_signature[id])
	tree.generic_instance[id] = inst


int ast_expression_container_literal(expression_ast* tree, int depth):
	int type = ast_expression_named_type(tree, 0, depth + 1)
	if (type < 0): return -1
	if (ast_expression_accept(tree, c"{") == 0): return -1
	int map = type_is_map(type)
	int list = type_is_list(type)
	if ((map || list || type_is_set(type)) == 0): return -1
	char* create = c"__w_set_new"
	if (map): create = c"__w_map_new"
	if (list): create = c"__w_list_new"
	if (sym_probe(create) < 0): return -1
	int id = expression_ast_add(tree, 'O', -1, -1)
	if (id < 0): return -1
	tree.value[id] = type
	tree.result_type[id] = type_value(type)
	int tail = -1
	while (peek(c"}") == 0):
		int first_type = type_set_key_type(type)
		if (map): first_type = type_map_key_type(type)
		if (list): first_type = type_list_element_type(type)
		int first = ast_expression_assignment(tree, depth + 1)
		if (first < 0): return -1
		if (ast_expression_data_value(tree.result_type[first]) == 0): return -1
		char* context = c"set literal key"
		if (map): context = c"map literal key"
		if (list): context = c"list literal element"
		if (ast_expression_checked_argument(tree, context, first_type, first) == 0): return -1
		int second = -1
		int bytes = 0
		char* helper = c"__w_set_add"
		if (list):
			helper = c"__w_list_push"
			if (ast_expression_record_value(first_type) && ast_expression_record_value(tree.result_type[first])):
				helper = c"__w_list_push_bytes"
				bytes = 1
		if (map):
			if (ast_expression_accept(tree, c":") == 0): return -1
			second = ast_expression_assignment(tree, depth + 1)
			if (second < 0): return -1
			if (ast_expression_data_value(tree.result_type[second]) == 0): return -1
			int second_type = type_map_value_type(type)
			if (ast_expression_checked_argument(tree, c"map literal value", second_type, second) == 0): return -1
			helper = c"__w_map_set"
			if (ast_expression_record_value(second_type) && ast_expression_record_value(tree.result_type[second])):
				helper = c"__w_map_set_bytes"
				bytes = 1
		if (sym_probe(helper) < 0): return -1
		int entry = expression_ast_add(tree, 'e', first, second)
		if (entry < 0): return -1
		tree.value[entry] = bytes
		if (tail < 0): tree.left[id] = entry
		else: tree.next_arg[tail] = entry
		tail = entry
		if (ast_expression_accept(tree, c",") == 0): break
	if (ast_expression_accept(tree, c"}") == 0): return -1
	return id


# Current token is '(' after a resolved ordinary type name. Field nodes
# retain source order even when named arguments select different fields.
int ast_expression_constructor(expression_ast* tree, int base, int heap, int depth):
	if (heap && (sym_probe(c"malloc") < 0)): return -1
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int id = expression_ast_add(tree, 'D', -1, -1)
	if (id < 0): return -1
	tree.value[id] = base
	tree.high[id] = heap
	int named = is_ident_start_byte(token[0]) && (nextc == ':')
	tree.symbol[id] = named
	int count = 0
	int tail = -1
	while (peek(c")") == 0):
		int field = count
		int has_name = is_ident_start_byte(token[0]) && (nextc == ':')
		if (has_name != named): return -1
		if (named):
			field = type_get_arg(base, token)
			if (field < 0): return -1
			ast_expression_advance(tree)
			if (ast_expression_accept(tree, c":") == 0): return -1
		if (field >= type_num_args(base)): return -1
		int want = type_get_field_type_at(base, field)
		if (type_has_array_field(want)): return -1
		int argument = ast_expression_assignment(tree, depth + 1)
		if (argument < 0): return -1
		if (ast_expression_data_value(tree.result_type[argument]) == 0): return -1
		if (ast_expression_argument_compatible(tree, want, argument) == 0): return -1
		int entry = expression_ast_add(tree, 'u', argument, -1)
		if (entry < 0): return -1
		tree.value[entry] = field
		if (tail < 0): tree.left[id] = entry
		else: tree.next_arg[tail] = entry
		tail = entry
		count = count + 1
		if (ast_expression_accept(tree, c",") == 0): break
		if (peek(c")")): return -1
	if (peek(c")") == 0): return -1
	if ((count > 0) && (named == 0) && (count != type_num_args(base))): return -1
	int result = base
	if (heap): result = ast_expression_pointer_type(tree, base, token_start_offset)
	if (result < 0): return -1
	tree.result_type[id] = type_value(result)
	ast_expression_advance(tree)
	return id


# Limb and bit intrinsics retain ordered operands and their coercion types.
# A third output-pointer operand registers its pointer before parsing it,
# matching the streaming intrinsic's type-registration order.
int ast_expression_integer_intrinsic(expression_ast* tree, int kind, int depth):
	int id = expression_ast_add(tree, 'Q', -1, -1)
	if (id < 0): return -1
	int integer = type_lookup(c"int")
	tree.value[id] = kind
	tree.high[id] = integer
	tree.result_type[id] = type_value(integer)
	int count = 2
	if ((kind == 2) || (kind == 3)): count = 3
	if (kind >= 7): count = 1
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int tail = -1
	for i in range(count):
		if (i && (ast_expression_accept(tree, c",") == 0)): return -1
		int want = integer
		if (i == 2):
			want = ast_expression_pointer_type(tree, integer, token_start_offset)
			if (want < 0): return -1
			tree.symbol[id] = want
		int argument = ast_expression_assignment(tree, depth + 1)
		if (argument < 0): return -1
		if (ast_expression_data_value(tree.result_type[argument]) == 0): return -1
		char* name = limb_builtin_name(kind)
		if (kind > 3): name = bit_builtin_name(kind - 3)
		if (ast_expression_intrinsic_argument(tree, name, i, want, argument) == 0): return -1
		if (tail < 0): tree.left[id] = argument
		else: tree.next_arg[tail] = argument
		tail = argument
	if (ast_expression_accept(tree, c")") == 0): return -1
	return id


# Device-only intrinsics retain their operands and static shared size.
# Kinds 1..4 read indices, 5/6 are exp/log, 7/8 shared memory/barrier.
int ast_expression_device_builtin(expression_ast* tree, int kind, int depth):
	int id = expression_ast_add(tree, ast_device_builtin, -1, -1)
	if (id < 0): return -1
	tree.value[id] = kind
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	if ((kind == 5) || (kind == 6)):
		int child = ast_expression_assignment(tree, depth + 1)
		if (child < 0): return -1
		if (ast_expression_scalar_value(tree.result_type[child]) == 0): return -1
		if (ast_expression_argument_compatible(tree, float32_type, child) == 0): return -1
		tree.left[id] = child
		tree.result_type[id] = float32_value_type
	if (kind == 7):
		int n = 0
		int i = 0
		if ((token[0] < '0') || (token[0] > '9')): return -1
		while (token[i]):
			if ((token[i] < '0') || (token[i] > '9')): return -1
			n = n * 10 + token[i] - '0'
			if (n > 12288): return -1
			i = i + 1
		if (n == 0): return -1
		tree.high[id] = n
		ast_expression_advance(tree)
		int pointer = ast_expression_pointer_type(tree, float_type, token_start_offset)
		if (pointer < 0): return -1
		tree.result_type[id] = type_value(pointer)
	if (kind == 8): tree.result_type[id] = type_value(type_lookup(c"int"))
	if (ast_expression_accept(tree, c")") == 0): return -1
	return id


int ast_expression_device_atomic(expression_ast* tree, int kind, int depth):
	if (kind >= 4): return -1
	int id = expression_ast_add(tree, 'k', -1, -1)
	if (id < 0): return -1
	tree.value[id] = kind
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int pointer = ast_expression_assignment(tree, depth + 1)
	if (pointer < 0): return -1
	int got = ast_expression_promoted_type(tree.result_type[pointer])
	int t = type_unqualified(got)
	if (type_get_pointer_level(t) != 1): return -1
	int pointee = type_lookup_previous_pointer(t)
	if (pointee < 0): return -1
	pointee = type_unqualified(pointee)
	int integer = type_lookup(c"int")
	if ((pointee != integer) && (pointee != float32_type)): return -1
	if ((pointee == float32_type) && (kind != 1)): return -1
	tree.left[id] = pointer
	tree.symbol[id] = got
	tree.high[id] = pointee
	tree.result_type[id] = type_value(integer)
	if (pointee == float32_type): tree.result_type[id] = float32_value_type
	if (ast_expression_accept(tree, c",") == 0): return -1
	int value = ast_expression_assignment(tree, depth + 1)
	if (value < 0): return -1
	if (ast_expression_scalar_value(tree.result_type[value]) == 0): return -1
	if (ast_expression_argument_compatible(tree, pointee, value) == 0): return -1
	tree.next_arg[pointer] = value
	if (ast_expression_accept(tree, c")") == 0): return -1
	return id


# Host atomics retain operands in source order. Their pointer type is
# registered after parsing the first operand, matching the streaming path.
int ast_expression_atomic(expression_ast* tree, int kind, int depth):
	if (target_isa == 3): return ast_expression_device_atomic(tree, kind, depth)
	if ((kind == 2) || (kind == 3)): return -1
	if (target_isa != 0):
		if ((target_isa != 1) || (kind < 5)): return -1
	int id = expression_ast_add(tree, 'k', -1, -1)
	if (id < 0): return -1
	int integer = type_lookup(c"int")
	tree.value[id] = kind
	tree.high[id] = integer
	tree.result_type[id] = type_value(integer)
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int count = 2
	if (kind == 4): count = 3
	if ((kind == 5) || (kind == 8)): count = 1
	if (kind == 7): count = 0
	if ((kind == 6) || (kind == 7) || (kind == 9)):
		tree.result_type[id] = type_value(type_lookup(c"void"))
	int tail = -1
	for i in range(count):
		if (i && (ast_expression_accept(tree, c",") == 0)): return -1
		int argument = ast_expression_assignment(tree, depth + 1)
		if (argument < 0): return -1
		if (ast_expression_data_value(tree.result_type[argument]) == 0): return -1
		if (ast_expression_prepare_value(tree, tree.result_type[argument], token_start_offset) == 0): return -1
		int want = integer
		if (i == 0):
			want = ast_expression_pointer_type(tree, integer, token_start_offset)
			if (want < 0): return -1
			tree.symbol[id] = want
		if (ast_expression_intrinsic_argument(tree, atomic_builtin_name(kind), i, want, argument) == 0): return -1
		if (tail < 0): tree.left[id] = argument
		else: tree.next_arg[tail] = argument
		tail = argument
	if (ast_expression_accept(tree, c")") == 0): return -1
	return id


# Preserve the member token for committed use tracking and diagnostics.
int ast_expression_qualified_member(expression_ast* tree):
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c".") == 0): return 0
	return is_ident_start_byte(token[0])


int ast_expression_symbol(expression_ast* tree, int depth, int qualified):
	if ((qualified == 0) && peek(c"it") && (tree.it_binding >= 0)):
		int id = expression_ast_add(tree, ast_list_it_value, -1, -1)
		if (id < 0): return -1
		tree.symbol[id] = tree.it_binding
		tree.result_type[id] = tree.high[tree.it_binding]
		ast_expression_advance(tree)
		return id
	int sym = sym_probe(token)
	if (sym < 0): return -1
	int is_call = load_int(table + sym + 10) == 2
	int type = load_int(table + sym + 6)
	if ((is_call == 0) && (ast_expression_storage_type(type) == 0) && (ast_expression_empty_record(type) == 0)): return -1
	int visibility = sym_decl_visibility(sym)
	if ((visibility != 'D') && (visibility != 'U') && (visibility != 'L') && (visibility != 'A')): return -1
	if (target_isa == 3):
		if (is_call || (visibility == 'D') || (visibility == 'U')): return -1
		if (sym < device_symbol_base):
			if ((in_gpu_for_body == 0) || (type_stack_words(type) != 1)): return -1
			int real = type_unqualified(type)
			if (type_is_map(real) || type_is_set(real) || type_is_list(real) || type_is_string(real)): return -1
			if ((type_get_pointer_level(real) == 0) && (real != bool_type) && (type_is_var(real) == 0)):
				if (type_is_const(type) == 0):
					type = ast_expression_const_type(tree, real, token_start_offset)
					if (type < 0): return -1
	int id = expression_ast_add(tree, 'v', -1, -1)
	if (id < 0): return -1
	tree.qualified[id] = qualified
	tree.symbol[id] = sym
	tree.result_type[id] = type
	if (is_call): tree.result_type[id] = 4
	# Keep a stable name offset across append-only lazy helper registration
	# during emission, with no allocation needing error cleanup.
	tree.value[id] = sym - strlen(token)
	ast_expression_advance(tree)
	if (is_call && peek(c"(") && (newline_starts_statement() == 0)): return ast_expression_call(tree, id, depth)
	return id


# Forward generic references have no signature until their declaration
# is drained. Retain type arguments and source identity without emitting
# a backpatch slot or appending to the forward queue during the probe.
int ast_expression_forward_generic(expression_ast* tree, int depth):
	int id = expression_ast_add(tree, ast_forward_generic, -1, -1)
	if (id < 0): return -1
	int length = strlen(token) + 1
	expression_ast_type_names_reserve(tree, length)
	tree.value[id] = tree.type_names_used
	strcpy(&tree.type_names[tree.type_names_used], token)
	tree.type_names_used = tree.type_names_used + length
	tree.symbol[id] = diag_token_line
	# the column of the call's name, for the forward record (the field
	# is read as a flag on name nodes only)
	tree.qualified[id] = diag_token_column
	tree.result_type[id] = 4
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"[") == 0): return -1
	int count = 0
	int previous = -1
	while (1):
		if (count == generic_max_params): return -1
		int type = ast_expression_named_type(tree, 0, depth + 1)
		if (type < 0): return -1
		int argument = expression_ast_add(tree, 'g', -1, -1)
		if (argument < 0): return -1
		tree.value[argument] = type
		if (previous < 0): tree.left[id] = argument
		else: tree.next_arg[previous] = argument
		previous = argument
		count = count + 1
		if (ast_expression_accept(tree, c",") == 0): break
	if (ast_expression_accept(tree, c"]") == 0): return -1
	tree.high[id] = count
	return id


# A sum type value (grammar/sum_type.w), the variant's name current:
# nested constructor nodes, exactly what
# 'T(tag: v, payload: T$payload(variant: T$variant(args)))' would retain,
# so the value lowers through the ordinary constructor emitter. Shapes
# the streaming grammar diagnoses (unknown variant, wrong arity) decline.
int ast_expression_sum_value(expression_ast* tree, sum_type_info* info, int v, int depth):
	int base = info.type
	int outer = expression_ast_add(tree, 'D', -1, -1)
	if (outer < 0): return -1
	tree.value[outer] = base
	tree.high[outer] = 0
	tree.symbol[outer] = 1
	int tag = expression_ast_add(tree, 'c', -1, -1)
	if (tag < 0): return -1
	tree.value[tag] = v
	int tag_entry = expression_ast_add(tree, 'u', tag, -1)
	if (tag_entry < 0): return -1
	tree.value[tag_entry] = 0
	tree.left[outer] = tag_entry
	tree.result_type[outer] = type_value(base)
	int variant_type = sum_variant_type(info, v)
	if (nextc != '('):
		if (variant_type >= 0): return -1
		ast_expression_advance(tree)
		return outer
	ast_expression_advance(tree)
	if (variant_type < 0):
		if (ast_expression_accept(tree, c"(") == 0): return -1
		if (peek(c")") == 0): return -1
		ast_expression_advance(tree)
		return outer
	int inner = ast_expression_constructor(tree, variant_type, 0, depth)
	if (inner < 0): return -1
	# no arguments would leave the payload unset
	if (tree.left[inner] < 0): return -1
	int payload = expression_ast_add(tree, 'D', -1, -1)
	if (payload < 0): return -1
	tree.value[payload] = info.payload
	tree.high[payload] = 0
	tree.symbol[payload] = 1
	tree.result_type[payload] = type_value(info.payload)
	int variant_entry = expression_ast_add(tree, 'u', inner, -1)
	if (variant_entry < 0): return -1
	tree.value[variant_entry] = type_get_arg(info.payload, sum_variant_name(info, v))
	tree.left[payload] = variant_entry
	int payload_entry = expression_ast_add(tree, 'u', payload, -1)
	if (payload_entry < 0): return -1
	tree.value[payload_entry] = 1
	tree.next_arg[tag_entry] = payload_entry
	return outer


# 'T.variant(...)', 'T.variant' or a bare variant (sum_ctor_ready).
int ast_expression_sum_constructor(expression_ast* tree, int depth):
	int v = 0
	sum_type_info* info = 0
	if (nextc == '.'):
		info = sum_info_of(type_lookup(token))
		ast_expression_advance(tree)
		if (ast_expression_accept(tree, c".") == 0): return -1
		v = sum_variant_find(info, token)
		if (v < 0): return -1
	else: info = sum_bare_variant(token, &v)
	return ast_expression_sum_value(tree, info, v, depth)


int ast_expression_name(expression_ast* tree, int depth):
	# A virtual local shadows names just as the streaming loop's real
	# local does. In particular it[index] is not a forward generic call.
	if ((tree.it_binding >= 0) && peek(c"it")): return ast_expression_symbol(tree, depth, 0)
	# Keywords, unshadowable builtins, generics and constructors take
	# precedence over identifier() in the streaming grammar.
	if (peek(c"cast") || peek(c"sizeof") || peek(c"new")): return -1
	if ((nextc == '[') && (peek(c"map") || peek(c"set") || peek(c"list"))): return ast_expression_container_literal(tree, depth)
	if ((nextc == '(') && (peek(c"print") || peek(c"println"))): return ast_expression_print(tree, depth)
	if ((nextc == '(') && (peek(c"to_json") || peek(c"from_json"))): return ast_expression_json(tree, depth)
	if (sum_ctor_ready()): return ast_expression_sum_constructor(tree, depth)
	if (nextc == '.'):
		int alias = import_alias_lookup(token)
		if (alias >= 0):
			if (ast_expression_qualified_member(tree) == 0): return -1
			if (nextc == '('):
				int base = import_alias_module_type(alias, token)
				if ((base >= 0) && ast_expression_record_type(base)):
					ast_expression_advance(tree)
					return ast_expression_constructor(tree, base, 0, depth)
			int sym = sym_probe(token)
			if ((nextc == '[') || (sym < 0)):
				if (import_alias_module_generic(alias, token) >= 0):
					if (nextc == '['): return ast_expression_generic_call(tree, depth)
					if (nextc == '('): return ast_expression_generic_infer(tree, depth)
			if (sym < 0): return -1
			int source = sym_decl_file_index(sym)
			if (source < 0): return -1
			if (import_path_matches_file(import_alias_path(alias), debug_file_name(source)) == 0): return -1
			return ast_expression_symbol(tree, depth, 1)
	if ((nextc == '(') && (sym_probe(token) < 0)):
		if (target_isa == 3):
			int device = gpu_builtin_kind()
			if (device): return ast_expression_device_builtin(tree, device, depth)
			device = gpu_math_builtin_kind()
			if (device): return ast_expression_device_builtin(tree, device + 4, depth)
			device = gpu_shared_builtin_kind()
			if (device): return ast_expression_device_builtin(tree, device + 6, depth)
		if (peek(c"to_proto")): return ast_expression_protobuf(tree, 2, depth)
		if (peek(c"from_proto")): return ast_expression_protobuf(tree, 3, depth)
		if (peek(c"proto_descriptor")): return ast_expression_protobuf(tree, 5, depth)
		int helper = prelude_input_helper()
		if (helper >= 0): return ast_expression_prelude(tree, helper, depth)
		if (generic_def_lookup(token, 0) < 0):
			helper = prelude_math_helper()
			if (helper < 0): helper = prelude_seq_helper()
			if (helper < 0): helper = prelude_str_helper()
			if (peek(c"enum_name")): helper = 20
			if (peek(c"len")): helper = 21
			if (helper >= 0): return ast_expression_prelude(tree, helper, depth)
		int kind = limb_builtin_kind()
		if (kind): return ast_expression_integer_intrinsic(tree, kind, depth)
		kind = bit_builtin_kind()
		if (kind): return ast_expression_integer_intrinsic(tree, kind + 3, depth)
		kind = atomic_builtin_kind()
		if (kind): return ast_expression_atomic(tree, kind, depth)
	if ((nextc == '[') && (sym_probe(token) < 0) && (type_lookup(token) < 0) && (generic_def_lookup(token, 0) < 0) && (generic_def_lookup(token, 1) >= 0)):
		# 'Pair[int](a, b)', matching generic_record_ctor_ready
		int record = ast_expression_generic_record(tree, depth + 1)
		if ((record >= 0) && peek(c".") && sum_type_is(record)):
			# 'option[int].some(5)'
			ast_expression_advance(tree)
			sum_type_info* generic_sum = sum_info_of(record)
			int generic_variant = sum_variant_find(generic_sum, token)
			if (generic_variant < 0): return -1
			return ast_expression_sum_value(tree, generic_sum, generic_variant, depth)
		if ((record < 0) || (peek(c"(") == 0) || (ast_expression_record_type(record) == 0)): return -1
		return ast_expression_constructor(tree, record, 0, depth)
	if ((nextc == '[') && (sym_probe(token) < 0) && (type_lookup(token) < 0) && (import_alias_lookup(token) < 0) && (generic_def_lookup(token, 0) < 0)):
		return ast_expression_forward_generic(tree, depth)
	if (generic_call_ready()):
		if (nextc == '('): return ast_expression_generic_infer(tree, depth)
		return ast_expression_generic_call(tree, depth)
	if ((nextc == '(') && struct_value_ctor_ready()):
		int base = type_lookup(token)
		if (ast_expression_record_type(base) == 0): return -1
		ast_expression_advance(tree)
		return ast_expression_constructor(tree, base, 0, depth)
	if (peek(c"true") || peek(c"false") || peek(c"__word_size__") || peek(c"__target_isa__")):
		int id = expression_ast_add(tree, 'c', -1, -1)
		if (id < 0): return -1
		if (peek(c"true") || peek(c"false")):
			tree.value[id] = peek(c"true")
			tree.result_type[id] = type_value(bool_type)
		else if (peek(c"__word_size__")): tree.value[id] = word_size
		else: tree.value[id] = target_isa
		ast_expression_advance(tree)
		return id
	return ast_expression_symbol(tree, depth, 0)


int ast_expression_ndarray_index(expression_ast* tree, int receiver, int record, int depth):
	int first = ast_expression_assignment(tree, depth + 1)
	if (first < 0): return -1
	if (peek(c",") == 0):
		# One index keeps the ordinary raw-pointer meaning.
		int type = tree.result_type[receiver]
		int element = 2
		if (type_get_pointer_level(type) > 0): element = type_lookup_previous_pointer(type)
		if ((element < 0) || (ast_expression_storage_type(element) == 0)): return -1
		if (ast_expression_scalar_value(tree.result_type[first]) == 0): return -1
		if (ast_expression_accept(tree, c"]") == 0): return -1
		int id = expression_ast_add(tree, 'i', receiver, first)
		if (id < 0): return -1
		tree.result_type[id] = element
		tree.value[id] = type_get_size(element)
		tree.readonly = 0
		return id
	int integer = type_lookup(c"int")
	if (ast_expression_checked_argument(tree, c"ndarray index", integer, first) == 0): return -1
	int count = 1
	int previous = first
	while (ast_expression_accept(tree, c",")):
		if (count == 4): return -1
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		if (ast_expression_checked_argument(tree, c"ndarray index", integer, arg) == 0): return -1
		tree.next_arg[previous] = arg
		previous = arg
		count = count + 1
	if (peek(c"]") == 0): return -1
	char* name = ndarray_accessor_name_for(record, count, c"_at")
	int symbol = sym_probe(name)
	free(name)
	if (symbol < 0): return -1
	int element = load_int(table + symbol + 6)
	if (ast_expression_scalar_type(element) == 0): return -1
	int id = expression_ast_add(tree, ast_nd_index, receiver, first)
	if (id < 0): return -1
	tree.value[id] = record
	tree.high[id] = count
	tree.symbol[id] = symbol
	tree.result_type[id] = type_value(element)
	ast_expression_advance(tree)
	return id


int ast_expression_ndarray_store(expression_ast* tree, int index, int op, int depth):
	char* name = ndarray_accessor_name_for(tree.value[index], tree.high[index], c"_set")
	int symbol = sym_probe(name)
	free(name)
	if (symbol < 0): return -1
	int want = sym_param_type(symbol, tree.high[index] + 1)
	if (op): want = type_real(tree.result_type[index])
	if (ast_expression_scalar_type(want) == 0): return -1
	ast_expression_advance(tree)
	int rhs_bias = tree.lint_depth_bias
	tree.lint_depth_bias = rhs_bias - 1
	int right = ast_expression_assignment(tree, depth + 1)
	tree.lint_depth_bias = rhs_bias
	if (right < 0): return -1
	if (ast_expression_data_value(tree.result_type[right]) == 0): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[right], token_start_offset) == 0): return -1
	int got = ast_expression_promoted_type(tree.result_type[right])
	if (op):
		if (var_binary_operands(want, got)): return -1
		int kind = binary_float_kind(want, got)
		if (kind && (op != '+') && (op != '-') && (op != '*') && (op != '/')): return -1
		int result = 3
		if (kind): result = float_binary_result_type(kind)
		if (types_compatible_with_expression(want, result) == 0): return -1
	else if (ast_expression_checked_argument(tree, c"ndarray assignment", want, right) == 0): return -1
	int id = expression_ast_add(tree, ast_nd_store, index, right)
	if (id < 0): return -1
	tree.value[id] = op
	tree.high[id] = want
	tree.symbol[id] = symbol
	tree.result_type[id] = type_value(want)
	return id


int ast_expression_postfix(expression_ast* tree, int depth);
int ast_expression_postfix_suffixes(expression_ast* tree, int left, int depth);


# Resolve named/container types and stage new derived records.
# Generic records must already be instantiated. Alias membership is checked
# without marking symbol uses or producing diagnostics.
# A generic record application 'Pair[int]' whose instance already
# exists, consumed through its ']'; -1 otherwise.
int ast_expression_generic_record(expression_ast* tree, int depth):
	int def = generic_def_lookup(token, 1)
	if (def < 0): return -1
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"[") == 0): return -1
	int[8] arguments
	int count = 0
	while (1):
		if (count == generic_max_params): return -1
		int argument = ast_expression_named_type(tree, 0, depth + 1)
		if (argument < 0): return -1
		arguments[count] = argument
		count = count + 1
		if (ast_expression_accept(tree, c",") == 0): break
	if ((peek(c"]") == 0) || (count != generic_def_param_count(def))): return -1
	char* name = generic_mangle(generic_def_name(def), cast(int, &arguments[0]), count)
	int type = type_lookup(name)
	free(name)
	if (type < 0):
		# Instantiating here would add types inside this probe's arena;
		# the probe instantiates the applications and retries instead.
		ast_generic_record_missing = 1
		return -1
	ast_expression_advance(tree)
	return type


int ast_expression_named_type(expression_ast* tree, int scalar, int depth):
	if (depth > 1000): return -1
	int safe_kind = 0
	int lifetime = -1
	if (peek(c"own")): safe_kind = 1
	if (peek(c"optown")): safe_kind = 9
	if (peek(c"ref")): safe_kind = 2
	if (peek(c"refmut")): safe_kind = 3
	if (peek(c"optref")): safe_kind = 6
	if (peek(c"optrefmut")): safe_kind = 7
	if (safe_kind && ((nextc == '.') || (type_lookup(token) >= 0) || (generic_subst_lookup(token) >= 0) || (sym_probe(token) >= 0))): safe_kind = 0
	if (safe_kind):
		if ((type_safe_entrypoint == 0) || (ast_retain_mode == 0)): return -1
		ast_expression_advance(tree)
		if (ast_expression_accept(tree, c"[")):
			if (is_ident_start_byte(token[0]) == 0): return -1
			int length = strlen(token) + 1
			expression_ast_type_names_reserve(tree, length)
			lifetime = tree.type_names_used
			strcpy(tree.type_names + lifetime, token)
			tree.type_names_used = tree.type_names_used + length
			ast_expression_advance(tree)
			int groups = 1
			while (ast_expression_accept(tree, c",")):
				if ((groups == 32) || (is_ident_start_byte(token[0]) == 0)): return -1
				length = strlen(token) + 1
				expression_ast_type_names_reserve(tree, length)
				tree.type_names[tree.type_names_used - 1] = ','
				strcpy(tree.type_names + tree.type_names_used, token)
				tree.type_names_used = tree.type_names_used + length
				groups = groups + 1
				ast_expression_advance(tree)
			if (ast_expression_accept(tree, c"]") == 0): return -1
	int is_const = ast_expression_accept(tree, c"const")
	int is_gpu = 0
	if (peek(c"gpu") && (type_lookup(c"gpu") < 0) && (sym_probe(c"gpu") < 0)):
		ast_expression_advance(tree)
		is_gpu = 1
		if (ast_expression_accept(tree, c"const")): is_const = 1
		if ((type_lookup(token) < 0) && (generic_subst_lookup(token) < 0)): return -1
	int type = -1
	if ((nextc == '[') && (peek(c"map") || peek(c"set") || peek(c"list"))):
		int kind = type_kind_list
		if (peek(c"map")): kind = type_kind_map
		if (peek(c"set")): kind = type_kind_set
		ast_expression_advance(tree)
		if (ast_expression_accept(tree, c"[") == 0): return -1
		int first = ast_expression_named_type(tree, 0, depth + 1)
		if (first < 0): return -1
		int second = -1
		if (kind == type_kind_map):
			if (ast_expression_accept(tree, c",") == 0): return -1
			second = ast_expression_named_type(tree, 0, depth + 1)
			if (second < 0): return -1
		if (ast_expression_accept(tree, c"]") == 0): return -1
		type = ast_expression_checked_composite_type(tree, kind, first, second, token_start_offset)
	else if ((nextc == '[') && (generic_subst_lookup(token) < 0) && (generic_def_lookup(token, 1) >= 0)):
		type = ast_expression_generic_record(tree, depth)
		if (type < 0): return -1
	else:
		type = generic_subst_lookup(token)
		if (type < 0):
			int alias = -1
			if (nextc == '.'): alias = import_alias_lookup(token)
			if (alias >= 0):
				if (ast_expression_qualified_member(tree) == 0): return -1
				type = import_alias_module_type(alias, token)
			else: type = type_lookup(token)
		ast_expression_advance(tree)
	if (type < 0): return -1
	int base = type_unqualified(type)
	if ((word_size != 8) && ((base == float64_type) || (base == int64_type) || (base == uint64_type))): return -1
	if (is_const):
		type = type_lookup_const(type)
		if (type < 0): return -1
	if (is_gpu):
		if ((type_get_pointer_level(type) > 0) || (peek(c"*") == 0)): return -1
		type = ast_expression_gpu_type(tree, type, token_start_offset)
		if (type < 0): return -1
	while (peek(c"*") && (token_start_offset < tree.end_offset)):
		int offset = token_start_offset
		ast_expression_advance(tree)
		type = ast_expression_pointer_type(tree, type, offset)
		if (type < 0): return -1
	while (ast_expression_accept(tree, c"[")):
		if (ast_expression_accept(tree, c"]") == 0): return -1
		type = ast_expression_composite_type(tree, type_kind_slice, type, -1, token_start_offset)
		if (type < 0): return -1
	if (safe_kind):
		if (is_gpu || type_is_gpu_pointer(type)): return -1
		if (type_get_pointer_level(type) == 1):
			int raw = type_canonical(type_safe_target(type))
			int element = type_lookup_pointer(type_get_name(raw), type_get_pointer_level(raw) - 1)
			if ((element < 0) || (type_get_size(element) <= 0)): return -1
		type = ast_expression_safe_shape_type(tree, type, safe_kind, lifetime, token_start_offset)
		if (type < 0): return -1
	# A legacy slice cast produces its one-word descriptor pointer. Inline
	# checked slices still require their dedicated value/borrow conversion.
	if (scalar && (ast_expression_scalar_type(type) == 0) && (type_get_kind(type_unqualified(type)) != type_kind_slice)): return -1
	return type


int ast_expression_new_array(expression_ast* tree, int base, int depth):
	if (type_get_size(base) <= 0): return -1
	if (sym_probe(c"malloc") < 0): return -1
	if (ast_expression_accept(tree, c"[") == 0): return -1
	int length = ast_expression_assignment(tree, depth + 1)
	if (length < 0): return -1
	if (ast_expression_scalar_value(tree.result_type[length]) == 0): return -1
	if (peek(c"]") == 0): return -1
	int type = ast_expression_slice_value_type(tree, base, token_start_offset)
	if (type < 0): return -1
	ast_expression_advance(tree)
	int id = expression_ast_add(tree, 'Y', length, -1)
	if (id < 0): return -1
	tree.value[id] = base
	tree.result_type[id] = type
	return id


int ast_expression_callback_return(expression_ast* tree, int argument);


int ast_expression_map_default(expression_ast* tree, int id, int depth):
	int type = tree.value[id]
	int value = type_map_value_type(type)
	if (type_num_args(value) > 0): return -1
	if (sym_probe(c"__w_map_set_default") < 0): return -1
	int canonical = type_unqualified(value)
	int container = type_is_map(canonical) || type_is_set(canonical) || type_is_list(canonical)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	if (peek(c")")):
		if (container == 0): return -1
		tree.high[id] = 3
		tree.symbol[id] = hash_default_container_descriptor(value)
	else:
		int argument = ast_expression_assignment(tree, depth + 1)
		if (argument < 0): return -1
		int type = tree.result_type[argument]
		if (ast_expression_data_value(type) == 0): return -1
		if (ast_expression_prepare_value(tree, type, token_start_offset) == 0): return -1
		int got = ast_expression_promoted_type(type)
		if (hash_default_is_factory(got)):
			int result = ast_expression_callback_return(tree, argument)
			if (result < 0): return -1
			if (types_compatible_with_expression(value, result) == 0):
				if (ast_expression_warning(tree, c"map default factory", value, result) == 0): return -1
			tree.high[id] = 2
		else:
			if (container || (type_get_pointer_level(canonical) > 0)): return -1
			if (ast_expression_checked_argument(tree, c"map default", value, argument) == 0): return -1
			if (type_is_string(value) && type_is_char_pointer(got)):
				if (sym_probe(c"str_from_cstr") < 0): return -1
			tree.high[id] = 1
		tree.left[id] = argument
	if (ast_expression_accept(tree, c")") == 0): return -1
	return id


# The rest of 'new T': the type's tokens are consumed. An array length,
# constructor arguments or nothing (a zeroed allocation) follows.
int ast_expression_new_type(expression_ast* tree, int base, int offset, int depth):
	if (peek(c"[")): return ast_expression_new_array(tree, base, depth)
	if (peek(c"(")): return ast_expression_constructor(tree, base, 1, depth)
	if (sym_probe(c"malloc") < 0): return -1
	int pointer = ast_expression_pointer_type(tree, base, offset)
	if (pointer < 0): return -1
	int id = expression_ast_add(tree, 'N', -1, -1)
	if (id < 0): return -1
	tree.value[id] = base
	tree.result_type[id] = type_value(pointer)
	return id


int ast_expression_unary(expression_ast* tree, int depth):
	if ((depth > 1000) || (expr_nesting_depth + depth >= 1000)): return -1
	if (token_start_offset >= tree.end_offset): return -1
	if (ast_expression_accept(tree, c"sizeof")):
		if (ast_expression_accept(tree, c"(") == 0): return -1
		int sized = ast_expression_named_type(tree, 0, depth + 1)
		if ((sized < 0) || (ast_expression_accept(tree, c")") == 0)): return -1
		int id = expression_ast_add(tree, 'c', -1, -1)
		if (id >= 0): tree.value[id] = type_get_size(sized)
		return id
	if (ast_expression_accept(tree, c"new")):
		if ((nextc == '[') && (peek(c"map") || peek(c"set") || peek(c"list"))):
			int container = ast_expression_named_type(tree, 0, depth + 1)
			if (container < 0): return -1
			if ((type_is_list(container) || type_is_map(container) || type_is_set(container)) == 0): return -1
			char* helper = c"__w_list_new"
			if (type_is_map(container)): helper = c"__w_map_new"
			if (type_is_set(container)): helper = c"__w_set_new"
			if (sym_probe(helper) < 0): return -1
			int id = expression_ast_add(tree, 'V', -1, -1)
			if (id < 0): return -1
			tree.value[id] = container
			tree.high[id] = 0
			tree.result_type[id] = type_value(container)
			if (peek(c"(")):
				if (type_is_map(container) == 0): return -1
				return ast_expression_map_default(tree, id, depth)
			return id
		# Bare ordinary types and constructor parentheses.
		int alias = -1
		if (nextc == '.'): alias = import_alias_lookup(token)
		int base = -1
		if (alias >= 0):
			if (ast_expression_qualified_member(tree) == 0): return -1
			base = import_alias_module_type(alias, token)
		else:
			base = generic_subst_lookup(token)
			# 'new Pair[int]': an instance the program already named
			# (a declaration or signature). A first application
			# instantiates the record, which the streaming parser does.
			if ((base < 0) && (nextc == '[') && (generic_def_lookup(token, 1) >= 0)):
				int generic_offset = token_start_offset
				base = ast_expression_generic_record(tree, depth + 1)
				if (base < 0): return -1
				return ast_expression_new_type(tree, base, generic_offset, depth)
			if (base < 0): base = type_lookup(token)
		if (base < 0): return -1
		int offset = token_start_offset
		ast_expression_advance(tree)
		return ast_expression_new_type(tree, base, offset, depth)
	if (ast_expression_accept(tree, c"cast")):
		if (ast_expression_accept(tree, c"(") == 0): return -1
		int want = ast_expression_named_type(tree, 1, depth + 1)
		if ((want < 0) || (ast_expression_accept(tree, c",") == 0)): return -1
		int allocator_call = peek(c"malloc")
		tree.cast_depth = tree.cast_depth + 1
		int child = ast_expression_assignment(tree, depth + 1)
		tree.cast_depth = tree.cast_depth - 1
		if ((child < 0) || (peek(c")") == 0)): return -1
		int child_type = tree.result_type[child]
		if ((ast_expression_scalar_value(child_type) || type_is_array(child_type) || type_is_slice(child_type)) == 0): return -1
		if (ast_expression_prepare_value(tree, child_type, token_start_offset) == 0): return -1
		int got = ast_expression_promoted_type(child_type)
		if (ast_expression_var_coercion(want, got) == 0): return -1
		int buffer_value = type_get_kind(type_unqualified(got)) == type_kind_slice_value
		if (buffer_value && (type_get_pointer_level(type_unqualified(want)) > 0)):
			if (type_decays_to_pointer(want, got) == 0):
				if (ast_expression_warning_message(tree, c"warning: cast of array to pointer addresses the array header, not its data; index or let it decay instead") == 0): return -1
		if (cast_malloc_lacks_array_descriptors(want, allocator_call)):
			if (ast_expression_warning_message(tree, cast_malloc_array_warning()) == 0): return -1
		# coerce_explicit diagnoses truncating an address. Leave that at
		# the streaming parser's source location and diagnostic order.
		if (((got == 4) || (type_get_pointer_level(got) > 0) || buffer_value) && (type_get_pointer_level(want) == 0)):
			if ((type_float_kind(want) == 0) && (type_get_size(want) < word_size)): return -1
		if (token_start_offset >= tree.end_offset): return -1
		ast_expression_advance(tree)
		int id = expression_ast_add(tree, 'K', child, -1)
		if (id < 0): return -1
		tree.value[id] = want
		tree.result_type[id] = type_value(want)
		return ast_expression_postfix_suffixes(tree, id, depth)
	if (peek(c"+") || peek(c"-") || peek(c"~") || peek(c"!") || peek(c"!!") || peek(c"&") || peek(c"*")):
		int op = 'p'
		if (peek(c"-")): op = 'n'
		if (peek(c"~")): op = '~'
		if (peek(c"!")): op = '!'
		if (peek(c"!!")): op = 'b'
		if (peek(c"&")): op = 'r'
		if (peek(c"*")): op = 'd'
		ast_expression_advance(tree)
		int child = ast_expression_unary(tree, depth + 1)
		if (child < 0): return -1
		int child_type = tree.result_type[child]
		if (op == 'r'):
			if (tree.op[child] == 'm'): return -1
			if (type_is_value(child_type) || (child_type == 3)): return -1
			return expression_ast_add(tree, op, child, -1)
		if (ast_expression_scalar_value(child_type) == 0): return -1
		if (op == 'd'):
			int element = 1
			if (type_get_pointer_level(child_type) > 0): element = type_lookup_previous_pointer(child_type)
			if ((element < 0) || (ast_expression_storage_type(element) == 0)): return -1
			int id = expression_ast_add(tree, op, child, -1)
			if (id >= 0): tree.result_type[id] = element
			return id
		int kind = type_float_kind(ast_expression_promoted_type(tree.result_type[child]))
		if ((op == '~') && (kind || type_is_var(type_unqualified(child_type)))): return -1
		int id = expression_ast_add(tree, op, child, -1)
		if (id < 0): return -1
		if ((op == '!') || (op == 'b')): tree.result_type[id] = type_value(bool_type)
		else if (kind): tree.result_type[id] = float_binary_result_type(kind)
		else if (op != 'p'): tree.result_type[id] = integer_result_type(ast_expression_promoted_type(child_type), 3)
		return id
	return ast_expression_postfix(tree, depth)


# A template owns a sibling chain of raw chunks and value expressions.
# Resumed chunks retain the closing brace's source offset; replay uses
# that event to resume the template tokenizer at exactly the same byte.
int ast_expression_template(expression_ast* tree, int depth):
	# A body holding one is not inlined, as template_string_literal
	# rules for the streaming grammar (unit A5; reardan/w#886)
	inline_hazard_count = inline_hazard_count + 1
	int root = expression_ast_add(tree, 'E', -1, -1)
	if (root < 0): return -1
	tree.result_type[root] = string_literal_type
	int previous = -1
	int start = 2
	while (1):
		if (token_i == 0): return -1
		int final = token[token_i - 1] == 34
		if ((final == 0) && (token[token_i - 1] != '{')): return -1
		int chunk = expression_ast_add(tree, 't', -1, -1)
		if (chunk < 0): return -1
		tree.value[chunk] = start
		tree.high[chunk] = start == 0
		if (previous < 0): tree.left[root] = chunk
		else: tree.next_arg[previous] = chunk
		ast_expression_advance(tree)
		if (final): return root
		int value = ast_expression_assignment(tree, depth + 1)
		if ((value < 0) || ((peek(c"}") || peek(c":")) == 0)): return -1
		value = ast_expression_address_render(tree, value)
		if (value < 0): return -1
		int vc = value_class(ast_expression_promoted_type(tree.result_type[value]))
		if ((vc != VC_INT) && (vc != VC_CSTR) && (vc != VC_STRING) && (vc != VC_CHAR) && (vc != VC_F32) && (vc != VC_F64) && (vc != VC_VAR)): return -1
		if (peek(c":")):
			int spec = expression_ast_add(tree, ast_template_format, -1, -1)
			if (spec < 0): return -1
			template_take_spec()
			tree.result_type[spec] = token[0] != 0
			if (tree.result_type[spec]):
				template_format format
				if (template_format_parse(&format, token) != 0): return -1
				if (template_format_class(&format, vc) != 0): return -1
				tree.left[spec] = format.width
				tree.right[spec] = format.precision
				tree.value[spec] = format.fill
				tree.high[spec] = format.align
				tree.symbol[spec] = format.type
			tree.right[chunk] = spec
		tree.next_arg[chunk] = value
		previous = value
		get_token_template_chunk()
		start = 0
	return -1


int ast_expression_atom(expression_ast* tree, int depth):
	if ((token[0] == 'f') && (token[1] == 34)): return ast_expression_template(tree, depth)
	int group_offset = token_start_offset
	if (ast_expression_accept(tree, c"(")):
		if (lint_mode && (group_offset + 1 == lint_cond_start)):
			tree.lint_group_depth = expr_nesting_depth + depth + 1 + tree.lint_depth_bias
		int child = ast_expression_assignment(tree, depth + 1)
		if ((child < 0) || (peek(c")") == 0)): return -1
		if (token_start_offset >= tree.end_offset): return -1
		ast_expression_advance(tree)
		if (tree.op[child] == 'm'): tree.op[child] = 'q'
		if (tree.op[child] == ast_nd_index): tree.op[child] = ast_nd_read
		return child
	if (token[0] == 39):
		int id = expression_ast_add(tree, 'h', -1, -1)
		if (id >= 0): ast_expression_advance(tree)
		return id
	if ((token[0] == '"') || (((token[0] == 'c') || (token[0] == 's')) && (token[1] == '"'))):
		int op = 'S'
		int type = string_literal_type
		int start = 1
		if ((token[0] != '"') && (token[1] == '"')):
			start = 2
			if (token[0] == 'c'):
				op = 's'
				type = type_lookup_pointer(c"char", 1)
				if (type < 0): return -1
				type = type_value(type)
			else: type = string_value_type
		int id = expression_ast_add(tree, op, -1, -1)
		if (id < 0): return -1
		tree.result_type[id] = type
		tree.value[id] = start
		ast_expression_advance(tree)
		return id
	if (is_ident_start_byte(token[0])): return ast_expression_name(tree, depth)
	if ((token[0] < '0') || (token[0] > '9')): return -1
	int op = 0
	if (token_is_float_literal()): op = 'f'
	int id = expression_ast_add(tree, op, -1, -1)
	if ((id >= 0) && (op == 'f')):
		tree.result_type[id] = float32_value_type
		if (word_size == 8): tree.result_type[id] = float64_value_type
	if (id >= 0): ast_expression_advance(tree)
	return id


# Pure counterpart of list_scalar_kind: unsupported ordering belongs to
# the streaming diagnostic path until the expression is committed.
int ast_expression_list_scalar_kind(int element):
	int type = type_unqualified(element)
	if ((type_num_args(type) > 0) || type_is_string(type) || type_float_kind(type) || type_is_map(type) || type_is_set(type) || type_is_list(type) || type_is_array(type) || type_is_slice(type)): return 0
	return hash_key_kind_for_type(type)


int ast_expression_callback_return(expression_ast* tree, int argument):
	int got = ast_expression_promoted_type(tree.result_type[argument])
	if (got == 4):
		if (tree.op[argument] != 'v'): return -1
		int result = load_int(table + tree.symbol[argument] + 6)
		if ((result >= 0) && (result != 4)): return type_unqualified(result)
	else:
		int signature = type_function_pointer_signature(type_real(got))
		if (signature >= 0): return type_unqualified(type_function_return(signature))
	return type_lookup(c"int")


int ast_expression_list_callback_element(int type):
	type = type_unqualified(type)
	return (type_num_args(type) == 0) && (type_is_string(type) == 0) && (type_is_array(type) == 0) && (type_is_slice(type) == 0)


# The type-only part of inferred_storage_type, with slice interning kept
# in the expression transaction. Bare function and void values decline.
int ast_expression_inferred_type(expression_ast* tree, int got, int offset):
	if (got == 3): return type_lookup(c"int")
	if (got == 4): return -1
	if ((got == string_value_type) || (got == string_literal_type)): return string_type
	if (got == var_value_type): return var_type
	if (got == float32_value_type): return float32_type
	if (got == float64_value_type): return float64_type
	if (type_get_kind(got) == type_kind_slice_value):
		return ast_expression_composite_type(tree, type_kind_slice, type_get_element_type(got), -1, offset)
	int type = type_unqualified(type_real(got))
	if ((type_get_size(type) == 0) && (type_num_args(type) == 0)): return -1
	return type


# It bindings are local to the AST arena. No temporary symbol records
# or stack slots are installed while parsing an inline list expression.
int ast_expression_it_argument(expression_ast* tree):
	if ((nextc != '(') || (list_it_mode(token) < 0)): return 0
	int sym = sym_probe(c"it")
	if ((sym >= 0) && (sym != list_it_active)): return 0
	int serial = token_serial
	char* save = generic_reparse_save()
	ast_tokenizer_snapshots = ast_tokenizer_snapshots + 1
	char[64] open
	int final_offset = tree.final_token_offset
	int depth = 0
	int found = 0
	int after_dot = 0
	ast_expression_advance(tree)
	while ((found == 0) && (token[0] != 0) && (depth < 64) && (token_start_offset < tree.end_offset)):
		ast_expression_advance(tree)
		int n = strlen(token)
		if (peek(c")") | peek(c"]") | peek(c"}")):
			if (depth == 0): break
			depth = depth - 1
			if (open[depth] == 'T'):
				get_token_template_chunk()
				n = strlen(token)
				if ((n > 0) && (token[n - 1] == '{')):
					open[depth] = 'T'
					depth = depth + 1
		else if (peek(c"(") | peek(c"[") | peek(c"{")):
			open[depth] = token[0]
			depth = depth + 1
		else if (peek(c"it") && (after_dot == 0)): found = 1
		else if ((token[0] == 'f') && (token[1] == '"') && (token[n - 1] == '{')):
			open[depth] = 'T'
			depth = depth + 1
		after_dot = peek(c".")
	getchar_seek(file, load_ptr(save + 7 * __word_size__))
	generic_reparse_restore(save)
	tree.final_token_offset = final_offset
	token_serial = serial
	return found


int ast_expression_list_it(expression_ast* tree, int receiver, int depth):
	int mode = list_it_mode(token)
	int id = expression_ast_add(tree, ast_list_it, receiver, -1)
	if (id < 0): return -1
	tree.value[id] = mode
	int element = type_list_element_type(type_unqualified(tree.result_type[receiver]))
	int it_type = element
	ast_expression_advance(tree)
	if (type_num_args(type_unqualified(element)) > 0):
		it_type = ast_expression_pointer_type(tree, element, token_start_offset)
		if (it_type < 0): return -1
	tree.high[id] = it_type
	if (ast_expression_accept(tree, c"(") == 0): return -1
	int outer = tree.it_binding
	tree.it_binding = id
	int body = ast_expression_assignment(tree, depth + 1)
	tree.it_binding = outer
	if ((body < 0) || (peek(c")") == 0)): return -1
	if (ast_expression_data_value(tree.result_type[body]) == 0): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[body], token_start_offset) == 0): return -1
	int got = ast_expression_promoted_type(tree.result_type[body])
	int key_type = ast_expression_inferred_type(tree, got, token_start_offset)
	if (key_type < 0): return -1
	if ((type_num_args(key_type) > 0) || type_is_array(key_type) || type_is_slice(key_type)): return -1
	int kind = 0
	if ((mode >= 1) && (mode <= 5)):
		if (type_float_kind(key_type) || type_is_string(key_type) || type_is_map(key_type) || type_is_set(key_type) || type_is_list(key_type)): return -1
	if (mode >= 6):
		kind = ast_expression_list_scalar_kind(key_type)
		if (kind == 0): return -1
		if ((mode <= 8) && (kind != 1)): return -1
	ast_expression_advance(tree)
	int keys = ast_expression_composite_type(tree, type_kind_list, key_type, -1, token_start_offset)
	if (keys < 0): return -1
	int result = type_value(keys)
	if ((mode == 1) || (mode == 10)):
		int list = ast_expression_composite_type(tree, type_kind_list, element, -1, token_start_offset)
		if (list < 0): return -1
		result = type_value(list)
	else if ((mode >= 2) && (mode <= 6)):
		result = type_value(type_lookup(c"int"))
		if ((mode == 3) || (mode == 4)): result = type_value(bool_type)
	else if ((mode == 7) || (mode == 8)): result = type_value(key_type)
	else if (mode == 9): result = type_value(type_lookup(c"void"))
	else if (mode >= 11): result = element
	tree.right[id] = body
	tree.symbol[id] = key_type
	tree.generic_arity[id] = kind
	tree.result_type[id] = result
	return id


int ast_expression_list_call(expression_ast* tree, int receiver, int depth):
	if (ast_expression_it_argument(tree)): return ast_expression_list_it(tree, receiver, depth)
	int method = 0
	if (peek(c"push")): method = 1
	if (peek(c"pop")): method = 2
	if (peek(c"insert")): method = 3
	if (peek(c"remove")): method = 4
	if (peek(c"clear")): method = 5
	if (peek(c"free")): method = 6
	if (peek(c"sort")): method = 20
	if (peek(c"sorted")): method = 21
	if (peek(c"sum")): method = 22
	if (peek(c"min")): method = 23
	if (peek(c"max")): method = 24
	if (peek(c"reverse")): method = 25
	if (peek(c"reversed")): method = 26
	if (peek(c"count")): method = 27
	if (peek(c"index")): method = 28
	if (peek(c"sort_by")): method = 30
	if (peek(c"sorted_by")): method = 31
	if (peek(c"map")): method = 32
	if (peek(c"filter")): method = 33
	if (peek(c"reduce")): method = 34
	if (method == 0): return ast_expression_method_call(tree, receiver, -1, depth)
	int element = type_list_element_type(type_unqualified(tree.result_type[receiver]))
	if ((method == 2) && (ast_expression_data_value(element) == 0)): return -1
	int kind = 0
	# sort() / sorted() on a struct that defines operator<: the by-address
	# sort with the element type's __w_list_after instance as its
	# comparator (list_sort_less)
	int less = -1
	if ((method == 20) || (method == 21)): less = list_less_definition(element)
	if (less >= 0): method = method + 10
	else if (((method >= 20) && (method <= 24)) || (method == 27) || (method == 28)):
		kind = ast_expression_list_scalar_kind(element)
		if (kind == 0): return -1
		if ((method >= 22) && (method <= 24) && (kind != 1)): return -1
	if ((method >= 32) && (ast_expression_list_callback_element(element) == 0)): return -1
	int it_lookup = (nextc == '(') && (list_it_mode(token) >= 0)
	int count = 0
	if ((method == 1) || (method == 4) || (method == 27) || (method == 28)): count = 1
	if (method >= 30): count = 1
	if ((method == 3) || (method == 34)): count = 2
	int id = expression_ast_add(tree, 'M', receiver, -1)
	if (id < 0): return -1
	tree.high[id] = element
	tree.result_type[id] = type_value(0)
	if ((method == 2) || (method == 23) || (method == 24)): tree.result_type[id] = type_value(element)
	if ((method == 21) || (method == 26) || (method == 31) || (method == 33)): tree.result_type[id] = type_value(type_lookup_list(type_canonical(element)))
	if ((method == 22) || (method == 27) || (method == 28)): tree.result_type[id] = type_value(type_lookup(c"int"))
	tree.symbol[id] = kind
	int previous = -1
	if (less >= 0):
		# The comparator is a reference to the generic's instance, as
		# '__w_list_after[T]' in argument position would parse
		count = 0
		int reference = expression_ast_add(tree, 'G', -1, -1)
		if (reference < 0): return -1
		tree.value[reference] = less
		int argument = expression_ast_add(tree, 'g', -1, -1)
		if (argument < 0): return -1
		int[8] types
		types[0] = type_canonical(element)
		tree.value[argument] = types[0]
		tree.right[reference] = argument
		tree.generic_offset[reference] = token_start_offset
		if (ast_expression_generic_resolve(tree, reference, cast(int, &types[0]), 1) < 0): return -1
		tree.op[reference] = ast_generic_reference
		tree.result_type[reference] = 4
		tree.right[id] = reference
		previous = reference
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	for i in range(count):
		if (i && (ast_expression_accept(tree, c",") == 0)): return -1
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		int type = tree.result_type[arg]
		int typed = (method == 1) || ((method == 3) && (i == 1)) || (method == 27) || (method == 28)
		if (method >= 30):
			if (ast_expression_data_value(type) == 0): return -1
			if (ast_expression_prepare_value(tree, type, token_start_offset) == 0): return -1
			int got = ast_expression_promoted_type(type)
			if (i == 0):
				if ((got != 4) && (type_get_pointer_level(type_real(got)) == 0)): return -1
				if (method == 32):
					int result = ast_expression_callback_return(tree, arg)
					if (result < 0): return -1
					if (ast_expression_list_callback_element(result) == 0): return -1
					if (type_get_size(result) == 0): return -1
					int list = ast_expression_composite_type(tree, type_kind_list, result, -1, token_start_offset)
					if (list < 0): return -1
					tree.symbol[id] = list_element_slot_size(result)
					tree.result_type[id] = type_value(list)
			else:
				int result = ast_expression_inferred_type(tree, got, token_start_offset)
				if ((result < 0) || (type_num_args(result) > 0)): return -1
				tree.result_type[id] = type_value(result)
		else if (typed):
			if (ast_expression_data_value(type) == 0): return -1
			char* context = c"list push"
			if (method == 3): context = c"list insert"
			if (method == 27): context = c"list count"
			if (method == 28): context = c"list index"
			if (ast_expression_checked_argument(tree, context, element, arg) == 0): return -1
			int got = ast_expression_promoted_type(type)
			if (type_is_string(element) && type_is_char_pointer(got)):
				if (sym_probe(c"str_from_cstr") < 0): return -1
			if ((type_num_args(element) > 0) && (type_num_args(got) > 0)): method = method + 128
		else if (ast_expression_scalar_value(type) == 0): return -1
		if (previous < 0): tree.right[id] = arg
		else: tree.next_arg[previous] = arg
		previous = arg
	if (ast_expression_accept(tree, c")") == 0): return -1
	if (((method == 2) || (method == 30) || (method == 31)) && ast_expression_record_value(element)): method = method + 128
	if (sym_probe(ast_expression_method_helper(method)) < 0): return -1
	tree.value[id] = method
	if (it_lookup): tree.value[id] = method | 256
	return id


int ast_expression_hash_call(expression_ast* tree, int receiver, int depth):
	int container = type_unqualified(tree.result_type[receiver])
	int method = 0
	if (peek(c"remove")): method = 11
	if (peek(c"add")):
		method = 12
		if (type_is_map(container)): method = 18
	if (peek(c"free")): method = 13
	if (peek(c"get") && type_is_map(container)): method = 14
	if (peek(c"keys")): method = 16
	if (peek(c"values") && type_is_map(container)): method = 17
	if (method == 0): return ast_expression_method_call(tree, receiver, -1, depth)
	int key_type = hash_container_key_type(container)
	int value_type = 0
	if ((method == 14) || (method == 17) || (method == 18)):
		value_type = type_map_value_type(container)
		if ((method != 17) && (ast_expression_data_value(value_type) == 0)): return -1
	if (method == 18):
		if ((type_num_args(value_type) > 0) || type_is_narrow_float(value_type)): return -1
	int id = expression_ast_add(tree, 'M', receiver, -1)
	if (id < 0): return -1
	tree.high[id] = key_type
	tree.symbol[id] = value_type
	tree.result_type[id] = type_value(0)
	if (method == 11): tree.result_type[id] = type_value(bool_type)
	if ((method == 14) || (method == 18)):
		tree.result_type[id] = type_value(value_type)
		if (ast_expression_record_value(value_type)): tree.result_type[id] = type_canonical(value_type)
	ast_expression_advance(tree)
	if (ast_expression_accept(tree, c"(") == 0): return -1
	if ((method != 13) && (method != 16) && (method != 17)):
		int arg = ast_expression_assignment(tree, depth + 1)
		if (arg < 0): return -1
		if (ast_expression_data_value(tree.result_type[arg]) == 0): return -1
		if (ast_expression_prepare_value(tree, tree.result_type[arg], token_start_offset) == 0): return -1
		# The streaming key parses coerce_checked under these names
		# (grammar/hash_builtin.w)
		char* key_context = c"container remove key"
		if (method == 12): key_context = c"set add key"
		if (method == 14): key_context = c"map get key"
		if (method == 18): key_context = c"map add key"
		if (ast_expression_conversion(tree, key_context, -1, 0, key_type, ast_expression_promoted_type(tree.result_type[arg]), arg) == 0): return -1
		if (ast_expression_argument_compatible(tree, key_type, arg) == 0): return -1
		if (type_is_string(key_type) && type_is_char_pointer(ast_expression_promoted_type(tree.result_type[arg]))):
			if (sym_probe(c"str_from_cstr") < 0): return -1
		tree.right[id] = arg
		if (((method == 14) || (method == 18)) && ast_expression_accept(tree, c",")):
			int fallback = ast_expression_assignment(tree, depth + 1)
			if (fallback < 0): return -1
			if (ast_expression_data_value(tree.result_type[fallback]) == 0): return -1
			if (ast_expression_prepare_value(tree, tree.result_type[fallback], token_start_offset) == 0): return -1
			char* value_context = c"map get default"
			if (method == 18): value_context = c"map add delta"
			if (ast_expression_conversion(tree, value_context, -1, 0, value_type, ast_expression_promoted_type(tree.result_type[fallback]), fallback) == 0): return -1
			if (ast_expression_argument_compatible(tree, value_type, fallback) == 0): return -1
			if (type_is_string(value_type) && type_is_char_pointer(ast_expression_promoted_type(tree.result_type[fallback]))):
				if (sym_probe(c"str_from_cstr") < 0): return -1
			tree.next_arg[arg] = fallback
			if (method == 14): method = 15
	if (ast_expression_accept(tree, c")") == 0): return -1
	if ((method == 16) || (method == 17)):
		int element = key_type
		if (method == 17): element = value_type
		int list = ast_expression_composite_type(tree, type_kind_list, element, -1, token_start_offset)
		if (list < 0): return -1
		tree.high[id] = list_element_slot_size(type_canonical(element))
		tree.result_type[id] = type_value(list)
	if (((method == 14) || (method == 15)) && ast_expression_record_value(value_type)): method = method + 128
	if (sym_probe(ast_expression_method_helper(method)) < 0): return -1
	if ((method == 18) && type_float_kind(value_type)):
		if ((sym_probe(c"__w_map_get_or") < 0) || (sym_probe(c"__w_map_set") < 0)): return -1
	tree.value[id] = method
	return id


# Keep an indexed map as its own node until assignment chooses a store.
# Parentheses finalize it to a read, just as expression() does in a group.
int ast_expression_map_index(expression_ast* tree, int receiver, int depth):
	int type = type_unqualified(tree.result_type[receiver])
	int element = type_map_value_type(type)
	int key_type = type_map_key_type(type)
	if (ast_expression_data_value(element) == 0): return -1
	int key = ast_expression_assignment(tree, depth + 1)
	if ((key < 0) || (peek(c"]") == 0)): return -1
	if (ast_expression_data_value(tree.result_type[key]) == 0): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[key], token_start_offset) == 0): return -1
	if (ast_expression_conversion(tree, c"map key", -1, 0, key_type, ast_expression_promoted_type(tree.result_type[key]), key) == 0): return -1
	if (ast_expression_argument_compatible(tree, key_type, key) == 0): return -1
	if (type_is_string(key_type) && type_is_char_pointer(ast_expression_promoted_type(tree.result_type[key]))):
		if (sym_probe(c"str_from_cstr") < 0): return -1
	ast_expression_advance(tree)
	int id = expression_ast_add(tree, 'm', receiver, key)
	if (id < 0): return -1
	tree.value[id] = type
	tree.result_type[id] = type_value(element)
	if (ast_expression_record_value(element)): tree.result_type[id] = type_canonical(element)
	return id


# The receiver and optional start have been parsed; ':' is consumed.
int ast_expression_slice(expression_ast* tree, int receiver, int start, int depth):
	if ((start >= 0) && (ast_expression_scalar_value(tree.result_type[start]) == 0)): return -1
	int end = -1
	if (peek(c"]") == 0):
		end = ast_expression_assignment(tree, depth + 1)
		if (end < 0): return -1
		if (ast_expression_scalar_value(tree.result_type[end]) == 0): return -1
	if (peek(c"]") == 0): return -1
	int type = tree.result_type[receiver]
	int result = string_value_type
	int op = 'Z'
	if (type_is_list(type)):
		if (sym_probe(c"__w_list_slice") < 0): return -1
		op = 'J'
		result = type_value(type_lookup_list(type_list_element_type(type)))
	else if (sym_probe(c"malloc") < 0): return -1
	else if (type_is_string(type) == 0):
		if (ast_expression_prepare_value(tree, type_real(type), token_start_offset) == 0): return -1
		result = type_lookup_slice_value(buffer_element_type(type))
		if (type_is_safe_slice(type)): result = type_unqualified(type)
		if (result < 0): return -1
	ast_expression_advance(tree)
	int id = expression_ast_add(tree, op, receiver, start)
	if (id < 0): return -1
	tree.high[id] = end
	tree.result_type[id] = result
	if (op == 'Z'): tree.readonly = 1
	return id


# The element type an '&lvalue' node (or a conditional whose arms are
# two such nodes of one type) addresses, else -1 (grammar/type_check.w,
# address_pointee_type; the streaming grammar's addr_note).
int ast_expression_address_pointee(expression_ast* tree, int id):
	if (tree.op[id] == 'r'): return address_pointee_type(tree.result_type[tree.left[id]])
	if (tree.op[id] != '?'): return -1
	int yes = ast_expression_address_pointee(tree, tree.right[id])
	if ((yes < 0) || (yes != ast_expression_address_pointee(tree, tree.high[id]))): return -1
	return yes


int ast_expression_postfix(expression_ast* tree, int depth):
	return ast_expression_postfix_suffixes(tree, ast_expression_atom(tree, depth), depth)


# The index, call, member and "?" suffixes after an operand: a primary
# expression, or a finished cast(T, x) (so cast(T*, p)[i] and
# cast(T*, p).f read like any pointer value).
int ast_expression_postfix_suffixes(expression_ast* tree, int left, int depth):
	while (left >= 0):
		if (token_start_offset >= tree.end_offset): return left
		int type = tree.result_type[left]
		if (peek(c"(") && (token_start_offset < tree.end_offset) && (newline_starts_statement() == 0)):
			left = ast_expression_indirect_call(tree, left, depth)
		else if (ast_expression_accept(tree, c"[")):
			tree.readonly = 0
			if (type_is_map(type)):
				left = ast_expression_map_index(tree, left, depth)
				continue
			if (type_is_set(type)): return -1
			int nd_record = ndarray_index_struct(type)
			if (nd_record >= 0):
				left = ast_expression_ndarray_index(tree, left, nd_record, depth)
				continue
			int op = 'i'
			int element
			if (type_is_buffer(type)):
				op = 'I'
				element = buffer_element_type(type)
				if (ast_expression_prepare_value(tree, type, token_start_offset) == 0): return -1
			else if (type_is_list(type)):
				if (sym_probe(c"__w_list_addr") < 0): return -1
				op = 'j'
				element = type_list_element_type(type_unqualified(type))
			else:
				# Containers retain their pending-element machinery until
				# it has explicit AST nodes of its own.
				if (ast_expression_scalar_value(type) == 0): return -1
				if (type_float_kind(type)): return -1
				# Legacy untyped word addresses index bytes. Typed pointers
				# replace that default with their pointee's width and type,
				# and so does an '&x' operand (or a conditional of two),
				# whose untyped address still knows x's type.
				if (index_base_rejected(type)): return -1
				element = 2
				if (type_get_pointer_level(type) > 0): element = type_lookup_previous_pointer(type)
				if (type == 3):
					int pointee = ast_expression_address_pointee(tree, left)
					if (pointee >= 0): element = pointee
			if ((element < 0) || (ast_expression_storage_type(element) == 0)): return -1
			int index = -1
			if (((op != 'I') && (op != 'j')) || (peek(c":") == 0)):
				index = ast_expression_assignment(tree, depth + 1)
				if (index < 0): return -1
			if (((op == 'I') || (op == 'j')) && ast_expression_accept(tree, c":")):
				left = ast_expression_slice(tree, left, index, depth)
				continue
			if ((index < 0) || (peek(c"]") == 0)): return -1
			if (ast_expression_scalar_value(tree.result_type[index]) == 0): return -1
			ast_expression_advance(tree)
			# The streaming list helper retains the index expression's
			# readonly state; raw and buffer indexes explicitly clear it.
			if (op != 'j'): tree.readonly = 0
			left = expression_ast_add(tree, op, left, index)
			if (left < 0): return -1
			tree.result_type[left] = element
			tree.value[left] = type_get_size(element)
		else if (ast_expression_accept(tree, c".")):
			tree.readonly = 0
			int metadata = 0
			int field_type = 1
			int field_offset = word_size
			if ((type_is_buffer(type) || type_is_map(type) || type_is_set(type) || type_is_list(type)) && peek(c"length")): metadata = 1
			if (type_is_buffer(type) && peek(c"data")):
				metadata = 1
				field_offset = 0
			if (metadata):
				if (ast_expression_prepare_value(tree, type, token_start_offset) == 0): return -1
				if (field_offset == 0):
					field_type = ast_expression_pointer_type(tree, buffer_element_type(type), token_start_offset)
					if (field_type < 0): return -1
				ast_expression_advance(tree)
				left = expression_ast_add(tree, 'B', left, -1)
				if (left < 0): return -1
				tree.result_type[left] = field_type
				tree.value[left] = field_offset
				tree.readonly = 1
				continue
			if (type_is_list(type)):
				left = ast_expression_list_call(tree, left, depth)
				continue
			if (type_is_map(type) || type_is_set(type)):
				left = ast_expression_hash_call(tree, left, depth)
				continue
			int record = type
			int load_pointer = 0
			int return_words = 0
			if (type_is_value(type) && ast_expression_record_value(type)):
				# Only call results own the return buffer consumed by a
				# scalar field access. Other value-record forms still decline.
				record = type_real(type)
				return_words = (type_get_size(record) + word_size - 1) >> word_size_log2
			if (type_get_pointer_level(type) > 0):
				record = type_lookup_previous_pointer(type)
				load_pointer = type_is_value(type) == 0
			if ((record < 0) || (ast_expression_record_type(type_strip_gpu(record)) == 0)):
				left = ast_expression_method_call(tree, left, -1, depth)
				continue
			if (type_get_arg(record, token) < 0):
				left = ast_expression_method_call(tree, left, record, depth)
				continue
			if (return_words && (tree.op[left] != 'C') && (tree.op[left] != 'F') && (tree.op[left] != 'G') && (tree.op[left] != 'D') && (tree.op[left] != 'z') && (tree.op[left] != 'l')): return -1
			int field = type_get_field_type(record, token)
			if (ast_expression_storage_type(field) == 0): return -1
			int offset = type_get_field_offset(record, token)
			# Imported bit-fields name a storage unit, not their zero-size
			# layout slot. Preserve the access type for loads and stores.
			if (ci_is_bit_field_access(field)): offset = ci_bit_field_unit_offset(field)
			ast_expression_advance(tree)
			if (type_is_gpu_object(record) && (ci_is_bit_field_access(field) == 0)):
				if ((type_get_pointer_level(field) == 0) && (type_num_args(field) == 0) && (type_is_buffer(field) == 0)):
					field = ast_expression_gpu_type(tree, field, token_start_offset)
					if (field < 0): return -1
			left = expression_ast_add(tree, '.', left, -1)
			if (left < 0): return -1
			tree.result_type[left] = field
			tree.value[left] = offset
			tree.high[left] = load_pointer
			if (return_words && (type_num_args(field) == 0)):
				if ((ast_expression_scalar_type(field) || type_is_buffer(field)) == 0): return -1
				if (ast_expression_prepare_value(tree, field, token_start_offset) == 0): return -1
				tree.high[left] = 0 - return_words
				tree.symbol[left] = field
				tree.result_type[left] = type_value(ast_expression_promoted_type(field))
		else if (peek(c"?") && (result_propagate_struct(type_real(type)) >= 0)):
			if ((target_isa == 3) || in_generator_body || (current_function_symbol < 0)): return -1
			int declared = load_int(table + current_function_symbol + 6)
			if (result_propagate_struct(declared) < 0): return -1
			int base = result_propagate_struct(ast_expression_promoted_type(type))
			int payload = type_get_field_type(base, c"value")
			if ((payload < 0) || (ast_expression_storage_type(payload) == 0)): return -1
			ast_expression_advance(tree)
			tree.readonly = 0
			left = expression_ast_add(tree, ast_propagate, left, -1)
			if (left < 0): return -1
			tree.result_type[left] = payload
		else: return left
	return -1


# Resolve an operator overload without marking symbols or emitting code.
# Slice mangling may use its storage type only when it already exists.
# flags (operator_flag_*, grammar/operator_overload.w) are a derived
# comparison's lowering: a swapped one resolves, and checks its
# arguments, with the operands in the definition's order, while the
# node keeps them in source order for evaluation. Returns the 'l' node,
# -1 when the tree cannot hold the call, or -2 when no definition
# matches the operand types.
int ast_expression_overload_flags(expression_ast* tree, int op, int left, int right, int flags):
	if ((ast_expression_data_value(tree.result_type[left]) && ast_expression_data_value(tree.result_type[right])) == 0): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[right], token_start_offset) == 0): return -1
	int lt = ast_expression_promoted_type(tree.result_type[left])
	int rt = ast_expression_promoted_type(tree.result_type[right])
	if (type_get_kind(type_unqualified(lt)) == type_kind_slice_value):
		if (type_lookup_slice(type_get_element_type(lt)) < 0): return -1
	if (type_get_kind(type_unqualified(rt)) == type_kind_slice_value):
		if (type_lookup_slice(type_get_element_type(rt)) < 0): return -1
	int first = left
	int second = right
	int callee
	if (flags & operator_flag_swap):
		first = right
		second = left
		callee = operator_resolve(op, rt, lt, 1)
	else: callee = operator_resolve(op, lt, rt, 1)
	if (callee < 0): return -2
	int name_offset = callee - strlen(operator_resolved_name)
	free(operator_resolved_name)
	if (sym_num_args(callee) != 2): return -1
	int result = load_int(table + callee + 6)
	if ((result == 4) || ((result != 0) && (ast_expression_data_value(result) == 0))): return -1
	if (ast_expression_argument_compatible(tree, sym_param_type(callee, 0), first) == 0): return -1
	if (ast_expression_argument_compatible(tree, sym_param_type(callee, 1), second) == 0): return -1
	int id = expression_ast_add(tree, 'l', left, right)
	if (id < 0): return -1
	tree.value[id] = name_offset
	tree.symbol[id] = callee
	tree.high[id] = flags
	tree.result_type[id] = type_value(result)
	if (flags & operator_flag_negate): tree.result_type[id] = type_value(bool_type)
	return id


int ast_expression_overload(expression_ast* tree, int op, int left, int right):
	int id = ast_expression_overload_flags(tree, op, left, right, 0)
	if (id < 0): return -1
	return id


int ast_expression_binary(expression_ast* tree, int op, int left, int right):
	if (ast_expression_record_value(tree.result_type[left]) || ast_expression_record_value(tree.result_type[right])):
		return ast_expression_overload(tree, op, left, right)
	if ((ast_expression_scalar_value(tree.result_type[left]) && ast_expression_scalar_value(tree.result_type[right])) == 0): return -1
	int lt = ast_expression_promoted_type(tree.result_type[left])
	int rt = ast_expression_promoted_type(tree.result_type[right])
	if (var_binary_operands(lt, rt)):
		if ((op == '%') || (ast_expression_var_pair(lt, rt) == 0)): return -1
		int id = expression_ast_add(tree, op, left, right)
		if (id >= 0): tree.result_type[id] = type_value(var_type)
		return id
	int kind = binary_float_kind(lt, rt)
	int lp = type_get_pointer_level(type_unqualified(lt))
	int rp = type_get_pointer_level(type_unqualified(rt))
	if (lp || rp):
		if (kind || ((op != '+') && (op != '-'))): return -1
	if ((op == '%') && kind): return -1
	int id = expression_ast_add(tree, op, left, right)
	if (id < 0): return -1
	if (kind): tree.result_type[id] = float_binary_result_type(kind)
	else if ((op == '+') || (op == '-')):
		tree.result_type[id] = additive_scalar_result_type(lt, rt, op)
	else: tree.result_type[id] = integer_result_type(lt, rt)
	return id


int ast_expression_product(expression_ast* tree, int depth):
	int left = ast_expression_unary(tree, depth)
	while (left >= 0):
		if ((peek(c"*") || peek(c"/") || peek(c"%")) == 0): return left
		if (peek(c"*") && token_newline): return left
		int op = token[0]
		ast_expression_advance(tree)
		if (ast_expression_prepare_value(tree, tree.result_type[left], token_start_offset) == 0): return -1
		int right = ast_expression_unary(tree, depth)
		if (right < 0): return -1
		left = ast_expression_binary(tree, op, left, right)
	return -1


int ast_expression_sum(expression_ast* tree, int depth):
	int left = ast_expression_product(tree, depth)
	while (left >= 0):
		if ((peek(c"+") || peek(c"-")) == 0): return left
		int op = token[0]
		ast_expression_advance(tree)
		if (ast_expression_prepare_value(tree, tree.result_type[left], token_start_offset) == 0): return -1
		int right = ast_expression_product(tree, depth)
		if (right < 0): return -1
		left = ast_expression_binary(tree, op, left, right)
	return -1


int ast_expression_shift(expression_ast* tree, int depth):
	int left = ast_expression_sum(tree, depth)
	while (left >= 0):
		int op = 0
		if (peek(c"<<")): op = 'L'
		if (peek(c">>")): op = 'R'
		if (op == 0): return left
		ast_expression_advance(tree)
		int right = ast_expression_sum(tree, depth)
		if (right < 0): return -1
		if ((ast_expression_scalar_value(tree.result_type[left]) && ast_expression_scalar_value(tree.result_type[right])) == 0): return -1
		if (var_binary_operands(tree.result_type[left], tree.result_type[right])): return -1
		int result = shift_result_type(ast_expression_promoted_type(tree.result_type[left]))
		left = expression_ast_add(tree, op, left, right)
		if (left < 0): return -1
		tree.result_type[left] = result
	return -1


# Comparison nodes carry the existing integer setcc byte as their op;
# floats use the existing unordered/swap conventions in the emitter.
int ast_expression_compare(expression_ast* tree, int depth, int equality):
	int left
	if (equality): left = ast_expression_compare(tree, depth, 0)
	else: left = ast_expression_shift(tree, depth)
	while (left >= 0):
		int op = 0
		if (equality):
			if (peek(c"==")): op = 0x94
			if (peek(c"!=")): op = 0x95
		else:
			if (peek(c"<")): op = 0x9c
			if (peek(c"<=")): op = 0x9e
			if (peek(c">")): op = 0x9f
			if (peek(c">=")): op = 0x9d
			if (peek(c"in")): op = 'H'
		if (op == 0): return left
		int op_line = line_number
		int op_diag_line = diag_token_line
		int op_column = diag_token_column
		ast_expression_advance(tree)
		if (op == 'H'):
			if (ast_expression_prepare_value(tree, tree.result_type[left], token_start_offset) == 0): return -1
		int right
		if (equality): right = ast_expression_compare(tree, depth, 0)
		else: right = ast_expression_shift(tree, depth)
		if (right < 0): return -1
		int valid_left = ast_expression_scalar_value(tree.result_type[left])
		if ((op == 'H') && type_is_buffer(tree.result_type[left])): valid_left = 1
		# A comparison of two struct lvalues compares their addresses, as
		# equality_op and relational_op do, with their error at the
		# operator (#532 for '==' and '!=', rust_gap_plan W0.5 for the
		# ordered four)
		int records = (op != 'H') && ast_expression_record_type(tree.result_type[left]) && ast_expression_record_type(tree.result_type[right])
		# A struct-value operand calls the user's operator< or operator==,
		# directly or derived (operator_overload_compare's layer)
		if ((op != 'H') && (ast_expression_record_value(tree.result_type[left]) || ast_expression_record_value(tree.result_type[right]))):
			if (var_binary_operands(tree.result_type[left], tree.result_type[right]) == 0):
				if (ast_expression_prepare_value(tree, tree.result_type[left], token_start_offset) == 0): return -1
				int call = ast_expression_overload_flags(tree, operator_compare_op(op), left, right, operator_compare_flags(op))
				if (call >= 0):
					left = call
					continue
				if ((call == -1) || (records == 0)): return -1
		if (records):
			# No definition: operator_compare_missing's error at the
			# operator, naming the two operand nodes' types
			int event = expression_ast_add(tree, ast_warning, op, op_diag_line)
			if (event < 0): return -1
			tree.high[event] = 3
			tree.symbol[event] = op_line
			tree.generic_arity[event] = op_column
			tree.value[event] = left
			tree.it_slot[event] = right
		else if ((valid_left && ast_expression_scalar_value(tree.result_type[right])) == 0): return -1
		if ((op != 'H') && var_binary_operands(tree.result_type[left], tree.result_type[right])):
			if (ast_expression_var_pair(ast_expression_promoted_type(tree.result_type[left]), ast_expression_promoted_type(tree.result_type[right])) == 0): return -1
		int kind = 0
		if (op == 'H'):
			int container = type_unqualified(tree.result_type[right])
			int want = -1
			if (type_is_map(container)):
				want = type_map_key_type(container)
				kind = 1
			else if (type_is_set(container)):
				want = type_set_key_type(container)
				kind = 2
			else if (type_is_list(container)):
				want = type_list_element_type(container)
				if (ast_expression_scalar_type(want) == 0): return -1
				if (type_is_string(want)): return -1
				kind = 4
				if (hash_key_kind_for_type(want) == 2): kind = 3
			else: return -1
			if (ast_expression_argument_compatible(tree, want, left) == 0): return -1
			if (sym_probe(ast_expression_contains_helper(kind)) < 0): return -1
		int result = shift_result_type(ast_expression_promoted_type(tree.result_type[left]))
		left = expression_ast_add(tree, op, left, right)
		if (left < 0): return -1
		tree.result_type[left] = result
		if (left < 0): return -1
		tree.value[left] = kind
		tree.result_type[left] = type_value(bool_type)
	return -1


int ast_expression_coercion_calls(int want, int got):
	if (type_is_string(want) && type_is_char_pointer(got)): return 1
	return ast_expression_var_coercion_calls(want, got)


# A definite call is enough to suppress the default bool-bitwise hint.
# Unknown implicit calls stay conservative. Count emitted calls, not
# runtime reachability,
# just as operand_is_pure does for a short-circuited operand.
int ast_expression_has_call(expression_ast* tree, int first, int end):
	for i in range(first, end):
		int op = tree.op[i]
		if (op == ast_list_it): return 1
		if ((op == 'O') || (op == 'Z')): return 1
		if ((op == 'I') && bounds_mode): return 1
		if ((op == 0x94) || (op == 0x95)):
			if (type_is_string(type_unqualified(tree.result_type[tree.left[i]])) && type_is_string(type_unqualified(tree.result_type[tree.right[i]]))): return 1
		if (op == 'D'):
			if (tree.high[i]): return 1
			int entry = tree.left[i]
			while (entry >= 0):
				int want = type_get_field_type_at(tree.value[i], tree.value[entry])
				int got = ast_expression_promoted_type(tree.result_type[tree.left[entry]])
				if (ast_expression_coercion_calls(want, got)): return 1
				entry = tree.next_arg[entry]
		if ((op == ast_propagate) && (for_cleanup_count() > 0)): return 1
		if ((op == ast_propagate) && (defer_count() > 0)): return -1
		if ((op == ast_nd_index) || (op == ast_nd_store) || (op == ast_nd_read)): return 1
		if ((op == 'y') && ((tree.value[i] != 21) || tree.high[i])): return 1
		if ((op == '+') || (op == '-') || (op == '*') || (op == '/') || (op >= 0x90)):
			if (var_binary_operands(tree.result_type[tree.left[i]], tree.result_type[tree.right[i]])): return 1
		if (op == 'K'):
			if (ast_expression_coercion_calls(tree.value[i], ast_expression_promoted_type(tree.result_type[tree.left[i]]))): return 1
		if (op == '='):
			if (ast_expression_coercion_calls(tree.result_type[tree.left[i]], ast_expression_promoted_type(tree.result_type[tree.right[i]]))): return 1
		if (op == '?'):
			if (ast_expression_coercion_calls(ast_expression_promoted_type(tree.result_type[tree.right[i]]), ast_expression_promoted_type(tree.result_type[tree.high[i]]))): return 1
		if ((op == 'x') && (tree.value[i] != 5)): return 1
		if ((tree.op[i] == 'l') || (tree.op[i] == 'z') || (tree.op[i] == 'G') || (tree.op[i] == 'W') || (tree.op[i] == 'X') || (tree.op[i] == 'Y') || (tree.op[i] == 'J') || (tree.op[i] == 'C') || (tree.op[i] == 'F') || (tree.op[i] == 'P') || (tree.op[i] == 'j') || (tree.op[i] == 'N') || (tree.op[i] == 'V') || (tree.op[i] == 'M') || (tree.op[i] == 'm') || (tree.op[i] == 'q') || (tree.op[i] == 'w') || (tree.op[i] == 'H') || (tree.op[i] == 'E')): return 1
	return 0


int ast_expression_bitwise(expression_ast* tree, int depth, int level):
	int first_node = tree.count
	int left
	if (level): left = ast_expression_bitwise(tree, depth, level - 1)
	else: left = ast_expression_compare(tree, depth, 1)
	int op = '&'
	char* spelling = c"&"
	if (level == 1):
		op = '^'
		spelling = c"^"
	if (level == 2):
		op = '|'
		spelling = c"|"
	if (left < 0): return -1
	# P1.1: the chain facts are pure queries of the first operand; only a
	# following operator needs them, so most operands skip the node scan.
	int chain_is_bool = 0
	int chain_has_call = 0
	int chain_known = 0
	while ((left >= 0) && (token_start_offset < tree.end_offset) && peek(spelling)):
		if (chain_known == 0):
			chain_is_bool = operand_is_bool_condition(tree.result_type[left])
			chain_has_call = ast_expression_has_call(tree, first_node, tree.count)
			chain_known = 1
		int op_line = line_number
		int op_diag_line = diag_token_line
		int op_column = diag_token_column
		ast_expression_advance(tree)
		int right_first = tree.count
		int right
		if (level): right = ast_expression_bitwise(tree, depth, level - 1)
		else: right = ast_expression_compare(tree, depth, 1)
		if (right < 0): return -1
		int lt = tree.result_type[left]
		int rt = tree.result_type[right]
		if ((ast_expression_scalar_value(lt) && ast_expression_scalar_value(rt)) == 0): return -1
		if (var_binary_operands(lt, rt)): return -1
		int right_is_bool = operand_is_bool_condition(rt)
		int right_has_call = ast_expression_has_call(tree, right_first, tree.count)
		if (condition_context && (op != '^') && chain_is_bool && right_is_bool):
			if ((check_bool_ops_mode == 0) && ((chain_has_call < 0) || (right_has_call < 0))): return -1
			if (check_bool_ops_mode || ((chain_has_call || right_has_call) == 0)):
				int event = expression_ast_add(tree, ast_warning, op, op_diag_line)
				if (event < 0): return -1
				tree.high[event] = 3
				tree.symbol[event] = op_line
				tree.generic_arity[event] = op_column
		chain_is_bool = chain_is_bool && right_is_bool
		chain_has_call = chain_has_call || right_has_call
		left = expression_ast_add(tree, op, left, right)
		if (left < 0): return -1
		tree.result_type[left] = integer_result_type(ast_expression_promoted_type(lt), ast_expression_promoted_type(rt))
	return left


# A whole same-precedence chain is one node, matching the streaming
# grammar's single branch target and final booleanization. Grouped
# subchains remain separate nodes, even when their operator is the same.
int ast_expression_logic(expression_ast* tree, int depth, int is_or):
	int first
	if (is_or): first = ast_expression_logic(tree, depth, 0)
	else: first = ast_expression_bitwise(tree, depth, 2)
	if (first < 0): return -1
	char* spelling = c"&&"
	int op = 'a'
	if (is_or):
		spelling = c"||"
		op = 'o'
	if (peek(spelling) == 0): return first
	if (ast_expression_scalar_value(tree.result_type[first]) == 0): return -1
	int id = expression_ast_add(tree, op, first, -1)
	if (id < 0): return -1
	tree.result_type[id] = type_value(bool_type)
	int previous = first
	while (ast_expression_accept(tree, spelling)):
		int child
		if (is_or): child = ast_expression_logic(tree, depth, 0)
		else: child = ast_expression_bitwise(tree, depth, 2)
		if (child < 0): return -1
		if (ast_expression_scalar_value(tree.result_type[child]) == 0): return -1
		tree.next_arg[previous] = child
		previous = child
	return id


int ast_expression_conditional(expression_ast* tree, int depth):
	if ((depth > 1000) || (expr_nesting_depth + depth >= 1000)): return -1
	int condition = ast_expression_logic(tree, depth, 1)
	if ((condition < 0) || (token_start_offset >= tree.end_offset) || (peek(c"?") == 0)): return condition
	int ct = tree.result_type[condition]
	if ((ast_expression_scalar_value(ct) || type_is_buffer(ct)) == 0): return -1
	# A wresult pointer's '?' belongs to postfix error propagation.
	if (result_propagate_struct(type_real(ct)) >= 0): return -1
	ast_expression_advance(tree)
	if (ast_expression_prepare_value(tree, ct, token_start_offset) == 0): return -1
	int yes = ast_expression_assignment(tree, depth + 1)
	if ((yes < 0) || (peek(c":") == 0)): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[yes], token_start_offset) == 0): return -1
	ast_expression_advance(tree)
	int no = ast_expression_conditional(tree, depth + 1)
	if (no < 0): return -1
	if ((ast_expression_scalar_value(tree.result_type[yes]) || type_is_buffer(tree.result_type[yes])) == 0): return -1
	if ((ast_expression_scalar_value(tree.result_type[no]) || type_is_buffer(tree.result_type[no])) == 0): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[no], token_start_offset) == 0): return -1
	int yt = ast_expression_promoted_type(tree.result_type[yes])
	int nt = ast_expression_promoted_type(tree.result_type[no])
	int result = yt
	int decay = 0
	int yslice = type_get_kind(type_unqualified(yt)) == type_kind_slice_value
	int nslice = type_get_kind(type_unqualified(nt)) == type_kind_slice_value
	if (yt == 3):
		result = nt
		if (nslice):
			decay = 1
			result = ast_expression_pointer_type(tree, type_unqualified(type_get_element_type(type_unqualified(nt))), token_start_offset)
	else if (type_decays_to_pointer(nt, yt) || (yslice && (nt == 3))):
		decay = 2
		result = nt
		if (nt == 3): result = ast_expression_pointer_type(tree, type_unqualified(type_get_element_type(type_unqualified(yt))), token_start_offset)
	if (result < 0): return -1
	if ((types_compatible(type_real(result), type_real(nt)) || type_decays_to_pointer(type_real(result), type_real(nt))) == 0): return -1
	if ((result == string_literal_type) && (nt != string_literal_type)): result = string_value_type
	int id = expression_ast_add(tree, '?', condition, yes)
	if (id < 0): return -1
	tree.high[id] = no
	tree.value[id] = decay
	if ((conditional_arm_is_value(result) || type_is_value(result)) == 0): result = type_value(type_real(result))
	tree.result_type[id] = result
	return id


# Stores retain their lint events without reporting them during probing.
# Unsupported assignments still roll back before binding uses or emission.
int ast_expression_assignment(expression_ast* tree, int depth):
	if ((depth > 1000) || (expr_nesting_depth + depth >= 1000)): return -1
	# Each entry corresponds to expression(), including groups, arguments,
	# indexes and assignment RHSs. The ternary else arm does not reset it.
	tree.readonly = 0
	int lhs_serial = token_serial
	int left = ast_expression_conditional(tree, depth)
	if (left < 0): return -1
	int op = compound_assign_op()
	if ((op == 0) && (peek(c"=") == 0)): return left
	if (tree.op[left] == ast_nd_index): return ast_expression_ndarray_store(tree, left, op, depth)
	if (tree.readonly): return -1
	int lt = tree.result_type[left]
	int map_store = tree.op[left] == 'm'
	if (map_store): lt = type_map_value_type(tree.value[left])
	if (type_is_value(lt) || (lt == 3) || type_is_const(lt)): return -1
	if (ast_expression_data_value(lt) == 0): return -1
	if (type_is_array(lt)): return -1
	if (op && ast_expression_record_type(lt)): return -1
	if (op && type_is_buffer(type_canonical(lt))): return -1
	int lhs_tokens = token_serial - lhs_serial
	int eq_line = diag_token_line
	int eq_column = diag_token_column
	ast_expression_advance(tree)
	int self_assign = 0
	if (lint_mode && (op == 0) && (map_store == 0) && lint_file_active()):
		if (lint_cond_start):
			int event = expression_ast_add(tree, ast_warning, eq_line, eq_column)
			if (event < 0): return -1
			tree.high[event] = 4
			tree.value[event] = expr_nesting_depth + depth - 1 + tree.lint_depth_bias
			tree.symbol[event] = tree.lint_group_depth
		if (lhs_tokens == 1):
			if ((tree.op[left] == 'v') && peek(table + tree.value[left])): self_assign = 1
			if ((tree.op[left] == ast_list_it_value) && peek(c"it")): self_assign = 2
	int rhs_serial = token_serial
	# Pending container stores do not add the scalar store's nesting
	# frame around their RHS in the streaming lint model.
	int rhs_bias = tree.lint_depth_bias
	if (map_store): tree.lint_depth_bias = rhs_bias - 1
	int right = ast_expression_assignment(tree, depth + 1)
	tree.lint_depth_bias = rhs_bias
	if (right < 0): return -1
	int rhs_tokens = token_serial - rhs_serial
	if (tree.whole_expression && (token_start_offset == tree.end_offset)): rhs_tokens = rhs_tokens + 1
	if (self_assign && (rhs_tokens == 1)):
		int event = expression_ast_add(tree, ast_warning, eq_line, eq_column)
		if (event < 0): return -1
		tree.high[event] = 5
		tree.symbol[event] = self_assign == 2
		if (self_assign == 1): tree.value[event] = tree.value[left]
	if (ast_expression_data_value(tree.result_type[right]) == 0): return -1
	if (op && (type_is_array(tree.result_type[right]) || type_is_slice(tree.result_type[right]))): return -1
	if (ast_expression_prepare_value(tree, tree.result_type[right], token_start_offset) == 0): return -1
	int rt = ast_expression_promoted_type(tree.result_type[right])
	if (op && var_binary_operands(lt, rt)): return -1
	if (ast_expression_record_type(lt) != ast_expression_record_value(rt)): return -1
	int result = rt
	if (op):
		int kind = binary_float_kind(ast_expression_promoted_type(lt), rt)
		if (kind && ((op != '+') && (op != '-') && (op != '*') && (op != '/'))): return -1
		result = integer_result_type(ast_expression_promoted_type(lt), rt)
		if ((op == 'l') || (op == 'r')): result = integer_result_type(ast_expression_promoted_type(lt), 3)
		if (kind): result = float_binary_result_type(kind)
	if (op):
		if (types_compatible_with_expression(lt, result) == 0): return -1
		# park_compound's coerce_checked (grammar/pending_element.w)
		if (map_store):
			if (ast_expression_conversion(tree, c"map assignment", -1, 0, lt, result, -1) == 0): return -1
	else:
		char* context = c"assignment"
		if (map_store): context = c"map assignment"
		if (ast_expression_checked_argument(tree, context, lt, right) == 0): return -1
	if (map_store && type_is_string(lt) && type_is_char_pointer(rt)):
		if (sym_probe(c"str_from_cstr") < 0): return -1
	int node_op = '='
	if (map_store): node_op = 'w'
	int id = expression_ast_add(tree, node_op, left, right)
	if (id < 0): return -1
	tree.value[id] = op
	# Built by the statement's own expression() call (depth 1), not by a
	# group's, an argument's or a right side's: the streaming '=' reads
	# its stmt_context from the same distinction, and the retained
	# emitter's keep_eax must agree with it byte for byte.
	tree.high[id] = depth == 1
	tree.result_type[id] = type_value(lt)
	if ((op == 0) && (map_store == 0)): tree.result_type[id] = type_value(type_strip_gpu(lt))
	return id


int ast_expression_increment(expression_ast* tree, int child, int op):
	if (child < 0): return -1
	int type = tree.result_type[child]
	if (tree.readonly || type_is_value(type) || (type == 3) || (type == 4) || type_is_const(type)): return -1
	if (tree.op[child] == 'm'): return -1
	if (ast_expression_scalar_type(type) == 0): return -1
	if (type_is_buffer(type_canonical(type)) || type_is_var(type_unqualified(type))): return -1
	int id = expression_ast_add(tree, 'U', child, -1)
	if (id < 0): return -1
	tree.value[id] = op
	tree.result_type[id] = type_value(type)
	return id


# Parallel assignment is admitted only by the whole statement entry.
# Pair nodes separate sibling links from any nested call's argument list.
int ast_expression_parallel(expression_ast* tree, int first):
	if (token_newline): return -1
	int head = -1
	int tail = -1
	int lhs = first
	while (1):
		int type = tree.result_type[lhs]
		if (tree.readonly || type_is_value(type) || (type == 3) || (type == 4) || type_is_const(type)): return -1
		if (tree.op[lhs] == 'm'): return -1
		if (ast_expression_scalar_type(type) == 0): return -1
		int pair = expression_ast_add(tree, 'T', lhs, -1)
		if (pair < 0): return -1
		if (head < 0): head = pair
		else: tree.next_arg[tail] = pair
		tail = pair
		if (ast_expression_accept(tree, c",") == 0): break
		tree.readonly = 0
		lhs = ast_expression_conditional(tree, 2)
		if (lhs < 0): return -1
	if (ast_expression_accept(tree, c"=") == 0): return -1
	int pair = head
	while (pair >= 0):
		int rhs = ast_expression_assignment(tree, 2)
		if (rhs < 0): return -1
		if (ast_expression_scalar_value(tree.result_type[rhs]) == 0): return -1
		int want = tree.result_type[tree.left[pair]]
		if (ast_expression_prepare_value(tree, tree.result_type[rhs], token_start_offset) == 0): return -1
		# multi_assign's coerce_checked
		if (ast_expression_conversion(tree, c"assignment", -1, 0, want, ast_expression_promoted_type(tree.result_type[rhs]), rhs) == 0): return -1
		if (ast_expression_argument_compatible(tree, want, rhs) == 0): return -1
		if (type_is_string(want) && type_is_char_pointer(ast_expression_promoted_type(tree.result_type[rhs]))):
			if (sym_probe(c"str_from_cstr") < 0): return -1
		tree.right[pair] = rhs
		pair = tree.next_arg[pair]
		if (pair >= 0):
			if (ast_expression_accept(tree, c",") == 0): return -1
		else if (peek(c",")): return -1
	int id = expression_ast_add(tree, 'A', head, -1)
	if (id < 0): return -1
	tree.result_type[id] = type_value(tree.result_type[lhs])
	return id


# Snapshot native stack bindings after semantic replay. Their address is
# relative to the operand stack at emission, but the declaration slot,
# argument-frame size and aggregate width belong to the resolved operand.
# Names share the growing decoded-text arena with literal chunks.
void ast_expression_capture_stack_bindings(expression_ast* tree):
	if (target_isa == 3): return
	for id in range(tree.count):
		if (tree.op[id] == 'v'):
			int sym = tree.symbol[id]
			int scope = table[sym + 1]
			if ((scope == 'L') || (scope == 'A')):
				int words = type_stack_words(tree.result_type[id])
				int offset = 0 - sym_value_at(sym) - words
				if (scope == 'A'): offset = offset + number_of_args + 2
				tree.binding_offset[id] = offset
				char* name = table + tree.value[id]
				int length = strlen(name) + 1
				expression_ast_text_reserve(tree, length)
				tree.binding_name[id] = tree.text_used
				for i in range(length): tree.text[tree.text_used + i] = name[i]
				tree.text_used = tree.text_used + length


# Commit one node's source-ordered events at token offset at: literal
# decoding, committed symbol uses, generic commits and replayed
# diagnostics. The current token is the source token at that offset.
void ast_expression_replay_event(expression_ast* tree, int id, int at):
	if ((tree.op[id] == ast_warning) && (tree.offset[id] == at)): ast_expression_replay_warning(tree, id)
	if ((tree.op[id] == 'z') && (tree.offset[id] == at)):
		sym_lookup(table + tree.value[id])
		ns_private_check(table + tree.value[id])
	if ((tree.op[id] == 'M') && (tree.value[id] & 256) && (tree.offset[id] == at)): sym_lookup(c"it")
	if ((tree.op[id] == 'W') && (tree.offset[id] == at)):
		int before = type_count()
		generic_infer_shapes(tree.value[id])
		assert1(before == type_count())
	if (((tree.op[id] == 'G') || (tree.op[id] == 'W') || (tree.op[id] == ast_generic_reference)) && (tree.generic_offset[id] == at)): ast_expression_commit_generic(tree, id)
	if ((tree.op[id] == ast_template_format) && (tree.offset[id] == at)): template_take_spec()
	if ((tree.op[id] == 't') && (tree.offset[id] == at)):
		if (tree.high[id]): get_token_template_chunk()
		int length = template_process_chunk(tree.value[id])
		if (length):
			validate_utf8_literal(length)
			token[length] = 0
		expression_ast_text_reserve(tree, length + 1)
		for j in range(length): tree.text[tree.text_used + j] = token[j]
		tree.text[tree.text_used + length] = 0
		tree.value[id] = tree.text_used
		tree.high[id] = length
		tree.text_used = tree.text_used + length + 1
	if ((tree.op[id] == 0) && (tree.offset[id] == at)):
		int outer_cast = cast_context
		cast_context = tree.in_cast[id]
		tree.value[id] = int_literal_value(0)
		lit_note(tree.value[id], 0)
		cast_context = outer_cast
	if ((tree.op[id] == 'h') && (tree.offset[id] == at)):
		tree.value[id] = char_literal_value()
		lit_note(tree.value[id], 0)
	if (((tree.op[id] == 's') || (tree.op[id] == 'S')) && (tree.offset[id] == at)):
		int length = process_string_literal_from(tree.value[id])
		if (tree.op[id] == 'S'): validate_utf8_literal(length)
		token[length] = 0
		expression_ast_text_reserve(tree, length + 1)
		tree.value[id] = tree.text_used
		tree.high[id] = length
		for j in range(length + 1): tree.text[tree.text_used + j] = token[j]
		tree.text_used = tree.text_used + length + 1
	if ((tree.op[id] == 'f') && (tree.offset[id] == at)):
		if (word_size == 8):
			float64_bits_from_token()
			tree.value[id] = float64_literal_lo
			tree.high[id] = float64_literal_hi
		else: tree.value[id] = float32_bits_from_token()
	if (((tree.op[id] == 'v') || (tree.op[id] == 'C') || (tree.op[id] == 'X')) && (tree.offset[id] == at)):
		if (tree.qualified[id] == 0):
			import_warn_unqualified(token)
			import_warn_transitive(token)
		script_profile_identifier(token)
		strcpy(last_identifier, token)
		# This is the committed use: update unused-local tracking
		# only now, at the same source token as identifier().
		sym_lookup(token)


# Nodes whose events need the source token at their offset.
int ast_expression_offset_event(expression_ast* tree, int id):
	int op = tree.op[id]
	if ((op == ast_warning) || (op == 'z') || (op == 'W') || (op == 0) || (op == 'h')): return 1
	if ((op == 's') || (op == 'S') || (op == 'f') || (op == 'v') || (op == 'C') || (op == 'X')): return 1
	if ((op == 't') || (op == ast_template_format)): return 1
	return (op == 'M') && (tree.value[id] & 256)


# Template chunks and specs are lexed again by their events, and a typed
# parse that shortened the root at a statement colon lexed past the
# replay's virtual end. Those roots replay by lexing their tokens again.
int ast_expression_needs_relex(expression_ast* tree, int end, int bound):
	if (end != bound): return 1
	for id in range(tree.count):
		if ((tree.op[id] == 't') || (tree.op[id] == ast_template_format)): return 1
	return 0


# Replay a root by lexing it again from its first token: the original
# source-ordered visit, kept for the roots whose events lex.
void ast_expression_replay_by_lexing(expression_ast* tree, int end):
	ast_relex_replays = ast_relex_replays + 1
	while (token_start_offset < end):
		ast_tokens_replayed = ast_tokens_replayed + 1
		# grammar/type_check.w's constant-true conditions
		if ((token[0] == 't') && (strcmp(token, c"true") == 0)): flow_true_serial = token_serial
		for i in range(tree.types_count):
			if (tree.pointer_offsets[i] == token_start_offset): ast_expression_commit_pointer(tree, i)
		for id in range(tree.count): ast_expression_replay_event(tree, id, token_start_offset)
		ast_expression_advance(tree)


# Replay a root from its token records: the parse already left the lexer
# exactly where lexing the root again would, so only tokens that carry
# events are re-established, in source order, and then that end state is
# restored. Events at one token keep the original visit order: staged
# pointer records first, then nodes by arena index (a node's offset event
# before its generic commit). Events at offsets that are not token
# starts before the end never fire, as in the lexing visit.
void ast_expression_replay_recorded(expression_ast* tree, int end):
	tokenizer_snapshot finish
	int finish_text = -1
	int tokens = tree.token_count
	while ((tokens > 0) && (tree.tokens[(tokens - 1) * expression_ast_token_fields] >= end)): tokens = tokens - 1
	# Entries are (token, value) pairs; a negative value is a pointer
	# record, otherwise a node id. Insertion order is the visit order, so
	# a stable sort by token gives the lexing visit's sequence.
	int* entries = expression_ast_replay_workspace(tree, tokens)
	int used = 0
	for i in range(tree.types_count):
		int k = expression_ast_token_at(tree, tree.pointer_offsets[i])
		if ((k >= 0) && (k < tokens)):
			entries[used * 2] = k
			entries[used * 2 + 1] = -1 - i
			used = used + 1
	for id in range(tree.count):
		int k = -1
		if (ast_expression_offset_event(tree, id)):
			k = expression_ast_token_at(tree, tree.offset[id])
			if (k >= tokens): k = -1
		if (k >= 0):
			entries[used * 2] = k
			entries[used * 2 + 1] = id
			used = used + 1
		if ((tree.op[id] == 'G') || (tree.op[id] == 'W') || (tree.op[id] == ast_generic_reference)):
			int g = expression_ast_token_at(tree, tree.generic_offset[id])
			if ((g >= 0) && (g < tokens) && (g != k)):
				entries[used * 2] = g
				entries[used * 2 + 1] = id
				used = used + 1
	if (used <= 32):
		for i in range(1, used):
			int key = entries[i * 2]
			int value = entries[i * 2 + 1]
			int j = i
			while ((j > 0) && (entries[(j - 1) * 2] > key)):
				entries[j * 2] = entries[(j - 1) * 2]
				entries[j * 2 + 1] = entries[(j - 1) * 2 + 1]
				j = j - 1
			entries[j * 2] = key
			entries[j * 2 + 1] = value
	else:
		# Stable counting sort by token index. Large expressions must not
		# make source-order diagnostics quadratic in their node count.
		int* ordered = &entries[used * 2]
		int* starts = &ordered[used * 2]
		for i in range(tokens): starts[i] = 0
		for i in range(used): starts[entries[i * 2]] = starts[entries[i * 2]] + 1
		int total = 0
		for i in range(tokens):
			int count = starts[i]
			starts[i] = total
			total = total + count
		for i in range(used):
			int key = entries[i * 2]
			int at = starts[key]
			ordered[at * 2] = key
			ordered[at * 2 + 1] = entries[i * 2 + 1]
			starts[key] = at + 1
		entries = ordered
	int current = -1
	for e in range(used):
		int k = entries[e * 2]
		int value = entries[e * 2 + 1]
		if (value < 0): ast_expression_commit_pointer(tree, -1 - value)
		else:
			if (k != current):
				if (finish_text < 0):
					tokenizer_snapshot_save(&finish)
					finish_text = expression_ast_save_token_text(tree)
				expression_ast_enter_token(tree, k)
				ast_tokens_replayed = ast_tokens_replayed + 1
				current = k
			ast_expression_replay_event(tree, value, tree.tokens[k * expression_ast_token_fields])
	# grammar/type_check.w's constant-true conditions: the last 'true'
	# token the lexing visit would have passed.
	for id in range(tree.count):
		if ((tree.op[id] == 'c') && (tree.value[id] == 1) && (tree.result_type[id] == type_value(bool_type))):
			int t = expression_ast_token_at(tree, tree.offset[id])
			if ((t >= 0) && (t < tokens)):
				int serial = tree.tokens[t * expression_ast_token_fields + 11]
				if (serial > flow_true_serial): flow_true_serial = serial
	if (finish_text >= 0):
		# Lexing the root again would leave the token buffer holding the
		# last token as its own events decoded it in place, when the root
		# ends virtually right after that token; any later token would
		# have overwritten it with the probe's final spelling.
		int keep = (current == tokens - 1) && (finish.byte_offset == tree.tokens[current * expression_ast_token_fields + 7])
		# A replayed diagnostic may have re-read its source line through
		# the fd; return getchar to the probe's end position as well.
		getchar_seek(finish.file, finish.byte_offset)
		tokenizer_snapshot_restore_fields(&finish)
		if (keep == 0): tokenizer_set_token_text(tree.token_text + finish_text, finish.token_i)


# Called immediately after primary_expr consumes an opening '('. The
# speculative pass builds the tree without decoding literals or emitting
# code, recording each token's lexer state as it goes. A declined probe
# restores *all* changed state before falling back. An accepted probe
# keeps the lexer where its parse left it (exactly where lexing the root
# again would) and replays the literal/diagnostic events in source order
# from the token records; template roots still restore and lex again.
# The arena unwinds with the caller's stack on recovery. Preparation
# returns a decoded root in the caller-owned arena, or -1 for fallback;
# it emits no expression code. Symbols/types and source diagnostics
# commit only after the probe succeeds.
# Outside any probe: instantiate every generic record application among
# the tokens before end through the streaming type grammar, then restore
# the lexer. Returns 1 when that registered a new type.
int ast_expression_instantiate_records(int end):
	tokenizer_snapshot entry
	tokenizer_snapshot_save(&entry)
	char* text = strclone(token)
	int entry_indirection = pointer_indirection
	int before = type_count()
	int member = 0
	while ((token_start_offset < end) && (token[0] != 0)):
		if ((member == 0) && (nextc == '[') && generic_record_ctor_ready()):
			generic_struct_type()
			member = 0
		else:
			member = peek(c".")
			get_token()
	getchar_seek(file, entry.byte_offset)
	tokenizer_snapshot_restore(&entry, text)
	free(text)
	pointer_indirection = entry_indirection
	return type_count() > before


int ast_expression_prepare_probe(expression_ast* tree, int group_offset, int whole):
	if (ast_expressions_mode == 0): return -1
	ast_generic_record_missing = 0
	# Keep the streaming parser's pending lvalue/call/statement machinery
	# out of this first island. Expanding that boundary needs its own
	# semantic nodes and tests, rather than discarding parser state.
	if (hash_index_pending || nd_index_pending || expression_lhs_readonly): return -1
	if (increment_statement_context || generic_pending_call_signature || generic_pending_call_name): return -1
	int end = ast_expression_boundary(group_offset, whole)
	if (end < 0): return -1
	expression_ast_bind(tree)
	tree.count = 0
	tree.text_used = 0
	tree.types_base = type_count()
	tree.types_count = 0
	tree.type_names_used = 0
	tree.pending_buffer_types = 0
	tree.readonly = 0
	tree.it_binding = -1
	tree.lint_group_depth = lint_cond_paren_depth
	tree.lint_depth_bias = 0
	tree.whole_expression = whole
	tree.end_offset = end
	tree.cast_depth = cast_context
	int bound = end
	tokenizer_snapshot entry
	tokenizer_snapshot_save(&entry)
	ast_tokenizer_snapshots = ast_tokenizer_snapshots + 1
	int entry_indirection = pointer_indirection
	# Record 0 is the entry token; its text also restores a decline.
	expression_ast_record_token(tree)
	tree.recording = 1
	int root = -1
	int prefix = 0
	if (whole > 1): prefix = increment_op()
	if (prefix):
		ast_expression_advance(tree)
		int child = ast_expression_unary(tree, 1)
		root = ast_expression_increment(tree, child, prefix)
	else:
		root = ast_expression_assignment(tree, 1)
		if ((root >= 0) && (whole > 1) && (token_newline == 0)):
			int postfix = increment_op()
			if (postfix):
				ast_expression_advance(tree)
				root = ast_expression_increment(tree, root, postfix)
	if ((root >= 0) && (whole > 1) && peek(c",")): root = ast_expression_parallel(tree, root)
	tree.recording = 0
	# Preflight cannot distinguish postfix '?' from a ternary opener.
	# A typed parse may finish at a statement colon before that bound.
	if ((root >= 0) && whole && (token_start_offset < end) && peek(c":")):
		end = token_start_offset
		tree.end_offset = end
	# Unlike a primary expression, cast/sizeof finish in the unary
	# grammar and cannot acquire a postfix call. Preflight conservatively
	# includes a following '(' across a newline; only a successful typed
	# parse proves that it begins the next statement. Stop before the
	# intervening whitespace so replay leaves that token's diagnostics
	# deferred until the completed expression has been emitted.
	if ((root >= 0) && whole && token_newline && (token_start_offset < end) && peek(c"(")):
		int following = token_start_offset
		int previous = expression_ast_token_at(tree, following) - 1
		if (previous >= 0):
			end = tree.tokens[previous * expression_ast_token_fields + 7] - 1
			tree.end_offset = end
			for i in range(tree.types_count):
				if (tree.pointer_offsets[i] == following): tree.pointer_offsets[i] = end
			for id in range(tree.count):
				if ((tree.op[id] == ast_warning) && (tree.offset[id] == following)): tree.offset[id] = end
			token_start_offset = end
	int accepted = (root >= 0) && (token_start_offset == end)
	if (whole == 0): accepted = accepted && peek(c")")
	if (accepted): accepted = ast_expression_data_value(tree.result_type[root]) || (tree.result_type[root] == type_value(0))
	ast_expression_restore_types(tree)
	pointer_indirection = entry_indirection
	int relex = 1
	if (accepted): relex = ast_expression_needs_relex(tree, end, bound)
	if (relex):
		getchar_seek(file, entry.byte_offset)
		tokenizer_snapshot_restore(&entry, tree.token_text + tree.tokens[10])
	if (accepted == 0):
		if (ast_generic_record_missing && (ast_generic_record_retry == 0)):
			ast_generic_record_missing = 0
			if (ast_expression_instantiate_records(bound)):
				ast_generic_record_retry = 1
				int retried = ast_expression_prepare_probe(tree, group_offset, whole)
				ast_generic_record_retry = 0
				return retried
		ast_body_layout_suspend()
		return -1
	if (relex): ast_expression_replay_by_lexing(tree, end)
	else: ast_expression_replay_recorded(tree, end)
	for i in range(tree.types_count):
		if (tree.pointer_offsets[i] == end): ast_expression_commit_pointer(tree, i)
	ast_expression_capture_stack_bindings(tree)
	ast_body_expression_layout(tree)
	return root


# A declined complete parse can still let streaming subexpressions retain
# smaller trees. Preserve the missing outer semantics on the enclosing
# statement so a safety pass cannot certify those fragments as the whole.
int ast_expression_prepare_at(expression_ast* tree, int group_offset, int whole):
	int root = ast_expression_prepare_probe(tree, group_offset, whole)
	if ((root < 0) && ast_retain_mode):
		int parent = retained_parent
		while (parent >= 0):
			retained_record* node = retained_record_at(parent)
			if ((node.kind == retained_statement) || (node.kind == retained_function)):
				node.expression_fallback = 1
				break
			parent = node.parent
	return root


# A prepared tree keeps the final token virtual until emission finishes.
# The grammar completes that token before coercion or statement termination;
# backend visitors do not advance it while lowering the prepared tree.
void ast_expression_finish_prepared(expression_ast* tree):
	if (tree.whole_expression):
		token_start_offset = tree.final_token_offset
		get_token()
	# A virtual root terminator is lexed only after emission. Warnings
	# on the completed root use that real following token's location.
	for id in range(tree.count):
		if ((tree.op[id] == ast_warning) && (tree.offset[id] == tree.end_offset)): ast_expression_replay_warning(tree, id)
	ast_expressions_emitted = ast_expressions_emitted + 1


# Compatibility entry for expression grammar callers. Statement grammar
# invokes the same two phases explicitly around its backend visitors.
int ast_expression_emit_prepared(expression_ast* tree, int root):
	int type = emit_prepared_expression_ast(tree, root)
	ast_expression_finish_prepared(tree)
	return type


int ast_expression_try_at(int group_offset, int whole):
	# A tree in discard position emits its root as a condition chain
	# (grammar/cond_branch.w, code_generator/expression_ast.w)
	int discard = cond_discard_match()
	expression_ast tree
	int root = ast_expression_prepare_at(&tree, group_offset, whole)
	if (root < 0): return -1
	ast_cond_discard = discard
	return ast_expression_emit_prepared(&tree, root)


int ast_expression_try(int group_offset):
	return ast_expression_try_at(group_offset, 0)


int ast_expression_try_root(int statement_context):
	int result = ast_expression_try_at(token_start_offset, 1 + statement_context)
	if (result != -1):
		ast_roots_emitted = ast_roots_emitted + 1
		return result
	ast_roots_fallback = ast_roots_fallback + 1
	ast_body_layout_suspend()
	if (ast_audit_mode):
		diag_write_cstr(c"{\"ast_fallback\": true, ")
		diag_write_json_field(c"file", filename)
		diag_write_cstr(c", ")
		diag_write_json_int_field(c"line", diag_token_line)
		diag_write_cstr(c", ")
		diag_write_json_int_field(c"column", diag_token_column)
		diag_write_cstr(c", ")
		diag_write_json_field(c"token", token)
		diag_write_cstr(c"}\n")
		write(2, diag_out_buffer, diag_out_buffer_pos)
		diag_out_buffer_pos = 0
	if (ast_required_mode): error(c"AST-required compilation encountered an unsupported expression")
	return -1
