# Bounded PNG decoder: every standard color type and bit depth (1-16),
# Adam7 interlace; output is 8-bit straight RGBA (16-bit keeps the MSB);
# png_encode_rgba writes plain RGBA PNGs (test goldens, tools).
import lib.lib
import lib.bytes
import lib.result
import structures.string
import libs.extras.compress.zlib
import libs.extras.compress.crc32


import graphics.image.image
import graphics.image.png_scan


# Internal borrowed limits, public wrapper installs defaults. A PNG owns
# no global state except compress.crc32's documented once-initialized table.
#
# The chunk walk, the size arithmetic, the scanline filters and the
# conversion to RGBA are png_scan.w's, the source png_checked.w compiles
# under --safe; this function supplies the raw-pointer storage.
wresult[rgba_image*]* png_decode_impl(char* data, int length, image_limits* limits):
	if (length < 0 || (data == 0 && length != 0)): return result_new_error[rgba_image*](IMAGE_BAD_FORMAT)
	png_info* info = new png_info
	string_builder* compressed = string_new()
	if (png_begin(info, data, length, limits.input_bytes, limits.width, limits.height, limits.rgba_bytes) == 0):
		int* crc_table = crc32_table()
		while (png_next_chunk(info, crc_table, data, length)): string_append_bytes(compressed, data + info.body, info.size)
	int expected = -1
	if (info.error == 0): expected = png_raw_size(info)
	if (info.error != 0):
		int failed = info.error
		string_free(compressed)
		free(info)
		return result_new_error[rgba_image*](failed)
	int stream_consumed = 0
	int compressed_length = compressed.length
	wresult[zlib_result*]* decoded = zlib_decompress_ex(compressed.data, compressed.length, expected, &stream_consumed)
	string_free(compressed)
	if (result_is_error[zlib_result*](decoded)):
		result_free[zlib_result*](decoded)
		free(info)
		return result_new_error[rgba_image*](IMAGE_COMPRESSED_DATA)
	zlib_result* raw = result_value[zlib_result*](decoded)
	result_free[zlib_result*](decoded)
	if (raw.length != expected || stream_consumed != compressed_length):
		zlib_result_free(raw)
		free(info)
		return result_new_error[rgba_image*](IMAGE_COMPRESSED_DATA)
	int width = info.width
	int height = info.height
	int interlace = info.interlace
	int pixel_bytes = png_pixel_bytes(info)
	rgba_image* image = new rgba_image(width, height, width * height * 4, 0)
	image.pixels = cast(char*, malloc(image.length))
	char* lines = raw.data
	int error = 0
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
			int line = offset + y * (row_bytes + 1)
			int filter = lines[line] & 255
			if (filter > 4):
				error = IMAGE_BAD_FORMAT
				break
			# Reconstructed in place: the prior row, when present,
			# directly precedes this row's filter byte. The first row of
			# each pass has an all-zero prior row.
			png_unfilter(lines, line + 1, lines, line + 1, lines, line - row_bytes, row_bytes, pixel_bytes, filter, y > 0)
			error = png_convert_row(info, lines, line + 1, pass_width, image.pixels, ((start_y + y * step_y) * width + start_x) * 4, step_x * 4)
			if (error != 0): break
		if (error != 0): break
		offset = offset + pass_height * (row_bytes + 1)
	zlib_result_free(raw)
	free(info)
	if (error != 0):
		rgba_image_free(image)
		return result_new_error[rgba_image*](error)
	return result_new_ok[rgba_image*](image)


# Input and limits are borrowed only for the call. Successful result's
# image is caller-owned; release result wrapper separately from image.
wresult[rgba_image*]* png_decode_n(char* data, int length, image_limits* limits):
	image_limits* defaults = 0
	if (limits == 0):
		defaults = image_default_limits()
		limits = defaults
	wresult[rgba_image*]* result = png_decode_impl(data, length, limits)
	free(defaults)
	return result


void png_put_be32(string_builder* out, int n):
	string_append_char(out, shr(n, 24) & 255)
	string_append_char(out, shr(n, 16) & 255)
	string_append_char(out, shr(n, 8) & 255)
	string_append_char(out, n & 255)


void png_put_chunk(string_builder* out, char* kind, char* bytes, int length):
	png_put_be32(out, length)
	int start = out.length
	string_append_bytes(out, kind, 4)
	if (length > 0): string_append_bytes(out, bytes, length)
	png_put_be32(out, crc32_of(out.data + start, length + 4))


# Encode width x height straight-alpha RGBA rows (tightly packed, top to
# bottom) as an 8-bit RGBA PNG with no row filters. Caller frees the
# returned builder. For test goldens and tools, not for size.
string_builder* png_encode_rgba(int width, int height, char* rgba):
	string_builder* out = string_new()
	string_append_char(out, 137)
	string_append(out, c"PNG\r\n")
	string_append_char(out, 26)
	string_append_char(out, 10)
	string_builder* header = string_new()
	png_put_be32(header, width)
	png_put_be32(header, height)
	string_append_char(header, 8)
	string_append_char(header, 6)
	string_append_char(header, 0)
	string_append_char(header, 0)
	string_append_char(header, 0)
	png_put_chunk(out, c"IHDR", header.data, header.length)
	string_free(header)
	string_builder* raw = string_new()
	for y in range(height):
		string_append_char(raw, 0)
		string_append_bytes(raw, rgba + y * width * 4, width * 4)
	zlib_result* compressed = zlib_compress(raw.data, raw.length, DEFLATE_LEVEL_BEST())
	string_free(raw)
	png_put_chunk(out, c"IDAT", compressed.data, compressed.length)
	zlib_result_free(compressed)
	png_put_chunk(out, c"IEND", c"", 0)
	return out
