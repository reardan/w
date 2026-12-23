# Checked PNG decoding (graphics/image/png_checked.w over the shared
# decoder graphics/image/png_scan.w and the checked zlib and DEFLATE
# readers), compiled under --safe by tests/safe_png_runtime_test.w and
# under every optimization configuration by tests/safe_opt_diff_test.w.
# A failed check prints its number and exits 1.
#
# The libraries under test contain no unsafe: block. This program has
# two of its own, both reading the debug allocator's live count, and
# imports tests/safe_png_corpus.w, whose four hold the corpus's string
# literals.
import lib.safe
import lib.safe_vector
import lib.safe_buffer
import lib.memory_debug
import libs.extras.compress.crc32_scan
import libs.extras.compress.adler32_scan
import graphics.image.image_codes
import graphics.image.png_checked
import tests.safe_png_corpus


own WBuffer[byte]* file_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while (1):
		int next = png_corpus_byte(which, i)
		if (next < 0): break
		buffer_push[byte](out, cast(byte, next))
		i = i + 1
	return out


own png_decoded* decode(ref byte[] data):
	return png_decode_default(data)


int pixel_count(ref png_decoded* image):
	ref WByteString* pixels = image.pixels
	return byte_string_length(pixels)


# 1 when an image is what a failed decode must return: no size and no
# pixels.
int is_empty(ref png_decoded* image):
	return image.width == 0 && image.height == 0 && pixel_count(image) == 0


# Decodes file `which` and compares the result with its corpus entry.
# Returns 0 when it agrees.
int file_check(int which):
	own WBuffer[byte]* file = file_bytes(which)
	own png_decoded* image = decode(buffer_view[byte](file))
	int expected = png_corpus_error(which)
	if (image.error != expected): return 1
	if (expected != 0):
		if (is_empty(image) == 0): return 2
		return 0
	if (image.width != png_corpus_width(which) || image.height != png_corpus_height(which)): return 3
	ref WByteString* pixels = image.pixels
	ref byte[] rgba = byte_string_view(pixels)
	if (rgba.length != image.width * image.height * 4): return 4
	for i in range(rgba.length):
		if ((rgba[i] & 255) != png_corpus_pixel_byte(which, i)): return 5
	if (png_corpus_pixel_byte(which, rgba.length) >= 0): return 6
	return 0


int corpus():
	for which in range(png_corpus_count()):
		int failed = file_check(which)
		if (failed): return 10000 + which * 10 + failed
	return 0


# Every proper prefix of a file is an error, never a trap and never an
# image. The longer files are cut at every seventh byte.
int prefixes():
	for which in range(png_corpus_count()):
		if (png_corpus_error(which) != 0): continue
		own WBuffer[byte]* whole = file_bytes(which)
		ref byte[] bytes = buffer_view[byte](whole)
		int stride = 1
		if (bytes.length > 200): stride = 7
		int cut = 0
		while (cut < bytes.length):
			own png_decoded* image = decode(bytes[0:cut])
			if (image.error < image_bad_format_error() || image.error > image_compressed_data_error()): return 20000 + which
			if (is_empty(image) == 0): return 21000 + which
			cut = cut + stride
	return 0


# Every chunk carries a CRC over its type and bytes, and its length
# decides where that CRC is read, so every single-bit corruption of a
# file is an error. The check is that each is a clean one.
int corruptions():
	for which in range(png_corpus_count()):
		if (png_corpus_error(which) != 0): continue
		own WBuffer[byte]* damaged = file_bytes(which)
		int length = buffer_length[byte](damaged)
		if (length > 130): continue
		for bit in range(length * 8):
			int at = bit >> 3
			int original = buffer_get[byte](damaged, at) & 255
			buffer_set[byte](damaged, at, cast(byte, original ^ (1 << (bit & 7))))
			own png_decoded* image = decode(buffer_view[byte](damaged))
			if (image.error < image_bad_format_error() || image.error > image_compressed_data_error()): return 30000 + which
			if (is_empty(image) == 0): return 31000 + which
			buffer_set[byte](damaged, at, cast(byte, original))
	return 0


void put_be32(refmut WBuffer[byte]* out, int value):
	buffer_push[byte](out, cast(byte, (value >> 24) & 255))
	buffer_push[byte](out, cast(byte, (value >> 16) & 255))
	buffer_push[byte](out, cast(byte, (value >> 8) & 255))
	buffer_push[byte](out, cast(byte, value & 255))


# Appends one chunk: its length, the four type letters, `body` and the
# CRC of type and body.
void put_chunk(refmut WBuffer[byte]* out, ref int[] crc_table, int a, int b, int c, int d, ref byte[] body):
	put_be32(out, body.length)
	int start = buffer_length[byte](out)
	buffer_push[byte](out, cast(byte, a))
	buffer_push[byte](out, cast(byte, b))
	buffer_push[byte](out, cast(byte, c))
	buffer_push[byte](out, cast(byte, d))
	for value in body: buffer_push[byte](out, value)
	int crc = 0
	ref byte[] written = buffer_view[byte](out)
	crc = crc32_run(crc_table, 0, written, start, body.length + 4)
	put_be32(out, crc)


# The filtered byte the generated images store at column x of row y.
int sample_byte(int x, int y, int filter):
	# "Up" rows all hold the same bytes, so row y reconstructs to y + 1
	# times them; "sub" rows hold one value, so each pixel adds it again.
	if (filter == 2): return (x * 5 + 3) & 255
	if (filter == 1): return 7
	return (x * 3 + y * 11) & 255


# What that byte must reconstruct to; `pixel_bytes` is the filter's
# distance to the left.
int expected_byte(int x, int y, int filter, int pixel_bytes):
	if (filter == 2): return ((x * 5 + 3) * (y + 1)) & 255
	if (filter == 1): return (7 * (x / pixel_bytes + 1)) & 255
	return (x * 3 + y * 11) & 255


# The scanline bytes of a generated image as a zlib stream of stored
# blocks: `rows` scanlines of `row_bytes` bytes, each after a filter
# byte. The bytes are sample_byte's.
own WBuffer[byte]* stored_scanlines(int rows, int row_bytes, int filter, int bad_row):
	own WBuffer[byte]* raw = buffer_new[byte]()
	for y in range(rows):
		int kind = filter
		if (y == bad_row): kind = 9
		buffer_push[byte](raw, cast(byte, kind))
		for x in range(row_bytes): buffer_push[byte](raw, cast(byte, sample_byte(x, y, filter)))
	ref byte[] bytes = buffer_view[byte](raw)
	own WBuffer[byte]* stream = buffer_new[byte]()
	buffer_push[byte](stream, cast(byte, 0x78))
	buffer_push[byte](stream, cast(byte, 1))
	int at = 0
	while (1):
		int count = bytes.length - at
		if (count > 65535): count = 65535
		int last = at + count == bytes.length
		buffer_push[byte](stream, cast(byte, last))
		buffer_push[byte](stream, cast(byte, count & 255))
		buffer_push[byte](stream, cast(byte, count >> 8))
		buffer_push[byte](stream, cast(byte, (count ^ 65535) & 255))
		buffer_push[byte](stream, cast(byte, (count ^ 65535) >> 8))
		for i in range(at, at + count): buffer_push[byte](stream, bytes[i])
		at = at + count
		if (last): break
	refmut WBuffer[byte]* tail = stream
	put_be32(tail, adler32_run(1, bytes, 0, bytes.length))
	return stream


# A width x height eight-bit RGBA file (color type 6) whose rows all use
# `filter`; row `bad_row`, if there is one, has filter type 9.
own WBuffer[byte]* generated_file(ref int[] crc_table, int width, int height, int filter, int bad_row):
	own WBuffer[byte]* file = buffer_new[byte]()
	refmut WBuffer[byte]* out = file
	buffer_push[byte](out, cast(byte, 137))
	buffer_push[byte](out, cast(byte, 'P'))
	buffer_push[byte](out, cast(byte, 'N'))
	buffer_push[byte](out, cast(byte, 'G'))
	buffer_push[byte](out, cast(byte, 13))
	buffer_push[byte](out, cast(byte, 10))
	buffer_push[byte](out, cast(byte, 26))
	buffer_push[byte](out, cast(byte, 10))
	own WBuffer[byte]* header = buffer_new[byte]()
	refmut WBuffer[byte]* fields = header
	put_be32(fields, width)
	put_be32(fields, height)
	buffer_push[byte](fields, cast(byte, 8))
	buffer_push[byte](fields, cast(byte, 6))
	buffer_push[byte](fields, cast(byte, 0))
	buffer_push[byte](fields, cast(byte, 0))
	buffer_push[byte](fields, cast(byte, 0))
	put_chunk(out, crc_table, 'I', 'H', 'D', 'R', buffer_view[byte](header))
	own WBuffer[byte]* data = stored_scanlines(height, width * 4, filter, bad_row)
	put_chunk(out, crc_table, 'I', 'D', 'A', 'T', buffer_view[byte](data))
	byte[1] nothing
	ref byte[] none = nothing
	put_chunk(out, crc_table, 'I', 'E', 'N', 'D', none[0:0])
	return file


# One generated image, decoded and compared byte for byte. The larger
# ones inflate to several of the DEFLATE reader's windows.
int generated_check(ref int[] crc_table, int width, int height, int filter):
	own WBuffer[byte]* file = generated_file(crc_table, width, height, filter, 0 - 1)
	own png_decoded* image = decode(buffer_view[byte](file))
	if (image.error != 0): return 1
	if (image.width != width || image.height != height): return 2
	ref WByteString* pixels = image.pixels
	ref byte[] rgba = byte_string_view(pixels)
	if (rgba.length != width * height * 4): return 3
	for y in range(height):
		for x in range(width * 4):
			if ((rgba[y * width * 4 + x] & 255) != expected_byte(x, y, filter, 4)): return 4
	return 0


int generated():
	int[256] crc_storage
	refmut int[] filling = crc_storage
	crc32_fill(filling)
	ref int[] crc_table = crc_storage
	int result = generated_check(crc_table, 3, 2, 0)
	if (result): return 40000 + result
	result = generated_check(crc_table, 300, 200, 0)
	if (result): return 40010 + result
	result = generated_check(crc_table, 257, 131, 1)
	if (result): return 40020 + result
	result = generated_check(crc_table, 199, 303, 2)
	if (result): return 40030 + result
	# A filter type no PNG has, in the first row, a middle row and the
	# last row of an image with valid checksums everywhere.
	for which in range(3):
		int bad_row = which * 20
		own WBuffer[byte]* file = generated_file(crc_table, 50, 41, 0, bad_row)
		own png_decoded* image = decode(buffer_view[byte](file))
		if (image.error != image_bad_format_error()): return 40040 + which
		if (is_empty(image) == 0): return 40050 + which
	return 0


# The caller's limits fail a file before its pixels are allocated.
int limits():
	int[256] crc_storage
	refmut int[] filling = crc_storage
	crc32_fill(filling)
	ref int[] crc_table = crc_storage
	own WBuffer[byte]* file = generated_file(crc_table, 40, 30, 0, 0 - 1)
	ref byte[] data = buffer_view[byte](file)
	int length = data.length
	own png_decoded* exact = png_decode_bytes(data, length, 40, 30, 4800)
	if (exact.error != 0): return 50001
	own png_decoded* long_file = png_decode_bytes(data, length - 1, 40, 30, 4800)
	if (long_file.error != image_limit_error()): return 50002
	own png_decoded* wide = png_decode_bytes(data, length, 39, 30, 4800)
	if (wide.error != image_limit_error()): return 50003
	own png_decoded* tall = png_decode_bytes(data, length, 40, 29, 4800)
	if (tall.error != image_limit_error()): return 50004
	own png_decoded* large = png_decode_bytes(data, length, 40, 30, 4799)
	if (large.error != image_limit_error()): return 50005
	own png_decoded* no_input = png_decode_bytes(data, 0, 40, 30, 4800)
	if (no_input.error != image_limit_error()): return 50006
	own png_decoded* no_width = png_decode_bytes(data, length, 0, 30, 4800)
	if (no_width.error != image_limit_error()): return 50007
	own png_decoded* no_height = png_decode_bytes(data, length, 40, 0, 4800)
	if (no_height.error != image_limit_error()): return 50008
	own png_decoded* no_pixels = png_decode_bytes(data, length, 40, 30, 3)
	if (no_pixels.error != image_limit_error()): return 50009
	if (is_empty(wide) == 0 || is_empty(large) == 0): return 50010
	return 0


int exercise():
	int result = corpus()
	if (result): return result
	result = prefixes()
	if (result): return result
	result = corruptions()
	if (result): return result
	result = generated()
	if (result): return result
	return limits()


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
