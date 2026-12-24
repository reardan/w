# wbuild: x64
# wbuild: timeout=900000
# wbuild: deps=tests/safe_http_response_tool.w
# The checked HTTP/1.1 response reader against the unchecked one (issue
# #933, unit A4g). libs/standard/web/http_client.w's http_read_head,
# http_stream_set_framing, http_stream_read and http_stream_collect and
# libs/standard/web/http_client_checked.w run the same reader
# (http_client_scan.w over http_scan.w), one instantiated with char*
# and one with checked slices; what feeds it bytes and what stores the
# response exist twice. This program is compiled in default mode and
# holds both: the legacy side is ordinary unchecked code reading a
# ConnectionContext, the checked_* functions use checked types and are
# therefore checked without --safe, and the bridge_* functions between
# them pass one scalar at a time.
#
# The connection is not a socket: its bytes come from a scripted
# transport (lib/transport.w) that hands them over all at once, one at
# a time or in pieces of 1 to 23 bytes, and can fail with a timeout or
# an I/O error at a chosen byte.
#
# Each input below is a byte stream a server might send in answer to
# one request. It is read
#   - by http_client.w as the answer to a GET, the bytes arriving at
#     once, a byte at a time (inputs up to 3000 bytes) and in pieces,
#     the body taken 8192 bytes at a time and 1 to 7 at a time,
#   - by http_client.w as the answer to a HEAD,
#   - by http_client.w's http_stream_collect under a cap on the body
#     that the input picks (from none of its body to one byte more
#     than all of it), the bytes arriving at once and in pieces,
#   - by http_parse_response for each of the three,
#   - by an http_response_reader for each of the three, fed a byte at a
#     time (inputs up to 3000 bytes) and in steps; under the cap its
#     body is drained after every step,
# and the readings of one kind must give the same canonical text
# (tests/safe_http_response_text.w): the same error code, status,
# version, framing, keep-alive flag, header fields, Set-Cookie fields
# and body. Where the unchecked reader was given a byte at a time, the
# number of bytes it took from the transport must be the checked
# readers' `consumed`. What the two make of a redirect (whether there
# is a Location, what to do with the response when none and when five
# redirects were followed before it, whether the next request becomes
# a GET, and the Location's bytes) is compared as a second text. A
# checked reader that trapped where the unchecked one reports an error
# would end this program, so reaching the summary line is the check
# that no input traps. The unchecked reader is also run twice with a
# transport that fails at a byte of the input, once with a timeout and
# once with an I/O error, and must report http_error_timeout and
# http_error_recv (or, when the failure comes before any byte, a
# connection that gave nothing).
#
# The inputs:
#   - every input of tests/safe_http_response_corpus.w, also against
#     its entry;
#   - every prefix of every corpus input;
#   - every single-bit flip of every corpus input;
#   - every byte of every corpus input replaced by NUL, line feed,
#     carriage return, space, colon, DEL, 0x80 and 0xFF;
#   - every byte of every corpus input removed, and doubled;
#   - protocol tokens (line endings, status lines, header lines, sizes)
#     inserted at random places, one and several per input;
#   - every status from 000 to 999 in three responses;
#   - every combination of five statuses, two versions, nine
#     Transfer-Encoding values, six Content-Length values, five
#     Connection values and two bodies;
#   - Content-Length values and chunk sizes that are zero, small, at
#     and past each cap, past 32 and 64 bits, signed, spaced, hex,
#     empty or cut by a NUL byte, in front of bodies that are short,
#     exact and long;
#   - lines of 8190 to 8194 bytes and longer in each place a line can
#     be, header blocks of 98 to 150 lines and of 65530 to 70000 bytes,
#     in the response and in an interim response before it, trailer
#     blocks likewise, with both line endings, and up to seven interim
#     responses;
#   - random pairs of corpus inputs joined;
#   - random sequences of the tokens;
#   - bodies of up to 300000 bytes by Content-Length, in chunks and to
#     the end of the connection, whole and cut, and each under caps
#     below, at and above its size.
#
# Run as `safe_http_client_diff_test text < stream > text` or
# `safe_http_client_diff_test count < stream` it is the unchecked half
# of a speed comparison instead: tests/safe_http_response_tool.w is the
# same two filters compiled under --safe
# (docs/projects/safe_mode_adoption.md has the numbers). One test
# compiles that tool and pipes streams through both.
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
import libs.standard.web.http_scan
import libs.standard.web.http_client_scan
import libs.standard.web.http_client
import libs.standard.web.http_client_checked
import tests.safe_http_response_text
import tests.safe_http_response_corpus


# What the bridge carries: the input the unchecked side set up, the
# unchecked reader's texts of it (as the answer to a GET, to a HEAD,
# under the cap, and what it makes of a redirect), the one a checked
# reader is being compared with, how many bytes the unchecked reader
# took as the answer to a GET and to a HEAD (-1 when it was not given
# them one at a time), and counts of what did not match.
char* diff_input
int diff_input_length
string_builder* diff_text
string_builder* diff_head_text
string_builder* diff_capped_text
string_builder* diff_redirect_text
string_builder* diff_expected
int diff_taken
int diff_head_taken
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


# Which unchecked text the next checked text is compared with: 0 the
# answer to a GET, 1 to a HEAD, 2 under the cap, 3 the redirect.
void bridge_expect(int which):
	unsafe:
		diff_expected = diff_text
		if (which == 1): diff_expected = diff_head_text
		if (which == 2): diff_expected = diff_capped_text
		if (which == 3): diff_expected = diff_redirect_text


# One byte of a checked reader's text, compared on arrival with the
# unchecked reader's.
void bridge_text_byte(int index, int value):
	unsafe:
		if (index >= diff_expected.length || (diff_expected.data[index] & 255) != value): diff_mismatches = diff_mismatches + 1


void bridge_text_length(int length):
	unsafe:
		if (length != diff_expected.length): diff_mismatches = diff_mismatches + 1
		diff_readings = diff_readings + 1


# How many bytes a checked reader used, for the answer to a GET (0) or
# to a HEAD (1).
void bridge_consumed(int which, int consumed):
	unsafe:
		int taken = diff_taken
		if (which == 1): taken = diff_head_taken
		if ((taken >= 0) && (taken != consumed)): diff_mismatches = diff_mismatches + 1


void bridge_same(int one, int other):
	unsafe:
		if (one != other): diff_mismatches = diff_mismatches + 1


void checked_report(ref byte[] text):
	for i in range(text.length): bridge_text_byte(i, text[i] & 255)
	bridge_text_length(text.length)


# What a client makes of the response as a redirect.
void checked_redirect(refmut WByteString* out, ref http_parsed_response* response):
	if (response.state == response_reader_closed()): return
	response_text_number(out, http_parsed_has_location(response))
	response_text_number(out, http_parsed_redirect(response, 0, 5))
	response_text_number(out, http_parsed_redirect(response, 5, 5))
	response_text_number(out, http_parsed_redirect(response, 0, 0))
	response_text_number(out, http_parsed_redirect_to_get(response))
	response_text_owned(out, http_parsed_location(response))


# The same response with `body` for its body.
own http_parsed_response* checked_with_body(ref http_parsed_response* taken, own WByteString* body):
	ref WByteString* names = taken.text
	return new http_parsed_response(taken.state, taken.error, taken.status, taken.http_minor, taken.framing, taken.keep_alive, taken.consumed, byte_string_from(byte_string_view(names)), http_response_marks_copy(taken.marks), body)


void checked_gather(refmut WByteString* gathered, own WByteString* part):
	byte_string_append(gathered, byte_string_view(part))


# Reads the input through a reader fed `step` bytes at a time, reports
# its text, and requires the error and the count of bytes used that
# reading at once gave. With `draining` the body is taken out of the
# reader after every step and put together here.
void checked_fed(ref byte[] data, int step, int head_request, int limit, int draining, int error, int consumed):
	own http_response_reader* reader = http_response_reader_new(head_request, limit)
	own WByteString* gathered = byte_string_new()
	int at = 0
	int state = response_reader_pending()
	while ((at < data.length) && (state == response_reader_pending())):
		int next = at + step
		if (next > data.length): next = data.length
		state = http_response_reader_feed(reader, data[at:next])
		at = next
		if (draining != 0): checked_gather(gathered, http_response_reader_drain(reader))
	if (state == response_reader_pending()): http_response_reader_end(reader)
	own http_parsed_response* taken = http_response_reader_take(reader)
	own WByteString* text = byte_string_new()
	if (draining != 0):
		ref WByteString* rest = taken.body
		byte_string_append(gathered, byte_string_view(rest))
		own http_parsed_response* whole = checked_with_body(taken, gathered)
		response_text_append(text, whole)
	else: response_text_append(text, taken)
	checked_report(byte_string_view(text))
	bridge_same(error, taken.error)
	# A reading that the cap ended stopped at the bytes that passed it,
	# and those depend on how the bytes arrived.
	if (error != response_body_too_large_error()): bridge_same(consumed, taken.consumed)


# Reads the input at once and through readers, as one kind of answer,
# and reports each text.
void checked_reading(ref byte[] data, int which, int head_request, int limit, int bytewise, int step):
	bridge_expect(which)
	own http_parsed_response* response = http_parse_response(data, head_request, limit)
	own WByteString* text = byte_string_new()
	response_text_append(text, response)
	checked_report(byte_string_view(text))
	if (which != 2): bridge_consumed(which, response.consumed)
	if (which == 0):
		byte_string_clear(text)
		checked_redirect(text, response)
		bridge_expect(3)
		checked_report(byte_string_view(text))
		bridge_expect(which)
	int draining = 0
	if (which == 2): draining = 1
	if (bytewise != 0): checked_fed(data, 1, head_request, limit, draining, response.error, response.consumed)
	checked_fed(data, step, head_request, limit, draining, response.error, response.consumed)


void checked_compare(int input_length, int bytewise, int limit):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(input_length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	ref byte[] data = buffer_view[byte](input)
	checked_reading(data, 0, 0, http_scan_max_length(), bytewise, 2 + input_length % 61)
	checked_reading(data, 1, 1, http_scan_max_length(), bytewise, 3 + input_length % 17)
	checked_reading(data, 2, 0, limit, 0, 1 + input_length % 29)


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


# How many bytes the transport handed over and whether it reported its
# scripted failure. Kept here because the transport's context does not
# outlive the connection, which a reading may close before it ends.
int diff_delivered
int diff_transport_failed

int diff_source_read(void* context, char* buf, int len, int timeout_ms, io_result* r):
	diff_source* m = cast(diff_source*, context)
	if ((m.fail_at >= 0) && (m.at >= m.fail_at)):
		diff_transport_failed = 1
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
	diff_delivered = m.at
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
	diff_text_number(out, length)
	string_append_bytes(out, bytes, length)
	string_append_char(out, '|')


void diff_text_string(string_builder* out, char* text):
	diff_text_bytes(out, text, strlen(text))


void diff_set_input(char* data, int length):
	diff_input = data
	diff_input_length = length


int hex_digit_char(int digit):
	if (digit < 10): return '0' + digit
	return 'a' + digit - 10


void diff_dump(char* what):
	print(c"safe_http_client_diff: ")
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


# What the last diff_legacy_text saw: the response's error, its status
# (0 when the header block never ended), how many body bytes it kept,
# and whether the connection gave nothing at all.
int diff_last_error
int diff_last_status
int diff_last_body
int diff_last_closed


# The connection the unchecked reader is given: a client connection of
# http_client.w's with the scripted transport for its socket.
http_stream* diff_open(int mode, int fail_at, int fail_status):
	diff_source* m = new diff_source()
	m.data = diff_input
	m.length = diff_input_length
	m.at = 0
	m.mode = mode
	m.seed = 12345 + diff_input_length * 7919
	m.fail_at = fail_at
	m.fail_status = fail_status
	diff_delivered = 0
	diff_transport_failed = 0
	http_stream* s = http_stream_new()
	ConnectionContext* c = http_conn_new(0 - 1, 1000)
	c.checked_transport = transport_new(cast(void*, m), diff_source_read, diff_source_write, diff_source_close, c"script")
	s.conn = c
	return s


# Reads the head as http_open does for one exchange: the status line
# and header block, then the framing, and a response that has no body
# is complete at once. Returns -1 when the connection gave nothing, 0
# when the head failed, 1 when the body can be read.
int diff_read_head(http_stream* s, int head_request):
	int head = http_read_head(s.conn, s.resp, s.scan)
	if (head < 0): return head
	if (head == 0):
		s.error = s.resp.error
		return 0
	char* method = c"GET"
	if (head_request != 0): method = c"HEAD"
	if (http_stream_set_framing(s, method) == 0): return 0
	# The keep-alive flag the reader computed is what
	# http_response_keep_alive says of the stored header fields, less
	# the body that only the end of the connection delimits.
	int kept = http_response_keep_alive(s.resp, s.scan.minor)
	if (s.body_mode == http_body_close): kept = 0
	if (kept != s.scan.keep_alive):
		diff_dump(c"the reader's keep-alive flag is not http_response_keep_alive's")
		assert1(0)
	if (s.scan.phase == http_phase_done()):
		s.body_complete = 1
		http_stream_release_conn(s)
	return 1


# The canonical text of the input as http_client.w reads it:
# tests/safe_http_response_text.w's format, written from http_response.
# The body is read `cap` bytes at a time, or, when limit is not
# negative, by http_stream_collect under that limit. With `redirect`
# the redirect text is written too.
void diff_legacy_text(string_builder* out, int mode, int head_request, int fail_at, int fail_status, int cap, int limit, string_builder* redirect):
	http_stream* s = diff_open(mode, fail_at, fail_status)
	diff_last_error = 0
	diff_last_status = 0
	diff_last_body = 0
	diff_last_closed = 0
	int head = diff_read_head(s, head_request)
	if (head < 0):
		string_append_char(out, 'C')
		diff_last_closed = 1
		http_stream_close(s)
		return
	http_response* resp = s.resp
	int minor = s.scan.minor
	int framing = 0
	int reuse = 0
	if (head != 0):
		framing = s.body_mode
		reuse = s.scan.keep_alive
	string_builder* body = string_new()
	if (limit >= 0):
		resp = http_stream_collect(s, limit)
		string_append_bytes(body, resp.body, resp.body_len)
		s = 0
	else if (head != 0):
		char* scratch = cast(char*, malloc(cap))
		int more = 1
		while (more != 0):
			int got = http_stream_read(s, scratch, cap)
			if (got <= 0): more = 0
			else: string_append_bytes(body, scratch, got)
		free(scratch)
		if (s.error != resp.error):
			diff_dump(c"the stream's error is not the response's")
			assert1(0)
	string_append_char(out, 'P')
	diff_text_number(out, resp.error)
	diff_text_number(out, resp.status)
	if (resp.status != 0): diff_text_number(out, minor)
	diff_text_number(out, framing)
	diff_text_number(out, reuse)
	list[char*] keys = resp.headers.keys()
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
		diff_text_string(out, resp.headers[key])
	list_free[char*](keys)
	int cookies = http_response_set_cookie_count(resp)
	diff_text_number(out, cookies)
	for i in range(cookies): diff_text_string(out, http_response_set_cookie(resp, i))
	if (resp.error != http_error_body_too_large): diff_text_bytes(out, body.data, body.length)
	if (redirect != 0):
		char* location = http_response_header(resp, c"location")
		int has_location = 0
		if (location != 0): has_location = 1
		else: location = c""
		diff_text_number(redirect, has_location)
		diff_text_number(redirect, response_redirect_decision(resp.status, has_location, 0, 5))
		diff_text_number(redirect, response_redirect_decision(resp.status, has_location, 5, 5))
		diff_text_number(redirect, response_redirect_decision(resp.status, has_location, 0, 0))
		diff_text_number(redirect, response_redirect_to_get(resp.status))
		diff_text_string(redirect, location)
	diff_last_error = resp.error
	diff_last_status = resp.status
	diff_last_body = body.length
	string_free(body)
	if (s != 0): http_stream_close(s)
	else: http_response_free(resp)


int diff_same(string_builder* one, string_builder* other):
	if (one.length != other.length): return 0
	for i in range(one.length):
		if (one.data[i] != other.data[i]): return 0
	return 1


void diff_expect_same(string_builder* other, string_builder* text, char* what):
	if (diff_same(other, text) == 0):
		diff_dump(what)
		println(c"the other text:")
		int shown = other.length
		if (shown > 600): shown = 600
		write(1, other.data, shown)
		println(c"")
		assert1(0)
	diff_readings = diff_readings + 1


int diff_digest(string_builder* text):
	int digest = 0
	for i in range(text.length): digest = (digest * 31 + (text.data[i] & 255)) & 0xffffff
	return digest


# What the last diff_compare saw of the input as the answer to a HEAD
# and under the cap, and the cap; diff_forced_limit sets the cap for
# the next comparisons when it is not negative.
int diff_last_head_error
int diff_last_capped_error
int diff_last_limit
int diff_forced_limit


# Reads the input every way and requires one text of each kind.
# Returns the error of the answer to a GET; diff_last_status,
# diff_last_body and diff_last_closed are that reading's.
int diff_compare():
	int bytewise = diff_input_length <= 3000
	string_clear(diff_text)
	string_clear(diff_head_text)
	string_clear(diff_capped_text)
	string_clear(diff_redirect_text)
	diff_legacy_text(diff_text, 0, 0, 0 - 1, 0, 8192, 0 - 1, diff_redirect_text)
	int error = diff_last_error
	int status = diff_last_status
	int body = diff_last_body
	int closed = diff_last_closed
	int digest = diff_digest(diff_text)
	string_builder* other = string_new()
	diff_taken = 0 - 1
	if (bytewise != 0):
		diff_legacy_text(other, 1, 0, 0 - 1, 0, 8192, 0 - 1, 0)
		diff_expect_same(other, diff_text, c"the unchecked reader differs when the bytes arrive one at a time")
		diff_taken = diff_delivered
		string_clear(other)
	diff_legacy_text(other, 2, 0, 0 - 1, 0, 8192, 0 - 1, 0)
	diff_expect_same(other, diff_text, c"the unchecked reader differs when the bytes arrive in pieces")
	string_clear(other)
	diff_legacy_text(other, 0, 0, 0 - 1, 0, 1 + digest % 7, 0 - 1, 0)
	diff_expect_same(other, diff_text, c"the unchecked reader differs when the body is taken a few bytes at a time")
	# As the answer to a HEAD.
	diff_head_taken = 0 - 1
	if (bytewise != 0):
		diff_legacy_text(diff_head_text, 1, 1, 0 - 1, 0, 8192, 0 - 1, 0)
		diff_head_taken = diff_delivered
	else: diff_legacy_text(diff_head_text, 0, 1, 0 - 1, 0, 8192, 0 - 1, 0)
	diff_last_head_error = diff_last_error
	string_clear(other)
	diff_legacy_text(other, 2, 1, 0 - 1, 0, 8192, 0 - 1, 0)
	diff_expect_same(other, diff_head_text, c"the unchecked reader of an answer to a HEAD differs when the bytes arrive in pieces")
	# Under a cap on the body.
	int limit = (digest >> 3) % (body + 2)
	if (diff_forced_limit >= 0): limit = diff_forced_limit
	diff_last_limit = limit
	diff_legacy_text(diff_capped_text, 0, 0, 0 - 1, 0, 8192, limit, 0)
	diff_last_capped_error = diff_last_error
	string_clear(other)
	diff_legacy_text(other, 2, 0, 0 - 1, 0, 8192, limit, 0)
	diff_expect_same(other, diff_capped_text, c"the unchecked reader under a cap differs when the bytes arrive in pieces")
	# A transport that fails at some byte: a timeout is
	# http_error_timeout and anything else http_error_recv, except that
	# a connection failing before its first byte is one that gave
	# nothing (a kept connection the server closed); a failure the
	# reader never reaches changes nothing.
	int at = digest % (diff_input_length + 1)
	string_clear(other)
	diff_legacy_text(other, 2, 0, at, IO_TIMED_OUT, 8192, 0 - 1, 0)
	if (diff_transport_failed != 0):
		if ((diff_last_error != http_error_timeout) || (diff_last_closed != 0)):
			diff_dump(c"a transport timeout was not reported as http_error_timeout")
			assert1(0)
	else: diff_expect_same(other, diff_text, c"a timeout that was never reached changed the result")
	string_clear(other)
	diff_legacy_text(other, 0, 0, at, IO_IO_ERROR, 8192, 0 - 1, 0)
	if (diff_transport_failed != 0):
		int reported = diff_last_error == http_error_recv
		if (at == 0): reported = diff_last_closed
		if (reported == 0):
			diff_dump(c"a transport error was not reported as http_error_recv")
			assert1(0)
	else: diff_expect_same(other, diff_text, c"an I/O error that was never reached changed the result")
	string_free(other)
	diff_mismatches = 0
	checked_compare(diff_input_length, bytewise, limit)
	if (diff_mismatches != 0):
		diff_dump(c"a checked reader differs from the unchecked one")
		println(c"as the answer to a HEAD:")
		write(1, diff_head_text.data, diff_head_text.length > 600 ? 600 : diff_head_text.length)
		println(c"")
		print(c"under a cap of ")
		print(itoa(limit))
		println(c":")
		write(1, diff_capped_text.data, diff_capped_text.length > 600 ? 600 : diff_capped_text.length)
		println(c"")
		print(c"bytes taken: ")
		print(itoa(diff_taken))
		print(c", as the answer to a HEAD: ")
		println(itoa(diff_head_taken))
		assert1(0)
	diff_compared = diff_compared + 1
	diff_last_error = error
	diff_last_status = status
	diff_last_body = body
	diff_last_closed = closed
	return error


int diff_compare_bytes_error(string_builder* bytes):
	diff_set_input(bytes.data, bytes.length)
	return diff_compare()


void diff_compare_bytes(string_builder* bytes):
	diff_set_input(bytes.data, bytes.length)
	diff_compare()


int diff_corpus_size(int which):
	int size = 0
	while (http_response_corpus_byte(which, size) >= 0): size = size + 1
	return size


# Corpus input `which` in a fresh buffer with `extra` spare bytes.
char* diff_base
int diff_base_length

void diff_load(int which, int extra):
	diff_base_length = diff_corpus_size(which)
	diff_base = cast(char*, malloc(diff_base_length + extra + 1))
	for i in range(diff_base_length): diff_base[i] = http_response_corpus_byte(which, i)
	diff_set_input(diff_base, diff_base_length)


void diff_unload():
	free(diff_base)
	diff_base = 0
	diff_set_input(0, 0)


void test_error_codes_and_limits_are_http_client_w_s():
	assert_equal(http_error_bad_response, response_bad_response_error())
	assert_equal(http_error_headers_too_large, response_headers_too_large_error())
	assert_equal(http_error_body_too_large, response_body_too_large_error())
	assert_equal(http_error_bad_chunk, response_bad_chunk_error())
	assert_equal(http_error_truncated_body, response_truncated_body_error())
	assert_equal(http_error_too_many_redirects, response_too_many_redirects_error())
	assert_equal(http_body_none, response_body_none())
	assert_equal(http_body_length, response_body_length())
	assert_equal(http_body_chunked, response_body_chunked())
	assert_equal(http_body_close, response_body_close())
	assert_equal(connection_max_line_bytes, http_scan_max_line())
	assert_equal(http_max_header_line, http_scan_max_line())
	assert_equal(http_max_header_bytes, http_scan_max_head_bytes())
	assert_equal(http_max_header_count, http_scan_max_head_lines())
	assert_equal(http_max_chunk_size, http_scan_max_chunk())
	assert_equal(http_max_body_bytes, http_scan_max_length())


void test_corpus_inputs_agree_and_match_their_entries():
	for which in range(http_response_corpus_count()):
		diff_load(which, 0)
		int error = diff_compare()
		assert_equal(http_response_corpus_error(which), error)
		assert_equal(which < http_response_corpus_valid(), error == 0)
		assert_equal(http_response_corpus_head_error(which), diff_last_head_error)
		assert_equal(http_response_corpus_status(which), diff_last_status)
		assert_equal(http_response_corpus_consumed(which), diff_taken)
		assert_equal(http_response_corpus_length(which), diff_text.length)
		assert_equal(http_response_corpus_digest(which), diff_digest(diff_text))
		assert_equal(http_response_corpus_head_digest(which), diff_digest(diff_head_text))
		diff_unload()


void test_every_prefix_agrees():
	for which in range(http_response_corpus_count()):
		diff_load(which, 0)
		int length = diff_base_length
		for cut in range(length):
			diff_set_input(diff_base, cut)
			int error = diff_compare()
			# A cut response that was valid ends inside its head, where a
			# chunk should end, or inside its body.
			if (which < http_response_corpus_valid()): assert1((error == 0) || (error == http_error_bad_response) || (error == http_error_bad_chunk) || (error == http_error_truncated_body))
		diff_unload()


void test_bit_flips_agree():
	for which in range(http_response_corpus_count()):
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
	for which in range(http_response_corpus_count()):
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
	for which in range(http_response_corpus_count()):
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


# Tokens of the protocol: those of the fuzzing dictionary
# tools/fuzz/dicts/http.dict that a response can hold, and more. '@'
# stands for a NUL byte.
int diff_token_count():
	return 48


char* diff_token(int which):
	if (which == 0): return c"\x0d\x0a"
	if (which == 1): return c"\x0d\x0a\x0d\x0a"
	if (which == 2): return c"\x0a"
	if (which == 3): return c"\x0d"
	if (which == 4): return c" "
	if (which == 5): return c"\x09"
	if (which == 6): return c":"
	if (which == 7): return c"; "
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
	if (which == 18): return c"HTTP/1.1 "
	if (which == 19): return c"HTTP/1.0 "
	if (which == 20): return c"200 "
	if (which == 21): return c"100 "
	if (which == 22): return c"204 "
	if (which == 23): return c"304 "
	if (which == 24): return c"999 "
	if (which == 25): return c"HTTP/1.1 200 OK\x0d\x0a"
	if (which == 26): return c"HTTP/1.1 100 Continue\x0d\x0a\x0d\x0a"
	if (which == 27): return c"HTTP/1.0 204 No Content\x0d\x0a"
	if (which == 28): return c"HTTP/1.1 302 Found\x0d\x0a"
	if (which == 29): return c"Location: /next\x0d\x0a"
	if (which == 30): return c"Content-Length: "
	if (which == 31): return c"Content-Length: 5\x0d\x0a"
	if (which == 32): return c"Transfer-Encoding: chunked\x0d\x0a"
	if (which == 33): return c"Transfer-Encoding: "
	if (which == 34): return c"Content-Encoding: gzip\x0d\x0a"
	if (which == 35): return c"Connection: close\x0d\x0a"
	if (which == 36): return c"Connection: keep-alive\x0d\x0a"
	if (which == 37): return c"Set-Cookie: a=b\x0d\x0a"
	if (which == 38): return c"chunked"
	if (which == 39): return c"0\x0d\x0a\x0d\x0a"
	if (which == 40): return c"ffffffff\x0d\x0a"
	if (which == 41): return c"7fffffff"
	if (which == 42): return c"-1"
	if (which == 43): return c"1073741824"
	if (which == 44): return c"1073741825"
	if (which == 45): return c"800000"
	if (which == 46): return c"5\x0d\x0ahello\x0d\x0a"
	return c"HTTP/1.1 200 OK\x0d\x0aContent-Length: 2\x0d\x0a\x0d\x0aok"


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
	diff_random_state = 20261224
	for which in range(http_response_corpus_count()):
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


void diff_append_status(string_builder* out, int status):
	string_append_char(out, '0' + status / 100)
	string_append_char(out, '0' + (status / 10) % 10)
	string_append_char(out, '0' + status % 10)


# Every status from 000 to 999: with a Location and a body by
# Content-Length, as an HTTP/1.0 response with a chunked body, and
# with nothing but its status line, each with a second response behind
# it. A status under 100 is malformed; one from 100 to 199 is an
# interim response, and what follows it is read as the response; 204
# and 304 have no body whatever their fields say; 301, 302, 303, 307
# and 308 with a Location are followed and no other is.
void test_every_status_agrees():
	char* second = c"HTTP/1.1 200 OK\x0d\x0aContent-Length: 0\x0d\x0a\x0d\x0a"
	int followed = 0
	for status in range(1000):
		string_builder* work = string_new()
		string_append(work, c"HTTP/1.1 ")
		diff_append_status(work, status)
		string_append(work, c" Reason\x0d\x0aContent-Length: 2\x0d\x0aLocation: /next\x0d\x0a\x0d\x0aok")
		string_append(work, second)
		int error = diff_compare_bytes_error(work)
		if (status < 100): assert_equal(http_error_bad_response, error)
		else if (status < 200): assert_equal(http_error_bad_response, error)
		else:
			assert_equal(0, error)
			assert_equal(status, diff_last_status)
			if ((status == 204) || (status == 304)): assert_equal(0, diff_last_body)
			else: assert_equal(2, diff_last_body)
			# The redirect text begins with whether there is a Location
			# and what to do when no redirect was followed yet.
			assert_equal('1', diff_redirect_text.data[0])
			int follows = diff_redirect_text.data[2] == '0' + response_redirect_follow()
			assert_equal(response_is_redirect(status), follows)
			if (follows != 0): followed = followed + 1
		string_clear(work)
		string_append(work, c"HTTP/1.0 ")
		diff_append_status(work, status)
		string_append(work, c"\x0d\x0aTransfer-Encoding: chunked\x0d\x0a\x0d\x0a2\x0d\x0aok\x0d\x0a0\x0d\x0a\x0d\x0a")
		string_append(work, second)
		diff_compare_bytes(work)
		string_clear(work)
		string_append(work, c"HTTP/1.1 ")
		diff_append_status(work, status)
		string_append(work, c"\x0d\x0a\x0d\x0a")
		string_append(work, second)
		error = diff_compare_bytes_error(work)
		if (status < 100): assert_equal(http_error_bad_response, error)
		else:
			assert_equal(0, error)
			# After an interim response the second one is the response.
			if (status < 200): assert_equal(200, diff_last_status)
			else: assert_equal(status, diff_last_status)
		string_free(work)
	assert_equal(5, followed)
	diff_set_input(0, 0)


char* diff_encoding_lines(int which):
	if (which == 0): return c""
	if (which == 1): return c"Transfer-Encoding: chunked\x0d\x0a"
	if (which == 2): return c"Transfer-Encoding: gzip\x0d\x0a"
	if (which == 3): return c"Transfer-Encoding: chunked, chunked\x0d\x0a"
	if (which == 4): return c"Transfer-Encoding: gzip, chunked\x0d\x0a"
	if (which == 5): return c"transfer-encoding:\x09 CHUNKED \x0d\x0a"
	if (which == 6): return c"Transfer-Encoding: chunked\x0d\x0aTransfer-Encoding: chunked\x0d\x0a"
	if (which == 7): return c"Transfer-Encoding: identity\x0d\x0a"
	return c"Transfer-Encoding:\x0d\x0a"


char* diff_length_lines(int which):
	if (which == 0): return c""
	if (which == 1): return c"Content-Length: 5\x0d\x0a"
	if (which == 2): return c"Content-Length: 5\x0d\x0aContent-Length: 5\x0d\x0a"
	if (which == 3): return c"Content-Length: 5, 5\x0d\x0a"
	if (which == 4): return c"Content-Length: 5\x0d\x0acontent-length: 6\x0d\x0a"
	return c"Content-Length: five\x0d\x0a"


char* diff_connection_lines(int which):
	if (which == 0): return c""
	if (which == 1): return c"Connection: close\x0d\x0a"
	if (which == 2): return c"Connection: keep-alive\x0d\x0a"
	if (which == 3): return c"Connection: Upgrade, Keep-Alive\x0d\x0aConnection: CLOSE\x0d\x0a"
	return c"Connection: x-close, keep-alive-not\x0d\x0a"


int diff_framing_status(int which):
	if (which == 0): return 200
	if (which == 1): return 204
	if (which == 2): return 304
	if (which == 3): return 301
	return 599


# Every combination of the framing fields. Transfer-Encoding decides
# before Content-Length does; only exactly one "chunked" is read, and
# only exactly one length.
void test_framing_combinations_agree():
	int failures = 0
	int complete = 0
	for status in range(5):
		for minor in range(2):
			for encoding in range(9):
				for length in range(6):
					for connection in range(5):
						for body in range(2):
							string_builder* work = string_new()
							string_append(work, c"HTTP/1.")
							string_append_char(work, '0' + minor)
							string_append_char(work, ' ')
							diff_append_status(work, diff_framing_status(status))
							string_append(work, c" X\x0d\x0a")
							string_append(work, diff_encoding_lines(encoding))
							string_append(work, diff_length_lines(length))
							string_append(work, diff_connection_lines(connection))
							string_append(work, c"\x0d\x0a")
							if (body == 0): string_append(work, c"hello")
							else: string_append(work, c"5\x0d\x0ahello\x0d\x0a0\x0d\x0a\x0d\x0a")
							int error = diff_compare_bytes_error(work)
							int bodiless = (status == 1) || (status == 2)
							if (bodiless != 0): assert_equal(0, error)
							else if (encoding != 0):
								# One "chunked", in any case and spacing, on
								# one line.
								if ((encoding != 1) && (encoding != 5)): assert_equal(http_error_bad_response, error)
								else if (body == 1): assert_equal(0, error)
								else: assert1(error != 0)
							else if (length >= 2): assert_equal(http_error_bad_response, error)
							else: assert_equal(0, error)
							if (error != 0): failures = failures + 1
							else: complete = complete + 1
							string_free(work)
	asserts(c"the framing rules must refuse some", failures > 1000)
	asserts(c"the framing rules must accept some", complete > 1000)
	diff_set_input(0, 0)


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
	return c"helloHTTP/1.1 200 OK\x0d\x0aContent-Length: 0\x0d\x0a\x0d\x0a"


char* diff_tail_text(int which):
	if (which == 0): return c""
	if (which == 1): return c"hello"
	if (which == 2): return c"hello\x0d\x0a"
	if (which == 3): return c"hello\x0d\x0a0\x0d\x0a\x0d\x0a"
	if (which == 4): return c"hello\x0a0\x0a\x0a"
	return c"hello\x0d\x0a0\x0d\x0aT: 1\x0d\x0a\x0d\x0aHTTP/1.1 200 OK\x0d\x0aContent-Length: 0\x0d\x0a\x0d\x0a"


# Every length in front of bodies of zero, four, five and six bytes and
# of five bytes and a response, as an HTTP/1.1 and as an HTTP/1.0
# response; every chunk size in front of six continuations.
void test_hostile_lengths_agree():
	for value in range(diff_length_count()):
		for body in range(5):
			string_builder* work = string_new()
			string_append(work, c"HTTP/1.1 200 OK\x0d\x0aContent-Length: ")
			diff_append(work, diff_length_text(value))
			string_append(work, c"\x0d\x0a\x0d\x0a")
			string_append(work, diff_body_text(body))
			int error = diff_compare_bytes_error(work)
			# A length over the cap is refused when its line arrives,
			# whatever follows.
			if ((value >= 9) && (value <= 18)): assert_equal(http_error_bad_response, error)
			if ((value >= 6) && (value <= 8)): assert_equal(http_error_truncated_body, error)
			string_clear(work)
			string_append(work, c"HTTP/1.0 200 OK\x0d\x0acontent-length:")
			diff_append(work, diff_length_text(value))
			string_append(work, c"\x0d\x0aConnection: keep-alive\x0d\x0a\x0d\x0a")
			string_append(work, diff_body_text(body))
			diff_compare_bytes(work)
			string_free(work)
	for value in range(diff_size_count()):
		for tail in range(6):
			string_builder* work = string_new()
			string_append(work, c"HTTP/1.1 200 OK\x0d\x0aTransfer-Encoding: chunked\x0d\x0a\x0d\x0a")
			diff_append(work, diff_size_text(value))
			string_append(work, c"\x0d\x0a")
			string_append(work, diff_tail_text(tail))
			int error = diff_compare_bytes_error(work)
			# A chunk over the cap is refused when its line arrives; one
			# at the cap or under it is waited for.
			if ((value >= 10) && (value <= 17)): assert_equal(http_error_bad_chunk, error)
			if ((value == 8) || (value == 9)): assert_equal(http_error_truncated_body, error)
			string_free(work)
	diff_set_input(0, 0)


# A line of `length` bytes in each place a line can be.
void diff_line_shape(string_builder* work, int shape, int length, int bare):
	if (shape == 0):
		string_append(work, c"HTTP/1.1 200 ")
		diff_append_fill(work, length - 13, 'r')
		diff_append_end(work, bare)
		diff_append_line(work, c"Content-Length: 0", bare)
		diff_append_end(work, bare)
	else if ((shape == 1) || (shape == 2) || (shape == 6) || (shape == 7)):
		if (shape == 7): diff_append_line(work, c"HTTP/1.1 103 Early Hints", bare)
		else: diff_append_line(work, c"HTTP/1.1 200 OK", bare)
		if (shape == 2): diff_append_fill(work, length, 'X')
		else if (shape == 6):
			# A NUL byte as the line's last: the value ends there.
			string_append(work, c"X: ")
			diff_append_fill(work, length - 4, 'v')
			string_append_char(work, 0)
		else:
			string_append(work, c"X: ")
			diff_append_fill(work, length - 3, 'v')
		diff_append_end(work, bare)
		if (shape == 7):
			diff_append_end(work, bare)
			diff_append_line(work, c"HTTP/1.1 200 OK", bare)
		diff_append_line(work, c"Content-Length: 0", bare)
		diff_append_end(work, bare)
	else if ((shape == 3) || (shape == 4)):
		diff_append_line(work, c"HTTP/1.1 200 OK", bare)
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
# block counts `total` bytes.
void diff_append_block(string_builder* work, int total):
	while (total > 1100):
		string_append(work, c"X: ")
		diff_append_fill(work, 997, 'b')
		diff_append_end(work, 0)
		total = total - 1002
	string_append(work, c"Y: ")
	diff_append_fill(work, total - 5, 'c')
	diff_append_end(work, 0)


void test_limits_agree():
	int expected_errors = 0
	for round in range(7):
		int length = 8190 + round
		if (round == 5): length = 9000
		if (round == 6): length = 20000
		for bare in range(2):
			for shape in range(8):
				string_builder* work = string_new()
				diff_line_shape(work, shape, length, bare)
				int error = diff_compare_bytes_error(work)
				# With its carriage return a line may have 8191 bytes,
				# without it 8192.
				int fits = length + 1 - bare <= http_scan_max_line()
				if ((shape == 0) || (shape == 1) || (shape == 4) || (shape == 6) || (shape == 7)):
					if (fits != 0): assert_equal(0, error)
					else: assert_equal(http_error_headers_too_large, error)
				if (shape == 3):
					if (fits != 0): assert_equal(0, error)
					else: assert_equal(http_error_bad_chunk, error)
				if (shape == 2):
					# No colon: malformed when it fits.
					if (fits != 0): assert_equal(http_error_bad_response, error)
					else: assert_equal(http_error_headers_too_large, error)
				if (shape == 5):
					# No line ending at all: the stream ends inside the
					# status line unless a byte arrives past the limit.
					if (length <= http_scan_max_line()): assert_equal(http_error_bad_response, error)
					else: assert_equal(http_error_headers_too_large, error)
				if (error != 0): expected_errors = expected_errors + 1
				string_free(work)
	for round in range(5):
		int count = 98 + round
		if (round == 4): count = 150
		for bare in range(2):
			# `count` lines and a Content-Length; the same after an
			# interim response of `count` lines, each block counted on its
			# own; `count` lines of one name; three times `count` trailer
			# lines, which are not counted.
			for interim in range(2):
				string_builder* work = string_new()
				if (interim != 0):
					diff_append_line(work, c"HTTP/1.1 103 Early Hints", bare)
					for i in range(count): diff_append_line(work, c"Link: </style.css>", bare)
					diff_append_end(work, bare)
				diff_append_line(work, c"HTTP/1.1 200 OK", bare)
				for i in range(count):
					string_append_char(work, 'H')
					diff_append_number(work, i, 10)
					diff_append_line(work, c": v", bare)
				diff_append_line(work, c"Content-Length: 0", bare)
				diff_append_end(work, bare)
				int error = diff_compare_bytes_error(work)
				int allowed = count + 1 <= http_scan_max_head_lines()
				if ((interim != 0) && (count > http_scan_max_head_lines())): allowed = 0
				if (allowed != 0): assert_equal(0, error)
				else: assert_equal(http_error_headers_too_large, error)
				if (error != 0): expected_errors = expected_errors + 1
				string_free(work)
			string_builder* work = string_new()
			diff_append_line(work, c"HTTP/1.1 200 OK", bare)
			diff_append_line(work, c"Content-Length: 0", bare)
			for i in range(count): diff_append_line(work, c"A: v", bare)
			diff_append_end(work, bare)
			int error = diff_compare_bytes_error(work)
			if (count + 1 <= http_scan_max_head_lines()): assert_equal(0, error)
			else: assert_equal(http_error_headers_too_large, error)
			string_clear(work)
			diff_append_line(work, c"HTTP/1.1 200 OK", bare)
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
		# A header block of `total` bytes with no framing field, so that
		# an empty body runs to the end; the same after an interim
		# response with a block of that size; a trailer block of `total`
		# bytes.
		for interim in range(2):
			string_builder* work = string_new()
			if (interim != 0):
				diff_append_line(work, c"HTTP/1.1 103 Early Hints", 0)
				diff_append_block(work, total)
				diff_append_end(work, 0)
			diff_append_line(work, c"HTTP/1.1 200 OK", 0)
			diff_append_block(work, total)
			diff_append_end(work, 0)
			int error = diff_compare_bytes_error(work)
			if (total <= http_scan_max_head_bytes()): assert_equal(0, error)
			else: assert_equal(http_error_headers_too_large, error)
			if (error != 0): expected_errors = expected_errors + 1
			string_free(work)
		string_builder* work = string_new()
		diff_append_line(work, c"HTTP/1.1 200 OK", 0)
		diff_append_line(work, c"Transfer-Encoding: chunked", 0)
		diff_append_end(work, 0)
		diff_append_line(work, c"0", 0)
		diff_append_block(work, total)
		diff_append_end(work, 0)
		int error = diff_compare_bytes_error(work)
		if (total <= http_scan_max_head_bytes()): assert_equal(0, error)
		else: assert_equal(http_error_headers_too_large, error)
		string_free(work)
	# Interim responses: response_max_interim() are skipped, one more
	# is a malformed response.
	for interims in range(8):
		for bare in range(2):
			string_builder* work = string_new()
			for i in range(interims):
				if (i % 2 == 0): diff_append_line(work, c"HTTP/1.1 100 Continue", bare)
				else:
					diff_append_line(work, c"HTTP/1.1 103 Early Hints", bare)
					diff_append_line(work, c"Link: </style.css>", bare)
				diff_append_end(work, bare)
			diff_append_line(work, c"HTTP/1.1 200 OK", bare)
			diff_append_line(work, c"Content-Length: 2", bare)
			diff_append_end(work, bare)
			string_append(work, c"ok")
			int error = diff_compare_bytes_error(work)
			if (interims <= response_max_interim()):
				assert_equal(0, error)
				assert_equal(2, diff_last_body)
			else: assert_equal(http_error_bad_response, error)
			string_free(work)
	asserts(c"the limits must be crossed", expected_errors > 40)
	diff_set_input(0, 0)


void test_joined_inputs_agree():
	diff_random_state = 5
	for round in range(1500):
		int first = diff_random() % http_response_corpus_count()
		int second = diff_random() % http_response_corpus_count()
		string_builder* work = string_new()
		for i in range(diff_corpus_size(first)): string_append_char(work, http_response_corpus_byte(first, i))
		for i in range(diff_corpus_size(second)): string_append_char(work, http_response_corpus_byte(second, i))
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


# A response with a body of `size` reproducible bytes: by
# Content-Length (kind 0), in chunks of 1 to 5000 bytes (1), or to the
# end of the connection (2).
void diff_append_response(string_builder* out, int size, int seed, int kind):
	char* payload = cast(char*, malloc(size + 1))
	int x = seed
	for i in range(size):
		x = diff_payload_next(x)
		payload[i] = (x >> 16) & 255
	string_append(out, c"HTTP/1.1 200 OK\x0d\x0aContent-Type: application/octet-stream\x0d\x0a")
	if (kind == 0):
		string_append(out, c"Content-Length: ")
		diff_append_number(out, size, 10)
		string_append(out, c"\x0d\x0a\x0d\x0a")
		string_append_bytes(out, payload, size)
	else if (kind == 1):
		string_append(out, c"Transfer-Encoding: chunked\x0d\x0a\x0d\x0a")
		int at = 0
		while (at < size):
			x = diff_payload_next(x)
			int chunk = 1 + (x >> 8) % 5000
			if (chunk > size - at): chunk = size - at
			diff_append_number(out, chunk, 16)
			string_append(out, c"\x0d\x0a")
			string_append_bytes(out, payload + at, chunk)
			string_append(out, c"\x0d\x0a")
			at = at + chunk
		string_append(out, c"0\x0d\x0a\x0d\x0a")
	else:
		string_append(out, c"\x0d\x0a")
		string_append_bytes(out, payload, size)
	free(payload)


# Bodies of each framing, whole and cut, and under caps from nothing to
# one byte more than the body: the cap is passed exactly when the body
# is larger.
void test_large_bodies_and_caps_agree():
	for round in range(10):
		int size = 0
		if (round == 1): size = 1
		if (round == 2): size = 4095
		if (round == 3): size = 4096
		if (round == 4): size = 4097
		if (round == 5): size = 8193
		if (round == 6): size = 65535
		if (round == 7): size = 65537
		if (round == 8): size = 70000
		if (round == 9): size = 300000
		for kind in range(3):
			string_builder* work = string_new()
			diff_append_response(work, size, 1000 + round, kind)
			for cap in range(5):
				int limit = 0
				if (cap == 1): limit = size / 2
				if (cap == 2): limit = size - 1
				if (cap == 3): limit = size
				if (cap == 4): limit = size + 1
				if (limit >= 0):
					diff_forced_limit = limit
					assert_equal(0, diff_compare_bytes_error(work))
					assert_equal(size, diff_last_body)
					if (limit < size): assert_equal(http_error_body_too_large, diff_last_capped_error)
					else: assert_equal(0, diff_last_capped_error)
			diff_forced_limit = 0 - 1
			# The same response cut in its body: a shorter body when only
			# the end of the connection delimits it.
			if (size > 0):
				diff_set_input(work.data, work.length - size / 2 - 1)
				int error = diff_compare()
				if (kind == 2): assert_equal(0, error)
				else: assert_equal(http_error_truncated_body, error)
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
	if (__word_size__ == 8): return c"bin/safe_http_client_diff_tool64"
	return c"bin/safe_http_client_diff_tool32"


# The status of the response in the input and how many body bytes it
# carries, as "200 73500" and a line feed: what both filters print when
# they only count. The body is gathered as http_request gathers it.
# Sets diff_last_error.
void diff_legacy_count(string_builder* out):
	http_stream* s = diff_open(0, 0 - 1, 0)
	int head = diff_read_head(s, 0)
	int status = 0
	int bytes = 0
	diff_last_error = 0
	if (head < 0): http_stream_close(s)
	else:
		http_response* resp = http_stream_collect(s, http_max_body_bytes)
		status = resp.status
		bytes = resp.body_len
		diff_last_error = resp.error
		http_response_free(resp)
	diff_append_number(out, status, 10)
	string_append_char(out, ' ')
	diff_append_number(out, bytes, 10)
	string_append_char(out, 10)


# Pipes `stream` through the checked tool and requires its exit status
# to be the unchecked reader's error and its standard output the
# unchecked reader's text, or its count when `counting`. Returns that
# error.
int diff_run_tool(char* data, int length, int counting):
	diff_set_input(data, length)
	string_clear(diff_text)
	if (counting != 0): diff_legacy_count(diff_text)
	else: diff_legacy_text(diff_text, 0, 0, 0 - 1, 0, 8192, 0 - 1, 0)
	int status = diff_last_error
	char* source = strjoin(diff_tool_path(), c".in")
	wstream* out = stream_open_write(source)
	assert1(out != 0)
	stream_write(out, data, length)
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
	return status


# tests/safe_http_response_tool.w is this reader with no unsafe: block
# anywhere. Compile it under --safe and pipe through it every seventh
# corpus input and bodies of 300000 bytes in each framing, whole and
# cut.
void test_checked_tool_reads_responses():
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, diff_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_http_response_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, diff_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))
	int failed = 0
	int which = 0
	while (which < http_response_corpus_count()):
		diff_load(which, 0)
		char* base = diff_base
		int error = diff_run_tool(base, diff_base_length, 0)
		assert_equal(http_response_corpus_error(which), error)
		assert_equal(error, diff_run_tool(base, diff_base_length, 1))
		if (error != 0): failed = failed + 1
		diff_base = base
		diff_unload()
		which = which + 7
	asserts(c"the tool must be given responses that fail", failed > 5)
	for kind in range(3):
		string_builder* stream = string_new()
		diff_append_response(stream, 300000, 31 + kind, kind)
		assert_equal(0, diff_run_tool(stream.data, stream.length, 0))
		assert_equal(0, diff_run_tool(stream.data, stream.length, 1))
		int cut = diff_run_tool(stream.data, stream.length - 100000, 1)
		if (kind == 2): assert_equal(0, cut)
		else: assert_equal(http_error_truncated_body, cut)
		string_free(stream)
	unlink(diff_tool_path())


# The unchecked filters: standard input is what a server sent, standard
# output the canonical text of its response or, when `counting`, its
# status and the size of its body; the exit status is the response's
# error.
int diff_filter(int counting):
	wstream* in = stdin_reader()
	string_builder* file = string_new()
	stream_read_all(in, file)
	diff_set_input(file.data, file.length)
	string_builder* text = string_new()
	if (counting != 0): diff_legacy_count(text)
	else: diff_legacy_text(text, 0, 0, 0 - 1, 0, 8192, 0 - 1, 0)
	int written = 0
	while (written < text.length):
		int count = write(1, text.data + written, text.length - written)
		if (count <= 0): return 1
		written = written + count
	return diff_last_error


int main(int argc, char** argv):
	diff_text = string_new()
	diff_forced_limit = 0 - 1
	if ((argc > 1) && (strcmp(argv[1], c"text") == 0)): return diff_filter(0)
	if ((argc > 1) && (strcmp(argv[1], c"count") == 0)): return diff_filter(1)
	diff_head_text = string_new()
	diff_capped_text = string_new()
	diff_redirect_text = string_new()
	test_error_codes_and_limits_are_http_client_w_s()
	# First, while the heap is small: this one starts processes.
	test_checked_tool_reads_responses()
	test_corpus_inputs_agree_and_match_their_entries()
	test_every_prefix_agrees()
	test_bit_flips_agree()
	test_replaced_bytes_agree()
	test_removed_and_doubled_bytes_agree()
	test_inserted_tokens_agree()
	test_every_status_agrees()
	test_framing_combinations_agree()
	test_hostile_lengths_agree()
	test_limits_agree()
	test_joined_inputs_agree()
	test_token_sequences_agree()
	test_large_bodies_and_caps_agree()
	string_free(diff_text)
	asserts(c"the corpus must exercise the comparison", diff_compared > 150000)
	print(c"safe_http_client_diff: ")
	print(itoa(diff_compared))
	print(c" inputs, ")
	print(itoa(diff_readings))
	println(c" readings agree")
	return 0
