# A checked JPEG decoder: standard input is one JPEG file, standard output
# its width and height as two big-endian 32-bit numbers followed by the
# pixels (straight RGBA, rows top to bottom). The exit status is 0, or
# the image_*_error() that failed the file less 700 (1 bad format,
# 2 truncated, 3 limit, 4 unsupported, 5 checksum, 6 compressed data),
# or 7 when standard output failed. Compiled under --safe by
# tests/safe_jpeg_runtime_test.w and run by tests/safe_jpeg_diff_test.w;
# it contains no unsafe: block (docs/projects/safe_mode_adoption.md).
#
# `safe_jpeg_diff_test decode` is the same filter over the unchecked
# graphics/image/jpeg.w; the two are how the run-time cost of the
# checked build is measured.
import lib.safe_buffer
import lib.safe_foreign
import graphics.image.jpeg_checked


# 0 when every byte was written.
int write_all(ref byte[] bytes):
	int total = 0
	while (total < bytes.length):
		ref byte[] rest = bytes[total:]
		int written = foreign_write(1, rest)
		if (written <= 0): return 7
		total = total + written
	return 0


int main():
	own WByteString* input = byte_string_new()
	byte[65536] chunk
	int count = foreign_read(0, chunk)
	while (count > 0):
		ref byte[] read = chunk
		byte_string_append(input, read[0:count])
		count = foreign_read(0, chunk)
	own jpeg_decoded* image = jpeg_decode_default(byte_string_view(input))
	if (image.error != 0): return image.error - 700
	byte[8] sizes
	for i in range(4):
		sizes[i] = cast(byte, (image.width >> (24 - i * 8)) & 255)
		sizes[4 + i] = cast(byte, (image.height >> (24 - i * 8)) & 255)
	ref byte[] header = sizes
	if (write_all(header) != 0): return 7
	ref WByteString* pixels = image.pixels
	return write_all(byte_string_view(pixels))
