# Header parsing for Content-Length framing (lib/framing.w), written once
# for unchecked and checked callers.
#
# Every parser is generic over the byte sequence it reads, `T bytes`,
# and touches it only by indexing. Unchecked callers instantiate T with
# their raw `char*` buffer (lib/framing.w), checked callers with a
# `ref byte[]` view (lib/framing_checked.w), where every index is bounds
# checked and the borrow is tracked. Nothing here names a pointer type,
# a global, a constant or a string literal, so this file compiles under
# --safe with no unsafe: block and, instantiated with char*, compiles on
# every target and under the streaming front end as before
# (docs/projects/safe_mode_adoption.md, "One source, two instantiations").
#
# Results are scalars only: an out-parameter would have to be `int*` for
# one caller and `refmut int*` for the other. Each byte is read as
# `bytes[i] & 255`, which is the same value for a signed char and for a
# byte.


# The error codes and default limits. Checked code has no global storage,
# named constants included, so these are functions; lib/framing.w keeps
# its constants of the same meaning (frame_error_malformed, ...) and
# lib/framing_test.w compares the two.
int frame_malformed_error():
	return 1


int frame_too_large_error():
	return 2


# Default cap on one message body (Content-Length), 64 MiB.
int frame_default_body_limit():
	return 67108864


# Default cap on one header block, terminator included.
int frame_default_header_limit():
	return 8192


# Results of frame_content_length and frame_body_start that are not an
# index or a length.
int frame_scan_absent():
	return 0 - 1


int frame_scan_malformed():
	return 0 - 2


int frame_scan_too_large():
	return 0 - 3


# Index just past "\r\n\r\n" in bytes[start .. length), or -1 if the
# header block is not complete yet.
int frame_header_end[T](T bytes, int length, int start):
	int i = start
	while (i + 3 < length):
		if (((bytes[i] & 255) == 13) && ((bytes[i + 1] & 255) == 10) && ((bytes[i + 2] & 255) == 13) && ((bytes[i + 3] & 255) == 10)):
			return i + 4
		i = i + 1
	return 0 - 1


int frame_char_lower(int c):
	if ((c >= 'A') && (c <= 'Z')): return c + 32
	return c


# Byte j of "content-length:", or 0 past its 15 bytes. A function because
# a string literal is a raw pointer, which checked code cannot hold.
int frame_length_name_char(int j):
	if (j == 0): return 'c'
	if (j == 1): return 'o'
	if (j == 2): return 'n'
	if (j == 3): return 't'
	if (j == 4): return 'e'
	if (j == 5): return 'n'
	if (j == 6): return 't'
	if (j == 7): return '-'
	if (j == 8): return 'l'
	if (j == 9): return 'e'
	if (j == 10): return 'n'
	if (j == 11): return 'g'
	if (j == 12): return 't'
	if (j == 13): return 'h'
	if (j == 14): return ':'
	return 0


# Case-insensitively matches "content-length:" at index i of bytes,
# staying below limit. Returns the index just past the name, or -1 on
# mismatch.
int frame_length_name_end[T](T bytes, int i, int limit):
	int j = 0
	while (frame_length_name_char(j) != 0):
		if (i >= limit): return 0 - 1
		if (frame_char_lower(bytes[i] & 255) != frame_length_name_char(j)): return 0 - 1
		i = i + 1
		j = j + 1
	return i


# Parses the Content-Length value out of the header block bytes[start ..
# header_end). Returns the length, frame_scan_absent() when the header is
# absent or malformed, or frame_scan_too_large() when the value is above
# max_body_bytes (the default limit when that is not positive). The
# digit accumulation is checked against the cap before every multiply,
# so a long run of digits can never wrap around.
int frame_content_length[T](T bytes, int start, int header_end, int max_body_bytes):
	int limit = max_body_bytes
	if (limit <= 0): limit = frame_default_body_limit()
	int i = start
	while (i < header_end):
		int after_name = frame_length_name_end(bytes, i, header_end)
		if (after_name >= 0):
			while ((after_name < header_end) && ((bytes[after_name] & 255) == ' ')):
				after_name = after_name + 1
			int value = 0
			int digits = 0
			while ((after_name < header_end) && ((bytes[after_name] & 255) >= '0') && ((bytes[after_name] & 255) <= '9')):
				int d = (bytes[after_name] & 255) - '0'
				if (value > (limit - d) / 10): return frame_scan_too_large()
				value = value * 10 + d
				digits = digits + 1
				after_name = after_name + 1
			if (digits == 0): return frame_scan_absent()
			return value
		# Skip to the start of the next header line.
		while (i < header_end):
			if ((bytes[i] & 255) == 10):
				i = i + 1
				break
			i = i + 1
	return frame_scan_absent()


# Decides whether bytes[offset .. length) starts with one complete
# message, without changing anything. Returns the index of its body (the
# body's length is then frame_content_length of the header block that
# ends there), frame_scan_absent() when the buffered bytes are
# incomplete, or frame_scan_malformed() / frame_scan_too_large() for a
# header that fails the message. max_header_bytes and max_body_bytes are
# the reader's limits (the defaults when not positive).
int frame_body_start[T](T bytes, int length, int offset, int max_header_bytes, int max_body_bytes):
	int header_end = frame_header_end(bytes, length, offset)
	int header_cap = max_header_bytes
	if (header_cap <= 0): header_cap = frame_default_header_limit()
	if (header_end < 0):
		# Still waiting for the blank line: stop buffering a header
		# block that has already outgrown the cap.
		if (length - offset > header_cap): return frame_scan_too_large()
		return frame_scan_absent()
	if (header_end - offset > header_cap): return frame_scan_too_large()

	int body_length = frame_content_length(bytes, offset, header_end, max_body_bytes)
	if (body_length == frame_scan_too_large()): return body_length
	if (body_length < 0): return frame_scan_malformed()

	if (length - header_end < body_length): return frame_scan_absent()
	return header_end
