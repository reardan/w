# Checked bzip2 decoding (libs/standard/compression/bzip2_checked.w over
# the shared decoder bzip2_scan.w), compiled under --safe by
# tests/safe_bzip2_runtime_test.w and under every optimization
# configuration by tests/safe_opt_diff_test.w. A failed check prints its
# number and exits 1.
#
# The libraries under test contain no unsafe: block. This program has
# two of its own, both reading the debug allocator's live count, and
# imports tests/safe_bzip2_corpus.w, whose two hold the corpus's string
# literals.
import lib.safe
import lib.safe_vector
import lib.safe_buffer
import lib.memory_debug
import libs.standard.compression.bzip2_checked
import tests.safe_bzip2_corpus


own WBuffer[byte]* input_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while (1):
		int next = bzip2_corpus_byte(which, i)
		if (next < 0): break
		buffer_push[byte](out, cast(byte, next))
		i = i + 1
	return out


# The corpus's digest of an output.
int digest_of(ref byte[] bytes):
	int digest = 0
	for i in range(bytes.length): digest = (digest * 31 + (bytes[i] & 255)) & 0xffffff
	return digest


int output_length(ref bzip2_decoded* decoded):
	ref WByteString* bytes = decoded.bytes
	return byte_string_length(bytes)


# 1 when a result is what a failed decode must return: a bzip2 error
# code and no bytes.
int is_clean_failure(ref bzip2_decoded* decoded):
	if (decoded.error < bzip2_bad_magic_error() || decoded.error > bzip2_eof_error()): return 0
	return output_length(decoded) == 0


# 1 when a successful result is the output the corpus gives for input
# `which`.
int is_expected(ref bzip2_decoded* decoded, int which):
	if (decoded.error != 0): return 0
	ref WByteString* bytes = decoded.bytes
	ref byte[] view = byte_string_view(bytes)
	if (view.length != bzip2_corpus_length(which)): return 0
	return digest_of(view) == bzip2_corpus_digest(which)


int corpus():
	for which in range(bzip2_corpus_count()):
		own WBuffer[byte]* input = input_bytes(which)
		own bzip2_decoded* decoded = bzip2_decompress_bytes(buffer_view[byte](input), 0)
		int expected = bzip2_corpus_error(which)
		if (decoded.error != expected): return 10000 + which
		if (expected != 0):
			if (is_clean_failure(decoded) == 0): return 11000 + which
		else if (is_expected(decoded, which) == 0): return 12000 + which
	return 0


# bzip2_decompress_bytes rebuilt on the incremental reader: each stream
# gets a reader, fed `step` bytes at a time; the bytes a reader leaves
# unused start the next stream. The result must be the one-shot
# decoder's for every input, whole or damaged.
own bzip2_decoded* fed(ref byte[] data, int step):
	own WByteString* out = byte_string_new()
	int pos = 0
	int streams = 0
	while (pos < data.length):
		own bzip2_reader* reader = bzip2_reader_new(0)
		own WByteString* staged = byte_string_new()
		int error = 0
		while (pos < data.length && bzip2_reader_needs_input(reader)):
			int end = pos + step
			if (end > data.length): end = data.length
			own bzip2_decoded* part = bzip2_reader_feed(reader, data[pos:end])
			pos = end
			if (part.error != 0):
				error = part.error
				break
			ref WByteString* bytes = part.bytes
			byte_string_append(staged, byte_string_view(bytes))
		if (error != 0):
			if (streams > 0): break
			return bzip2_failed(error)
		if (bzip2_reader_eof(reader) == 0): return bzip2_failed(bzip2_truncated_error())
		byte_string_append(out, byte_string_view(staged))
		own WByteString* unused = bzip2_reader_unused(reader)
		pos = pos - byte_string_length(unused)
		streams = streams + 1
	return new bzip2_decoded(0, out)


# 1 when two results are the same error, or the same bytes.
int same_result(ref bzip2_decoded* a, ref bzip2_decoded* b):
	if (a.error != b.error): return 0
	ref WByteString* a_bytes = a.bytes
	ref WByteString* b_bytes = b.bytes
	ref byte[] left = byte_string_view(a_bytes)
	ref byte[] right = byte_string_view(b_bytes)
	if (left.length != right.length): return 0
	for i in range(left.length):
		if (left[i] != right[i]): return 0
	return 1


# Every input through the reader in pieces of 1000 bytes, those up to
# 1000 bytes also seven bytes at a time, and those up to 200 a byte at
# a time.
int incremental():
	for which in range(bzip2_corpus_count()):
		own WBuffer[byte]* input = input_bytes(which)
		ref byte[] data = buffer_view[byte](input)
		for round in range(3):
			int step = 1000
			if (round == 1): step = 7
			if (round == 2): step = 1
			if (round == 1 && data.length > 1000): continue
			if (round == 2 && data.length > 200): continue
			own bzip2_decoded* decoded = fed(data, step)
			int expected = bzip2_corpus_error(which)
			if (decoded.error != expected): return 20000 + which
			if (expected != 0):
				if (is_clean_failure(decoded) == 0): return 21000 + which
			else if (is_expected(decoded, which) == 0): return 22000 + which
	return 0


# What a reader says before, at and after the end of a stream, and
# after an error. Input 2 is one small stream.
int reader_states():
	own WBuffer[byte]* input = input_bytes(2)
	ref byte[] data = buffer_view[byte](input)
	own bzip2_reader* reader = bzip2_reader_new(0)
	if (bzip2_reader_eof(reader) != 0 || bzip2_reader_needs_input(reader) != 1): return 30001
	own WByteString* none = bzip2_reader_unused(reader)
	if (byte_string_length(none) != 0): return 30002
	# All but the last byte: no end yet, and nothing unused.
	own bzip2_decoded* most = bzip2_reader_feed(reader, data[0 : data.length - 1])
	if (most.error != 0 || bzip2_reader_eof(reader) != 0 || bzip2_reader_needs_input(reader) != 1): return 30003
	# The last byte and three more.
	own WBuffer[byte]* tail = buffer_new[byte]()
	buffer_push[byte](tail, data[data.length - 1])
	for i in range(3): buffer_push[byte](tail, cast(byte, 65 + i))
	own bzip2_decoded* rest = bzip2_reader_feed(reader, buffer_view[byte](tail))
	if (rest.error != 0 || bzip2_reader_eof(reader) != 1 || bzip2_reader_needs_input(reader) != 0): return 30004
	if (output_length(most) + output_length(rest) != bzip2_corpus_length(2)): return 30005
	own WByteString* unused = bzip2_reader_unused(reader)
	ref byte[] left = byte_string_view(unused)
	if (left.length != 3 || left[0] != 65 || left[2] != 67): return 30006
	# After the end every feed is the end-of-stream error.
	own bzip2_decoded* after = bzip2_reader_feed(reader, data)
	if (after.error != bzip2_eof_error() || is_clean_failure(after) == 0): return 30007
	own bzip2_decoded* again = bzip2_reader_feed(reader, data)
	if (again.error != bzip2_eof_error()): return 30008
	# An error is sticky.
	own bzip2_reader* failing = bzip2_reader_new(0)
	own WBuffer[byte]* junk = buffer_new[byte]()
	for i in range(8): buffer_push[byte](junk, cast(byte, 88))
	own bzip2_decoded* first = bzip2_reader_feed(failing, buffer_view[byte](junk))
	if (first.error != bzip2_bad_magic_error() || is_clean_failure(first) == 0): return 30009
	own bzip2_decoded* second = bzip2_reader_feed(failing, data)
	if (second.error != bzip2_bad_magic_error()): return 30010
	if (bzip2_reader_needs_input(failing) != 0 || bzip2_reader_eof(failing) != 0): return 30011
	return 0


# A cut input is a clean error or, where the cut fell between streams
# or in bytes that were being ignored, an output. Input 2, one stream,
# is cut at every byte and is truncated at each. The others are cut at
# every third byte, those over 300 bytes in five places, and those with
# more than 100000 bytes of output not at all;
# tests/safe_bzip2_diff_test.w cuts every one at every byte.
int prefixes():
	for which in range(bzip2_corpus_count()):
		if (bzip2_corpus_error(which) != 0 || bzip2_corpus_length(which) > 100000): continue
		own WBuffer[byte]* whole = input_bytes(which)
		ref byte[] bytes = buffer_view[byte](whole)
		int step = 3
		if (which == 2): step = 1
		if (bytes.length > 300): step = bytes.length / 5 + 1
		int cut = 0
		while (cut < bytes.length):
			own bzip2_decoded* decoded = bzip2_decompress_bytes(bytes[0:cut], 0)
			if (decoded.error != 0):
				if (is_clean_failure(decoded) == 0): return 40000 + which
			if (which == 2 && cut > 0 && decoded.error != bzip2_truncated_error()): return 41000 + cut
			cut = cut + step
	return 0


# Single-bit flips of two short streams (every bit of the empty one,
# every third bit of the small text), through the one-shot decoder and
# through the reader 16 bytes at a time: a clean error or an output
# from both, and the same one.
int corruptions():
	for which in range(1, 3):
		own WBuffer[byte]* damaged = input_bytes(which)
		int length = buffer_length[byte](damaged)
		for bit in range(length * 8):
			if (which == 2 && bit % 3 != 0): continue
			int at = bit >> 3
			int original = buffer_get[byte](damaged, at) & 255
			buffer_set[byte](damaged, at, cast(byte, original ^ (1 << (bit & 7))))
			ref byte[] data = buffer_view[byte](damaged)
			own bzip2_decoded* decoded = bzip2_decompress_bytes(data, 0)
			if (decoded.error != 0 && is_clean_failure(decoded) == 0): return 50000 + which
			own bzip2_decoded* pieces = fed(data, 16)
			if (same_result(decoded, pieces) == 0): return 51000 + which
			buffer_set[byte](damaged, at, cast(byte, original))
	return 0


int limit_check(int which, int max_output, int expected):
	own WBuffer[byte]* input = input_bytes(which)
	own bzip2_decoded* decoded = bzip2_decompress_bytes(buffer_view[byte](input), max_output)
	if (decoded.error != expected): return 1
	if (expected != 0): return is_clean_failure(decoded) == 0
	return is_expected(decoded, which) == 0


# The output cap fails an input before the bytes past it are written.
# `text` is one small stream, `pair` two streams whose first gives 13
# bytes, `zeros` a million zero bytes.
int limits(int text, int pair, int zeros):
	int large = bzip2_too_large_error()
	int length = bzip2_corpus_length(text)
	if (limit_check(text, length, 0)): return 60001
	if (limit_check(text, length + 1, 0)): return 60002
	if (limit_check(text, length - 1, large)): return 60003
	if (limit_check(text, 1, large)): return 60004
	length = bzip2_corpus_length(pair)
	if (limit_check(pair, length, 0)): return 60005
	if (limit_check(pair, length - 1, large)): return 60006
	# The first stream fills the cap exactly; the second may add nothing.
	if (limit_check(pair, 13, large)): return 60007
	if (limit_check(pair, 12, large)): return 60008
	if (limit_check(zeros, 999999, large)): return 60010
	if (limit_check(zeros, 4096, large)): return 60011
	# The reader's cap is the same check.
	own WBuffer[byte]* input = input_bytes(text)
	own bzip2_reader* reader = bzip2_reader_new(bzip2_corpus_length(text) - 1)
	own bzip2_decoded* decoded = bzip2_reader_feed(reader, buffer_view[byte](input))
	if (decoded.error != large || is_clean_failure(decoded) == 0): return 60012
	return 0


# The first corpus entry with this output length.
int entry_of_length(int length):
	for which in range(bzip2_corpus_count()):
		if (bzip2_corpus_length(which) == length): return which
	return 0 - 1


int exercise():
	int result = corpus()
	if (result): return result
	result = incremental()
	if (result): return result
	result = reader_states()
	if (result): return result
	result = prefixes()
	if (result): return result
	result = corruptions()
	if (result): return result
	int text = 2
	int pair = entry_of_length(26)
	int zeros = entry_of_length(1000000)
	if (bzip2_corpus_length(text) != 59 || pair < 0 || zeros < 0): return 60000
	return limits(text, pair, zeros)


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
