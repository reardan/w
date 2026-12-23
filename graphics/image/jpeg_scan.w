# The baseline JPEG decoder of graphics/image/jpeg.w, written once for
# unchecked and checked callers: the marker and segment walk, the
# quantisation and Huffman tables, the frame and scan headers, the
# entropy decoder with restart intervals, the inverse DCT, the
# conversion to RGBA, and the EXIF orientation lookup.
#
# Every function that reads the file or writes pixels is generic over
# those sequences and touches them only by indexing. jpeg.w
# instantiates them with raw `char*` buffers, jpeg_checked.w with
# checked slices, where every index is bounds checked. Everything the
# decoder keeps between calls is in jpeg_state, a pointer-free record
# passed as a type parameter (`jpeg_state*` or `refmut jpeg_state*`):
# its tables and its sample blocks are fixed arrays, which W bounds
# checks in every build. Nothing here names a pointer type, a global, a
# constant or a string literal, so this file compiles under --safe with
# no unsafe: block (docs/projects/safe_mode_adoption.md, "One source,
# two instantiations").
#
# Storage stays with the caller: jpeg_read_headers stops at the scan,
# the caller allocates the pixels, and jpeg_mcu_row decodes one row of
# MCUs into them.
#
# T.81 Annexes B/F: https://www.w3.org/Graphics/JPEG/itu-t81.pdf
import graphics.image.image_codes


# A decode in progress.
struct jpeg_state:
	# 0, or the image_*_error() that failed the file.
	int error
	# Index of the next byte of the file.
	int pos
	# The caller's limits.
	int max_width
	int max_height
	int max_rgba_bytes
	# The frame header.
	int width
	int height
	int components
	int max_h
	int max_v
	int restart_interval
	# 1 when the three components are RGB, not YCbCr.
	int rgb
	# The entropy decoder's current byte and the bits left in it.
	int bits
	int bit_count
	# MCUs decoded so far and the next restart marker's number.
	int mcu
	int restart
	# Component c: its id, sampling factors, quantisation table, DC and
	# AC Huffman tables and DC predictor.
	int[3] id
	int[3] h
	int[3] v
	int[3] table
	int[3] dc_table
	int[3] ac_table
	int[3] predictor
	# Scan position i decodes component order[i].
	int[3] order
	# Quantisation table q at quant[q * 64], in natural order.
	int[256] quant
	int[4] quant_present
	# Zigzag position to natural position.
	int[64] zigzag
	# Huffman table t (DC tables 0 to 3, AC tables 4 to 7): the number
	# of codes of each length at counts[t * 17 + length], and the
	# symbols in code order at symbols[t * 256].
	int[136] counts
	int[8] present
	byte[2048] symbols
	# The inverse DCT's basis, basis[x * 8 + u]: cos((2x + 1) u pi / 16)
	# / 2, and 1 / sqrt(8) for u = 0. The caller fills it: jpeg.w with
	# lib/fmath.w's fcos, a checked caller from jpeg_basis_value.
	float32[64] basis
	# The blocks of the current MCU: component c's h x v blocks of 8 x 8
	# samples at samples[c * 1024], rows of h * 8.
	byte[3072] samples


# The inverse DCT's basis as jpeg.w computes it on x64: cos((2x + 1) u
# pi / 16) / 2 from lib/fmath.w's fcos, and 1 / sqrt(8) for u = 0.
# lib/fmath.w does not compile under --safe, so a checked caller fills
# jpeg_state.basis from these 64 values instead; each literal is the
# shortest that reads back as the same float32, and
# tests/safe_jpeg_diff_test.w compares all 64 with the formula bit for
# bit on x64. fcos is a float32 approximation, and an x86 build's x87
# arithmetic gives 27 of the 64 values a few parts in a million away,
# so these are neither the correctly rounded cosines nor what jpeg.w
# computes on every target.
float32 jpeg_basis_value(int x, int u):
	if (u == 0): return 0.3535533905932738
	int at = x * 8 + u
	if (at == 1): return 0.49039263
	if (at == 2): return 0.46193975
	if (at == 3): return 0.4157348
	if (at == 4): return 0.35355338
	if (at == 5): return 0.27778512
	if (at == 6): return 0.19134173
	if (at == 7): return 0.09754518
	if (at == 9): return 0.4157348
	if (at == 10): return 0.19134173
	if (at == 11): return -0.09754516
	if (at == 12): return -0.35355338
	if (at == 13): return -0.49039266
	if (at == 14): return -0.46193975
	if (at == 15): return -0.2777852
	if (at == 17): return 0.27778512
	if (at == 18): return -0.1913417
	if (at == 19): return -0.49039266
	if (at == 20): return -0.3535534
	if (at == 21): return 0.09754521
	if (at == 22): return 0.46193978
	if (at == 23): return 0.41573483
	if (at == 25): return 0.09754518
	if (at == 26): return -0.46193975
	if (at == 27): return -0.2777852
	if (at == 28): return 0.35355332
	if (at == 29): return 0.41573483
	if (at == 30): return -0.1913415
	if (at == 31): return -0.49039268
	if (at == 33): return -0.09754516
	if (at == 34): return -0.46193975
	if (at == 35): return 0.277785
	if (at == 36): return 0.35355338
	if (at == 37): return -0.41573486
	if (at == 38): return -0.19134192
	if (at == 39): return 0.49039263
	if (at == 41): return -0.2777851
	if (at == 42): return -0.19134179
	if (at == 43): return 0.49039266
	if (at == 44): return -0.3535533
	if (at == 45): return -0.0975451
	if (at == 46): return 0.46193984
	if (at == 47): return -0.4157348
	if (at == 49): return -0.41573483
	if (at == 50): return 0.19134179
	if (at == 51): return 0.097545266
	if (at == 52): return -0.35355327
	if (at == 53): return 0.49039266
	if (at == 54): return -0.4619397
	if (at == 55): return 0.27778476
	if (at == 57): return -0.49039266
	if (at == 58): return 0.46193978
	if (at == 59): return -0.41573486
	if (at == 60): return 0.35355338
	if (at == 61): return -0.27778503
	if (at == 62): return 0.19134195
	if (at == 63): return -0.097544834
	return 0.0


int jpeg_clamp(int value):
	if (value < 0): return 0
	if (value > 255): return 255
	return value


int jpeg_u16[I](I data, int at):
	return ((data[at] & 255) << 8) | (data[at + 1] & 255)


# Starts a decode of `length` bytes: applies the caller's limits, reads
# the start-of-image marker and fills the zigzag order. Returns 0, or
# the error, which is also left in s.error. The caller fills s.basis
# before the first jpeg_mcu_row.
int jpeg_begin[S, I](S s, I data, int length, int max_input_bytes, int max_width, int max_height, int max_rgba_bytes):
	s.error = 0
	s.pos = 2
	s.max_width = max_width
	s.max_height = max_height
	s.max_rgba_bytes = max_rgba_bytes
	s.width = 0
	s.height = 0
	s.components = 0
	s.max_h = 0
	s.max_v = 0
	s.restart_interval = 0
	s.rgb = 0
	s.bits = 0
	s.bit_count = 0
	s.mcu = 0
	s.restart = 0
	for i in range(3): s.predictor[i] = 0
	for i in range(4): s.quant_present[i] = 0
	for i in range(8): s.present[i] = 0
	if (max_input_bytes < 1 || max_width < 1 || max_height < 1 || max_rgba_bytes < 4 || length > max_input_bytes): s.error = image_limit_error()
	else if (length < 2): s.error = image_truncated_error()
	else if ((data[0] & 255) != 255 || (data[1] & 255) != 216): s.error = image_bad_format_error()
	if (s.error != 0): return s.error
	int index = 0
	for diagonal in range(15):
		for step in range(8):
			int x = step
			int y = diagonal - step
			if ((diagonal & 1) != 0):
				y = step
				x = diagonal - step
			if (x >= 0 && x < 8 && y >= 0 && y < 8):
				s.zigzag[index] = y * 8 + x
				index = index + 1
	return 0


# The marker at s.pos, after any fill bytes; 0 with s.error set when
# there is none.
int jpeg_marker[S, I](S s, I data, int length):
	if (s.pos >= length):
		s.error = image_truncated_error()
		return 0
	if ((data[s.pos] & 255) != 255):
		s.error = image_bad_format_error()
		return 0
	while (s.pos < length && (data[s.pos] & 255) == 255): s.pos = s.pos + 1
	if (s.pos >= length):
		s.error = image_truncated_error()
		return 0
	int marker = data[s.pos] & 255
	s.pos = s.pos + 1
	if (marker == 0): s.error = image_bad_format_error()
	return marker


# The next bit of the entropy-coded data, most significant first. A
# 0xFF data byte is followed by a stuffed zero.
int jpeg_bit[S, I](S s, I data, int length):
	if (s.error != 0): return 0
	if (s.bit_count == 0):
		if (s.pos >= length):
			s.error = image_truncated_error()
			return 0
		s.bits = data[s.pos] & 255
		s.pos = s.pos + 1
		if (s.bits == 255):
			if (s.pos >= length):
				s.error = image_truncated_error()
				return 0
			if ((data[s.pos] & 255) != 0):
				s.error = image_compressed_data_error()
				return 0
			s.pos = s.pos + 1
		s.bit_count = 8
	s.bit_count = s.bit_count - 1
	return (s.bits >> s.bit_count) & 1


# Decodes one symbol with Huffman table `table` (0 to 7).
int jpeg_symbol[S, I](S s, I data, int length, int table):
	int code = 0
	int first = 0
	int index = 0
	for bits in range(1, 17):
		int bit = jpeg_bit(s, data, length)
		code = (code << 1) | bit
		if (s.error != 0): return 0
		int count = s.counts[table * 17 + bits]
		if (code >= first && code - first < count): return s.symbols[table * 256 + index + code - first] & 255
		index = index + count
		first = (first + count) << 1
	s.error = image_compressed_data_error()
	return 0


# Reads `count` bits as a signed value (T.81 F.2.2.1's EXTEND).
int jpeg_receive[S, I](S s, I data, int length, int count):
	int value = 0
	for i in range(count):
		int bit = jpeg_bit(s, data, length)
		value = (value << 1) | bit
	if (count > 0 && value < (1 << (count - 1))): value = value - (1 << count) + 1
	return value


# Decodes block (bx, by) of component c in the current MCU into
# s.samples: the DC difference, the AC run lengths, dequantisation and
# the inverse DCT.
void jpeg_block[S, I](S s, I data, int length, int c, int bx, int by):
	float32[64] coefficients
	float32[64] temporary
	for i in range(64): coefficients[i] = 0.0
	int quant = s.table[c] * 64
	int dc_table = s.dc_table[c]
	int category = jpeg_symbol(s, data, length, dc_table)
	if (category > 11):
		s.error = image_compressed_data_error()
		return
	int difference = jpeg_receive(s, data, length, category)
	int predictor = s.predictor[c] + difference
	s.predictor[c] = predictor
	if (predictor < -2048 || predictor > 2047):
		s.error = image_compressed_data_error()
		return
	coefficients[0] = cast(float32, predictor * s.quant[quant])
	int ac_table = 4 + s.ac_table[c]
	# The last row and column of the block that hold a coefficient.
	int last_row = 0
	int last_column = 0
	int index = 1
	while (index < 64 && s.error == 0):
		int symbol = jpeg_symbol(s, data, length, ac_table)
		int count = symbol & 15
		int run = symbol >> 4
		if (count == 0):
			if (run == 0): break
			if (run != 15):
				s.error = image_compressed_data_error()
				break
			index = index + 16
			if (index > 64): s.error = image_compressed_data_error()
		else:
			index = index + run
			if (count > 10 || index >= 64):
				s.error = image_compressed_data_error()
				break
			int natural = s.zigzag[index]
			int level = jpeg_receive(s, data, length, count)
			coefficients[natural] = cast(float32, level * s.quant[quant + natural])
			if ((natural >> 3) > last_row): last_row = natural >> 3
			if ((natural & 7) > last_column): last_column = natural & 7
			index = index + 1
	if (s.error != 0): return
	# Separable inverse DCT. The sums leave out the columns and rows
	# past the last coefficient: their terms are zeros, and adding a
	# zero to a sum that started at 0.0 does not change it, so each
	# sample is the same float it would be with all eight terms.
	for y in range(last_row + 1):
		for x in range(8):
			float32 sum = 0.0
			for u in range(last_column + 1): sum = sum + coefficients[y * 8 + u] * s.basis[x * 8 + u]
			temporary[y * 8 + x] = sum
	int stride = s.h[c] * 8
	int origin = c * 1024 + by * 8 * stride + bx * 8
	for y in range(8):
		for x in range(8):
			float32 sum = 0.0
			for v in range(last_row + 1): sum = sum + temporary[v * 8 + x] * s.basis[y * 8 + v]
			s.samples[origin + y * stride + x] = cast(byte, jpeg_clamp(cast(int, sum + 128.5)))


# Ends an entropy-coded interval: the bits left in the current byte
# must be ones.
void jpeg_align[S](S s):
	int mask = (1 << s.bit_count) - 1
	if ((s.bits & mask) != mask): s.error = image_compressed_data_error()
	s.bit_count = 0


# DQT: `size` bytes at data[at].
void jpeg_quantization[S, I](S s, I data, int at, int size):
	int pos = 0
	while (pos < size && s.error == 0):
		int info = data[at + pos] & 255
		pos = pos + 1
		if ((info >> 4) != 0):
			s.error = image_unsupported_error()
			return
		int id = info & 15
		if (id > 3 || size - pos < 64):
			s.error = image_bad_format_error()
			return
		for i in range(64):
			int value = data[at + pos + i] & 255
			if (value == 0): s.error = image_bad_format_error()
			s.quant[id * 64 + s.zigzag[i]] = value
		s.quant_present[id] = 1
		pos = pos + 64


# DHT: `size` bytes at data[at].
void jpeg_huffman_tables[S, I](S s, I data, int at, int size):
	int pos = 0
	while (pos < size && s.error == 0):
		if (size - pos < 17):
			s.error = image_bad_format_error()
			return
		int info = data[at + pos] & 255
		int id = info & 15
		int kind = info >> 4
		if (id > 3 || kind > 1):
			s.error = image_bad_format_error()
			return
		int table = kind * 4 + id
		int count = 0
		int code = 0
		for bits in range(1, 17):
			int n = data[at + pos + bits] & 255
			s.counts[table * 17 + bits] = n
			count = count + n
			if (n > 0 && code + n >= (1 << bits)): s.error = image_bad_format_error()
			code = (code + n) << 1
		pos = pos + 17
		if (count < 1 || count > 256 || count > size - pos):
			s.error = image_bad_format_error()
			return
		for i in range(count): s.symbols[table * 256 + i] = cast(byte, data[at + pos + i])
		s.present[table] = 1
		pos = pos + count


# SOF0: `size` bytes at data[at].
void jpeg_frame[S, I](S s, I data, int at, int size):
	if (s.components != 0 || size < 6):
		s.error = image_bad_format_error()
		return
	if ((data[at] & 255) != 8):
		s.error = image_unsupported_error()
		return
	s.height = jpeg_u16(data, at + 1)
	s.width = jpeg_u16(data, at + 3)
	s.components = data[at + 5] & 255
	if (s.components != 1 && s.components != 3):
		s.error = image_unsupported_error()
		return
	if (size != 6 + s.components * 3):
		s.error = image_bad_format_error()
		return
	if (s.width < 1 || s.height < 1 || s.width > s.max_width || s.height > s.max_height || s.width > s.max_rgba_bytes / 4 || s.height > s.max_rgba_bytes / 4 / s.width):
		s.error = image_limit_error()
		return
	int blocks = 0
	for i in range(s.components):
		int id = data[at + 6 + i * 3] & 255
		int h = (data[at + 7 + i * 3] & 255) >> 4
		int v = data[at + 7 + i * 3] & 15
		int table = data[at + 8 + i * 3] & 255
		s.id[i] = id
		s.h[i] = h
		s.v[i] = v
		s.table[i] = table
		for j in range(i):
			if (s.id[j] == id): s.error = image_bad_format_error()
		if (h < 1 || h > 4 || v < 1 || v > 4 || table > 3): s.error = image_bad_format_error()
		if (h > s.max_h): s.max_h = h
		if (v > s.max_v): s.max_v = v
		blocks = blocks + h * v
	if (s.error != 0): return
	if (blocks > 10): s.error = image_unsupported_error()
	for i in range(s.components):
		if ((s.max_h % s.h[i]) != 0 || (s.max_v % s.v[i]) != 0): s.error = image_unsupported_error()
	if (s.components == 1 && (s.max_h != 1 || s.max_v != 1)): s.error = image_unsupported_error()
	if (s.components == 3 && s.id[0] == 'R' && s.id[1] == 'G' && s.id[2] == 'B'): s.rgb = 1


# SOS: `size` bytes at data[at]. Checks that the scan is the one
# interleaved baseline scan this decoder reads and that its tables
# exist.
void jpeg_scan_header[S, I](S s, I data, int at, int size):
	if (s.components == 0 || size != 4 + 2 * s.components || (data[at] & 255) != s.components):
		s.error = image_unsupported_error()
		return
	if ((data[at + size - 3] & 255) != 0 || (data[at + size - 2] & 255) != 63 || (data[at + size - 1] & 255) != 0):
		s.error = image_unsupported_error()
		return
	int seen = 0
	for i in range(s.components):
		int id = data[at + 1 + 2 * i] & 255
		int found = -1
		for j in range(s.components):
			if (s.id[j] == id): found = j
		if (found < 0 || (seen & (1 << found)) != 0):
			s.error = image_bad_format_error()
			return
		seen = seen | (1 << found)
		s.order[i] = found
		int selectors = data[at + 2 + 2 * i] & 255
		int dc_table = selectors >> 4
		int ac_table = selectors & 15
		s.dc_table[found] = dc_table
		s.ac_table[found] = ac_table
		if (dc_table > 3 || ac_table > 3):
			s.error = image_bad_format_error()
			return
		if (s.present[dc_table] == 0 || s.present[4 + ac_table] == 0 || s.quant_present[s.table[found]] == 0):
			s.error = image_bad_format_error()
			return


# Reads segments from s.pos on. Returns 1 at the scan, with the frame in
# s.width, s.height and the rest: the caller allocates width * height *
# 4 bytes of pixels and calls jpeg_mcu_row for each of jpeg_mcu_rows
# rows, then jpeg_finish. Returns 0 with s.error set when the file fails
# first.
int jpeg_read_headers[S, I](S s, I data, int length):
	while (s.error == 0):
		int marker = jpeg_marker(s, data, length)
		if (s.error != 0): break
		if (marker == 216 || marker == 217 || (marker >= 208 && marker <= 215) || marker == 1):
			s.error = image_bad_format_error()
			break
		if (length - s.pos < 2):
			s.error = image_truncated_error()
			break
		int size = jpeg_u16(data, s.pos)
		if (size < 2):
			s.error = image_bad_format_error()
			break
		if (size > length - s.pos):
			s.error = image_truncated_error()
			break
		int payload = s.pos + 2
		s.pos = s.pos + size
		size = size - 2
		if (marker == 219): jpeg_quantization(s, data, payload, size)
		else if (marker == 196): jpeg_huffman_tables(s, data, payload, size)
		else if (marker == 192): jpeg_frame(s, data, payload, size)
		else if (marker == 221):
			if (size != 2): s.error = image_bad_format_error()
			else: s.restart_interval = jpeg_u16(data, payload)
		else if (marker == 218):
			jpeg_scan_header(s, data, payload, size)
			return s.error == 0
		else if (marker == 238):
			# The Adobe segment's transform byte: 0 RGB, 1 YCbCr.
			if (size >= 12 && (data[payload] & 255) == 'A' && (data[payload + 1] & 255) == 'd' && (data[payload + 2] & 255) == 'o' && (data[payload + 3] & 255) == 'b' && (data[payload + 4] & 255) == 'e'):
				int transform = data[payload + 11] & 255
				if (transform == 0): s.rgb = 1
				else if (transform == 1): s.rgb = 0
				else: s.error = image_unsupported_error()
		else if ((marker >= 224 && marker <= 239) || marker == 254):
			# Application metadata and comments do not affect
			# allocation or decode.
			continue
		else: s.error = image_unsupported_error()
	return 0


# Pixel rows one row of MCUs covers.
int jpeg_mcu_height[S](S s):
	return s.max_v * 8


int jpeg_mcu_rows[S](S s):
	return (s.height + s.max_v * 8 - 1) / (s.max_v * 8)


# Decodes MCU row `my` and writes its pixels as straight RGBA: the
# pixel at column px of the row's line y goes to out[out_at + (y *
# width + px) * 4]. Lines past the image's height are not written.
# Returns 0, or the error.
int jpeg_mcu_row[S, I, O](S s, I data, int length, int my, O out, int out_at):
	int max_h = s.max_h
	int max_v = s.max_v
	int width = s.width
	int components = s.components
	int rgb = s.rgb
	int mcu_width = max_h * 8
	int mcu_height = max_v * 8
	int columns = (width + mcu_width - 1) / mcu_width
	for mx in range(columns):
		if (s.restart_interval > 0 && s.mcu > 0 && (s.mcu % s.restart_interval) == 0):
			jpeg_align(s)
			if (s.error != 0): break
			int marker = jpeg_marker(s, data, length)
			if (marker != 208 + s.restart): s.error = image_compressed_data_error()
			if (s.error != 0): break
			s.restart = (s.restart + 1) & 7
			for i in range(s.components): s.predictor[i] = 0
		for i in range(s.components):
			int c = s.order[i]
			for by in range(s.v[c]):
				for bx in range(s.h[c]):
					jpeg_block(s, data, length, c, bx, by)
					if (s.error != 0): break
				if (s.error != 0): break
			if (s.error != 0): break
		if (s.error != 0): break
		for y in range(mcu_height):
			if (my * mcu_height + y >= s.height): break
			# Where this line's samples start in each component's
			# blocks, and how far apart they are.
			int row0 = (y * s.v[0] / max_v) * s.h[0] * 8
			int row1 = 0
			int row2 = 0
			int h0 = s.h[0]
			int h1 = 0
			int h2 = 0
			if (components == 3):
				h1 = s.h[1]
				h2 = s.h[2]
				row1 = 1024 + (y * s.v[1] / max_v) * h1 * 8
				row2 = 2048 + (y * s.v[2] / max_v) * h2 * 8
			int offset = out_at + (y * width + mx * mcu_width) * 4
			for x in range(mcu_width):
				if (mx * mcu_width + x >= width): break
				int r = s.samples[row0 + x * h0 / max_h] & 255
				int g = r
				int b = r
				if (components == 3):
					int second = s.samples[row1 + x * h1 / max_h] & 255
					int third = s.samples[row2 + x * h2 / max_h] & 255
					if (rgb):
						g = second
						b = third
					else:
						int luma = r
						int cb = second - 128
						int cr = third - 128
						r = jpeg_clamp(cast(int, cast(float32, luma) + 1.402 * cast(float32, cr) + 0.5))
						g = jpeg_clamp(cast(int, cast(float32, luma) - 0.344136 * cast(float32, cb) - 0.714136 * cast(float32, cr) + 0.5))
						b = jpeg_clamp(cast(int, cast(float32, luma) + 1.772 * cast(float32, cb) + 0.5))
				out[offset] = cast(byte, r)
				out[offset + 1] = cast(byte, g)
				out[offset + 2] = cast(byte, b)
				out[offset + 3] = cast(byte, 255)
				offset = offset + 4
		s.mcu = s.mcu + 1
	return s.error


# After the last MCU row: the scan must end on a byte boundary and be
# followed by the end-of-image marker.
void jpeg_finish[S, I](S s, I data, int length):
	if (s.error != 0): return
	jpeg_align(s)
	if (s.error != 0): return
	int marker = jpeg_marker(s, data, length)
	if (marker != 217 && s.error == 0): s.error = image_unsupported_error()


# TIFF integer of `size` (2 or 4) bytes at data[at], little-endian when
# `little`.
int jpeg_tiff_int[I](I data, int at, int size, int little):
	int value = 0
	for i in range(size):
		int index = i
		if (little): index = size - 1 - i
		value = (value << 8) | (data[at + index] & 255)
	return value


# Orientation tag of an APP1 "Exif\0\0" payload's IFD0, `size` bytes at
# data[at], or 0 when absent or malformed. Every offset is checked
# against the payload.
int jpeg_exif_orientation[I](I data, int at, int size):
	if (size < 14 || (data[at] & 255) != 'E' || (data[at + 1] & 255) != 'x' || (data[at + 2] & 255) != 'i' || (data[at + 3] & 255) != 'f' || (data[at + 4] & 255) != 0 || (data[at + 5] & 255) != 0): return 0
	int tiff = at + 6
	int length = size - 6
	int little = 0
	if ((data[tiff] & 255) == 'I' && (data[tiff + 1] & 255) == 'I'): little = 1
	else if ((data[tiff] & 255) != 'M' || (data[tiff + 1] & 255) != 'M'): return 0
	if (jpeg_tiff_int(data, tiff + 2, 2, little) != 42): return 0
	# Offsets are unsigned 32-bit; reject any with the top bit set.
	if ((data[tiff + 4 + 3 * little] & 128) != 0): return 0
	int ifd = jpeg_tiff_int(data, tiff + 4, 4, little)
	if (ifd < 8 || ifd > length - 2): return 0
	int count = jpeg_tiff_int(data, tiff + ifd, 2, little)
	if (count > (length - ifd - 2) / 12): return 0
	for i in range(count):
		int entry = tiff + ifd + 2 + i * 12
		if (jpeg_tiff_int(data, entry, 2, little) != 274): continue
		# SHORT (type 3), one value, stored in the entry's first two
		# bytes.
		if (jpeg_tiff_int(data, entry + 2, 2, little) != 3 || jpeg_tiff_int(data, entry + 4, 4, little) != 1): return 0
		int orientation = jpeg_tiff_int(data, entry + 8, 2, little)
		if (orientation < 1 || orientation > 8): return 0
		return orientation
	return 0


# EXIF orientation (1 to 8) from the first APP1 Exif segment with a
# valid tag before the first scan; 1 when no segment has one or the
# markers are malformed.
int jpeg_orientation[I](I data, int length):
	if (length < 4 || (data[0] & 255) != 255 || (data[1] & 255) != 216): return 1
	int pos = 2
	while (pos + 4 <= length):
		if ((data[pos] & 255) != 255): return 1
		int marker = data[pos + 1] & 255
		if (marker == 255):
			pos = pos + 1
			continue
		# Scan data, EOI and standalone markers end the header
		# segments.
		if (marker == 218 || marker == 217 || marker == 216 || marker == 0 || marker == 1 || (marker >= 208 && marker <= 215)): return 1
		int size = jpeg_u16(data, pos + 2)
		if (size < 2 || size > length - pos - 2): return 1
		if (marker == 225):
			int orientation = jpeg_exif_orientation(data, pos + 4, size - 2)
			if (orientation != 0): return orientation
		pos = pos + 2 + size
	return 1
