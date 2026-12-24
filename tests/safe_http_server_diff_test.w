# wbuild: x64
# wbuild: timeout=900000
# wbuild: deps=tests/safe_http_request_tool.w
# The checked HTTP/1.1 request reader against the unchecked one (issue
# #933, unit A4f). libs/standard/web/http_server.w's
# server_read_request and libs/standard/web/http_server_checked.w run
# the same reader (http_server_scan.w over http_scan.w), one
# instantiated with char* and one with checked slices; what feeds it
# bytes and what stores the request exist twice. This program is
# compiled in default mode and holds both: the legacy side is ordinary
# unchecked code reading a ConnectionContext, the checked_* functions
# use checked types and are therefore checked without --safe, and the
# bridge_* functions between them pass one scalar at a time.
#
# The connection is not a socket: its bytes come from a scripted
# transport (lib/transport.w) that hands them over all at once, one at
# a time or in pieces of 1 to 23 bytes, and can fail with a timeout or
# an I/O error at a chosen byte.
#
# Each input below is a byte stream a client might send. It is read
#   - by server_read_request, the bytes arriving at once,
#   - by server_read_request, a byte at a time (inputs up to 3000
#     bytes) and in pieces,
#   - by http_parse_request, request after request,
#   - by an http_request_reader fed a byte at a time (inputs up to 3000
#     bytes) and in steps of 2 to 62 bytes,
# and every reading must give the same canonical text
# (tests/safe_http_request_text.w): the same requests with the same
# method, target, path, query, version, header fields and body, the
# same error code for the one that fails, and the same number of bytes
# used. A checked reader that trapped where the unchecked one reports
# an error would end this program, so reaching the summary line is the
# check that no input traps. The unchecked reader is also run twice
# with a transport that fails at a byte of the input, once with a
# timeout and once with an I/O error, and must report
# server_error_timeout and server_error_bad_request.
#
# The inputs:
#   - every input of tests/safe_http_corpus.w, also against its entry;
#   - every prefix of every corpus input;
#   - every single-bit flip of every corpus input;
#   - every byte of every corpus input replaced by NUL, line feed,
#     carriage return, space, colon, DEL, 0x80 and 0xFF;
#   - every byte of every corpus input removed, and doubled;
#   - protocol tokens (line endings, header names, sizes, versions)
#     inserted at random places, one and several per input;
#   - Content-Length values and chunk sizes that are zero, small, at
#     and past each cap, past 32 and 64 bits, signed, spaced, hex,
#     empty or cut by a NUL byte, in front of bodies that are short,
#     exact and long;
#   - lines of 8190 to 8194 bytes and longer in each place a line can
#     be, header blocks of 98 to 150 lines and of 65530 to 70000 bytes,
#     and trailer blocks likewise, with both line endings;
#   - random pairs of corpus inputs joined, which puts every kind of
#     broken request after a good one;
#   - random sequences of the tokens;
#   - bodies of up to 300000 bytes by Content-Length and in chunks, and
#     fifty requests back to back.
#
# Run as `safe_http_server_diff_test text < stream > text` or
# `safe_http_server_diff_test count < stream` it is the unchecked half
# of a speed comparison instead: tests/safe_http_request_tool.w is the
# same two filters compiled under --safe
# (docs/projects/safe_mode_adoption.md has the numbers). One test
# compiles that tool and pipes a stream through both.
import lib.lib
import lib.assert
import lib.process
import lib.stream
import lib.io
import lib.transport
import lib.safe_vector
import lib.safe_buffer
import structures.string
import libs.standard.web.connection
import libs.standard.web.http_client
import libs.standard.web.http_scan
import libs.standard.web.http_server_scan
import libs.standard.web.http_server
import libs.standard.web.http_server_checked
import tests.safe_http_request_text
import tests.safe_http_corpus


# What the bridge carries: the input the unchecked side set up, the
# unchecked reader's text of it, and counts of what did not match.
char* diff_input
int diff_input_length
string_builder* diff_text
int diff_mismatches
int diff_compared
int diff_readings


int diff_random_state

int diff_random():
	# xorshift32 on the low 31 bits.
	int x = diff_random_state
	x = x ^ (x << 13)
	x = x & 0x7fffffff
	x = x ^ (x >> 17)
	x = x ^ (x << 5)
	x = x & 0x7fffffff
	if (x == 0): x = 88172645
	diff_random_state = x
	return x


int bridge_input_byte(int index):
	int value = 0
	unsafe:
		value = diff_input[index] & 255
	return value


# One byte of a checked reader's text, compared on arrival with the
# unchecked reader's.
void bridge_text_byte(int index, int value):
	unsafe:
		if (index >= diff_text.length || (diff_text.data[index] & 255) != value): diff_mismatches = diff_mismatches + 1


void bridge_text_length(int length):
	unsafe:
		if (length != diff_text.length): diff_mismatches = diff_mismatches + 1
		diff_readings = diff_readings + 1


void checked_report(ref byte[] text):
	for i in range(text.length): bridge_text_byte(i, text[i] & 255)
	bridge_text_length(text.length)


# Reads the input at once and through a reader, and reports each text.
void checked_compare(int input_length, int bytewise):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(input_length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	ref byte[] data = buffer_view[byte](input)
	own WByteString* text = byte_string_new()
	request_text_of(text, data)
	checked_report(byte_string_view(text))
	if (bytewise != 0):
		byte_string_clear(text)
		request_text_fed(text, data, 1)
		checked_report(byte_string_view(text))
	byte_string_clear(text)
	request_text_fed(text, data, 2 + input_length % 61)
	checked_report(byte_string_view(text))


# The scripted transport: the bytes of the input, handed over as `mode`
# says (0 as many as asked for, 1 one at a time, 2 in pieces of 1 to
# 23), then the end; or, from byte fail_at on, the status fail_status.
struct diff_source:
	char* data
	int length
	int at
	int mode
	int seed
	int fail_at
	int fail_status
	int failed


int diff_source_read(void* context, char* buf, int len, int timeout_ms, io_result* r):
	diff_source* m = cast(diff_source*, context)
	if ((m.fail_at >= 0) && (m.at >= m.fail_at)):
		m.failed = 1
		return io_result_set(r, 0, m.fail_status, 0)
	int left = m.length - m.at
	if (left <= 0): return io_result_set(r, 0, IO_EOF, 0)
	int n = left
	if (m.mode == 1): n = 1
	else if (m.mode == 2):
		m.seed = (m.seed * 1103515245 + 12345) & 0x7fffffff
		n = 1 + (m.seed >> 8) % 23
	if (n > left): n = left
	if (n > len): n = len
	if ((m.fail_at >= 0) && (m.at + n > m.fail_at)): n = m.fail_at - m.at
	for i in range(n): buf[i] = m.data[m.at + i]
	m.at = m.at + n
	return io_result_set(r, n, IO_OK, 0)


int diff_source_write(void* context, char* buf, int len, int timeout_ms, io_result* r):
	return io_result_set(r, len, IO_OK, 0)


int diff_source_close(void* context, io_result* r):
	return io_result_set(r, 0, IO_OK, 0)


void diff_text_number(string_builder* out, int value):
	char* digits = itoa(value)
	string_append(out, digits)
	free(digits)
	string_append_char(out, '|')


void diff_text_bytes(string_builder* out, char* bytes, int length):
	if (bytes == 0):
		string_append(out, c"-|")
		return
	diff_text_number(out, length)
	string_append_bytes(out, bytes, length)
	string_append_char(out, '|')


void diff_text_string(string_builder* out, char* text):
	if (text == 0): diff_text_bytes(out, 0, 0)
	else: diff_text_bytes(out, text, strlen(text))


# What the last diff_legacy_text saw: the last request's error, how
# many requests, whether the transport reported its scripted failure.
int diff_last_error
int diff_last_requests
int diff_transport_failed


# The canonical text of the input as server_read_request reads it:
# tests/safe_http_request_text.w's format, written from ServerRequest.
void diff_legacy_text(string_builder* out, int mode, int fail_at, int fail_status):
	diff_source* m = new diff_source()
	m.data = diff_input
	m.length = diff_input_length
	m.at = 0
	m.mode = mode
	m.seed = 12345 + diff_input_length * 7919
	m.fail_at = fail_at
	m.fail_status = fail_status
	m.failed = 0
	ConnectionContext* c = connection_context_new(0 - 1, 1000, 0)
	c.checked_transport = transport_new(cast(void*, m), diff_source_read, diff_source_write, diff_source_close, c"script")
	diff_last_error = 0
	diff_last_requests = 0
	int rounds = 0
	while (rounds < 64):
		ServerRequest* req = server_read_request(c)
		wstream* r = c.reader
		int consumed = m.at - (r.limit - r.position)
		if (req == 0):
			string_append_char(out, 'C')
			diff_text_number(out, consumed)
			rounds = 64
		else:
			diff_last_requests = diff_last_requests + 1
			diff_last_error = req.error
			string_append_char(out, 'R')
			diff_text_number(out, req.error)
			diff_text_string(out, req.method)
			diff_text_string(out, req.target)
			diff_text_string(out, req.path)
			diff_text_string(out, req.query)
			diff_text_number(out, req.http_minor)
			list[char*] keys = req.headers.keys()
			for i in range(keys.length):
				int j = i
				while ((j > 0) && (strcmp(keys[j], keys[j - 1]) < 0)):
					char* moved = keys[j]
					keys[j] = keys[j - 1]
					keys[j - 1] = moved
					j = j - 1
			diff_text_number(out, keys.length)
			for char* key in keys:
				diff_text_string(out, key)
				diff_text_string(out, req.headers[key])
			list_free[char*](keys)
			diff_text_bytes(out, req.body, req.body_len)
			if (req.error == 0): diff_text_number(out, c.keep_alive)
			diff_text_number(out, consumed)
			if (req.error != 0): rounds = 64
			server_request_free(req)
		rounds = rounds + 1
	diff_transport_failed = m.failed
	connection_context_destroy(c)


void diff_set_input(char* data, int length):
	diff_input = data
	diff_input_length = length


int hex_digit_char(int digit):
	if (digit < 10): return '0' + digit
	return 'a' + digit - 10


void diff_dump(char* what):
	print(c"safe_http_server_diff: ")
	println(what)
	print(c"input of ")
	print(itoa(diff_input_length))
	println(c" bytes:")
	int shown = diff_input_length
	if (shown > 400): shown = 400
	string_builder* escaped = string_new()
	for i in range(shown):
		int b = diff_input[i] & 255
		if ((b >= 32) && (b < 127) && (b != 92)): string_append_char(escaped, b)
		else:
			string_append(escaped, c"\\x")
			string_append_char(escaped, hex_digit_char(b >> 4))
			string_append_char(escaped, hex_digit_char(b & 15))
	println(escaped.data)
	string_free(escaped)
	println(c"unchecked text:")
	int text_shown = diff_text.length
	if (text_shown > 600): text_shown = 600
	write(1, diff_text.data, text_shown)
	println(c"")


void diff_expect_same(string_builder* other, char* what):
	int same = other.length == diff_text.length
	if (same != 0):
		for i in range(other.length):
			if (other.data[i] != diff_text.data[i]): same = 0
	if (same == 0):
		diff_dump(what)
		assert1(0)
	diff_readings = diff_readings + 1


# Reads the input every way and requires one text. Returns the last
# request's error.
int diff_compare():
	string_clear(diff_text)
	diff_legacy_text(diff_text, 0, 0 - 1, 0)
	int error = diff_last_error
	int requests = diff_last_requests
	int bytewise = diff_input_length <= 3000
	string_builder* other = string_new()
	if (bytewise != 0):
		diff_legacy_text(other, 1, 0 - 1, 0)
		diff_expect_same(other, c"the unchecked reader differs when the bytes arrive one at a time")
		string_clear(other)
	diff_legacy_text(other, 2, 0 - 1, 0)
	diff_expect_same(other, c"the unchecked reader differs when the bytes arrive in pieces")
	# A transport that fails at some byte: a timeout is
	# server_error_timeout, anything else a malformed request, and a
	# failure the reader never reaches changes nothing.
	int digest = 0
	for i in range(diff_text.length): digest = (digest * 31 + (diff_text.data[i] & 255)) & 0xffffff
	int at = digest % (diff_input_length + 1)
	string_clear(other)
	diff_legacy_text(other, 2, at, IO_TIMED_OUT)
	if (diff_transport_failed != 0):
		if (diff_last_error != server_error_timeout):
			diff_dump(c"a transport timeout was not reported as server_error_timeout")
			assert1(0)
	else: diff_expect_same(other, c"a timeout that was never reached changed the result")
	string_clear(other)
	diff_legacy_text(other, 0, at, IO_IO_ERROR)
	if (diff_transport_failed != 0):
		if (diff_last_error != server_error_bad_request):
			diff_dump(c"a transport error was not reported as server_error_bad_request")
			assert1(0)
	else: diff_expect_same(other, c"an I/O error that was never reached changed the result")
	string_free(other)
	diff_mismatches = 0
	checked_compare(diff_input_length, bytewise)
	if (diff_mismatches != 0):
		diff_dump(c"a checked reader differs from the unchecked one")
		assert1(0)
	diff_compared = diff_compared + 1
	diff_last_error = error
	diff_last_requests = requests
	return error


int diff_compare_bytes_error(string_builder* bytes):
	diff_set_input(bytes.data, bytes.length)
	return diff_compare()


void diff_compare_bytes(string_builder* bytes):
	diff_set_input(bytes.data, bytes.length)
	diff_compare()


int diff_corpus_size(int which):
	int size = 0
	while (http_corpus_byte(which, size) >= 0): size = size + 1
	return size


# Corpus input `which` in a fresh buffer with `extra` spare bytes.
char* diff_base
int diff_base_length

void diff_load(int which, int extra):
	diff_base_length = diff_corpus_size(which)
	diff_base = cast(char*, malloc(diff_base_length + extra + 1))
	for i in range(diff_base_length): diff_base[i] = http_corpus_byte(which, i)
	diff_set_input(diff_base, diff_base_length)


void diff_unload():
	free(diff_base)
	diff_base = 0
	diff_set_input(0, 0)


void test_error_codes_and_limits_are_http_server_w_s():
	assert_equal(server_error_bad_request, request_bad_request_error())
	assert_equal(server_error_headers_too_large, request_headers_too_large_error())
	assert_equal(server_error_body_too_large, request_body_too_large_error())
	assert_equal(server_error_bad_chunk, request_bad_chunk_error())
	assert_equal(server_error_not_implemented, request_not_implemented_error())
	assert_equal(connection_max_line_bytes, http_scan_max_line())
	assert_equal(http_max_header_line, http_scan_max_line())
	assert_equal(http_max_header_bytes, http_scan_max_head_bytes())
	assert_equal(http_max_header_count, http_scan_max_head_lines())
	assert_equal(http_max_chunk_size, http_scan_max_chunk())
	assert_equal(http_max_body_bytes, http_scan_max_length())


void test_corpus_inputs_agree_and_match_their_entries():
	for which in range(http_corpus_count()):
		diff_load(which, 0)
		int error = diff_compare()
		assert_equal(http_corpus_error(which), error)
		assert_equal(which < http_corpus_valid(), error == 0)
		assert_equal(http_corpus_requests(which), diff_last_requests)
		assert_equal(http_corpus_length(which), diff_text.length)
		int digest = 0
		for i in range(diff_text.length): digest = (digest * 31 + (diff_text.data[i] & 255)) & 0xffffff
		assert_equal(http_corpus_digest(which), digest)
		diff_unload()


void test_every_prefix_agrees():
	for which in range(http_corpus_count()):
		diff_load(which, 0)
		int length = diff_base_length
		int full = http_corpus_requests(which)
		for cut in range(length):
			diff_set_input(diff_base, cut)
			int error = diff_compare()
			# A cut stream gives no more requests than the whole one.
			assert1(diff_last_requests <= full)
			if (which < http_corpus_valid()): assert1((error == 0) || (error == server_error_bad_request) || (error == server_error_bad_chunk))
		diff_unload()


void test_bit_flips_agree():
	for which in range(http_corpus_count()):
		diff_load(which, 0)
		for bit in range(diff_base_length * 8):
			int at = bit / 8
			int mask = 1 << (bit % 8)
			diff_base[at] = diff_base[at] ^ mask
			diff_compare()
			diff_base[at] = diff_base[at] ^ mask
		diff_unload()


int diff_hostile_byte(int which):
	if (which == 0): return 0
	if (which == 1): return 10
	if (which == 2): return 13
	if (which == 3): return 32
	if (which == 4): return ':'
	if (which == 5): return 127
	if (which == 6): return 128
	return 255


void test_replaced_bytes_agree():
	for which in range(http_corpus_count()):
		diff_load(which, 0)
		for at in range(diff_base_length):
			int original = diff_base[at] & 255
			for value in range(8):
				int hostile = diff_hostile_byte(value)
				if (hostile != original):
					diff_base[at] = hostile
					diff_compare()
			diff_base[at] = original
		diff_unload()


void test_removed_and_doubled_bytes_agree():
	for which in range(http_corpus_count()):
		diff_load(which, 0)
		int length = diff_base_length
		char* work = cast(char*, malloc(length + 2))
		for at in range(length):
			for i in range(at): work[i] = diff_base[i]
			for i in range(length - at - 1): work[at + i] = diff_base[at + 1 + i]
			diff_set_input(work, length - 1)
			diff_compare()
			work[at] = diff_base[at]
			for i in range(length - at): work[at + 1 + i] = diff_base[at + i]
			diff_set_input(work, length + 1)
			diff_compare()
		free(work)
		diff_unload()


# The tokens the fuzzing dictionary tools/fuzz/dicts/http.dict has and
# a few more. '@' stands for a NUL byte.
int diff_token_count():
	return 42


char* diff_token(int which):
	if (which == 0): return c"\x0d\x0a"
	if (which == 1): return c"\x0d\x0a\x0d\x0a"
	if (which == 2): return c"\x0a"
	if (which == 3): return c"\x0d"
	if (which == 4): return c" "
	if (which == 5): return c"\x09"
	if (which == 6): return c":"
	if (which == 7): return c";"
	if (which == 8): return c","
	if (which == 9): return c"@"
	if (which == 10): return c"\x7f"
	if (which == 11): return c"\x80"
	if (which == 12): return c"\xff"
	if (which == 13): return c"0"
	if (which == 14): return c"1"
	if (which == 15): return c"9"
	if (which == 16): return c"f"
	if (which == 17): return c"F"
	if (which == 18): return c"HTTP/1.1"
	if (which == 19): return c"HTTP/1.0"
	if (which == 20): return c" HTTP/1.1\x0d\x0a"
	if (which == 21): return c"GET "
	if (which == 22): return c"POST "
	if (which == 23): return c"Host: h\x0d\x0a"
	if (which == 24): return c"Content-Length: "
	if (which == 25): return c"Content-Length: 5\x0d\x0a"
	if (which == 26): return c"Transfer-Encoding: chunked\x0d\x0a"
	if (which == 27): return c"Transfer-Encoding: "
	if (which == 28): return c"Connection: close\x0d\x0a"
	if (which == 29): return c"Connection: keep-alive\x0d\x0a"
	if (which == 30): return c"chunked"
	if (which == 31): return c"0\x0d\x0a\x0d\x0a"
	if (which == 32): return c"ffffffff\x0d\x0a"
	if (which == 33): return c"7fffffff"
	if (which == 34): return c"-1"
	if (which == 35): return c"?"
	if (which == 36): return c"/"
	if (which == 37): return c"1073741824"
	if (which == 38): return c"1073741825"
	if (which == 39): return c"800000"
	if (which == 40): return c"800001"
	return c"GET / HTTP/1.1\x0d\x0aHost: h\x0d\x0a\x0d\x0a"


# Appends text with each '@' as a NUL byte.
void diff_append(string_builder* out, char* text):
	int i = 0
	while (text[i] != 0):
		if (text[i] == '@'): string_append_char(out, 0)
		else: string_append_char(out, text[i])
		i = i + 1


void diff_append_fill(string_builder* out, int count, int c):
	for i in range(count): string_append_char(out, c)


char* hex_from_int(int value):
	char* out = cast(char*, malloc(12))
	char* reversed = cast(char*, malloc(12))
	int count = 0
	if (value == 0):
		reversed[0] = '0'
		count = 1
	while (value > 0):
		reversed[count] = hex_digit_char(value % 16)
		count = count + 1
		value = value / 16
	for i in range(count): out[i] = reversed[count - 1 - i]
	out[count] = 0
	free(reversed)
	return out


void diff_append_number(string_builder* out, int value, int base):
	char* digits = itoa(value)
	if (base == 16):
		free(digits)
		digits = hex_from_int(value)
	string_append(out, digits)
	free(digits)


# The line ending: carriage return and line feed, or the line feed
# alone.
void diff_append_end(string_builder* out, int bare):
	if (bare == 0): string_append_char(out, 13)
	string_append_char(out, 10)


void diff_append_line(string_builder* out, char* text, int bare):
	diff_append(out, text)
	diff_append_end(out, bare)


# Tokens at random places in the first 500 bytes of each corpus input:
# sixty variants with one token, twenty with two to four.
void test_inserted_tokens_agree():
	diff_random_state = 20261223
	for which in range(http_corpus_count()):
		diff_load(which, 0)
		char* base = diff_base
		int length = diff_base_length
		for round in range(80):
			string_builder* work = string_new()
			string_append_bytes(work, base, length)
			int tokens = 1
			if (round >= 60): tokens = 2 + diff_random() % 3
			for t in range(tokens):
				int span = work.length
				if (span > 500): span = 500
				int at = diff_random() % (span + 1)
				string_builder* next = string_new()
				string_append_bytes(next, work.data, at)
				diff_append(next, diff_token(diff_random() % diff_token_count()))
				string_append_bytes(next, work.data + at, work.length - at)
				string_free(work)
				work = next
			diff_compare_bytes(work)
			string_free(work)
		diff_set_input(base, length)
		diff_unload()


int diff_length_count():
	return 30


# Content-Length values. '@' stands for a NUL byte.
char* diff_length_text(int which):
	if (which == 0): return c"0"
	if (which == 1): return c"1"
	if (which == 2): return c"4"
	if (which == 3): return c"5"
	if (which == 4): return c"6"
	if (which == 5): return c"00000000000000000005"
	if (which == 6): return c"107374182"
	if (which == 7): return c"1073741823"
	if (which == 8): return c"1073741824"
	if (which == 9): return c"1073741825"
	if (which == 10): return c"1073741830"
	if (which == 11): return c"2147483647"
	if (which == 12): return c"2147483648"
	if (which == 13): return c"4294967295"
	if (which == 14): return c"4294967296"
	if (which == 15): return c"4294967301"
	if (which == 16): return c"9223372036854775807"
	if (which == 17): return c"18446744073709551621"
	if (which == 18): return c"99999999999999999999999999"
	if (which == 19): return c"5 "
	if (which == 20): return c" 5"
	if (which == 21): return c"5,5"
	if (which == 22): return c"5;5"
	if (which == 23): return c"0x5"
	if (which == 24): return c"5e0"
	if (which == 25): return c"-5"
	if (which == 26): return c"+5"
	if (which == 27): return c"5@"
	if (which == 28): return c"@5"
	return c""


int diff_size_count():
	return 31


# Chunk sizes. '@' stands for a NUL byte.
char* diff_size_text(int which):
	if (which == 0): return c"0"
	if (which == 1): return c"1"
	if (which == 2): return c"5"
	if (which == 3): return c"05"
	if (which == 4): return c"00000000000000000000000005"
	if (which == 5): return c"a"
	if (which == 6): return c"A"
	if (which == 7): return c"g"
	if (which == 8): return c"7fffff"
	if (which == 9): return c"800000"
	if (which == 10): return c"800001"
	if (which == 11): return c"7fffffff"
	if (which == 12): return c"80000000"
	if (which == 13): return c"ffffffff"
	if (which == 14): return c"100000000"
	if (which == 15): return c"100000005"
	if (which == 16): return c"ffffffffffffffff"
	if (which == 17): return c"10000000000000005"
	if (which == 18): return c"5;x"
	if (which == 19): return c"5 ;x"
	if (which == 20): return c"5\x09"
	if (which == 21): return c"5 5"
	if (which == 22): return c"5x"
	if (which == 23): return c"-5"
	if (which == 24): return c"+5"
	if (which == 25): return c" 5"
	if (which == 26): return c""
	if (which == 27): return c";"
	if (which == 28): return c"5@junk"
	if (which == 29): return c"@5"
	return c"0x5"


char* diff_body_text(int which):
	if (which == 0): return c""
	if (which == 1): return c"hell"
	if (which == 2): return c"hello"
	if (which == 3): return c"hello!"
	return c"helloGET / HTTP/1.1\x0d\x0aHost: h\x0d\x0a\x0d\x0a"


char* diff_tail_text(int which):
	if (which == 0): return c""
	if (which == 1): return c"hello"
	if (which == 2): return c"hello\x0d\x0a"
	if (which == 3): return c"hello\x0d\x0a0\x0d\x0a\x0d\x0a"
	if (which == 4): return c"hello\x0a0\x0a\x0a"
	return c"hello\x0d\x0a0\x0d\x0aT: 1\x0d\x0a\x0d\x0aGET / HTTP/1.1\x0d\x0aHost: h\x0d\x0a\x0d\x0a"


# Every length in front of bodies of zero, four, five and six bytes and
# of five bytes and a request, as an HTTP/1.1 and as an HTTP/1.0
# request; every chunk size in front of six continuations.
void test_hostile_lengths_agree():
	for value in range(diff_length_count()):
		for body in range(5):
			string_builder* work = string_new()
			string_append(work, c"POST / HTTP/1.1\x0d\x0aHost: h\x0d\x0aContent-Length: ")
			diff_append(work, diff_length_text(value))
			string_append(work, c"\x0d\x0a\x0d\x0a")
			string_append(work, diff_body_text(body))
			diff_compare_bytes(work)
			string_clear(work)
			string_append(work, c"POST / HTTP/1.0\x0d\x0acontent-length:")
			diff_append(work, diff_length_text(value))
			string_append(work, c"\x0d\x0aConnection: keep-alive\x0d\x0a\x0d\x0a")
			string_append(work, diff_body_text(body))
			diff_compare_bytes(work)
			string_free(work)
	for value in range(diff_size_count()):
		for tail in range(6):
			string_builder* work = string_new()
			string_append(work, c"POST / HTTP/1.1\x0d\x0aHost: h\x0d\x0aTransfer-Encoding: chunked\x0d\x0a\x0d\x0a")
			diff_append(work, diff_size_text(value))
			string_append(work, c"\x0d\x0a")
			string_append(work, diff_tail_text(tail))
			diff_compare_bytes(work)
			string_free(work)
	diff_set_input(0, 0)


# A line of `length` bytes in each place a line can be.
void diff_line_shape(string_builder* work, int shape, int length, int bare):
	if (shape == 0):
		string_append(work, c"GET /")
		diff_append_fill(work, length - 14, 'p')
		diff_append_line(work, c" HTTP/1.1", bare)
		diff_append_line(work, c"Host: h", bare)
		diff_append_end(work, bare)
	else if ((shape == 1) || (shape == 2) || (shape == 6)):
		diff_append_line(work, c"GET / HTTP/1.1", bare)
		diff_append_line(work, c"Host: h", bare)
		if (shape == 1):
			string_append(work, c"X: ")
			diff_append_fill(work, length - 3, 'v')
		else if (shape == 2): diff_append_fill(work, length, 'X')
		else:
			# A NUL byte as the line's last: the value ends there.
			string_append(work, c"X: ")
			diff_append_fill(work, length - 4, 'v')
			string_append_char(work, 0)
		diff_append_end(work, bare)
		diff_append_end(work, bare)
	else if ((shape == 3) || (shape == 4)):
		diff_append_line(work, c"POST / HTTP/1.1", bare)
		diff_append_line(work, c"Host: h", bare)
		diff_append_line(work, c"Transfer-Encoding: chunked", bare)
		diff_append_end(work, bare)
		if (shape == 3):
			string_append(work, c"1;")
			diff_append_fill(work, length - 2, 'e')
			diff_append_end(work, bare)
			diff_append_line(work, c"z", bare)
			diff_append_line(work, c"0", bare)
		else:
			diff_append_line(work, c"0", bare)
			string_append(work, c"T: ")
			diff_append_fill(work, length - 3, 't')
			diff_append_end(work, bare)
		diff_append_end(work, bare)
	else: diff_append_fill(work, length, 'X')


# Lines of 1000 bytes (1002 counted) and a last one sized so that the
# block counts `total` bytes. With bare line feeds the block is as
# many bytes shorter as it has lines, and counts the same.
void diff_append_block(string_builder* work, int total, int bare):
	while (total > 1100):
		string_append(work, c"X: ")
		diff_append_fill(work, 997, 'b')
		diff_append_end(work, bare)
		total = total - 1002
	string_append(work, c"Y: ")
	diff_append_fill(work, total - 5, 'c')
	diff_append_end(work, bare)


void test_limits_agree():
	int expected_errors = 0
	for round in range(7):
		int length = 8190 + round
		if (round == 5): length = 9000
		if (round == 6): length = 20000
		for bare in range(2):
			for shape in range(7):
				string_builder* work = string_new()
				diff_line_shape(work, shape, length, bare)
				int error = diff_compare_bytes_error(work)
				# With its carriage return a line may have 8191 bytes,
				# without it 8192.
				int fits = length + 1 - bare <= http_scan_max_line()
				if ((shape == 0) || (shape == 1) || (shape == 6)):
					if (fits != 0): assert_equal(0, error)
					else: assert_equal(server_error_headers_too_large, error)
				if (shape == 3):
					if (fits != 0): assert_equal(0, error)
					else: assert_equal(server_error_bad_chunk, error)
				if (shape == 4):
					if (fits != 0): assert_equal(0, error)
					else: assert_equal(server_error_headers_too_large, error)
				if (shape == 2):
					# No colon: malformed when it fits.
					if (fits != 0): assert_equal(server_error_bad_request, error)
					else: assert_equal(server_error_headers_too_large, error)
				if (shape == 5):
					# No line ending at all: the stream ends inside the
					# request line unless a byte arrives past the limit.
					if (length <= http_scan_max_line()): assert_equal(server_error_bad_request, error)
					else: assert_equal(server_error_headers_too_large, error)
				if (error != 0): expected_errors = expected_errors + 1
				string_free(work)
	for round in range(5):
		int count = 98 + round
		if (round == 4): count = 150
		for bare in range(2):
			# `count` lines and Host; Host and `count` lines of one name;
			# three times `count` trailer lines, which are not counted.
			string_builder* work = string_new()
			diff_append_line(work, c"GET / HTTP/1.1", bare)
			for i in range(count):
				string_append_char(work, 'H')
				diff_append_number(work, i, 10)
				diff_append_line(work, c": v", bare)
			diff_append_line(work, c"Host: h", bare)
			diff_append_end(work, bare)
			int error = diff_compare_bytes_error(work)
			if (count + 1 <= http_scan_max_head_lines()): assert_equal(0, error)
			else: assert_equal(server_error_headers_too_large, error)
			string_clear(work)
			diff_append_line(work, c"GET / HTTP/1.1", bare)
			diff_append_line(work, c"Host: h", bare)
			for i in range(count): diff_append_line(work, c"A: v", bare)
			diff_append_end(work, bare)
			error = diff_compare_bytes_error(work)
			if (count + 1 <= http_scan_max_head_lines()): assert_equal(0, error)
			else: assert_equal(server_error_headers_too_large, error)
			string_clear(work)
			diff_append_line(work, c"POST / HTTP/1.1", bare)
			diff_append_line(work, c"Host: h", bare)
			diff_append_line(work, c"Transfer-Encoding: chunked", bare)
			diff_append_end(work, bare)
			diff_append_line(work, c"0", bare)
			for i in range(count * 3):
				string_append_char(work, 'T')
				diff_append_number(work, i, 10)
				diff_append_line(work, c": v", bare)
			diff_append_end(work, bare)
			assert_equal(0, diff_compare_bytes_error(work))
			string_free(work)
	for round in range(7):
		int total = 65530
		if (round == 1): total = 65534
		if (round == 2): total = 65535
		if (round == 3): total = 65536
		if (round == 4): total = 65537
		if (round == 5): total = 65538
		if (round == 6): total = 70000
		for bare in range(2):
			string_builder* work = string_new()
			diff_append_line(work, c"GET / HTTP/1.1", bare)
			diff_append_line(work, c"Host: h", bare)
			diff_append_block(work, total - 9, bare)
			diff_append_end(work, bare)
			int error = diff_compare_bytes_error(work)
			if (total <= http_scan_max_head_bytes()): assert_equal(0, error)
			else: assert_equal(server_error_headers_too_large, error)
			string_clear(work)
			diff_append_line(work, c"POST / HTTP/1.1", bare)
			diff_append_line(work, c"Host: h", bare)
			diff_append_line(work, c"Transfer-Encoding: chunked", bare)
			diff_append_end(work, bare)
			diff_append_line(work, c"0", bare)
			diff_append_block(work, total, bare)
			diff_append_end(work, bare)
			error = diff_compare_bytes_error(work)
			if (total <= http_scan_max_head_bytes()): assert_equal(0, error)
			else: assert_equal(server_error_headers_too_large, error)
			string_free(work)
	asserts(c"the limits must be crossed", expected_errors > 40)
	diff_set_input(0, 0)


void test_joined_inputs_agree():
	diff_random_state = 5
	for round in range(1500):
		int first = diff_random() % http_corpus_count()
		int second = diff_random() % http_corpus_count()
		string_builder* work = string_new()
		for i in range(diff_corpus_size(first)): string_append_char(work, http_corpus_byte(first, i))
		for i in range(diff_corpus_size(second)): string_append_char(work, http_corpus_byte(second, i))
		diff_compare_bytes(work)
		string_free(work)
	diff_set_input(0, 0)


void test_token_sequences_agree():
	diff_random_state = 77
	for round in range(3000):
		string_builder* work = string_new()
		int tokens = 1 + diff_random() % 13
		for t in range(tokens): diff_append(work, diff_token(diff_random() % diff_token_count()))
		diff_compare_bytes(work)
		string_free(work)
	diff_set_input(0, 0)


int diff_payload_next(int x):
	x = (x * 1103515245 + 12345) & 0x7fffffff
	return x


# A request with a body of `size` reproducible bytes: by
# Content-Length, or in chunks of 1 to `largest` bytes.
void diff_append_request(string_builder* out, int size, int seed, int largest):
	char* payload = cast(char*, malloc(size + 1))
	int x = seed
	for i in range(size):
		x = diff_payload_next(x)
		payload[i] = (x >> 16) & 255
	string_append(out, c"POST /upload HTTP/1.1\x0d\x0aHost: h\x0d\x0a")
	if (largest == 0):
		string_append(out, c"Content-Length: ")
		diff_append_number(out, size, 10)
		string_append(out, c"\x0d\x0a\x0d\x0a")
		string_append_bytes(out, payload, size)
	else:
		string_append(out, c"Transfer-Encoding: chunked\x0d\x0a\x0d\x0a")
		int at = 0
		while (at < size):
			x = diff_payload_next(x)
			int chunk = 1 + (x >> 8) % largest
			if (chunk > size - at): chunk = size - at
			diff_append_number(out, chunk, 16)
			string_append(out, c"\x0d\x0a")
			string_append_bytes(out, payload + at, chunk)
			string_append(out, c"\x0d\x0a")
			at = at + chunk
		string_append(out, c"0\x0d\x0a\x0d\x0a")
	free(payload)


void test_large_bodies_agree():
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
			string_builder* work = string_new()
			diff_append_request(work, size, 1000 + round, chunked * 5000)
			assert_equal(0, diff_compare_bytes_error(work))
			assert_equal(1, diff_last_requests)
			# The same request cut in its body.
			if (size > 0):
				diff_set_input(work.data, work.length - size / 2 - 1)
				assert1(diff_compare() != 0)
			string_free(work)
	string_builder* stream = string_new()
	for which in range(50): diff_append_request(stream, (which * 61) % 3001, which, (which % 2) * 700)
	assert_equal(0, diff_compare_bytes_error(stream))
	assert_equal(50, diff_last_requests)
	string_free(stream)
	diff_set_input(0, 0)


# The total of a chunked body is capped like a Content-Length. A
# gigabyte of chunks is too much to send here, so the reader's own
# count is set just under the cap before the next chunk size arrives;
# tests/safe_http_server_runtime_fixture.w does the same to the checked
# instantiation.
void test_chunked_total_is_capped():
	char* head = c"POST / HTTP/1.1\x0d\x0aHost: h\x0d\x0aTransfer-Encoding: chunked\x0d\x0a\x0d\x0a"
	char* line = cast(char*, malloc(http_scan_max_line()))
	http_scan_state state
	http_scan_state* s = &state
	request_scan_begin(s)
	s.pos = 0
	int event = http_event_start()
	while ((event == http_event_start()) || (event == http_event_header())): event = request_scan_step(s, head, strlen(head), line, http_scan_max_line())
	assert_equal(http_event_more(), event)
	assert_equal(http_phase_chunk_size(), s.phase)
	char* chunk = c"4\x0d\x0a"
	s.pos = 0
	s.body_total = http_scan_max_length() - 4
	assert_equal(http_event_more(), request_scan_step(s, chunk, 3, line, http_scan_max_line()))
	assert_equal(http_phase_chunk_data(), s.phase)
	s.phase = http_phase_chunk_size()
	s.pos = 0
	s.body_total = http_scan_max_length() - 3
	assert_equal(http_event_error(), request_scan_step(s, chunk, 3, line, http_scan_max_line()))
	assert_equal(server_error_body_too_large, s.error)
	free(line)


# Requests that announce about a gigabyte and send nothing, one after
# another in one process. The reader takes body bytes as they arrive;
# before it was shared with checked code, server_read_request
# allocated what the Content-Length announced first, and the x86 build
# died in malloc on the third of these (the adoption record has the
# details).
void test_announced_gigabytes_cost_nothing():
	for round in range(12):
		string_builder* work = string_new()
		string_append(work, c"POST / HTTP/1.1\x0d\x0aHost: example.com\x0d\x0aContent-Length: ")
		if (round % 3 == 0): string_append(work, c"1033741825")
		if (round % 3 == 1): string_append(work, c"1072741825")
		if (round % 3 == 2): string_append(work, c"1071741825")
		string_append(work, c"\x0d\x0a\x0d\x0a")
		assert_equal(server_error_bad_request, diff_compare_bytes_error(work))
		string_free(work)
	diff_set_input(0, 0)


string_builder* diff_read_file(char* path):
	wstream* in = stream_open_read(path)
	if (in == 0):
		print(c"cannot read ")
		println(path)
	assert1(in != 0)
	string_builder* bytes = string_new()
	stream_read_all(in, bytes)
	stream_close(in)
	return bytes


char* diff_arch():
	if (__word_size__ == 8): return c"x64"
	return c"x86"


char* diff_tool_path():
	if (__word_size__ == 8): return c"bin/safe_http_server_diff_tool64"
	return c"bin/safe_http_server_diff_tool32"


# How many requests the input has and how many body bytes they carry,
# as "50 73500" and a line feed: what both filters print when they only
# count. Sets diff_last_error.
void diff_legacy_count(string_builder* out):
	diff_source* m = new diff_source()
	m.data = diff_input
	m.length = diff_input_length
	m.at = 0
	m.mode = 0
	m.seed = 0
	m.fail_at = 0 - 1
	m.fail_status = 0
	m.failed = 0
	ConnectionContext* c = connection_context_new(0 - 1, 1000, 0)
	c.checked_transport = transport_new(cast(void*, m), diff_source_read, diff_source_write, diff_source_close, c"script")
	diff_last_error = 0
	int requests = 0
	int bytes = 0
	int reading = 1
	while (reading != 0):
		ServerRequest* req = server_read_request(c)
		if (req == 0): reading = 0
		else:
			diff_last_error = req.error
			if (req.error != 0): reading = 0
			else:
				requests = requests + 1
				bytes = bytes + req.body_len
			server_request_free(req)
	connection_context_destroy(c)
	diff_append_number(out, requests, 10)
	string_append_char(out, ' ')
	diff_append_number(out, bytes, 10)
	string_append_char(out, 10)


# Pipes `stream` through the checked tool and requires its exit status
# and, on standard output, the unchecked reader's text, or its count
# when `counting`.
void diff_run_tool(string_builder* stream, int status, int counting):
	char* source = strjoin(diff_tool_path(), c".in")
	wstream* out = stream_open_write(source)
	assert1(out != 0)
	stream_write(out, stream.data, stream.length)
	stream_close(out)
	char* output_path = strjoin(diff_tool_path(), c".out")
	string_builder* command = string_new()
	string_append(command, diff_tool_path())
	if (counting != 0): string_append(command, c" count")
	string_append(command, c" < ")
	string_append(command, source)
	string_append(command, c" > ")
	string_append(command, output_path)
	char** running = strv_new(3)
	strv_set(running, 0, c"/bin/sh")
	strv_set(running, 1, c"-c")
	strv_set(running, 2, command.data)
	process_result* ran = process_run(running[0], running, 0, 0, 120000)
	assert1(ran != 0)
	if (ran.status != status): print(ran.stderr_text)
	assert_equal(status, ran.status)
	process_result_free(ran)
	free(cast(void*, running))
	string_free(command)
	diff_set_input(stream.data, stream.length)
	string_clear(diff_text)
	if (counting != 0): diff_legacy_count(diff_text)
	else: diff_legacy_text(diff_text, 0, 0 - 1, 0)
	string_builder* written = diff_read_file(output_path)
	assert_equal(diff_text.length, written.length)
	for i in range(written.length):
		if (diff_text.data[i] != written.data[i]): assert1(0)
	string_free(written)
	diff_set_input(0, 0)
	unlink(output_path)
	unlink(source)
	free(output_path)
	free(source)


# tests/safe_http_request_tool.w is this reader with no unsafe: block
# anywhere. Compile it under --safe and pipe through it fifty requests
# with bodies, then the same stream with a malformed request at its
# end.
void test_checked_tool_reads_a_stream():
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, diff_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_http_request_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, diff_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))
	string_builder* stream = string_new()
	for which in range(50): diff_append_request(stream, (which * 61) % 3001, which, (which % 2) * 700)
	diff_run_tool(stream, 0, 0)
	diff_run_tool(stream, 0, 1)
	string_append(stream, c"GET / HTTP/1.1\x0d\x0aHost: h\x0d\x0aTransfer-Encoding: gzip\x0d\x0a\x0d\x0a")
	diff_run_tool(stream, server_error_not_implemented - 100, 0)
	diff_run_tool(stream, server_error_not_implemented - 100, 1)
	string_free(stream)
	unlink(diff_tool_path())


# The unchecked filters: standard input is what a client sent, standard
# output the canonical text of its requests or, when `counting`, their
# count; the exit status is the last error minus 100.
int diff_filter(int counting):
	wstream* in = stdin_reader()
	string_builder* file = string_new()
	stream_read_all(in, file)
	diff_set_input(file.data, file.length)
	string_builder* text = string_new()
	if (counting != 0): diff_legacy_count(text)
	else: diff_legacy_text(text, 0, 0 - 1, 0)
	int written = 0
	while (written < text.length):
		int count = write(1, text.data + written, text.length - written)
		if (count <= 0): return 9
		written = written + count
	if (diff_last_error != 0): return diff_last_error - 100
	return 0


int main(int argc, char** argv):
	if ((argc > 1) && (strcmp(argv[1], c"text") == 0)): return diff_filter(0)
	if ((argc > 1) && (strcmp(argv[1], c"count") == 0)): return diff_filter(1)
	diff_text = string_new()
	test_error_codes_and_limits_are_http_server_w_s()
	# First, while the heap is small: this one starts processes.
	test_checked_tool_reads_a_stream()
	test_chunked_total_is_capped()
	test_corpus_inputs_agree_and_match_their_entries()
	test_announced_gigabytes_cost_nothing()
	test_every_prefix_agrees()
	test_bit_flips_agree()
	test_replaced_bytes_agree()
	test_removed_and_doubled_bytes_agree()
	test_inserted_tokens_agree()
	test_hostile_lengths_agree()
	test_limits_agree()
	test_joined_inputs_agree()
	test_token_sequences_agree()
	test_large_bodies_agree()
	string_free(diff_text)
	asserts(c"the corpus must exercise the comparison", diff_compared > 150000)
	print(c"safe_http_server_diff: ")
	print(itoa(diff_compared))
	print(c" inputs, ")
	print(itoa(diff_readings))
	println(c" readings agree")
	return 0
