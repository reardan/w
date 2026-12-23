# wbuild: x64
# wbuild: timeout=900000
# wbuild: deps=tests/safe_jpeg_tool.w
# The checked JPEG decoder against the unchecked one (issue #933, unit
# A4c). graphics/image/jpeg.w and jpeg_checked.w run the same decoder
# (jpeg_scan.w), one instantiated with char* and one with checked
# slices; the storage and the entry points around it exist twice. This
# program is compiled in default mode and holds both: the legacy side
# is ordinary unchecked code, the checked_* functions use checked types
# and are therefore checked without --safe, and the bridge_* functions
# between them pass one scalar at a time.
#
# The two entry points differ in one input: jpeg.w computes the inverse
# DCT's basis with lib/fmath.w's fcos, jpeg_checked.w takes it from
# jpeg_scan.w's table of the values that computation gives on x64. So
# there are three decoders here: jpeg_decode_n, the checked reader, and
# diff_reference_decode, which is jpeg_decode_n's raw-pointer
# instantiation with the table. For every file below
#
#   - the checked reader and the raw-pointer instantiation must agree on
#     the error code, the width and height, and every pixel byte;
#   - jpeg_decode_n must agree with them on the error code and the size,
#     and on every pixel byte when its basis is the table's (x64, where
#     the second test requires exactly that). Where it is not (x86,
#     whose x87 arithmetic gives 27 of the 64 cosines a few parts in a
#     million away) a sample may round the other way and the color
#     conversion carry that further: the pixels must be within 3, and
#     the summary line prints the largest difference seen (2);
#   - jpeg_decode_orientation and the checked jpeg_orientation_of must
#     return the same orientation.
#
# A checked decoder that trapped where the unchecked one reports an
# error would end this program, so reaching the summary line is the
# check that no input traps:
#
#   - every file of tests/safe_jpeg_corpus.w, also against its expected
#     result, and under limits just below and at its size;
#   - every prefix of every corpus file, and every single-bit flip of
#     the short ones;
#   - every segment length of every corpus file replaced by nearby and
#     extreme values, and bytes of every valid file's tables, frame and
#     scan headers and entropy-coded data replaced by other values;
#   - images written by graphics/image/jpeg_encode.w at both
#     subsamplings and many qualities and sizes, whole, cut short and
#     with random bytes changed.
#
# Run as `safe_jpeg_diff_test decode < file.jpg > pixels` it is the
# unchecked half of a speed comparison instead: tests/safe_jpeg_tool.w
# is the same filter compiled under --safe
# (docs/projects/safe_mode_adoption.md has the numbers). The last test
# compiles that tool and pipes a file through both.
import lib.lib
import lib.assert
import lib.result
import lib.process
import lib.stream
import lib.fmath
import lib.safe_vector
import lib.safe_buffer
import structures.string
import graphics.image.image
import graphics.image.jpeg
import graphics.image.jpeg_encode
import graphics.image.jpeg_checked
import tests.safe_jpeg_corpus


# What the bridge carries: the file the unchecked side set up, the
# raw-pointer instantiation's pixels, and the checked decoder's result.
char* diff_input
int diff_input_length
char* diff_pixels
int diff_pixels_length
int diff_error
int diff_width
int diff_height
int diff_length
int diff_orientation
int diff_mismatches
int diff_compared
# Entries of jpeg.w's basis that are not the table's, and the largest
# difference seen between its pixels and the table's.
int diff_basis_differences
int diff_worst_delta


int bridge_input_byte(int index):
	int value = 0
	unsafe:
		value = diff_input[index] & 255
	return value


# One pixel byte of the checked decoder's image, compared on arrival
# with the raw-pointer instantiation's.
void bridge_pixel_byte(int index, int value):
	unsafe:
		if (index >= diff_pixels_length || (diff_pixels[index] & 255) != value): diff_mismatches = diff_mismatches + 1


void bridge_result(int error, int width, int height, int length, int orientation):
	unsafe:
		diff_error = error
		diff_width = width
		diff_height = height
		diff_length = length
		diff_orientation = orientation


void checked_decode(int input_length, int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(input_length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	ref byte[] data = buffer_view[byte](input)
	own jpeg_decoded* image = jpeg_decode_bytes(data, max_input_bytes, max_width, max_height, max_rgba_bytes)
	ref WByteString* pixels = image.pixels
	ref byte[] rgba = byte_string_view(pixels)
	for i in range(rgba.length): bridge_pixel_byte(i, rgba[i] & 255)
	bridge_result(image.error, image.width, image.height, rgba.length, jpeg_orientation_of(data))


# jpeg.w's jpeg_decode_n with the basis taken from jpeg_scan.w's table,
# as jpeg_checked.w takes it: the raw-pointer instantiation of exactly
# what the checked reader runs. Returns the image, or 0 with the error
# in *error.
rgba_image* diff_reference_decode(char* data, int length, image_limits* limits, int* error):
	jpeg_state* s = new jpeg_state
	rgba_image* image = 0
	if (jpeg_begin(s, data, length, limits.input_bytes, limits.width, limits.height, limits.rgba_bytes) == 0):
		if (jpeg_read_headers(s, data, length)):
			for x in range(8):
				for u in range(8): s.basis[x * 8 + u] = jpeg_basis_value(x, u)
			image = new rgba_image()
			image.width = s.width
			image.height = s.height
			image.length = s.width * s.height * 4
			image.pixels = cast(char*, malloc(image.length))
			int band = jpeg_mcu_height(s) * s.width * 4
			for my in range(jpeg_mcu_rows(s)):
				if (jpeg_mcu_row(s, data, length, my, image.pixels, my * band) != 0): break
			jpeg_finish(s, data, length)
			if (s.error != 0):
				rgba_image_free(image)
				image = 0
	*error = s.error
	free(s)
	return image


# The raw-pointer instantiation's image of the last decode, 0 when it
# failed. It stays until the next decode.
rgba_image* diff_image


# Decodes diff_input with the three decoders under the given limits and
# requires the results described at the top. Returns the error code.
int diff_decode_limited(int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	rgba_image_free(diff_image)
	diff_image = 0
	image_limits* limits = new image_limits(max_input_bytes, max_width, max_height, max_rgba_bytes)
	wresult[rgba_image*]* legacy = jpeg_decode_n(diff_input, diff_input_length, limits)
	int error = 0
	rgba_image* image = 0
	if (result_is_error[rgba_image*](legacy)): error = result_code[rgba_image*](legacy)
	else: image = result_value[rgba_image*](legacy)
	result_free[rgba_image*](legacy)
	int reference_error = 0
	diff_image = diff_reference_decode(diff_input, diff_input_length, limits, &reference_error)
	free(limits)
	assert_equal(error, reference_error)
	diff_pixels = 0
	diff_pixels_length = 0
	if (diff_image != 0):
		diff_pixels = diff_image.pixels
		diff_pixels_length = diff_image.length
	diff_mismatches = 0
	checked_decode(diff_input_length, max_input_bytes, max_width, max_height, max_rgba_bytes)
	assert_equal(error, diff_error)
	if (image != 0):
		assert1(diff_image != 0)
		assert_equal(image.width, diff_width)
		assert_equal(image.height, diff_height)
		assert_equal(image.length, diff_length)
		assert_equal(image.width * image.height * 4, diff_length)
		assert_equal(diff_image.width, diff_width)
		assert_equal(diff_image.height, diff_height)
		assert_equal(diff_image.length, diff_length)
		int worst = 0
		for i in range(image.length):
			int delta = (image.pixels[i] & 255) - (diff_pixels[i] & 255)
			if (delta < 0): delta = 0 - delta
			if (delta > worst): worst = delta
		if (diff_basis_differences == 0): assert_equal(0, worst)
		else: assert1(worst <= 3)
		if (worst > diff_worst_delta): diff_worst_delta = worst
		rgba_image_free(image)
	else:
		assert1(diff_image == 0)
		assert_equal(0, diff_width)
		assert_equal(0, diff_height)
		assert_equal(0, diff_length)
	assert_equal(0, diff_mismatches)
	assert_equal(jpeg_decode_orientation(diff_input, diff_input_length), diff_orientation)
	diff_compared = diff_compared + 1
	return error


# The limits of image_default_limits.
int diff_decode():
	return diff_decode_limited(16777216, 8192, 8192, 67108864)


void diff_set_input(char* data, int length):
	diff_input = data
	diff_input_length = length


# File `which` of the corpus becomes diff_input; the caller frees it.
void diff_load(int which):
	int length = 0
	while (jpeg_corpus_byte(which, length) >= 0): length = length + 1
	char* data = cast(char*, malloc(length + 1))
	for i in range(length): data[i] = jpeg_corpus_byte(which, i)
	diff_set_input(data, length)


void diff_unload():
	free(diff_input)
	diff_input = 0
	diff_input_length = 0


void test_error_codes_are_image_w_s():
	assert_equal(IMAGE_BAD_FORMAT, image_bad_format_error())
	assert_equal(IMAGE_TRUNCATED, image_truncated_error())
	assert_equal(IMAGE_LIMIT, image_limit_error())
	assert_equal(IMAGE_UNSUPPORTED, image_unsupported_error())
	assert_equal(IMAGE_CHECKSUM, image_checksum_error())
	assert_equal(IMAGE_COMPRESSED_DATA, image_compressed_data_error())
	image_limits* limits = image_default_limits()
	assert_equal(limits.input_bytes, jpeg_default_max_input_bytes())
	assert_equal(limits.width, jpeg_default_max_width())
	assert_equal(limits.height, jpeg_default_max_height())
	assert_equal(limits.rgba_bytes, jpeg_default_max_rgba_bytes())
	free(limits)


# jpeg_scan.w's table against the computation it was taken from. On
# x64 the two are the same 64 bit patterns, which is what makes
# jpeg_decode_n's pixels the checked reader's there. On x86 the entries
# that differ are counted, and the comparisons below then allow the
# difference they can make.
void test_basis_table_is_the_computed_basis():
	jpeg_state* s = new jpeg_state
	jpeg_basis_fill(s)
	int differences = 0
	for x in range(8):
		for u in range(8):
			int computed = float_bits(s.basis[x * 8 + u])
			int listed = float_bits(jpeg_basis_value(x, u))
			if (computed != listed):
				differences = differences + 1
				# The same cosine rounded another way: a few parts
				# in a million.
				assert1(computed - listed < 256 && listed - computed < 256)
	free(s)
	if (__word_size__ == 8): assert_equal(0, differences)
	diff_basis_differences = differences


void test_corpus_files_agree_and_match_their_entries():
	int images = 0
	for which in range(jpeg_corpus_count()):
		diff_load(which)
		int error = diff_decode()
		assert_equal(jpeg_corpus_error(which), error)
		assert_equal(jpeg_corpus_orientation(which), diff_orientation)
		if (error == 0):
			images = images + 1
			int width = jpeg_corpus_width(which)
			int height = jpeg_corpus_height(which)
			assert_equal(width, diff_width)
			assert_equal(height, diff_height)
			# The reference pixels are a double-precision decoder's.
			for i in range(diff_length):
				int delta = (diff_pixels[i] & 255) - jpeg_corpus_pixel_byte(which, i)
				assert1(delta >= -2 && delta <= 2)
			assert_equal(-1, jpeg_corpus_pixel_byte(which, diff_length))
			# Limits at the image's size pass; one below fails.
			int length = diff_input_length
			assert_equal(0, diff_decode_limited(length, width, height, width * height * 4))
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length - 1, width, height, width * height * 4))
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length, width - 1, height, width * height * 4))
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length, width, height - 1, width * height * 4))
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length, width, height, width * height * 4 - 1))
		diff_unload()
	asserts(c"the corpus must hold images", images > 40)


void test_every_prefix_agrees():
	for which in range(jpeg_corpus_count()):
		diff_load(which)
		int whole = diff_input_length
		for cut in range(whole):
			diff_input_length = cut
			int error = diff_decode()
			# A prefix that decodes lost only bytes after the end of
			# the image.
			if (error == 0): assert_equal(0, jpeg_corpus_error(which))
		diff_input_length = whole
		diff_unload()


# A JPEG has no checksum, so a changed file may decode; the decoders
# must then produce the same image.
void test_every_bit_flip_of_the_short_files_agrees():
	int tried = 0
	for which in range(jpeg_corpus_count()):
		diff_load(which)
		if (diff_input_length <= 400):
			for bit in range(diff_input_length * 8):
				int at = bit >> 3
				int original = diff_input[at]
				diff_input[at] = original ^ (1 << (bit & 7))
				diff_decode()
				tried = tried + 1
				diff_input[at] = original
		diff_unload()
	asserts(c"bits must have been flipped", tried > 20000)


# Where the entropy-coded data of diff_input starts: the byte after the
# first scan header, or the file's length when the markers before it do
# not lead there.
int diff_scan_data_start():
	int pos = 2
	while (pos + 4 <= diff_input_length):
		if ((diff_input[pos] & 255) != 255): return diff_input_length
		int marker = diff_input[pos + 1] & 255
		int size = ((diff_input[pos + 2] & 255) << 8) | (diff_input[pos + 3] & 255)
		if (size < 2 || pos + 2 + size > diff_input_length): return diff_input_length
		pos = pos + 2 + size
		if (marker == 218): return pos
	return diff_input_length


void test_corrupted_segment_lengths_agree():
	int tried = 0
	for which in range(jpeg_corpus_count()):
		diff_load(which)
		int end = diff_scan_data_start()
		int pos = 2
		while (pos + 4 <= end):
			int size = ((diff_input[pos + 2] & 255) << 8) | (diff_input[pos + 3] & 255)
			int rest = diff_input_length - pos - 2
			for variant in range(12):
				int length = size + 1
				if (variant == 1): length = size - 1
				if (variant == 2): length = 0
				if (variant == 3): length = 1
				if (variant == 4): length = 2
				if (variant == 5): length = 3
				if (variant == 6): length = size + 4
				if (variant == 7): length = rest
				if (variant == 8): length = rest + 1
				if (variant == 9): length = 65535
				if (variant == 10): length = size + 256
				if (variant == 11): length = size - 3
				if (length == size || length < 0 || length > 65535): continue
				diff_input[pos + 2] = (length >> 8) & 255
				diff_input[pos + 3] = length & 255
				diff_decode()
				tried = tried + 1
				diff_input[pos + 2] = (size >> 8) & 255
				diff_input[pos + 3] = size & 255
			pos = pos + 2 + size
		diff_unload()
	asserts(c"segment lengths must have been corrupted", tried > 4000)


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


# Bytes of the tables, the frame and scan headers and the entropy-coded
# data of every valid file replaced: by 0xFF (data becomes a marker), by
# 0 (a marker becomes data, a count or a size becomes zero), and by
# values that make table selectors, sampling factors and code counts
# large.
void test_replaced_bytes_agree():
	char* values = c"\xff\x00\x01\x11\x44\x7f\x80\xd0\xd9\xf0"
	int tried = 0
	int decoded = 0
	diff_random_state = 4099
	for which in range(jpeg_corpus_count()):
		if (jpeg_corpus_error(which) != 0): continue
		diff_load(which)
		for at in range(diff_input_length):
			int original = diff_input[at]
			for trial in range(2):
				int value = values[diff_random() % 10]
				if (trial == 1): value = diff_random() & 255
				diff_input[at] = value
				if (diff_decode() == 0): decoded = decoded + 1
				tried = tried + 1
			diff_input[at] = original
		diff_unload()
	asserts(c"bytes must have been replaced", tried > 20000)
	# Both outcomes must be common, or the test compares one path.
	asserts(c"some damaged files must decode", decoded > 1000)
	asserts(c"some damaged files must fail", tried - decoded > 1000)


# Pixels for the encoder: noise, a smooth pattern, or flat color.
char* diff_picture(int width, int height, int kind):
	char* rgba = cast(char*, malloc(width * height * 4))
	int flat = diff_random()
	for y in range(height):
		for x in range(width):
			int i = (y * width + x) * 4
			if (kind == 0):
				rgba[i] = diff_random() & 255
				rgba[i + 1] = diff_random() & 255
				rgba[i + 2] = diff_random() & 255
			else if (kind == 1):
				rgba[i] = (x * 5 + y * 3) & 255
				rgba[i + 1] = (x * x + y) & 255
				rgba[i + 2] = ((x ^ y) * 9) & 255
			else:
				rgba[i] = flat & 255
				rgba[i + 1] = (flat >> 8) & 255
				rgba[i + 2] = (flat >> 16) & 255
			rgba[i + 3] = 255
	return rgba


void test_encoded_images_agree():
	diff_random_state = 9331
	int images = 0
	for round in range(120):
		int width = 1 + diff_random() % 40
		int height = 1 + diff_random() % 40
		# A few have many rows of MCUs.
		if (round % 40 == 7):
			width = 150 + diff_random() % 200
			height = 150 + diff_random() % 200
		int quality = 1 + diff_random() % 100
		int subsampling = JPEG_SUBSAMPLE_420
		if (round & 1): subsampling = JPEG_SUBSAMPLE_444
		char* rgba = diff_picture(width, height, round % 3)
		string_builder* file = jpeg_encode_rgba_ex(width, height, rgba, quality, subsampling)
		assert1(file != 0)
		free(rgba)
		diff_set_input(file.data, file.length)
		assert_equal(0, diff_decode())
		assert_equal(width, diff_width)
		assert_equal(height, diff_height)
		assert_equal(1, diff_orientation)
		images = images + 1
		# Random bytes changed, anywhere in the file.
		int trials = 40
		if (file.length > 4000): trials = 12
		for trial in range(trials):
			int target = diff_random() % file.length
			int original = file.data[target]
			file.data[target] = diff_random() & 255
			if ((trial & 3) == 0): file.data[target] = 255
			diff_decode()
			file.data[target] = original
		# Cut short: a few random cuts and the last bytes.
		for trial in range(8):
			diff_input_length = diff_random() % file.length
			if (trial >= 4): diff_input_length = file.length - 1 - (trial - 4)
			assert1(diff_decode() != 0)
		diff_input = 0
		diff_input_length = 0
		string_free(file)
	assert_equal(120, images)


void diff_store_be32(char* at, int value):
	at[0] = (value >> 24) & 255
	at[1] = (value >> 16) & 255
	at[2] = (value >> 8) & 255
	at[3] = value & 255


int diff_load_be32(char* at):
	return ((at[0] & 255) << 24) | ((at[1] & 255) << 16) | ((at[2] & 255) << 8) | (at[3] & 255)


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
	if (__word_size__ == 8): return c"bin/safe_jpeg_diff_tool64"
	return c"bin/safe_jpeg_diff_tool32"


# tests/safe_jpeg_tool.w is this decoder with no unsafe: block anywhere.
# Compile it under --safe, pipe a file through it and compare what it
# writes with the raw-pointer instantiation's image.
void test_checked_tool_decodes_a_file():
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, diff_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_jpeg_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, diff_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))

	diff_random_state = 77
	char* rgba = diff_picture(403, 301, 1)
	string_builder* file = jpeg_encode_rgba_ex(403, 301, rgba, 85, JPEG_SUBSAMPLE_420)
	assert1(file != 0)
	free(rgba)
	char* source = strjoin(diff_tool_path(), c".jpg")
	wstream* out = stream_open_write(source)
	assert1(out != 0)
	stream_write(out, file.data, file.length)
	stream_close(out)

	char* output_path = strjoin(diff_tool_path(), c".rgba")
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

	image_limits* limits = image_default_limits()
	int error = 0
	rgba_image* image = diff_reference_decode(file.data, file.length, limits, &error)
	free(limits)
	assert_equal(0, error)
	assert_equal(403, image.width)
	assert_equal(301, image.height)
	string_builder* written = diff_read_file(output_path)
	assert_equal(image.length + 8, written.length)
	assert_equal(image.width, diff_load_be32(written.data))
	assert_equal(image.height, diff_load_be32(written.data + 4))
	for i in range(image.length):
		if (image.pixels[i] != written.data[8 + i]): assert1(0)
	string_free(written)
	string_free(file)
	rgba_image_free(image)
	unlink(output_path)
	unlink(source)
	unlink(diff_tool_path())
	free(output_path)
	free(source)


# The unchecked filter: standard input is one JPEG file, standard
# output its width, height and pixels, the exit status the error less
# 700.
int diff_filter():
	wstream* in = stdin_reader()
	string_builder* file = string_new()
	stream_read_all(in, file)
	wresult[rgba_image*]* result = jpeg_decode_n(file.data, file.length, 0)
	if (result_is_error[rgba_image*](result)): return result_code[rgba_image*](result) - 700
	rgba_image* image = result_value[rgba_image*](result)
	char[8] sizes
	diff_store_be32(sizes, image.width)
	diff_store_be32(&sizes[4], image.height)
	if (write(1, sizes, 8) != 8): return 7
	int written = 0
	while (written < image.length):
		int count = write(1, image.pixels + written, image.length - written)
		if (count <= 0): return 7
		written = written + count
	return 0


int main(int argc, char** argv):
	if ((argc > 1) && (strcmp(argv[1], c"decode") == 0)): return diff_filter()
	test_error_codes_are_image_w_s()
	test_basis_table_is_the_computed_basis()
	test_corpus_files_agree_and_match_their_entries()
	test_every_prefix_agrees()
	test_every_bit_flip_of_the_short_files_agrees()
	test_corrupted_segment_lengths_agree()
	test_replaced_bytes_agree()
	test_encoded_images_agree()
	test_checked_tool_decodes_a_file()
	rgba_image_free(diff_image)
	asserts(c"the corpus must exercise the comparison", diff_compared > 50000)
	print(c"safe_jpeg_diff: ")
	print(itoa(diff_compared))
	print(c" comparisons agree; basis entries that differ from the table: ")
	print(itoa(diff_basis_differences))
	print(c"; largest pixel difference from jpeg_decode_n: ")
	println(itoa(diff_worst_delta))
	return 0
