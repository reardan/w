# Reading one HTTP/1.1 request, written once for unchecked and checked
# callers: the request line, the header block, the rules that pick the
# body's framing, and the body. It is the request side of
# libs/standard/web/http_scan.w, which has the lines, the header fields
# and the body framings; see that file for how the two instantiations
# work and what the type parameters are.
#
# libs/standard/web/http_server.w's server_read_request drives
# request_scan_step with the connection's read buffer;
# libs/standard/web/http_server_checked.w drives it with bytes its
# caller already read. Both get the same events in the same order and
# the same error code for the same bytes.
import libs.standard.web.http_scan


# The error codes, the values of http_server.w's server_error_*
# constants (libs/standard/web/http_server_test.w compares them).
# Checked code has no named constants, so these are functions.
int request_bad_request_error():
	return 102


int request_headers_too_large_error():
	return 103


int request_body_too_large_error():
	return 104


int request_bad_chunk_error():
	return 105


int request_not_implemented_error():
	return 106


int request_scan_fail[S](S s, int error, int oversize):
	s.error = error
	s.oversize = oversize
	s.phase = http_phase_failed()
	return http_event_error()


# Byte j of "HTTP/1.".
int request_scan_version_char(int j):
	if (j == 0): return 'H'
	if (j == 1): return 'T'
	if (j == 2): return 'T'
	if (j == 3): return 'P'
	if (j == 4): return '/'
	if (j == 5): return '1'
	return '.'


# Parses the request line line[0 .. s.line_end): "METHOD SP target SP
# HTTP/1.<0|1>", exactly one space between the parts (RFC 9112 3). The
# method is a token; the target has no space, control byte or DEL.
# Returns 1 with the spans and s.minor set, or 0. An origin-form target
# ("/path?query") is split at its first '?'; any other target is all
# path.
int request_scan_line[S, L](S s, L line):
	int length = s.line_end
	int end = http_scan_text_end(line, 0, length)
	int i = 0
	int reading = 1
	while ((i < end) && (reading != 0)):
		int c = line[i] & 255
		if (c == ' '): reading = 0
		else:
			if (http_scan_token_char(c) == 0): return 0
			i = i + 1
	if ((i >= end) || (i == 0)): return 0
	int target_start = i + 1
	int j = target_start
	int query = 0 - 1
	reading = 1
	while ((j < end) && (reading != 0)):
		int c = line[j] & 255
		if (c == ' '): reading = 0
		else:
			if ((c < 33) || (c == 127)): return 0
			if ((c == '?') && (query < 0)): query = j
			j = j + 1
	if ((j >= end) || (j == target_start)): return 0
	int version = j + 1
	if (end - version != 8): return 0
	int k = 0
	while (k < 7):
		if ((line[version + k] & 255) != request_scan_version_char(k)): return 0
		k = k + 1
	int digit = line[version + 7] & 255
	if ((digit != '0') && (digit != '1')): return 0
	s.method_end = i
	s.target_start = target_start
	s.target_end = j
	s.minor = digit - '0'
	if (((line[target_start] & 255) != '/') || (query < 0)):
		s.path_end = j
		s.query_start = j
	else:
		s.path_end = query
		s.query_start = query + 1
	return 1


# Picks the body's framing once the header block has ended (RFC 9112
# 6.3). Returns 0 with the next phase set, or the error. An HTTP/1.1
# request needs a Host field; a request with both Transfer-Encoding and
# Content-Length is refused rather than guessed at (request
# smuggling); the only transfer coding read is "chunked".
int request_scan_framing[S](S s):
	if ((s.minor >= 1) && (s.host_count == 0)): return request_bad_request_error()
	int te = s.te_count
	int lengths = s.length_count
	if ((te > 0) && (lengths > 0)): return request_bad_request_error()
	if (te > 0):
		if ((te != 1) || (s.te_chunked == 0)): return request_not_implemented_error()
		s.body_total = 0
		s.body_limit = http_scan_max_length()
		s.phase = http_phase_chunk_size()
	else if (lengths > 0):
		int length = s.length_value
		if (lengths != 1): length = 0 - 1
		if (length < 0): return request_bad_request_error()
		s.body_remaining = length
		s.phase = http_phase_length()
	else: s.phase = http_phase_done()
	int keep = http_scan_keep_alive(s)
	s.keep_alive = keep
	return 0


# Starts a request.
void request_scan_begin[S](S s):
	http_scan_begin(s)


# Reads a request from data[s.pos .. end), gathering lines in `line`,
# which holds `room` bytes. Returns:
#   http_event_start()   the request line: method, target, path and
#                        query are spans of `line`, s.minor the version
#   http_event_header()  one header field, as http_scan_header left it
#   http_event_body()    data[s.span_start .. s.span_end) is body
#   http_event_done()    the request is complete; s.keep_alive is set
#                        and s.pos is the first byte after it
#   http_event_more()    the data ran out: call again with more, or
#                        request_scan_end if there is no more
#   http_event_error()   s.error is the request_*_error()
#   http_event_line_room() as http_scan_line
# and is to be called again after each of the first three.
int request_scan_step[S, I, L](S s, I data, int end, L line, int room):
	while (1):
		int phase = s.phase
		if (phase == http_phase_start()):
			int got = http_scan_line(s, data, end, line, room)
			if (got == 0): return http_event_more()
			if (got == 2): return http_event_line_room()
			if (got < 0): return request_scan_fail(s, request_headers_too_large_error(), 1)
			if (request_scan_line(s, line) == 0): return request_scan_fail(s, request_bad_request_error(), 0)
			s.phase = http_phase_headers()
			return http_event_start()
		if (phase == http_phase_headers()):
			int got = http_scan_line(s, data, end, line, room)
			if (got == 0): return http_event_more()
			if (got == 2): return http_event_line_room()
			if (got < 0): return request_scan_fail(s, request_headers_too_large_error(), 1)
			if (s.line_end == 0):
				int failed = request_scan_framing(s)
				if (failed != 0): return request_scan_fail(s, failed, 0)
			else:
				if (http_scan_count_line(s) == 0): return request_scan_fail(s, request_headers_too_large_error(), 0)
				if (http_scan_header(s, line) == 0): return request_scan_fail(s, request_bad_request_error(), 0)
				http_scan_note(s, line)
				return http_event_header()
		else if (phase == http_phase_failed()): return http_event_error()
		else:
			int event = http_scan_body(s, data, end, line, room, http_scan_max_length())
			if (event != http_event_error()): return event
			int fail = s.fail
			if (fail == http_fail_chunk_line_long()): return request_scan_fail(s, request_bad_chunk_error(), 1)
			if (fail == http_fail_trailer_long()): return request_scan_fail(s, request_headers_too_large_error(), 1)
			if (fail == http_fail_trailers_too_large()): return request_scan_fail(s, request_headers_too_large_error(), 0)
			if (fail == http_fail_body_too_large()): return request_scan_fail(s, request_body_too_large_error(), 0)
			return request_scan_fail(s, request_bad_chunk_error(), 0)
	return http_event_error()


# The input ended (the peer closed) with the request where
# request_scan_step left it. Returns http_event_closed() when no byte
# of a request had arrived, the normal end of a connection;
# http_event_done() or http_event_error() when the request had already
# ended; otherwise http_event_error() with s.error set: the bytes
# stopped inside a request.
int request_scan_end[S](S s):
	int phase = s.phase
	if (phase == http_phase_done()): return http_event_done()
	if (phase == http_phase_failed()): return http_event_error()
	if ((phase == http_phase_start()) && (s.line_len == 0)): return http_event_closed()
	if ((phase == http_phase_chunk_end()) || (phase == http_phase_chunk_end_lf())): return request_scan_fail(s, request_bad_chunk_error(), 0)
	return request_scan_fail(s, request_bad_request_error(), 0)
