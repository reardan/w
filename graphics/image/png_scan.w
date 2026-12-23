# The PNG decoder of graphics/image/png.w, written once for unchecked
# and checked callers: the chunk walk with its CRC and header checks,
# the size arithmetic, the scanline filters and the conversion of a
# scanline to RGBA.
#
# Every function that reads the file, the inflated scanlines or the
# pixels is generic over those sequences and touches them only by
# indexing. png.w instantiates them with raw `char*` buffers,
# png_checked.w with checked slices, where every index is bounds
# checked. What the walk learns goes into png_info, a pointer-free
# record passed as a type parameter (`png_info*` or `refmut png_info*`);
# its palette and alpha tables are fixed arrays, which W bounds checks
# in every build. Nothing here names a pointer type, a global, a
# constant or a string literal, so this file compiles under --safe with
# no unsafe: block (docs/projects/safe_mode_adoption.md, "One source,
# two instantiations").
#
# Storage stays with the caller: png_next_chunk stops at each IDAT chunk
# and says where its bytes are, and the caller collects them, inflates
# them and calls png_unfilter and png_convert_row for each scanline.
import graphics.image.image_codes
import libs.extras.compress.crc32_scan


# What the chunk walk has read so far.
struct png_info:
	# 0, or the image_*_error() that failed the file.
	int error
	# Index of the next chunk.
	int pos
	# The caller's limits.
	int max_width
	int max_height
	int max_rgba_bytes
	# IHDR.
	int width
	int height
	int depth
	int color
	int interlace
	int channels
	int seen_header
	int seen_data
	int ended_data
	int seen_end
	# PLTE and tRNS. The transparent samples are -1 when absent.
	int palette_count
	int seen_transparency
	int transparent_gray
	int transparent_r
	int transparent_g
	int transparent_b
	# The IDAT chunk png_next_chunk stopped at: its bytes are
	# data[body .. body + size).
	int body
	int size
	byte[768] palette
	byte[256] alpha


int png_paeth(int a, int b, int c):
	int p = a + b - c
	int pa = p - a
	int pb = p - b
	int pc = p - c
	if (pa < 0): pa = -pa
	if (pb < 0): pb = -pb
	if (pc < 0): pc = -pc
	if (pa <= pb && pa <= pc): return a
	if (pb <= pc): return b
	return c


# Adam7 pass origins and steps (PNG spec 8.2), columns (vertical = 0)
# or rows. Columns start at 0 4 0 2 0 1 0 and step 8 8 4 4 2 2 1; rows
# start at 0 0 4 0 2 0 1 and step 8 8 8 4 4 2 2.
int png_adam7_start(int pass, int vertical):
	if (vertical):
		if (pass == 2): return 4
		if (pass == 4): return 2
		if (pass == 6): return 1
		return 0
	if (pass == 1): return 4
	if (pass == 3): return 2
	if (pass == 5): return 1
	return 0


int png_adam7_step(int pass, int vertical):
	if (vertical):
		if (pass < 3): return 8
		if (pass < 5): return 4
		return 2
	if (pass < 2): return 8
	if (pass < 4): return 4
	if (pass < 6): return 2
	return 1


# Pixels (vertical = 0) or rows (vertical = 1) of `size` in Adam7 pass
# `pass`; the single pass of a non-interlaced image covers everything.
int png_pass_size(int size, int pass, int interlace, int vertical):
	if (!interlace): return size
	int start = png_adam7_start(pass, vertical)
	int step = png_adam7_step(pass, vertical)
	if (size <= start): return 0
	return (size - start + step - 1) / step


# Scale a gray/color/alpha sample to 8 bits: replicate packed samples,
# keep the most significant byte of 16-bit samples.
int png_sample_to_8(int sample, int depth):
	if (depth == 16): return sample >> 8
	if (depth == 4): return sample * 17
	if (depth == 2): return sample * 85
	if (depth == 1): return sample * 255
	return sample


int png_be32[I](I data, int at):
	return ((data[at] & 255) << 24) | ((data[at + 1] & 255) << 16) | ((data[at + 2] & 255) << 8) | (data[at + 3] & 255)


# 1 when the four bytes at data[at] are the chunk type a b c d.
int png_chunk_is[I](I data, int at, int a, int b, int c, int d):
	return (data[at] & 255) == a && (data[at + 1] & 255) == b && (data[at + 2] & 255) == c && (data[at + 3] & 255) == d


# Starts a decode of `length` bytes: applies the caller's limits and
# reads the signature. Returns 0, or the error, which is also left in
# info.error.
int png_begin[S, I](S info, I data, int length, int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	info.error = 0
	info.pos = 8
	info.max_width = max_width
	info.max_height = max_height
	info.max_rgba_bytes = max_rgba_bytes
	info.width = 0
	info.height = 0
	info.depth = 0
	info.color = 0
	info.interlace = 0
	info.channels = 0
	info.seen_header = 0
	info.seen_data = 0
	info.ended_data = 0
	info.seen_end = 0
	info.palette_count = 0
	info.seen_transparency = 0
	info.transparent_gray = -1
	info.transparent_r = -1
	info.transparent_g = -1
	info.transparent_b = -1
	info.body = 0
	info.size = 0
	for i in range(256): info.alpha[i] = cast(byte, 255)
	if (max_input_bytes < 1 || max_width < 1 || max_height < 1 || max_rgba_bytes < 4 || length > max_input_bytes): info.error = image_limit_error()
	else if (length < 8): info.error = image_truncated_error()
	else if ((data[0] & 255) != 137 || (data[1] & 255) != 'P' || (data[2] & 255) != 'N' || (data[3] & 255) != 'G' || (data[4] & 255) != 13 || (data[5] & 255) != 10 || (data[6] & 255) != 26 || (data[7] & 255) != 10): info.error = image_bad_format_error()
	return info.error


# IHDR: 13 bytes at data[body].
void png_read_header[S, I](S info, I data, int body, int size):
	if (info.seen_header || size != 13):
		info.error = image_bad_format_error()
		return
	info.seen_header = 1
	if ((data[body] & 128) != 0 || (data[body + 4] & 128) != 0):
		info.error = image_limit_error()
		return
	int width = png_be32(data, body)
	int height = png_be32(data, body + 4)
	info.width = width
	info.height = height
	if (width < 1 || height < 1 || width > info.max_width || height > info.max_height || width > info.max_rgba_bytes / 4 || height > info.max_rgba_bytes / 4 / width):
		info.error = image_limit_error()
		return
	int depth = data[body + 8] & 255
	int color = data[body + 9] & 255
	int interlace = data[body + 12] & 255
	info.depth = depth
	info.color = color
	info.interlace = interlace
	if ((data[body + 10] & 255) != 0 || (data[body + 11] & 255) != 0 || interlace > 1):
		info.error = image_unsupported_error()
		return
	if (color == 0 || color == 3): info.channels = 1
	else if (color == 2): info.channels = 3
	else if (color == 4): info.channels = 2
	else if (color == 6): info.channels = 4
	else:
		info.error = image_unsupported_error()
		return
	# Allowed depths (PNG spec table 11.1): packed depths only for
	# gray/indexed, 16 for every type except indexed.
	int packed = depth == 1 || depth == 2 || depth == 4
	if (!(depth == 8 || (depth == 16 && color != 3) || (packed && (color == 0 || color == 3)))): info.error = image_unsupported_error()


# PLTE.
void png_read_palette[S, I](S info, I data, int body, int size):
	if (info.seen_data || info.palette_count != 0 || size == 0 || size > 768 || size % 3 != 0 || info.color == 0 || info.color == 4):
		info.error = image_bad_format_error()
		return
	info.palette_count = size / 3
	for i in range(size): info.palette[i] = data[body + i]


# tRNS.
void png_read_transparency[S, I](S info, I data, int body, int size):
	if (info.seen_data || info.seen_transparency):
		info.error = image_bad_format_error()
		return
	info.seen_transparency = 1
	if (info.color == 3 && info.palette_count > 0 && size > 0 && size <= info.palette_count):
		for i in range(size): info.alpha[i] = data[body + i]
	else if (info.color == 0 && size == 2): info.transparent_gray = (data[body] & 255) * 256 + (data[body + 1] & 255)
	else if (info.color == 2 && size == 6):
		info.transparent_r = (data[body] & 255) * 256 + (data[body + 1] & 255)
		info.transparent_g = (data[body + 2] & 255) * 256 + (data[body + 3] & 255)
		info.transparent_b = (data[body + 4] & 255) * 256 + (data[body + 5] & 255)
	else: info.error = image_bad_format_error()


# Reads chunks from info.pos on, checking each one's length, type and
# CRC (crc_table is a table crc32_fill filled). Returns 1 at an IDAT
# chunk, whose bytes data[info.body .. info.body + info.size) the caller
# collects before calling again. Returns 0 when the walk is over:
# info.error is 0 if the file was read to its end through IEND, or the
# error.
int png_next_chunk[S, C, I](S info, C crc_table, I data, int length):
	while (info.pos < length && info.error == 0 && info.seen_end == 0):
		int pos = info.pos
		if (length - pos < 12):
			info.error = image_truncated_error()
			break
		# PNG lengths must fit signed 31-bit; check before additions.
		if ((data[pos] & 128) != 0):
			info.error = image_limit_error()
			break
		int size = png_be32(data, pos)
		if (size > length - pos - 12):
			info.error = image_truncated_error()
			break
		int type = pos + 4
		int body = pos + 8
		for i in range(4):
			int ch = data[type + i] & 255
			if (!((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z'))): info.error = image_bad_format_error()
		if ((data[type + 2] & 32) != 0): info.error = image_bad_format_error()
		if (info.error != 0): break
		if (crc32_run(crc_table, 0, data, type, size + 4) != png_be32(data, body + size)):
			info.error = image_checksum_error()
			break
		int is_header = png_chunk_is(data, type, 'I', 'H', 'D', 'R')
		if (info.seen_header == 0 && !is_header):
			info.error = image_bad_format_error()
			break
		info.pos = pos + size + 12
		if (is_header): png_read_header(info, data, body, size)
		else if (png_chunk_is(data, type, 'P', 'L', 'T', 'E')): png_read_palette(info, data, body, size)
		else if (png_chunk_is(data, type, 't', 'R', 'N', 'S')): png_read_transparency(info, data, body, size)
		else if (png_chunk_is(data, type, 'I', 'D', 'A', 'T')):
			if (info.ended_data || (info.color == 3 && info.palette_count == 0)):
				info.error = image_bad_format_error()
				break
			info.seen_data = 1
			info.body = body
			info.size = size
			return 1
		else if (png_chunk_is(data, type, 'I', 'E', 'N', 'D')):
			if (size != 0 || info.seen_data == 0): info.error = image_bad_format_error()
			info.seen_end = 1
		else:
			if (info.seen_data): info.ended_data = 1
			# An unknown critical chunk cannot be safely ignored.
			if ((data[type] & 32) == 0): info.error = image_unsupported_error()
	if (info.error == 0 && info.seen_end == 0): info.error = image_truncated_error()
	if (info.error == 0 && info.pos != length): info.error = image_bad_format_error()
	return 0


int png_bits_per_pixel[S](S info):
	return info.channels * info.depth


# Bytes one whole pixel back, which is what the filters compare (at
# least one byte).
int png_pixel_bytes[S](S info):
	return (png_bits_per_pixel(info) + 7) / 8


int png_pass_count[S](S info):
	if (info.interlace): return 7
	return 1


# Bytes of one scanline of `pass_width` pixels, without its filter byte.
int png_row_bytes[S](S info, int pass_width):
	return (pass_width * png_bits_per_pixel(info) + 7) / 8


# The size of the inflated image data: every scanline of every pass
# with its filter byte. Returns -1 and sets info.error when it does not
# fit an int.
int png_raw_size[S](S info):
	int bits_per_pixel = png_bits_per_pixel(info)
	if (info.width > 2147483647 / bits_per_pixel - 7):
		info.error = image_limit_error()
		return -1
	# Extra filter bytes are included in the expanded allocation budget.
	int expected = 0
	for pass in range(png_pass_count(info)):
		int pass_width = png_pass_size(info.width, pass, info.interlace, 0)
		int pass_height = png_pass_size(info.height, pass, info.interlace, 1)
		if (pass_width == 0 || pass_height == 0): continue
		int pass_row = (pass_width * bits_per_pixel + 7) / 8 + 1
		if (pass_height > (2147483647 - expected) / pass_row):
			info.error = image_limit_error()
			return -1
		expected = expected + pass_height * pass_row
	return expected


# Undoes one scanline's filter: reads the row_bytes filtered bytes at
# source[at] and writes the reconstructed ones to row[row_at]. The
# reconstructed prior scanline, when there is one, is at prior[prior_at].
# png.w reconstructs in place, passing the inflated buffer three times;
# png_checked.w keeps two scanlines beside its read-only inflated bytes.
void png_unfilter[R, W, P](R source, int at, W row, int row_at, P prior, int prior_at, int row_bytes, int pixel_bytes, int filter, int has_prior):
	int from = at
	int to = row_at
	int end = at + row_bytes
	# Without a prior scanline "up" adds nothing and Paeth picks the
	# byte to the left, so they are "none" and "sub".
	int kind = filter
	if (has_prior == 0 && kind == 2): kind = 0
	if (has_prior == 0 && kind == 4): kind = 1
	if (kind == 0):
		while (from < end):
			row[to] = cast(byte, source[from])
			from = from + 1
			to = to + 1
		return
	if (kind == 1):
		int first = at + pixel_bytes
		if (first > end): first = end
		while (from < first):
			row[to] = cast(byte, source[from])
			from = from + 1
			to = to + 1
		while (from < end):
			row[to] = cast(byte, ((source[from] & 255) + (row[to - pixel_bytes] & 255)) & 255)
			from = from + 1
			to = to + 1
		return
	int above = prior_at
	if (kind == 2):
		while (from < end):
			row[to] = cast(byte, ((source[from] & 255) + (prior[above] & 255)) & 255)
			from = from + 1
			to = to + 1
			above = above + 1
		return
	int x = 0
	while (from < end):
		int left = 0
		int up = 0
		int upper_left = 0
		if (x >= pixel_bytes): left = row[to - pixel_bytes] & 255
		if (has_prior):
			up = prior[above] & 255
			if (x >= pixel_bytes): upper_left = prior[above - pixel_bytes] & 255
		int value = source[from] & 255
		if (kind == 3): value = value + (left + up) / 2
		if (kind == 4): value = value + png_paeth(left, up, upper_left)
		row[to] = cast(byte, value & 255)
		from = from + 1
		to = to + 1
		above = above + 1
		x = x + 1


# Sample `index` of the reconstructed scanline at row[row_at]: packed
# big-endian bit fields for depths below 8, big-endian 16-bit words for
# depth 16.
int png_sample[P](P row, int row_at, int index, int depth):
	if (depth == 8): return row[row_at + index] & 255
	if (depth == 16): return ((row[row_at + index * 2] & 255) << 8) | (row[row_at + index * 2 + 1] & 255)
	int bit = index * depth
	return ((row[row_at + (bit >> 3)] & 255) >> (8 - depth - (bit & 7))) & ((1 << depth) - 1)


# Converts the `pass_width` pixels of the reconstructed scanline at
# row[row_at] to straight RGBA. Pixel x goes to out[out_at + x *
# out_step], four bytes. Returns 0, or image_bad_format_error for a
# palette index past the palette.
int png_convert_row[S, P, O](S info, P row, int row_at, int pass_width, O out, int out_at, int out_step):
	int depth = info.depth
	int color = info.color
	int channels = info.channels
	if (depth == 8 && color == 6):
		# Eight-bit RGBA is already the output format.
		int from = row_at
		int to = out_at
		int end = row_at + pass_width * 4
		while (from < end):
			out[to] = cast(byte, row[from])
			out[to + 1] = cast(byte, row[from + 1])
			out[to + 2] = cast(byte, row[from + 2])
			out[to + 3] = cast(byte, row[from + 3])
			from = from + 4
			to = to + out_step
		return 0
	if (depth == 8 && color == 2):
		int key_r = info.transparent_r
		int key_g = info.transparent_g
		int key_b = info.transparent_b
		int from = row_at
		int to = out_at
		int end = row_at + pass_width * 3
		while (from < end):
			int r = row[from] & 255
			int g = row[from + 1] & 255
			int b = row[from + 2] & 255
			int a = 255
			if (r == key_r && g == key_g && b == key_b): a = 0
			out[to] = cast(byte, r)
			out[to + 1] = cast(byte, g)
			out[to + 2] = cast(byte, b)
			out[to + 3] = cast(byte, a)
			from = from + 3
			to = to + out_step
		return 0
	for x in range(pass_width):
		int index = x * channels
		int sample = png_sample(row, row_at, index, depth)
		int r = png_sample_to_8(sample, depth)
		int g = r
		int b = r
		int a = 255
		if (color == 2 || color == 6):
			int sample_g = png_sample(row, row_at, index + 1, depth)
			int sample_b = png_sample(row, row_at, index + 2, depth)
			g = png_sample_to_8(sample_g, depth)
			b = png_sample_to_8(sample_b, depth)
			if (color == 6): a = png_sample_to_8(png_sample(row, row_at, index + 3, depth), depth)
			else if (sample == info.transparent_r && sample_g == info.transparent_g && sample_b == info.transparent_b): a = 0
		else if (color == 4): a = png_sample_to_8(png_sample(row, row_at, index + 1, depth), depth)
		else if (color == 0 && sample == info.transparent_gray): a = 0
		else if (color == 3):
			if (sample >= info.palette_count): return image_bad_format_error()
			a = info.alpha[sample] & 255
			r = info.palette[sample * 3] & 255
			g = info.palette[sample * 3 + 1] & 255
			b = info.palette[sample * 3 + 2] & 255
		int at = out_at + x * out_step
		out[at] = cast(byte, r)
		out[at + 1] = cast(byte, g)
		out[at + 2] = cast(byte, b)
		out[at + 3] = cast(byte, a)
	return 0
