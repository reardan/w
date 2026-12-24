# Checked Content-Length framing (lib/framing_checked.w over the shared
# parsers in lib/framing_scan.w), compiled under --safe by
# tests/safe_framing_runtime_test.w and under every optimization
# configuration by tests/safe_opt_diff_test.w. A nonzero exit status names
# the failed check.
#
# The library under test contains no unsafe: block. This program has
# five: one holds its string literals (a literal is a raw pointer), two
# open and close a pipe (no audited call creates a descriptor), and two
# read the debug allocator's live count.
import lib.safe_vector
import lib.safe_buffer
import lib.safe_foreign
import lib.memory_debug
import lib.framing_checked


# Byte `index` of test text `which`, or 0 at and past its end.
int wire_char(int which, int index):
	int c = 0
	# unsafe 1 of 5: string literals are raw pointers.
	unsafe:
		char* text = c""
		if which == 1: text = c"Content-Length: 3\x0d\x0a\x0d\x0aabc"
		if which == 2: text = c"X-Trace: 1\x0d\x0acontent-LENGTH:   42\x0d\x0a\x0d\x0a"
		if which == 3: text = c"Content-Length: \x0d\x0a\x0d\x0a"
		if which == 4: text = c"Content-Type: text\x0d\x0a\x0d\x0a"
		if which == 5: text = c"Content-Length: 99999999999999999999999999\x0d\x0a\x0d\x0a"
		if which == 6: text = c"Content-Length: 67108864\x0d\x0a\x0d\x0a"
		if which == 7: text = c"Content-Length: 67108865\x0d\x0a\x0d\x0a"
		if which == 8: text = c"Content-Length: 3\x0d\x0a"
		if which == 9: text = c"Content-Length: 10\x0d\x0a\x0d\x0aabc"
		if which == 10: text = c"Content-Length: x\x0d\x0a\x0d\x0a"
		if which == 11: text = c"Content-Length: 12\x0d\x0a\x0d\x0aabcdefghijkl"
		if which == 12: text = c"Content-Len"
		if which == 13: text = c"gth: 4\x0d\x0a\x0d\x0api"
		if which == 14: text = c"ng"
		if which == 15: text = c"Content-Length: 5\x0d\x0a\x0d\x0ahelloContent-Length: 5\x0d\x0a\x0d\x0aworld"
		if which == 16: text = c"hello"
		if which == 17: text = c"world"
		if which == 18: text = c"ping"
		int i = 0
		while ((i < index) && (text[i] != 0)): i = i + 1
		c = text[i]
	return c


own WByteString* wire_text(int which):
	own WByteString* out = byte_string_new()
	int i = 0
	while (wire_char(which, i) != 0):
		byte_string_push(out, cast(byte, wire_char(which, i)))
		i = i + 1
	return out


int same_bytes(ref byte[] left, ref byte[] right):
	if left.length != right.length: return 0
	for i in range(left.length):
		if left[i] != right[i]: return 0
	return 1


# 1 when message is present and holds exactly test text `which`.
int message_is(optown WByteString* message, int which):
	if message == 0: return 0
	own WByteString* present = message
	own WByteString* expected = wire_text(which)
	return same_bytes(byte_string_view(present), byte_string_view(expected))


int message_absent(optown WByteString* message):
	if message == 0: return 1
	return 0


# The parsers, instantiated with a checked view.
int scan_cases():
	own WByteString* one = wire_text(1)
	ref byte[] bytes = byte_string_view(one)
	if frame_header_end(bytes, bytes.length, 0) != 21: return 1
	if frame_header_end(bytes, bytes.length, 18) != -1: return 2
	if frame_header_end(bytes, 20, 0) != -1: return 3
	if frame_content_length(bytes, 0, 21, 0) != 3: return 4
	if frame_body_start(bytes, bytes.length, 0, 0, 0) != 21: return 5
	# The body is one byte short of what the header promises.
	if frame_body_start(bytes, bytes.length - 1, 0, 0, 0) != frame_scan_absent(): return 6
	# A header block above the cap, complete or not.
	if frame_body_start(bytes, bytes.length, 0, 20, 0) != frame_scan_too_large(): return 7
	if frame_body_start(bytes, 19, 0, 18, 0) != frame_scan_too_large(): return 8
	if frame_body_start(bytes, 19, 0, 19, 0) != frame_scan_absent(): return 9

	own WByteString* two = wire_text(2)
	ref byte[] later = byte_string_view(two)
	int end = frame_header_end(later, later.length, 0)
	if end != later.length: return 12
	if frame_content_length(later, 0, end, 0) != 42: return 13
	# A body above the cap, and exactly at it.
	if frame_content_length(later, 0, end, 41) != frame_scan_too_large(): return 10
	if frame_content_length(later, 0, end, 42) != 42: return 11
	if frame_length_name_end(later, 12, end) != 27: return 14
	if frame_length_name_end(later, 0, end) != -1: return 15
	# The name does not fit below the limit.
	if frame_length_name_end(later, 12, 26) != -1: return 16

	own WByteString* empty_value = wire_text(3)
	ref byte[] no_digits = byte_string_view(empty_value)
	if frame_content_length(no_digits, 0, no_digits.length, 0) != frame_scan_absent(): return 17
	if frame_body_start(no_digits, no_digits.length, 0, 0, 0) != frame_scan_malformed(): return 18

	own WByteString* other_header = wire_text(4)
	ref byte[] no_length = byte_string_view(other_header)
	if frame_content_length(no_length, 0, no_length.length, 0) != frame_scan_absent(): return 19
	if frame_body_start(no_length, no_length.length, 0, 0, 0) != frame_scan_malformed(): return 20

	# A digit run that would wrap the accumulator, and the default cap.
	own WByteString* huge = wire_text(5)
	ref byte[] huge_bytes = byte_string_view(huge)
	if frame_content_length(huge_bytes, 0, huge_bytes.length, 0) != frame_scan_too_large(): return 21
	own WByteString* at_cap = wire_text(6)
	ref byte[] at_cap_bytes = byte_string_view(at_cap)
	if frame_content_length(at_cap_bytes, 0, at_cap_bytes.length, 0) != frame_default_body_limit(): return 22
	if frame_content_length(at_cap_bytes, 0, at_cap_bytes.length, -5) != 67108864: return 23
	own WByteString* over_cap = wire_text(7)
	ref byte[] over_cap_bytes = byte_string_view(over_cap)
	if frame_content_length(over_cap_bytes, 0, over_cap_bytes.length, 0) != frame_scan_too_large(): return 24

	own WByteString* unterminated = wire_text(8)
	ref byte[] open_header = byte_string_view(unterminated)
	if frame_body_start(open_header, open_header.length, 0, 0, 0) != frame_scan_absent(): return 25
	if frame_char_lower('Q') != 'q' || frame_char_lower('q') != 'q' || frame_char_lower('[') != '[': return 26
	return 0


# Descriptors of a new pipe: the read end, and the write end shifted
# left 16 bits. Negative on failure.
int pipe_open():
	int32[2] ends
	int status = 0
	# unsafe 2 of 5: no audited call creates a descriptor.
	unsafe:
		status = pipe(cast(int*, &ends[0]))
	if status < 0: return status
	if ends[0] > 65535 || ends[1] > 32767: return -1
	return ends[0] | (ends[1] << 16)


void descriptor_close(int descriptor):
	# unsafe 3 of 5: close is a raw runtime call.
	unsafe:
		close(descriptor)


int send_text(int descriptor, int which):
	own WByteString* text = wire_text(which)
	return frame_write_all(descriptor, byte_string_view(text))


# Three messages written by frame_send, read back by frame_stream_read:
# a short body, an empty body, and a 10,000-byte body holding every byte
# value (NUL included) that takes several 4,096-byte fills.
int round_trip():
	int both = pipe_open()
	if both < 0: return 30
	int reader = both & 65535
	int writer = both >> 16
	own WByteString* hello = wire_text(16)
	if frame_send(writer, byte_string_view(hello)) != 26: return 31
	own WByteString* nothing = byte_string_new()
	if frame_send(writer, byte_string_view(nothing)) != 21: return 32
	own WByteString* large = byte_string_new()
	for i in range(10000): byte_string_push(large, cast(byte, i % 256))
	if frame_send(writer, byte_string_view(large)) != 25 + 10000: return 33
	descriptor_close(writer)

	own frame_stream* stream = frame_stream_new(reader)
	if message_is(frame_stream_read(stream), 16) == 0: return 34
	optown WByteString* second = frame_stream_read(stream)
	if second == 0: return 35
	own WByteString* empty = second
	if byte_string_length(empty) != 0: return 36
	optown WByteString* third = frame_stream_read(stream)
	if third == 0: return 37
	own WByteString* body = third
	if same_bytes(byte_string_view(body), byte_string_view(large)) == 0: return 38
	if frame_stream_error(stream) != 0: return 39
	# Clean EOF afterwards, twice.
	if message_absent(frame_stream_read(stream)) == 0: return 40
	if message_absent(frame_stream_read(stream)) == 0: return 41
	if frame_stream_error(stream) != 0: return 42
	descriptor_close(reader)
	return 0


# The error a stream reports after reading test text `which`, with
# max_body as its body limit when positive. -1 when a message arrived.
int read_error(int which, int max_body):
	int both = pipe_open()
	if both < 0: return -2
	int reader = both & 65535
	int writer = both >> 16
	int sent = send_text(writer, which)
	descriptor_close(writer)
	own frame_stream* stream = frame_stream_new(reader)
	if max_body > 0: frame_stream_set_max_body(stream, max_body)
	int arrived = 1 - message_absent(frame_stream_read(stream))
	int error = frame_stream_error(stream)
	descriptor_close(reader)
	if sent <= 0: return -3
	if arrived: return -1
	return error


# A header block that never ends: 9,000 bytes without a blank line.
int runaway_header():
	int both = pipe_open()
	if both < 0: return -2
	int reader = both & 65535
	int writer = both >> 16
	own WByteString* line = byte_string_new()
	for i in range(9000): byte_string_push(line, cast(byte, 'a'))
	int sent = frame_write_all(writer, byte_string_view(line))
	descriptor_close(writer)
	own frame_stream* stream = frame_stream_new(reader)
	int arrived = 1 - message_absent(frame_stream_read(stream))
	int error = frame_stream_error(stream)
	descriptor_close(reader)
	if sent != 9000 || arrived: return -1
	return error


# A message split across writes, taken without blocking, then two
# messages that arrive in one read.
int incremental():
	int both = pipe_open()
	if both < 0: return 50
	int reader = both & 65535
	int writer = both >> 16
	own frame_stream* stream = frame_stream_new(reader)
	if message_absent(frame_stream_take(stream)) == 0: return 51
	if send_text(writer, 12) != 11: return 52
	if frame_stream_fill(stream) != 11: return 53
	if message_absent(frame_stream_take(stream)) == 0: return 54
	if send_text(writer, 13) != 12: return 55
	if frame_stream_fill(stream) != 12: return 56
	if message_absent(frame_stream_take(stream)) == 0: return 57
	if send_text(writer, 14) != 2: return 58
	if frame_stream_fill(stream) != 2: return 59
	if message_is(frame_stream_take(stream), 18) == 0: return 60
	if frame_stream_error(stream) != 0: return 61

	if send_text(writer, 15) != 52: return 62
	descriptor_close(writer)
	if frame_stream_fill(stream) != 52: return 63
	if message_is(frame_stream_take(stream), 16) == 0: return 64
	if message_is(frame_stream_take(stream), 17) == 0: return 65
	if message_absent(frame_stream_take(stream)) == 0: return 66
	if frame_stream_fill(stream) != 0: return 67
	if frame_stream_error(stream) != 0: return 68
	descriptor_close(reader)
	return 0


int exercise():
	for round in range(3):
		int scanned = scan_cases()
		if scanned: return scanned
		int tripped = round_trip()
		if tripped: return tripped
		int stepped = incremental()
		if stepped: return stepped
		# One whole message is not an error.
		if read_error(1, 0) != -1: return 70
		# Truncated body, then EOF.
		if read_error(9, 0) != frame_malformed_error(): return 71
		if read_error(10, 0) != frame_malformed_error(): return 72
		if read_error(4, 0) != frame_malformed_error(): return 73
		# A body one byte above the stream's limit, and exactly at it.
		if read_error(11, 11) != frame_too_large_error(): return 74
		if read_error(11, 12) != -1: return 75
		if read_error(5, 0) != frame_too_large_error(): return 76
		if read_error(7, 0) != frame_too_large_error(): return 77
		# A header cut off by EOF.
		if read_error(8, 0) != frame_malformed_error(): return 78
		if runaway_header() != frame_too_large_error(): return 79
		# Descriptor errors: a failed read fails the stream, a failed
		# write returns the error.
		own frame_stream* closed = frame_stream_new(-1)
		if message_absent(frame_stream_read(closed)) == 0: return 80
		if frame_stream_error(closed) != frame_malformed_error(): return 81
		own WByteString* hello = wire_text(16)
		if frame_send(-1, byte_string_view(hello)) >= 0: return 82
	return 0


int live_allocations():
	int live = 0
	# unsafe 4 of 5 (and 5 of 5 in main): the debug allocator's entry
	# points are raw runtime calls.
	unsafe:
		live = debug_alloc_report_leaks()
	return live


int main():
	unsafe:
		malloc_force_debug_mode()
	int before = live_allocations()
	int result = exercise()
	if result: return result
	return live_allocations() - before
