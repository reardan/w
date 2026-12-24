# Content-Length framing for byte streams (the LSP/MCP wire format):
#
#   Content-Length: <N>\r\n
#   [other headers are ignored]\r\n
#   \r\n
#   <N body bytes>
#
# frame_reader buffers a descriptor so it tolerates short reads, messages
# split across reads, and several messages arriving in a single read.
#
# Limits (fail closed): a header block longer than r.max_header_bytes
# (frame_default_max_header_bytes) without its blank terminator line, or
# a Content-Length above r.max_body_bytes (frame_default_max_body_bytes,
# change it with frame_reader_set_max_body), sets r.error to
# frame_error_too_large instead of buffering without bound; any other
# malformed header sets frame_error_malformed. Both are non-zero, so
# callers that only test r.error keep working.
#
# This file is the raw-pointer API for unchecked callers. The header
# parsers live in lib/framing_scan.w, written once and instantiated here
# with the reader's char* buffer; lib/framing_checked.w instantiates the
# same parsers with checked slices and adds frame_stream, the reader for
# programs compiled under --safe (docs/projects/safe_mode_adoption.md).
import lib.lib
import lib.memory
import lib.mem
import lib.framing_scan


# Writes all n bytes, retrying on short writes.
# Returns n, or a negative errno on failure.
int write_all(int fd, char* buf, int n):
	int total = 0
	while (total < n):
		int written = write(fd, buf + total, n - total)
		if (written < 0):
			return written
		if (written == 0):
			return total
		total = total + written
	return total


# Reads exactly n bytes unless EOF or an error cuts the stream short.
# Returns the number of bytes read (n on success) or a negative errno.
int read_exact(int fd, char* buf, int n):
	int total = 0
	while (total < n):
		int count = read(fd, buf + total, n - total)
		if (count < 0):
			return count
		if (count == 0):
			return total
		total = total + count
	return total


# The same numbers as frame_malformed_error(), frame_too_large_error(),
# frame_default_body_limit() and frame_default_header_limit() in
# lib/framing_scan.w, which cannot declare constants.
const int frame_error_malformed = 1
const int frame_error_too_large = 2

# Default cap on one message body (Content-Length), 64 MiB.
const int frame_default_max_body_bytes = 67108864

# Default cap on one header block, terminator included.
const int frame_default_max_header_bytes = 8192


struct frame_reader:
	int fd
	char* buffer
	int capacity
	int length
	int offset
	int error
	int max_body_bytes
	int max_header_bytes


frame_reader* frame_reader_new(int fd):
	frame_reader* r = new frame_reader()
	r.fd = fd
	r.capacity = 1024
	r.buffer = cast(char*, malloc(r.capacity))
	r.length = 0
	r.offset = 0
	r.error = 0
	r.max_body_bytes = frame_default_max_body_bytes
	r.max_header_bytes = frame_default_max_header_bytes
	return r


# Sets the largest Content-Length r accepts; a bigger one fails the
# message with frame_error_too_large before any body byte is buffered.
void frame_reader_set_max_body(frame_reader* r, int max_body_bytes):
	r.max_body_bytes = max_body_bytes


void frame_reader_free(frame_reader* r):
	free(r.buffer)
	free(r)


# Drops consumed bytes, grows the buffer when full, and reads more from
# the descriptor. Returns bytes read (0 on EOF) or a negative errno.
int frame_reader_fill(frame_reader* r):
	if (r.offset > 0):
		int i = 0
		while (r.offset + i < r.length):
			r.buffer[i] = r.buffer[r.offset + i]
			i = i + 1
		r.length = r.length - r.offset
		r.offset = 0
	if (r.length == r.capacity):
		int new_capacity = r.capacity * 2
		r.buffer = realloc(r.buffer, r.capacity, new_capacity)
		r.capacity = new_capacity
	int count = read(r.fd, r.buffer + r.length, r.capacity - r.length)
	if (count > 0): r.length = r.length + count
	return count


# Index just past "\r\n\r\n" in the buffered bytes, or -1 if the header
# block is not complete yet.
int frame_find_header_end(frame_reader* r):
	return frame_header_end(r.buffer, r.length, r.offset)


# Case-insensitively matches name at buffer index i, staying below limit.
# Returns the index just past the name, or -1 on mismatch.
int frame_match_header_name(frame_reader* r, int i, int limit, char* name):
	int j = 0
	while (name[j] != 0):
		if (i >= limit): return 0 - 1
		if (frame_char_lower(r.buffer[i] & 255) != (name[j] & 255)): return 0 - 1
		i = i + 1
		j = j + 1
	return i


# Parses the Content-Length value out of the buffered header block that
# ends at header_end. Returns the length, or -1 when absent, malformed,
# or above r.max_body_bytes; in that last case *too_large is set to 1.
# The digit accumulation is checked against the cap before every
# multiply, so a long run of digits can never wrap around.
int frame_parse_content_length_checked(frame_reader* r, int header_end, int* too_large):
	*too_large = 0
	int value = frame_content_length(r.buffer, r.offset, header_end, r.max_body_bytes)
	if (value == frame_scan_too_large()):
		*too_large = 1
		return 0 - 1
	if (value < 0): return 0 - 1
	return value


# frame_parse_content_length_checked without the too-large flag.
int frame_parse_content_length(frame_reader* r, int header_end):
	int too_large = 0
	return frame_parse_content_length_checked(r, header_end, &too_large)


# Extracts one message if it is already fully buffered, without reading
# from the descriptor (useful with non-blocking descriptors and event
# loops). Returns a malloc'd null-terminated body and stores its length
# in length_out, or 0 when the buffered bytes are incomplete. A malformed
# header also sets r.error to 1.
char* frame_take_buffered_message(frame_reader* r, int* length_out):
	*length_out = 0
	int body_start = frame_body_start(r.buffer, r.length, r.offset, r.max_header_bytes, r.max_body_bytes)
	if (body_start == frame_scan_too_large()):
		r.error = frame_error_too_large
		return 0
	if (body_start == frame_scan_malformed()):
		r.error = frame_error_malformed
		return 0
	if (body_start < 0): return 0

	int body_length = frame_content_length(r.buffer, r.offset, body_start, r.max_body_bytes)
	char* body = mem_dup(r.buffer + body_start, body_length)
	r.offset = body_start + body_length
	*length_out = body_length
	return body


# Reads one framed message, blocking until it is complete. Returns a
# malloc'd null-terminated body and stores its length in length_out.
# Returns 0 on clean EOF or on error; a malformed header or truncated
# stream also sets r.error (frame_error_*).
char* frame_read_message(frame_reader* r, int* length_out):
	char* body = frame_take_buffered_message(r, length_out)
	while (body == 0):
		if (r.error): return 0
		int count = frame_reader_fill(r)
		if (count < 0):
			r.error = frame_error_malformed
			return 0
		if (count == 0):
			# EOF: clean if nothing was buffered, truncated otherwise.
			if (r.offset < r.length): r.error = frame_error_malformed
			return 0
		body = frame_take_buffered_message(r, length_out)
	return body


# Writes "Content-Length: N\r\n\r\n" followed by the body.
# Returns the total bytes written or a negative errno.
int frame_write_message(int fd, char* body, int length):
	char* digits = itoa(length)
	char* header = strjoin(c"Content-Length: ", digits)
	char* full_header = strjoin(header, c"\x0d\x0a\x0d\x0a")
	free(digits)
	free(header)
	int header_length = strlen(full_header)
	int written = write_all(fd, full_header, header_length)
	free(full_header)
	if (written < header_length):
		if (written < 0):
			return written
		return 0 - 1
	int body_written = write_all(fd, body, length)
	if (body_written < 0):
		return body_written
	return header_length + body_written


# Convenience for null-terminated bodies such as serialized JSON.
int frame_write_cstr(int fd, char* body):
	return frame_write_message(fd, body, strlen(body))
