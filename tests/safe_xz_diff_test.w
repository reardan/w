# wbuild: x64
# wbuild: timeout=900000
# wbuild: deps=tests/safe_xz_tool.w
# The checked .xz and .lzma decoder against the unchecked one (issue
# #933, unit A4e). libs/standard/compression/xz.w and xz_checked.w run
# the same decoder (xz_scan.w), one instantiated with char* and int*
# and one with checked slices; the buffers and the entry points around
# it exist twice. This program is compiled in default mode and holds
# both: the legacy side is ordinary unchecked code, the checked_*
# functions use checked types and are therefore checked without --safe,
# and the bridge_* functions between them pass one scalar at a time.
#
# For every input below the two decoders must agree on the error code
# and on every output byte, in the format given (.xz only, .lzma only,
# or detected per stream). A checked decoder that trapped where the
# unchecked one reports an error would end this program, so reaching
# the summary line is the check that no input traps:
#
#   - every input of tests/safe_xz_corpus.w in each of the three
#     formats, in its own also against its expected result and under
#     output caps at, just below and far below its output's length;
#   - every prefix of every corpus input (a dozen prefixes of the four
#     that decode megabytes);
#   - every single-bit flip of every input up to 150 bytes, and random
#     ones of the longer inputs;
#   - every byte of every input up to 300 bytes replaced by 0x00, 0x7F,
#     0x80 and 0xFF, which makes every length field (chunk sizes,
#     multibyte integers, the .lzma header's sizes, the index, the
#     backward size) small, large and over-long in turn, and random
#     bytes of the longer inputs replaced;
#   - the eight size bytes and the four dictionary size bytes of each
#     .lzma header replaced by extreme values, with and without a cap;
#   - random pairs of corpus inputs joined, with and without stream
#     padding between them, which puts every kind of broken stream
#     after a good one and in front of one;
#   - streams of stored chunks built here, up to 200000 random bytes.
#
# It also compares libs/standard/crypto/sha256_scan.w, the SHA-256 the
# decoder verifies a block's check with, in both instantiations with
# lib/sha256.w.
#
# Run as `safe_xz_diff_test decode < file.xz > bytes` it is the
# unchecked half of a speed comparison instead: tests/safe_xz_tool.w is
# the same filter compiled under --safe
# (docs/projects/safe_mode_adoption.md has the numbers). One test
# compiles that tool and pipes an input through both.
import lib.lib
import lib.assert
import lib.process
import lib.stream
import lib.sha256
import lib.safe_vector
import lib.safe_buffer
import structures.string
import libs.extras.compress.crc32
import libs.standard.compression.xz
import libs.standard.compression.xz_checked
import tests.safe_xz_corpus


# What the bridge carries: the input the unchecked side set up, the
# unchecked decoder's bytes, and counts of what did not match.
char* diff_input
int diff_input_length
char* diff_bytes
int diff_bytes_length
int diff_error
int diff_length
int diff_mismatches
int diff_compared


int diff_random_state

int diff_random():
	# xorshift32 on the low 31 bits.
	int x = diff_random_state
	x = x ^ (x << 13)
	x = x & 0x7fffffff
	x = x ^ (x >> 17)
	x = x ^ (x << 5)
	x = x & 0x7fffffff
	if (x == 0): x = 88172645
	diff_random_state = x
	return x


int bridge_input_byte(int index):
	int value = 0
	unsafe:
		value = diff_input[index] & 255
	return value


# One output byte of the checked decoder, compared on arrival with the
# unchecked decoder's.
void bridge_output_byte(int index, int value):
	unsafe:
		if (index >= diff_bytes_length || (diff_bytes[index] & 255) != value): diff_mismatches = diff_mismatches + 1


void bridge_result(int error, int length):
	unsafe:
		diff_error = error
		diff_length = length


void checked_decode(int input_length, int max_output, int mode):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(input_length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	own xz_decoded* decoded = xz_decode(buffer_view[byte](input), max_output, mode)
	ref WByteString* bytes = decoded.bytes
	ref byte[] view = byte_string_view(bytes)
	for i in range(view.length): bridge_output_byte(i, view[i] & 255)
	bridge_result(decoded.error, view.length)


char* diff_legacy_decode(int max_output, int mode, int* length, int* error):
	if (mode == 1): return xz_decompress(diff_input, diff_input_length, max_output, length, error)
	if (mode == 2): return lzma_alone_decompress(diff_input, diff_input_length, max_output, length, error)
	return lzma_decompress(diff_input, diff_input_length, max_output, length, error)


# Decodes diff_input with both decoders in the given format under the
# given cap and requires the same result. Returns the error code; the
# unchecked decoder's output stays in diff_bytes until the next decode.
int diff_decode_capped(int max_output, int mode):
	if (diff_bytes != 0): free(diff_bytes)
	diff_bytes_length = 0 - 1
	int error = 0 - 1
	diff_bytes = diff_legacy_decode(max_output, mode, &diff_bytes_length, &error)
	if (error != 0):
		assert1(diff_bytes == 0)
		assert_equal(0, diff_bytes_length)
	else:
		assert1(diff_bytes != 0)
		assert_equal(0, diff_bytes[diff_bytes_length])
	diff_mismatches = 0
	checked_decode(diff_input_length, max_output, mode)
	assert_equal(error, diff_error)
	assert_equal(diff_bytes_length, diff_length)
	assert_equal(0, diff_mismatches)
	diff_compared = diff_compared + 1
	return error


int diff_decode(int mode):
	return diff_decode_capped(0, mode)


void diff_set_input(char* data, int length):
	diff_input = data
	diff_input_length = length


int diff_corpus_size(int which):
	int length = 0
	while (xz_corpus_byte(which, length) >= 0): length = length + 1
	return length


# Input `which` of the corpus becomes diff_input, with `extra` spare
# bytes after it; the caller frees it.
void diff_load_extra(int which, int extra):
	int length = diff_corpus_size(which)
	char* data = cast(char*, malloc(length + extra + 1))
	for i in range(length): data[i] = xz_corpus_byte(which, i)
	diff_set_input(data, length)


void diff_load(int which):
	diff_load_extra(which, 0)


void diff_unload():
	free(diff_input)
	diff_input = 0
	diff_input_length = 0


int diff_digest(char* bytes, int length):
	int digest = 0
	for i in range(length): digest = (digest * 31 + (bytes[i] & 255)) & 0xffffff
	return digest


# The output cap of the tests that damage streams. A damaged length can
# make a few bytes of input ask for megabytes of output, and the
# allocator does not merge the blocks such outputs leave behind
# (docs/projects/safe_mode_adoption.md, "Findings outside the
# checker"); no stream damaged under this cap has an output near it.
int diff_damage_cap():
	return 20000


void test_error_codes_and_modes_are_xz_w_s():
	assert_equal(XZ_ERR_FORMAT, xz_format_error())
	assert_equal(XZ_ERR_OPTIONS, xz_options_error())
	assert_equal(XZ_ERR_DATA, xz_data_error())
	assert_equal(XZ_ERR_CHECK, xz_check_error())
	assert_equal(XZ_ERR_TRUNCATED, xz_truncated_error())
	assert_equal(XZ_ERR_TOO_LARGE, xz_too_large_error())
	assert_equal(1, xz_mode_xz())
	assert_equal(2, xz_mode_alone())
	assert_equal(3, xz_mode_auto())


void test_corpus_inputs_agree_and_match_their_entries():
	int outputs = 0
	for which in range(xz_corpus_count()):
		diff_load(which)
		int own_mode = xz_corpus_mode(which)
		for mode in range(1, 4):
			int error = diff_decode(mode)
			if (mode != own_mode): continue
			assert_equal(xz_corpus_error(which), error)
			assert_equal(which < xz_corpus_valid(), error == 0)
			if (error != 0): continue
			outputs = outputs + 1
			int length = xz_corpus_length(which)
			assert_equal(length, diff_bytes_length)
			assert_equal(xz_corpus_digest(which), diff_digest(diff_bytes, diff_bytes_length))
		# Caps around the output's length. An input of one stream
		# fails under a cap below its length; one of several may
		# instead lose the streams that passed the cap (xz.w ignores
		# a later stream that fails with anything but truncation),
		# and both decoders must then lose the same ones.
		int length = xz_corpus_length(which)
		if (length > 0):
			assert_equal(0, diff_decode_capped(length + 1000, own_mode))
			assert_equal(0, diff_decode_capped(length, own_mode))
			if (length > 1):
				diff_decode_capped(length - 1, own_mode)
				diff_decode_capped(1, own_mode)
				if (which < 36):
					# Inputs 0 to 35 are single streams.
					assert_equal(XZ_ERR_TOO_LARGE, diff_decode_capped(length - 1, own_mode))
					assert_equal(XZ_ERR_TOO_LARGE, diff_decode_capped(1, own_mode))
			if (length > 2): diff_decode_capped(length / 2, own_mode)
		diff_unload()
	asserts(c"the corpus must hold streams that decode", outputs > 40)


void test_every_prefix_agrees():
	for which in range(xz_corpus_count()):
		diff_load(which)
		int own_mode = xz_corpus_mode(which)
		int whole = diff_input_length
		int step = 1
		# Each cut of these would decode megabytes again: the inputs
		# with long outputs, and the one long input that fails (the
		# four-megabyte stream with two bytes changed).
		if (xz_corpus_length(which) > 100000): step = whole / 12 + 1
		if (xz_corpus_error(which) != 0 && whole > 600): step = whole / 12 + 1
		int cut = 0
		while (cut < whole):
			diff_input_length = cut
			diff_decode(own_mode)
			if (own_mode != 3): diff_decode(3)
			cut = cut + step
		diff_input_length = whole
		diff_unload()


# An .xz stream has a CRC-32 over each header, the index and the
# footer and, in most of the corpus, a check over each block, so a
# flipped bit is an error unless it falls in bytes that were being
# ignored. A .lzma stream has none: a flip there is an error or other
# output.
void test_bit_flips_agree():
	diff_random_state = 9331
	int tried = 0
	int failed = 0
	for which in range(xz_corpus_count()):
		diff_load(which)
		int own_mode = xz_corpus_mode(which)
		int bits = diff_input_length * 8
		int count = bits
		if (diff_input_length > 150): count = 300
		for trial in range(count):
			int bit = trial
			if (count != bits): bit = diff_random() % bits
			int at = bit >> 3
			int original = diff_input[at]
			diff_input[at] = original ^ (1 << (bit & 7))
			if (diff_decode_capped(diff_damage_cap(), own_mode) != 0): failed = failed + 1
			if ((trial & 3) == 0 && own_mode != 3): diff_decode_capped(diff_damage_cap(), 3)
			tried = tried + 1
			diff_input[at] = original
		diff_unload()
	asserts(c"bits must have been flipped", tried > 60000)
	asserts(c"most flips must fail", failed * 4 > tried * 3)
	asserts(c"some flips must not matter", failed < tried)


int diff_hostile_byte(int which):
	if (which == 0): return 0
	if (which == 1): return 127
	if (which == 2): return 128
	return 255


# Every byte in turn made 0x00, 0x7F, 0x80 and 0xFF: each length field
# of the formats becomes small, large, and (for multibyte integers)
# over-long or unterminated. Without a cap where the input is short
# and its output is: what a damaged length can ask for is then bounded
# by what the input can encode.
void test_replaced_bytes_agree():
	diff_random_state = 4099
	int tried = 0
	for which in range(xz_corpus_count()):
		diff_load(which)
		int own_mode = xz_corpus_mode(which)
		if (diff_input_length <= 300):
			int cap = 0
			if (xz_corpus_length(which) > 100000): cap = diff_damage_cap()
			for at in range(diff_input_length):
				int original = diff_input[at]
				for value in range(4):
					if ((original & 255) == diff_hostile_byte(value)): continue
					diff_input[at] = diff_hostile_byte(value)
					diff_decode_capped(cap, own_mode)
					tried = tried + 1
				diff_input[at] = original
		else:
			for trial in range(250):
				int at = diff_random() % diff_input_length
				int original = diff_input[at]
				diff_input[at] = diff_random() & 255
				if ((trial & 3) == 0): diff_input[at] = diff_hostile_byte(trial >> 2)
				diff_decode_capped(diff_damage_cap(), own_mode)
				tried = tried + 1
				diff_input[at] = original
		diff_unload()
	asserts(c"bytes must have been replaced", tried > 30000)


# One of twelve values for a 64-bit little-endian size field: nothing,
# one, around `near`, around 2^31 and 2^32, and the largest.
void diff_put_size(char* field, int which, int near):
	for i in range(8): field[i] = 0
	int low = 0
	if (which == 1): low = 1
	if (which == 2): low = near - 1
	if (which == 3): low = near + 1
	if (which == 4): low = near * 2
	if (which == 5): low = 65536
	if (which == 6): low = 2147483647
	for i in range(4): field[i] = (low >> (8 * i)) & 255
	# 2^31, 2^32 - 1, 2^32, 2^63 - 1, and all ones but the last byte.
	if (which == 7): field[3] = 128
	if (which == 8):
		for i in range(4): field[i] = 255
	if (which == 9): field[4] = 1
	if (which == 10):
		for i in range(7): field[i] = 255
		field[7] = 127
	if (which == 11):
		for i in range(7): field[i] = 255
		field[7] = 254


# The .lzma header: byte 0 is the properties, 1 to 4 the dictionary
# size, 5 to 12 the uncompressed size. Every corpus input that is one
# .lzma stream gets each extreme size, without a cap, under one near
# the output's length and under a small one, and each dictionary size
# of one bit or of two adjacent bits.
void test_lzma_header_sizes_agree():
	int tried = 0
	char* saved = cast(char*, malloc(13))
	for which in range(xz_corpus_count()):
		int own_mode = xz_corpus_mode(which)
		if (which < 29 || which > 35): continue
		diff_load(which)
		for i in range(13): saved[i] = diff_input[i]
		int near = xz_corpus_length(which)
		for value in range(12):
			diff_put_size(diff_input + 5, value, near)
			for mode in range(2, 4):
				diff_decode_capped(0, mode)
				diff_decode_capped(near + 10, mode)
				diff_decode_capped(7, mode)
				tried = tried + 3
		for i in range(13): diff_input[i] = saved[i]
		for bit in range(32):
			for both in range(2):
				int size = 1 << bit
				if (both && bit > 0): size = size | (1 << (bit - 1))
				for i in range(4): diff_input[1 + i] = (size >> (8 * i)) & 255
				diff_decode(own_mode)
				diff_decode(3)
				tried = tried + 2
		for i in range(13): diff_input[i] = saved[i]
		diff_unload()
	free(saved)
	asserts(c"headers must have been changed", tried > 1000)


# Two corpus inputs, one after the other, with nothing, valid stream
# padding or invalid stream padding between: a second stream after a
# good one (decoded, or ignored when it is broken, or an error when it
# is cut short or the padding is wrong), and anything after a broken
# one.
void test_joined_inputs_agree():
	diff_random_state = 6151
	int count = xz_corpus_count()
	int decoded = 0
	int failed = 0
	for trial in range(2400):
		int first = diff_random() % count
		int second = diff_random() % count
		if (xz_corpus_length(first) > 100000 || xz_corpus_length(second) > 100000): continue
		int padding = diff_random() % 8
		if (padding == 5): padding = 8
		if (padding > 5): padding = 0
		int second_size = diff_corpus_size(second)
		diff_load_extra(first, padding + second_size)
		for i in range(padding): diff_input[diff_input_length + i] = 0
		diff_input_length = diff_input_length + padding
		for i in range(second_size): diff_input[diff_input_length + i] = xz_corpus_byte(second, i)
		diff_input_length = diff_input_length + second_size
		int mode = 1 + trial % 3
		int cap = 0
		if ((trial & 7) == 0): cap = 1 + diff_random() % 200
		int error = diff_decode_capped(cap, mode)
		if (error == 0): decoded = decoded + 1
		else: failed = failed + 1
		diff_unload()
	asserts(c"some joined inputs must decode", decoded > 300)
	asserts(c"some joined inputs must fail", failed > 300)


void diff_put_le32(char* at, int value):
	for i in range(4): at[i] = (value >> (8 * i)) & 255


# An .xz stream with no check whose one block holds `size` bytes of an
# LCG in stored LZMA2 chunks of at most `chunk` bytes; it becomes
# diff_input. Returns the payload, which the caller frees.
char* diff_build_stored(int size, int chunk):
	char* plain = cast(char*, malloc(size + 1))
	int x = 2027
	for i in range(size):
		x = (x * 1103515245 + 12345) & 2147483647
		plain[i] = (x >> 16) & 255
	char* out = cast(char*, malloc(size + (size / chunk + 2) * 3 + 64))
	int n = 0
	out[0] = 253
	out[1] = '7'
	out[2] = 'z'
	out[3] = 'X'
	out[4] = 'Z'
	out[5] = 0
	out[6] = 0
	out[7] = 0
	diff_put_le32(out + 8, crc32_of(out + 6, 2))
	n = 12
	out[n] = 2
	out[n + 1] = 0
	out[n + 2] = 33
	out[n + 3] = 1
	out[n + 4] = 22
	out[n + 5] = 0
	out[n + 6] = 0
	out[n + 7] = 0
	diff_put_le32(out + n + 8, crc32_of(out + n, 8))
	n = n + 12
	int data_start = n
	int done = 0
	while (done < size):
		int count = size - done
		if (count > chunk): count = chunk
		out[n] = 2
		if (done == 0): out[n] = 1
		out[n + 1] = ((count - 1) >> 8) & 255
		out[n + 2] = (count - 1) & 255
		n = n + 3
		for i in range(count): out[n + i] = plain[done + i]
		n = n + count
		done = done + count
	out[n] = 0
	n = n + 1
	int data_size = n - data_start
	while (((n - data_start) & 3) != 0):
		out[n] = 0
		n = n + 1
	int index_start = n
	out[n] = 0
	out[n + 1] = 1
	n = n + 2
	int unpadded = 12 + data_size
	while (unpadded >= 128):
		out[n] = (unpadded & 127) | 128
		unpadded = unpadded >> 7
		n = n + 1
	out[n] = unpadded
	n = n + 1
	int uncompressed = size
	while (uncompressed >= 128):
		out[n] = (uncompressed & 127) | 128
		uncompressed = uncompressed >> 7
		n = n + 1
	out[n] = uncompressed
	n = n + 1
	while (((n - index_start) & 3) != 0):
		out[n] = 0
		n = n + 1
	diff_put_le32(out + n, crc32_of(out + index_start, n - index_start))
	n = n + 4
	diff_put_le32(out + n + 4, (n - index_start) / 4 - 1)
	out[n + 8] = 0
	out[n + 9] = 0
	diff_put_le32(out + n, crc32_of(out + n + 4, 6))
	out[n + 10] = 'Y'
	out[n + 11] = 'Z'
	n = n + 12
	diff_set_input(out, n)
	return plain


# Stored chunks: 200000 bytes in chunks of the largest size, and sizes
# around one chunk and in many small chunks; then each with its chunk
# size fields damaged.
void test_stored_chunk_streams_agree():
	diff_random_state = 7411
	for round in range(5):
		int size = 200000
		int chunk = 65536
		if (round == 1): size = 65536
		if (round == 2): size = 65537
		if (round == 3):
			size = 3000
			chunk = 7
		if (round == 4): size = 1
		char* plain = diff_build_stored(size, chunk)
		for mode in range(1, 4):
			int error = diff_decode(mode)
			if (mode == 2): continue
			assert_equal(0, error)
			assert_equal(size, diff_bytes_length)
			for i in range(size):
				if (diff_bytes[i] != plain[i]): assert1(0)
		assert_equal(0, diff_decode_capped(size, 1))
		if (size > 1): assert_equal(XZ_ERR_TOO_LARGE, diff_decode_capped(size - 1, 1))
		# The first chunk's control byte and size, and bytes anywhere.
		for at in range(24, 27):
			int original = diff_input[at]
			for value in range(4):
				diff_input[at] = diff_hostile_byte(value)
				diff_decode(1)
			diff_input[at] = original
		for trial in range(60):
			int at = diff_random() % diff_input_length
			int original = diff_input[at]
			diff_input[at] = diff_random() & 255
			diff_decode(1)
			diff_input[at] = original
		free(plain)
		diff_unload()


int diff_sha_mismatches

# One digest byte of the checked instantiation against lib/sha256.w's.
void bridge_digest_byte(int index, int value):
	unsafe:
		if ((diff_bytes[index] & 255) != value): diff_sha_mismatches = diff_sha_mismatches + 1


# libs/standard/crypto/sha256_scan.w over checked slices: the digest of
# the first `length` bytes of diff_input, once from offset 0 and once
# as the tail of a longer sequence.
void checked_sha256(int length):
	own WBuffer[byte]* message = buffer_new[byte]()
	for i in range(3): buffer_push[byte](message, cast(byte, 200 + i))
	for i in range(length): buffer_push[byte](message, cast(byte, bridge_input_byte(i)))
	int[140] storage
	refmut int[] w = storage
	sha256_scan_fill(w, 4)
	sha256_scan_run(w, 4, buffer_view[byte](message), 3, length)
	for i in range(32): bridge_digest_byte(i, sha256_scan_digest_byte(w, 4, i))


# SHA-256 has its padding to get wrong: every length from 0 to 300
# crosses each case (a tail under 56 bytes, one from 56 to 63, a whole
# number of blocks), and two long ones.
void test_sha256_scan_is_sha256():
	int longest = 70001
	char* message = cast(char*, malloc(longest))
	int x = 12345
	for i in range(longest):
		x = (x * 1103515245 + 12345) & 2147483647
		message[i] = (x >> 16) & 255
	diff_set_input(message, longest)
	int* w = cast(int*, malloc(sha256_scan_size() * __word_size__))
	sha256_scan_fill(w, 0)
	char* want = cast(char*, malloc(32))
	if (diff_bytes != 0): free(diff_bytes)
	diff_bytes = want
	diff_sha_mismatches = 0
	int tried = 0
	for trial in range(303):
		int length = trial
		if (trial == 301): length = 4096
		if (trial == 302): length = longest
		sha256(message, length, want)
		sha256_scan_run(w, 0, message, 0, length)
		for i in range(32): assert_equal(want[i] & 255, sha256_scan_digest_byte(w, 0, i))
		checked_sha256(length)
		tried = tried + 1
	assert_equal(0, diff_sha_mismatches)
	assert_equal(303, tried)
	# The digest of no bytes, as FIPS 180-4 gives it.
	sha256_scan_run(w, 0, message, 0, 0)
	assert_equal(0xe3, sha256_scan_digest_byte(w, 0, 0))
	assert_equal(0xb0, sha256_scan_digest_byte(w, 0, 1))
	assert_equal(0x55, sha256_scan_digest_byte(w, 0, 31))
	diff_bytes = 0
	free(want)
	free(w)
	free(message)
	diff_set_input(0, 0)
	if (sha256_k_words != 0):
		free(sha256_k_words)
		sha256_k_words = 0


string_builder* diff_read_file(char* path):
	wstream* in = stream_open_read(path)
	if (in == 0):
		print(c"cannot read ")
		println(path)
	assert1(in != 0)
	string_builder* bytes = string_new()
	stream_read_all(in, bytes)
	stream_close(in)
	return bytes


char* diff_arch():
	if (__word_size__ == 8): return c"x64"
	return c"x86"


char* diff_tool_path():
	if (__word_size__ == 8): return c"bin/safe_xz_diff_tool64"
	return c"bin/safe_xz_diff_tool32"


# tests/safe_xz_tool.w is this decoder with no unsafe: block anywhere.
# Compile it under --safe, pipe the corpus's 250000-byte stream through
# it and compare what it writes with the unchecked decoder's output.
void test_checked_tool_decodes_a_stream():
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, diff_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_xz_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, diff_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))

	int which = 0
	while (xz_corpus_length(which) != 250000): which = which + 1
	diff_load(which)
	char* source = strjoin(diff_tool_path(), c".xz")
	wstream* out = stream_open_write(source)
	assert1(out != 0)
	stream_write(out, diff_input, diff_input_length)
	stream_close(out)

	char* output_path = strjoin(diff_tool_path(), c".out")
	string_builder* command = string_new()
	string_append(command, diff_tool_path())
	string_append(command, c" < ")
	string_append(command, source)
	string_append(command, c" > ")
	string_append(command, output_path)
	char** running = strv_new(3)
	strv_set(running, 0, c"/bin/sh")
	strv_set(running, 1, c"-c")
	strv_set(running, 2, command.data)
	process_result* ran = process_run(running[0], running, 0, 0, 120000)
	assert1(ran != 0)
	if (ran.status): print(ran.stderr_text)
	assert_equal(0, ran.status)
	process_result_free(ran)
	free(cast(void*, running))
	string_free(command)

	int length = 0
	int error = 0
	char* decoded = xz_decompress(diff_input, diff_input_length, 0, &length, &error)
	assert1(decoded != 0)
	string_builder* written = diff_read_file(output_path)
	assert_equal(250000, length)
	assert_equal(length, written.length)
	for i in range(length):
		if (decoded[i] != written.data[i]): assert1(0)
	string_free(written)
	free(decoded)
	diff_unload()
	unlink(output_path)
	unlink(source)
	unlink(diff_tool_path())
	free(output_path)
	free(source)


# The unchecked filter: standard input is .xz or .lzma data, standard
# output the decompressed bytes, the exit status the error.
int diff_filter():
	wstream* in = stdin_reader()
	string_builder* file = string_new()
	stream_read_all(in, file)
	int length = 0
	int error = 0
	char* decoded = lzma_decompress(file.data, file.length, 0, &length, &error)
	if (decoded == 0): return error
	int written = 0
	while (written < length):
		int count = write(1, decoded + written, length - written)
		if (count <= 0): return 9
		written = written + count
	return 0


int main(int argc, char** argv):
	if ((argc > 1) && (strcmp(argv[1], c"decode") == 0)): return diff_filter()
	test_error_codes_and_modes_are_xz_w_s()
	# First, while the heap is small: this one starts processes.
	test_checked_tool_decodes_a_stream()
	test_sha256_scan_is_sha256()
	test_corpus_inputs_agree_and_match_their_entries()
	test_every_prefix_agrees()
	test_bit_flips_agree()
	test_replaced_bytes_agree()
	test_lzma_header_sizes_agree()
	test_joined_inputs_agree()
	test_stored_chunk_streams_agree()
	if (diff_bytes != 0): free(diff_bytes)
	asserts(c"the corpus must exercise the comparison", diff_compared > 150000)
	print(c"safe_xz_diff: ")
	print(itoa(diff_compared))
	println(c" comparisons agree")
	return 0
