# The bzip2 decoder of libs/standard/compression/bzip2.w, written once
# for unchecked and checked callers: the stream header, the block header
# with its used-byte bitmap, selectors and code lengths, the Huffman and
# zero-run decoder, move-to-front, the inverse Burrows-Wheeler
# transform, the initial run-length stage, and the block and stream
# CRCs.
#
# Every function that reads the input, the tables or the output is
# generic over those sequences and touches them only by indexing.
# bzip2.w instantiates them with raw `char*` and `int*` buffers,
# bzip2_checked.w with checked slices, where every index is bounds
# checked. The scalars the decoder keeps between calls are in
# bzip2_state, a pointer-free record passed as a type parameter
# (`bzip2_state*` or `refmut bzip2_state*`). Nothing here names a
# pointer type, a global, a constant or a string literal, so this file
# compiles under --safe with no unsafe: block
# (docs/projects/safe_mode_adoption.md, "One source, two
# instantiations").
#
# Storage stays with the caller. The decoder's tables and the BWT array
# are one sequence of ints, the workspace, laid out by the bzip2_work_*
# functions below: the move-to-front list, the byte counts and their
# running sums, the used-byte map, the CRC table, the Huffman tables of
# the six groups, and then one entry per byte of the block. (They are
# not fixed arrays of bzip2_state because W bounds checks those in
# every build, at a cost the move-to-front loop of the unchecked
# decoder cannot pay; as a caller's sequence they are unchecked there
# and checked under --safe.) bzip2_run reads the input the caller
# buffered, and returns to ask for what only the caller can provide: a
# larger workspace, and room for output whenever the caller's buffer is
# full. The decoder can stop between any two units (the stream header,
# a block header, one Huffman symbol, any output byte) and continue on
# the next call.
#
# The format is described at the top of bzip2.w.


int bzip2_bad_magic_error():
	return 301


int bzip2_truncated_error():
	return 302


int bzip2_bad_data_error():
	return 303


int bzip2_bad_block_crc_error():
	return 304


int bzip2_bad_stream_crc_error():
	return 305


int bzip2_randomized_error():
	return 306


int bzip2_too_large_error():
	return 307


int bzip2_eof_error():
	return 308


# One stream's decoder.
struct bzip2_state:
	# The read cursor in the caller's input: the next byte, and the
	# bits already taken from it, most significant first.
	int pos
	int bitoff
	# Set by a read past the end of the input.
	int short_input
	# 0 stream header, 1 block header or end of stream, 2 symbols,
	# 3 done, 4 writing a block's bytes.
	int state
	# Sticky: 0, or the bzip2_*_error() that failed the stream.
	int error
	int eof
	# The most bytes the stream may produce, -1 for no limit.
	int limit
	int total_out
	# Bytes written to the caller's output since the caller last set
	# this to 0.
	int out_len
	# 100000 times the stream's level: the most bytes a block holds
	# before its run-length stage.
	int block_max
	# The entries the workspace must have before the decoder can go on,
	# and whether its CRC table has been filled.
	int work_needed
	int work_ready
	int combined_crc
	int blocks
	# The current block's header.
	int block_crc
	int orig_ptr
	int num_in_use
	int alpha_size
	int n_groups
	# The selectors kept (at most 18002).
	int n_selectors
	# Symbol decoding.
	int nblock
	# The pending RUNA/RUNB run.
	int run_len
	int run_weight
	# Symbols left in the current group of 50, its table, and the next
	# selector.
	int group_left
	int group
	int sel_idx
	# Writing a block: BWT positions followed, where the walk is, the
	# run-length stage (last byte, how many equal ones in a row), the
	# running CRC, the bytes the block produced so far, and the copies
	# of out_value still to write.
	int out_k
	int out_tpos
	int out_last
	int out_same
	int out_crc
	int out_produced
	int out_pending
	int out_value
	# The table each group of 50 symbols uses.
	byte[18002] selectors


# The workspace. Entries 0 to 255 are the move-to-front list; the other
# tables start at these offsets.

# Occurrences of each byte value in the block, 256 entries.
int bzip2_work_counts():
	return 256


# Running sums of those, 257 entries.
int bzip2_work_sums():
	return 512


# The byte value of each used-byte index, 256 entries.
int bzip2_work_bytes():
	return 770


# The MSB-first CRC-32 table, polynomial 0x04C11DB7, 256 entries.
int bzip2_work_crc():
	return 1026


# For each of the six groups, the number of codes of each length 0 to
# 20: 126 entries.
int bzip2_work_code_counts():
	return 1282


# For each group, the code length of each of up to 258 symbols: 1548
# entries.
int bzip2_work_lengths():
	return 1408


# For each group, its symbols in canonical order: 1548 entries.
int bzip2_work_symbols():
	return 2956


# The block: one entry per byte before the run-length stage, the byte
# in its low 8 bits and, once the block is complete, the inverse BWT
# link above them.
int bzip2_work_block():
	return 4504


# The workspace size that holds every table and a whole block of a
# stream whose state has this block_max.
int bzip2_work_size(int block_max):
	return bzip2_work_block() + block_max


# 0xFFFFFFFF without a bit-31 literal (see libs/extras/compress/crc32.w).
int bzip2_mask32():
	int h = 1 << 16
	return h * h - 1


# Prepares a state (all zero, as `new` leaves it) for one stream that
# may produce at most max_output bytes, no limit when max_output <= 0.
void bzip2_begin[S](S s, int max_output):
	s.limit = 0 - 1
	if (max_output > 0): s.limit = max_output
	s.work_needed = bzip2_work_block()


# Each decoder builds its own CRC table (2048 steps, noise next to one
# block), so there is no process-global cache.
void bzip2_crc_fill[W](W w):
	int table = bzip2_work_crc()
	int poly = 0x04c11db7
	int mask = bzip2_mask32()
	int top = 1 << 31
	for n in range(256):
		int c = n << 24
		for k in range(8):
			if ((c & top) != 0): c = ((c << 1) & mask) ^ poly
			else: c = (c << 1) & mask
		w[table + n] = c & mask


# Reads n <= 24 bits MSB first; past the end it sets short_input and
# returns 0 (the caller rewinds its unit).
int bzip2_bits[S, I](S s, I data, int in_len, int n):
	int v = 0
	while (n > 0):
		if (s.pos >= in_len):
			s.short_input = 1
			return 0
		int avail = 8 - s.bitoff
		int take = avail
		if (n < take): take = n
		int b = data[s.pos] & 255
		v = (v << take) | ((b >> (avail - take)) & ((1 << take) - 1))
		s.bitoff = s.bitoff + take
		n = n - take
		if (s.bitoff == 8):
			s.bitoff = 0
			s.pos = s.pos + 1
	return v


int bzip2_bit[S, I](S s, I data, int in_len):
	if (s.pos >= in_len):
		s.short_input = 1
		return 0
	int v = ((data[s.pos] & 255) >> (7 - s.bitoff)) & 1
	s.bitoff = s.bitoff + 1
	if (s.bitoff == 8):
		s.bitoff = 0
		s.pos = s.pos + 1
	return v


int bzip2_bits32[S, I](S s, I data, int in_len):
	int hi = bzip2_bits(s, data, in_len, 16)
	int lo = bzip2_bits(s, data, in_len, 16)
	return ((hi << 16) | lo) & bzip2_mask32()


# Stream header "BZh1".."BZh9", checked byte by byte so a short prefix
# of a valid header reads as truncation and anything else as bad magic.
# Returns 1 when parsed, 0 to wait for input (or on error).
int bzip2_read_stream_header[S, I](S s, I data, int in_len):
	int i = 0
	while (i < 4):
		if (s.pos + i >= in_len): return 0
		int c = data[s.pos + i] & 255
		int bad = 0
		if (i == 0): bad = c != 66
		else if (i == 1): bad = c != 90
		else if (i == 2): bad = c != 104
		else: bad = (c < 49) || (c > 57)
		if (bad):
			s.error = bzip2_bad_magic_error()
			return 0
		i = i + 1
	s.block_max = ((data[s.pos + 3] & 255) - 48) * 100000
	s.pos = s.pos + 4
	s.combined_crc = 0
	s.state = 1
	return 1


# Canonical code tables for group g from its code lengths: counts[len]
# per length and the symbols sorted by (length, symbol) -- bzip2's
# hbAssignCodes order, the same canonical construction as DEFLATE.
void bzip2_build_table[S, W](S s, W w, int g):
	int len = bzip2_work_lengths() + g * 258
	int cnt = bzip2_work_code_counts() + g * 21
	int alpha_size = s.alpha_size
	for l in range(21): w[cnt + l] = 0
	for i in range(alpha_size):
		int at = cnt + w[len + i]
		w[at] = w[at] + 1
	int k = bzip2_work_symbols() + g * 258
	int l2 = 1
	while (l2 <= 20):
		for s2 in range(alpha_size):
			if (w[len + s2] == l2):
				w[k] = s2
				k = k + 1
		l2 = l2 + 1


# Puts the read cursor back where a unit started. Returns 0, the
# "wait for input" result of every unit.
int bzip2_rewind[S](S s, int pos, int bitoff):
	s.pos = pos
	s.bitoff = bitoff
	return 0


# Parses one block header, or the end-of-stream trailer. Returns 1 when
# a unit was consumed, 0 to wait for input (cursor rewound) or on error.
int bzip2_read_block_header[S, I, W](S s, I data, int in_len, W w):
	int save_pos = s.pos
	int save_bit = s.bitoff
	s.short_input = 0
	int m1 = bzip2_bits(s, data, in_len, 24)
	int m2 = bzip2_bits(s, data, in_len, 24)
	if (s.short_input): return bzip2_rewind(s, save_pos, save_bit)
	if ((m1 == 0x177245) && (m2 == 0x385090)):
		int stored = bzip2_bits32(s, data, in_len)
		if (s.short_input): return bzip2_rewind(s, save_pos, save_bit)
		if (stored != s.combined_crc):
			s.error = bzip2_bad_stream_crc_error()
			return 0
		if (s.bitoff != 0):
			s.bitoff = 0
			s.pos = s.pos + 1
		s.state = 3
		s.eof = 1
		return 1
	if ((m1 != 0x314159) || (m2 != 0x265359)):
		s.error = bzip2_bad_data_error()
		return 0
	int block_crc = bzip2_bits32(s, data, in_len)
	s.block_crc = block_crc
	int randomised = bzip2_bit(s, data, in_len)
	int orig_ptr = bzip2_bits(s, data, in_len, 24)
	s.orig_ptr = orig_ptr
	# Used-byte bitmap: 16 ranges, then 16 bits for each range present.
	int ranges = bzip2_bits(s, data, in_len, 16)
	int bytes = bzip2_work_bytes()
	int num_in_use = 0
	for i in range(16):
		if (((ranges >> (15 - i)) & 1) != 0):
			int bits = bzip2_bits(s, data, in_len, 16)
			for j in range(16):
				if (((bits >> (15 - j)) & 1) != 0):
					w[bytes + num_in_use] = i * 16 + j
					num_in_use = num_in_use + 1
	s.num_in_use = num_in_use
	int n_groups = bzip2_bits(s, data, in_len, 3)
	s.n_groups = n_groups
	int n_sel = bzip2_bits(s, data, in_len, 15)
	if (s.short_input): return bzip2_rewind(s, save_pos, save_bit)
	if (randomised):
		s.error = bzip2_randomized_error()
		return 0
	if ((num_in_use == 0) || (n_groups < 2) || (n_groups > 6) || (n_sel < 1)):
		s.error = bzip2_bad_data_error()
		return 0
	if (orig_ptr > s.block_max):
		s.error = bzip2_bad_data_error()
		return 0
	int alpha_size = num_in_use + 2
	s.alpha_size = alpha_size
	# Selectors: unary group index, MTF-coded. Counts above the format's
	# limit are read and dropped, as bzip2 1.0.8 does.
	for g in range(n_groups): w[g] = g
	int n_selectors = 0
	for sel in range(n_sel):
		int j2 = 0
		while (bzip2_bit(s, data, in_len) != 0):
			j2 = j2 + 1
			if (j2 >= n_groups):
				s.error = bzip2_bad_data_error()
				return 0
		if (s.short_input): return bzip2_rewind(s, save_pos, save_bit)
		int v = w[j2]
		while (j2 > 0):
			w[j2] = w[j2 - 1]
			j2 = j2 - 1
		w[0] = v
		if (sel < 18002):
			s.selectors[sel] = cast(byte, v)
			n_selectors = n_selectors + 1
	s.n_selectors = n_selectors
	# Code lengths: 5-bit start, then per symbol a run of (1, inc/dec)
	# bit pairs closed by a 0 bit; every length must stay in 1..20.
	int lengths = bzip2_work_lengths()
	for t in range(n_groups):
		int curr = bzip2_bits(s, data, in_len, 5)
		for i2 in range(alpha_size):
			while (1):
				if (s.short_input): return bzip2_rewind(s, save_pos, save_bit)
				if ((curr < 1) || (curr > 20)):
					s.error = bzip2_bad_data_error()
					return 0
				if (bzip2_bit(s, data, in_len) == 0): break
				if (bzip2_bit(s, data, in_len) == 0): curr = curr + 1
				else: curr = curr - 1
			w[lengths + t * 258 + i2] = curr
	if (s.short_input): return bzip2_rewind(s, save_pos, save_bit)
	for t2 in range(n_groups): bzip2_build_table(s, w, t2)
	# Symbol-decoding state for the block body.
	int counts = bzip2_work_counts()
	for i3 in range(256):
		w[i3] = i3
		w[counts + i3] = 0
	s.nblock = 0
	s.run_len = 0
	s.run_weight = 1
	s.group_left = 0
	s.group = 0
	s.sel_idx = 0
	s.state = 2
	return 1


# One Huffman symbol from group g, or -1 when no code matches (or the
# input ran out; the caller checks short_input).
int bzip2_decode_symbol[S, I, W](S s, I data, int in_len, W w, int g):
	int cnt = bzip2_work_code_counts() + g * 21
	int code = 0
	int first = 0
	int index = 0
	int l = 1
	while (l <= 20):
		code = code | bzip2_bit(s, data, in_len)
		if (s.short_input): return 0 - 1
		int count = w[cnt + l]
		if (code - count < first):
			int k = index + (code - first)
			if ((k < 0) || (k >= s.alpha_size)): return 0 - 1
			return w[bzip2_work_symbols() + g * 258 + k]
		index = index + count
		first = (first + count) << 1
		code = code << 1
		l = l + 1
	return 0 - 1


# Appends the pending RUNA/RUNB run of the MTF front byte to the block.
int bzip2_flush_run[S, W](S s, W w):
	int run_len = s.run_len
	if (run_len == 0): return 1
	int nblock = s.nblock
	if (nblock + run_len > s.block_max):
		s.error = bzip2_bad_data_error()
		return 0
	int ch = w[bzip2_work_bytes() + w[0]]
	int count = bzip2_work_counts() + ch
	w[count] = w[count] + run_len
	int tt = bzip2_work_block() + nblock
	for i in range(run_len): w[tt + i] = ch
	s.nblock = nblock + run_len
	s.run_len = 0
	s.run_weight = 1
	return 1


# The block's symbols are all in the workspace: checks the BWT primary
# index, links the inverse transform, and starts the writing of the
# block's bytes. Returns 1, or 0 with the error set.
int bzip2_begin_block_output[S, W](S s, W w):
	int nblock = s.nblock
	int orig_ptr = s.orig_ptr
	if ((orig_ptr < 0) || (orig_ptr >= nblock)):
		s.error = bzip2_bad_data_error()
		return 0
	int counts = bzip2_work_counts()
	int sums = bzip2_work_sums()
	int tt = bzip2_work_block()
	w[sums] = 0
	for i in range(256): w[sums + i + 1] = w[sums + i] + w[counts + i]
	for i2 in range(nblock):
		int sum = sums + (w[tt + i2] & 255)
		int at = tt + w[sum]
		w[at] = w[at] | (i2 << 8)
		w[sum] = w[sum] + 1
	s.out_k = 0
	# An entry is a byte and a position below 900000: never negative.
	s.out_tpos = w[tt + orig_ptr] >> 8
	s.out_last = 0 - 1
	s.out_same = 0
	s.out_crc = bzip2_mask32()
	s.out_produced = 0
	s.out_pending = 0
	s.out_value = 0
	s.state = 4
	return 1


# Inverse BWT plus the initial run-length stage (four equal bytes are
# followed by a repeat count), written to out[s.out_len ..] up to
# out_cap and checked against the block CRC when the block is complete.
# Returns 1 when the block is complete; 0 with the error set; and 0
# without an error when out is full, to be called again with room.
int bzip2_write_block[S, W, O](S s, W w, O out, int out_cap):
	int nblock = s.nblock
	int tt = bzip2_work_block()
	int table = bzip2_work_crc()
	int mask = bzip2_mask32()
	int limit = s.limit
	int total_out = s.total_out
	int k = s.out_k
	int t_pos = s.out_tpos
	int last = s.out_last
	int same = s.out_same
	int crc = s.out_crc
	int produced = s.out_produced
	int pending = s.out_pending
	int value = s.out_value
	int out_len = s.out_len
	int full = 0
	while (1):
		if (pending == 0):
			if (k >= nblock): break
			t_pos = w[tt + t_pos]
			int ch = t_pos & 255
			t_pos = t_pos >> 8
			k = k + 1
			pending = 1
			value = ch
			if (same == 4):
				# A repeat count for the four equal bytes just
				# emitted.
				pending = ch
				value = last
				same = 0
			else if (ch == last):
				same = same + 1
			else:
				last = ch
				same = 1
			if (pending == 0): continue
			if ((limit >= 0) && (total_out + produced + pending > limit)):
				s.error = bzip2_too_large_error()
				return 0
			produced = produced + pending
		int count = pending
		if (out_len + count > out_cap):
			count = out_cap - out_len
			full = 1
		for r in range(count):
			out[out_len] = cast(byte, value)
			out_len = out_len + 1
		for r2 in range(count): crc = ((crc << 8) & mask) ^ w[table + (((crc >> 24) ^ value) & 255)]
		pending = pending - count
		if (full): break
	s.out_len = out_len
	if (full):
		s.out_k = k
		s.out_tpos = t_pos
		s.out_last = last
		s.out_same = same
		s.out_crc = crc
		s.out_produced = produced
		s.out_pending = pending
		s.out_value = value
		return 0
	crc = (crc ^ mask) & mask
	if (crc != s.block_crc):
		s.error = bzip2_bad_block_crc_error()
		return 0
	s.total_out = total_out + produced
	int combined = s.combined_crc
	s.combined_crc = ((((combined << 1) & mask) | ((combined >> 31) & 1)) ^ crc) & mask
	s.blocks = s.blocks + 1
	s.state = 1
	return 1


# Decodes Huffman symbols until EOB (then starts the block's output),
# until the input runs out mid-symbol, or until the workspace has no
# room for what the next symbol may add to the block. Returns 1 when
# the block's symbols completed or s.work_needed was raised, 0 to wait
# for input or on error.
int bzip2_read_symbols[S, I, W](S s, I data, int in_len, W w, int w_cap):
	int eob = s.num_in_use + 1
	int block_max = s.block_max
	int bytes = bzip2_work_bytes()
	int counts = bzip2_work_counts()
	int tt = bzip2_work_block()
	# Block entries the workspace has room for.
	int room = w_cap - tt
	if (room > block_max): room = block_max
	while (1):
		# The next symbol may end a run and add a byte. Past block_max
		# that is an error the checks below report.
		int needed = s.nblock + s.run_len + 1
		if (needed > block_max): needed = block_max
		if (needed > room):
			# At least twice what is used, so that a caller who grows
			# the workspace step by step copies each entry once or
			# twice.
			needed = needed * 2
			if (needed < 256): needed = 256
			if (needed > block_max): needed = block_max
			s.work_needed = tt + needed
			return 1
		int g = s.group
		if (s.group_left == 0):
			if (s.sel_idx >= s.n_selectors):
				s.error = bzip2_bad_data_error()
				return 0
			g = s.selectors[s.sel_idx] & 255
		int save_pos = s.pos
		int save_bit = s.bitoff
		s.short_input = 0
		int symbol = bzip2_decode_symbol(s, data, in_len, w, g)
		if (s.short_input): return bzip2_rewind(s, save_pos, save_bit)
		if (symbol < 0):
			s.error = bzip2_bad_data_error()
			return 0
		if (s.group_left == 0):
			s.sel_idx = s.sel_idx + 1
			s.group = g
			s.group_left = 50
		s.group_left = s.group_left - 1
		if (symbol <= 1):
			# RUNA adds 1 * weight, RUNB 2 * weight (bijective base 2).
			if (s.run_weight >= 2 * 1024 * 1024):
				s.error = bzip2_bad_data_error()
				return 0
			s.run_len = s.run_len + (symbol + 1) * s.run_weight
			s.run_weight = s.run_weight * 2
			if (s.run_len > block_max):
				s.error = bzip2_bad_data_error()
				return 0
		else:
			if (bzip2_flush_run(s, w) == 0): return 0
			if (symbol == eob): return bzip2_begin_block_output(s, w)
			int nblock = s.nblock
			if (nblock >= block_max):
				s.error = bzip2_bad_data_error()
				return 0
			int nn = symbol - 1
			int uc = w[nn]
			while (nn > 0):
				w[nn] = w[nn - 1]
				nn = nn - 1
			w[0] = uc
			int ch = w[bytes + uc]
			w[counts + ch] = w[counts + ch] + 1
			w[tt + nblock] = ch
			s.nblock = nblock + 1
	return 0


# Runs the decoder as far as the input in data[.. in_len], the
# workspace w (w_cap entries) and the room in out (out_cap bytes, of
# which s.out_len are used) allow. Returns
#   0  when it can do no more: the stream ended (s.eof), failed
#      (s.error), or needs more input;
#   1  when the workspace must hold at least s.work_needed entries
#      before the next call, with the entries it has kept. A caller
#      may give it bzip2_work_size(s.block_max) entries the first time
#      and is then not asked again;
#   2  when out is full: the caller takes its s.out_len bytes, or makes
#      room, and calls again.
int bzip2_run[S, I, W, O](S s, I data, int in_len, W w, int w_cap, O out, int out_cap):
	while ((s.error == 0) && (s.state != 3)):
		int progressed = 0
		if (s.state == 0): progressed = bzip2_read_stream_header(s, data, in_len)
		else if (w_cap < s.work_needed): return 1
		else if (s.work_ready == 0):
			bzip2_crc_fill(w)
			s.work_ready = 1
			progressed = 1
		else if (s.state == 1): progressed = bzip2_read_block_header(s, data, in_len, w)
		else if (s.state == 2): progressed = bzip2_read_symbols(s, data, in_len, w, w_cap)
		else:
			progressed = bzip2_write_block(s, w, out, out_cap)
			if ((progressed == 0) && (s.error == 0)): return 2
		if (progressed == 0): return 0
	return 0
