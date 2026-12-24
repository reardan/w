# One canonical text for the requests read from a byte stream, so that
# readers can be compared by comparing bytes. Checked code with no
# unsafe: block; tests/safe_http_request_tool.w,
# tests/safe_http_server_runtime_fixture.w and
# tests/safe_http_server_diff_test.w import it, and the last one writes
# the same text from http_server.w's ServerRequest. request_text_of
# reads a stream at once; request_text_fed reads it through an
# http_request_reader.
#
# A number is its decimal digits and '|'. A text is its length, '|',
# its bytes and '|'. A request is 'R', the error, then the method, the
# target, the path and the query as texts ("-|" for each when the
# request line was never read), the version digit, the number of
# different header names, then for each name in byte order the name and
# the value (the values of the lines that have it, joined by ", ") as
# texts, the body as a text, the keep-alive flag when the error is 0,
# and the number of bytes of the stream used so far. The end of the
# stream where a request may begin is 'C' and that number.
import lib.safe_vector
import lib.safe_buffer
import libs.standard.web.http_server_checked


void request_text_number(refmut WByteString* out, int value):
	byte[12] digits
	int count = 0
	if (value == 0):
		digits[0] = cast(byte, '0')
		count = 1
	while (value > 0):
		digits[count] = cast(byte, '0' + value % 10)
		count = count + 1
		value = value / 10
	while (count > 0):
		count = count - 1
		byte_string_push(out, digits[count])
	byte_string_push(out, cast(byte, '|'))


void request_text_bytes(refmut WByteString* out, ref byte[] bytes):
	request_text_number(out, bytes.length)
	byte_string_append(out, bytes)
	byte_string_push(out, cast(byte, '|'))


void request_text_owned(refmut WByteString* out, own WByteString* bytes):
	request_text_bytes(out, byte_string_view(bytes))


# Compares the names of two header lines: negative, 0 or positive.
int request_text_order(ref http_parsed_request* request, int a, int b):
	ref WByteString* text = request.text
	ref byte[] view = byte_string_view(text)
	int x = http_request_header_start(request, a)
	int x_end = http_request_mark(request, 4 + 2 * a)
	int y = http_request_header_start(request, b)
	int y_end = http_request_mark(request, 4 + 2 * b)
	while ((x < x_end) && (y < y_end)):
		int difference = (view[x] & 255) - (view[y] & 255)
		if (difference != 0): return difference
		x = x + 1
		y = y + 1
	return (x_end - x) - (y_end - y)


# Appends the text of one request, or of the end of the stream.
void request_text_append(refmut WByteString* out, ref http_parsed_request* request):
	if (request.status == http_reader_closed()):
		byte_string_push(out, cast(byte, 'C'))
		request_text_number(out, request.consumed)
		return
	byte_string_push(out, cast(byte, 'R'))
	request_text_number(out, request.error)
	if (http_request_has_line(request) != 0):
		request_text_owned(out, http_request_method(request))
		request_text_owned(out, http_request_target(request))
		request_text_owned(out, http_request_path(request))
		request_text_owned(out, http_request_query(request))
	else:
		for i in range(4):
			byte_string_push(out, cast(byte, '-'))
			byte_string_push(out, cast(byte, '|'))
	request_text_number(out, request.http_minor)
	# The first line of each name, sorted by name.
	own WBuffer[int]* order = buffer_new[int]()
	int lines = http_request_header_lines(request)
	for line in range(lines):
		int seen = 0
		for earlier in range(line):
			if (request_text_order(request, earlier, line) == 0): seen = 1
		if (seen == 0):
			buffer_push[int](order, line)
			int at = buffer_length[int](order) - 1
			while (at > 0):
				int before = buffer_get[int](order, at - 1)
				if (request_text_order(request, line, before) >= 0): break
				buffer_set[int](order, at, before)
				buffer_set[int](order, at - 1, line)
				at = at - 1
	int names = buffer_length[int](order)
	request_text_number(out, names)
	for which in range(names):
		own WByteString* name = http_request_header_name(request, buffer_get[int](order, which))
		request_text_bytes(out, byte_string_view(name))
		request_text_owned(out, http_request_header(request, byte_string_view(name)))
	ref WByteString* body = request.body
	request_text_bytes(out, byte_string_view(body))
	if (request.error == 0): request_text_number(out, request.keep_alive)
	request_text_number(out, request.consumed)


# The text of every request in data, which is all a peer sent: at most
# 64 requests, up to the first that fails or the end. Returns the last
# request's error, 0 when the stream ended cleanly.
int request_text_of(refmut WByteString* out, ref byte[] data):
	int at = 0
	int rounds = 0
	while (rounds < 64):
		own http_parsed_request* request = http_parse_request(data[at:])
		int used = request.consumed
		request.consumed = at + used
		request_text_append(out, request)
		if (request.status != http_reader_ready()): return request.error
		at = at + used
		rounds = rounds + 1
	return 0


# Appends the text of everything the reader has to give. Returns 1 when
# the stream is over: a failure, the end, or 64 requests.
int request_text_drain(refmut http_request_reader* reader, refmut WByteString* out, refmut int* taken):
	while (1):
		int status = http_request_reader_status(reader)
		if (status == http_reader_pending()): return 0
		own http_parsed_request* request = http_request_reader_take(reader)
		request_text_append(out, request)
		if (status != http_reader_ready()): return 1
		*taken = *taken + 1
		if (*taken >= 64): return 1
	return 1


# The same text as request_text_of gives, from an http_request_reader
# that is fed data `step` bytes at a time and then told it has ended.
void request_text_fed(refmut WByteString* out, ref byte[] data, int step):
	own http_request_reader* reader = http_request_reader_new()
	int count = 0
	refmut int* taken = &count
	int at = 0
	int finished = 0
	while ((at < data.length) && (finished == 0)):
		int next = at + step
		if (next > data.length): next = data.length
		http_request_reader_feed(reader, data[at:next])
		at = next
		finished = request_text_drain(reader, out, taken)
	if (finished == 0):
		http_request_reader_end(reader)
		request_text_drain(reader, out, taken)


# The digest the corpus gives for a text.
int request_text_digest(ref byte[] text):
	int digest = 0
	for i in range(text.length): digest = (digest * 31 + (text[i] & 255)) & 0xffffff
	return digest
