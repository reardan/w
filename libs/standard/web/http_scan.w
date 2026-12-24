# HTTP/1.1 message reading, written once for unchecked and checked
# callers: lines, header fields, the Content-Length and chunked body
# framings and their limits. libs/standard/web/http_server_scan.w adds
# what only a request has (the request line, the rules that pick a
# request's framing) and libs/standard/web/http_client_scan.w what only
# a response has (the status line, interim responses, the rules that
# pick a response's framing).
#
# Every function is generic over the sequences it touches and reaches
# them only by indexing: `I data` is the bytes that arrived, `L line`
# is storage for one line. libs/standard/web/http_server.w and
# libs/standard/web/http_client.w instantiate them with char* (the
# connection's read buffer and a malloc'd line);
# libs/standard/web/http_server_checked.w and
# libs/standard/web/http_client_checked.w with a `ref byte[]` view and
# a `refmut byte[]`, where every index is bounds checked. The scalars
# live in http_scan_state, a record with no pointer in it, passed as
# the type parameter S: http_scan_state* in one build and
# `refmut http_scan_state*` in the other. Nothing here names a pointer
# type, a global, a constant or a string literal, so this file
# compiles under --safe with no unsafe: block
# (docs/projects/safe_mode_adoption.md, "One source, two
# instantiations").
#
# The reader is a state machine that takes whatever bytes have arrived
# and stops when they run out, so reading from the socket stays with
# the caller. It never looks at a byte twice and never needs one back:
# the caller passes data[s.pos .. end), the reader advances s.pos, and
# when it reports the end of a message s.pos is the first byte of the
# next one.
#
# A line is gathered into `line` because the bytes it came from may be
# gone before it is complete (the unchecked caller's buffer is refilled
# from the socket). Text inside a line is read the way the C string
# functions the parser was first written with read it: it ends at the
# first NUL byte. The request "GET / HTTP/1.1\0junk" is therefore the
# request "GET / HTTP/1.1"; see the adoption record.


# The limits. One line (start line, header line, chunk-size line or
# trailer line), not counting its line ending.
int http_scan_max_line():
	return 8192


# A whole header block or trailer block: the lines' lengths, each plus
# two for its line ending.
int http_scan_max_head_bytes():
	return 65536


# Header lines in one block.
int http_scan_max_head_lines():
	return 100


# One chunk of a chunked body.
int http_scan_max_chunk():
	return 8388608


# A Content-Length value, and the total of a chunked request body.
int http_scan_max_length():
	return 1073741824


# Where the reader is (s.phase).
int http_phase_start():
	return 0


int http_phase_headers():
	return 1


int http_phase_length():
	return 2


int http_phase_chunk_size():
	return 3


int http_phase_chunk_data():
	return 4


# After a chunk's data: a carriage return or a line feed must follow.
int http_phase_chunk_end():
	return 5


# After that carriage return: a line feed must follow.
int http_phase_chunk_end_lf():
	return 6


int http_phase_trailers():
	return 7


# A body that runs until the peer closes.
int http_phase_until_close():
	return 8


int http_phase_done():
	return 9


int http_phase_failed():
	return 10


# A response's header block has ended and its caller has not said yet
# what request it answers, which decides whether it has a body.
int http_phase_head_done():
	return 11


# What a step returns. more: every byte passed was consumed and the
# message is not complete.
int http_event_more():
	return 0


# The start line was read; its parts are spans of `line`.
int http_event_start():
	return 1


# A header field was read: its name is line[0 .. s.name_end),
# lowercased, and its value line[s.value_start .. s.value_end).
int http_event_header():
	return 2


# data[s.span_start .. s.span_end) are the next bytes of the body.
int http_event_body():
	return 3


# The message is complete and s.pos is just past it.
int http_event_done():
	return 4


# The message is malformed or over a limit: s.fail says how.
int http_event_error():
	return 5


# The input ended where a message may end: nothing of a next message
# had arrived.
int http_event_closed():
	return 6


# The line being gathered has outgrown the `line` storage the caller
# passed (and not the limit): call again with more room. A caller that
# passes http_scan_max_line() bytes never sees this.
int http_event_line_room():
	return 7


# A response's header block has ended (http_phase_head_done()).
int http_event_head():
	return 8


# Why the body reader stopped (s.fail). The start line and the header
# block are judged by the caller of http_scan_line and
# http_scan_header, which knows what kind of message it reads.
int http_fail_chunk_line_long():
	return 1


int http_fail_chunk_size():
	return 2


int http_fail_chunk_end():
	return 3


int http_fail_body_too_large():
	return 4


int http_fail_trailer_long():
	return 5


int http_fail_trailers_too_large():
	return 6


# The reader's state for one message.
struct http_scan_state:
	# The next unread byte of the data the caller passed.
	int pos
	int phase
	# 0, or the http_fail_* that stopped the body reader.
	int fail
	# Bytes of the line being gathered, and the length of the last
	# complete one.
	int line_len
	int line_end
	# The header block so far: its lines' lengths, each plus two, and
	# its number of lines.
	int head_bytes
	int head_lines
	# The last header field read.
	int name_end
	int value_start
	int value_end
	# What the header block said about framing and the connection: how
	# many Host, Transfer-Encoding, Content-Length and Connection
	# fields; whether the first Transfer-Encoding is exactly "chunked";
	# the first Content-Length, -1 when it is not a valid length;
	# whether any Connection field lists "close" or "keep-alive".
	int host_count
	int te_count
	int te_chunked
	int length_count
	int length_value
	int connection_count
	int connection_close
	int connection_keep
	# The body: bytes left in the Content-Length body or in the current
	# chunk, the total of the chunks so far, the cap on that total (0
	# for none), and the trailer block's size so far.
	int body_remaining
	int body_total
	int body_limit
	int trailer_bytes
	# The body bytes an http_event_body announces.
	int span_start
	int span_end
	# A request's start line, as spans of `line`: the method is
	# line[0 .. method_end), the target line[target_start ..
	# target_end), its path ends at path_end and its query starts at
	# query_start. minor is the digit of "HTTP/1.x".
	int method_end
	int target_start
	int target_end
	int path_end
	int query_start
	int minor
	# A response's start line and what came of it: the status code of
	# the last status line read, how many interim (1xx) responses were
	# skipped in front of it, 1 once the header block of the response
	# itself has ended (the status is then its status), and how its
	# body is delimited (a response_body_*() value of
	# http_client_scan.w).
	int status
	int rounds
	int head_complete
	int framing
	# What the caller's kind of message made of it: 1 when the
	# connection may carry another message, the caller's own error
	# code, and 1 when that error is a line over the limit.
	int keep_alive
	int error
	int oversize


# Starts a message. s.pos is left alone: it belongs to the data.
void http_scan_begin[S](S s):
	s.phase = http_phase_start()
	s.fail = 0
	s.line_len = 0
	s.line_end = 0
	s.head_bytes = 0
	s.head_lines = 0
	s.name_end = 0
	s.value_start = 0
	s.value_end = 0
	s.host_count = 0
	s.te_count = 0
	s.te_chunked = 0
	s.length_count = 0
	s.length_value = 0 - 1
	s.connection_count = 0
	s.connection_close = 0
	s.connection_keep = 0
	s.body_remaining = 0
	s.body_total = 0
	s.body_limit = 0
	s.trailer_bytes = 0
	s.span_start = 0
	s.span_end = 0
	s.method_end = 0
	s.target_start = 0
	s.target_end = 0
	s.path_end = 0
	s.query_start = 0
	s.minor = 1
	s.status = 0
	s.rounds = 0
	s.head_complete = 0
	s.framing = 0
	s.keep_alive = 0
	s.error = 0
	s.oversize = 0


int http_scan_lower(int c):
	if ((c >= 'A') && (c <= 'Z')): return c + 32
	return c


# RFC 9110 token characters, legal in methods and header names.
int http_scan_token_char(int c):
	if ((c >= 'a') && (c <= 'z')): return 1
	if ((c >= 'A') && (c <= 'Z')): return 1
	if ((c >= '0') && (c <= '9')): return 1
	if ((c == '!') || (c == '#') || (c == '$') || (c == '%') || (c == '&')): return 1
	if ((c == 39) || (c == '*') || (c == '+') || (c == '-') || (c == '.')): return 1
	if ((c == '^') || (c == '_') || (c == 96) || (c == '|') || (c == '~')): return 1
	return 0


# Byte j of "HTTP/1.", which starts the version on a request line and
# a status line.
int http_scan_version_char(int j):
	if (j == 0): return 'H'
	if (j == 1): return 'T'
	if (j == 2): return 'T'
	if (j == 3): return 'P'
	if (j == 4): return '/'
	if (j == 5): return '1'
	return '.'


int http_scan_hex(int c):
	if ((c >= '0') && (c <= '9')): return c - '0'
	if ((c >= 'a') && (c <= 'f')): return c - 'a' + 10
	if ((c >= 'A') && (c <= 'F')): return c - 'A' + 10
	return 0 - 1


# Gathers bytes of data[s.pos .. end) into line up to a line feed.
# Returns 1 with a whole line in line[0 .. s.line_end), the line feed
# and one carriage return before it dropped; 0 when the data ran out
# first; -1 when the line is longer than http_scan_max_line(); 2 when
# it is longer than `room`, the bytes `line` can hold.
int http_scan_line[S, I, L](S s, I data, int end, L line, int room):
	int p = s.pos
	int n = s.line_len
	int cap = http_scan_max_line()
	while (p < end):
		int b = data[p] & 255
		if (b == 10):
			if (n > 0):
				if ((line[n - 1] & 255) == 13): n = n - 1
			s.pos = p + 1
			s.line_end = n
			s.line_len = 0
			return 1
		if (n >= cap):
			s.pos = p + 1
			s.line_len = n
			return 0 - 1
		if (n >= room):
			s.pos = p
			s.line_len = n
			return 2
		line[n] = cast(byte, b)
		n = n + 1
		p = p + 1
	s.pos = p
	s.line_len = n
	return 0


# The index of the first NUL byte in line[start .. end), or end.
int http_scan_text_end[L](L line, int start, int end):
	int i = start
	while (i < end):
		if ((line[i] & 255) == 0): return i
		i = i + 1
	return end


# Counts the header line of s.line_end bytes against the block's
# limits. Returns 0 when the block is now too large.
int http_scan_count_line[S](S s):
	int bytes = s.head_bytes + s.line_end + 2
	int lines = s.head_lines + 1
	s.head_bytes = bytes
	s.head_lines = lines
	if ((bytes > http_scan_max_head_bytes()) || (lines > http_scan_max_head_lines())): return 0
	return 1


# Parses the header line line[0 .. s.line_end), which is not empty, as
# "Name: value". Returns 1 with the name lowercased in place in
# line[0 .. s.name_end) and the value, spaces and tabs around it
# trimmed, at line[s.value_start .. s.value_end); 0 for a line that
# starts with a space or a tab (obsolete folding), has no colon or has
# a name that is empty or not a token.
int http_scan_header[S, L](S s, L line):
	int length = s.line_end
	int first = line[0] & 255
	if ((first == ' ') || (first == 9)): return 0
	int colon = 0
	int found = 0
	while ((colon < length) && (found == 0)):
		int c = line[colon] & 255
		if (c == ':'): found = 1
		else:
			if (http_scan_token_char(c) == 0): return 0
			line[colon] = cast(byte, http_scan_lower(c))
			colon = colon + 1
	if ((found == 0) || (colon == 0)): return 0
	int text_end = http_scan_text_end(line, colon + 1, length)
	int start = colon + 1
	int end = length
	int trimming = 1
	while ((start < end) && (trimming != 0)):
		int c = line[start] & 255
		if ((c == ' ') || (c == 9)): start = start + 1
		else: trimming = 0
	trimming = 1
	while ((end > start) && (trimming != 0)):
		int c = line[end - 1] & 255
		if ((c == ' ') || (c == 9)): end = end - 1
		else: trimming = 0
	# The value is text: it stops at a NUL byte. The trimming above
	# stopped at that byte too (it is no space), so start is not past
	# it.
	if (end > text_end): end = text_end
	s.name_end = colon
	s.value_start = start
	s.value_end = end
	return 1


# Byte j of the header name numbered `which`: 1 "host", 2
# "transfer-encoding", 3 "content-length", 4 "connection". A function
# because a string literal is a raw pointer, which checked code cannot
# hold.
int http_scan_name_char(int which, int j):
	if (which == 1):
		if (j == 0): return 'h'
		if (j == 1): return 'o'
		if (j == 2): return 's'
		return 't'
	if (which == 2):
		if (j == 0): return 't'
		if (j == 1): return 'r'
		if (j == 2): return 'a'
		if (j == 3): return 'n'
		if (j == 4): return 's'
		if (j == 5): return 'f'
		if (j == 6): return 'e'
		if (j == 7): return 'r'
		if (j == 8): return '-'
		if (j == 9): return 'e'
		if (j == 10): return 'n'
		if (j == 11): return 'c'
		if (j == 12): return 'o'
		if (j == 13): return 'd'
		if (j == 14): return 'i'
		if (j == 15): return 'n'
		return 'g'
	if (which == 3):
		if (j == 0): return 'c'
		if (j == 1): return 'o'
		if (j == 2): return 'n'
		if (j == 3): return 't'
		if (j == 4): return 'e'
		if (j == 5): return 'n'
		if (j == 6): return 't'
		if (j == 7): return '-'
		if (j == 8): return 'l'
		if (j == 9): return 'e'
		if (j == 10): return 'n'
		if (j == 11): return 'g'
		if (j == 12): return 't'
		return 'h'
	if (j == 0): return 'c'
	if (j == 1): return 'o'
	if (j == 2): return 'n'
	if (j == 3): return 'n'
	if (j == 4): return 'e'
	if (j == 5): return 'c'
	if (j == 6): return 't'
	if (j == 7): return 'i'
	if (j == 8): return 'o'
	return 'n'


# Which of those names the lowercased line[0 .. length) is, or 0.
int http_scan_name[L](L line, int length):
	int which = 0
	if (length == 4): which = 1
	else if (length == 17): which = 2
	else if (length == 14): which = 3
	else if (length == 10): which = 4
	else: return 0
	int j = 0
	while (j < length):
		if ((line[j] & 255) != http_scan_name_char(which, j)): return 0
		j = j + 1
	return which


# Byte j of the word numbered `which`: 1 "close", 2 "keep-alive", 3
# "chunked".
int http_scan_word_char(int which, int j):
	if (which == 1):
		if (j == 0): return 'c'
		if (j == 1): return 'l'
		if (j == 2): return 'o'
		if (j == 3): return 's'
		return 'e'
	if (which == 2):
		if (j == 0): return 'k'
		if (j == 1): return 'e'
		if (j == 2): return 'e'
		if (j == 3): return 'p'
		if (j == 4): return '-'
		if (j == 5): return 'a'
		if (j == 6): return 'l'
		if (j == 7): return 'i'
		if (j == 8): return 'v'
		return 'e'
	if (j == 0): return 'c'
	if (j == 1): return 'h'
	if (j == 2): return 'u'
	if (j == 3): return 'n'
	if (j == 4): return 'k'
	if (j == 5): return 'e'
	return 'd'


int http_scan_word_length(int which):
	if (which == 1): return 5
	if (which == 2): return 10
	return 7


# Whether line[start .. end) is that word, letter case ignored.
int http_scan_word_at[L](L line, int start, int end, int which):
	int length = http_scan_word_length(which)
	if (end - start != length): return 0
	int j = 0
	while (j < length):
		if (http_scan_lower(line[start + j] & 255) != http_scan_word_char(which, j)): return 0
		j = j + 1
	return 1


int http_scan_separator(int c):
	if ((c == ',') || (c == ' ') || (c == 9) || (c == ';')): return 1
	return 0


# Whether the header value line[start .. end) has that word as one of
# its elements, which commas, semicolons, spaces and tabs separate:
# "keep-alive, Upgrade" has "keep-alive".
int http_scan_has_word[L](L line, int start, int end, int which):
	int i = start
	while (i < end):
		if (http_scan_separator(line[i] & 255) != 0): i = i + 1
		else:
			int from = i
			int inside = 1
			while ((i < end) && (inside != 0)):
				if (http_scan_separator(line[i] & 255) != 0): inside = 0
				else: i = i + 1
			if (http_scan_word_at(line, from, i, which) != 0): return 1
	return 0


# Whether a Transfer-Encoding value is exactly "chunked", spaces and
# tabs around it and letter case ignored: the one coding the reader
# decodes.
int http_scan_is_chunked[L](L line, int start, int end):
	int trimming = 1
	while ((start < end) && (trimming != 0)):
		int c = line[start] & 255
		if ((c == ' ') || (c == 9)): start = start + 1
		else: trimming = 0
	trimming = 1
	while ((end > start) && (trimming != 0)):
		int c = line[end - 1] & 255
		if ((c == ' ') || (c == 9)): end = end - 1
		else: trimming = 0
	return http_scan_word_at(line, start, end, 3)


# A Content-Length value: digits only, at most http_scan_max_length().
# Returns the length or -1.
int http_scan_length[L](L line, int start, int end):
	if (start >= end): return 0 - 1
	int result = 0
	int i = start
	while (i < end):
		int d = line[i] & 255
		if ((d < '0') || (d > '9')): return 0 - 1
		if (result > 107374182): return 0 - 1
		result = result * 10 + (d - '0')
		i = i + 1
	if (result > http_scan_max_length()): return 0 - 1
	return result


# A chunk-size line: hex digits, then optional spaces and tabs and an
# optional ";extension" tail, which is ignored. Returns the size, or -1
# when malformed or over http_scan_max_chunk().
int http_scan_chunk_size[L](L line, int length):
	int end = http_scan_text_end(line, 0, length)
	int value = 0
	int digits = 0
	int i = 0
	int reading = 1
	while ((i < end) && (reading != 0)):
		int d = http_scan_hex(line[i] & 255)
		if (d < 0): reading = 0
		else:
			value = value * 16 + d
			digits = digits + 1
			if (value > http_scan_max_chunk()): return 0 - 1
			i = i + 1
	if (digits == 0): return 0 - 1
	reading = 1
	while ((i < end) && (reading != 0)):
		int c = line[i] & 255
		if ((c == ' ') || (c == 9)): i = i + 1
		else: reading = 0
	if (i < end):
		if ((line[i] & 255) != ';'): return 0 - 1
	return value


# Records what the header field just parsed by http_scan_header says
# about framing and the connection. A name that occurs twice is one
# field whose value is the two joined by ", ", which is never a valid
# length and never exactly "chunked", so only the count and the first
# value matter for those; a Connection value's elements are the
# elements of all its fields.
void http_scan_note[S, L](S s, L line):
	int name_end = s.name_end
	int start = s.value_start
	int end = s.value_end
	int which = http_scan_name(line, name_end)
	if (which == 0): return
	if (which == 1): s.host_count = s.host_count + 1
	else if (which == 2):
		int count = s.te_count + 1
		s.te_count = count
		if (count == 1):
			int chunked = http_scan_is_chunked(line, start, end)
			s.te_chunked = chunked
	else if (which == 3):
		int count = s.length_count + 1
		s.length_count = count
		if (count == 1):
			int length = http_scan_length(line, start, end)
			s.length_value = length
	else:
		s.connection_count = s.connection_count + 1
		if (http_scan_has_word(line, start, end, 1) != 0): s.connection_close = 1
		if (http_scan_has_word(line, start, end, 2) != 0): s.connection_keep = 1


# Whether the header block lets the connection carry another message
# (RFC 9112 9.3): HTTP/1.1 unless a Connection field lists "close",
# HTTP/1.0 only when one lists "keep-alive".
int http_scan_keep_alive[S](S s):
	if (s.minor >= 1):
		if (s.connection_count == 0): return 1
		if (s.connection_close != 0): return 0
		return 1
	if (s.connection_count == 0): return 0
	return s.connection_keep


int http_scan_fail[S](S s, int fail):
	s.fail = fail
	s.phase = http_phase_failed()
	return http_event_error()


# The next piece of data[s.pos .. end) that belongs to the body, at
# most `cap` bytes of it.
int http_scan_span[S](S s, int end, int left, int cap):
	int p = s.pos
	int n = end - p
	if (n > left): n = left
	if (n > cap): n = cap
	s.span_start = p
	s.span_end = p + n
	s.pos = p + n
	return n


# Reads the body, in the phase the header block chose, from
# data[s.pos .. end). Returns http_event_body() for each piece of it
# (at most `cap` bytes), then http_event_done(); http_event_more() when
# the data ran out; http_event_error() with s.fail set;
# http_event_line_room() as http_scan_line does. A body that ends in
# the piece just announced is already in http_phase_done().
int http_scan_body[S, I, L](S s, I data, int end, L line, int room, int cap):
	while (1):
		int phase = s.phase
		if (phase == http_phase_done()): return http_event_done()
		if (phase == http_phase_length()):
			int left = s.body_remaining
			if (left == 0):
				s.phase = http_phase_done()
				return http_event_done()
			if (s.pos >= end): return http_event_more()
			int n = http_scan_span(s, end, left, cap)
			s.body_remaining = left - n
			if (left == n): s.phase = http_phase_done()
			return http_event_body()
		if (phase == http_phase_until_close()):
			if (s.pos >= end): return http_event_more()
			http_scan_span(s, end, cap, cap)
			return http_event_body()
		if (phase == http_phase_chunk_data()):
			int left = s.body_remaining
			if (s.pos >= end): return http_event_more()
			int n = http_scan_span(s, end, left, cap)
			s.body_remaining = left - n
			if (left == n): s.phase = http_phase_chunk_end()
			return http_event_body()
		if (phase == http_phase_chunk_size()):
			int got = http_scan_line(s, data, end, line, room)
			if (got == 0): return http_event_more()
			if (got == 2): return http_event_line_room()
			if (got < 0): return http_scan_fail(s, http_fail_chunk_line_long())
			int length = s.line_end
			int size = http_scan_chunk_size(line, length)
			if (size < 0): return http_scan_fail(s, http_fail_chunk_size())
			if (size == 0):
				s.trailer_bytes = 0
				s.phase = http_phase_trailers()
			else:
				int total = s.body_total + size
				int limit = s.body_limit
				if ((limit > 0) && (total > limit)): return http_scan_fail(s, http_fail_body_too_large())
				s.body_total = total
				s.body_remaining = size
				s.phase = http_phase_chunk_data()
		else if (phase == http_phase_chunk_end()):
			int p = s.pos
			if (p >= end): return http_event_more()
			int b = data[p] & 255
			s.pos = p + 1
			if (b == 13): s.phase = http_phase_chunk_end_lf()
			else if (b == 10): s.phase = http_phase_chunk_size()
			else: return http_scan_fail(s, http_fail_chunk_end())
		else if (phase == http_phase_chunk_end_lf()):
			int p = s.pos
			if (p >= end): return http_event_more()
			int b = data[p] & 255
			s.pos = p + 1
			if (b == 10): s.phase = http_phase_chunk_size()
			else: return http_scan_fail(s, http_fail_chunk_end())
		else if (phase == http_phase_trailers()):
			int got = http_scan_line(s, data, end, line, room)
			if (got == 0): return http_event_more()
			if (got == 2): return http_event_line_room()
			if (got < 0): return http_scan_fail(s, http_fail_trailer_long())
			int length = s.line_end
			if (length == 0):
				s.phase = http_phase_done()
				return http_event_done()
			int total = s.trailer_bytes + length + 2
			if (total > http_scan_max_head_bytes()): return http_scan_fail(s, http_fail_trailers_too_large())
			s.trailer_bytes = total
		else: return http_event_error()
	return http_event_error()
