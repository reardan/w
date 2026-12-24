# Checked .xz and .lzma decoding (libs/standard/compression/xz_checked.w
# over the shared decoder xz_scan.w), compiled under --safe by
# tests/safe_xz_runtime_test.w and under every optimization
# configuration by tests/safe_opt_diff_test.w. A failed check prints its
# number and exits 1.
#
# The libraries under test contain no unsafe: block. This program has
# two of its own, both reading the debug allocator's live count, and
# imports tests/safe_xz_corpus.w, whose three hold the corpus's string
# literals.
import lib.safe
import lib.safe_vector
import lib.safe_buffer
import lib.memory_debug
import libs.extras.compress.crc32_scan
import libs.standard.compression.xz_checked
import tests.safe_xz_corpus


own WBuffer[byte]* input_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while (1):
		int next = xz_corpus_byte(which, i)
		if (next < 0): break
		buffer_push[byte](out, cast(byte, next))
		i = i + 1
	return out


# The corpus's digest of an output.
int digest_of(ref byte[] bytes):
	int digest = 0
	for i in range(bytes.length): digest = (digest * 31 + (bytes[i] & 255)) & 0xffffff
	return digest


own xz_decoded* decode(ref byte[] data, int max_output, int mode):
	if (mode == xz_mode_xz()): return xz_decompress_bytes(data, max_output)
	if (mode == xz_mode_alone()): return lzma_alone_decompress_bytes(data, max_output)
	return lzma_decompress_bytes(data, max_output)


int output_length(ref xz_decoded* decoded):
	ref WByteString* bytes = decoded.bytes
	return byte_string_length(bytes)


# 1 when a result is what a failed decode must return: an xz error code
# and no bytes.
int is_clean_failure(ref xz_decoded* decoded):
	if (decoded.error < xz_format_error() || decoded.error > xz_too_large_error()): return 0
	return output_length(decoded) == 0


# 1 when a successful result is the output the corpus gives for input
# `which`.
int is_expected(ref xz_decoded* decoded, int which):
	if (decoded.error != 0): return 0
	ref WByteString* bytes = decoded.bytes
	ref byte[] view = byte_string_view(bytes)
	if (view.length != xz_corpus_length(which)): return 0
	return digest_of(view) == xz_corpus_digest(which)


# Every input in its own format, against its entry.
int corpus():
	for which in range(xz_corpus_count()):
		own WBuffer[byte]* input = input_bytes(which)
		own xz_decoded* decoded = decode(buffer_view[byte](input), 0, xz_corpus_mode(which))
		int expected = xz_corpus_error(which)
		if (decoded.error != expected): return 10000 + which
		if (expected != 0):
			if (is_clean_failure(decoded) == 0): return 11000 + which
		else if (is_expected(decoded, which) == 0): return 12000 + which
	return 0


# Every input in the two formats that are not its own: a clean error or
# an output. An .xz stream is not a .lzma stream, and the other way
# round; detection finds an .xz stream, and a .lzma stream liblzma
# would have written. Inputs 3 and 29 are the small text as .xz and as
# .lzma.
int formats():
	for which in range(xz_corpus_count()):
		if (xz_corpus_length(which) > 100000): continue
		own WBuffer[byte]* input = input_bytes(which)
		ref byte[] data = buffer_view[byte](input)
		for mode in range(1, 4):
			if (mode == xz_corpus_mode(which)): continue
			own xz_decoded* decoded = decode(data, 0, mode)
			if (decoded.error != 0 && is_clean_failure(decoded) == 0): return 20000 + which
			if (which == 3 || which == 29):
				if (mode == xz_mode_auto()):
					if (is_expected(decoded, which) == 0): return 21000 + which
				else if (decoded.error != xz_format_error()): return 22000 + which
	return 0


# A cut input is a clean error or, where the cut fell between streams
# or in bytes that were being ignored, an output. Input 3, one .xz
# stream, is cut at every byte and is truncated at each. The others are
# cut at every third byte, those over 300 bytes in seven places, and
# those with more than 100000 bytes of output not at all;
# tests/safe_xz_diff_test.w cuts every one at every byte.
int prefixes():
	for which in range(xz_corpus_valid()):
		if (xz_corpus_length(which) > 100000): continue
		own WBuffer[byte]* whole = input_bytes(which)
		ref byte[] bytes = buffer_view[byte](whole)
		int mode = xz_corpus_mode(which)
		int step = 3
		if (which == 3): step = 1
		if (bytes.length > 300): step = bytes.length / 7 + 1
		int cut = 0
		while (cut < bytes.length):
			own xz_decoded* decoded = decode(bytes[0:cut], 0, mode)
			if (decoded.error != 0):
				if (is_clean_failure(decoded) == 0): return 30000 + which
			if (which == 3 && decoded.error != xz_truncated_error()): return 31000 + cut
			cut = cut + step
	return 0


# Single-bit flips: every bit of the empty .xz stream (input 0) and of
# the small text with its CRC-64 (input 3), each of which must fail,
# and every bit of the small .lzma stream (input 29), which has no
# check, so that a flip is an error or some output under the cap.
int corruptions():
	for round in range(3):
		int which = 0
		if (round == 1): which = 3
		if (round == 2): which = 29
		own WBuffer[byte]* damaged = input_bytes(which)
		int mode = xz_corpus_mode(which)
		int length = buffer_length[byte](damaged)
		for bit in range(length * 8):
			int at = bit >> 3
			int original = buffer_get[byte](damaged, at) & 255
			buffer_set[byte](damaged, at, cast(byte, original ^ (1 << (bit & 7))))
			own xz_decoded* decoded = decode(buffer_view[byte](damaged), 20000, mode)
			if (decoded.error != 0 && is_clean_failure(decoded) == 0): return 40000 + which
			if (round < 2 && decoded.error == 0): return 41000 + which
			if (output_length(decoded) > 20000): return 42000 + which
			buffer_set[byte](damaged, at, cast(byte, original))
	return 0


int limit_check(int which, int max_output, int expected):
	own WBuffer[byte]* input = input_bytes(which)
	own xz_decoded* decoded = decode(buffer_view[byte](input), max_output, xz_corpus_mode(which))
	if (decoded.error != expected): return 1
	if (expected != 0): return is_clean_failure(decoded) == 0
	return is_expected(decoded, which) == 0


# The output cap fails an input before the bytes past it are written.
# `text` is one small .xz stream, `zeros` a million zero bytes in LZMA2
# chunks, `alone` 50000 bytes in a .lzma stream that ends with an end
# marker, `known` the small text in one with a known size.
int limits(int text, int zeros, int alone, int known):
	int large = xz_too_large_error()
	int length = xz_corpus_length(text)
	if (limit_check(text, length, 0)): return 50001
	if (limit_check(text, length + 1, 0)): return 50002
	if (limit_check(text, length - 1, large)): return 50003
	if (limit_check(text, 1, large)): return 50004
	if (limit_check(zeros, 1000000, 0)): return 50005
	if (limit_check(zeros, 999999, large)): return 50006
	if (limit_check(zeros, 4096, large)): return 50007
	if (limit_check(alone, 50000, 0)): return 50008
	if (limit_check(alone, 49999, large)): return 50009
	if (limit_check(alone, 100, large)): return 50010
	length = xz_corpus_length(known)
	if (limit_check(known, length, 0)): return 50011
	if (limit_check(known, length - 1, large)): return 50012
	return 0


# ---- streams built here ------------------------------------------------

void push_le32(refmut WBuffer[byte]* out, int value):
	for k in range(4): buffer_push[byte](out, cast(byte, (value >> (8 * k)) & 255))


void push_vli(refmut WBuffer[byte]* out, int value):
	while (value >= 128):
		buffer_push[byte](out, cast(byte, (value & 127) | 128))
		value = value >> 7
	buffer_push[byte](out, cast(byte, value))


# Appends the CRC-32 of out[start ..) to out.
void push_crc(refmut WBuffer[byte]* out, ref int[] table, int start):
	int length = buffer_length[byte](out)
	int crc = crc32_run(table, 0, buffer_view[byte](out), start, length - start)
	push_le32(out, crc)


# Byte i of the payload: an LCG, so that nothing in it compresses.
int payload_next(int x):
	return (x * 1103515245 + 12345) & 2147483647


# An .xz stream with a CRC-32 check whose one block holds `size`
# payload bytes in stored LZMA2 chunks of at most `chunk` bytes.
own WBuffer[byte]* stored_stream(ref int[] table, int size, int chunk):
	own WBuffer[byte]* out = buffer_new[byte]()
	# Stream header: the magic, the flags and their CRC-32.
	buffer_push[byte](out, cast(byte, 253))
	buffer_push[byte](out, cast(byte, 55))
	buffer_push[byte](out, cast(byte, 122))
	buffer_push[byte](out, cast(byte, 88))
	buffer_push[byte](out, cast(byte, 90))
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 1))
	push_crc(out, table, 6)
	# Block header: 12 bytes, one filter, LZMA2 with one property byte.
	int block_start = buffer_length[byte](out)
	buffer_push[byte](out, cast(byte, 2))
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 33))
	buffer_push[byte](out, cast(byte, 1))
	buffer_push[byte](out, cast(byte, 22))
	for i in range(3): buffer_push[byte](out, cast(byte, 0))
	push_crc(out, table, block_start)
	own WBuffer[byte]* plain = buffer_new[byte]()
	int data_start = buffer_length[byte](out)
	int x = 2027
	int done = 0
	while (done < size):
		int count = size - done
		if (count > chunk): count = chunk
		# The first chunk resets the dictionary.
		int control = 2
		if (done == 0): control = 1
		buffer_push[byte](out, cast(byte, control))
		buffer_push[byte](out, cast(byte, ((count - 1) >> 8) & 255))
		buffer_push[byte](out, cast(byte, (count - 1) & 255))
		for i in range(count):
			x = payload_next(x)
			buffer_push[byte](out, cast(byte, (x >> 16) & 255))
			buffer_push[byte](plain, cast(byte, (x >> 16) & 255))
		done = done + count
	buffer_push[byte](out, cast(byte, 0))
	int data_size = buffer_length[byte](out) - data_start
	while (((buffer_length[byte](out) - data_start) & 3) != 0): buffer_push[byte](out, cast(byte, 0))
	int check = crc32_run(table, 0, buffer_view[byte](plain), 0, size)
	push_le32(out, check)
	# Index: one record, padded, with its CRC-32.
	int index_start = buffer_length[byte](out)
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 1))
	push_vli(out, 12 + data_size + 4)
	push_vli(out, size)
	while (((buffer_length[byte](out) - index_start) & 3) != 0): buffer_push[byte](out, cast(byte, 0))
	push_crc(out, table, index_start)
	int index_size = buffer_length[byte](out) - index_start
	# Footer: CRC-32, backward size, flags, "YZ".
	int footer = buffer_length[byte](out)
	push_le32(out, 0)
	push_le32(out, index_size / 4 - 1)
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 1))
	int crc = crc32_run(table, 0, buffer_view[byte](out), footer + 4, 6)
	for k in range(4): buffer_set[byte](out, footer + k, cast(byte, (crc >> (8 * k)) & 255))
	buffer_push[byte](out, cast(byte, 89))
	buffer_push[byte](out, cast(byte, 90))
	return out


# 1 when a result is the payload of stored_stream(size).
int is_payload(ref xz_decoded* decoded, int size):
	if (decoded.error != 0): return 0
	ref WByteString* bytes = decoded.bytes
	ref byte[] view = byte_string_view(bytes)
	if (view.length != size): return 0
	int x = 2027
	for i in range(size):
		x = payload_next(x)
		if ((view[i] & 255) != ((x >> 16) & 255)): return 0
	return 1


# Streams of stored chunks built here: 200000 bytes in chunks of the
# largest size, which grows the output many times over, and sizes at
# the edges of a chunk. Then one payload byte changed (the check must
# fail), and a chunk's size field raised (it then runs into the bytes
# after it, which are no chunk).
int built():
	int[256] crc_table
	refmut int[] filling = crc_table
	crc32_fill(filling)
	ref int[] table = crc_table
	for round in range(5):
		int size = 200000
		int chunk = 65536
		if (round == 1): size = 65536
		if (round == 2): size = 65537
		if (round == 3):
			size = 3000
			chunk = 7
		if (round == 4): size = 1
		own WBuffer[byte]* stream = stored_stream(table, size, chunk)
		own xz_decoded* decoded = xz_decompress_bytes(buffer_view[byte](stream), 0)
		if (is_payload(decoded, size) == 0): return 60000 + round
		own xz_decoded* detected = lzma_decompress_bytes(buffer_view[byte](stream), size)
		if (is_payload(detected, size) == 0): return 60010 + round
		own xz_decoded* capped = xz_decompress_bytes(buffer_view[byte](stream), size - 1)
		if (size > 1 && capped.error != xz_too_large_error()): return 60020 + round
	own WBuffer[byte]* stream = stored_stream(table, 5000, 65536)
	# 24 bytes of headers and 3 of chunk header come before the payload.
	int at = 24 + 3 + 2500
	int original = buffer_get[byte](stream, at) & 255
	buffer_set[byte](stream, at, cast(byte, original ^ 4))
	own xz_decoded* changed = xz_decompress_bytes(buffer_view[byte](stream), 0)
	if (changed.error != xz_check_error() || is_clean_failure(changed) == 0): return 60031
	buffer_set[byte](stream, at, cast(byte, original))
	buffer_set[byte](stream, 24 + 1, cast(byte, 255))
	own xz_decoded* longer = xz_decompress_bytes(buffer_view[byte](stream), 0)
	if (longer.error != xz_truncated_error() || is_clean_failure(longer) == 0): return 60032
	return 0


# The first corpus entry with this output length.
int entry_of_length(int length):
	for which in range(xz_corpus_count()):
		if (xz_corpus_length(which) == length): return which
	return 0 - 1


int exercise():
	int result = corpus()
	if (result): return result
	result = formats()
	if (result): return result
	result = prefixes()
	if (result): return result
	result = corruptions()
	if (result): return result
	int text = 3
	int zeros = entry_of_length(1000000)
	int alone = entry_of_length(50000)
	int known = 31
	if (xz_corpus_length(text) != 90 || zeros < 0 || alone < 0): return 50000
	if (xz_corpus_mode(alone) != xz_mode_auto() || xz_corpus_mode(known) != xz_mode_alone()): return 50000
	result = limits(text, zeros, alone, known)
	if (result): return result
	return built()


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
