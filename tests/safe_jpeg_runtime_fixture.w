# Checked JPEG decoding (graphics/image/jpeg_checked.w over the shared
# decoder graphics/image/jpeg_scan.w), compiled under --safe by
# tests/safe_jpeg_runtime_test.w and under every optimization
# configuration by tests/safe_opt_diff_test.w. A failed check prints its
# number and exits 1.
#
# The libraries under test contain no unsafe: block. This program has
# two of its own, both reading the debug allocator's live count, and
# imports tests/safe_jpeg_corpus.w, whose five hold the corpus's string
# literals.
import lib.safe
import lib.safe_vector
import lib.safe_buffer
import lib.memory_debug
import graphics.image.image_codes
import graphics.image.jpeg_checked
import tests.safe_jpeg_corpus


own WBuffer[byte]* file_bytes(int which):
	own WBuffer[byte]* out = buffer_new[byte]()
	int i = 0
	while (1):
		int next = jpeg_corpus_byte(which, i)
		if (next < 0): break
		buffer_push[byte](out, cast(byte, next))
		i = i + 1
	return out


int pixel_count(ref jpeg_decoded* image):
	ref WByteString* pixels = image.pixels
	return byte_string_length(pixels)


# 1 when an image is what a failed decode must return: an image error
# code, no size and no pixels.
int is_clean_failure(ref jpeg_decoded* image):
	if (image.error < image_bad_format_error() || image.error > image_compressed_data_error()): return 0
	return image.width == 0 && image.height == 0 && pixel_count(image) == 0


# 1 when a decoded image has the pixels its size says, all opaque.
int is_whole(ref jpeg_decoded* image):
	if (image.error != 0 || image.width < 1 || image.height < 1): return 0
	ref WByteString* pixels = image.pixels
	ref byte[] rgba = byte_string_view(pixels)
	if (rgba.length != image.width * image.height * 4): return 0
	int at = 3
	while (at < rgba.length):
		if ((rgba[at] & 255) != 255): return 0
		at = at + 4
	return 1


# Decodes file `which` and compares the result with its corpus entry:
# the error code, the size, and every sample within 2 of the reference
# decoder's (the rounding of two float32 passes and a color
# conversion). Returns 0 when it agrees.
int file_check(int which):
	own WBuffer[byte]* file = file_bytes(which)
	ref byte[] data = buffer_view[byte](file)
	if (jpeg_orientation_of(data) != jpeg_corpus_orientation(which)): return 1
	own jpeg_decoded* image = jpeg_decode_default(data)
	int expected = jpeg_corpus_error(which)
	if (image.error != expected): return 2
	if (expected != 0):
		if (is_clean_failure(image) == 0): return 3
		return 0
	if (image.width != jpeg_corpus_width(which) || image.height != jpeg_corpus_height(which)): return 4
	if (is_whole(image) == 0): return 5
	ref WByteString* pixels = image.pixels
	ref byte[] rgba = byte_string_view(pixels)
	for i in range(rgba.length):
		int delta = (rgba[i] & 255) - jpeg_corpus_pixel_byte(which, i)
		if (delta < 0 - 2 || delta > 2): return 6
	if (jpeg_corpus_pixel_byte(which, rgba.length) >= 0): return 7
	return 0


int corpus():
	for which in range(jpeg_corpus_count()):
		int failed = file_check(which)
		if (failed): return 10000 + which * 10 + failed
	return 0


# A cut file is a clean error, or, where the cut only removed bytes
# after the end of the image, the image. The files are cut at every
# eleventh byte; tests/safe_jpeg_diff_test.w cuts at every one.
int prefixes():
	for which in range(jpeg_corpus_count()):
		if (jpeg_corpus_error(which) != 0): continue
		own WBuffer[byte]* whole = file_bytes(which)
		ref byte[] bytes = buffer_view[byte](whole)
		int cut = which % 11
		while (cut < bytes.length):
			ref byte[] prefix = bytes[0:cut]
			own jpeg_decoded* image = jpeg_decode_default(prefix)
			if (image.error != 0):
				if (is_clean_failure(image) == 0): return 20000 + which
			else if (is_whole(image) == 0 || image.width != jpeg_corpus_width(which)): return 21000 + which
			int orientation = jpeg_orientation_of(prefix)
			if (orientation < 1 || orientation > 8): return 22000 + which
			cut = cut + 11
	return 0


# One decode of a damaged file under small limits: a clean error, or an
# image within them.
int damaged_check(ref byte[] data):
	own jpeg_decoded* image = jpeg_decode_bytes(data, 65536, 512, 512, 262144)
	if (image.error != 0): return is_clean_failure(image)
	if (image.width > 512 || image.height > 512): return 0
	int orientation = jpeg_orientation_of(data)
	if (orientation < 1 || orientation > 8): return 0
	return is_whole(image)


# A JPEG has no checksum, so a damaged file may still decode. Every
# single-bit flip of the shortest files, and every eighth byte of every
# file replaced by 0xFF (which turns data into markers), must give a
# clean error or a whole image.
int corruptions():
	for which in range(jpeg_corpus_count()):
		own WBuffer[byte]* damaged = file_bytes(which)
		int length = buffer_length[byte](damaged)
		if (length <= 150):
			for bit in range(length * 8):
				int at = bit >> 3
				int original = buffer_get[byte](damaged, at) & 255
				buffer_set[byte](damaged, at, cast(byte, original ^ (1 << (bit & 7))))
				if (damaged_check(buffer_view[byte](damaged)) == 0): return 30000 + which
				buffer_set[byte](damaged, at, cast(byte, original))
		int at = which & 7
		while (at < length):
			int original = buffer_get[byte](damaged, at) & 255
			buffer_set[byte](damaged, at, cast(byte, 255))
			if (damaged_check(buffer_view[byte](damaged)) == 0): return 31000 + which
			buffer_set[byte](damaged, at, cast(byte, original))
			at = at + 8
	return 0


void put_u16(refmut WBuffer[byte]* out, int value):
	buffer_push[byte](out, cast(byte, (value >> 8) & 255))
	buffer_push[byte](out, cast(byte, value & 255))


void put_marker(refmut WBuffer[byte]* out, int marker):
	buffer_push[byte](out, cast(byte, 255))
	buffer_push[byte](out, cast(byte, marker))


# Appends `count` bits of value, most significant first. `used` is the
# number of bits already in the last byte of out; returns the new
# count. The bits written here never make a 0xFF byte, so none is
# stuffed.
int put_bits(refmut WBuffer[byte]* out, int used, int value, int count):
	for i in range(count):
		int bit = (value >> (count - 1 - i)) & 1
		if (used == 0): buffer_push[byte](out, cast(byte, 0))
		int last = buffer_length[byte](out) - 1
		int partial = buffer_get[byte](out, last) & 255
		buffer_set[byte](out, last, cast(byte, partial | (bit << (7 - used))))
		used = (used + 1) & 7
	return used


# Fills the last byte with ones, as the end of an entropy-coded
# interval must be.
void put_padding(refmut WBuffer[byte]* out, int used):
	if (used == 0): return
	int last = buffer_length[byte](out) - 1
	int partial = buffer_get[byte](out, last) & 255
	buffer_set[byte](out, last, cast(byte, partial | ((1 << (8 - used)) - 1)))


# A flat gray image built here, large enough for many rows of MCUs. The
# quantisation table is all 4s. The DC table has two codes, 0 for
# category 0 and 10 for category 7; the AC table has one, 0 for
# end-of-block. The first block of each restart interval (the whole
# image when `interval` is 0) carries the DC value 100, and every other
# block is two zero bits, so each sample is 100 * 4 / 8 + 128 = 178.
own WBuffer[byte]* flat_file(int width, int height, int interval, int broken_marker):
	own WBuffer[byte]* file = buffer_new[byte]()
	refmut WBuffer[byte]* out = file
	put_marker(out, 216)
	put_marker(out, 219)
	put_u16(out, 67)
	buffer_push[byte](out, cast(byte, 0))
	for i in range(64): buffer_push[byte](out, cast(byte, 4))
	put_marker(out, 192)
	put_u16(out, 11)
	buffer_push[byte](out, cast(byte, 8))
	put_u16(out, height)
	put_u16(out, width)
	buffer_push[byte](out, cast(byte, 1))
	buffer_push[byte](out, cast(byte, 1))
	buffer_push[byte](out, cast(byte, 17))
	buffer_push[byte](out, cast(byte, 0))
	# DC table 0: one code of length 1 (category 0), one of length 2
	# (category 7).
	put_marker(out, 196)
	put_u16(out, 21)
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 1))
	buffer_push[byte](out, cast(byte, 1))
	for i in range(14): buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 7))
	# AC table 0: one code of length 1 (end of block).
	put_marker(out, 196)
	put_u16(out, 20)
	buffer_push[byte](out, cast(byte, 16))
	buffer_push[byte](out, cast(byte, 1))
	for i in range(15): buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 0))
	if (interval > 0):
		put_marker(out, 221)
		put_u16(out, 4)
		put_u16(out, interval)
	put_marker(out, 218)
	put_u16(out, 8)
	buffer_push[byte](out, cast(byte, 1))
	buffer_push[byte](out, cast(byte, 1))
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 0))
	buffer_push[byte](out, cast(byte, 63))
	buffer_push[byte](out, cast(byte, 0))
	int blocks = ((width + 7) / 8) * ((height + 7) / 8)
	int used = 0
	int restart = 0
	for block in range(blocks):
		int starts = block == 0
		if (interval > 0 && block > 0 && block % interval == 0):
			put_padding(out, used)
			used = 0
			int marker = 208 + restart
			if (block == broken_marker): marker = 208 + ((restart + 3) & 7)
			put_marker(out, marker)
			restart = (restart + 1) & 7
			starts = 1
		if (starts):
			# Category 7, then 100 in seven bits.
			used = put_bits(out, used, 2, 2)
			used = put_bits(out, used, 100, 7)
		else: used = put_bits(out, used, 0, 1)
		used = put_bits(out, used, 0, 1)
	put_padding(out, used)
	put_marker(out, 217)
	return file


int flat_check(int width, int height, int interval):
	own WBuffer[byte]* file = flat_file(width, height, interval, 0 - 1)
	own jpeg_decoded* image = jpeg_decode_default(buffer_view[byte](file))
	if (image.error != 0): return 1
	if (image.width != width || image.height != height): return 2
	ref WByteString* pixels = image.pixels
	ref byte[] rgba = byte_string_view(pixels)
	if (rgba.length != width * height * 4): return 3
	for i in range(rgba.length):
		int expected = 178
		if ((i & 3) == 3): expected = 255
		if ((rgba[i] & 255) != expected): return 4
	return 0


int generated():
	int result = flat_check(8, 8, 0)
	if (result): return 40000 + result
	result = flat_check(640, 481, 0)
	if (result): return 40010 + result
	# Restart markers wrap from RST7 to RST0 many times.
	result = flat_check(333, 257, 5)
	if (result): return 40020 + result
	result = flat_check(64, 64, 1)
	if (result): return 40030 + result
	# One restart marker with the wrong number, far into the image.
	own WBuffer[byte]* file = flat_file(333, 257, 5, 700)
	own jpeg_decoded* image = jpeg_decode_default(buffer_view[byte](file))
	if (image.error != image_compressed_data_error()): return 40041
	if (is_clean_failure(image) == 0): return 40042
	return 0


# The caller's limits fail a file before its pixels are allocated.
int limits():
	own WBuffer[byte]* file = flat_file(40, 30, 0, 0 - 1)
	ref byte[] data = buffer_view[byte](file)
	int length = data.length
	own jpeg_decoded* exact = jpeg_decode_bytes(data, length, 40, 30, 4800)
	if (exact.error != 0): return 50001
	own jpeg_decoded* long_file = jpeg_decode_bytes(data, length - 1, 40, 30, 4800)
	if (long_file.error != image_limit_error()): return 50002
	own jpeg_decoded* wide = jpeg_decode_bytes(data, length, 39, 30, 4800)
	if (wide.error != image_limit_error()): return 50003
	own jpeg_decoded* tall = jpeg_decode_bytes(data, length, 40, 29, 4800)
	if (tall.error != image_limit_error()): return 50004
	own jpeg_decoded* large = jpeg_decode_bytes(data, length, 40, 30, 4799)
	if (large.error != image_limit_error()): return 50005
	own jpeg_decoded* no_input = jpeg_decode_bytes(data, 0, 40, 30, 4800)
	if (no_input.error != image_limit_error()): return 50006
	own jpeg_decoded* no_width = jpeg_decode_bytes(data, length, 0, 30, 4800)
	if (no_width.error != image_limit_error()): return 50007
	own jpeg_decoded* no_height = jpeg_decode_bytes(data, length, 40, 0, 4800)
	if (no_height.error != image_limit_error()): return 50008
	own jpeg_decoded* no_pixels = jpeg_decode_bytes(data, length, 40, 30, 3)
	if (no_pixels.error != image_limit_error()): return 50009
	if (is_clean_failure(wide) == 0 || is_clean_failure(large) == 0): return 50010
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
