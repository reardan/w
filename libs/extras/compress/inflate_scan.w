# The RFC 1951 DEFLATE decoder of libs/extras/compress/inflate.w, written
# once for unchecked and checked callers.
#
# Every function that reads the compressed bytes or writes the output is
# generic over those sequences and touches them only by indexing:
# unchecked callers instantiate `I input` and `O out` with raw `char*`
# buffers (inflate.w), checked callers with a `ref byte[]` view and a
# `refmut byte[]` view (inflate_checked.w), where every read, every
# output write and every back-reference into the output is bounds
# checked. The decoder's own storage is two pointer-free records, also
# passed as type parameters (`S` is `inflate_state*` or
# `refmut inflate_state*`, `H` is `inflate_tables*` or
# `refmut inflate_tables*`). The Huffman tables are fixed arrays in the
# second, which W bounds checks in every build, so the table indexing is
# checked for the unchecked instantiation as well. Nothing here names a pointer
# type, a global, a constant or a string literal, so this file compiles
# under --safe with no unsafe: block
# (docs/projects/safe_mode_adoption.md, "One source, two instantiations").
#
# The output is one contiguous buffer that the caller owns:
# inflate_step decodes until the stream ends, an error is found or the
# buffer is full, and returns 1 in the last case with the position saved
# in the state. The caller makes room and calls again with the same
# input. Back-references read the output itself, so the buffer always
# begins with the history they may reach: inflate.w grows one buffer
# that holds everything, inflate_checked.w keeps a fixed window and
# slides it (its inflate_slide).
#
# Canonical Huffman decoding is the puff.c construction (Mark Adler,
# zlib contrib): a count per code length and the symbols sorted by code,
# decoded one bit at a time against per-length boundaries. See inflate.w
# for the format notes and the API contract; the error codes below are
# its INFLATE_ERR_* values.


int inflate_bad_btype_error():
	return 1


int inflate_bad_stored_len_error():
	return 2


int inflate_bad_huffman_error():
	return 3


int inflate_bad_distance_error():
	return 4


int inflate_truncated_error():
	return 5


int inflate_too_large_error():
	return 6


# The storage a dynamic block needs: its code lengths and two canonical
# Huffman tables. Table 0 is the literal/length code and table 1 the
# distance code; while the header is read, table 1 first holds the
# code-length alphabet's code. A table is count[len] for len in 0..15
# (count[0] is the number of unused symbols) and the coded symbols
# sorted by (length, then symbol number). Table `which` has its counts
# at count[which * 16] and its symbols at symbol[which * 288]: 288 is
# the largest literal/length alphabet a block can declare (HLIT's
# maximum), 32 the largest distance alphabet.
struct inflate_tables:
	# The code-length alphabet's 19 lengths, then the literal/length
	# and distance lengths together (at most 288 + 32).
	int[320] lengths
	int[32] count
	int[320] symbol


# Everything the decoder remembers between calls, besides the tables.
struct inflate_state:
	# Input position: the next byte, and the next bit within it (LSB
	# first).
	int byte_pos
	int bit_pos
	# The input byte at byte_pos while bit_pos is not 0, so that the
	# input is indexed once a byte and not once a bit.
	int current
	# 0, or the error that stopped the stream. Once set, every reader is
	# a no-op, so a truncated or malformed stream unwinds without each
	# call site checking each intermediate result.
	int status
	# Cap on the bytes this stream may add to the output; negative means
	# none.
	int max_output
	# Bytes of the output buffer in use, and how many of them were there
	# before decoding began (a preset window, not counted against the
	# cap).
	int length
	int base
	# Non-zero: input that ends on a byte-aligned block boundary ends
	# the stream cleanly (a piece cut after a sync flush).
	int sync
	# 0 at a block header, 1 inside a stored block, 2 inside a Huffman
	# block, 3 when the stream is finished, 4 at a dynamic block's
	# header after its three BFINAL/BTYPE bits.
	int phase
	# BFINAL of the current block.
	int final
	# Bytes of the current stored block not copied yet.
	int stored_left
	# A back-reference not fully copied yet, and a literal waiting for
	# room (-1 for none).
	int copy_left
	int copy_distance
	int held
	# Non-zero inside a fixed-code block, which needs no tables.
	int fixed
	# Non-zero when the caller passes table storage. A caller that sets
	# it to 0 is asked for the tables when a dynamic block needs them.
	int tables


# Prepares s for a new stream. window_length bytes already in the output
# buffer are history that distances may reach; max_output caps the bytes
# added after them (negative: no cap). tables says whether the caller
# passes table storage from the first inflate_step on.
void inflate_begin[S](S s, int window_length, int max_output, int sync, int tables):
	s.byte_pos = 0
	s.bit_pos = 0
	s.current = 0
	s.status = 0
	s.max_output = max_output
	s.length = window_length
	s.base = window_length
	s.sync = sync
	s.phase = 0
	s.final = 0
	s.stored_left = 0
	s.copy_left = 0
	s.copy_distance = 0
	s.held = 0 - 1
	s.fixed = 0
	s.tables = tables


# Input bytes read so far, a partly read byte included.
int inflate_consumed[S](S s):
	if (s.bit_pos != 0): return s.byte_pos + 1
	return s.byte_pos


int inflate_bit[S, I](S s, I input, int in_length):
	if (s.status != 0): return 0
	if (s.bit_pos == 0):
		if (s.byte_pos >= in_length):
			s.status = inflate_truncated_error()
			return 0
		s.current = input[s.byte_pos] & 255
	int b = (s.current >> s.bit_pos) & 1
	s.bit_pos = s.bit_pos + 1
	if (s.bit_pos == 8):
		s.bit_pos = 0
		s.byte_pos = s.byte_pos + 1
	return b


# A multi-bit field that is not a Huffman code: LSB first, so the first
# bit read is the field's low bit.
int inflate_bits[S, I](S s, I input, int in_length, int n):
	int v = 0
	for i in range(n): v = v | (inflate_bit(s, input, in_length) << i)
	return v


# Builds table `which` of t from the n code lengths at t.lengths[from].
# Returns 0 for a complete code, a negative value if the lengths are
# over-subscribed, or a positive value if the code is incomplete
# (inflate_build decides which incomplete codes are legal).
int inflate_construct[H](H t, int which, int from, int n):
	int counts = which * 16
	int symbols = which * 288
	int len = 0
	while (len <= 15):
		t.count[counts + len] = 0
		len = len + 1
	int symbol = 0
	while (symbol < n):
		int used = t.lengths[from + symbol]
		t.count[counts + used] = t.count[counts + used] + 1
		symbol = symbol + 1
	if (t.count[counts] == n): return 0

	int left = 1
	len = 1
	while (len <= 15):
		left = left * 2 - t.count[counts + len]
		if (left < 0): return left
		len = len + 1

	int[16] offs
	offs[1] = 0
	len = 1
	while (len < 15):
		offs[len + 1] = offs[len] + t.count[counts + len]
		len = len + 1
	symbol = 0
	while (symbol < n):
		int used = t.lengths[from + symbol]
		if (used != 0):
			t.symbol[symbols + offs[used]] = symbol
			offs[used] = offs[used] + 1
		symbol = symbol + 1
	return left


# Builds a block's table and validates it. One incomplete code is legal:
# at most one used symbol, of length 1 (n == count[0] + count[1]), which
# is what an encoder sends for the distance table of a block with no
# back-reference. Sets s.status and returns 0 for any other incomplete
# or over-subscribed code.
int inflate_build[S, H](S s, H t, int which, int from, int n):
	if (s.status != 0): return 0
	int left = inflate_construct(t, which, from, n)
	if (left != 0):
		int single_short_code = n == (t.count[which * 16] + t.count[which * 16 + 1])
		if ((left < 0) || (single_short_code == 0)):
			s.status = inflate_bad_huffman_error()
			return 0
	return 1


# Decodes one code of table `which`: accumulates one bit at a time
# (Huffman codes are packed MSB first) and compares against the window
# of codes of each length. Returns -1 with s.status left at 0 when the
# bits match no code of any length; a truncated input sets s.status.
int inflate_decode[S, H, I](S s, H t, int which, I input, int in_length):
	int counts = which * 16
	int symbols = which * 288
	int code = 0
	int first = 0
	int index = 0
	int len = 1
	while (len <= 15):
		code = code | inflate_bit(s, input, in_length)
		if (s.status != 0): return 0 - 1
		int count = t.count[counts + len]
		if ((code - first) < count): return t.symbol[symbols + index + (code - first)]
		index = index + count
		first = first + count
		first = first << 1
		code = code << 1
		len = len + 1
	return 0 - 1


# Decodes one symbol and folds both failures (truncated input, bits that
# match no code) into s.status.
int inflate_symbol[S, H, I](S s, H t, int which, I input, int in_length):
	int sym = inflate_decode(s, t, which, input, in_length)
	if (s.status != 0): return 0 - 1
	if (sym < 0):
		s.status = inflate_bad_huffman_error()
		return 0 - 1
	return sym


# The literal/length code of a BTYPE=01 block (RFC 1951 3.2.6), decoded
# without a table. Its canonical codes are four runs: the 7-bit codes
# 0-23 are symbols 256-279, the 8-bit codes 48-191 are 0-143 and 192-199
# are 280-287, and the 9-bit codes 400-511 are 144-255. Every bit
# pattern is a code, so this fails only on truncated input.
int inflate_fixed_literal[S, I](S s, I input, int in_length):
	int code = 0
	for i in range(7): code = (code << 1) | inflate_bit(s, input, in_length)
	if (s.status != 0): return 0 - 1
	if (code < 24): return code + 256
	code = (code << 1) | inflate_bit(s, input, in_length)
	if (s.status != 0): return 0 - 1
	if (code < 192): return code - 48
	if (code < 200): return code + 88
	code = (code << 1) | inflate_bit(s, input, in_length)
	if (s.status != 0): return 0 - 1
	return code - 256


# The fixed distance code: all 32 symbols have 5-bit codes, so the code
# is the symbol.
int inflate_fixed_distance[S, I](S s, I input, int in_length):
	int code = 0
	for i in range(5): code = (code << 1) | inflate_bit(s, input, in_length)
	if (s.status != 0): return 0 - 1
	return code


# RFC 1951 3.2.5's tables as arithmetic, because checked code has no
# constant tables. Length symbols 257-285 are idx 0-28: lengths 3-10
# have no extra bits, then four symbols share each extra-bit count, and
# 285 is 258 exactly.
int inflate_length_extra(int idx):
	if ((idx < 8) || (idx == 28)): return 0
	return (idx - 4) >> 2


int inflate_length_base(int idx):
	if (idx < 8): return idx + 3
	if (idx == 28): return 258
	return ((4 + (idx & 3)) << ((idx - 4) >> 2)) + 3


# Distance symbols 0-29: 1-4 have no extra bits, then two symbols share
# each extra-bit count.
int inflate_dist_extra(int dsym):
	if (dsym < 4): return 0
	return (dsym - 2) >> 1


int inflate_dist_base(int dsym):
	if (dsym < 4): return dsym + 1
	return ((2 + (dsym & 1)) << ((dsym - 2) >> 1)) + 1


# The order a dynamic block sends the code-length alphabet's lengths in
# (RFC 1951 3.2.7): 16, 17, 18, 0, then 8, 7, 9, 6, 10, 5, ... 1, 15.
int inflate_code_order(int i):
	if (i < 3): return 16 + i
	if (i == 3): return 0
	int k = i - 4
	if ((k & 1) == 0): return 8 + (k >> 1)
	return 7 - (k >> 1)


# Writes the literal or the back-reference that was waiting for room.
# Returns 1 when the output filled up again first.
int inflate_flush[S, O](S s, O out, int capacity):
	if (s.held >= 0):
		if (s.length >= capacity): return 1
		out[s.length] = cast(byte, s.held)
		s.length = s.length + 1
		s.held = 0 - 1
	int left = s.copy_left
	if (left == 0): return 0
	# The source can overlap the destination (distance 1 repeats the
	# last byte), so this copies forward one byte at a time.
	int at = s.length
	int distance = s.copy_distance
	int end = at + left
	if (end > capacity): end = capacity
	left = left - (end - at)
	while (at < end):
		out[at] = out[at - distance]
		at = at + 1
	s.length = at
	s.copy_left = left
	return left > 0


# The literal/length and distance symbol loop of a fixed or dynamic
# block. Returns 1 when the output is full, 0 when the block ended or
# s.status was set.
int inflate_huffman[S, H, I, O](S s, H t, I input, int in_length, O out, int capacity):
	if (inflate_flush(s, out, capacity)): return 1
	while (s.status == 0):
		int sym = 0
		if (s.fixed != 0): sym = inflate_fixed_literal(s, input, in_length)
		else: sym = inflate_symbol(s, t, 0, input, in_length)
		if (s.status != 0): return 0
		if (sym < 256):
			if ((s.max_output >= 0) && (s.length - s.base >= s.max_output)):
				s.status = inflate_too_large_error()
				return 0
			if (s.length >= capacity):
				s.held = sym
				return 1
			out[s.length] = cast(byte, sym)
			s.length = s.length + 1
		else if (sym == 256):
			s.phase = 0
			return 0
		else if (sym <= 285):
			int idx = sym - 257
			int extra = inflate_length_extra(idx)
			int length = inflate_length_base(idx)
			if (extra > 0): length = length + inflate_bits(s, input, in_length, extra)
			if (s.status != 0): return 0
			int dsym = 0
			if (s.fixed != 0): dsym = inflate_fixed_distance(s, input, in_length)
			else: dsym = inflate_symbol(s, t, 1, input, in_length)
			if (s.status != 0): return 0
			# Distance symbols 30 and 31 have fixed-table codes but no
			# meaning (RFC 1951 3.2.5).
			if (dsym > 29):
				s.status = inflate_bad_huffman_error()
				return 0
			extra = inflate_dist_extra(dsym)
			int distance = inflate_dist_base(dsym)
			if (extra > 0): distance = distance + inflate_bits(s, input, in_length, extra)
			if (s.status != 0): return 0
			if ((distance <= 0) || (distance > s.length)):
				s.status = inflate_bad_distance_error()
				return 0
			if ((s.max_output >= 0) && (s.length - s.base + length > s.max_output)):
				s.status = inflate_too_large_error()
				return 0
			s.copy_left = length
			s.copy_distance = distance
			if (inflate_flush(s, out, capacity)): return 1
		else:
			# Symbols 286 and 287 have fixed-table codes but no valid
			# stream uses them (RFC 1951 3.2.6).
			s.status = inflate_bad_huffman_error()
			return 0
	return 0


# Reads a stored block's LEN and NLEN and leaves the block's bytes to
# inflate_stored.
void inflate_stored_header[S, I](S s, I input, int in_length):
	if (s.bit_pos != 0):
		s.bit_pos = 0
		s.byte_pos = s.byte_pos + 1
	if (s.byte_pos + 4 > in_length):
		s.status = inflate_truncated_error()
		return
	int len = (input[s.byte_pos] & 255) | ((input[s.byte_pos + 1] & 255) << 8)
	int nlen = (input[s.byte_pos + 2] & 255) | ((input[s.byte_pos + 3] & 255) << 8)
	s.byte_pos = s.byte_pos + 4
	if ((len ^ 65535) != nlen):
		s.status = inflate_bad_stored_len_error()
		return
	if (s.byte_pos + len > in_length):
		s.status = inflate_truncated_error()
		return
	if ((s.max_output >= 0) && (s.length - s.base + len > s.max_output)):
		s.status = inflate_too_large_error()
		return
	s.stored_left = len
	s.phase = 1


# Copies the stored block's bytes. Returns 1 when the output is full.
int inflate_stored[S, I, O](S s, I input, O out, int capacity):
	int at = s.length
	int left = s.stored_left
	int end = at + left
	if (end > capacity): end = capacity
	int count = end - at
	# Input index minus output index, the same for every byte copied.
	int ahead = s.byte_pos - at
	while (at < end):
		out[at] = input[at + ahead]
		at = at + 1
	s.length = at
	s.byte_pos = s.byte_pos + count
	s.stored_left = left - count
	if (left > count): return 1
	s.phase = 0
	return 0


# Reads a dynamic block's header: HLIT, HDIST, HCLEN, the code-length
# alphabet's own lengths, then the literal/length and distance code
# lengths that alphabet encodes (symbols 16, 17 and 18 repeat the
# previous length or zero, RFC 1951 3.2.7), and builds both tables.
void inflate_dynamic_header[S, H, I](S s, H t, I input, int in_length):
	int hlit = inflate_bits(s, input, in_length, 5) + 257
	int hdist = inflate_bits(s, input, in_length, 5) + 1
	int hclen = inflate_bits(s, input, in_length, 4) + 4
	if (s.status != 0): return

	int i = 0
	while (i < 19):
		t.lengths[i] = 0
		i = i + 1
	i = 0
	while (i < hclen):
		t.lengths[inflate_code_order(i)] = inflate_bits(s, input, in_length, 3)
		i = i + 1
	if (s.status != 0): return
	# The code-length alphabet's code borrows table 1 until the distance
	# code is built there.
	if (inflate_build(s, t, 1, 0, 19) == 0): return

	int total = hlit + hdist
	i = 0
	int prev = 0
	while (i < total):
		int sym = inflate_symbol(s, t, 1, input, in_length)
		if (s.status != 0): return
		if (sym < 16):
			t.lengths[i] = sym
			prev = sym
			i = i + 1
		else:
			int rep = 0
			if (sym == 16):
				if (i == 0):
					s.status = inflate_bad_huffman_error()
					return
				rep = inflate_bits(s, input, in_length, 2) + 3
			else if (sym == 17):
				rep = inflate_bits(s, input, in_length, 3) + 3
				prev = 0
			else:
				rep = inflate_bits(s, input, in_length, 7) + 11
				prev = 0
			if (s.status != 0): return
			if (i + rep > total):
				s.status = inflate_bad_huffman_error()
				return
			for k in range(rep):
				t.lengths[i] = prev
				i = i + 1

	if (inflate_build(s, t, 0, 0, hlit) == 0): return
	if (inflate_build(s, t, 1, hlit, hdist) == 0): return
	s.fixed = 0
	s.phase = 2


# Decodes from the saved position until the stream ends, an error is
# found, the output buffer is full, or a dynamic block needs tables the
# caller did not pass.
#
# Returns 0 when it is finished: s.status is 0 for a complete stream,
# with s.length bytes in out, or the error. Returns 1 when it stopped
# for room: the caller offers a larger capacity (the bytes written so
# far still at the front of out) and calls again with the same input.
# Returns 2 only if s.tables is 0: the caller sets it and calls again
# with t valid. A caller that began with tables set never sees 2; one
# that did not may pass any t until then, because a stream without a
# dynamic block never reads it.
int inflate_step[S, H, I, O](S s, H t, I input, int in_length, O out, int capacity):
	while (s.status == 0):
		if (s.phase == 0):
			if (s.final != 0):
				s.phase = 3
				return 0
			if ((s.sync != 0) && (s.bit_pos == 0) && (s.byte_pos >= in_length)):
				s.phase = 3
				return 0
			int final = inflate_bits(s, input, in_length, 1)
			int btype = inflate_bits(s, input, in_length, 2)
			s.final = final
			if (s.status != 0): return 0
			if (btype == 0): inflate_stored_header(s, input, in_length)
			else if (btype == 1):
				s.fixed = 1
				s.phase = 2
			else if (btype == 2): s.phase = 4
			else: s.status = inflate_bad_btype_error()
		else if (s.phase == 1):
			if (inflate_stored(s, input, out, capacity)): return 1
		else if (s.phase == 2):
			if (inflate_huffman(s, t, input, in_length, out, capacity)): return 1
		else if (s.phase == 4):
			if (s.tables == 0): return 2
			inflate_dynamic_header(s, t, input, in_length)
		else: return 0
	return 0
