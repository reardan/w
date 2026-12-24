# Reading HTTP/1.1 requests for programs compiled under --safe: the
# checked counterpart of libs/standard/web/http_server.w's
# server_read_request, with no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# The reader is the one http_server.w runs
# (libs/standard/web/http_server_scan.w over
# libs/standard/web/http_scan.w), instantiated here with checked
# slices: every read of the bytes that arrived, every read and write of
# the line being gathered and every byte copied into the request is
# bounds checked.
#
# Reading from a socket is not here. The caller reads (a foreign
# boundary) and passes the bytes: all of them at once to
# http_parse_request, or as they arrive to an http_request_reader,
# which keeps what one request has not used for the next.
#
# Error contract: a malformed, oversized or cut-short request is
# reported as one of the request_*_error() codes of
# http_server_scan.w, the code http_server.w reports for the same
# bytes (its server_error_* values; tests/safe_http_server_diff_test.w
# compares the two). No input makes the reader trap. A request is
# refused when its request line or a header line is malformed, when an
# HTTP/1.1 request has no Host, when it has both Transfer-Encoding and
# Content-Length, a Transfer-Encoding other than "chunked" or a
# Content-Length that is not one number, when a line is longer than
# http_scan_max_line(), a header or trailer block larger than
# http_scan_max_head_bytes() or of more than http_scan_max_head_lines()
# lines, a chunk larger than http_scan_max_chunk() or a body larger
# than http_scan_max_length().
import lib.safe_vector
import lib.safe_buffer
import libs.standard.web.http_scan
import libs.standard.web.http_server_scan


# What the reader has (the `status` of a request and of a reader).
# pending: the bytes so far are the beginning of a request.
int http_reader_pending():
	return 0


# A request is complete.
int http_reader_ready():
	return 1


# The bytes are not a request: `error` says why. Nothing after them is
# read.
int http_reader_failed():
	return 2


# The bytes ended where a request may begin: there is no request. This
# is how a connection normally ends.
int http_reader_closed():
	return 3


# One request, as http_server.w's ServerRequest holds one.
struct http_parsed_request:
	# One of the http_reader_*() values above.
	int status
	# 0, or the request_*_error() that failed the request.
	int error
	# The digit of "HTTP/1.x".
	int http_minor
	# 1 when the request lets the connection carry another one (RFC
	# 9112 9.3); 0 for a request that is not complete.
	int keep_alive
	# How many of the bytes passed were used: the next request begins
	# there. For an http_request_reader, counted from the first byte it
	# was ever fed.
	int consumed
	# The method, the target, then the name and the value of each
	# header line, back to back.
	own WByteString* text
	# Offsets into text: where the method ends, the target ends, the
	# path ends and the query starts, then for each header line where
	# its name ends and where its value ends. Empty when the request
	# line was never read.
	own WBuffer[int]* marks
	# The body, dechunked. Empty unless the request is complete.
	own WByteString* body


void http_request_state_begin(refmut http_scan_state* s):
	request_scan_begin(s)


int http_request_state_end(refmut http_scan_state* s):
	return request_scan_end(s)


# Runs the reader over data from s.pos, copying what it reports into
# text, marks and body. Returns the event that stopped it:
# http_event_more(), http_event_done(), http_event_error() or
# http_event_line_room().
int http_request_drive(refmut http_scan_state* s, ref byte[] data, refmut byte[] line, refmut WByteString* text, refmut WBuffer[int]* marks, refmut WByteString* body):
	int end = data.length
	int room = line.length
	while (1):
		int event = request_scan_step(s, data, end, line, room)
		if (event == http_event_start()):
			int method_end = s.method_end
			int target_start = s.target_start
			int target_end = s.target_end
			int shift = method_end - target_start
			byte_string_append(text, line[0:method_end])
			byte_string_append(text, line[target_start:target_end])
			buffer_push[int](marks, method_end)
			buffer_push[int](marks, target_end + shift)
			buffer_push[int](marks, s.path_end + shift)
			buffer_push[int](marks, s.query_start + shift)
		else if (event == http_event_header()):
			int name_end = s.name_end
			int value_start = s.value_start
			int value_end = s.value_end
			byte_string_append(text, line[0:name_end])
			buffer_push[int](marks, byte_string_length(text))
			byte_string_append(text, line[value_start:value_end])
			buffer_push[int](marks, byte_string_length(text))
		else if (event == http_event_body()):
			int span_start = s.span_start
			int span_end = s.span_end
			byte_string_append(body, data[span_start:span_end])
		else: return event
	return http_event_error()


# Reads the first request in data, which is everything the peer sent
# before it closed. The result's status is http_reader_ready() for a
# complete request, http_reader_failed() with its error, or
# http_reader_closed() when data is empty. `consumed` is where the
# next request starts: pass data[consumed:] to read it.
own http_parsed_request* http_parse_request(ref byte[] data):
	own http_scan_state* state = new http_scan_state
	refmut http_scan_state* s = state
	http_request_state_begin(s)
	byte[8192] storage
	refmut byte[] line = storage
	own WByteString* text = byte_string_new()
	own WBuffer[int]* marks = buffer_new[int]()
	own WByteString* body = byte_string_new()
	int event = http_request_drive(s, data, line, text, marks, body)
	if (event == http_event_more()): event = http_request_state_end(s)
	int status = http_reader_failed()
	int keep_alive = 0
	if (event == http_event_done()):
		status = http_reader_ready()
		keep_alive = s.keep_alive
	else if (event == http_event_closed()): status = http_reader_closed()
	else: byte_string_clear(body)
	return new http_parsed_request(status, s.error, s.minor, keep_alive, s.pos, text, marks, body)


# 1 once the request line has been read: the method, target, path and
# query below are then the request's, and empty before.
int http_request_has_line(ref http_parsed_request* request):
	ref WBuffer[int]* marks = request.marks
	return buffer_length[int](marks) >= 4


int http_request_mark(ref http_parsed_request* request, int index):
	ref WBuffer[int]* marks = request.marks
	if (index >= buffer_length[int](marks)): return 0
	return buffer_get[int](marks, index)


own WByteString* http_request_text(ref http_parsed_request* request, int from, int to):
	ref WByteString* text = request.text
	ref byte[] view = byte_string_view(text)
	return byte_string_from(view[from:to])


own WByteString* http_request_method(ref http_parsed_request* request):
	return http_request_text(request, 0, http_request_mark(request, 0))


# The request target as it stood on the request line.
own WByteString* http_request_target(ref http_parsed_request* request):
	return http_request_text(request, http_request_mark(request, 0), http_request_mark(request, 1))


# The target up to its first '?' when it starts with '/', all of it
# otherwise.
own WByteString* http_request_path(ref http_parsed_request* request):
	return http_request_text(request, http_request_mark(request, 0), http_request_mark(request, 2))


# What follows that '?'; empty when there is none.
own WByteString* http_request_query(ref http_parsed_request* request):
	return http_request_text(request, http_request_mark(request, 3), http_request_mark(request, 1))


# How many header lines the request has. A name that occurs on two
# lines counts twice.
int http_request_header_lines(ref http_parsed_request* request):
	ref WBuffer[int]* marks = request.marks
	int count = buffer_length[int](marks)
	if (count < 4): return 0
	return (count - 4) / 2


# Where header line `index` starts in the text.
int http_request_header_start(ref http_parsed_request* request, int index):
	if (index == 0): return http_request_mark(request, 1)
	return http_request_mark(request, 3 + 2 * index)


# The name of header line `index`, in lowercase.
own WByteString* http_request_header_name(ref http_parsed_request* request, int index):
	return http_request_text(request, http_request_header_start(request, index), http_request_mark(request, 4 + 2 * index))


# The value of header line `index`, without the spaces and tabs around
# it.
own WByteString* http_request_header_value(ref http_parsed_request* request, int index):
	return http_request_text(request, http_request_mark(request, 4 + 2 * index), http_request_mark(request, 5 + 2 * index))


int http_request_lower(int c):
	if ((c >= 'A') && (c <= 'Z')): return c + 32
	return c


# 1 when header line `index` has this name, letter case ignored.
int http_request_header_is(ref http_parsed_request* request, int index, ref byte[] name):
	int start = http_request_header_start(request, index)
	int end = http_request_mark(request, 4 + 2 * index)
	if (end - start != name.length): return 0
	ref WByteString* text = request.text
	ref byte[] view = byte_string_view(text)
	for j in range(name.length):
		if ((view[start + j] & 255) != http_request_lower(name[j] & 255)): return 0
	return 1


# How many header lines have this name, letter case ignored.
int http_request_header_count(ref http_parsed_request* request, ref byte[] name):
	int count = 0
	for index in range(http_request_header_lines(request)):
		if (http_request_header_is(request, index, name) != 0): count = count + 1
	return count


# The value of the header with this name, letter case ignored: the
# values of all the lines that have it, in order, joined by ", " as
# ServerRequest.headers joins them. Empty when no line has it; ask
# http_request_header_count to tell that from an empty value.
own WByteString* http_request_header(ref http_parsed_request* request, ref byte[] name):
	own WByteString* joined = byte_string_new()
	ref WByteString* text = request.text
	ref byte[] view = byte_string_view(text)
	int found = 0
	for index in range(http_request_header_lines(request)):
		if (http_request_header_is(request, index, name) != 0):
			if (found != 0):
				byte_string_push(joined, cast(byte, ','))
				byte_string_push(joined, cast(byte, ' '))
			int from = http_request_mark(request, 4 + 2 * index)
			int to = http_request_mark(request, 5 + 2 * index)
			byte_string_append(joined, view[from:to])
			found = 1
	return joined


# A reader of the requests on one connection, fed the bytes as they
# arrive in any chunking.
struct http_request_reader:
	own http_scan_state* state
	# Storage for the line being gathered; grown to the longest line
	# met, at most http_scan_max_line() bytes.
	own WBuffer[byte]* line
	# Bytes fed and not yet used.
	own WByteString* input
	# The request being read, as in http_parsed_request.
	own WByteString* text
	own WBuffer[int]* marks
	own WByteString* body
	# One of the http_reader_*() values.
	int status
	# 1 once http_request_reader_end was called.
	int ended
	# How many bytes fed before input[0].
	int offset


own http_request_reader* http_request_reader_new():
	own http_scan_state* state = new http_scan_state
	http_request_state_begin(state)
	own WBuffer[byte]* line = buffer_new[byte]()
	for i in range(256): buffer_push[byte](line, cast(byte, 0))
	return new http_request_reader(state, line, byte_string_new(), byte_string_new(), buffer_new[int](), byte_string_new(), http_reader_pending(), 0, 0)


# http_request_drive with line storage that grows when a line needs
# more of it.
int http_request_drive_grow(refmut http_scan_state* s, ref byte[] data, refmut WBuffer[byte]* line, refmut WByteString* text, refmut WBuffer[int]* marks, refmut WByteString* body):
	while (1):
		int event = http_request_drive(s, data, buffer_view_mut[byte](line), text, marks, body)
		if (event != http_event_line_room()): return event
		int have = buffer_length[byte](line)
		int want = have * 2
		while (have < want):
			buffer_push[byte](line, cast(byte, 0))
			have = have + 1
	return http_event_error()


# Sets the reader's status from the event that stopped the reading.
void http_request_reader_settle(refmut http_request_reader* reader, int event):
	if ((event == http_event_more()) && (reader.ended != 0)): event = http_request_state_end(reader.state)
	if (event == http_event_done()): reader.status = http_reader_ready()
	else if (event == http_event_closed()): reader.status = http_reader_closed()
	else if (event == http_event_error()):
		reader.status = http_reader_failed()
		byte_string_clear(reader.body)
	else: reader.status = http_reader_pending()


# Reads on in the bytes the reader holds and sets its status.
void http_request_reader_run(refmut http_request_reader* reader):
	refmut http_scan_state* s = reader.state
	ref WByteString* input = reader.input
	int event = http_request_drive_grow(s, byte_string_view(input), reader.line, reader.text, reader.marks, reader.body)
	http_request_reader_settle(reader, event)


# Feeds the bytes that arrived and returns the reader's status:
# http_reader_pending() when the request is not complete yet,
# http_reader_ready() when http_request_reader_take has a request to
# give, http_reader_failed() when it has an error to give. Bytes fed
# while a request waits to be taken are kept for the one after it. A
# failure is final: the connection cannot be read further.
int http_request_reader_feed(refmut http_request_reader* reader, ref byte[] data):
	int status = reader.status
	if ((status == http_reader_failed()) || (status == http_reader_closed())): return status
	if (status == http_reader_ready()):
		byte_string_append(reader.input, data)
		return status
	# A reader that waits for more has used every byte it holds (it
	# gathered them into its line or the request), so the new bytes
	# are read where they are, and only what follows a complete
	# request is kept.
	refmut http_scan_state* s = reader.state
	refmut WByteString* input = reader.input
	reader.offset = reader.offset + s.pos
	byte_string_clear(input)
	s.pos = 0
	int event = http_request_drive_grow(s, data, reader.line, reader.text, reader.marks, reader.body)
	int used = s.pos
	s.pos = 0
	reader.offset = reader.offset + used
	if (used < data.length): byte_string_append(input, data[used:])
	http_request_reader_settle(reader, event)
	return reader.status


# Tells the reader that no more bytes will come (the peer closed) and
# returns its status: http_reader_closed() when the bytes ended where a
# request may begin, http_reader_failed() when they ended inside one,
# http_reader_ready() while a request still waits to be taken.
int http_request_reader_end(refmut http_request_reader* reader):
	reader.ended = 1
	if (reader.status == http_reader_pending()): http_request_reader_run(reader)
	return reader.status


# Starts the next request in the bytes the reader holds. The bytes of
# the request just taken stay in front of them until the reader has
# used them all: a byte string cannot drop its front, and copying the
# rest down would cost the whole input once per request.
void http_request_reader_restart(refmut http_request_reader* reader):
	http_request_state_begin(reader.state)
	byte_string_clear(reader.text)
	buffer_clear[int](reader.marks)
	byte_string_clear(reader.body)
	http_request_reader_run(reader)


own WBuffer[int]* http_request_marks_copy(ref WBuffer[int]* marks):
	own WBuffer[int]* copy = buffer_new[int]()
	for i in range(buffer_length[int](marks)): buffer_push[int](copy, buffer_get[int](marks, i))
	return copy


# Gives what the reader has: the complete request
# (http_reader_ready()), the failed one with its error and what was
# read of it before (http_reader_failed()), or a request with nothing
# in it whose status is http_reader_pending() or http_reader_closed().
# After a complete request the reader goes on to the next one in the
# bytes it holds, so its status may be ready again at once; ask
# http_request_reader_status.
own http_parsed_request* http_request_reader_take(refmut http_request_reader* reader):
	int status = reader.status
	ref http_scan_state* s = reader.state
	int consumed = reader.offset + s.pos
	if ((status == http_reader_pending()) || (status == http_reader_closed())):
		return new http_parsed_request(status, 0, 1, 0, consumed, byte_string_new(), buffer_new[int](), byte_string_new())
	ref WByteString* text = reader.text
	ref WByteString* body = reader.body
	int keep_alive = 0
	if (status == http_reader_ready()): keep_alive = s.keep_alive
	own http_parsed_request* request = new http_parsed_request(status, s.error, s.minor, keep_alive, consumed, byte_string_from(byte_string_view(text)), http_request_marks_copy(reader.marks), byte_string_from(byte_string_view(body)))
	if (status == http_reader_failed()): return request
	http_request_reader_restart(reader)
	return request


int http_request_reader_status(ref http_request_reader* reader):
	return reader.status
