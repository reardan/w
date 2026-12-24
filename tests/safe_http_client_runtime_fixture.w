# Checked HTTP/1.1 response reading
# (libs/standard/web/http_client_checked.w over the shared reader
# http_client_scan.w and http_scan.w), compiled under --safe by
# tests/safe_http_client_runtime_test.w and under every optimization
# configuration by tests/safe_opt_diff_test.w. A failed check prints
# its number and exits 1.
#
# The libraries under test contain no unsafe: block. This program has
# three of its own: one holds the string literals its responses are
# built from, two read the debug allocator's live count. It imports
# tests/safe_http_response_corpus.w, whose three hold the corpus's
# literals.
import lib.safe
import lib.safe_vector
import lib.safe_buffer
import lib.memory_debug
import libs.standard.web.http_scan
import libs.standard.web.http_client_scan
import libs.standard.web.http_client_checked
import tests.safe_http_response_text
import tests.safe_http_response_corpus


own WBuffer[byte]* input_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while (1):
		int next = http_response_corpus_byte(which, i)
		if (next < 0): break
		buffer_push[byte](out, cast(byte, next))
		i = i + 1
	return out


# Byte `index` of phrase `which`, 0 at its end. A string literal is a
# raw pointer, so the phrases the responses below are built from sit in
# an unsafe: block.
int phrase_char(int which, int index):
	int value = 0
	unsafe:
		char* text = c""
		if which == 0: text = c"HTTP/1.1 200 OK\x0d\x0a"
		if which == 1: text = c"HTTP/1.1 100 Continue\x0d\x0a"
		if which == 2: text = c"HTTP/1.1 200 "
		if which == 3: text = c"Content-Length: "
		if which == 4: text = c"Transfer-Encoding: chunked\x0d\x0a"
		if which == 5: text = c"\x0d\x0a"
		if which == 6: text = c"HTTP/1.1 204 No Content\x0d\x0a"
		if which == 7: text = c"X-A: 1\x0d\x0a"
		if which == 8: text = c"X-Fill: "
		if which == 9: text = c"vary"
		if which == 10: text = c"Accept, Origin, , *"
		if which == 11: text = c"/next?x=1"
		if which == 12: text = c"/a, /b"
		if which == 13: text = c"a=1; Path=/"
		if which == 14: text = c"b=2; Expires=Wed, 21 Oct 2026 07:28:00 GMT"
		if which == 15: text = c"CONTENT-type"
		if which == 16: text = c"text/plain"
		if which == 17: text = c"x-absent"
		if which == 18: text = c"content-type"
		if which == 19: text = c"hello world"
		if which == 20: text = c"T: "
		if which == 21: text = c"hello"
		if which == 22: text = c"HTTP/1.1 200 OK\x0d\x0aContent-Length: 5\x0d\x0a\x0d\x0ahello"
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


# The cap on a body for the checks that are not about it.
int roomy():
	return http_scan_max_length()


int is_response_error(int error):
	if (error == 0): return 1
	return (error >= response_bad_response_error()) && (error <= response_truncated_body_error())


# 1 when the reader fed `step` bytes at a time gives this text.
int reader_agrees(ref byte[] data, int step, int head_request, ref byte[] text):
	own WByteString* fed = byte_string_new()
	response_text_fed(fed, data, step, head_request, roomy())
	return same_bytes(byte_string_view(fed), text)


# Every input against its entry, as the answer to a GET and to a HEAD,
# read at once and through a reader fed one byte, five bytes and
# everything at a time.
int corpus():
	for which in range(http_response_corpus_count()):
		own WBuffer[byte]* input = input_bytes(which)
		ref byte[] data = buffer_view[byte](input)
		own http_parsed_response* response = http_parse_response(data, 0, roomy())
		own WByteString* text = byte_string_new()
		response_text_append(text, response)
		ref byte[] bytes = byte_string_view(text)
		if (response.error != http_response_corpus_error(which)): return 10000 + which
		if ((which < http_response_corpus_valid()) != (response.error == 0)): return 11000 + which
		if (response.status != http_response_corpus_status(which)): return 12000 + which
		if (bytes.length != http_response_corpus_length(which)): return 13000 + which
		if (response_text_digest(bytes) != http_response_corpus_digest(which)): return 14000 + which
		if (response.consumed != http_response_corpus_consumed(which)): return 15000 + which
		if (reader_agrees(data, 1, 0, bytes) == 0): return 16000 + which
		if (reader_agrees(data, 5, 0, bytes) == 0): return 17000 + which
		if (reader_agrees(data, 4096, 0, bytes) == 0): return 18000 + which
		own WByteString* head = byte_string_new()
		int head_error = response_text_of(head, data, 1, roomy())
		ref byte[] head_bytes = byte_string_view(head)
		if (head_error != http_response_corpus_head_error(which)): return 19000 + which
		if (response_text_digest(head_bytes) != http_response_corpus_head_digest(which)): return 20000 + which
		if (reader_agrees(data, 3, 1, head_bytes) == 0): return 21000 + which
	return 0


# A stream cut short is a response that fails or, for a body that runs
# to the end of the connection, a shorter one; a reader fed a byte at a
# time must give what reading at once gives. A cut input that was valid
# can only fail as a malformed response (the bytes ended inside the
# head), a malformed chunk (cut where a chunk should end) or a
# truncated body. Input 2, a chunked body with trailers, is cut at
# every byte; the others at five places.
int prefixes():
	for which in range(http_response_corpus_count()):
		own WBuffer[byte]* whole = input_bytes(which)
		ref byte[] bytes = buffer_view[byte](whole)
		int step = bytes.length / 5 + 1
		if (which == 2): step = 1
		int cut = 0
		while (cut < bytes.length):
			ref byte[] data = bytes[0:cut]
			own WByteString* text = byte_string_new()
			int error = response_text_of(text, data, 0, roomy())
			if (is_response_error(error) == 0): return 30000 + which
			if (which < http_response_corpus_valid()):
				if ((error == response_headers_too_large_error()) || (error == response_body_too_large_error())): return 31000 + which
			if (reader_agrees(data, 1, 0, byte_string_view(text)) == 0): return 32000 + which
			cut = cut + step
	return 0


# Single-bit flips of a response with a Content-Length body (input 0,
# every third bit) and of a chunked one (input 2, every seventh): each
# is a response or a response error, and the reader fed three bytes at
# a time agrees with reading at once.
int corruptions():
	for round in range(2):
		int which = 0
		int step = 3
		if (round == 1):
			which = 2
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
			int error = response_text_of(text, data, 0, roomy())
			if (is_response_error(error) == 0): return 40000 + round
			if (reader_agrees(data, 3, 0, byte_string_view(text)) == 0): return 41000 + round
			buffer_set[byte](whole, at, cast(byte, original))
			bit = bit + step
	return 0


# The error reading `data` at once ends with, 0 for none; 1 when the
# reader fed 997 bytes at a time disagrees.
int error_of(ref byte[] data):
	own WByteString* text = byte_string_new()
	int error = response_text_of(text, data, 0, roomy())
	if (reader_agrees(data, 997, 0, byte_string_view(text)) == 0): return 1
	return error


void push_empty_body(refmut WBuffer[byte]* out, int bare):
	push_phrase(out, 3)
	buffer_push[byte](out, cast(byte, '0'))
	push_end(out, bare)
	push_end(out, bare)


# A response whose status line has `length` bytes before its line
# ending.
int line_limit(int length, int bare):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_phrase(out, 2)
	push_fill(out, length - 13, 'r')
	push_end(out, bare)
	push_empty_body(out, bare)
	return error_of(buffer_view[byte](out))


# A response with a header line of `length` bytes, in an interim
# response in front of it when `interim` is 1.
int header_limit(int length, int bare, int interim):
	own WBuffer[byte]* out = buffer_new[byte]()
	if (interim != 0): push_phrase(out, 1)
	else: push_phrase(out, 0)
	push_phrase(out, 8)
	push_fill(out, length - 8, 'v')
	push_end(out, bare)
	if (interim != 0):
		push_end(out, bare)
		push_phrase(out, 0)
	push_empty_body(out, bare)
	return error_of(buffer_view[byte](out))


# A response with `lines` header lines, after an interim response with
# as many when `interim` is 1: each block is counted on its own.
int count_limit(int lines, int interim):
	own WBuffer[byte]* out = buffer_new[byte]()
	if (interim != 0):
		push_phrase(out, 1)
		for i in range(lines): push_phrase(out, 7)
		push_phrase(out, 5)
	push_phrase(out, 0)
	for i in range(lines - 1): push_phrase(out, 7)
	push_empty_body(out, 0)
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


# A response whose header block counts `total` bytes and has no
# framing field, so that an empty body runs to the end; after an
# interim response with a block of the same size when `interim` is 1.
int block_limit(int total, int interim):
	own WBuffer[byte]* out = buffer_new[byte]()
	if (interim != 0):
		push_phrase(out, 1)
		push_block(out, total)
		push_phrase(out, 5)
	push_phrase(out, 0)
	push_block(out, total)
	push_phrase(out, 5)
	return error_of(buffer_view[byte](out))


void push_chunked_head(refmut WBuffer[byte]* out):
	push_phrase(out, 0)
	push_phrase(out, 4)
	push_phrase(out, 5)


# A chunked response whose chunk-size line has `length` bytes.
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


# A chunked response with one trailer line of `length` bytes.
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


# A chunked response whose trailer block counts `total` bytes.
int trailer_block_limit(int total):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_chunked_head(out)
	buffer_push[byte](out, cast(byte, '0'))
	push_phrase(out, 5)
	push_block(out, total)
	push_phrase(out, 5)
	return error_of(buffer_view[byte](out))


# A response after `rounds` interim responses.
int interim_limit(int rounds):
	own WBuffer[byte]* out = buffer_new[byte]()
	for i in range(rounds):
		push_phrase(out, 1)
		push_phrase(out, 5)
	push_phrase(out, 22)
	return error_of(buffer_view[byte](out))


# The error of a reader that was fed the head of a response announcing
# a body of `length` bytes and nothing more, -1 while it waits for the
# body.
int announced(int length, int chunked, int max_body):
	own WBuffer[byte]* out = buffer_new[byte]()
	if (chunked != 0):
		push_chunked_head(out)
		push_number(out, length, 16)
		push_phrase(out, 5)
	else:
		push_phrase(out, 0)
		push_phrase(out, 3)
		push_number(out, length, 10)
		push_phrase(out, 5)
		push_phrase(out, 5)
	own http_response_reader* reader = http_response_reader_new(0, max_body)
	if (http_response_reader_feed(reader, buffer_view[byte](out)) == response_reader_pending()): return 0 - 1
	own http_parsed_response* response = http_response_reader_take(reader)
	ref WByteString* body = response.body
	if (byte_string_length(body) != 0): return 1
	return response.error


int payload_next(int x):
	x = (x * 1103515245 + 12345) & 0x7fffffff
	return x


# Appends `size` bytes of a reproducible payload.
void push_payload(refmut WBuffer[byte]* out, int size, int seed):
	int x = seed
	for i in range(size):
		x = payload_next(x)
		buffer_push[byte](out, cast(byte, (x >> 16) & 255))


# A response with a Content-Length body of `size` payload bytes.
void push_length_response(refmut WBuffer[byte]* out, int size, int seed):
	push_phrase(out, 0)
	push_phrase(out, 3)
	push_number(out, size, 10)
	push_phrase(out, 5)
	push_phrase(out, 5)
	push_payload(out, size, seed)


# The same body in chunks of 1 to `largest` bytes.
void push_chunked_response(refmut WBuffer[byte]* out, int size, int seed, int largest):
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


# The same body running to the end of the connection.
void push_close_response(refmut WBuffer[byte]* out, int size, int seed):
	push_phrase(out, 0)
	push_phrase(out, 5)
	push_payload(out, size, seed)


void push_response(refmut WBuffer[byte]* out, int kind, int size, int seed):
	if (kind == 0): push_length_response(out, size, seed)
	else if (kind == 1): push_chunked_response(out, size, seed, 5000)
	else: push_close_response(out, size, seed)


# 1 when the bytes are that payload.
int is_payload_bytes(ref byte[] view, int size, int seed):
	if (view.length != size): return 0
	int x = seed
	for i in range(size):
		x = payload_next(x)
		if ((view[i] & 255) != ((x >> 16) & 255)): return 0
	return 1


# 1 when the response is complete and its body is that payload.
int is_payload(ref http_parsed_response* response, int size, int seed):
	if ((response.state != response_reader_ready()) || (response.error != 0)): return 0
	ref WByteString* body = response.body
	return is_payload_bytes(byte_string_view(body), size, seed)


# The error of a response of `kind` with a body of `size` bytes read
# under a cap of `max_body`, at once and fed 100 bytes at a time; 1
# when the two disagree, 2 when an error other than the cap's came
# with a body.
int capped(int kind, int size, int max_body):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_response(out, kind, size, 77)
	ref byte[] data = buffer_view[byte](out)
	own WByteString* text = byte_string_new()
	int error = response_text_of(text, data, 0, max_body)
	own WByteString* fed = byte_string_new()
	response_text_fed(fed, data, 100, 0, max_body)
	if (same_bytes(byte_string_view(fed), byte_string_view(text)) == 0): return 1
	return error


# The limits, each at its last accepted value and one past it. A line
# may have http_scan_max_line() bytes before its line feed, the
# carriage return counted.
int limits():
	int too_large = response_headers_too_large_error()
	int bad = response_bad_response_error()
	if (line_limit(8191, 0) != 0): return 50001
	if (line_limit(8192, 0) != too_large): return 50002
	if (line_limit(8192, 1) != 0): return 50003
	if (line_limit(8193, 1) != too_large): return 50004
	if (header_limit(8191, 0, 0) != 0): return 50005
	if (header_limit(8192, 0, 0) != too_large): return 50006
	if (header_limit(8192, 1, 0) != 0): return 50007
	if (header_limit(8193, 1, 0) != too_large): return 50008
	if (header_limit(8191, 0, 1) != 0): return 50009
	if (header_limit(8192, 0, 1) != too_large): return 50010
	if (count_limit(100, 0) != 0): return 50011
	if (count_limit(101, 0) != too_large): return 50012
	if (count_limit(100, 1) != 0): return 50013
	if (count_limit(101, 1) != too_large): return 50014
	if (block_limit(65536, 0) != 0): return 50015
	if (block_limit(65537, 0) != too_large): return 50016
	if (block_limit(65536, 1) != 0): return 50017
	if (block_limit(65537, 1) != too_large): return 50018
	if (chunk_line_limit(8191) != 0): return 50019
	if (chunk_line_limit(8192) != response_bad_chunk_error()): return 50020
	if (trailer_line_limit(8191) != 0): return 50021
	if (trailer_line_limit(8192) != too_large): return 50022
	if (trailer_block_limit(65536) != 0): return 50023
	if (trailer_block_limit(65537) != too_large): return 50024
	if (interim_limit(response_max_interim()) != 0): return 50025
	if (interim_limit(response_max_interim() + 1) != bad): return 50026
	# A length or a chunk size at the cap is waited for; one over it
	# fails when its line arrives, before any byte of the body.
	if (announced(http_scan_max_length(), 0, roomy()) != 0 - 1): return 50027
	if (announced(http_scan_max_length() + 1, 0, roomy()) != bad): return 50028
	if (announced(http_scan_max_chunk(), 1, roomy()) != 0 - 1): return 50029
	if (announced(http_scan_max_chunk() + 1, 1, roomy()) != response_bad_chunk_error()): return 50030
	# The caller's cap on the body: a Content-Length over it fails when
	# the header block ends; chunks and a body to the end of the
	# connection fail at the bytes that pass it.
	int over = response_body_too_large_error()
	if (announced(5000, 0, 5000) != 0 - 1): return 50031
	if (announced(5001, 0, 5000) != over): return 50032
	if (announced(5001, 1, 5000) != 0 - 1): return 50033
	for kind in range(3):
		if (capped(kind, 5000, 5000) != 0): return 50040 + kind
		if (capped(kind, 5001, 5000) != over): return 50050 + kind
		if (capped(kind, 0, 0) != 0): return 50060 + kind
		if (capped(kind, 1, 0) != over): return 50070 + kind
	return 0


# Bodies around the sizes of a read buffer and far beyond, by
# Content-Length, in chunks and to the end of the connection, read at
# once and through a reader fed 1000 bytes at a time.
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
		for kind in range(3):
			own WBuffer[byte]* out = buffer_new[byte]()
			push_response(out, kind, size, 1000 + round)
			ref byte[] data = buffer_view[byte](out)
			own http_parsed_response* response = http_parse_response(data, 0, roomy())
			if (is_payload(response, size, 1000 + round) == 0): return 60000 + round * 10 + kind
			if (response.consumed != data.length): return 61000 + round * 10 + kind
			if (response.framing != kind + 1): return 62000 + round * 10 + kind
			own http_response_reader* reader = http_response_reader_new(0, roomy())
			int at = 0
			int state = response_reader_pending()
			while (at < data.length):
				int next = at + 1000
				if (next > data.length): next = data.length
				state = http_response_reader_feed(reader, data[at:next])
				# Only the end of the connection ends a body that
				# runs to it.
				if ((state != response_reader_pending()) && ((next < data.length) || (kind == 2))): return 63000 + round * 10 + kind
				at = next
			if (kind == 2): state = http_response_reader_end(reader)
			if (state != response_reader_ready()): return 64000 + round * 10 + kind
			own http_parsed_response* fed = http_response_reader_take(reader)
			if (is_payload(fed, size, 1000 + round) == 0): return 65000 + round * 10 + kind
			if (fed.consumed != data.length): return 66000 + round * 10 + kind
	return 0


# Thirty responses on one connection, bodies of 0 to 3000 bytes
# alternately by length and chunked, every fifth the answer to a HEAD
# (a Content-Length and no body), fed 333 bytes at a time: each comes
# out in order when the reader is moved on, and `consumed` is where it
# ended in the stream.
int sequence():
	own WBuffer[byte]* out = buffer_new[byte]()
	own WBuffer[int]* ends = buffer_new[int]()
	for which in range(30):
		int size = (which * 61) % 3001
		if (which % 5 == 4):
			push_phrase(out, 0)
			push_phrase(out, 3)
			push_number(out, size, 10)
			push_phrase(out, 5)
			push_phrase(out, 5)
		else if (which % 2 == 0): push_length_response(out, size, which)
		else: push_chunked_response(out, size, which, 700)
		buffer_push[int](ends, buffer_length[byte](out))
	ref byte[] data = buffer_view[byte](out)
	own http_response_reader* reader = http_response_reader_new(0, roomy())
	int taken = 0
	int at = 0
	while (at < data.length):
		int next = at + 333
		if (next > data.length): next = data.length
		http_response_reader_feed(reader, data[at:next])
		at = next
		while (http_response_reader_state(reader) == response_reader_ready()):
			if (taken >= 30): return 70000
			own http_parsed_response* response = http_response_reader_take(reader)
			int size = (taken * 61) % 3001
			if (taken % 5 == 4):
				ref WByteString* body = response.body
				if ((response.framing != response_body_none()) || (byte_string_length(body) != 0)): return 71000 + taken
			else if (is_payload(response, size, taken) == 0): return 72000 + taken
			if (response.consumed != buffer_get[int](ends, taken)): return 73000 + taken
			if (response.keep_alive != 1): return 74000 + taken
			taken = taken + 1
			if (taken == 30): break
			int head_next = 0
			if (taken % 5 == 4): head_next = 1
			http_response_reader_next(reader, head_next)
	if (taken != 30): return 75000 + taken
	if (http_response_reader_end(reader) != response_reader_ready()): return 76000
	http_response_reader_next(reader, 0)
	if (http_response_reader_state(reader) != response_reader_closed()): return 76001
	return 0


# A body taken out of the reader as it arrives: the pieces are the
# body, nothing is handed out twice, and the bytes handed out still
# count against the cap.
int draining():
	for kind in range(3):
		own WBuffer[byte]* out = buffer_new[byte]()
		push_response(out, kind, 20000, 9)
		ref byte[] data = buffer_view[byte](out)
		for capped in range(2):
			int max_body = 20000 - capped
			own http_response_reader* reader = http_response_reader_new(0, max_body)
			own WByteString* all = byte_string_new()
			int at = 0
			while (at < data.length):
				int next = at + 777
				if (next > data.length): next = data.length
				http_response_reader_feed(reader, data[at:next])
				own WByteString* piece = http_response_reader_drain(reader)
				byte_string_append(all, byte_string_view(piece))
				own WByteString* none = http_response_reader_drain(reader)
				if (byte_string_length(none) != 0): return 80000 + kind
				at = next
			int state = http_response_reader_end(reader)
			own http_parsed_response* response = http_response_reader_take(reader)
			ref WByteString* left = response.body
			if (byte_string_length(left) != 0): return 80010 + kind
			if (capped == 0):
				if ((state != response_reader_ready()) || (is_payload_bytes(byte_string_view(all), 20000, 9) == 0)): return 80020 + kind
			else:
				if ((state != response_reader_failed()) || (response.error != response_body_too_large_error())): return 80030 + kind
				if (byte_string_length(all) >= 20000): return 80040 + kind
	return 0


# The reader's states: what it has while a response is incomplete,
# bytes fed behind a complete response wait for the next one, a failure
# stays, and what the end of the input means depends on where it
# comes.
int protocol():
	own WBuffer[byte]* first = input_bytes(0)
	ref byte[] data = buffer_view[byte](first)
	own WByteString* expected = byte_string_new()
	response_text_of(expected, data, 0, roomy())
	own http_response_reader* reader = http_response_reader_new(0, roomy())
	if (http_response_reader_state(reader) != response_reader_pending()): return 90001
	own http_parsed_response* nothing = http_response_reader_take(reader)
	if ((nothing.state != response_reader_pending()) || (nothing.status != 0) || (http_parsed_header_lines(nothing) != 0)): return 90002
	if (http_response_reader_feed(reader, data[0:10]) != response_reader_pending()): return 90003
	own http_parsed_response* partial = http_response_reader_take(reader)
	if ((partial.state != response_reader_pending()) || (partial.consumed != 10) || (partial.status != 0)): return 90004
	# The head and six bytes of the body: the status, the fields and
	# those bytes can be looked at while the rest is awaited.
	if (http_response_reader_feed(reader, data[10:71]) != response_reader_pending()): return 90005
	own http_parsed_response* midway = http_response_reader_take(reader)
	ref WByteString* some = midway.body
	if ((midway.status != 200) || (http_parsed_header_lines(midway) != 2) || (byte_string_length(some) != 6)): return 90006
	if (midway.framing != response_body_length()): return 90007
	# The rest, and a second response behind it before the first is
	# looked at.
	if (http_response_reader_feed(reader, data[71:]) != response_reader_ready()): return 90008
	if (http_response_reader_feed(reader, data) != response_reader_ready()): return 90009
	own WByteString* text = byte_string_new()
	own http_parsed_response* one = http_response_reader_take(reader)
	response_text_append(text, one)
	if (same_bytes(byte_string_view(text), byte_string_view(expected)) == 0): return 90010
	own http_parsed_response* same = http_response_reader_take(reader)
	if ((same.state != response_reader_ready()) || (same.consumed != data.length)): return 90011
	http_response_reader_next(reader, 0)
	if (http_response_reader_state(reader) != response_reader_ready()): return 90012
	own http_parsed_response* two = http_response_reader_take(reader)
	own WByteString* again = byte_string_new()
	response_text_append(again, two)
	if (same_bytes(byte_string_view(again), byte_string_view(expected)) == 0): return 90013
	if (two.consumed != 2 * data.length): return 90014
	# Nothing follows: the end is the end of the connection.
	http_response_reader_next(reader, 0)
	if (http_response_reader_state(reader) != response_reader_pending()): return 90015
	if (http_response_reader_end(reader) != response_reader_closed()): return 90016
	if (http_response_reader_feed(reader, data) != response_reader_closed()): return 90017
	# The input ends inside a body: the bytes before the end are kept.
	own http_response_reader* cut = http_response_reader_new(0, roomy())
	if (http_response_reader_feed(cut, data[0:71]) != response_reader_pending()): return 90018
	if (http_response_reader_end(cut) != response_reader_failed()): return 90019
	own http_parsed_response* failed = http_response_reader_take(cut)
	ref WByteString* kept = failed.body
	if ((failed.error != response_truncated_body_error()) || (failed.status != 200) || (byte_string_length(kept) != 6)): return 90020
	# Moving on does nothing unless a response is complete.
	http_response_reader_next(cut, 0)
	if (http_response_reader_state(cut) != response_reader_failed()): return 90021
	# A failure stays: more bytes change nothing.
	own WBuffer[byte]* bad = input_bytes(http_response_corpus_valid())
	own http_response_reader* broken = http_response_reader_new(0, roomy())
	if (http_response_reader_feed(broken, buffer_view[byte](bad)) != response_reader_failed()): return 90022
	if (http_response_reader_feed(broken, data) != response_reader_failed()): return 90023
	own http_parsed_response* once = http_response_reader_take(broken)
	own http_parsed_response* more = http_response_reader_take(broken)
	if ((once.error != response_bad_response_error()) || (more.error != once.error) || (more.state != response_reader_failed())): return 90024
	# A line that outgrows the reader's first 256 bytes of line
	# storage, a byte at a time.
	own WBuffer[byte]* long = buffer_new[byte]()
	push_phrase(long, 0)
	push_phrase(long, 8)
	push_fill(long, 5000, 'v')
	push_phrase(long, 5)
	push_empty_body(long, 0)
	ref byte[] wide = buffer_view[byte](long)
	own http_response_reader* slow = http_response_reader_new(0, roomy())
	for i in range(wide.length):
		int state = http_response_reader_feed(slow, wide[i : i + 1])
		if ((i + 1 < wide.length) && (state != response_reader_pending())): return 90025
	own http_parsed_response* grown = http_response_reader_take(slow)
	if ((grown.state != response_reader_ready()) || (http_parsed_header_lines(grown) != 2)): return 90026
	own WByteString* value = http_parsed_header_value(grown, 0)
	if (byte_string_length(value) != 5000): return 90027
	return 0


own WBuffer[byte]* phrase_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	push_phrase(out, which)
	return out


own http_parsed_response* parsed_input(int which, int head_request):
	own WBuffer[byte]* input = input_bytes(which)
	return http_parse_response(buffer_view[byte](input), head_request, roomy())


# The parts of a response by name, and what its status and Location
# mean to a client that follows redirects.
int accessors():
	own http_parsed_response* response = parsed_input(0, 0)
	if ((response.state != response_reader_ready()) || (response.status != 200) || (response.http_minor != 1)): return 100001
	if ((response.framing != response_body_length()) || (response.keep_alive != 1)): return 100002
	if (http_parsed_header_lines(response) != 2): return 100003
	own WBuffer[byte]* type = phrase_bytes(15)
	if (http_parsed_header_count(response, buffer_view[byte](type)) != 1): return 100004
	if (is_phrase_owned(http_parsed_header(response, buffer_view[byte](type)), 16) == 0): return 100005
	if (http_parsed_header_is(response, 0, buffer_view[byte](type)) != 1): return 100006
	if (is_phrase_owned(http_parsed_header_name(response, 0), 18) == 0): return 100007
	if (is_phrase_owned(http_parsed_header_value(response, 0), 16) == 0): return 100008
	own WBuffer[byte]* absent = phrase_bytes(17)
	if (http_parsed_header_count(response, buffer_view[byte](absent)) != 0): return 100009
	own WByteString* none = http_parsed_header(response, buffer_view[byte](absent))
	if (byte_string_length(none) != 0): return 100010
	ref WByteString* body = response.body
	if (is_phrase(byte_string_view(body), 19) == 0): return 100011
	if ((http_parsed_has_location(response) != 0) || (http_parsed_redirect(response, 0, 5) != response_redirect_deliver())): return 100012
	# The same bytes as the answer to a HEAD: no body, and the
	# connection is where the header block ended.
	own http_parsed_response* head = parsed_input(0, 1)
	ref WByteString* head_body = head.body
	if ((head.state != response_reader_ready()) || (head.framing != response_body_none()) || (byte_string_length(head_body) != 0)): return 100013
	if (head.consumed != 65): return 100014
	# A field on four lines.
	own http_parsed_response* repeated = parsed_input(47, 0)
	own WBuffer[byte]* vary = phrase_bytes(9)
	if (http_parsed_header_count(repeated, buffer_view[byte](vary)) != 4): return 100015
	if (is_phrase_owned(http_parsed_header(repeated, buffer_view[byte](vary)), 10) == 0): return 100016
	# Set-Cookie lines stay apart.
	own http_parsed_response* cookies = parsed_input(48, 0)
	if (http_parsed_set_cookie_count(cookies) != 3): return 100017
	if (is_phrase_owned(http_parsed_set_cookie(cookies, 0), 13) == 0): return 100018
	if (is_phrase_owned(http_parsed_set_cookie(cookies, 1), 14) == 0): return 100019
	own WByteString* third = http_parsed_set_cookie(cookies, 2)
	own WByteString* fourth = http_parsed_set_cookie(cookies, 3)
	if ((byte_string_length(third) != 0) || (byte_string_length(fourth) != 0)): return 100020
	if (http_parsed_set_cookie_count(response) != 0): return 100021
	# Redirects: 302 with a Location is followed until the allowance
	# is used up, and delivered when the caller follows none.
	own http_parsed_response* found = parsed_input(36, 0)
	if ((found.status != 302) || (http_parsed_has_location(found) != 1)): return 100022
	if (is_phrase_owned(http_parsed_location(found), 11) == 0): return 100023
	if (http_parsed_redirect(found, 0, 5) != response_redirect_follow()): return 100024
	if (http_parsed_redirect(found, 4, 5) != response_redirect_follow()): return 100025
	if (http_parsed_redirect(found, 5, 5) != response_redirect_refuse()): return 100026
	if (http_parsed_redirect(found, 0, 0) != response_redirect_deliver()): return 100027
	if (http_parsed_redirect_to_get(found) != 0): return 100028
	own http_parsed_response* other = parsed_input(38, 0)
	if ((other.status != 303) || (http_parsed_redirect_to_get(other) != 1) || (http_parsed_redirect(other, 0, 1) != response_redirect_follow())): return 100029
	own http_parsed_response* bare = parsed_input(41, 0)
	if ((bare.status != 302) || (http_parsed_has_location(bare) != 0) || (http_parsed_redirect(bare, 0, 5) != response_redirect_deliver())): return 100030
	own WByteString* nowhere = http_parsed_location(bare)
	if (byte_string_length(nowhere) != 0): return 100031
	own http_parsed_response* twice = parsed_input(42, 0)
	if (is_phrase_owned(http_parsed_location(twice), 12) == 0): return 100032
	own http_parsed_response* choices = parsed_input(44, 0)
	if ((choices.status != 300) || (http_parsed_has_location(choices) != 1) || (http_parsed_redirect(choices, 0, 5) != response_redirect_deliver())): return 100033
	# 204 has no body whatever it announces; a body to the end of the
	# connection ends the connection.
	own http_parsed_response* empty = parsed_input(16, 0)
	ref WByteString* no_body = empty.body
	if ((empty.status != 204) || (empty.framing != response_body_none()) || (byte_string_length(no_body) != 0) || (empty.keep_alive != 1)): return 100034
	own http_parsed_response* to_end = parsed_input(3, 0)
	if ((to_end.framing != response_body_close()) || (to_end.keep_alive != 0)): return 100035
	own http_parsed_response* closed = parsed_input(67, 0)
	if ((closed.state != response_reader_closed()) || (closed.error != 0) || (closed.status != 0)): return 100036
	# A failed head keeps the lines read before the bad one and no
	# status.
	own http_parsed_response* failed = parsed_input(http_response_corpus_valid(), 0)
	if ((failed.state != response_reader_failed()) || (failed.status != 0) || (failed.error != response_bad_response_error())): return 100037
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
	result = sequence()
	if (result): return result
	result = draining()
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
