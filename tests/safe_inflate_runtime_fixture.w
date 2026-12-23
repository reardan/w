# Checked DEFLATE decoding (libs/extras/compress/inflate_checked.w over
# the shared decoder libs/extras/compress/inflate_scan.w), compiled under
# --safe by tests/safe_inflate_runtime_test.w and under every
# optimization configuration by tests/safe_opt_diff_test.w. A failed
# check prints its number and exits 1.
#
# The library under test contains no unsafe: block. This program has two
# of its own, both reading the debug allocator's live count, and imports
# tests/safe_inflate_corpus.w, whose five hold the corpus's string
# literals.
import lib.safe
import lib.safe_vector
import lib.safe_buffer
import lib.memory_debug
import libs.extras.compress.inflate_checked
import tests.safe_inflate_corpus


# The first `limit` bytes of compressed stream `which` (all of it when
# limit is negative).
own WBuffer[byte]* stream_bytes(int which, int limit):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while ((limit < 0) || (i < limit)):
		int next = inflate_corpus_byte(which, i)
		if (next < 0): break
		buffer_push[byte](out, cast(byte, next))
		i = i + 1
	return out


own WBuffer[byte]* window_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while (inflate_corpus_window_byte(which, i) >= 0):
		buffer_push[byte](out, cast(byte, inflate_corpus_window_byte(which, i)))
		i = i + 1
	return out


# 1 when bytes is exactly what stream `which` decodes to.
int plain_matches(ref byte[] bytes, int which):
	int i = 0
	while (i < bytes.length):
		if ((bytes[i] & 255) != inflate_corpus_plain_byte(which, i)): return 0
		i = i + 1
	return inflate_corpus_plain_byte(which, i) < 0


# Decodes stream `which` the way its corpus entry says and compares the
# result with the entry. Returns 0 when it agrees.
int stream_check(int which):
	own WBuffer[byte]* input = stream_bytes(which, 0 - 1)
	int expected = inflate_corpus_error(which)
	if (inflate_corpus_piece(which)):
		own WBuffer[byte]* window = window_bytes(which)
		own inflated* piece = inflate_bytes_window(buffer_view[byte](window), buffer_view[byte](input), 0 - 1)
		if (piece.error != expected): return 1
		ref WByteString* fresh = piece.bytes
		if (plain_matches(byte_string_view(fresh), which) == 0): return 3
		return 0
	own inflated* result = inflate_bytes(buffer_view[byte](input), 0 - 1)
	if (result.error != expected): return 4
	ref WByteString* bytes = result.bytes
	ref byte[] plain = byte_string_view(bytes)
	if (plain_matches(plain, which) == 0): return 6
	if (expected != 0): return 0
	if (result.consumed != buffer_length[byte](input)): return 7
	# The same stream into caller storage of exactly the right size, and
	# into storage one byte short.
	own WBuffer[byte]* storage = buffer_new[byte]()
	for i in range(plain.length): buffer_push[byte](storage, cast(byte, 0))
	int written = inflate_into(buffer_view[byte](input), buffer_view_mut[byte](storage))
	if (written != plain.length): return 8
	if (plain_matches(buffer_view[byte](storage), which) == 0): return 9
	if (plain.length > 0):
		buffer_pop[byte](storage)
		written = inflate_into(buffer_view[byte](input), buffer_view_mut[byte](storage))
		if (written != 0 - inflate_too_large_error()): return 10
		# A cap one byte short fails the same way, and the exact cap
		# does not.
		own inflated* capped = inflate_bytes(buffer_view[byte](input), plain.length - 1)
		if (capped.error != inflate_too_large_error()): return 11
		ref WByteString* none = capped.bytes
		if (byte_string_length(none) != 0): return 12
	own inflated* exact = inflate_bytes(buffer_view[byte](input), plain.length)
	if (exact.error != 0): return 13
	return 0


int corpus():
	for which in range(inflate_corpus_count()):
		int failed = stream_check(which)
		if (failed): return 1000 + which * 20 + failed
	return 0


# Every proper prefix of a well-formed whole stream is a truncated
# stream: a clean inflate_truncated_error, never a trap, and nothing in
# the output.
int prefixes():
	for which in range(inflate_corpus_count()):
		if ((inflate_corpus_error(which) != 0) || inflate_corpus_piece(which)): continue
		own WBuffer[byte]* whole = stream_bytes(which, 0 - 1)
		ref byte[] bytes = buffer_view[byte](whole)
		# The long streams are cut at every eleventh byte.
		int stride = 1
		if (bytes.length > 120): stride = 11
		int cut = 0
		while (cut < bytes.length):
			ref byte[] prefix = bytes[0:cut]
			own inflated* result = inflate_bytes(prefix, 0 - 1)
			if (result.error != inflate_truncated_error()): return 2000 + which
			ref WByteString* output = result.bytes
			if (byte_string_length(output) != 0): return 2100 + which
			if (result.consumed > cut): return 2200 + which
			cut = cut + stride
	return 0


# Every single-bit corruption of the short streams decodes to something
# or fails with an error code: the check is that no bit pattern traps,
# and that the cap holds whatever the stream claims.
int corruptions():
	for which in range(inflate_corpus_count()):
		own WBuffer[byte]* damaged = stream_bytes(which, 0 - 1)
		int length = buffer_length[byte](damaged)
		if (length > 64): continue
		for bit in range(length * 8):
			int at = bit >> 3
			int original = buffer_get[byte](damaged, at) & 255
			buffer_set[byte](damaged, at, cast(byte, original ^ (1 << (bit & 7))))
			own inflated* result = inflate_bytes(buffer_view[byte](damaged), 4096)
			if ((result.error < 0) || (result.error > inflate_too_large_error())): return 3000 + which
			ref WByteString* output = result.bytes
			if (byte_string_length(output) > 4096): return 3100 + which
			if ((result.error != 0) && (byte_string_length(output) != 0)): return 3200 + which
			buffer_set[byte](damaged, at, cast(byte, original))
	return 0


# Two sync-flushed pieces of one stream: the first piece's output is the
# window of the second.
int windows():
	byte[1] nothing
	ref byte[] none = nothing
	own WBuffer[byte]* piece = stream_bytes(34, 0 - 1)
	own inflated* first = inflate_bytes_window(none[0:0], buffer_view[byte](piece), 0 - 1)
	if (first.error != 0): return 1
	ref WByteString* history = first.bytes
	if (plain_matches(byte_string_view(history), 34) == 0): return 2
	own WBuffer[byte]* next = stream_bytes(35, 0 - 1)
	own inflated* second = inflate_bytes_window(byte_string_view(history), buffer_view[byte](next), 0 - 1)
	if (second.error != 0): return 3
	ref WByteString* fresh = second.bytes
	if (plain_matches(byte_string_view(fresh), 35) == 0): return 4
	# Without its window the second piece reaches before the output.
	own inflated* alone = inflate_bytes_window(none[0:0], buffer_view[byte](next), 0 - 1)
	if (alone.error != inflate_bad_distance_error()): return 5
	# A cap on the new bytes fails the piece.
	own inflated* capped = inflate_bytes_window(byte_string_view(history), buffer_view[byte](next), 2)
	if (capped.error != inflate_too_large_error()): return 6
	# Stream 22 is a 3-byte match at distance 1 and then nothing: with
	# a window the match is legal, and the missing end of block fails
	# the piece after the match was copied. Nothing is handed back.
	own WBuffer[byte]* cut = stream_bytes(22, 0 - 1)
	own inflated* failed = inflate_bytes_window(byte_string_view(history), buffer_view[byte](cut), 0 - 1)
	if (failed.error != inflate_truncated_error()): return 7
	ref WByteString* partial = failed.bytes
	if (byte_string_length(partial) != 0): return 8
	return 0


# Appends `count` bits of value to a bit stream, low bit first
# (reversed: high bit first, as Huffman codes are packed). `used` is the
# number of bits already in the last byte of out; returns the new count.
int put_bits(refmut WBuffer[byte]* out, int used, int value, int count, int reversed):
	for i in range(count):
		int bit = (value >> i) & 1
		if (reversed): bit = (value >> (count - 1 - i)) & 1
		if (used == 0): buffer_push[byte](out, cast(byte, 0))
		int last = buffer_length[byte](out) - 1
		int partial = buffer_get[byte](out, last) & 255
		buffer_set[byte](out, last, cast(byte, partial | (bit << used)))
		used = (used + 1) & 7
	return used


# A fixed-code stream built here: `literals` literal bytes, then
# `matches` back-references of length 258 at `distance` (coded as
# distance symbol dsym plus `extra` extra bits), then the end of block.
# The output is several windows long, so the decoder's window slides
# while matches reach across it.
int long_stream(int literals, int matches, int distance, int dsym, int extra):
	own WBuffer[byte]* stream = buffer_new[byte]()
	refmut WBuffer[byte]* packed = stream
	int used = put_bits(packed, 0, 3, 3, 0)
	for i in range(literals): used = put_bits(packed, used, 48 + (i * 7 + (i >> 8)) % 144, 8, 1)
	for i in range(matches):
		# Length symbol 285 (258 bytes, no extra bits): 8-bit code 197.
		used = put_bits(packed, used, 197, 8, 1)
		used = put_bits(packed, used, dsym, 5, 1)
		used = put_bits(packed, used, distance - inflate_dist_base(dsym), extra, 0)
	used = put_bits(packed, used, 0, 7, 1)
	int total = literals + matches * 258
	own inflated* result = inflate_bytes(buffer_view[byte](stream), total)
	if (result.error != 0): return 1
	if (result.consumed != buffer_length[byte](stream)): return 2
	ref WByteString* bytes = result.bytes
	ref byte[] plain = byte_string_view(bytes)
	if (plain.length != total): return 3
	for i in range(literals):
		if ((plain[i] & 255) != (i * 7 + (i >> 8)) % 144): return 4
	for i in range(literals, total):
		if (plain[i] != plain[i - distance]): return 5
	# One byte under the size fails, whichever window it falls in.
	own inflated* capped = inflate_bytes(buffer_view[byte](stream), total - 1)
	if (capped.error != inflate_too_large_error()): return 6
	return 0


int long_streams():
	# Distance 300 (symbol 16: base 257, 7 extra bits).
	int result = long_stream(300, 800, 300, 16, 7)
	if (result): return result
	# The longest distance, 32768 (symbol 29: base 24577, 13 extra
	# bits), from the first position that allows it.
	result = long_stream(32768, 600, 32768, 29, 13)
	if (result): return 10 + result
	# The same distance after the window has slid twice.
	result = long_stream(70000, 3, 32768, 29, 13)
	if (result): return 20 + result
	return 0


int exercise():
	int result = corpus()
	if (result): return result
	result = prefixes()
	if (result): return result
	result = corruptions()
	if (result): return result
	result = windows()
	if (result): return 4000 + result
	result = long_streams()
	if (result): return 5000 + result
	return 0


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
