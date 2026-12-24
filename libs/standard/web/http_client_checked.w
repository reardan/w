# Reading HTTP/1.1 responses for programs compiled under --safe: the
# checked counterpart of libs/standard/web/http_client.w's response
# reading (http_read_head, http_stream_set_framing, http_stream_read
# and the buffering of http_request), with no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# The reader is the one http_client.w runs
# (libs/standard/web/http_client_scan.w over
# libs/standard/web/http_scan.w), instantiated here with checked
# slices: every read of the bytes that arrived, every read and write of
# the line being gathered and every byte copied into the response is
# bounds checked.
#
# Connecting, sending the request and reading from the socket are not
# here. The caller reads (a foreign boundary) and passes the bytes: all
# of them at once to http_parse_response, or as they arrive to an
# http_response_reader. Following a redirect is the caller's too: this
# module says whether a response is one to follow and gives its
# Location; resolving that against the request's URL is
# libs/standard/web/urlparse.w's url_resolve, which is unchecked code.
#
# Error contract: a malformed, oversized or cut-short response is
# reported as one of the response_*_error() codes of
# http_client_scan.w, the code http_client.w reports for the same bytes
# (its http_error_* values; tests/safe_http_client_diff_test.w compares
# the two). No input makes the reader trap. A response fails when its
# status line or a header line is malformed, when more than
# response_max_interim() interim responses come before it, when its
# Transfer-Encoding is anything but "chunked" or, without one, its
# Content-Length is not one number (response_bad_response_error());
# when a line is longer than http_scan_max_line() or a header or
# trailer block larger than http_scan_max_head_bytes() or of more than
# http_scan_max_head_lines() lines
# (response_headers_too_large_error()); when a chunk is malformed or
# larger than http_scan_max_chunk() (response_bad_chunk_error()); when
# the bytes end before the body its framing announced
# (response_truncated_body_error()); and when the body is larger than
# the caller allowed (response_body_too_large_error()).
import lib.safe_vector
import lib.safe_buffer
import libs.standard.web.http_scan
import libs.standard.web.http_client_scan


# What the reader has (the `state` of a response and of a reader).
# pending: the bytes so far are the beginning of a response.
int response_reader_pending():
	return 0


# A response is complete.
int response_reader_ready():
	return 1


# The bytes are not a response: `error` says why. Nothing after them
# is read.
int response_reader_failed():
	return 2


# The bytes ended before the first of a response: there is none. A
# connection kept from an earlier exchange that the server has closed
# ends this way.
int response_reader_closed():
	return 3


# One response, as http_client.w's http_response holds one.
struct http_parsed_response:
	# One of the response_reader_*() values above.
	int state
	# 0, or the response_*_error() that failed the response.
	int error
	# The status code, 0 until the header block has ended.
	int status
	# The digit of "HTTP/1.x", once the status is known.
	int http_minor
	# How the body is delimited, a response_body_*() value; 0 until the
	# header block has ended.
	int framing
	# 1 when the response lets the connection carry another exchange
	# once its body has been read (RFC 9112 9.3): its header block
	# allows it and its body does not run to the end of the connection.
	int keep_alive
	# How many of the bytes passed were used: what follows the response
	# begins there. For an http_response_reader, counted from the first
	# byte it was ever fed.
	int consumed
	# The name and the value of each header line read so far, back to
	# back.
	own WByteString* text
	# Offsets into text: for each header line where its name ends and
	# where its value ends.
	own WBuffer[int]* marks
	# The body, dechunked: all of it for a complete response, what
	# arrived before the failure for a failed one (nothing of the read
	# that passed the caller's cap).
	own WByteString* body


void http_response_state_begin(refmut http_scan_state* s):
	response_scan_begin(s)


int http_response_state_end(refmut http_scan_state* s):
	return response_scan_end(s)


int http_response_state_framing(refmut http_scan_state* s, int head_request):
	return response_scan_framing(s, head_request)


int http_response_state_fail(refmut http_scan_state* s, int error):
	return response_scan_fail(s, error, 0)


# Runs the reader over data from s.pos, copying what it reports into
# text, marks and body. head_request is 1 when the response answers a
# HEAD request; max_body is the most body bytes the caller will hold
# and `held` how many of this response it was given before. Returns the
# event that stopped it: http_event_more(), http_event_done(),
# http_event_error() or http_event_line_room().
int http_response_drive(refmut http_scan_state* s, ref byte[] data, refmut byte[] line, refmut WByteString* text, refmut WBuffer[int]* marks, refmut WByteString* body, int head_request, int max_body, int held):
	int end = data.length
	int room = line.length
	while (1):
		int event = response_scan_step(s, data, end, line, room, http_scan_max_length())
		if (event == http_event_header()):
			int name_end = s.name_end
			int value_start = s.value_start
			int value_end = s.value_end
			byte_string_append(text, line[0:name_end])
			buffer_push[int](marks, byte_string_length(text))
			byte_string_append(text, line[value_start:value_end])
			buffer_push[int](marks, byte_string_length(text))
		else if (event == http_event_head()):
			if (http_response_state_framing(s, head_request) != 0): return http_event_error()
			# A body announced larger than the caller will hold fails
			# before any of it is read.
			int announced = 0
			if (s.framing == response_body_length()): announced = s.body_remaining
			if (response_body_fits(0, announced, max_body) == 0): return http_response_state_fail(s, response_body_too_large_error())
		else if (event == http_event_body()):
			int span_start = s.span_start
			int span_end = s.span_end
			int have = held + byte_string_length(body)
			if (response_body_fits(have, span_end - span_start, max_body) == 0): return http_response_state_fail(s, response_body_too_large_error())
			byte_string_append(body, data[span_start:span_end])
		else: return event
	return http_event_error()


# The status of the response whose header block has ended, 0 before.
int http_response_state_status(ref http_scan_state* s):
	if (s.head_complete == 0): return 0
	return s.status


# Reads the response in data, which is everything the peer sent before
# it closed. head_request is 1 when it answers a HEAD request, which
# has no body whatever its header fields say. max_body is the most
# body bytes to accept. The result's state is response_reader_ready()
# for a complete response, response_reader_failed() with its error, or
# response_reader_closed() when data is empty. `consumed` is where the
# response ends: a body that runs to the end of the connection takes
# all of data.
own http_parsed_response* http_parse_response(ref byte[] data, int head_request, int max_body):
	own http_scan_state* state = new http_scan_state
	refmut http_scan_state* s = state
	http_response_state_begin(s)
	byte[8192] storage
	refmut byte[] line = storage
	own WByteString* text = byte_string_new()
	own WBuffer[int]* marks = buffer_new[int]()
	own WByteString* body = byte_string_new()
	int event = http_response_drive(s, data, line, text, marks, body, head_request, max_body, 0)
	if (event == http_event_more()): event = http_response_state_end(s)
	int outcome = response_reader_failed()
	if (event == http_event_done()): outcome = response_reader_ready()
	else if (event == http_event_closed()): outcome = response_reader_closed()
	return new http_parsed_response(outcome, s.error, http_response_state_status(s), s.minor, s.framing, s.keep_alive, s.pos, text, marks, body)


# How many header lines the response has. A name that occurs on two
# lines counts twice.
int http_parsed_header_lines(ref http_parsed_response* response):
	ref WBuffer[int]* marks = response.marks
	return buffer_length[int](marks) / 2


int http_parsed_mark(ref http_parsed_response* response, int index):
	ref WBuffer[int]* marks = response.marks
	if ((index < 0) || (index >= buffer_length[int](marks))): return 0
	return buffer_get[int](marks, index)


own WByteString* http_parsed_text(ref http_parsed_response* response, int from, int to):
	ref WByteString* text = response.text
	ref byte[] view = byte_string_view(text)
	return byte_string_from(view[from:to])


# The name of header line `index`, in lowercase.
own WByteString* http_parsed_header_name(ref http_parsed_response* response, int index):
	return http_parsed_text(response, http_parsed_mark(response, 2 * index - 1), http_parsed_mark(response, 2 * index))


# The value of header line `index`, without the spaces and tabs around
# it.
own WByteString* http_parsed_header_value(ref http_parsed_response* response, int index):
	return http_parsed_text(response, http_parsed_mark(response, 2 * index), http_parsed_mark(response, 2 * index + 1))


int http_parsed_lower(int c):
	if ((c >= 'A') && (c <= 'Z')): return c + 32
	return c


# 1 when header line `index` has this name, letter case ignored.
int http_parsed_header_is(ref http_parsed_response* response, int index, ref byte[] name):
	int start = http_parsed_mark(response, 2 * index - 1)
	int end = http_parsed_mark(response, 2 * index)
	if (end - start != name.length): return 0
	ref WByteString* text = response.text
	ref byte[] view = byte_string_view(text)
	for j in range(name.length):
		if ((view[start + j] & 255) != http_parsed_lower(name[j] & 255)): return 0
	return 1


# How many header lines have this name, letter case ignored.
int http_parsed_header_count(ref http_parsed_response* response, ref byte[] name):
	int count = 0
	for index in range(http_parsed_header_lines(response)):
		if (http_parsed_header_is(response, index, name) != 0): count = count + 1
	return count


# The value of the header with this name, letter case ignored: the
# values of all the lines that have it, in order, joined by ", " as
# http_response.headers joins them. Empty when no line has it; ask
# http_parsed_header_count to tell that from an empty value.
own WByteString* http_parsed_header(ref http_parsed_response* response, ref byte[] name):
	own WByteString* joined = byte_string_new()
	ref WByteString* text = response.text
	ref byte[] view = byte_string_view(text)
	int found = 0
	for index in range(http_parsed_header_lines(response)):
		if (http_parsed_header_is(response, index, name) != 0):
			if (found != 0):
				byte_string_push(joined, cast(byte, ','))
				byte_string_push(joined, cast(byte, ' '))
			int from = http_parsed_mark(response, 2 * index)
			int to = http_parsed_mark(response, 2 * index + 1)
			byte_string_append(joined, view[from:to])
			found = 1
	return joined


# Byte j of the two header names this module looks for itself: 1
# "location", 2 "set-cookie". A function because checked code cannot
# hold a string literal.
int http_parsed_name_char(int which, int j):
	if (which == 1):
		if (j == 0): return 'l'
		if (j == 1): return 'o'
		if (j == 2): return 'c'
		if (j == 3): return 'a'
		if (j == 4): return 't'
		if (j == 5): return 'i'
		if (j == 6): return 'o'
		return 'n'
	if (j == 0): return 's'
	if (j == 1): return 'e'
	if (j == 2): return 't'
	if (j == 3): return '-'
	if (j == 4): return 'c'
	if (j == 5): return 'o'
	if (j == 6): return 'o'
	if (j == 7): return 'k'
	if (j == 8): return 'i'
	return 'e'


int http_parsed_name_length(int which):
	if (which == 1): return 8
	return 10


# 1 when header line `index` is a Location (which 1) or a Set-Cookie
# (which 2).
int http_parsed_line_is(ref http_parsed_response* response, int index, int which):
	int start = http_parsed_mark(response, 2 * index - 1)
	int end = http_parsed_mark(response, 2 * index)
	int length = http_parsed_name_length(which)
	if (end - start != length): return 0
	ref WByteString* text = response.text
	ref byte[] view = byte_string_view(text)
	for j in range(length):
		if ((view[start + j] & 255) != http_parsed_name_char(which, j)): return 0
	return 1


int http_parsed_line_count(ref http_parsed_response* response, int which):
	int count = 0
	for index in range(http_parsed_header_lines(response)):
		if (http_parsed_line_is(response, index, which) != 0): count = count + 1
	return count


# 1 when the response has a Location field.
int http_parsed_has_location(ref http_parsed_response* response):
	if (http_parsed_line_count(response, 1) > 0): return 1
	return 0


# The Location field's value: the reference a redirect points to, as
# the server wrote it (two Location lines are joined by ", " like any
# repeated field). It is not validated here: it may be relative, and it
# may hold any byte a header value can. Empty when there is none.
own WByteString* http_parsed_location(ref http_parsed_response* response):
	own WByteString* joined = byte_string_new()
	ref WByteString* text = response.text
	ref byte[] view = byte_string_view(text)
	int found = 0
	for index in range(http_parsed_header_lines(response)):
		if (http_parsed_line_is(response, index, 1) != 0):
			if (found != 0):
				byte_string_push(joined, cast(byte, ','))
				byte_string_push(joined, cast(byte, ' '))
			int from = http_parsed_mark(response, 2 * index)
			int to = http_parsed_mark(response, 2 * index + 1)
			byte_string_append(joined, view[from:to])
			found = 1
	return joined


# What a client does with this response when it has followed `followed`
# redirects before it and allows max_redirects:
# response_redirect_deliver(), response_redirect_follow() (request
# http_parsed_location next) or response_redirect_refuse() (fail with
# response_too_many_redirects_error()).
int http_parsed_redirect(ref http_parsed_response* response, int followed, int max_redirects):
	return response_redirect_decision(response.status, http_parsed_has_location(response), followed, max_redirects)


# 1 when following this redirect turns the request into a GET without
# a body (303).
int http_parsed_redirect_to_get(ref http_parsed_response* response):
	return response_redirect_to_get(response.status)


# How many Set-Cookie lines the response has. They are kept apart, as
# http_response.set_cookie_fields keeps them: a cookie's Expires holds
# a comma, so the joined value cannot be split again.
int http_parsed_set_cookie_count(ref http_parsed_response* response):
	return http_parsed_line_count(response, 2)


# The value of Set-Cookie line `which`, counted from 0 among the
# Set-Cookie lines; empty when there are not that many.
own WByteString* http_parsed_set_cookie(ref http_parsed_response* response, int which):
	int seen = 0
	for index in range(http_parsed_header_lines(response)):
		if (http_parsed_line_is(response, index, 2) != 0):
			if (seen == which): return http_parsed_header_value(response, index)
			seen = seen + 1
	return byte_string_new()


# A reader of the responses on one connection, fed the bytes as they
# arrive in any chunking.
struct http_response_reader:
	own http_scan_state* scan
	# Storage for the line being gathered; grown to the longest line
	# met, at most http_scan_max_line() bytes.
	own WBuffer[byte]* line
	# Bytes fed and not yet used.
	own WByteString* input
	# The response being read, as in http_parsed_response.
	own WByteString* text
	own WBuffer[int]* marks
	own WByteString* body
	# One of the response_reader_*() values.
	int state
	# 1 once http_response_reader_end was called.
	int ended
	# How many bytes fed before input[0].
	int offset
	# 1 when the response being read answers a HEAD request.
	int head_request
	# The most body bytes one response may have, and how many of this
	# one's http_response_reader_drain has handed out.
	int max_body
	int drained


# A reader for the response to one request. head_request is 1 when
# that request is a HEAD; max_body is the most body bytes to accept
# (the body is held until it is taken or drained).
own http_response_reader* http_response_reader_new(int head_request, int max_body):
	own http_scan_state* scan = new http_scan_state
	http_response_state_begin(scan)
	own WBuffer[byte]* line = buffer_new[byte]()
	for i in range(256): buffer_push[byte](line, cast(byte, 0))
	return new http_response_reader(scan, line, byte_string_new(), byte_string_new(), buffer_new[int](), byte_string_new(), response_reader_pending(), 0, 0, head_request, max_body, 0)


# http_response_drive with line storage that grows when a line needs
# more of it.
int http_response_drive_grow(refmut http_scan_state* s, ref byte[] data, refmut WBuffer[byte]* line, refmut WByteString* text, refmut WBuffer[int]* marks, refmut WByteString* body, int head_request, int max_body, int held):
	while (1):
		int event = http_response_drive(s, data, buffer_view_mut[byte](line), text, marks, body, head_request, max_body, held)
		if (event != http_event_line_room()): return event
		int have = buffer_length[byte](line)
		int want = have * 2
		while (have < want):
			buffer_push[byte](line, cast(byte, 0))
			have = have + 1
	return http_event_error()


# Sets the reader's state from the event that stopped the reading.
void http_response_reader_settle(refmut http_response_reader* reader, int event):
	if ((event == http_event_more()) && (reader.ended != 0)): event = http_response_state_end(reader.scan)
	if (event == http_event_done()): reader.state = response_reader_ready()
	else if (event == http_event_closed()): reader.state = response_reader_closed()
	else if (event == http_event_error()): reader.state = response_reader_failed()
	else: reader.state = response_reader_pending()


# Reads on in the bytes the reader holds and sets its state.
void http_response_reader_run(refmut http_response_reader* reader):
	refmut http_scan_state* s = reader.scan
	ref WByteString* input = reader.input
	int event = http_response_drive_grow(s, byte_string_view(input), reader.line, reader.text, reader.marks, reader.body, reader.head_request, reader.max_body, reader.drained)
	http_response_reader_settle(reader, event)


# Feeds the bytes that arrived and returns the reader's state:
# response_reader_pending() when the response is not complete yet,
# response_reader_ready() when it is, response_reader_failed() when the
# bytes are not a response. Bytes fed after a response is complete are
# kept for http_response_reader_next. A failure is final: the
# connection cannot be read further.
int http_response_reader_feed(refmut http_response_reader* reader, ref byte[] data):
	int state = reader.state
	if ((state == response_reader_failed()) || (state == response_reader_closed())): return state
	if (state == response_reader_ready()):
		byte_string_append(reader.input, data)
		return state
	# A reader that waits for more has used every byte it holds (it
	# gathered them into its line or the response), so the new bytes
	# are read where they are, and only what follows a complete
	# response is kept.
	refmut http_scan_state* s = reader.scan
	refmut WByteString* input = reader.input
	reader.offset = reader.offset + s.pos
	byte_string_clear(input)
	s.pos = 0
	int event = http_response_drive_grow(s, data, reader.line, reader.text, reader.marks, reader.body, reader.head_request, reader.max_body, reader.drained)
	int used = s.pos
	s.pos = 0
	reader.offset = reader.offset + used
	if (used < data.length): byte_string_append(input, data[used:])
	http_response_reader_settle(reader, event)
	return reader.state


# Tells the reader that no more bytes will come (the peer closed) and
# returns its state: response_reader_ready() when that ends a body that
# runs to the end of the connection, or when the response was already
# complete; response_reader_closed() when no byte of a response had
# arrived; response_reader_failed() when the bytes ended inside one.
int http_response_reader_end(refmut http_response_reader* reader):
	reader.ended = 1
	if (reader.state == response_reader_pending()): http_response_reader_run(reader)
	return reader.state


int http_response_reader_state(ref http_response_reader* reader):
	return reader.state


own WBuffer[int]* http_response_marks_copy(ref WBuffer[int]* marks):
	own WBuffer[int]* copy = buffer_new[int]()
	for i in range(buffer_length[int](marks)): buffer_push[int](copy, buffer_get[int](marks, i))
	return copy


# A copy of what the reader has of the response: all of it when the
# state is response_reader_ready(), what was read before the failure
# when it is response_reader_failed(), and what has arrived so far
# while it is response_reader_pending() (the status and the header
# lines once the header block has ended, and the body bytes not yet
# drained). The reader keeps its response; http_response_reader_next
# moves on to the one after it.
own http_parsed_response* http_response_reader_take(ref http_response_reader* reader):
	ref http_scan_state* s = reader.scan
	ref WByteString* text = reader.text
	ref WByteString* body = reader.body
	return new http_parsed_response(reader.state, s.error, http_response_state_status(s), s.minor, s.framing, s.keep_alive, reader.offset + s.pos, byte_string_from(byte_string_view(text)), http_response_marks_copy(reader.marks), byte_string_from(byte_string_view(body)))


# Hands out the body bytes gathered since the last call and forgets
# them, for a caller that consumes a body as it arrives (an event
# stream) instead of holding all of it. The bytes still count against
# max_body.
own WByteString* http_response_reader_drain(refmut http_response_reader* reader):
	ref WByteString* body = reader.body
	own WByteString* out = byte_string_from(byte_string_view(body))
	reader.drained = reader.drained + byte_string_length(out)
	byte_string_clear(reader.body)
	return out


# Starts the next response in the bytes the reader holds, once the one
# before it is complete: the caller sent another request on the same
# connection (head_request says whether it is a HEAD). Does nothing in
# any other state. The bytes of the response just read stay in front
# of the rest until the reader has used them all: a byte string cannot
# drop its front.
void http_response_reader_next(refmut http_response_reader* reader, int head_request):
	if (reader.state != response_reader_ready()): return
	reader.head_request = head_request
	reader.drained = 0
	http_response_state_begin(reader.scan)
	byte_string_clear(reader.text)
	buffer_clear[int](reader.marks)
	byte_string_clear(reader.body)
	http_response_reader_run(reader)
