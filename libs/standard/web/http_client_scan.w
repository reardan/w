# Reading one HTTP/1.1 response, written once for unchecked and checked
# callers: the status line, interim responses, the header block, the
# rules that pick the body's framing, the body, and what a redirect
# status means. It is the response side of
# libs/standard/web/http_scan.w, which has the lines, the header fields
# and the body framings; see that file for how the two instantiations
# work and what the type parameters are.
#
# libs/standard/web/http_client.w drives response_scan_step with the
# connection's read buffer; libs/standard/web/http_client_checked.w
# drives it with bytes its caller already read. Both get the same
# events in the same order and the same error code for the same bytes.
import libs.standard.web.http_scan


# The error codes, the values of http_client.w's http_error_*
# constants (libs/standard/web/http_client_test.w compares them).
# Checked code has no named constants, so these are functions.
int response_bad_response_error():
	return 8


int response_headers_too_large_error():
	return 9


# A body larger than the caller said it would hold.
int response_body_too_large_error():
	return 10


int response_bad_chunk_error():
	return 11


# The peer closed before the body its framing announced had arrived.
int response_truncated_body_error():
	return 12


int response_too_many_redirects_error():
	return 13


# How a response's body is delimited (s.framing), the values of
# http_client.w's http_body_* constants. none: the response has no
# body (it answers a HEAD request, or its status is 204 or 304).
int response_body_none():
	return 0


int response_body_length():
	return 1


int response_body_chunked():
	return 2


# The body is everything up to the end of the connection.
int response_body_close():
	return 3


# Interim (1xx) responses skipped in front of one response before the
# reader gives up.
int response_max_interim():
	return 4


int response_scan_fail[S](S s, int error, int oversize):
	s.error = error
	s.oversize = oversize
	s.phase = http_phase_failed()
	return http_event_error()


# Parses the status line line[0 .. s.line_end): "HTTP/1.<digit> SP
# <three digits>", then the end of the line or a space and a reason
# phrase, which is not looked at. Returns 1 with s.status (100 or more)
# and s.minor set, or 0.
int response_scan_status[S, L](S s, L line):
	int length = s.line_end
	int end = http_scan_text_end(line, 0, length)
	if (end < 12): return 0
	int k = 0
	while (k < 7):
		if ((line[k] & 255) != http_scan_version_char(k)): return 0
		k = k + 1
	int digit = line[7] & 255
	if ((digit < '0') || (digit > '9')): return 0
	if ((line[8] & 255) != ' '): return 0
	int status = 0
	int i = 9
	while (i < 12):
		int d = line[i] & 255
		if ((d < '0') || (d > '9')): return 0
		status = status * 10 + (d - '0')
		i = i + 1
	if (end > 12):
		if ((line[12] & 255) != ' '): return 0
	if (status < 100): return 0
	s.status = status
	s.minor = digit - '0'
	return 1


# Starts a response.
void response_scan_begin[S](S s):
	http_scan_begin(s)


# Reads a response from data[s.pos .. end), gathering lines in `line`,
# which holds `room` bytes. Returns:
#   http_event_header()  one header field of the response, as
#                        http_scan_header left it
#   http_event_head()    the header block ended: s.status and s.minor
#                        are the response's and s.head_complete is 1.
#                        The caller now calls
#                        response_scan_framing, which needs to know
#                        what request this answers, and steps again
#   http_event_body()    data[s.span_start .. s.span_end) is body, at
#                        most `cap` bytes of it
#   http_event_done()    the response is complete and s.pos is the
#                        first byte after it
#   http_event_more()    the data ran out: call again with more, or
#                        response_scan_end if there is no more
#   http_event_error()   s.error is the response_*_error()
#   http_event_line_room() as http_scan_line
# and is to be called again after each of the first three. Interim
# responses (status 100 to 199) in front of the response are read and
# dropped, at most response_max_interim() of them: their header lines
# count against the limits and are not looked at.
int response_scan_step[S, I, L](S s, I data, int end, L line, int room, int cap):
	while (1):
		int phase = s.phase
		if (phase == http_phase_start()):
			int got = http_scan_line(s, data, end, line, room)
			if (got == 0): return http_event_more()
			if (got == 2): return http_event_line_room()
			if (got < 0): return response_scan_fail(s, response_headers_too_large_error(), 1)
			if (response_scan_status(s, line) == 0): return response_scan_fail(s, response_bad_response_error(), 0)
			s.head_bytes = 0
			s.head_lines = 0
			s.phase = http_phase_headers()
		else if (phase == http_phase_headers()):
			int got = http_scan_line(s, data, end, line, room)
			if (got == 0): return http_event_more()
			if (got == 2): return http_event_line_room()
			if (got < 0): return response_scan_fail(s, response_headers_too_large_error(), 1)
			int interim = s.status < 200
			if (s.line_end == 0):
				if (interim == 0):
					s.head_complete = 1
					s.phase = http_phase_head_done()
					return http_event_head()
				int rounds = s.rounds + 1
				s.rounds = rounds
				if (rounds > response_max_interim()): return response_scan_fail(s, response_bad_response_error(), 0)
				s.phase = http_phase_start()
			else:
				if (http_scan_count_line(s) == 0): return response_scan_fail(s, response_headers_too_large_error(), 0)
				if (interim == 0):
					if (http_scan_header(s, line) == 0): return response_scan_fail(s, response_bad_response_error(), 0)
					http_scan_note(s, line)
					return http_event_header()
		else if (phase == http_phase_head_done()): return http_event_head()
		else if (phase == http_phase_failed()): return http_event_error()
		else:
			int event = http_scan_body(s, data, end, line, room, cap)
			if (event != http_event_error()): return event
			int fail = s.fail
			if (fail == http_fail_chunk_line_long()): return response_scan_fail(s, response_bad_chunk_error(), 1)
			if (fail == http_fail_trailer_long()): return response_scan_fail(s, response_headers_too_large_error(), 1)
			if (fail == http_fail_trailers_too_large()): return response_scan_fail(s, response_headers_too_large_error(), 0)
			return response_scan_fail(s, response_bad_chunk_error(), 0)
	return http_event_error()


# Picks the body's framing after http_event_head() (RFC 9112 6.3).
# head_request is 1 when the response answers a HEAD request. Returns 0
# with s.framing, the next phase and s.keep_alive set, or the error,
# which is also left in s.error. A response to HEAD and a 204 or 304
# have no body whatever their header fields say; otherwise
# Transfer-Encoding decides before Content-Length, and the only
# transfer coding read is "chunked"; a response with neither runs to
# the end of the connection.
int response_scan_framing[S](S s, int head_request):
	int status = s.status
	int keep = http_scan_keep_alive(s)
	int te = s.te_count
	int lengths = s.length_count
	if ((head_request != 0) || (status == 204) || (status == 304)):
		s.framing = response_body_none()
		s.phase = http_phase_done()
	else if (te > 0):
		if ((te != 1) || (s.te_chunked == 0)):
			response_scan_fail(s, response_bad_response_error(), 0)
			return response_bad_response_error()
		s.framing = response_body_chunked()
		s.body_total = 0
		s.body_limit = 0
		s.phase = http_phase_chunk_size()
	else if (lengths > 0):
		int length = s.length_value
		if (lengths != 1): length = 0 - 1
		if (length < 0):
			response_scan_fail(s, response_bad_response_error(), 0)
			return response_bad_response_error()
		s.framing = response_body_length()
		s.body_remaining = length
		if (length == 0): s.phase = http_phase_done()
		else: s.phase = http_phase_length()
	else:
		s.framing = response_body_close()
		s.phase = http_phase_until_close()
		# The end of this body is the end of the connection.
		keep = 0
	s.keep_alive = keep
	return 0


# The input ended (the peer closed) with the response where
# response_scan_step left it. Returns http_event_closed() when no byte
# of a response had arrived; http_event_done() when the response had
# ended or its body runs to the end of the connection;
# http_event_head() when the caller has not picked the framing yet;
# otherwise http_event_error() with s.error set: the bytes stopped
# inside the head (a malformed response), between a chunk and its line
# ending (a malformed chunk) or inside the body (a truncated body).
int response_scan_end[S](S s):
	int phase = s.phase
	if (phase == http_phase_done()): return http_event_done()
	if (phase == http_phase_failed()): return http_event_error()
	if (phase == http_phase_head_done()): return http_event_head()
	if (phase == http_phase_start()):
		if ((s.line_len == 0) && (s.rounds == 0)): return http_event_closed()
		return response_scan_fail(s, response_bad_response_error(), 0)
	if (phase == http_phase_headers()): return response_scan_fail(s, response_bad_response_error(), 0)
	if (phase == http_phase_until_close()):
		s.phase = http_phase_done()
		return http_event_done()
	if ((phase == http_phase_chunk_end()) || (phase == http_phase_chunk_end_lf())): return response_scan_fail(s, response_bad_chunk_error(), 0)
	return response_scan_fail(s, response_truncated_body_error(), 0)


# Whether a status is one a client follows to the Location the
# response names: 301, 302, 303, 307 or 308.
int response_is_redirect(int status):
	if ((status == 301) || (status == 302) || (status == 303)): return 1
	if ((status == 307) || (status == 308)): return 1
	return 0


# What a client does with a response (the values below): deliver it,
# follow it, or give up.
int response_redirect_deliver():
	return 0


int response_redirect_follow():
	return 1


int response_redirect_refuse():
	return 2


# Decides that for a response with this status. has_location is 1 when
# it has a Location field, followed how many redirects were followed
# before it, and max_redirects the most the caller allows (0 or less:
# follow none and deliver the redirect itself). A redirect past the
# allowance is refused (response_too_many_redirects_error()), which
# also ends a redirect loop.
int response_redirect_decision(int status, int has_location, int followed, int max_redirects):
	if (response_is_redirect(status) == 0): return response_redirect_deliver()
	if (max_redirects <= 0): return response_redirect_deliver()
	if (has_location == 0): return response_redirect_deliver()
	if (followed >= max_redirects): return response_redirect_refuse()
	return response_redirect_follow()


# Whether following a redirect with this status turns the request into
# a GET without a body (303 See Other).
int response_redirect_to_get(int status):
	if (status == 303): return 1
	return 0


# Whether a body of `have` bytes may grow by `more` under a cap of
# `limit` bytes.
int response_body_fits(int have, int more, int limit):
	if (more > limit - have): return 0
	return 1
