# One canonical text for a response read from a byte stream, so that
# readers can be compared by comparing bytes. Checked code with no
# unsafe: block; tests/safe_http_response_tool.w,
# tests/safe_http_client_runtime_fixture.w and
# tests/safe_http_client_diff_test.w import it, and the last one writes
# the same text from http_client.w's http_response. response_text_of
# reads a stream at once; response_text_fed reads it through an
# http_response_reader.
#
# A number is its decimal digits and '|'. A text is its length, '|',
# its bytes and '|'. A stream that ended before its first byte is 'C'.
# Any other is 'P', the error, the status (0 when the header block
# never ended), the version digit unless the status is 0, the framing,
# the keep-alive flag, the number of different header names, then for
# each name in byte order the name and the value (the values of the
# lines that have it, joined by ", ") as texts, the number of
# Set-Cookie lines and their values in order as texts, and the body as
# a text. The body is left out when the error is
# response_body_too_large_error(): how much of it was kept before the
# cap depends on how the bytes arrived.
import lib.safe_vector
import lib.safe_buffer
import libs.standard.web.http_scan
import libs.standard.web.http_client_scan
import libs.standard.web.http_client_checked


void response_text_number(refmut WByteString* out, int value):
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


void response_text_bytes(refmut WByteString* out, ref byte[] bytes):
	response_text_number(out, bytes.length)
	byte_string_append(out, bytes)
	byte_string_push(out, cast(byte, '|'))


void response_text_owned(refmut WByteString* out, own WByteString* bytes):
	response_text_bytes(out, byte_string_view(bytes))


# Compares the names of two header lines: negative, 0 or positive.
int response_text_order(ref http_parsed_response* response, int a, int b):
	ref WByteString* text = response.text
	ref byte[] view = byte_string_view(text)
	int x = http_parsed_mark(response, 2 * a - 1)
	int x_end = http_parsed_mark(response, 2 * a)
	int y = http_parsed_mark(response, 2 * b - 1)
	int y_end = http_parsed_mark(response, 2 * b)
	while ((x < x_end) && (y < y_end)):
		int difference = (view[x] & 255) - (view[y] & 255)
		if (difference != 0): return difference
		x = x + 1
		y = y + 1
	return (x_end - x) - (y_end - y)


# Appends the text of one response, or of a stream with nothing in it.
void response_text_append(refmut WByteString* out, ref http_parsed_response* response):
	if (response.state == response_reader_closed()):
		byte_string_push(out, cast(byte, 'C'))
		return
	byte_string_push(out, cast(byte, 'P'))
	response_text_number(out, response.error)
	response_text_number(out, response.status)
	if (response.status != 0): response_text_number(out, response.http_minor)
	response_text_number(out, response.framing)
	response_text_number(out, response.keep_alive)
	# The first line of each name, sorted by name.
	own WBuffer[int]* order = buffer_new[int]()
	int lines = http_parsed_header_lines(response)
	for line in range(lines):
		int seen = 0
		for earlier in range(line):
			if (response_text_order(response, earlier, line) == 0): seen = 1
		if (seen == 0):
			buffer_push[int](order, line)
			int at = buffer_length[int](order) - 1
			while (at > 0):
				int before = buffer_get[int](order, at - 1)
				if (response_text_order(response, line, before) >= 0): break
				buffer_set[int](order, at, before)
				buffer_set[int](order, at - 1, line)
				at = at - 1
	int names = buffer_length[int](order)
	response_text_number(out, names)
	for which in range(names):
		own WByteString* name = http_parsed_header_name(response, buffer_get[int](order, which))
		response_text_bytes(out, byte_string_view(name))
		response_text_owned(out, http_parsed_header(response, byte_string_view(name)))
	int cookies = http_parsed_set_cookie_count(response)
	response_text_number(out, cookies)
	for which in range(cookies): response_text_owned(out, http_parsed_set_cookie(response, which))
	if (response.error != response_body_too_large_error()):
		ref WByteString* body = response.body
		response_text_bytes(out, byte_string_view(body))


# The text of the response in data, which is all a peer sent. Returns
# the response's error, 0 when it is complete or the stream is empty.
int response_text_of(refmut WByteString* out, ref byte[] data, int head_request, int max_body):
	own http_parsed_response* response = http_parse_response(data, head_request, max_body)
	response_text_append(out, response)
	return response.error


# The same text as response_text_of gives, from an http_response_reader
# that is fed data `step` bytes at a time and then told it has ended.
# The reader stops being fed once the response is complete or has
# failed.
int response_text_fed(refmut WByteString* out, ref byte[] data, int step, int head_request, int max_body):
	own http_response_reader* reader = http_response_reader_new(head_request, max_body)
	int at = 0
	int state = response_reader_pending()
	while ((at < data.length) && (state == response_reader_pending())):
		int next = at + step
		if (next > data.length): next = data.length
		state = http_response_reader_feed(reader, data[at:next])
		at = next
	if (state == response_reader_pending()): http_response_reader_end(reader)
	own http_parsed_response* response = http_response_reader_take(reader)
	response_text_append(out, response)
	return response.error


# The digest the corpus gives for a text.
int response_text_digest(ref byte[] text):
	int digest = 0
	for i in range(text.length): digest = (digest * 31 + (text[i] & 255)) & 0xffffff
	return digest
