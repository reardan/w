# Content-Length framing for programs compiled under --safe: frame_stream
# reads framed messages from a descriptor and frame_send writes one. This
# is the checked counterpart of lib/framing.w's raw-pointer API, and
# contains no unsafe: block (docs/projects/safe_mode_adoption.md).
#
#   Content-Length: <N>\r\n
#   [other headers are ignored]\r\n
#   \r\n
#   <N body bytes>
#
# The header parsers are the ones lib/framing.w uses (lib/framing_scan.w),
# instantiated here with a borrowed `ref byte[]` view of the buffered
# bytes. Storage is an audited WBuffer[byte], descriptor I/O goes through
# lib/safe_foreign.w, and a message body is handed back as an owned
# WByteString.
#
# Limits (fail closed), as in lib/framing.w: a header block longer than
# the stream's max_header_bytes (frame_default_header_limit) without its
# blank terminator line, or a Content-Length above its max_body_bytes
# (frame_default_body_limit, change it with frame_stream_set_max_body),
# sets the error to frame_too_large_error instead of buffering without
# bound; any other malformed header sets frame_malformed_error. Both are
# non-zero.
import lib.safe_vector
import lib.safe_buffer
import lib.safe_foreign
import lib.framing_scan


# A buffered reader of framed messages. lib/framing.w's frame_reader
# keeps its own raw buffer because unchecked callers read its fields;
# both use the parsers in lib/framing_scan.w.
struct frame_stream:
	int fd
	own WBuffer[byte]* buffer
	int offset
	int error
	int max_body_bytes
	int max_header_bytes


own frame_stream* frame_stream_new(int fd):
	return new frame_stream(fd, buffer_new[byte](), 0, 0, frame_default_body_limit(), frame_default_header_limit())


# Sets the largest Content-Length s accepts; a bigger one fails the
# message with frame_too_large_error before any body byte is buffered.
void frame_stream_set_max_body(refmut frame_stream* s, int max_body_bytes):
	s.max_body_bytes = max_body_bytes


# 0, or the frame_*_error that failed the stream.
int frame_stream_error(ref frame_stream* s):
	return s.error


# Drops consumed bytes and reads more from the descriptor. Returns bytes
# read (0 on EOF) or a negative errno.
int frame_stream_fill(refmut frame_stream* s):
	refmut WBuffer[byte]* buffer = s.buffer
	if (s.offset > 0):
		refmut byte[] bytes = buffer_view_mut[byte](buffer)
		int kept = 0
		while (s.offset + kept < bytes.length):
			bytes[kept] = bytes[s.offset + kept]
			kept = kept + 1
		while (buffer_length[byte](buffer) > kept): buffer_pop[byte](buffer)
		s.offset = 0
	byte[4096] chunk
	int count = foreign_read(s.fd, chunk)
	int i = 0
	while (i < count):
		buffer_push[byte](buffer, chunk[i])
		i = i + 1
	return count


# Extracts one message if it is already fully buffered, without reading
# from the descriptor (useful with non-blocking descriptors and event
# loops). Returns the body, or nothing when the buffered bytes are
# incomplete. A malformed header also sets the stream's error.
optown WByteString* frame_stream_take(refmut frame_stream* s):
	ref WBuffer[byte]* buffer = s.buffer
	ref byte[] bytes = buffer_view[byte](buffer)
	int body_start = frame_body_start(bytes, bytes.length, s.offset, s.max_header_bytes, s.max_body_bytes)
	if (body_start == frame_scan_too_large()):
		s.error = frame_too_large_error()
		return 0
	if (body_start == frame_scan_malformed()):
		s.error = frame_malformed_error()
		return 0
	if (body_start < 0): return 0
	int body_length = frame_content_length(bytes, s.offset, body_start, s.max_body_bytes)
	ref byte[] body = bytes[body_start : body_start + body_length]
	own WByteString* message = byte_string_from(body)
	s.offset = body_start + body_length
	return message


# Reads one framed message, blocking until it is complete. Returns
# nothing on clean EOF or on error; a malformed header or truncated
# stream also sets the stream's error (frame_*_error).
optown WByteString* frame_stream_read(refmut frame_stream* s):
	optown WByteString* body = frame_stream_take(s)
	while (body == 0):
		if (s.error): return 0
		int count = frame_stream_fill(s)
		if (count < 0):
			s.error = frame_malformed_error()
			return 0
		if (count == 0):
			# EOF: clean if nothing was buffered, truncated otherwise.
			ref WBuffer[byte]* buffer = s.buffer
			if (s.offset < buffer_length[byte](buffer)): s.error = frame_malformed_error()
			return 0
		body = frame_stream_take(s)
	return body


# Writes all of bytes, retrying on short writes. Returns the number of
# bytes written (bytes.length unless a write returned 0), or a negative
# errno on failure.
int frame_write_all(int fd, ref byte[] bytes):
	int total = 0
	while (total < bytes.length):
		ref byte[] rest = bytes[total:]
		int written = foreign_write(fd, rest)
		if (written < 0): return written
		if (written == 0): return total
		total = total + written
	return total


# Writes "Content-Length: N\r\n\r\n" followed by the body. Returns the
# total bytes written or a negative errno.
int frame_send(int fd, ref byte[] body):
	# "Content-Length: " (16 bytes), at most 20 digits, "\r\n\r\n".
	byte[40] header
	header[0] = cast(byte, 'C')
	header[1] = cast(byte, 'o')
	header[2] = cast(byte, 'n')
	header[3] = cast(byte, 't')
	header[4] = cast(byte, 'e')
	header[5] = cast(byte, 'n')
	header[6] = cast(byte, 't')
	header[7] = cast(byte, '-')
	header[8] = cast(byte, 'L')
	header[9] = cast(byte, 'e')
	header[10] = cast(byte, 'n')
	header[11] = cast(byte, 'g')
	header[12] = cast(byte, 't')
	header[13] = cast(byte, 'h')
	header[14] = cast(byte, ':')
	header[15] = cast(byte, ' ')
	int digits = 1
	int rest = body.length / 10
	while (rest > 0):
		digits = digits + 1
		rest = rest / 10
	int value = body.length
	int at = 16 + digits
	while (at > 16):
		at = at - 1
		header[at] = cast(byte, '0' + value % 10)
		value = value / 10
	int header_length = 16 + digits + 4
	header[16 + digits] = cast(byte, 13)
	header[17 + digits] = cast(byte, 10)
	header[18 + digits] = cast(byte, 13)
	header[19 + digits] = cast(byte, 10)
	ref byte[] whole = header
	ref byte[] head = whole[0:header_length]
	int written = frame_write_all(fd, head)
	if (written < header_length):
		if (written < 0): return written
		return 0 - 1
	int body_written = frame_write_all(fd, body)
	if (body_written < 0): return body_written
	return header_length + body_written
