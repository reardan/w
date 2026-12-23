# wbuild: x64
# wbuild: timeout=600000
# wbuild: deps=tests/safe_inflate_tool.w
# The checked DEFLATE decoder against the unchecked one (issue #933,
# unit A4a). libs/extras/compress/inflate.w and inflate_checked.w run
# the same decoder (inflate_scan.w), one instantiated with char* and one
# with checked slices; the storage and the entry points around it exist
# twice. This program is compiled in default mode and holds both: the
# legacy_* functions are ordinary unchecked code, the checked_*
# functions use checked types and are therefore checked without --safe,
# and the bridge_* functions between them pass one scalar at a time.
#
# For every input below the two decoders must agree on the error code,
# the number of input bytes consumed and every output byte. A checked
# decoder that trapped where the unchecked one reports an error would
# end this program, so reaching the summary line is the check that no
# input traps:
#
#   - every stream of tests/safe_inflate_corpus.w (which includes
#     tests/compress/deflate_corpus.txt), also against its expected
#     result, at several output caps, into caller storage, and with its
#     window;
#   - every prefix of every corpus stream, and every single-bit flip of
#     it;
#   - streams this package's deflate() produces at each level from
#     generated data, up to several blocks long, with random byte
#     corruptions of them;
#   - the arithmetic tables and the table-free fixed code of
#     inflate_scan.w against RFC 1951's tables.
#
# Run as `safe_inflate_diff_test inflate < stream > bytes` it is the
# unchecked half of a speed comparison instead: tests/safe_inflate_tool.w
# is the same filter compiled under --safe
# (docs/projects/safe_mode_adoption.md has the numbers). The last test
# compiles that tool and pipes a megabyte through both.
import lib.lib
import lib.assert
import lib.result
import lib.process
import lib.file
import lib.stream
import lib.safe_vector
import lib.safe_buffer
import structures.string
import libs.extras.compress.inflate
import libs.extras.compress.deflate
import libs.extras.compress.inflate_checked
import tests.safe_inflate_corpus


# What the bridge carries: the input and window the unchecked side set
# up, and the checked decoder's result.
char* diff_input
int diff_input_length
char* diff_window
int diff_window_length
char* diff_output
int diff_output_capacity
int diff_output_length
int diff_error
int diff_consumed
int diff_compared


int bridge_input_byte(int index):
	int value = 0
	unsafe:
		value = diff_input[index] & 255
	return value


int bridge_window_byte(int index):
	int value = 0
	unsafe:
		value = diff_window[index] & 255
	return value


void bridge_output_byte(int index, int value):
	unsafe:
		if (index < diff_output_capacity): diff_output[index] = value


void bridge_result(int error, int consumed, int length):
	unsafe:
		diff_error = error
		diff_consumed = consumed
		diff_output_length = length


own WBuffer[byte]* checked_input(int length):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	return input


# Hands the decoded bytes and the result codes back.
void checked_report(own inflated* result):
	ref WByteString* bytes = result.bytes
	ref byte[] view = byte_string_view(bytes)
	for i in range(view.length): bridge_output_byte(i, view[i] & 255)
	bridge_result(result.error, result.consumed, view.length)


void checked_inflate(int input_length, int max_output):
	own WBuffer[byte]* input = checked_input(input_length)
	checked_report(inflate_bytes(buffer_view[byte](input), max_output))


void checked_inflate_window(int input_length, int window_length, int max_output):
	own WBuffer[byte]* input = checked_input(input_length)
	own WBuffer[byte]* window = buffer_new[byte]()
	for i in range(window_length): buffer_push[byte](window, cast(byte, bridge_window_byte(i)))
	checked_report(inflate_bytes_window(buffer_view[byte](window), buffer_view[byte](input), max_output))


# inflate_into with `capacity` bytes of caller storage.
void checked_inflate_into(int input_length, int capacity):
	own WBuffer[byte]* input = checked_input(input_length)
	own WBuffer[byte]* storage = buffer_new[byte]()
	for i in range(capacity): buffer_push[byte](storage, cast(byte, 0))
	int written = inflate_into(buffer_view[byte](input), buffer_view_mut[byte](storage))
	if (written < 0):
		bridge_result(0 - written, 0, 0)
		return
	ref byte[] view = buffer_view[byte](storage)
	for i in range(written): bridge_output_byte(i, view[i] & 255)
	bridge_result(0, 0, written)


void diff_set_input(char* data, int length):
	diff_input = data
	diff_input_length = length


void diff_reserve_output(int capacity):
	if (capacity <= diff_output_capacity): return
	free(diff_output)
	diff_output = cast(char*, malloc(capacity))
	diff_output_capacity = capacity


# Compares the checked decoder's bridged result with the unchecked
# decoder's: `error`, and on success `length` bytes at `data`.
void diff_expect(int error, char* data, int length):
	assert_equal(error, diff_error)
	if (error != 0):
		assert_equal(0, diff_output_length)
		return
	assert_equal(length, diff_output_length)
	for i in range(length):
		if (data[i] != diff_output[i]):
			print(c"output differs at byte ")
			println(itoa(i))
			assert1(0)


# inflate_ex_limit against inflate_bytes on diff_input, with max_output
# as inflate_bytes reads it (negative: unbounded). Returns the error.
int diff_whole(int max_output):
	int consumed = 0
	wresult[inflate_result*]* legacy = inflate_ex_limit(diff_input, diff_input_length, max_output, &consumed)
	int error = 0
	inflate_result* value = 0
	if (result_is_error[inflate_result*](legacy)): error = result_code[inflate_result*](legacy)
	else:
		value = result_value[inflate_result*](legacy)
		diff_reserve_output(value.length + 1)
	result_free[inflate_result*](legacy)
	checked_inflate(diff_input_length, max_output)
	if (value != 0): diff_expect(0, value.data, value.length)
	else: diff_expect(error, 0, 0)
	assert_equal(consumed, diff_consumed)
	if (value != 0): inflate_result_free(value)
	diff_compared = diff_compared + 1
	return error


# inflate_window against inflate_bytes_window on diff_input and
# diff_window. inflate_window reads max_output <= 0 as unbounded.
int diff_piece(int max_output):
	int length = 0
	int error = 0
	char* legacy = inflate_window(diff_input, diff_input_length, diff_window, diff_window_length, max_output, &length, &error)
	if (legacy != 0): diff_reserve_output(length + 1)
	int checked_cap = max_output
	if (max_output <= 0): checked_cap = -1
	checked_inflate_window(diff_input_length, diff_window_length, checked_cap)
	diff_expect(error, legacy, length)
	free(legacy)
	diff_compared = diff_compared + 1
	return error


# Stream `which` of the corpus becomes diff_input (and diff_window); the
# caller frees both.
void diff_load(int which):
	int length = 0
	while (inflate_corpus_byte(which, length) >= 0): length = length + 1
	char* data = cast(char*, malloc(length + 1))
	for i in range(length): data[i] = inflate_corpus_byte(which, i)
	diff_set_input(data, length)
	int window_length = 0
	while (inflate_corpus_window_byte(which, window_length) >= 0): window_length = window_length + 1
	diff_window = cast(char*, malloc(window_length + 1))
	for i in range(window_length): diff_window[i] = inflate_corpus_window_byte(which, i)
	diff_window_length = window_length


void diff_unload():
	free(diff_input)
	free(diff_window)
	diff_input = 0
	diff_window = 0
	diff_window_length = 0


int diff_stream(int which, int max_output):
	if (inflate_corpus_piece(which)): return diff_piece(max_output)
	return diff_whole(max_output)


void test_corpus_streams_agree_and_match_their_entries():
	for which in range(inflate_corpus_count()):
		diff_load(which)
		int error = diff_stream(which, -1)
		assert_equal(inflate_corpus_error(which), error)
		if (error == 0):
			int length = diff_output_length
			for i in range(length): assert_equal(inflate_corpus_plain_byte(which, i), diff_output[i] & 255)
			assert_equal(-1, inflate_corpus_plain_byte(which, length))
			# Caps around the decoded size. A piece reads a cap of 0
			# as none, so its caps start at 1.
			for cap in range(length - 2, length + 2):
				if ((cap < 0) || ((cap == 0) && inflate_corpus_piece(which))): continue
				int capped = diff_stream(which, cap)
				if (cap < length): assert_equal(INFLATE_ERR_TOO_LARGE, capped)
				else: assert_equal(0, capped)
			if (length > 4): assert_equal(INFLATE_ERR_TOO_LARGE, diff_stream(which, 1))
		diff_unload()


void test_caller_storage_agrees():
	for which in range(inflate_corpus_count()):
		if (inflate_corpus_piece(which)): continue
		diff_load(which)
		int length = 0
		while (inflate_corpus_plain_byte(which, length) >= 0): length = length + 1
		for capacity in range(length - 1, length + 2):
			if (capacity < 0): continue
			int consumed = 0
			wresult[inflate_result*]* legacy = inflate_ex_limit(diff_input, diff_input_length, capacity, &consumed)
			diff_reserve_output(capacity + 1)
			checked_inflate_into(diff_input_length, capacity)
			if (result_is_error[inflate_result*](legacy)): diff_expect(result_code[inflate_result*](legacy), 0, 0)
			else:
				inflate_result* value = result_value[inflate_result*](legacy)
				diff_expect(0, value.data, value.length)
				inflate_result_free(value)
			result_free[inflate_result*](legacy)
			diff_compared = diff_compared + 1
		diff_unload()


void test_every_prefix_agrees():
	for which in range(inflate_corpus_count()):
		diff_load(which)
		int whole = diff_input_length
		for cut in range(whole):
			diff_input_length = cut
			int error = diff_stream(which, -1)
			# A cut whole stream is truncated and nothing else. A cut
			# piece may also end cleanly on a block boundary.
			if ((inflate_corpus_error(which) == 0) && (inflate_corpus_piece(which) == 0)): assert_equal(INFLATE_ERR_TRUNCATED, error)
		diff_unload()


void test_every_bit_flip_agrees():
	for which in range(inflate_corpus_count()):
		diff_load(which)
		for bit in range(diff_input_length * 8):
			int at = bit >> 3
			int original = diff_input[at]
			diff_input[at] = original ^ (1 << (bit & 7))
			diff_stream(which, 1 << 16)
			diff_input[at] = original
		diff_unload()


int diff_random_state


int diff_random():
	# xorshift32 on the low 32 bits.
	int x = diff_random_state
	x = x ^ (x << 13)
	x = x & 0x7fffffff
	x = x ^ (x >> 17)
	x = x ^ (x << 5)
	x = x & 0x7fffffff
	if (x == 0): x = 88172645
	diff_random_state = x
	return x


# `length` bytes of one of four kinds: text-like words, runs, noise, and
# a mix that repeats earlier stretches at long distances.
char* diff_generate(int kind, int length):
	char* data = cast(char*, malloc(length + 1))
	char* words = c"the quick brown fox jumps over a lazy dog while deflate packs literal length distance codes "
	int word_bytes = strlen(words)
	for i in range(length):
		if (kind == 0): data[i] = words[(i + (i / 97) * 7) % word_bytes]
		else if (kind == 1): data[i] = 'a' + ((i / 300) % 3)
		else if (kind == 2): data[i] = diff_random() & 255
		else:
			if ((i >= 5000) && ((i / 1000) % 2 == 1)): data[i] = data[i - 5000 + (i % 3)]
			else: data[i] = (diff_random() & 15) + 'k'
	return data


void test_encoder_output_agrees():
	diff_random_state = 933
	int sizes = 8
	for kind in range(4):
		for step in range(sizes):
			int length = 0
			if (step == 1): length = 1
			if (step == 2): length = 2
			if (step == 3): length = 259
			if (step == 4): length = 4000
			if (step == 5): length = 33000
			if (step == 6): length = 66000
			if (step == 7): length = 100000
			char* plain = diff_generate(kind, length)
			for level in range(3):
				deflate_result* packed = deflate(plain, length, level)
				diff_set_input(packed.data, packed.length)
				assert_equal(0, diff_whole(-1))
				assert_equal(length, diff_output_length)
				for i in range(length):
					if (plain[i] != diff_output[i]): assert1(0)
				if (length > 2): assert_equal(INFLATE_ERR_TOO_LARGE, diff_whole(length - 1))
				# Random damage: a few bytes replaced, then the tail cut.
				int trials = 40
				if (length > 20000): trials = 4
				for trial in range(trials):
					if (packed.length == 0): break
					int first = diff_random() % packed.length
					int second = diff_random() % packed.length
					int first_byte = packed.data[first]
					int second_byte = packed.data[second]
					packed.data[first] = diff_random() & 255
					if ((trial & 1) == 1): packed.data[second] = diff_random() & 255
					diff_whole(length + 1000)
					if ((trial & 3) == 3):
						diff_input_length = diff_random() % packed.length
						diff_whole(length + 1000)
						diff_input_length = packed.length
					packed.data[first] = first_byte
					packed.data[second] = second_byte
				deflate_result_free(packed)
			free(plain)
	diff_input = 0


# A piece compressed against a window, as permessage-deflate does.
void test_encoder_pieces_agree():
	diff_random_state = 4099
	char* window = diff_generate(0, 40000)
	for step in range(4):
		int length = 30 + step * step * 900
		char* plain = diff_generate(0, length)
		int window_length = step * 12000
		int packed_length = 0
		char* packed = deflate_window(plain, length, window, window_length, 15, DEFLATE_LEVEL_BEST(), &packed_length)
		assert1(packed != 0)
		diff_set_input(packed, packed_length)
		diff_window = window
		diff_window_length = window_length
		assert_equal(0, diff_piece(0))
		assert_equal(length, diff_output_length)
		for i in range(length):
			if (plain[i] != diff_output[i]): assert1(0)
		for cut in range(packed_length):
			diff_input_length = cut
			diff_piece(0)
		diff_input_length = packed_length
		for trial in range(60):
			int at = diff_random() % packed_length
			int original = packed[at]
			packed[at] = diff_random() & 255
			diff_piece(length + 100)
			packed[at] = original
		free(packed)
		free(plain)
	free(window)
	diff_input = 0
	diff_window = 0
	diff_window_length = 0


# RFC 1951 3.2.5 and 3.2.7, as the tables inflate.w parsed before the
# decoder moved to inflate_scan.w's arithmetic.
int diff_table_entry(char* table, int index):
	int i = 0
	while (index > 0):
		if (table[i] == ','): index = index - 1
		i = i + 1
	return atoi(table + i)


void test_arithmetic_tables_are_rfc_1951():
	char* length_base = c"3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258"
	char* length_extra = c"0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0"
	char* dist_base = c"1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577"
	char* dist_extra = c"0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13"
	char* order = c"16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15"
	for i in range(29):
		assert_equal(diff_table_entry(length_base, i), inflate_length_base(i))
		assert_equal(diff_table_entry(length_extra, i), inflate_length_extra(i))
		assert_equal(inflate_length_base(i), inf_length_base(i))
		assert_equal(inflate_length_extra(i), inf_length_extra(i))
	for i in range(30):
		assert_equal(diff_table_entry(dist_base, i), inflate_dist_base(i))
		assert_equal(diff_table_entry(dist_extra, i), inflate_dist_extra(i))
		assert_equal(inflate_dist_base(i), inf_dist_base(i))
		assert_equal(inflate_dist_extra(i), inf_dist_extra(i))
	for i in range(19):
		assert_equal(diff_table_entry(order, i), inflate_code_order(i))
		assert_equal(inflate_code_order(i), inf_clc_order(i))
	assert_equal(INFLATE_ERR_BAD_BTYPE, inflate_bad_btype_error())
	assert_equal(INFLATE_ERR_BAD_STORED_LEN, inflate_bad_stored_len_error())
	assert_equal(INFLATE_ERR_BAD_HUFFMAN(), inflate_bad_huffman_error())
	assert_equal(INFLATE_ERR_BAD_DISTANCE, inflate_bad_distance_error())
	assert_equal(INFLATE_ERR_TRUNCATED, inflate_truncated_error())
	assert_equal(INFLATE_ERR_TOO_LARGE, inflate_too_large_error())


# The fixed block's codes are decoded arithmetically. Build the same
# codes as canonical tables from RFC 1951 3.2.6's lengths, write every
# symbol's code into a bit stream, and decode it both ways.
void test_fixed_codes_match_their_canonical_tables():
	inflate_tables* t = new inflate_tables
	for i in range(288):
		int bits = 8
		if ((i >= 144) && (i < 256)): bits = 9
		if ((i >= 256) && (i < 280)): bits = 7
		t.lengths[i] = bits
	for i in range(32): t.lengths[288 + i] = 5
	assert_equal(0, inflate_construct(t, 0, 0, 288))
	assert_equal(0, inflate_construct(t, 1, 288, 32))
	for which in range(2):
		int symbols = 288
		if (which == 1): symbols = 32
		# Symbol `rank` in sorted order has the code first + offset
		# among the codes of its length.
		char* stream = cast(char*, malloc(symbols * 2 + 2))
		for i in range(symbols * 2 + 2): stream[i] = 0
		int bit = 0
		int rank = 0
		int first = 0
		for len in range(1, 16):
			int count = t.count[which * 16 + len]
			for offset in range(count):
				int code = first + offset
				for k in range(len):
					if (((code >> (len - 1 - k)) & 1) != 0): stream[bit >> 3] = stream[bit >> 3] | (1 << (bit & 7))
					bit = bit + 1
			rank = rank + count
			first = (first + count) << 1
		assert_equal(symbols, rank)
		int stream_bytes = (bit + 7) >> 3
		inflate_state* by_table = new inflate_state
		inflate_state* by_rule = new inflate_state
		inflate_begin(by_table, 0, -1, 0, 1)
		inflate_begin(by_rule, 0, -1, 0, 1)
		for i in range(symbols):
			int expected = inflate_symbol(by_table, t, which, stream, stream_bytes)
			int found = 0
			if (which == 0): found = inflate_fixed_literal(by_rule, stream, stream_bytes)
			else: found = inflate_fixed_distance(by_rule, stream, stream_bytes)
			assert_equal(t.symbol[which * 288 + i], expected)
			assert_equal(expected, found)
			assert_equal(by_table.byte_pos * 8 + by_table.bit_pos, by_rule.byte_pos * 8 + by_rule.bit_pos)
		assert_equal(0, by_table.status)
		assert_equal(0, by_rule.status)
		free(by_table)
		free(by_rule)
		free(stream)
	free(t)


char* diff_arch():
	if (__word_size__ == 8): return c"x64"
	return c"x86"


char* diff_tool_path():
	if (__word_size__ == 8): return c"bin/safe_inflate_diff_tool64"
	return c"bin/safe_inflate_diff_tool32"


# tests/safe_inflate_tool.w is a checked program with no unsafe: block.
# Compile it under --safe, pipe a megabyte-sized stream through it and
# compare what it writes with the plain bytes.
void test_checked_tool_inflates_a_megabyte():
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, diff_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_inflate_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, diff_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))

	diff_random_state = 7
	int length = 1 << 20
	char* plain = diff_generate(3, length)
	deflate_result* packed = deflate(plain, length, DEFLATE_LEVEL_BEST())
	char* stream_path = strjoin(diff_tool_path(), c".deflate")
	char* output_path = strjoin(diff_tool_path(), c".bytes")
	wstream* out = stream_open_write(stream_path)
	assert1(out != 0)
	stream_write(out, packed.data, packed.length)
	stream_close(out)
	deflate_result_free(packed)

	string_builder* command = string_new()
	string_append(command, diff_tool_path())
	string_append(command, c" < ")
	string_append(command, stream_path)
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

	wstream* in = stream_open_read(output_path)
	assert1(in != 0)
	string_builder* written = string_new()
	stream_read_all(in, written)
	stream_close(in)
	assert_equal(length, written.length)
	for i in range(length):
		if (plain[i] != written.data[i]): assert1(0)
	string_free(written)
	free(plain)
	unlink(stream_path)
	unlink(output_path)
	unlink(diff_tool_path())
	free(stream_path)
	free(output_path)


# The unchecked filter: standard input is one DEFLATE stream, standard
# output its bytes, the exit status the error.
int diff_filter():
	wstream* in = stdin_reader()
	string_builder* packed = string_new()
	stream_read_all(in, packed)
	wresult[inflate_result*]* result = inflate(packed.data, packed.length, 0)
	if (result_is_error[inflate_result*](result)): return result_code[inflate_result*](result)
	inflate_result* value = result_value[inflate_result*](result)
	int written = 0
	while (written < value.length):
		int count = write(1, value.data + written, value.length - written)
		if (count <= 0): return 100
		written = written + count
	return 0


int main(int argc, char** argv):
	if ((argc > 1) && (strcmp(argv[1], c"inflate") == 0)): return diff_filter()
	test_arithmetic_tables_are_rfc_1951()
	test_fixed_codes_match_their_canonical_tables()
	test_corpus_streams_agree_and_match_their_entries()
	test_caller_storage_agrees()
	test_every_prefix_agrees()
	test_every_bit_flip_agrees()
	test_encoder_output_agrees()
	test_encoder_pieces_agree()
	test_checked_tool_inflates_a_megabyte()
	asserts(c"the corpus must exercise the comparison", diff_compared > 10000)
	print(c"safe_inflate_diff: ")
	print(itoa(diff_compared))
	println(c" comparisons agree")
	return 0
