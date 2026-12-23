# The .xz and .lzma decoder of libs/standard/compression/xz.w, written
# once for unchecked and checked callers: the .xz stream header and
# footer, block headers with their filter chains, the index, the
# CRC-32, CRC-64 and SHA-256 checks, stream padding and concatenated
# streams, the LZMA2 chunk layer, the legacy .lzma header, and the LZMA
# decoder itself with its range coder.
#
# Every function that reads the input, the tables or the output is
# generic over those sequences and touches them only by indexing. xz.w
# instantiates them with raw `char*` and `int*` buffers, xz_checked.w
# with checked slices, where every index is bounds checked. The scalars
# of a decode are in xz_state, a pointer-free record passed as a type
# parameter (`xz_state*` or `refmut xz_state*`). Nothing here names a
# pointer type, a global, a constant or a string literal, so this file
# compiles under --safe with no unsafe: block
# (docs/projects/safe_mode_adoption.md, "One source, two
# instantiations").
#
# Storage stays with the caller, in three sequences:
#
#   - the workspace, xz_work_size() ints: the LZMA probabilities, the
#     CRC-32 table, the two halves of the CRC-64 table and of its
#     result, and SHA-256's constants, schedule and hash words. (They are not fixed arrays of
#     xz_state because W bounds checks those in every build, at a cost
#     the range decoder's loop cannot pay in the unchecked decoder.)
#   - the output, which is also the LZMA dictionary: a match may reach
#     back to the first byte the current dictionary produced, so the
#     whole output stays readable while it grows.
#   - the index records, two ints per block of the current stream.
#
# xz_step runs the decoder as far as it can and returns to the caller
# for what only the caller can provide: more room in the output, or in
# the records. It continues where it stopped.
#
# The format, and the rules of Python's lzma.decompress this decoder
# follows, are described at the top of xz.w.
import libs.standard.crypto.sha256_scan


int xz_format_error():
	return 1


int xz_options_error():
	return 2


int xz_data_error():
	return 3


int xz_check_error():
	return 4


int xz_truncated_error():
	return 5


int xz_too_large_error():
	return 6


# xz_state.mode: .xz only, .lzma only, or detect per stream.
int xz_mode_xz():
	return 1


int xz_mode_alone():
	return 2


int xz_mode_auto():
	return 3


# One decode.
struct xz_state:
	# The input's length, the most bytes the output may have (-1 for no
	# limit) and the format (xz_mode_*).
	int in_len
	int max_output
	int mode
	# What xz_step does next: 0 a stream starts (or the input ends),
	# 1 a block header or the index of an .xz stream, 2 an LZMA2 chunk
	# header, 3 the symbols of an LZMA chunk, 4 the bytes of a stored
	# chunk, 5 the symbols of a .lzma stream, 6 nothing: the decode is
	# over.
	int phase
	# Sticky: 0, or the xz_*_error() that failed the decode.
	int error
	# Set with an error that fails the decode even after a stream
	# decoded (bad stream padding).
	int fatal
	# Where the next unit starts in the input.
	int pos
	# Streams decoded, whether the last was .xz, and the output's
	# length when the current one started.
	int streams
	int prev_xz
	int mark
	# Bytes of output so far, and how many more the caller must make
	# room for when xz_step returns 1.
	int out_len
	int room_needed
	# Where in the output the LZMA dictionary starts.
	int dict_start
	# The range decoder: the next input byte, the end of its input, and
	# its two 32-bit registers.
	int rc_pos
	int rc_limit
	int range
	int code
	# LZMA: the literal and position bits, the state machine, the last
	# four match distances, and whether the end marker was read.
	int lc
	int lp
	int pb
	int state
	int rep0
	int rep1
	int rep2
	int rep3
	int eopm
	# The run of symbols in progress: the output length it stops at, or
	# with run_capped the length that is the caller's cap.
	int run_limit
	int run_capped
	# Where a multibyte integer ended.
	int vpos
	# The .xz stream: its check type and the blocks recorded so far.
	int check_id
	int record_count
	# The block: its header's size, where its data starts and may end,
	# the sizes its header declares (-1 for none), the output's length
	# when it started, and its delta filters' distances.
	int block_hsize
	int block_data_start
	int block_end
	int block_comp_size
	int block_unc_size
	int block_out_start
	int deltas
	int[4] delta
	# LZMA2: a chunk must reset the dictionary, or set the properties,
	# before one that does not.
	int need_dict_reset
	int need_props
	# The chunk: where its compressed bytes end, or how many stored
	# bytes it has.
	int chunk_end
	int chunk_size
	# The .lzma stream: whether its header gives a size, and the size.
	int alone_known
	int alone_size
	# Which tables of the workspace are filled.
	int crc32_ready
	int crc64_ready
	int sha256_ready


# The workspace. Entries 0 to 14133 are the LZMA probabilities, one
# 11-bit probability per int:
#
#   0     is_match        state * 16 + pos_state
#   192   is_rep          state
#   204   is_rep0         state
#   216   is_rep1         state
#   228   is_rep2         state
#   240   is_rep0_long    state * 16 + pos_state
#   432   dist_slot       len_state * 64 + tree
#   688   dist_special
#   802   align
#   818   match lengths   choice, choice2, low, mid, high
#   1332  rep lengths
#   1846  literals        768 << (lc + lp), with lc + lp <= 4
#
# The tables below follow them.

# The CRC-32 table (reflected polynomial 0xEDB88320), 256 entries.
int xz_work_crc32():
	return 14134


# The high halves of the CRC-64/XZ table, 256 entries.
int xz_work_crc64_high():
	return 14390


# The low halves, 256 entries. They follow the high halves directly:
# xz_crc64_run finds an entry's low half 256 after its high half.
int xz_work_crc64_low():
	return 14646


# The two halves of the CRC-64 xz_crc64_run computed, 2 entries.
int xz_work_crc64_result():
	return 15038


# SHA-256's storage (libs/standard/crypto/sha256_scan.w), 136 entries.
int xz_work_sha256():
	return 14902


# The entries the workspace must have.
int xz_work_size():
	return 15040


# Prepares a state (all zero, as `new` leaves it) for an input of
# in_len bytes in the given format. max_output <= 0 means no limit on
# the output.
void xz_begin[S](S s, int in_len, int max_output, int mode):
	if (in_len < 0): in_len = 0
	s.in_len = in_len
	s.max_output = 0 - 1
	if (max_output > 0): s.max_output = max_output
	s.mode = mode


void xz_fail[S](S s, int code):
	if (s.error == 0): s.error = code


# A truncation when the bound is the end of the input, corruption when it
# is a length field inside the stream.
void xz_fail_bound[S](S s, int bound):
	if (bound >= s.in_len): xz_fail(s, xz_truncated_error())
	else: xz_fail(s, xz_data_error())


int xz_le32[I](I data, int p):
	uint32 v = (data[p] & 255) | ((data[p + 1] & 255) << 8) | ((data[p + 2] & 255) << 16) | ((data[p + 3] & 255) << 24)
	return v


# ---- checksums --------------------------------------------------------

void xz_crc32_fill[W](W w):
	int table = xz_work_crc32()
	uint32 poly = (0xedb8 << 16) | 0x8320
	for n in range(256):
		uint32 c = n
		for k in range(8):
			if ((c & 1) != 0): c = (c >> 1) ^ poly
			else: c = c >> 1
		w[table + n] = c


# The CRC-32 of bytes[start .. start + len).
int xz_crc32[S, W, D](S s, W w, D bytes, int start, int len):
	if (s.crc32_ready == 0):
		xz_crc32_fill(w)
		s.crc32_ready = 1
	int table = xz_work_crc32()
	uint32 c = -1
	int at = start
	int end = start + len
	while (at < end):
		c = (c >> 8) ^ w[table + ((c ^ (bytes[at] & 255)) & 255)]
		at = at + 1
	uint32 r = c ^ -1
	return r


# Whether the CRC-32 stored at data[p] is that of data[start ..
# start + len).
int xz_crc32_ok[S, I, W](S s, I data, W w, int start, int len, int p):
	uint32 want = xz_le32(data, p)
	uint32 got = xz_crc32(s, w, data, start, len)
	return want == got


# CRC-64/XZ (ECMA-182, reflected polynomial 0xC96C5795D7870F42), as two
# 32-bit halves.
void xz_crc64_fill[W](W w):
	int high_table = xz_work_crc64_high()
	int low_table = xz_work_crc64_low()
	uint32 poly_hi = (0xc96c << 16) | 0x5795
	uint32 poly_lo = (0xd787 << 16) | 0x0f42
	for n in range(256):
		uint32 hi = 0
		uint32 lo = n
		for k in range(8):
			int low_bit = lo & 1
			lo = (lo >> 1) | ((hi & 1) << 31)
			hi = hi >> 1
			if (low_bit != 0):
				lo = lo ^ poly_lo
				hi = hi ^ poly_hi
		w[high_table + n] = hi
		w[low_table + n] = lo


# Leaves the CRC-64 of bytes[start .. start + len) in the two result
# entries of the workspace, the high half first. The tables must have
# been filled.
void xz_crc64_run[W, D](W w, D bytes, int start, int len):
	int high_table = xz_work_crc64_high()
	uint32 hi = -1
	uint32 lo = -1
	int end = start + len
	while (start < end):
		# An entry's low half is 256 after its high half.
		int idx = high_table + ((lo ^ (bytes[start] & 255)) & 255)
		lo = ((lo >> 8) | (hi << 24)) ^ w[idx + 256]
		hi = (hi >> 8) ^ w[idx]
		start = start + 1
	hi = hi ^ -1
	lo = lo ^ -1
	int result = xz_work_crc64_result()
	w[result] = hi
	w[result + 1] = lo


# Whether the eight little-endian bytes at data[p] are the CRC-64 of
# out[start .. start + len).
int xz_crc64_ok[S, I, W, O](S s, I data, W w, O out, int start, int len, int p):
	if (s.crc64_ready == 0):
		xz_crc64_fill(w)
		s.crc64_ready = 1
	xz_crc64_run(w, out, start, len)
	int result = xz_work_crc64_result()
	uint32 hi = w[result]
	uint32 lo = w[result + 1]
	for k in range(4):
		if (((lo >> (8 * k)) & 255) != (data[p + k] & 255)): return 0
		if (((hi >> (8 * k)) & 255) != (data[p + k + 4] & 255)): return 0
	return 1


# Whether the 32 bytes at data[p] are the SHA-256 of out[start ..
# start + len).
int xz_sha256_ok[S, I, W, O](S s, I data, W w, O out, int start, int len, int p):
	int base = xz_work_sha256()
	if (s.sha256_ready == 0):
		sha256_scan_fill(w, base)
		s.sha256_ready = 1
	sha256_scan_run(w, base, out, start, len)
	for i in range(32):
		if (sha256_scan_digest_byte(w, base, i) != (data[p + i] & 255)): return 0
	return 1


int xz_check_size(int check_id):
	if (check_id == 0): return 0
	if (check_id <= 3): return 4
	if (check_id <= 6): return 8
	if (check_id <= 9): return 16
	if (check_id <= 12): return 32
	return 64


# Verifies the block check stored at data[p] for out[start ..
# start + len). CRC-32 (1), CRC-64 (4) and SHA-256 (10) are verified;
# the other ids the format reserves pass unverified.
int xz_check_ok[S, I, W, O](S s, I data, W w, O out, int check_id, int start, int len, int p):
	if (check_id == 1):
		uint32 want = xz_le32(data, p)
		uint32 got = xz_crc32(s, w, out, start, len)
		return want == got
	if (check_id == 4): return xz_crc64_ok(s, data, w, out, start, len, p)
	if (check_id == 10): return xz_sha256_ok(s, data, w, out, start, len, p)
	return 1


# 0, with the error set, when `extra` more bytes of output would pass
# the caller's cap.
int xz_reserve[S](S s, int extra):
	if ((s.max_output >= 0) && (extra > s.max_output - s.out_len)):
		xz_fail(s, xz_too_large_error())
		return 0
	return 1


# ---- range decoder ----------------------------------------------------

int xzr_next[S, I](S s, I data):
	if (s.rc_pos >= s.rc_limit):
		int limit = s.rc_limit
		xz_fail_bound(s, limit)
		return 0
	int b = data[s.rc_pos] & 255
	s.rc_pos = s.rc_pos + 1
	return b


# Starts a range coder over data[p .. limit): five init bytes, the first 0.
void xzr_init[S, I](S s, I data, int p, int limit):
	s.rc_pos = p
	s.rc_limit = limit
	uint32 all = -1
	s.range = all
	int first = xzr_next(s, data)
	if (first != 0): xz_fail(s, xz_data_error())
	uint32 code = 0
	for i in range(4):
		int next = xzr_next(s, data)
		code = (code << 8) | next
	s.code = code


int xzr_bit[S, I, W](S s, I data, W probs, int i):
	uint32 rng = s.range
	uint32 code = s.code
	int p = probs[i]
	uint32 bound = (rng >> 11) * p
	int bit = 0
	if (code < bound):
		rng = bound
		probs[i] = p + ((2048 - p) >> 5)
	else:
		rng = rng - bound
		code = code - bound
		probs[i] = p - (p >> 5)
		bit = 1
	if (rng < 16777216):
		rng = rng << 8
		int next = xzr_next(s, data)
		code = (code << 8) | next
	s.range = rng
	s.code = code
	return bit


int xzr_direct[S, I](S s, I data, int count):
	uint32 rng = s.range
	uint32 code = s.code
	uint32 r = 0
	for i in range(count):
		rng = rng >> 1
		int bit = 0
		if (code >= rng):
			code = code - rng
			bit = 1
		r = (r << 1) | bit
		if (rng < 16777216):
			rng = rng << 8
			int next = xzr_next(s, data)
			code = (code << 8) | next
	s.range = rng
	s.code = code
	return r


# The loops below decode several bits with the coder's registers in
# locals; each step is xzr_bit's.

int xzr_tree[S, I, W](S s, I data, W probs, int base, int bits):
	uint32 rng = s.range
	uint32 code = s.code
	int m = 1
	for i in range(bits):
		int at = base + m
		int p = probs[at]
		uint32 bound = (rng >> 11) * p
		if (code < bound):
			rng = bound
			probs[at] = p + ((2048 - p) >> 5)
			m = m << 1
		else:
			rng = rng - bound
			code = code - bound
			probs[at] = p - (p >> 5)
			m = (m << 1) | 1
		if (rng < 16777216):
			rng = rng << 8
			int next = xzr_next(s, data)
			code = (code << 8) | next
	s.range = rng
	s.code = code
	return m - (1 << bits)


int xzr_reverse[S, I, W](S s, I data, W probs, int base, int bits):
	uint32 rng = s.range
	uint32 code = s.code
	int m = 1
	int sym = 0
	for i in range(bits):
		int at = base + m
		int p = probs[at]
		uint32 bound = (rng >> 11) * p
		if (code < bound):
			rng = bound
			probs[at] = p + ((2048 - p) >> 5)
			m = m << 1
		else:
			rng = rng - bound
			code = code - bound
			probs[at] = p - (p >> 5)
			m = (m << 1) | 1
			sym = sym | (1 << i)
		if (rng < 16777216):
			rng = rng << 8
			int next = xzr_next(s, data)
			code = (code << 8) | next
	s.range = rng
	s.code = code
	return sym


# A literal: eight bits, most significant first, from the 768
# probabilities at base. Returns the byte plus 256.
int xzr_literal[S, I, W](S s, I data, W probs, int base):
	uint32 rng = s.range
	uint32 code = s.code
	int sym = 1
	while (sym < 256):
		int at = base + sym
		int p = probs[at]
		uint32 bound = (rng >> 11) * p
		if (code < bound):
			rng = bound
			probs[at] = p + ((2048 - p) >> 5)
			sym = sym << 1
		else:
			rng = rng - bound
			code = code - bound
			probs[at] = p - (p >> 5)
			sym = (sym << 1) | 1
		if (rng < 16777216):
			rng = rng << 8
			int next = xzr_next(s, data)
			code = (code << 8) | next
	s.range = rng
	s.code = code
	return sym


# A literal after a match: each bit is decoded with the probabilities
# selected by the same bit of match_byte, the byte at the last match's
# distance, for as long as the two agree.
int xzr_matched_literal[S, I, W](S s, I data, W probs, int base, int match_byte):
	uint32 rng = s.range
	uint32 code = s.code
	int sym = 1
	int offset = 256
	match_byte = match_byte << 1
	while (sym < 256):
		int match_bit = match_byte & offset
		match_byte = match_byte << 1
		int at = base + offset + match_bit + sym
		int p = probs[at]
		uint32 bound = (rng >> 11) * p
		if (code < bound):
			rng = bound
			probs[at] = p + ((2048 - p) >> 5)
			sym = sym << 1
			offset = offset ^ match_bit
		else:
			rng = rng - bound
			code = code - bound
			probs[at] = p - (p >> 5)
			sym = (sym << 1) | 1
			offset = match_bit
		if (rng < 16777216):
			rng = rng << 8
			int next = xzr_next(s, data)
			code = (code << 8) | next
	s.range = rng
	s.code = code
	return sym


# ---- LZMA -------------------------------------------------------------

# Sets lc/lp/pb from a properties byte; 0 when invalid (lc + lp > 4).
int xz_lzma_props[S](S s, int props):
	if (props > 224): return 0
	s.pb = props / 45
	int rem = props % 45
	s.lp = rem / 9
	s.lc = rem % 9
	if (s.lc + s.lp > 4): return 0
	return 1


void xz_lzma_reset[S, W](S s, W probs):
	int n = 1846 + (768 << (s.lc + s.lp))
	for i in range(n): probs[i] = 1024
	s.state = 0
	s.rep0 = 0
	s.rep1 = 0
	s.rep2 = 0
	s.rep3 = 0


# Match length minus 2.
int xz_lzma_len[S, I, W](S s, I data, W probs, int base, int pos_state):
	if (xzr_bit(s, data, probs, base) == 0): return xzr_tree(s, data, probs, base + 2 + pos_state * 8, 3)
	if (xzr_bit(s, data, probs, base + 1) == 0): return 8 + xzr_tree(s, data, probs, base + 130 + pos_state * 8, 3)
	return 16 + xzr_tree(s, data, probs, base + 258, 8)


# Decodes symbols until out_len reaches limit, an end marker (allowed
# only when allow_eopm), or an error. A match running past limit is
# corrupt data. With cap_limit, limit is only the caller's output cap:
# decoding runs on to the end marker and fails with
# xz_too_large_error() as soon as a symbol would write past it.
#
# Returns 1, with s.room_needed set, when out (out_cap bytes) has no
# room for what the next symbol may write, a match of up to 273 bytes;
# the caller makes room and calls again with the same arguments.
# Returns 0 when the run is over.
int xz_lzma_run[S, I, W, O](S s, I data, W probs, O out, int out_cap, int limit, int allow_eopm, int cap_limit):
	int pb_mask = (1 << s.pb) - 1
	int lp_mask = (1 << s.lp) - 1
	int lc = s.lc
	uint32 eopm_dist = -1
	while (((cap_limit != 0) || (s.out_len < limit)) && (s.error == 0)):
		int pos = s.out_len
		if ((out_cap - pos < 273) && (out_cap < limit)):
			s.room_needed = 273
			if (limit - pos < 273): s.room_needed = limit - pos
			return 1
		int rel = pos - s.dict_start
		int pos_state = rel & pb_mask
		int st = s.state
		if (xzr_bit(s, data, probs, st * 16 + pos_state) == 0):
			if (pos >= limit):
				xz_fail(s, xz_too_large_error())
				return 0
			int prev = 0
			if (rel > 0): prev = out[pos - 1] & 255
			int base = 1846 + 768 * (((rel & lp_mask) << lc) + (prev >> (8 - lc)))
			int sym = 0
			if (st < 7): sym = xzr_literal(s, data, probs, base)
			else:
				if ((s.rep0 < 0) || (s.rep0 >= rel)):
					xz_fail(s, xz_data_error())
					return 0
				int match_byte = out[pos - s.rep0 - 1] & 255
				sym = xzr_matched_literal(s, data, probs, base, match_byte)
			out[pos] = cast(byte, sym & 255)
			s.out_len = pos + 1
			if (st < 4): s.state = 0
			else if (st < 10): s.state = st - 3
			else: s.state = st - 6
			continue
		int length = 0
		if (xzr_bit(s, data, probs, 192 + st) == 0):
			# plain match
			s.rep3 = s.rep2
			s.rep2 = s.rep1
			s.rep1 = s.rep0
			length = xz_lzma_len(s, data, probs, 818, pos_state)
			if (st < 7): s.state = 7
			else: s.state = 10
			int len_state = length
			if (len_state > 3): len_state = 3
			int slot = xzr_tree(s, data, probs, 432 + len_state * 64, 6)
			uint32 dist = slot
			if (slot >= 4):
				int direct = (slot >> 1) - 1
				dist = (2 | (slot & 1)) << direct
				if (slot < 14):
					int low = xzr_reverse(s, data, probs, 688 + dist - slot - 1, direct)
					dist = dist | low
				else:
					uint32 high = xzr_direct(s, data, direct - 4)
					int low = xzr_reverse(s, data, probs, 802, 4)
					dist = dist | (high << 4) | low
			if (dist == eopm_dist):
				if ((allow_eopm != 0) && (s.error == 0)): s.eopm = 1
				else: xz_fail(s, xz_data_error())
				return 0
			s.rep0 = dist
		else if (xzr_bit(s, data, probs, 204 + st) == 0):
			if (xzr_bit(s, data, probs, 240 + st * 16 + pos_state) == 0):
				# short rep: one byte at rep0
				if (st < 7): s.state = 9
				else: s.state = 11
				if ((s.rep0 < 0) || (s.rep0 >= rel)):
					xz_fail(s, xz_data_error())
					return 0
				if (pos >= limit):
					xz_fail(s, xz_too_large_error())
					return 0
				out[pos] = out[pos - s.rep0 - 1]
				s.out_len = pos + 1
				continue
			length = xz_lzma_len(s, data, probs, 1332, pos_state)
			if (st < 7): s.state = 8
			else: s.state = 11
		else:
			int dist_rep = 0
			if (xzr_bit(s, data, probs, 216 + st) == 0):
				dist_rep = s.rep1
			else:
				if (xzr_bit(s, data, probs, 228 + st) == 0):
					dist_rep = s.rep2
				else:
					dist_rep = s.rep3
					s.rep3 = s.rep2
				s.rep2 = s.rep1
			s.rep1 = s.rep0
			s.rep0 = dist_rep
			length = xz_lzma_len(s, data, probs, 1332, pos_state)
			if (st < 7): s.state = 8
			else: s.state = 11
		if (s.error != 0): return 0
		# copy the match: rep0 + 1 bytes back, length + 2 bytes long
		int rep0 = s.rep0
		if ((rep0 < 0) || (rep0 >= rel)):
			xz_fail(s, xz_data_error())
			return 0
		length = length + 2
		if (length > limit - pos):
			if (cap_limit != 0): xz_fail(s, xz_too_large_error())
			else: xz_fail(s, xz_data_error())
			return 0
		int src = pos - rep0 - 1
		int end = pos + length
		while (pos < end):
			out[pos] = out[src]
			pos = pos + 1
			src = src + 1
		s.out_len = pos
	return 0


# ---- .xz container ----------------------------------------------------

# Reads a multibyte integer at p (bounded by end) and returns it, leaving
# the next position in s.vpos. Values of 2^31 and above, over-long and
# non-minimal encodings fail as corrupt data.
int xz_vli[S, I](S s, I data, int p, int end):
	int value = 0
	int shift = 0
	for i in range(9):
		if (p >= end):
			xz_fail_bound(s, end)
			return 0
		int b = data[p] & 255
		p = p + 1
		int bits = b & 127
		if ((i > 0) && (b == 0)):
			xz_fail(s, xz_data_error())
			return 0
		if ((shift > 28) && (bits != 0)):
			xz_fail(s, xz_data_error())
			return 0
		if ((shift == 28) && (bits > 7)):
			xz_fail(s, xz_data_error())
			return 0
		value = value | (bits << shift)
		shift = shift + 7
		if ((b & 128) == 0):
			s.vpos = p
			return value
	xz_fail(s, xz_data_error())
	return 0


# The stream header magic FD 37 7A 58 5A 00 ("\xfd7zXZ\0"), byte i.
int xz_magic_byte(int i):
	if (i == 0): return 253
	if (i == 1): return 55
	if (i == 2): return 122
	if (i == 3): return 88
	if (i == 4): return 90
	return 0


# How many leading magic bytes data[p ..) matches (at most 6).
int xz_magic_match[I](I data, int in_len, int p):
	int i = 0
	while ((i < 6) && (p + i < in_len)):
		if ((data[p + i] & 255) != xz_magic_byte(i)): return i
		i = i + 1
	return i


# The header of an .xz stream at p: the magic, the stream flags and
# their CRC-32. The stream's blocks follow.
void xz_stream_header[S, I, W](S s, I data, W w, int p):
	int in_len = s.in_len
	int matched = xz_magic_match(data, in_len, p)
	if (matched != 6):
		# A proper prefix of the magic is an input cut short.
		if ((in_len - p < 6) && (matched == in_len - p)): xz_fail(s, xz_truncated_error())
		else: xz_fail(s, xz_format_error())
		return
	if (in_len - p < 12):
		xz_fail(s, xz_truncated_error())
		return
	if (xz_crc32_ok(s, data, w, p + 6, 2, p + 8) == 0):
		xz_fail(s, xz_data_error())
		return
	int flag0 = data[p + 6] & 255
	int flag1 = data[p + 7] & 255
	if ((flag0 != 0) || ((flag1 & 240) != 0)):
		xz_fail(s, xz_options_error())
		return
	s.check_id = flag1
	s.record_count = 0
	s.pos = p + 12
	s.phase = 1


# Parses the filter flags of a block header, `filters` of them from q,
# into s.delta and s.deltas; returns the position after them. The last
# filter must be LZMA2 and those before it Delta.
int xz_block_filters[S, I](S s, I data, int q, int hend, int filters):
	int deltas = 0
	for f in range(filters):
		int id = xz_vli(s, data, q, hend)
		if (s.error != 0): return q
		q = s.vpos
		int psize = xz_vli(s, data, q, hend)
		if (s.error != 0): return q
		q = s.vpos
		if (psize > hend - q):
			xz_fail(s, xz_data_error())
			return q
		if (f == filters - 1):
			if (id != 33):
				xz_fail(s, xz_options_error())
				return q
			if ((psize != 1) || (((data[q] & 255) & 192) != 0)):
				xz_fail(s, xz_options_error())
				return q
			if ((data[q] & 255) > 40):
				xz_fail(s, xz_options_error())
				return q
		else if ((id == 3) && (psize == 1)):
			s.delta[deltas] = (data[q] & 255) + 1
			deltas = deltas + 1
		else:
			xz_fail(s, xz_options_error())
			return q
		q = q + psize
	s.deltas = deltas
	return q


# The header of the block at p: its size and CRC-32, the sizes it
# declares, its filters and its padding. The block's LZMA2 chunks
# follow.
void xz_block_header[S, I, W](S s, I data, W w, int p):
	int in_len = s.in_len
	int hsize = ((data[p] & 255) + 1) * 4
	if (hsize > in_len - p):
		xz_fail(s, xz_truncated_error())
		return
	int hend = p + hsize - 4
	if (xz_crc32_ok(s, data, w, p, hsize - 4, hend) == 0):
		xz_fail(s, xz_data_error())
		return
	int flags = data[p + 1] & 255
	if ((flags & 60) != 0):
		xz_fail(s, xz_options_error())
		return
	int filters = (flags & 3) + 1
	int q = p + 2
	int comp_size = 0 - 1
	int unc_size = 0 - 1
	if ((flags & 64) != 0):
		comp_size = xz_vli(s, data, q, hend)
		if (s.error != 0): return
		q = s.vpos
		if (comp_size == 0):
			xz_fail(s, xz_data_error())
			return
	if ((flags & 128) != 0):
		unc_size = xz_vli(s, data, q, hend)
		if (s.error != 0): return
		q = s.vpos
	q = xz_block_filters(s, data, q, hend, filters)
	if (s.error != 0): return
	while (q < hend):
		if ((data[q] & 255) != 0):
			xz_fail(s, xz_options_error())
			return
		q = q + 1
	int data_start = p + hsize
	int end = in_len
	if (comp_size >= 0):
		if (comp_size > in_len - data_start):
			xz_fail(s, xz_truncated_error())
			return
		end = data_start + comp_size
	s.block_hsize = hsize
	s.block_data_start = data_start
	s.block_end = end
	s.block_comp_size = comp_size
	s.block_unc_size = unc_size
	s.block_out_start = s.out_len
	s.need_dict_reset = 1
	s.need_props = 1
	s.pos = data_start
	s.phase = 2


# The end of a block, after the LZMA2 end marker at s.vpos - 1: the
# declared sizes, the filters before LZMA2 undone last one first, the
# block padding and the check. The block is recorded for the index.
void xz_block_end[S, I, W, O, R](S s, I data, W w, O out, R records):
	int in_len = s.in_len
	int data_start = s.block_data_start
	int out_start = s.block_out_start
	int out_len = s.out_len
	int comp = s.vpos - data_start
	int produced = out_len - out_start
	if ((s.block_comp_size >= 0) && (comp != s.block_comp_size)):
		xz_fail(s, xz_data_error())
		return
	if ((s.block_unc_size >= 0) && (produced != s.block_unc_size)):
		xz_fail(s, xz_data_error())
		return
	int fi = s.deltas - 1
	while (fi >= 0):
		int dist = s.delta[fi]
		for i in range(out_start + dist, out_len):
			out[i] = cast(byte, ((out[i] & 255) + (out[i - dist] & 255)) & 255)
		fi = fi - 1
	int q = s.vpos
	while (((q - data_start) & 3) != 0):
		if (q >= in_len):
			xz_fail(s, xz_truncated_error())
			return
		if ((data[q] & 255) != 0):
			xz_fail(s, xz_data_error())
			return
		q = q + 1
	int check_id = s.check_id
	int csize = xz_check_size(check_id)
	if (csize > in_len - q):
		xz_fail(s, xz_truncated_error())
		return
	if (xz_check_ok(s, data, w, out, check_id, out_start, produced, q) == 0):
		xz_fail(s, xz_check_error())
		return
	int count = s.record_count
	records[count * 2] = s.block_hsize + comp + csize
	records[count * 2 + 1] = produced
	s.record_count = count + 1
	s.pos = q + csize
	s.phase = 1


# The index at q and the stream footer after it: the index's records
# against the blocks decoded, its padding and CRC-32, and the footer's
# CRC-32, backward size and stream flags.
void xz_stream_end[S, I, W, R](S s, I data, W w, R records, int q):
	int in_len = s.in_len
	int index_start = q
	q = q + 1
	int count = xz_vli(s, data, q, in_len)
	if (s.error != 0): return
	q = s.vpos
	if (count != s.record_count):
		xz_fail(s, xz_data_error())
		return
	for i in range(count):
		int unpadded = xz_vli(s, data, q, in_len)
		if (s.error != 0): return
		q = s.vpos
		int uncompressed = xz_vli(s, data, q, in_len)
		if (s.error != 0): return
		q = s.vpos
		if ((unpadded != records[i * 2]) || (uncompressed != records[i * 2 + 1])):
			xz_fail(s, xz_data_error())
			return
	while (((q - index_start) & 3) != 0):
		if (q >= in_len):
			xz_fail(s, xz_truncated_error())
			return
		if ((data[q] & 255) != 0):
			xz_fail(s, xz_data_error())
			return
		q = q + 1
	if (in_len - q < 4):
		xz_fail(s, xz_truncated_error())
		return
	if (xz_crc32_ok(s, data, w, index_start, q - index_start, q) == 0):
		xz_fail(s, xz_data_error())
		return
	q = q + 4
	int index_size = q - index_start
	if (in_len - q < 12):
		xz_fail(s, xz_truncated_error())
		return
	if (((data[q + 10] & 255) != 89) || ((data[q + 11] & 255) != 90)):
		xz_fail(s, xz_data_error())
		return
	if (xz_crc32_ok(s, data, w, q + 4, 6, q) == 0):
		xz_fail(s, xz_data_error())
		return
	uint32 backward = xz_le32(data, q + 4)
	uint32 want_backward = index_size / 4 - 1
	if ((backward != want_backward) || ((data[q + 8] & 255) != 0) || ((data[q + 9] & 255) != s.check_id)):
		xz_fail(s, xz_data_error())
		return
	s.streams = s.streams + 1
	s.prev_xz = 1
	s.pos = q + 12
	s.phase = 0


# Between the blocks of an .xz stream: the next block's header, or the
# index when the byte there is 0. Returns 2 when the records have no
# room for one more block.
int xz_block_start[S, I, W, R](S s, I data, W w, R records, int records_cap):
	int q = s.pos
	if (q >= s.in_len):
		xz_fail(s, xz_truncated_error())
		return 0
	if ((data[q] & 255) == 0):
		xz_stream_end(s, data, w, records, q)
		return 0
	if (records_cap < s.record_count * 2 + 2): return 2
	xz_block_header(s, data, w, q)
	return 0


# ---- LZMA2 ------------------------------------------------------------

# The control byte of the LZMA2 chunk at s.pos and what follows it: the
# end marker (which ends the block), the header of an LZMA chunk, whose
# symbols come next, or the header of a stored chunk, whose bytes do.
void xz_chunk_start[S, I, W, O, R](S s, I data, W w, O out, R records):
	int p = s.pos
	int end = s.block_end
	if (p >= end):
		xz_fail_bound(s, end)
		return
	int ctl = data[p] & 255
	p = p + 1
	if (ctl == 0):
		s.vpos = p
		xz_block_end(s, data, w, out, records)
		return
	if ((ctl >= 224) || (ctl == 1)):
		s.need_props = 1
		s.need_dict_reset = 0
		s.dict_start = s.out_len
	else if (s.need_dict_reset != 0):
		xz_fail(s, xz_data_error())
		return
	if (ctl >= 128):
		int hdr = 4
		if (ctl >= 192): hdr = 5
		if (hdr > end - p):
			xz_fail_bound(s, end)
			return
		int unc = ((ctl & 31) << 16) + ((data[p] & 255) << 8) + (data[p + 1] & 255) + 1
		int comp = ((data[p + 2] & 255) << 8) + (data[p + 3] & 255) + 1
		p = p + 4
		if (ctl >= 192):
			if (xz_lzma_props(s, data[p] & 255) == 0):
				xz_fail(s, xz_data_error())
				return
			p = p + 1
			s.need_props = 0
			xz_lzma_reset(s, w)
		else if (s.need_props != 0):
			xz_fail(s, xz_data_error())
			return
		else if (ctl >= 160):
			xz_lzma_reset(s, w)
		if (comp > end - p):
			xz_fail_bound(s, end)
			return
		if (xz_reserve(s, unc) == 0): return
		xzr_init(s, data, p, p + comp)
		s.run_limit = s.out_len + unc
		s.chunk_end = p + comp
		s.phase = 3
		return
	if (ctl > 2):
		xz_fail(s, xz_data_error())
		return
	if (2 > end - p):
		xz_fail_bound(s, end)
		return
	int size = ((data[p] & 255) << 8) + (data[p + 1] & 255) + 1
	p = p + 2
	if (size > end - p):
		xz_fail_bound(s, end)
		return
	if (xz_reserve(s, size) == 0): return
	s.chunk_size = size
	s.pos = p
	s.phase = 4


# The symbols of an LZMA chunk. The chunk must use exactly its
# compressed bytes and leave the range coder's code at 0.
int xz_chunk_run[S, I, W, O](S s, I data, W w, O out, int out_cap):
	int limit = s.run_limit
	int asked = xz_lzma_run(s, data, w, out, out_cap, limit, 0, 0)
	if (asked != 0): return asked
	if (s.error != 0): return 0
	uint32 code = s.code
	if ((s.rc_pos != s.chunk_end) || (code != 0)):
		xz_fail(s, xz_data_error())
		return 0
	s.pos = s.chunk_end
	s.phase = 2
	return 0


# The bytes of a stored chunk.
int xz_chunk_copy[S, I, O](S s, I data, O out, int out_cap):
	int size = s.chunk_size
	int pos = s.out_len
	if (out_cap - pos < size):
		s.room_needed = size
		return 1
	int p = s.pos
	int end = p + size
	# Four bytes a turn: a stored chunk is all copying.
	while (p + 4 <= end):
		out[pos] = data[p]
		out[pos + 1] = data[p + 1]
		out[pos + 2] = data[p + 2]
		out[pos + 3] = data[p + 3]
		pos = pos + 4
		p = p + 4
	while (p < end):
		out[pos] = data[p]
		pos = pos + 1
		p = p + 1
	s.out_len = pos
	s.pos = p
	s.phase = 2
	return 0


# ---- LZMA_alone -------------------------------------------------------

# The 13-byte header of a .lzma stream at p: the properties byte, the
# dictionary size and the uncompressed size, all ones for a stream that
# ends with an end marker. picky is liblzma's auto-detection strictness
# (dictionary sizes of the form 2^n or 2^n + 2^(n-1) only). The
# stream's symbols follow.
void xz_alone_header[S, I, W](S s, I data, W w, int p, int picky):
	int in_len = s.in_len
	int n = in_len - p
	if (n < 1):
		xz_fail(s, xz_truncated_error())
		return
	if (xz_lzma_props(s, data[p] & 255) == 0):
		if ((data[p] & 255) > 224): xz_fail(s, xz_format_error())
		else: xz_fail(s, xz_options_error())
		return
	if (n < 5):
		xz_fail(s, xz_truncated_error())
		return
	if (picky != 0):
		uint32 dict_size = xz_le32(data, p + 1)
		uint32 all = -1
		if (dict_size != all):
			uint32 x = dict_size - 1
			x = x | (x >> 2)
			x = x | (x >> 3)
			x = x | (x >> 4)
			x = x | (x >> 8)
			x = x | (x >> 16)
			x = x + 1
			if (x != dict_size):
				xz_fail(s, xz_format_error())
				return
	if (n < 13):
		xz_fail(s, xz_truncated_error())
		return
	int known = 0
	for i in range(8):
		if ((data[p + 5 + i] & 255) != 255): known = 1
	int size = 0
	if (known != 0):
		if (((data[p + 8] & 255) > 127) || (xz_le32(data, p + 9) != 0)):
			if (picky != 0): xz_fail(s, xz_format_error())
			else: xz_fail(s, xz_too_large_error())
			return
		size = xz_le32(data, p + 5)
	xz_lzma_reset(s, w)
	s.dict_start = s.out_len
	s.eopm = 0
	xzr_init(s, data, p + 13, in_len)
	if (s.error != 0): return
	if (known != 0):
		if (xz_reserve(s, size) == 0): return
		s.run_limit = s.out_len + size
		s.run_capped = 0
	else:
		s.run_limit = 2147483647
		if (s.max_output >= 0): s.run_limit = s.max_output
		s.run_capped = 1
	s.alone_known = known
	s.alone_size = size
	s.phase = 5


# The symbols of a .lzma stream: to the size its header gives, without
# looking for an end marker after it, or to the end marker.
int xz_alone_run[S, I, W, O](S s, I data, W w, O out, int out_cap):
	int limit = s.run_limit
	int capped = s.run_capped
	int asked = xz_lzma_run(s, data, w, out, out_cap, limit, 1, capped)
	if (asked != 0): return asked
	if (s.error != 0): return 0
	if (s.eopm != 0):
		uint32 code = s.code
		if ((code != 0) || ((s.alone_known != 0) && (s.out_len - s.dict_start != s.alone_size))):
			xz_fail(s, xz_data_error())
			return 0
	s.streams = s.streams + 1
	s.prev_xz = 0
	s.pos = s.rc_pos
	s.phase = 0
	return 0


# ---- driver -----------------------------------------------------------

# At s.pos a stream starts, or the input ends. After an .xz stream
# comes stream padding: zero bytes, a multiple of four in all.
void xz_stream_start[S, I, W](S s, I data, W w):
	int p = s.pos
	int in_len = s.in_len
	if (s.streams > 0):
		if (p >= in_len):
			s.phase = 6
			return
		if (s.prev_xz != 0):
			int pad = 0
			while ((p < in_len) && ((data[p] & 255) == 0)):
				p = p + 1
				pad = pad + 1
			if ((pad & 3) != 0):
				s.error = xz_data_error()
				s.fatal = 1
				return
			if (p >= in_len):
				s.phase = 6
				return
	s.mark = s.out_len
	int mode = s.mode
	int is_xz = 0
	if (mode == xz_mode_xz()): is_xz = 1
	else if ((mode == xz_mode_auto()) && (in_len > p) && ((data[p] & 255) == 253)): is_xz = 1
	if (is_xz != 0): xz_stream_header(s, data, w, p)
	else: xz_alone_header(s, data, w, p, mode == xz_mode_auto())


# Runs the decoder as far as the room in out (out_cap bytes, of which
# s.out_len are used) and in records (records_cap ints) allows. data
# holds the s.in_len bytes of input and w is the workspace,
# xz_work_size() ints. Returns
#   0  when the decode is over: s.error is 0 and the output is
#      out[0 .. s.out_len), or s.error is the xz_*_error() that failed
#      it;
#   1  when out must have room for s.room_needed more bytes after its
#      s.out_len, with the bytes it has kept;
#   2  when records must hold at least s.record_count * 2 + 2 ints,
#      with the ints it has kept.
# The rules of Python's lzma.decompress: once a stream has decoded,
# trailing bytes that are not a further valid stream are ignored and
# that stream's output is dropped, but a further stream that is merely
# cut short fails the decode.
int xz_step[S, I, W, O, R](S s, I data, W w, O out, int out_cap, R records, int records_cap):
	while (s.phase != 6):
		int asked = 0
		int phase = s.phase
		if (phase == 0): xz_stream_start(s, data, w)
		else if (phase == 1): asked = xz_block_start(s, data, w, records, records_cap)
		else if (phase == 2): xz_chunk_start(s, data, w, out, records)
		else if (phase == 3): asked = xz_chunk_run(s, data, w, out, out_cap)
		else if (phase == 4): asked = xz_chunk_copy(s, data, out, out_cap)
		else: asked = xz_alone_run(s, data, w, out, out_cap)
		if (s.error != 0):
			if ((s.streams > 0) && (s.error != xz_truncated_error()) && (s.fatal == 0)):
				s.error = 0
				s.out_len = s.mark
			s.phase = 6
			return 0
		if (asked != 0): return asked
	return 0
