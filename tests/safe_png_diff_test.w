# wbuild: x64
# wbuild: timeout=900000
# wbuild: deps=tests/safe_png_tool.w
# wbuild: deps=docs/images/android_demo_dark.png deps=docs/images/ui_demo_dark.png deps=docs/images/ui_demo_shell_menu.png
# wbuild: deps=tests/data/color_glyphs/bitmap.png deps=tests/data/color_glyphs/colr.png
# The checked PNG decoder against the unchecked one (issue #933, unit
# A4b). graphics/image/png.w and png_checked.w run the same decoder
# (png_scan.w, over the shared CRC-32, Adler-32, zlib and DEFLATE
# sources), one instantiated with char* and one with checked slices; the
# storage and the entry points around it exist twice. This program is
# compiled in default mode and holds both: the legacy side is ordinary
# unchecked code, the checked_* functions use checked types and are
# therefore checked without --safe, and the bridge_* functions between
# them pass one scalar at a time.
#
# For every file below the two decoders must agree on the error code,
# the width and height, and every pixel byte. A checked decoder that
# trapped where the unchecked one reports an error would end this
# program, so reaching the summary line is the check that no input
# traps:
#
#   - every file of tests/safe_png_corpus.w, also against its expected
#     result, and under limits just below and at its size;
#   - every prefix of every corpus file, and every single-bit flip of
#     the short ones;
#   - every chunk length of every valid corpus file replaced by nearby
#     and extreme values;
#   - every scanline's filter byte of every valid corpus file replaced
#     by each filter type and by an invalid one, with the image data
#     recompressed and the checksums made right again;
#   - generated files of every color type, bit depth and interlace
#     method with random scanline bytes, filter types, palettes and
#     transparency, some of them broken, compressed at each level, with
#     random corruptions of the compressed data under valid checksums;
#   - PNG files from this repository.
#
# Run as `safe_png_diff_test decode < file.png > pixels` it is the
# unchecked half of a speed comparison instead: tests/safe_png_tool.w is
# the same filter compiled under --safe
# (docs/projects/safe_mode_adoption.md has the numbers). The last test
# compiles that tool and pipes a file through both.
import lib.lib
import lib.assert
import lib.result
import lib.process
import lib.stream
import lib.safe_vector
import lib.safe_buffer
import structures.string
import libs.extras.compress.crc32
import libs.extras.compress.zlib
import graphics.image.image
import graphics.image.png
import graphics.image.png_checked
import tests.safe_png_corpus


# What the bridge carries: the file the unchecked side set up, the
# unchecked decoder's pixels, and the checked decoder's result.
char* diff_input
int diff_input_length
char* diff_pixels
int diff_pixels_length
int diff_error
int diff_width
int diff_height
int diff_length
int diff_mismatches
int diff_compared


int bridge_input_byte(int index):
	int value = 0
	unsafe:
		value = diff_input[index] & 255
	return value


# One pixel byte of the checked decoder's image, compared on arrival
# with the unchecked decoder's.
void bridge_pixel_byte(int index, int value):
	unsafe:
		if (index >= diff_pixels_length || (diff_pixels[index] & 255) != value): diff_mismatches = diff_mismatches + 1


void bridge_result(int error, int width, int height, int length):
	unsafe:
		diff_error = error
		diff_width = width
		diff_height = height
		diff_length = length


void checked_decode(int input_length, int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	own WBuffer[byte]* input = buffer_new[byte]()
	for i in range(input_length): buffer_push[byte](input, cast(byte, bridge_input_byte(i)))
	own png_decoded* image = png_decode_bytes(buffer_view[byte](input), max_input_bytes, max_width, max_height, max_rgba_bytes)
	ref WByteString* pixels = image.pixels
	ref byte[] rgba = byte_string_view(pixels)
	for i in range(rgba.length): bridge_pixel_byte(i, rgba[i] & 255)
	bridge_result(image.error, image.width, image.height, rgba.length)


# Decodes diff_input with both decoders under the given limits and
# requires the same result. Returns the error code.
int diff_decode_limited(int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	image_limits* limits = new image_limits(max_input_bytes, max_width, max_height, max_rgba_bytes)
	wresult[rgba_image*]* legacy = png_decode_n(diff_input, diff_input_length, limits)
	free(limits)
	int error = 0
	rgba_image* image = 0
	if (result_is_error[rgba_image*](legacy)): error = result_code[rgba_image*](legacy)
	else: image = result_value[rgba_image*](legacy)
	result_free[rgba_image*](legacy)
	diff_pixels = 0
	diff_pixels_length = 0
	if (image != 0):
		diff_pixels = image.pixels
		diff_pixels_length = image.length
	diff_mismatches = 0
	checked_decode(diff_input_length, max_input_bytes, max_width, max_height, max_rgba_bytes)
	assert_equal(error, diff_error)
	if (image != 0):
		assert_equal(image.width, diff_width)
		assert_equal(image.height, diff_height)
		assert_equal(image.length, diff_length)
		assert_equal(image.width * image.height * 4, diff_length)
	else:
		assert_equal(0, diff_width)
		assert_equal(0, diff_height)
		assert_equal(0, diff_length)
	assert_equal(0, diff_mismatches)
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
	while (png_corpus_byte(which, length) >= 0): length = length + 1
	char* data = cast(char*, malloc(length + 1))
	for i in range(length): data[i] = png_corpus_byte(which, i)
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
	assert_equal(limits.input_bytes, png_default_max_input_bytes())
	assert_equal(limits.width, png_default_max_width())
	assert_equal(limits.height, png_default_max_height())
	assert_equal(limits.rgba_bytes, png_default_max_rgba_bytes())
	free(limits)


void test_corpus_files_agree_and_match_their_entries():
	int images = 0
	for which in range(png_corpus_count()):
		diff_load(which)
		int error = diff_decode()
		assert_equal(png_corpus_error(which), error)
		if (error == 0):
			images = images + 1
			int width = png_corpus_width(which)
			int height = png_corpus_height(which)
			assert_equal(width, diff_width)
			assert_equal(height, diff_height)
			# diff_pixels is the unchecked decoder's image, which the
			# checked one was just found equal to.
			for i in range(diff_length): assert_equal(png_corpus_pixel_byte(which, i), diff_pixels[i] & 255)
			assert_equal(-1, png_corpus_pixel_byte(which, diff_length))
			free(diff_pixels)
			# Limits at the image's size pass; one below fails.
			int length = diff_input_length
			assert_equal(0, diff_decode_limited(length, width, height, width * height * 4))
			free(diff_pixels)
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length - 1, width, height, width * height * 4))
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length, width - 1, height, width * height * 4))
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length, width, height - 1, width * height * 4))
			assert_equal(IMAGE_LIMIT, diff_decode_limited(length, width, height, width * height * 4 - 1))
		diff_unload()
	asserts(c"the corpus must hold images", images > 50)


void test_every_prefix_agrees():
	for which in range(png_corpus_count()):
		diff_load(which)
		int whole = diff_input_length
		for cut in range(whole):
			diff_input_length = cut
			int error = diff_decode()
			# A cut image is an error; so is a cut broken file, except
			# that its trailing bytes may have been what broke it.
			if (png_corpus_error(which) == 0): assert1(error != 0)
			if (error == 0): free(diff_pixels)
		diff_input_length = whole
		diff_unload()


void test_every_bit_flip_agrees():
	for which in range(png_corpus_count()):
		diff_load(which)
		if (diff_input_length <= 140):
			for bit in range(diff_input_length * 8):
				int at = bit >> 3
				int original = diff_input[at]
				diff_input[at] = original ^ (1 << (bit & 7))
				int error = diff_decode()
				# Lengths, types and data are all under a CRC.
				if (png_corpus_error(which) == 0): assert1(error != 0)
				if (error == 0): free(diff_pixels)
				diff_input[at] = original
		diff_unload()


void diff_store_be32(char* at, int value):
	at[0] = (value >> 24) & 255
	at[1] = (value >> 16) & 255
	at[2] = (value >> 8) & 255
	at[3] = value & 255


int diff_load_be32(char* at):
	return ((at[0] & 255) << 24) | ((at[1] & 255) << 16) | ((at[2] & 255) << 8) | (at[3] & 255)


# The 31-bit part of a chunk length (the files here keep bit 31 clear).
int diff_chunk_length(char* at):
	return ((at[0] & 127) << 24) | ((at[1] & 255) << 16) | ((at[2] & 255) << 8) | (at[3] & 255)


void test_corrupted_chunk_lengths_agree():
	int tried = 0
	for which in range(png_corpus_count()):
		if (png_corpus_error(which) != 0): continue
		diff_load(which)
		int pos = 8
		while (pos + 12 <= diff_input_length):
			int size = diff_chunk_length(diff_input + pos)
			char[4] saved
			for i in range(4): saved[i] = diff_input[pos + i]
			for variant in range(9):
				int length = size + 1
				if (variant == 1): length = size - 1
				if (variant == 2): length = 0
				if (variant == 3): length = size + 4
				if (variant == 4): length = diff_input_length - pos - 12
				if (variant == 5): length = diff_input_length - pos - 11
				if (variant == 6): length = 0x7fffffff
				if (variant == 7): length = size + 256
				if (length == size || length < 0): continue
				diff_store_be32(diff_input + pos, length)
				# The top bit, which no 31-bit length has.
				if (variant == 8):
					diff_store_be32(diff_input + pos, size)
					diff_input[pos] = diff_input[pos] | 128
				assert1(diff_decode() != 0)
				tried = tried + 1
				for i in range(4): diff_input[pos + i] = saved[i]
			pos = pos + size + 12
		assert_equal(diff_input_length, pos)
		diff_unload()
	asserts(c"chunk lengths must have been corrupted", tried > 1000)


void diff_put_be32(string_builder* out, int value):
	string_append_char(out, (value >> 24) & 255)
	string_append_char(out, (value >> 16) & 255)
	string_append_char(out, (value >> 8) & 255)
	string_append_char(out, value & 255)


void diff_put_chunk(string_builder* out, char* kind, char* bytes, int length):
	diff_put_be32(out, length)
	int start = out.length
	string_append_bytes(out, kind, 4)
	if (length > 0): string_append_bytes(out, bytes, length)
	diff_put_be32(out, crc32_of(out.data + start, length + 4))


int diff_is_chunk(char* at, char* kind):
	return at[4] == kind[0] && at[5] == kind[1] && at[6] == kind[2] && at[7] == kind[3]


# Bytes of one scanline of `pass_width` pixels, without its filter byte.
int diff_row_bytes(int pass_width, int channels, int depth):
	return (pass_width * channels * depth + 7) / 8


int diff_channels(int color):
	if (color == 2): return 3
	if (color == 4): return 2
	if (color == 6): return 4
	return 1


# The size of the scanline data of an image, filter bytes included.
int diff_raw_size(int width, int height, int depth, int color, int interlace):
	int passes = 1
	if (interlace): passes = 7
	int total = 0
	for pass in range(passes):
		int pass_width = png_pass_size(width, pass, interlace, 0)
		int pass_height = png_pass_size(height, pass, interlace, 1)
		if (pass_width == 0 || pass_height == 0): continue
		total = total + pass_height * (diff_row_bytes(pass_width, diff_channels(color), depth) + 1)
	return total


# The offset in the scanline data of the filter byte of row `row`
# (counting through the passes), or -1 past the last row.
int diff_filter_offset(int width, int height, int depth, int color, int interlace, int row):
	int passes = 1
	if (interlace): passes = 7
	int offset = 0
	for pass in range(passes):
		int pass_width = png_pass_size(width, pass, interlace, 0)
		int pass_height = png_pass_size(height, pass, interlace, 1)
		if (pass_width == 0 || pass_height == 0): continue
		int line = diff_row_bytes(pass_width, diff_channels(color), depth) + 1
		if (row < pass_height): return offset + row * line
		row = row - pass_height
		offset = offset + pass_height * line
	return -1


# Rewrites the valid PNG in `file` with `raw` as its scanline data:
# every chunk before the first IDAT, one IDAT, IEND.
string_builder* diff_with_scanlines(char* file, int length, char* raw, int raw_length):
	string_builder* out = string_new()
	string_append_bytes(out, file, 8)
	int pos = 8
	while (pos + 12 <= length && !diff_is_chunk(file + pos, c"IDAT")):
		int size = diff_chunk_length(file + pos)
		string_append_bytes(out, file + pos, size + 12)
		pos = pos + size + 12
	zlib_result* packed = zlib_compress(raw, raw_length, DEFLATE_LEVEL_FAST())
	diff_put_chunk(out, c"IDAT", packed.data, packed.length)
	zlib_result_free(packed)
	diff_put_chunk(out, c"IEND", c"", 0)
	return out


# The scanline data of the valid PNG in `file`.
zlib_result* diff_scanlines(char* file, int length):
	string_builder* packed = string_new()
	int pos = 8
	while (pos + 12 <= length):
		int size = diff_chunk_length(file + pos)
		if (diff_is_chunk(file + pos, c"IDAT")): string_append_bytes(packed, file + pos + 8, size)
		pos = pos + size + 12
	wresult[zlib_result*]* unpacked = zlib_decompress(packed.data, packed.length, 0)
	assert1(result_is_ok[zlib_result*](unpacked))
	zlib_result* raw = result_value[zlib_result*](unpacked)
	result_free[zlib_result*](unpacked)
	string_free(packed)
	return raw


void test_corrupted_filter_bytes_agree():
	int tried = 0
	int rejected = 0
	for which in range(png_corpus_count()):
		if (png_corpus_error(which) != 0): continue
		diff_load(which)
		char* file = diff_input
		int length = diff_input_length
		int width = diff_load_be32(file + 16)
		int height = diff_load_be32(file + 20)
		int depth = file[24] & 255
		int color = file[25] & 255
		int interlace = file[28] & 255
		zlib_result* raw = diff_scanlines(file, length)
		assert_equal(diff_raw_size(width, height, depth, color, interlace), raw.length)
		int row = 0
		while (1):
			int at = diff_filter_offset(width, height, depth, color, interlace, row)
			if (at < 0): break
			int original = raw.data[at]
			for filter in range(7):
				# Five filter types, then two values no PNG has.
				int value = filter
				if (filter == 6): value = 255
				if (value == (original & 255)): continue
				raw.data[at] = value
				string_builder* damaged = diff_with_scanlines(file, length, raw.data, raw.length)
				diff_set_input(damaged.data, damaged.length)
				int error = diff_decode()
				if (filter >= 5):
					assert_equal(IMAGE_BAD_FORMAT, error)
					rejected = rejected + 1
				else if (error == 0): free(diff_pixels)
				# Another filter type gives other pixels, which may be
				# palette indexes past the palette.
				else: assert_equal(IMAGE_BAD_FORMAT, error)
				string_free(damaged)
				tried = tried + 1
			raw.data[at] = original
			row = row + 1
		zlib_result_free(raw)
		diff_set_input(file, length)
		diff_unload()
	asserts(c"filter bytes must have been corrupted", tried > 2000 && rejected > 600)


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


# A PNG file of the given shape around `raw` as its scanline data, with
# a random palette and, when `transparency` is set, a tRNS chunk; the
# image data is compressed at `level` and split into `pieces` IDAT
# chunks.
string_builder* diff_build(int width, int height, int depth, int color, int interlace, char* raw, int raw_length, int palette_count, int transparency, int level, int pieces):
	string_builder* out = string_new()
	string_append_char(out, 137)
	string_append(out, c"PNG\r\n")
	string_append_char(out, 26)
	string_append_char(out, 10)
	char[13] header
	diff_store_be32(header, width)
	diff_store_be32(&header[4], height)
	header[8] = depth
	header[9] = color
	header[10] = 0
	header[11] = 0
	header[12] = interlace
	diff_put_chunk(out, c"IHDR", header, 13)
	char[768] table
	for i in range(768): table[i] = diff_random() & 255
	if (palette_count > 0): diff_put_chunk(out, c"PLTE", table, palette_count * 3)
	if (transparency):
		char[256] alpha
		for i in range(256): alpha[i] = diff_random() & 255
		int alpha_bytes = 2
		if (color == 2): alpha_bytes = 6
		if (color == 3): alpha_bytes = 1 + diff_random() % palette_count
		# 16-bit samples of a shallower image keep to its range, so
		# that some pixels match.
		if (color != 3 && depth < 16):
			for i in range(3):
				alpha[i * 2] = 0
				alpha[i * 2 + 1] = alpha[i * 2 + 1] & ((1 << depth) - 1)
		diff_put_chunk(out, c"tRNS", alpha, alpha_bytes)
	zlib_result* packed = zlib_compress(raw, raw_length, level)
	int at = 0
	for piece in range(pieces):
		int size = packed.length - at
		if (piece + 1 < pieces): size = diff_random() % (size + 1)
		diff_put_chunk(out, c"IDAT", packed.data + at, size)
		at = at + size
	zlib_result_free(packed)
	diff_put_chunk(out, c"IEND", c"", 0)
	return out


# Recomputes the CRC of every chunk of the PNG in `file`.
void diff_fix_checksums(char* file, int length):
	int pos = 8
	while (pos + 12 <= length):
		int size = diff_chunk_length(file + pos)
		diff_store_be32(file + pos + 8 + size, crc32_of(file + pos + 4, size + 4))
		pos = pos + size + 12


void test_generated_files_agree():
	diff_random_state = 9331
	# Color type and bit depth pairs, PNG specification table 11.1.
	char* colors = c"\x00\x00\x00\x00\x00\x02\x02\x03\x03\x03\x03\x04\x04\x06\x06"
	char* depths = c"\x01\x02\x04\x08\x10\x08\x10\x01\x02\x04\x08\x08\x10\x08\x10"
	int images = 0
	int failures = 0
	for round in range(40):
		for shape in range(15):
			int color = colors[shape]
			int depth = depths[shape]
			int interlace = diff_random() & 1
			int width = 1 + diff_random() % 40
			int height = 1 + diff_random() % 40
			# A few are large enough for several DEFLATE windows.
			if (round == 7 && (shape & 3) == 1):
				width = 150 + diff_random() % 200
				height = 150 + diff_random() % 200
			int raw_length = diff_raw_size(width, height, depth, color, interlace)
			char* raw = cast(char*, malloc(raw_length + 1))
			# Any bytes are scanline data; kind 1 keeps them compressible
			# so that the stream has matches.
			int kind = diff_random() % 3
			for i in range(raw_length):
				if (kind == 1): raw[i] = (i / 7) & 3
				else: raw[i] = diff_random() & 255
			int palette_count = 0
			if (color == 3):
				palette_count = 1 << depth
				# One file in four has a short palette, and so indexes
				# past it unless the samples happen to be small.
				if ((diff_random() & 3) == 0): palette_count = 1 + diff_random() % palette_count
				if (kind == 1 && palette_count < 4 && depth >= 2): palette_count = 4
			int row = 0
			while (1):
				int at = diff_filter_offset(width, height, depth, color, interlace, row)
				if (at < 0): break
				raw[at] = diff_random() % 5
				row = row + 1
			# One file in sixteen has a filter type no PNG has.
			if ((diff_random() & 15) == 0): raw[diff_filter_offset(width, height, depth, color, interlace, diff_random() % row)] = 5 + diff_random() % 251
			int transparency = (color == 0 || color == 2 || color == 3) && (diff_random() & 1)
			string_builder* file = diff_build(width, height, depth, color, interlace, raw, raw_length, palette_count, transparency, diff_random() % 3, 1 + diff_random() % 3)
			diff_set_input(file.data, file.length)
			int error = diff_decode()
			if (error == 0):
				images = images + 1
				assert_equal(width, diff_width)
				assert_equal(height, diff_height)
				free(diff_pixels)
			else:
				failures = failures + 1
				assert_equal(IMAGE_BAD_FORMAT, error)
			# The same file with bytes of its image data changed and
			# every checksum made right: the damage reaches the zlib
			# and DEFLATE readers and the filters.
			for trial in range(6):
				int pos = 8
				while (!diff_is_chunk(file.data + pos, c"IDAT") || diff_chunk_length(file.data + pos) == 0):
					if (diff_is_chunk(file.data + pos, c"IEND")): break
					pos = pos + diff_chunk_length(file.data + pos) + 12
				int size = diff_chunk_length(file.data + pos)
				if (size == 0): break
				int target = pos + 8 + diff_random() % size
				int original = file.data[target]
				file.data[target] = diff_random() & 255
				diff_fix_checksums(file.data, file.length)
				if (diff_decode() == 0): free(diff_pixels)
				file.data[target] = original
			diff_fix_checksums(file.data, file.length)
			# One scanline byte short, and one long.
			string_builder* short_data = diff_build(width, height, depth, color, interlace, raw, raw_length - 1, palette_count, transparency, 1, 1)
			diff_set_input(short_data.data, short_data.length)
			int short_error = diff_decode()
			assert1(short_error == IMAGE_COMPRESSED_DATA || short_error == IMAGE_BAD_FORMAT)
			string_free(short_data)
			raw[raw_length] = 0
			string_builder* long_data = diff_build(width, height, depth, color, interlace, raw, raw_length + 1, palette_count, transparency, 1, 1)
			diff_set_input(long_data.data, long_data.length)
			assert_equal(IMAGE_COMPRESSED_DATA, diff_decode())
			string_free(long_data)
			string_free(file)
			free(raw)
	diff_input = 0
	asserts(c"generated files must decode and must fail", images > 300 && failures > 30)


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


void diff_repository_file(char* path, int width, int height):
	string_builder* file = diff_read_file(path)
	diff_set_input(file.data, file.length)
	assert_equal(0, diff_decode())
	assert_equal(width, diff_width)
	assert_equal(height, diff_height)
	free(diff_pixels)
	# Cut in the middle, and with the last chunk gone.
	diff_input_length = file.length / 2
	assert1(diff_decode() != 0)
	diff_input_length = file.length - 12
	assert_equal(IMAGE_TRUNCATED, diff_decode())
	diff_input = 0
	string_free(file)


void test_repository_files_agree():
	diff_repository_file(c"docs/images/android_demo_dark.png", 720, 1600)
	diff_repository_file(c"docs/images/ui_demo_dark.png", 320, 680)
	diff_repository_file(c"docs/images/ui_demo_shell_menu.png", 900, 600)
	diff_repository_file(c"tests/data/color_glyphs/bitmap.png", 400, 130)
	diff_repository_file(c"tests/data/color_glyphs/colr.png", 320, 84)


char* diff_arch():
	if (__word_size__ == 8): return c"x64"
	return c"x86"


char* diff_tool_path():
	if (__word_size__ == 8): return c"bin/safe_png_diff_tool64"
	return c"bin/safe_png_diff_tool32"


# tests/safe_png_tool.w is this decoder with no unsafe: block anywhere.
# Compile it under --safe, pipe a file through it and compare what it
# writes with the unchecked decoder's image.
void test_checked_tool_decodes_a_file():
	char** compiling = strv_new(7)
	strv_set(compiling, 0, c"bin/wv2")
	strv_set(compiling, 1, diff_arch())
	strv_set(compiling, 2, c"--safe")
	strv_set(compiling, 3, c"--strict")
	strv_set(compiling, 4, c"tests/safe_png_tool.w")
	strv_set(compiling, 5, c"-o")
	strv_set(compiling, 6, diff_tool_path())
	process_result* compiled = process_run(compiling[0], compiling, 0, 0, 120000)
	assert1(compiled != 0)
	if (compiled.status): print(compiled.stderr_text)
	assert_equal(0, compiled.status)
	process_result_free(compiled)
	free(cast(void*, compiling))

	char* source = c"docs/images/ui_demo_shell_menu.png"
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

	string_builder* file = diff_read_file(source)
	wresult[rgba_image*]* decoded = png_decode_n(file.data, file.length, 0)
	assert1(result_is_ok[rgba_image*](decoded))
	rgba_image* image = result_value[rgba_image*](decoded)
	result_free[rgba_image*](decoded)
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
	unlink(diff_tool_path())
	free(output_path)


# The unchecked filter: standard input is one PNG file, standard output
# its width, height and pixels, the exit status the error less 700.
int diff_filter():
	wstream* in = stdin_reader()
	string_builder* file = string_new()
	stream_read_all(in, file)
	wresult[rgba_image*]* result = png_decode_n(file.data, file.length, 0)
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
	test_corpus_files_agree_and_match_their_entries()
	test_every_prefix_agrees()
	test_every_bit_flip_agrees()
	test_corrupted_chunk_lengths_agree()
	test_corrupted_filter_bytes_agree()
	test_generated_files_agree()
	test_repository_files_agree()
	test_checked_tool_decodes_a_file()
	asserts(c"the corpus must exercise the comparison", diff_compared > 50000)
	print(c"safe_png_diff: ")
	print(itoa(diff_compared))
	println(c" comparisons agree")
	return 0
