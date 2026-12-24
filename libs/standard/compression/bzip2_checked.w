# bzip2 decoding for programs compiled under --safe: the checked
# counterpart of libs/standard/compression/bzip2.w's bzip2_decompress
# and of its incremental bzip2_decompressor, with no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# The decoder is the one bzip2.w runs (bzip2_scan.w), instantiated here
# with checked slices: every read of the input, every read and write of
# the Huffman tables, the move-to-front list and the BWT array, and
# every output byte is bounds checked.
#
# Error contract: a malformed, truncated or oversized stream is
# reported as one of the bzip2_*_error() codes of bzip2_scan.w, the
# same code bzip2.w reports for the same bytes (its BZIP2_ERR_* values;
# tests/safe_bzip2_diff_test.w compares the two). No input makes the
# decoder trap.
import lib.safe_vector
import lib.safe_buffer
import libs.standard.compression.bzip2_scan


# What a decode produced.
struct bzip2_decoded:
	# 0, or the bzip2_*_error() that failed the input.
	int error
	# The decompressed bytes. Empty on error.
	own WByteString* bytes


own bzip2_decoded* bzip2_failed(int error):
	return new bzip2_decoded(error, byte_string_new())


void bzip2_state_begin(refmut bzip2_state* s, int max_output):
	bzip2_begin(s, max_output)


# Runs one stream's decoder over data[.. in_len] as far as it goes,
# growing the workspace when it asks and moving its output, 4096 bytes
# at a time, to `bytes`. Returns with the stream ended (s.eof), failed
# (s.error) or waiting for input.
void bzip2_drive(refmut bzip2_state* s, ref byte[] data, int in_len, refmut WBuffer[int]* work, refmut WByteString* bytes):
	byte[4096] chunk
	refmut byte[] room = chunk
	while (1):
		int work_size = buffer_length[int](work)
		int asked = bzip2_run(s, data, in_len, buffer_view_mut[int](work), work_size, room, 4096)
		int produced = s.out_len
		if (produced > 0):
			byte_string_append(bytes, room[0:produced])
			s.out_len = 0
		if (asked == 1):
			# Only as much as the decoder asks for: a short stream
			# then costs what it uses, not its declared block size.
			int needed = s.work_needed
			while (work_size < needed):
				buffer_push[int](work, 0)
				work_size = work_size + 1
		else if (asked != 2): return


# Decodes every concatenated bzip2 stream in data, as Python's
# bz2.decompress does: once at least one stream decoded, trailing bytes
# that are not a valid stream are ignored, but a trailing stream that is
# merely cut short is bzip2_truncated_error. max_output <= 0 means
# unbounded; otherwise more output than that is bzip2_too_large_error.
# An empty input decodes to empty output.
own bzip2_decoded* bzip2_decompress_bytes(ref byte[] data, int max_output):
	own WByteString* out = byte_string_new()
	own WBuffer[int]* work = buffer_new[int]()
	int length = data.length
	int pos = 0
	int streams = 0
	while (pos < length):
		own bzip2_state* state = new bzip2_state
		refmut bzip2_state* s = state
		bzip2_state_begin(s, 0)
		if (max_output > 0): s.limit = max_output - byte_string_length(out)
		s.pos = pos
		# A stream after the first may fail and be ignored, so its
		# bytes are kept apart until it has ended.
		own WByteString* staged = byte_string_new()
		if (streams == 0): bzip2_drive(s, data, length, work, out)
		else: bzip2_drive(s, data, length, work, staged)
		int error = s.error
		if (error != 0):
			if ((streams > 0) && (error != bzip2_too_large_error())): break
			return bzip2_failed(error)
		if (s.eof == 0): return bzip2_failed(bzip2_truncated_error())
		if (streams > 0): byte_string_append(out, byte_string_view(staged))
		pos = s.pos
		streams = streams + 1
	return new bzip2_decoded(0, out)


# An incremental decoder of one stream, like Python's
# bz2.BZ2Decompressor: bzip2_reader_feed takes input in any chunking
# and returns the output of what became complete.
struct bzip2_reader:
	own bzip2_state* state
	own WBuffer[int]* work
	# Input fed and not yet consumed.
	own WByteString* input


# A reader for one stream that may produce at most max_output bytes,
# no limit when max_output <= 0.
own bzip2_reader* bzip2_reader_new(int max_output):
	own bzip2_state* state = new bzip2_state
	bzip2_state_begin(state, max_output)
	return new bzip2_reader(state, buffer_new[int](), byte_string_new())


# 1 once the end-of-stream marker has been read.
int bzip2_reader_eof(ref bzip2_reader* reader):
	ref bzip2_state* s = reader.state
	return s.eof


# 1 while more input is required before more output can be produced: 0
# once the stream ended or failed.
int bzip2_reader_needs_input(ref bzip2_reader* reader):
	ref bzip2_state* s = reader.state
	if (s.eof || (s.error != 0)): return 0
	return 1


# The bytes fed after the end-of-stream marker; none before the end.
own WByteString* bzip2_reader_unused(ref bzip2_reader* reader):
	ref bzip2_state* s = reader.state
	own WByteString* unused = byte_string_new()
	if (s.eof == 0): return unused
	ref WByteString* input = reader.input
	ref byte[] bytes = byte_string_view(input)
	byte_string_append(unused, bytes[s.pos:])
	return unused


# Feeds more bytes and returns the output of every block that
# completed. The error is sticky: once a call fails, every later call
# fails with the same code. A call after the end of the stream is
# bzip2_eof_error.
own bzip2_decoded* bzip2_reader_feed(refmut bzip2_reader* reader, ref byte[] data):
	refmut bzip2_state* s = reader.state
	if (s.error != 0): return bzip2_failed(s.error)
	if (s.eof): return bzip2_failed(bzip2_eof_error())
	# The buffered input becomes its unread tail, then the new bytes.
	# A byte string cannot drop its front, so the tail is copied out
	# and back.
	refmut WByteString* input = reader.input
	own WByteString* tail = byte_string_new()
	ref byte[] kept = byte_string_view(input)
	byte_string_append(tail, kept[s.pos:])
	byte_string_clear(input)
	byte_string_append(input, byte_string_view(tail))
	byte_string_append(input, data)
	s.pos = 0
	own WByteString* bytes = byte_string_new()
	ref byte[] buffered = byte_string_view(input)
	bzip2_drive(s, buffered, buffered.length, reader.work, bytes)
	if (s.error != 0): return bzip2_failed(s.error)
	return new bzip2_decoded(0, bytes)
