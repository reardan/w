# Checked HTTP/1.1 request reading
# (libs/standard/web/http_server_checked.w over the shared reader
# http_server_scan.w and http_scan.w), compiled under --safe by
# tests/safe_http_server_runtime_test.w and under every optimization
# configuration by tests/safe_opt_diff_test.w. A failed check prints
# its number and exits 1.
#
# The libraries under test contain no unsafe: block. This program has
# three of its own: one holds the string literals its requests are
# built from, two read the debug allocator's live count. It imports
# tests/safe_http_corpus.w, whose three hold the corpus's literals.
import lib.safe
import lib.safe_vector
import lib.safe_buffer
import lib.memory_debug
import libs.standard.web.http_scan
import libs.standard.web.http_server_scan
import libs.standard.web.http_server_checked
import tests.safe_http_request_text
import tests.safe_http_corpus


own WBuffer[byte]* input_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while (1):
		int next = http_corpus_byte(which, i)
		if (next < 0): break
		buffer_push[byte](out, cast(byte, next))
		i = i + 1
	return out


# Byte `index` of phrase `which`, 0 at its end. A string literal is a
# raw pointer, so the phrases the requests below are built from sit in
# an unsafe: block.
int phrase_char(int which, int index):
	int value = 0
	unsafe:
		char* text = c""
		if which == 0: text = c"GET / HTTP/1.1\x0d\x0a"
		if which == 1: text = c"Host: h\x0d\x0a"
		if which == 2: text = c"POST /upload HTTP/1.1\x0d\x0a"
		if which == 3: text = c"Content-Length: "
		if which == 4: text = c"Transfer-Encoding: chunked\x0d\x0a"
		if which == 5: text = c"\x0d\x0a"
		if which == 6: text = c"GET /"
		if which == 7: text = c" HTTP/1.1"
		if which == 8: text = c"X-Fill: "
		if which == 9: text = c"accept"
		if which == 10: text = c"text/html, text/plain, , */*"
		if which == 11: text = c"/search"
		if which == 12: text = c"q=w+lang&page=2"
		if which == 13: text = c"/search?q=w+lang&page=2"
		if which == 14: text = c"USER-agent"
		if which == 15: text = c"probe/1.0"
		if which == 16: text = c"x-absent"
		if which == 17: text = c"GET"
		if which == 18: text = c"X-A: 1\x0d\x0a"
		if which == 19: text = c"hello world"
		if which == 20: text = c"T: "
		value = text[index] & 255
	return value


void push_phrase(refmut WBuffer[byte]* out, int which):
	int i = 0
	while (1):
		int c = phrase_char(which, i)
		if (c == 0): break
		buffer_push[byte](out, cast(byte, c))
		i = i + 1


void push_fill(refmut WBuffer[byte]* out, int count, int c):
	for i in range(count): buffer_push[byte](out, cast(byte, c))


void push_number(refmut WBuffer[byte]* out, int value, int base):
	byte[12] digits
	int count = 0
	if (value == 0):
		digits[0] = cast(byte, '0')
		count = 1
	while (value > 0):
		int digit = value % base
		if (digit < 10): digits[count] = cast(byte, '0' + digit)
		else: digits[count] = cast(byte, 'a' + digit - 10)
		count = count + 1
		value = value / base
	while (count > 0):
		count = count - 1
		buffer_push[byte](out, digits[count])


# The line ending: carriage return and line feed, or the line feed
# alone.
void push_end(refmut WBuffer[byte]* out, int bare):
	if (bare == 0): buffer_push[byte](out, cast(byte, 13))
	buffer_push[byte](out, cast(byte, 10))


int same_bytes(ref byte[] a, ref byte[] b):
	if (a.length != b.length): return 0
	for i in range(a.length):
		if (a[i] != b[i]): return 0
	return 1


int is_phrase(ref byte[] bytes, int which):
	for i in range(bytes.length):
		if ((bytes[i] & 255) != phrase_char(which, i)): return 0
	return phrase_char(which, bytes.length) == 0


int is_phrase_owned(own WByteString* bytes, int which):
	return is_phrase(byte_string_view(bytes), which)


int is_request_error(int error):
	if (error == 0): return 1
	return (error >= request_bad_request_error()) && (error <= request_not_implemented_error())


# 1 when the reader fed `step` bytes at a time gives this text.
int reader_agrees(ref byte[] data, int step, ref byte[] text):
	own WByteString* fed = byte_string_new()
	request_text_fed(fed, data, step)
	return same_bytes(byte_string_view(fed), text)


# How many requests the stream gives, the failed one included.
int stream_requests(ref byte[] data):
	int at = 0
	int count = 0
	while (count < 64):
		own http_parsed_request* request = http_parse_request(data[at:])
		if (request.status == http_reader_closed()): return count
		count = count + 1
		if (request.status != http_reader_ready()): return count
		at = at + request.consumed
	return count


# Every input against its entry, read at once and through a reader fed
# one byte, five bytes and everything at a time.
int corpus():
	for which in range(http_corpus_count()):
		own WBuffer[byte]* input = input_bytes(which)
		ref byte[] data = buffer_view[byte](input)
		own WByteString* text = byte_string_new()
		int error = request_text_of(text, data)
		ref byte[] bytes = byte_string_view(text)
		if (error != http_corpus_error(which)): return 10000 + which
		if ((which < http_corpus_valid()) != (error == 0)): return 11000 + which
		if (bytes.length != http_corpus_length(which)): return 12000 + which
		if (request_text_digest(bytes) != http_corpus_digest(which)): return 13000 + which
		if (stream_requests(data) != http_corpus_requests(which)): return 14000 + which
		if (reader_agrees(data, 1, bytes) == 0): return 15000 + which
		if (reader_agrees(data, 5, bytes) == 0): return 16000 + which
		if (reader_agrees(data, 4096, bytes) == 0): return 17000 + which
	return 0


# A stream cut short is the requests that were complete and then the
# end of the connection or one request that fails; a reader fed a byte
# at a time must give what reading at once gives. A cut input that was
# valid can only fail as a malformed request (the bytes ended inside
# it) or, cut where a chunk should end, as a malformed chunk. Input 3
# (a chunked body with trailers) is cut at every byte, the others in
# five places: under the debug allocator this program runs with, each
# allocation is a system call, and
# tests/safe_http_server_diff_test.w cuts every input at every byte.
int prefixes():
	for which in range(http_corpus_count()):
		own WBuffer[byte]* whole = input_bytes(which)
		ref byte[] bytes = buffer_view[byte](whole)
		int full = http_corpus_requests(which)
		int step = bytes.length / 5 + 1
		if (which == 3): step = 1
		int cut = 0
		while (cut < bytes.length):
			ref byte[] data = bytes[0:cut]
			own WByteString* text = byte_string_new()
			int error = request_text_of(text, data)
			if (is_request_error(error) == 0): return 20000 + which
			if (which < http_corpus_valid()):
				if ((error != 0) && (error != request_bad_request_error()) && (error != request_bad_chunk_error())): return 21000 + which
			if (stream_requests(data) > full): return 22000 + which
			if (reader_agrees(data, 1, byte_string_view(text)) == 0): return 23000 + which
			cut = cut + step
	return 0


# Single-bit flips of a request with a Content-Length body (input 2,
# every third bit) and of a chunked one (input 3, every seventh): each
# is a request, a clean failure or the end, the same through a reader
# fed three bytes at a time. tests/safe_http_server_diff_test.w flips
# every bit of every input.
int corruptions():
	for round in range(2):
		int which = 2
		int step = 3
		if (round == 1):
			which = 3
			step = 7
		own WBuffer[byte]* whole = input_bytes(which)
		int length = buffer_length[byte](whole)
		int bit = 0
		while (bit < length * 8):
			int at = bit / 8
			int mask = 1 << (bit % 8)
			int original = buffer_get[byte](whole, at) & 255
			buffer_set[byte](whole, at, cast(byte, original ^ mask))
			ref byte[] data = buffer_view[byte](whole)
			own WByteString* text = byte_string_new()
			int error = request_text_of(text, data)
			if (is_request_error(error) == 0): return 30000 + round
			if (reader_agrees(data, 3, byte_string_view(text)) == 0): return 31000 + round
			buffer_set[byte](whole, at, cast(byte, original))
			bit = bit + step
	return 0


# The error reading `data` at once ends with, 0 for none.
int error_of(ref byte[] data):
	own WByteString* text = byte_string_new()
	int error = request_text_of(text, data)
	if (reader_agrees(data, 997, byte_string_view(text)) == 0): return 1
	return error


# A request whose request line has `length` bytes before its line
# ending.
int line_limit(int length, int bare):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_phrase(out, 6)
	push_fill(out, length - 14, 'p')
	push_phrase(out, 7)
	push_end(out, bare)
	push_phrase(out, 1)
	push_end(out, bare)
	return error_of(buffer_view[byte](out))


# A request with a header line of `length` bytes.
int header_limit(int length, int bare):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_phrase(out, 0)
	push_phrase(out, 1)
	push_phrase(out, 8)
	push_fill(out, length - 8, 'v')
	push_end(out, bare)
	push_end(out, bare)
	return error_of(buffer_view[byte](out))


# A request with `lines` header lines.
int count_limit(int lines):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_phrase(out, 0)
	push_phrase(out, 1)
	for i in range(lines - 1): push_phrase(out, 18)
	push_phrase(out, 5)
	return error_of(buffer_view[byte](out))


# Lines of 1000 bytes (1002 with their endings) and a last one sized
# so that the block counts `total` bytes.
void push_block(refmut WBuffer[byte]* out, int total):
	while (total > 1100):
		push_phrase(out, 8)
		push_fill(out, 992, 'b')
		push_phrase(out, 5)
		total = total - 1002
	push_phrase(out, 8)
	push_fill(out, total - 10, 'c')
	push_phrase(out, 5)


# A request whose header block counts `total` bytes.
int block_limit(int total):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_phrase(out, 0)
	push_phrase(out, 1)
	push_block(out, total - 9)
	push_phrase(out, 5)
	return error_of(buffer_view[byte](out))


void push_chunked_head(refmut WBuffer[byte]* out):
	push_phrase(out, 2)
	push_phrase(out, 1)
	push_phrase(out, 4)
	push_phrase(out, 5)


# A chunked request whose chunk-size line has `length` bytes.
int chunk_line_limit(int length):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_chunked_head(out)
	buffer_push[byte](out, cast(byte, '1'))
	buffer_push[byte](out, cast(byte, ';'))
	push_fill(out, length - 2, 'e')
	push_phrase(out, 5)
	buffer_push[byte](out, cast(byte, 'z'))
	push_phrase(out, 5)
	buffer_push[byte](out, cast(byte, '0'))
	push_phrase(out, 5)
	push_phrase(out, 5)
	return error_of(buffer_view[byte](out))


# A chunked request with one trailer line of `length` bytes.
int trailer_line_limit(int length):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_chunked_head(out)
	buffer_push[byte](out, cast(byte, '0'))
	push_phrase(out, 5)
	push_phrase(out, 20)
	push_fill(out, length - 3, 't')
	push_phrase(out, 5)
	push_phrase(out, 5)
	return error_of(buffer_view[byte](out))


# A chunked request whose trailer block counts `total` bytes.
int trailer_block_limit(int total):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_chunked_head(out)
	buffer_push[byte](out, cast(byte, '0'))
	push_phrase(out, 5)
	push_block(out, total)
	push_phrase(out, 5)
	return error_of(buffer_view[byte](out))


# The status of a reader that was fed the head of a request announcing
# a body of `length` bytes and nothing more.
int announced(int length, int chunked):
	own WBuffer[byte]* out = buffer_new[byte]()
	if (chunked != 0):
		push_chunked_head(out)
		push_number(out, length, 16)
		push_phrase(out, 5)
	else:
		push_phrase(out, 2)
		push_phrase(out, 1)
		push_phrase(out, 3)
		push_number(out, length, 10)
		push_phrase(out, 5)
		push_phrase(out, 5)
	own http_request_reader* reader = http_request_reader_new()
	return http_request_reader_feed(reader, buffer_view[byte](out))


# The total of a chunked body is capped like a Content-Length. A
# gigabyte of chunks is too much to send here, so the reader's own
# count is set just under the cap before the next chunk size arrives.
int body_limit():
	own WBuffer[byte]* out = buffer_new[byte]()
	push_chunked_head(out)
	own http_scan_state* state = new http_scan_state
	refmut http_scan_state* s = state
	http_request_state_begin(s)
	byte[8192] storage
	refmut byte[] line = storage
	own WByteString* text = byte_string_new()
	own WBuffer[int]* marks = buffer_new[int]()
	own WByteString* body = byte_string_new()
	if (http_request_drive(s, buffer_view[byte](out), line, text, marks, body) != http_event_more()): return 1
	if (s.phase != http_phase_chunk_size()): return 2
	for round in range(2):
		own WBuffer[byte]* chunk = buffer_new[byte]()
		buffer_push[byte](chunk, cast(byte, '4'))
		push_phrase(chunk, 5)
		s.pos = 0
		s.body_total = http_scan_max_length() - 4 + round
		int event = http_request_drive(s, buffer_view[byte](chunk), line, text, marks, body)
		# Exactly the cap is accepted; one byte more is not.
		if (round == 0):
			if ((event != http_event_more()) || (s.phase != http_phase_chunk_data())): return 3
			s.phase = http_phase_chunk_size()
		else:
			if ((event != http_event_error()) || (s.error != request_body_too_large_error())): return 4
	return 0


# The limits, each at its last accepted value and one past it. A line
# may have http_scan_max_line() bytes before its line feed, the
# carriage return counted.
int limits():
	int too_large = request_headers_too_large_error()
	if (line_limit(8191, 0) != 0): return 40001
	if (line_limit(8192, 0) != too_large): return 40002
	if (line_limit(8192, 1) != 0): return 40003
	if (line_limit(8193, 1) != too_large): return 40004
	if (header_limit(8191, 0) != 0): return 40005
	if (header_limit(8192, 0) != too_large): return 40006
	if (header_limit(8192, 1) != 0): return 40007
	if (header_limit(8193, 1) != too_large): return 40008
	if (count_limit(100) != 0): return 40009
	if (count_limit(101) != too_large): return 40010
	if (block_limit(65536) != 0): return 40011
	if (block_limit(65537) != too_large): return 40012
	if (chunk_line_limit(8191) != 0): return 40013
	if (chunk_line_limit(8192) != request_bad_chunk_error()): return 40014
	if (trailer_line_limit(8191) != 0): return 40015
	if (trailer_line_limit(8192) != too_large): return 40016
	if (trailer_block_limit(65536) != 0): return 40017
	if (trailer_block_limit(65537) != too_large): return 40018
	# A length or a chunk size at the cap is waited for; one over it
	# is refused when its line arrives, before any byte of the body.
	if (announced(http_scan_max_length(), 0) != http_reader_pending()): return 40019
	if (announced(http_scan_max_length() + 1, 0) != http_reader_failed()): return 40020
	if (announced(http_scan_max_chunk(), 1) != http_reader_pending()): return 40021
	if (announced(http_scan_max_chunk() + 1, 1) != http_reader_failed()): return 40022
	int result = body_limit()
	if (result != 0): return 40100 + result
	return 0


int payload_next(int x):
	x = (x * 1103515245 + 12345) & 0x7fffffff
	return x


# Appends `size` bytes of a reproducible payload.
void push_payload(refmut WBuffer[byte]* out, int size, int seed):
	int x = seed
	for i in range(size):
		x = payload_next(x)
		buffer_push[byte](out, cast(byte, (x >> 16) & 255))


# A request with a Content-Length body of `size` payload bytes.
void push_length_request(refmut WBuffer[byte]* out, int size, int seed):
	push_phrase(out, 2)
	push_phrase(out, 1)
	push_phrase(out, 3)
	push_number(out, size, 10)
	push_phrase(out, 5)
	push_phrase(out, 5)
	push_payload(out, size, seed)


# The same body in chunks of 1 to `largest` bytes.
void push_chunked_request(refmut WBuffer[byte]* out, int size, int seed, int largest):
	own WBuffer[byte]* payload = buffer_new[byte]()
	push_payload(payload, size, seed)
	push_chunked_head(out)
	int x = seed + 7
	int at = 0
	while (at < size):
		x = payload_next(x)
		int chunk = 1 + (x >> 8) % largest
		if (chunk > size - at): chunk = size - at
		push_number(out, chunk, 16)
		push_phrase(out, 5)
		for i in range(chunk): buffer_push[byte](out, buffer_get[byte](payload, at + i))
		push_phrase(out, 5)
		at = at + chunk
	buffer_push[byte](out, cast(byte, '0'))
	push_phrase(out, 5)
	push_phrase(out, 5)


# 1 when the request is complete and its body is that payload.
int is_payload(ref http_parsed_request* request, int size, int seed):
	if ((request.status != http_reader_ready()) || (request.error != 0)): return 0
	ref WByteString* body = request.body
	ref byte[] view = byte_string_view(body)
	if (view.length != size): return 0
	int x = seed
	for i in range(size):
		x = payload_next(x)
		if ((view[i] & 255) != ((x >> 16) & 255)): return 0
	return 1


# Bodies around the sizes of a read buffer and far beyond, by
# Content-Length and in chunks, read at once and through a reader fed
# 1000 bytes at a time.
int bodies():
	for round in range(9):
		int size = 0
		if (round == 1): size = 1
		if (round == 2): size = 4095
		if (round == 3): size = 4096
		if (round == 4): size = 4097
		if (round == 5): size = 65535
		if (round == 6): size = 65537
		if (round == 7): size = 70000
		if (round == 8): size = 300000
		for chunked in range(2):
			own WBuffer[byte]* out = buffer_new[byte]()
			if (chunked == 0): push_length_request(out, size, 1000 + round)
			else: push_chunked_request(out, size, 1000 + round, 5000)
			ref byte[] data = buffer_view[byte](out)
			own http_parsed_request* request = http_parse_request(data)
			if (is_payload(request, size, 1000 + round) == 0): return 50000 + round * 10 + chunked
			if (request.consumed != data.length): return 51000 + round * 10 + chunked
			own http_request_reader* reader = http_request_reader_new()
			int at = 0
			while (at < data.length):
				int next = at + 1000
				if (next > data.length): next = data.length
				int status = http_request_reader_feed(reader, data[at:next])
				if ((next < data.length) && (status != http_reader_pending())): return 52000 + round * 10 + chunked
				at = next
			if (http_request_reader_status(reader) != http_reader_ready()): return 53000 + round * 10 + chunked
			own http_parsed_request* fed = http_request_reader_take(reader)
			if (is_payload(fed, size, 1000 + round) == 0): return 54000 + round * 10 + chunked
			if (fed.consumed != data.length): return 55000 + round * 10 + chunked
	return 0


# Fifty requests back to back, bodies of 0 to 3000 bytes alternately
# by length and chunked, fed 333 bytes at a time: each comes out in
# order, with its body, and `consumed` is where it ended in the stream.
int pipeline():
	own WBuffer[byte]* out = buffer_new[byte]()
	own WBuffer[int]* ends = buffer_new[int]()
	for which in range(50):
		int size = (which * 61) % 3001
		if (which % 2 == 0): push_length_request(out, size, which)
		else: push_chunked_request(out, size, which, 700)
		buffer_push[int](ends, buffer_length[byte](out))
	ref byte[] data = buffer_view[byte](out)
	own http_request_reader* reader = http_request_reader_new()
	int taken = 0
	int at = 0
	while (at < data.length):
		int next = at + 333
		if (next > data.length): next = data.length
		http_request_reader_feed(reader, data[at:next])
		at = next
		while (http_request_reader_status(reader) == http_reader_ready()):
			own http_parsed_request* request = http_request_reader_take(reader)
			if (taken >= 50): return 60000
			if (is_payload(request, (taken * 61) % 3001, taken) == 0): return 61000 + taken
			if (request.consumed != buffer_get[int](ends, taken)): return 62000 + taken
			if (request.keep_alive != 1): return 63000 + taken
			taken = taken + 1
	if (taken != 50): return 64000 + taken
	if (http_request_reader_status(reader) != http_reader_pending()): return 65000
	if (http_request_reader_end(reader) != http_reader_closed()): return 65001
	own http_parsed_request* last = http_request_reader_take(reader)
	if ((last.status != http_reader_closed()) || (last.consumed != data.length)): return 65002
	# The same stream read at once, request by request.
	at = 0
	for which in range(50):
		own http_parsed_request* request = http_parse_request(data[at:])
		if (is_payload(request, (which * 61) % 3001, which) == 0): return 66000 + which
		at = at + request.consumed
		if (at != buffer_get[int](ends, which)): return 67000 + which
	return 0


# The reader's states: nothing to take while a request is incomplete,
# bytes fed behind a complete request wait for it to be taken, a
# failure stays, and the end of the input is the end of the connection
# only between requests.
int protocol():
	own WBuffer[byte]* two = input_bytes(9)
	ref byte[] data = buffer_view[byte](two)
	own WByteString* expected = byte_string_new()
	request_text_of(expected, data)
	own http_request_reader* reader = http_request_reader_new()
	if (http_request_reader_status(reader) != http_reader_pending()): return 70001
	own http_parsed_request* nothing = http_request_reader_take(reader)
	if ((nothing.status != http_reader_pending()) || (http_request_has_line(nothing) != 0)): return 70002
	if (http_request_reader_feed(reader, data[0:10]) != http_reader_pending()): return 70003
	own http_parsed_request* partial = http_request_reader_take(reader)
	if ((partial.status != http_reader_pending()) || (partial.consumed != 10)): return 70004
	# Both requests arrive before the first is taken.
	if (http_request_reader_feed(reader, data[10:60]) != http_reader_ready()): return 70005
	if (http_request_reader_feed(reader, data[60:]) != http_reader_ready()): return 70006
	own WByteString* text = byte_string_new()
	own http_parsed_request* first = http_request_reader_take(reader)
	request_text_append(text, first)
	if (http_request_reader_status(reader) != http_reader_ready()): return 70007
	if (http_request_reader_end(reader) != http_reader_ready()): return 70008
	own http_parsed_request* second = http_request_reader_take(reader)
	request_text_append(text, second)
	if (http_request_reader_status(reader) != http_reader_closed()): return 70009
	own http_parsed_request* closed = http_request_reader_take(reader)
	request_text_append(text, closed)
	if (same_bytes(byte_string_view(text), byte_string_view(expected)) == 0): return 70010
	if (http_request_reader_feed(reader, data) != http_reader_closed()): return 70011
	# The input ends inside a request.
	own http_request_reader* cut = http_request_reader_new()
	if (http_request_reader_feed(cut, data[0:20]) != http_reader_pending()): return 70012
	if (http_request_reader_end(cut) != http_reader_failed()): return 70013
	own http_parsed_request* failed = http_request_reader_take(cut)
	if ((failed.status != http_reader_failed()) || (failed.error != request_bad_request_error())): return 70014
	# A failure stays: more bytes change nothing.
	own WBuffer[byte]* bad = input_bytes(http_corpus_valid() + 1)
	own http_request_reader* broken = http_request_reader_new()
	if (http_request_reader_feed(broken, buffer_view[byte](bad)) != http_reader_failed()): return 70015
	if (http_request_reader_feed(broken, data) != http_reader_failed()): return 70016
	own http_parsed_request* once = http_request_reader_take(broken)
	own http_parsed_request* again = http_request_reader_take(broken)
	if ((once.error != request_bad_request_error()) || (again.error != once.error) || (again.status != http_reader_failed())): return 70017
	# A line that outgrows the reader's first 256 bytes of line
	# storage, a byte at a time.
	own WBuffer[byte]* long = buffer_new[byte]()
	push_phrase(long, 0)
	push_phrase(long, 1)
	push_phrase(long, 8)
	push_fill(long, 5000, 'v')
	push_phrase(long, 5)
	push_phrase(long, 5)
	ref byte[] wide = buffer_view[byte](long)
	own http_request_reader* slow = http_request_reader_new()
	for i in range(wide.length):
		int status = http_request_reader_feed(slow, wide[i : i + 1])
		if ((i + 1 < wide.length) && (status != http_reader_pending())): return 70018
	own http_parsed_request* grown = http_request_reader_take(slow)
	if ((grown.status != http_reader_ready()) || (http_request_header_lines(grown) != 2)): return 70019
	own WByteString* value = http_request_header_value(grown, 1)
	if (byte_string_length(value) != 5000): return 70020
	return 0


own WBuffer[byte]* phrase_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_phrase(out, which)
	return out


# The parts of a request by name: input 1 has a query and four header
# lines, input 15 a field on four lines.
int accessors():
	own WBuffer[byte]* input = input_bytes(1)
	own http_parsed_request* request = http_parse_request(buffer_view[byte](input))
	if ((request.status != http_reader_ready()) || (request.http_minor != 1) || (request.keep_alive != 1)): return 80001
	if (is_phrase_owned(http_request_method(request), 17) == 0): return 80002
	if (is_phrase_owned(http_request_target(request), 13) == 0): return 80003
	if (is_phrase_owned(http_request_path(request), 11) == 0): return 80004
	if (is_phrase_owned(http_request_query(request), 12) == 0): return 80005
	if (http_request_header_lines(request) != 4): return 80006
	own WBuffer[byte]* agent = phrase_bytes(14)
	if (http_request_header_count(request, buffer_view[byte](agent)) != 1): return 80007
	if (is_phrase_owned(http_request_header(request, buffer_view[byte](agent)), 15) == 0): return 80008
	if (http_request_header_is(request, 1, buffer_view[byte](agent)) != 1): return 80009
	if (is_phrase_owned(http_request_header_value(request, 1), 15) == 0): return 80010
	own WBuffer[byte]* absent = phrase_bytes(16)
	if (http_request_header_count(request, buffer_view[byte](absent)) != 0): return 80011
	own WByteString* none = http_request_header(request, buffer_view[byte](absent))
	if (byte_string_length(none) != 0): return 80012
	own WBuffer[byte]* repeated = input_bytes(15)
	own http_parsed_request* joined = http_parse_request(buffer_view[byte](repeated))
	own WBuffer[byte]* accept = phrase_bytes(9)
	if (http_request_header_count(joined, buffer_view[byte](accept)) != 4): return 80013
	if (is_phrase_owned(http_request_header(joined, buffer_view[byte](accept)), 10) == 0): return 80014
	if (is_phrase_owned(http_request_header_name(joined, 2), 9) == 0): return 80015
	# A body, and the request line of a request that failed later.
	own WBuffer[byte]* posted = input_bytes(2)
	own http_parsed_request* post = http_parse_request(buffer_view[byte](posted))
	ref WByteString* body = post.body
	if (is_phrase(byte_string_view(body), 19) == 0): return 80016
	own http_parsed_request* cut = http_parse_request(buffer_view[byte](posted)[0:95])
	ref WByteString* dropped = cut.body
	if ((cut.status != http_reader_failed()) || (byte_string_length(dropped) != 0)): return 80017
	if ((http_request_has_line(cut) == 0) || (http_request_header_lines(cut) != 3) || (cut.keep_alive != 0)): return 80018
	own WBuffer[byte]* empty = buffer_new[byte]()
	own http_parsed_request* closed = http_parse_request(buffer_view[byte](empty))
	if ((closed.status != http_reader_closed()) || (closed.error != 0) || (http_request_has_line(closed) != 0)): return 80019
	own WByteString* method = http_request_method(closed)
	if (byte_string_length(method) != 0): return 80020
	return 0


int exercise():
	int result = corpus()
	if (result): return result
	result = prefixes()
	if (result): return result
	result = corruptions()
	if (result): return result
	result = limits()
	if (result): return result
	result = bodies()
	if (result): return result
	result = pipeline()
	if (result): return result
	result = protocol()
	if (result): return result
	return accessors()


int live_allocations():
	int live = 0
	unsafe:
		live = debug_alloc_report_leaks()
	return live


int main():
	unsafe:
		malloc_force_debug_mode()
	int before = live_allocations()
	int result = exercise()
	if (result):
		# An exit status keeps only the low byte, so the check number
		# is printed.
		safe_println_int(result)
		return 1
	return live_allocations() - before
