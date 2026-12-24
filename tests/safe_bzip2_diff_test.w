# wbuild: x64
# wbuild: timeout=900000
# wbuild: deps=tests/safe_bzip2_tool.w
# The checked bzip2 decoder against the unchecked one (issue #933, unit
# A4d). libs/standard/compression/bzip2.w and bzip2_checked.w run the
# same decoder (bzip2_scan.w), one instantiated with char* and int* and
# one with checked slices; the buffers and the entry points around it
# exist twice. This program is compiled in default mode and holds both:
# the legacy side is ordinary unchecked code, the checked_* functions
# use checked types and are therefore checked without --safe, and the
# bridge_* functions between them pass one scalar at a time.
#
# For every input below the two one-shot decoders (bzip2_decompress and
# bzip2_decompress_bytes) must agree on the error code and on every
# output byte, and the two incremental ones (bzip2_decompressor and
# bzip2_reader), fed the same pieces, must agree after every piece on
# the error, the bytes that piece produced, end of stream, whether more
# input is needed, and how many bytes are left unused. A checked
# decoder that trapped where the unchecked one reports an error would
# end this program, so reaching the summary line is the check that no
# input traps:
#
#   - every input of tests/safe_bzip2_corpus.w, also against its
#     expected result, fed whole, a byte at a time and in pieces of
#     fixed and random sizes, and under output caps at, just below and
#     far below its output's length;
#   - every prefix of every corpus input (a dozen prefixes of those
#     over 1000 bytes);
#   - every single-bit flip of the valid streams up to 150 bytes;
#   - bytes of the longer streams replaced by random values;
#   - random pairs of corpus inputs joined, which puts every kind of
#     broken stream after a good one and in front of one.
#
# Run as `safe_bzip2_diff_test decode < file.bz2 > bytes` it is the
# unchecked half of a speed comparison instead: tests/safe_bzip2_tool.w
# is the same filter compiled under --safe
# (docs/projects/safe_mode_adoption.md has the numbers). One test
# compiles that tool and pipes an input through both.
import lib.lib
import lib.assert
import lib.result
import lib.process
import lib.stream
import lib.safe_vector
import lib.safe_buffer
import structures.string
import libs.standard.compression.bzip2
import libs.standard.compression.bzip2_checked
import tests.safe_bzip2_corpus


# What the bridge carries: the input the unchecked side set up, the
# unchecked decoder's bytes (of the whole input, or of the piece just
# fed), and counts of what did not match.
char* diff_input
int diff_input_length
char* diff_bytes
int diff_bytes_length
int diff_error
int diff_length
int diff_mismatches
int diff_compared
# Feeding in pieces: the unchecked decoder, how the next piece's size
# is chosen (0 always diff_step bytes, 1 a random size up to
# diff_step), and what the unchecked decoder said after the piece.
bzip2_decompressor* diff_legacy
int diff_step
int diff_random_steps
int diff_part_error
int diff_pieces
int diff_ended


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


void checked_decode(int input_length, int max_output):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(input_length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	own bzip2_decoded* decoded = bzip2_decompress_bytes(buffer_view[byte](input), max_output)
	ref WByteString* bytes = decoded.bytes
	ref byte[] view = byte_string_view(bytes)
	for i in range(view.length): bridge_output_byte(i, view[i] & 255)
	bridge_result(decoded.error, view.length)


# Decodes diff_input with both one-shot decoders under the given cap
# and requires the same result. Returns the error code; the unchecked
# decoder's output stays in diff_bytes until the next decode.
int diff_decode_capped(int max_output):
	free(diff_bytes)
	diff_bytes = 0
	diff_bytes_length = 0
	wresult[bzip2_result*]* legacy = bzip2_decompress(diff_input, diff_input_length, max_output)
	int error = 0
	if (result_is_error[bzip2_result*](legacy)): error = result_code[bzip2_result*](legacy)
	else:
		bzip2_result* value = result_value[bzip2_result*](legacy)
		diff_bytes = value.data
		diff_bytes_length = value.length
		free(value)
	result_free[bzip2_result*](legacy)
	diff_mismatches = 0
	checked_decode(diff_input_length, max_output)
	assert_equal(error, diff_error)
	assert_equal(diff_bytes_length, diff_length)
	assert_equal(0, diff_mismatches)
	diff_compared = diff_compared + 1
	return error


int diff_decode():
	return diff_decode_capped(0)


# The size of the next piece, at most `remaining`.
int bridge_next_piece(int remaining):
	int size = 1
	unsafe:
		size = diff_step
		if (diff_random_steps): size = 1 + diff_random() % diff_step
		if (size > remaining): size = remaining
	return size


# Feeds the unchecked decoder the piece of diff_input at pos; its
# output becomes diff_bytes.
void bridge_feed(int pos, int count):
	unsafe:
		free(diff_bytes)
		diff_bytes = 0
		diff_bytes_length = 0
		diff_part_error = 0
		wresult[bzip2_result*]* part = bzip2_decompressor_decompress(diff_legacy, diff_input + pos, count)
		if (result_is_error[bzip2_result*](part)): diff_part_error = result_code[bzip2_result*](part)
		else:
			bzip2_result* value = result_value[bzip2_result*](part)
			diff_bytes = value.data
			diff_bytes_length = value.length
			free(value)
		result_free[bzip2_result*](part)
		diff_pieces = diff_pieces + 1


# What the checked reader said after the same piece.
void bridge_fed(int error, int length, int eof, int needs_input, int unused):
	unsafe:
		if (error != diff_part_error || length != diff_bytes_length): diff_mismatches = diff_mismatches + 1
		if (eof != bzip2_decompressor_eof(diff_legacy)): diff_mismatches = diff_mismatches + 1
		if (needs_input != bzip2_decompressor_needs_input(diff_legacy)): diff_mismatches = diff_mismatches + 1
		int legacy_unused = 0
		bzip2_decompressor_unused_data(diff_legacy, &legacy_unused)
		if (unused != legacy_unused): diff_mismatches = diff_mismatches + 1
		if (eof): diff_ended = 1


void checked_feed(int input_length, int max_output):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(input_length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	ref byte[] data = buffer_view[byte](input)
	own bzip2_reader* reader = bzip2_reader_new(max_output)
	int pos = 0
	# Past the end of the stream and past an error too: both decoders
	# must then refuse every piece the same way.
	while (pos < data.length):
		int count = bridge_next_piece(data.length - pos)
		bridge_feed(pos, count)
		own bzip2_decoded* part = bzip2_reader_feed(reader, data[pos : pos + count])
		ref WByteString* bytes = part.bytes
		ref byte[] view = byte_string_view(bytes)
		for i in range(view.length): bridge_output_byte(i, view[i] & 255)
		own WByteString* unused = bzip2_reader_unused(reader)
		bridge_fed(part.error, view.length, bzip2_reader_eof(reader), bzip2_reader_needs_input(reader), byte_string_length(unused))
		pos = pos + count


# Feeds diff_input to both incremental decoders in pieces of `step`
# bytes, or of random sizes up to `step`, and requires the same answers
# after every piece. Returns 1 when the stream reached its end.
int diff_feed(int step, int random_steps, int max_output):
	diff_legacy = bzip2_decompressor_new(max_output)
	diff_step = step
	diff_random_steps = random_steps
	diff_mismatches = 0
	diff_ended = 0
	checked_feed(diff_input_length, max_output)
	assert_equal(0, diff_mismatches)
	bzip2_decompressor_free(diff_legacy)
	diff_legacy = 0
	diff_compared = diff_compared + 1
	return diff_ended


void diff_set_input(char* data, int length):
	diff_input = data
	diff_input_length = length


int diff_corpus_size(int which):
	int length = 0
	while (bzip2_corpus_byte(which, length) >= 0): length = length + 1
	return length


# Input `which` of the corpus becomes diff_input, with `extra` spare
# bytes after it; the caller frees it.
void diff_load_extra(int which, int extra):
	int length = diff_corpus_size(which)
	char* data = cast(char*, malloc(length + extra + 1))
	for i in range(length): data[i] = bzip2_corpus_byte(which, i)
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


void test_error_codes_are_bzip2_w_s():
	assert_equal(BZIP2_ERR_BAD_MAGIC, bzip2_bad_magic_error())
	assert_equal(BZIP2_ERR_TRUNCATED, bzip2_truncated_error())
	assert_equal(BZIP2_ERR_BAD_DATA, bzip2_bad_data_error())
	assert_equal(BZIP2_ERR_BAD_BLOCK_CRC, bzip2_bad_block_crc_error())
	assert_equal(BZIP2_ERR_BAD_STREAM_CRC, bzip2_bad_stream_crc_error())
	assert_equal(BZIP2_ERR_RANDOMIZED, bzip2_randomized_error())
	assert_equal(BZIP2_ERR_TOO_LARGE, bzip2_too_large_error())
	assert_equal(BZIP2_ERR_EOF, bzip2_eof_error())


void test_corpus_inputs_agree_and_match_their_entries():
	int outputs = 0
	int at_cap = 0
	for which in range(bzip2_corpus_count()):
		diff_load(which)
		int error = diff_decode()
		assert_equal(bzip2_corpus_error(which), error)
		if (error == 0):
			outputs = outputs + 1
			int length = bzip2_corpus_length(which)
			assert_equal(length, diff_bytes_length)
			assert_equal(bzip2_corpus_digest(which), diff_digest(diff_bytes, diff_bytes_length))
			# A cap above the output's length passes and one below
			# fails. A cap at the length passes unless the input
			# goes on with a broken stream: that stream's bytes
			# pass the cap before its error would have had it
			# ignored.
			if (length > 0):
				assert_equal(0, diff_decode_capped(length + 1000))
				int exact = diff_decode_capped(length)
				assert1(exact == 0 || exact == BZIP2_ERR_TOO_LARGE)
				if (exact == 0): at_cap = at_cap + 1
				# A cap of 0 is no cap.
				if (length > 1):
					assert_equal(BZIP2_ERR_TOO_LARGE, diff_decode_capped(length - 1))
					assert_equal(BZIP2_ERR_TOO_LARGE, diff_decode_capped(1))
				if (length > 2): assert_equal(BZIP2_ERR_TOO_LARGE, diff_decode_capped(length / 2))
		diff_unload()
	asserts(c"the corpus must hold streams that decode", outputs > 30)
	asserts(c"a cap at the output's length must pass", at_cap > 25)


void test_corpus_inputs_agree_fed_in_pieces():
	diff_random_state = 2027
	int ended = 0
	for which in range(bzip2_corpus_count()):
		diff_load(which)
		int length = bzip2_corpus_length(which)
		ended = ended + diff_feed(diff_input_length + 1, 0, 0)
		diff_feed(1000, 0, 0)
		diff_feed(64, 1, 0)
		if (diff_input_length <= 1000):
			diff_feed(7, 0, 0)
			diff_feed(3, 1, 0)
		if (diff_input_length <= 300):
			diff_feed(1, 0, 0)
			diff_feed(2, 0, 0)
		# Under a cap, where the first stream alone may or may not
		# pass it.
		if (length > 0):
			diff_feed(50, 1, length)
			diff_feed(50, 1, length - 1)
			diff_feed(50, 1, 1)
		diff_unload()
	asserts(c"streams must have reached their end", ended > 30)


void test_every_prefix_agrees():
	for which in range(bzip2_corpus_count()):
		diff_load(which)
		int whole = diff_input_length
		int step = 1
		# The inputs over 1000 bytes hold blocks of 100000 bytes and
		# more, which each cut would decode again.
		if (whole > 1000): step = whole / 12 + 1
		int cut = 0
		while (cut < whole):
			diff_input_length = cut
			diff_decode()
			cut = cut + step
		diff_input_length = whole
		diff_unload()


# The output cap of the tests that damage streams. A damaged run
# length can make a few bytes of input ask for megabytes of output,
# which both decoders would write in full before the block's CRC fails
# it; no stream damaged here has an output near the cap.
int diff_damage_cap():
	return 20000


# bzip2 has a CRC per block and per stream, so a flipped bit is an
# error unless it falls in the padding after the stream or in bytes
# that were being ignored. Each flip also goes through the incremental
# decoders in random pieces.
void test_every_bit_flip_of_the_short_streams_agrees():
	diff_random_state = 9331
	int tried = 0
	int failed = 0
	for which in range(bzip2_corpus_count()):
		if (bzip2_corpus_error(which) != 0): continue
		diff_load(which)
		if (diff_input_length <= 150):
			for bit in range(diff_input_length * 8):
				int at = bit >> 3
				int original = diff_input[at]
				diff_input[at] = original ^ (1 << (bit & 7))
				if (diff_decode_capped(diff_damage_cap()) != 0): failed = failed + 1
				diff_feed(40, 1, diff_damage_cap())
				tried = tried + 1
				diff_input[at] = original
		diff_unload()
	asserts(c"bits must have been flipped", tried > 5000)
	asserts(c"most flips must fail", failed * 4 > tried * 3)
	asserts(c"some flips must not matter", failed < tried)


void test_replaced_bytes_of_the_long_streams_agree():
	diff_random_state = 4099
	int tried = 0
	for which in range(bzip2_corpus_count()):
		if (bzip2_corpus_error(which) != 0 || bzip2_corpus_length(which) > 100000): continue
		diff_load(which)
		if (diff_input_length > 150):
			for trial in range(250):
				int at = diff_random() % diff_input_length
				int original = diff_input[at]
				diff_input[at] = diff_random() & 255
				diff_decode_capped(diff_damage_cap())
				if ((trial & 7) == 0): diff_feed(300, 1, diff_damage_cap())
				tried = tried + 1
				diff_input[at] = original
		diff_unload()
	asserts(c"bytes must have been replaced", tried > 1000)


# Two corpus inputs, one after the other: a second stream after a good
# one (decoded, or ignored when it is broken, or an error when it is
# cut short), and anything after a broken one.
void test_joined_inputs_agree():
	diff_random_state = 6151
	int count = bzip2_corpus_count()
	int decoded = 0
	int failed = 0
	for trial in range(500):
		int first = diff_random() % count
		int second = diff_random() % count
		if (bzip2_corpus_length(first) > 100000 || bzip2_corpus_length(second) > 100000): continue
		int second_size = diff_corpus_size(second)
		diff_load_extra(first, second_size)
		for i in range(second_size): diff_input[diff_input_length + i] = bzip2_corpus_byte(second, i)
		diff_input_length = diff_input_length + second_size
		int error = diff_decode_capped(diff_damage_cap())
		if (error == 0): decoded = decoded + 1
		else: failed = failed + 1
		# A good first stream decides the first bytes of the output.
		if (bzip2_corpus_error(first) == 0 && error == 0): assert1(diff_bytes_length >= bzip2_corpus_length(first))
		diff_feed(90, 1, diff_damage_cap())
		diff_unload()
	asserts(c"some joined inputs must decode", decoded > 100)
	asserts(c"some joined inputs must fail", failed > 100)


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
	if (__word_size__ == 8): return c"bin/safe_bzip2_diff_tool64"
	return c"bin/safe_bzip2_diff_tool32"


# tests/safe_bzip2_tool.w is this decoder with no unsafe: block
# anywhere. Compile it under --safe, pipe the corpus's three-block
# stream through it and compare what it writes with the unchecked
# decoder's output.
void test_checked_tool_decodes_a_stream():
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, diff_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_bzip2_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, diff_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))

	int which = 0
	while (bzip2_corpus_length(which) != 250000): which = which + 1
	diff_load(which)
	char* source = strjoin(diff_tool_path(), c".bz2")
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

	wresult[bzip2_result*]* decoded = bzip2_decompress(diff_input, diff_input_length, 0)
	assert1(result_is_ok[bzip2_result*](decoded))
	bzip2_result* value = result_value[bzip2_result*](decoded)
	result_free[bzip2_result*](decoded)
	string_builder* written = diff_read_file(output_path)
	assert_equal(250000, value.length)
	assert_equal(value.length, written.length)
	for i in range(value.length):
		if (value.data[i] != written.data[i]): assert1(0)
	string_free(written)
	bzip2_result_free(value)
	diff_unload()
	unlink(output_path)
	unlink(source)
	unlink(diff_tool_path())
	free(output_path)
	free(source)


# The unchecked filter: standard input is bzip2 data, standard output
# the decompressed bytes, the exit status the error less 300.
int diff_filter():
	wstream* in = stdin_reader()
	string_builder* file = string_new()
	stream_read_all(in, file)
	wresult[bzip2_result*]* result = bzip2_decompress(file.data, file.length, 0)
	if (result_is_error[bzip2_result*](result)): return result_code[bzip2_result*](result) - 300
	bzip2_result* value = result_value[bzip2_result*](result)
	int written = 0
	while (written < value.length):
		int count = write(1, value.data + written, value.length - written)
		if (count <= 0): return 9
		written = written + count
	return 0


int main(int argc, char** argv):
	if ((argc > 1) && (strcmp(argv[1], c"decode") == 0)): return diff_filter()
	test_error_codes_are_bzip2_w_s()
	# First, while the heap is small: this one starts processes, and
	# the tests after it leave a heap of a gigabyte and more behind
	# (lib/memory_freelist.w does not merge freed blocks, and damaged
	# streams ask for workspaces of every size).
	test_checked_tool_decodes_a_stream()
	test_corpus_inputs_agree_and_match_their_entries()
	test_corpus_inputs_agree_fed_in_pieces()
	test_every_prefix_agrees()
	test_every_bit_flip_of_the_short_streams_agrees()
	test_replaced_bytes_of_the_long_streams_agree()
	test_joined_inputs_agree()
	free(diff_bytes)
	asserts(c"the corpus must exercise the comparison", diff_compared > 20000)
	asserts(c"the decoders must have been fed in pieces", diff_pieces > 50000)
	print(c"safe_bzip2_diff: ")
	print(itoa(diff_compared))
	print(c" comparisons agree, ")
	print(itoa(diff_pieces))
	println(c" pieces fed")
	return 0
