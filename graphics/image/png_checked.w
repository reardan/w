# PNG decoding for programs compiled under --safe: the checked
# counterpart of graphics/image/png.w's png_decode_n, with no unsafe:
# block (docs/projects/safe_mode_adoption.md).
#
# The chunk walk, the CRC and header checks, the scanline filters and
# the conversion to RGBA are the ones png.w runs (png_scan.w),
# instantiated here with checked slices: every read of the file, of the
# inflated scanlines and of the palette, and every pixel write, is
# bounds checked. The image data goes through zlib_checked.w.
#
# Error contract: a malformed, truncated, oversized or unsupported file
# is reported as one of the image_*_error() codes of image_codes.w, the
# same code png.w reports for the same bytes (its IMAGE_* values;
# tests/safe_png_diff_test.w compares the two). No input makes the
# decoder trap.
import lib.safe_vector
import lib.safe_buffer
import libs.extras.compress.crc32_scan
import libs.extras.compress.zlib_checked
import graphics.image.image_codes
import graphics.image.png_scan


# What a decode produced.
struct png_decoded:
	# 0, or the image_*_error() that failed the file.
	int error
	int width
	int height
	# width * height pixels, four bytes each: straight (not
	# premultiplied) red, green, blue, alpha, rows top to bottom. Empty
	# on error.
	own WByteString* pixels


# The limits png_decode_default applies, those of image.w's
# image_default_limits.
int png_default_max_input_bytes():
	return 16777216


int png_default_max_width():
	return 8192


int png_default_max_height():
	return 8192


int png_default_max_rgba_bytes():
	return 67108864


own png_decoded* png_failed(int error):
	return new png_decoded(error, 0, 0, byte_string_new())


own WBuffer[byte]* png_zeros(int count):
	own WBuffer[byte]* bytes = buffer_new[byte]()
	for i in range(count): buffer_push[byte](bytes, cast(byte, 0))
	return bytes


# One scanline: checks its filter byte at lines[at], reconstructs it
# into row from the bytes after it and the prior scanline, and converts
# it into out. An out_step of 0 leaves the conversion out (a checked
# call has room for ten arguments). Returns 0 or the error.
int png_line(ref png_info* info, ref byte[] lines, int at, refmut byte[] row, ref byte[] prior, int pass_width, int has_prior, refmut byte[] out, int out_at, int out_step):
	int filter = lines[at] & 255
	if (filter > 4): return image_bad_format_error()
	png_unfilter(lines, at + 1, row, 0, prior, 0, png_row_bytes(info, pass_width), png_pixel_bytes(info), filter, has_prior)
	if (out_step == 0): return 0
	return png_convert_row(info, row, 0, pass_width, out, out_at, out_step)


# Turns the inflated scanlines into pixels.
own png_decoded* png_render(ref png_info* info, ref byte[] lines):
	int width = info.width
	int height = info.height
	int interlace = info.interlace
	# The scanline being reconstructed and the one before it swap roles
	# on every row.
	int longest = png_row_bytes(info, width)
	own WBuffer[byte]* even = png_zeros(longest)
	own WBuffer[byte]* odd = png_zeros(longest)
	# A plain image is converted a row at a time and appended. Adam7
	# passes scatter their pixels, so an interlaced image is built whole.
	int target_bytes = width * 4
	if (interlace): target_bytes = width * height * 4
	# A reconstructed scanline of a plain eight-bit RGBA image is its
	# row of pixels already, and is appended as it is.
	int convert = interlace != 0 || info.depth != 8 || info.color != 6
	if (convert == 0): target_bytes = 0
	own WBuffer[byte]* target = png_zeros(target_bytes)
	own WByteString* pixels = byte_string_new()
	int offset = 0
	for pass in range(png_pass_count(info)):
		int pass_width = png_pass_size(width, pass, interlace, 0)
		int pass_height = png_pass_size(height, pass, interlace, 1)
		if (pass_width == 0 || pass_height == 0): continue
		int row_bytes = png_row_bytes(info, pass_width)
		int start_x = 0
		int start_y = 0
		int step_x = 1
		int step_y = 1
		if (interlace):
			start_x = png_adam7_start(pass, 0)
			start_y = png_adam7_start(pass, 1)
			step_x = png_adam7_step(pass, 0)
			step_y = png_adam7_step(pass, 1)
		for y in range(pass_height):
			int at = offset + y * (row_bytes + 1)
			int out_at = 0
			if (interlace): out_at = ((start_y + y * step_y) * width + start_x) * 4
			int out_step = step_x * 4
			if (convert == 0): out_step = 0
			int error = 0
			# The first row of each pass has an all-zero prior row.
			if ((y & 1) == 0): error = png_line(info, lines, at, buffer_view_mut[byte](even), buffer_view[byte](odd), pass_width, y > 0, buffer_view_mut[byte](target), out_at, out_step)
			else: error = png_line(info, lines, at, buffer_view_mut[byte](odd), buffer_view[byte](even), pass_width, y > 0, buffer_view_mut[byte](target), out_at, out_step)
			if (error != 0): return png_failed(error)
			if (convert == 0):
				if ((y & 1) == 0): byte_string_append(pixels, buffer_view[byte](even))
				else: byte_string_append(pixels, buffer_view[byte](odd))
			else if (interlace == 0): byte_string_append(pixels, buffer_view[byte](target))
		offset = offset + pass_height * (row_bytes + 1)
	if (interlace): byte_string_append(pixels, buffer_view[byte](target))
	return new png_decoded(0, width, height, pixels)


# Decodes the PNG file in data: every standard color type and bit depth
# (1 to 16; 16-bit samples keep their high byte), Adam7 interlace. The
# four limits fail a file with image_limit_error before anything of
# that size is allocated: the file's length, the image's width and
# height, and the size of its pixels.
own png_decoded* png_decode_bytes(ref byte[] data, int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	own png_info* header = new png_info
	refmut png_info* info = header
	if (png_begin(info, data, data.length, max_input_bytes, max_width, max_height, max_rgba_bytes) != 0): return png_failed(info.error)
	# Checked code has no global storage, so the CRC table is built for
	# each decode.
	int[256] crc_storage
	refmut int[] filling = crc_storage
	crc32_fill(filling)
	ref int[] crc_table = crc_storage
	own WByteString* compressed = byte_string_new()
	while (png_next_chunk(info, crc_table, data, data.length) == 1):
		ref byte[] chunk = data[info.body : info.body + info.size]
		byte_string_append(compressed, chunk)
	if (info.error != 0): return png_failed(info.error)
	int expected = png_raw_size(info)
	if (expected < 0): return png_failed(info.error)
	own inflated* raw = zlib_inflate_bytes(byte_string_view(compressed), expected)
	if (raw.error != 0): return png_failed(image_compressed_data_error())
	ref WByteString* inflated_bytes = raw.bytes
	ref byte[] lines = byte_string_view(inflated_bytes)
	# The stream must fill the image exactly and end where the IDAT
	# chunks end.
	if (lines.length != expected || raw.consumed != byte_string_length(compressed)): return png_failed(image_compressed_data_error())
	return png_render(info, lines)


own png_decoded* png_decode_default(ref byte[] data):
	return png_decode_bytes(data, png_default_max_input_bytes(), png_default_max_width(), png_default_max_height(), png_default_max_rgba_bytes())
