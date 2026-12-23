# Bounded baseline JPEG (SOF0, sequential Huffman, gray/YCbCr/RGB).
# T.81 Annexes B/F: https://www.w3.org/Graphics/JPEG/itu-t81.pdf
# One interleaved scan, integer sampling ratios, nearest-neighbor chroma.
import lib.lib
import lib.result
import lib.fmath
import graphics.image.image
import graphics.image.jpeg_scan


# The inverse DCT's basis, computed per decode: no global mutable
# tables.
void jpeg_basis_fill(jpeg_state* s):
	for x in range(8):
		for u in range(8):
			float32 factor = 0.5 * fcos(cast(float32, (2 * x + 1) * u) * 0.19634954084936207)
			if (u == 0): factor = 0.3535533905932738
			s.basis[x * 8 + u] = factor


# Input and limits are borrowed only for the call. Successful result's
# image is caller-owned; release result wrapper separately from image.
#
# The marker walk, the tables, the entropy decoder, the inverse DCT and
# the conversion to RGBA are jpeg_scan.w's, the source jpeg_checked.w
# compiles under --safe; this function supplies the raw-pointer storage.
wresult[rgba_image*]* jpeg_decode_n(char* data, int length, image_limits* limits):
	if ((length < 0) || ((data == 0) && (length > 0))): return result_new_error[rgba_image*](IMAGE_BAD_FORMAT)
	image_limits* owned = 0
	if (limits == 0):
		owned = image_default_limits()
		limits = owned
	jpeg_state* s = new jpeg_state
	rgba_image* image = 0
	if (jpeg_begin(s, data, length, limits.input_bytes, limits.width, limits.height, limits.rgba_bytes) == 0):
		if (jpeg_read_headers(s, data, length)):
			jpeg_basis_fill(s)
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
	int error = s.error
	free(s)
	free(owned)
	if (error != 0): return result_new_error[rgba_image*](error)
	return result_new_ok[rgba_image*](image)


# EXIF orientation (1..8, see rgba_image_apply_orientation) from the
# first APP1 Exif segment with a valid tag before the first scan; 1 when no
# segment has one or the markers are malformed. Input is borrowed.
int jpeg_decode_orientation(char* data, int length):
	if (data == 0): return 1
	return jpeg_orientation(data, length)


# jpeg_decode_n followed by rgba_image_apply_orientation with the file's
# EXIF orientation, so the result is in display orientation.
wresult[rgba_image*]* jpeg_decode_oriented_n(char* data, int length, image_limits* limits):
	wresult[rgba_image*]* result = jpeg_decode_n(data, length, limits)
	if (result.ok): rgba_image_apply_orientation(result.value, jpeg_decode_orientation(data, length))
	return result
