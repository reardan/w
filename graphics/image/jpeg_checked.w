# Baseline JPEG decoding for programs compiled under --safe: the checked
# counterpart of graphics/image/jpeg.w's jpeg_decode_n and
# jpeg_decode_orientation, with no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# The marker walk, the quantisation and Huffman tables, the entropy
# decoder, the inverse DCT and the conversion to RGBA are the ones
# jpeg.w runs (jpeg_scan.w), instantiated here with checked slices:
# every read of the file, of the tables and of the decoded blocks, and
# every pixel write, is bounds checked.
#
# Error contract: a malformed, truncated, oversized or unsupported file
# is reported as one of the image_*_error() codes of image_codes.w, the
# same code jpeg.w reports for the same bytes (its IMAGE_* values;
# tests/safe_jpeg_diff_test.w compares the two). No input makes the
# decoder trap.
#
# Pixels: jpeg.w computes the inverse DCT's 64 basis values with
# lib/fmath.w's fcos, which does not compile under --safe. This reader
# uses jpeg_scan.w's jpeg_basis_value, the values that computation gives
# on x64. With the same basis the two decoders produce the same bytes,
# so on x64 they do. On x86 the x87 arithmetic gives 27 of the 64
# cosines a few parts in a million away, and jpeg.w's own pixels differ
# from this reader's (and from jpeg.w's on x64) where a sample rounds
# the other way: by at most 2 per sample over everything
# tests/safe_jpeg_diff_test.w decodes.
import lib.safe_vector
import lib.safe_buffer
import graphics.image.image_codes
import graphics.image.jpeg_scan


# What a decode produced.
struct jpeg_decoded:
	# 0, or the image_*_error() that failed the file.
	int error
	int width
	int height
	# width * height pixels, four bytes each: red, green, blue and an
	# alpha of 255, rows top to bottom. Empty on error.
	own WByteString* pixels


# The limits jpeg_decode_default applies, those of image.w's
# image_default_limits.
int jpeg_default_max_input_bytes():
	return 16777216


int jpeg_default_max_width():
	return 8192


int jpeg_default_max_height():
	return 8192


int jpeg_default_max_rgba_bytes():
	return 67108864


own jpeg_decoded* jpeg_failed(int error):
	return new jpeg_decoded(error, 0, 0, byte_string_new())


# Decodes the baseline JPEG file in data: one interleaved scan of gray,
# YCbCr or RGB components, with integer sampling ratios and
# nearest-neighbor chroma. The four limits fail a file with
# image_limit_error before anything of that size is allocated: the
# file's length, the image's width and height, and the size of its
# pixels.
own jpeg_decoded* jpeg_decode_bytes(ref byte[] data, int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	own jpeg_state* state = new jpeg_state
	refmut jpeg_state* s = state
	if (jpeg_begin(s, data, data.length, max_input_bytes, max_width, max_height, max_rgba_bytes) != 0): return jpeg_failed(s.error)
	if (jpeg_read_headers(s, data, data.length) == 0): return jpeg_failed(s.error)
	for x in range(8):
		for u in range(8): s.basis[x * 8 + u] = jpeg_basis_value(x, u)
	# One row of MCUs is decoded into `band` and its lines appended to
	# the result; the last row may reach past the image's height.
	int width = s.width
	int height = s.height
	int mcu_height = jpeg_mcu_height(s)
	own WBuffer[byte]* band = buffer_new[byte]()
	for i in range(mcu_height * width * 4): buffer_push[byte](band, cast(byte, 0))
	own WByteString* pixels = byte_string_new()
	for my in range(jpeg_mcu_rows(s)):
		if (jpeg_mcu_row(s, data, data.length, my, buffer_view_mut[byte](band), 0) != 0): return jpeg_failed(s.error)
		int lines = height - my * mcu_height
		if (lines > mcu_height): lines = mcu_height
		ref byte[] decoded = buffer_view[byte](band)
		byte_string_append(pixels, decoded[0 : lines * width * 4])
	jpeg_finish(s, data, data.length)
	if (s.error != 0): return jpeg_failed(s.error)
	return new jpeg_decoded(0, width, height, pixels)


own jpeg_decoded* jpeg_decode_default(ref byte[] data):
	return jpeg_decode_bytes(data, jpeg_default_max_input_bytes(), jpeg_default_max_width(), jpeg_default_max_height(), jpeg_default_max_rgba_bytes())


# The EXIF orientation of the JPEG file in data, 1 to 8 (1 is upright;
# graphics/image/image.w's rgba_image_apply_orientation lists the
# rest): the first APP1 Exif segment with a valid tag before the first
# scan decides, and a file without one, or with malformed markers, is 1.
int jpeg_orientation_of(ref byte[] data):
	return jpeg_orientation(data, data.length)
