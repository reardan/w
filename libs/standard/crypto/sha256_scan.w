# SHA-256 (FIPS 180-4), written once for unchecked and checked callers
# (docs/projects/safe_mode_adoption.md, "One source, two
# instantiations"). lib/sha256.w is the raw-pointer implementation the
# compiler itself uses; this one names no pointer type, global, constant
# table or string literal, so it compiles under --safe with no unsafe:
# block, and it keeps everything it needs in 136 entries of a sequence
# of ints the caller owns, starting at `base`:
#
#   base + 0   .. base + 64    the round constants (sha256_scan_fill)
#   base + 64  .. base + 128   the message schedule of the current block
#   base + 128 .. base + 136   the hash words; the digest when done
#
# The sequence and the message are type parameters and are only
# indexed: a caller passes `int*` and `char*`, or checked slices, where
# every index is bounds checked. 32-bit words are computed in uint32
# locals (every store truncates, every right shift is logical on every
# target) and stored as ints, of which only the low 32 bits are
# observed.


# The entries a caller's sequence must have from `base` on.
int sha256_scan_size():
	return 136


# A 32-bit word from its two halves: no literal with bit 31 set appears
# in this file (such a literal sign-extends into the word-sized int).
int sha256_scan_word(int high, int low):
	uint32 word = (high << 16) | low
	return word


# Round constant i: the first 32 bits of the fractional part of the
# cube root of the i-th prime.
int sha256_scan_k(int i):
	if (i == 0): return sha256_scan_word(0x428a, 0x2f98)
	if (i == 1): return sha256_scan_word(0x7137, 0x4491)
	if (i == 2): return sha256_scan_word(0xb5c0, 0xfbcf)
	if (i == 3): return sha256_scan_word(0xe9b5, 0xdba5)
	if (i == 4): return sha256_scan_word(0x3956, 0xc25b)
	if (i == 5): return sha256_scan_word(0x59f1, 0x11f1)
	if (i == 6): return sha256_scan_word(0x923f, 0x82a4)
	if (i == 7): return sha256_scan_word(0xab1c, 0x5ed5)
	if (i == 8): return sha256_scan_word(0xd807, 0xaa98)
	if (i == 9): return sha256_scan_word(0x1283, 0x5b01)
	if (i == 10): return sha256_scan_word(0x2431, 0x85be)
	if (i == 11): return sha256_scan_word(0x550c, 0x7dc3)
	if (i == 12): return sha256_scan_word(0x72be, 0x5d74)
	if (i == 13): return sha256_scan_word(0x80de, 0xb1fe)
	if (i == 14): return sha256_scan_word(0x9bdc, 0x06a7)
	if (i == 15): return sha256_scan_word(0xc19b, 0xf174)
	if (i == 16): return sha256_scan_word(0xe49b, 0x69c1)
	if (i == 17): return sha256_scan_word(0xefbe, 0x4786)
	if (i == 18): return sha256_scan_word(0x0fc1, 0x9dc6)
	if (i == 19): return sha256_scan_word(0x240c, 0xa1cc)
	if (i == 20): return sha256_scan_word(0x2de9, 0x2c6f)
	if (i == 21): return sha256_scan_word(0x4a74, 0x84aa)
	if (i == 22): return sha256_scan_word(0x5cb0, 0xa9dc)
	if (i == 23): return sha256_scan_word(0x76f9, 0x88da)
	if (i == 24): return sha256_scan_word(0x983e, 0x5152)
	if (i == 25): return sha256_scan_word(0xa831, 0xc66d)
	if (i == 26): return sha256_scan_word(0xb003, 0x27c8)
	if (i == 27): return sha256_scan_word(0xbf59, 0x7fc7)
	if (i == 28): return sha256_scan_word(0xc6e0, 0x0bf3)
	if (i == 29): return sha256_scan_word(0xd5a7, 0x9147)
	if (i == 30): return sha256_scan_word(0x06ca, 0x6351)
	if (i == 31): return sha256_scan_word(0x1429, 0x2967)
	if (i == 32): return sha256_scan_word(0x27b7, 0x0a85)
	if (i == 33): return sha256_scan_word(0x2e1b, 0x2138)
	if (i == 34): return sha256_scan_word(0x4d2c, 0x6dfc)
	if (i == 35): return sha256_scan_word(0x5338, 0x0d13)
	if (i == 36): return sha256_scan_word(0x650a, 0x7354)
	if (i == 37): return sha256_scan_word(0x766a, 0x0abb)
	if (i == 38): return sha256_scan_word(0x81c2, 0xc92e)
	if (i == 39): return sha256_scan_word(0x9272, 0x2c85)
	if (i == 40): return sha256_scan_word(0xa2bf, 0xe8a1)
	if (i == 41): return sha256_scan_word(0xa81a, 0x664b)
	if (i == 42): return sha256_scan_word(0xc24b, 0x8b70)
	if (i == 43): return sha256_scan_word(0xc76c, 0x51a3)
	if (i == 44): return sha256_scan_word(0xd192, 0xe819)
	if (i == 45): return sha256_scan_word(0xd699, 0x0624)
	if (i == 46): return sha256_scan_word(0xf40e, 0x3585)
	if (i == 47): return sha256_scan_word(0x106a, 0xa070)
	if (i == 48): return sha256_scan_word(0x19a4, 0xc116)
	if (i == 49): return sha256_scan_word(0x1e37, 0x6c08)
	if (i == 50): return sha256_scan_word(0x2748, 0x774c)
	if (i == 51): return sha256_scan_word(0x34b0, 0xbcb5)
	if (i == 52): return sha256_scan_word(0x391c, 0x0cb3)
	if (i == 53): return sha256_scan_word(0x4ed8, 0xaa4a)
	if (i == 54): return sha256_scan_word(0x5b9c, 0xca4f)
	if (i == 55): return sha256_scan_word(0x682e, 0x6ff3)
	if (i == 56): return sha256_scan_word(0x748f, 0x82ee)
	if (i == 57): return sha256_scan_word(0x78a5, 0x636f)
	if (i == 58): return sha256_scan_word(0x84c8, 0x7814)
	if (i == 59): return sha256_scan_word(0x8cc7, 0x0208)
	if (i == 60): return sha256_scan_word(0x90be, 0xfffa)
	if (i == 61): return sha256_scan_word(0xa450, 0x6ceb)
	if (i == 62): return sha256_scan_word(0xbef9, 0xa3f7)
	if (i == 63): return sha256_scan_word(0xc671, 0x78f2)
	return 0


# Fills the round constants. Once per sequence; the hashes after it
# leave them alone.
void sha256_scan_fill[W](W w, int base):
	for i in range(64): w[base + i] = sha256_scan_k(i)


# Compresses the block whose sixteen words are in the schedule.
void sha256_scan_block[W](W w, int base):
	int i = base + 64 + 16
	int end = base + 128
	while (i < end):
		uint32 x = w[i - 15]
		uint32 s0 = ((x >> 7) | (x << 25)) ^ ((x >> 18) | (x << 14)) ^ (x >> 3)
		uint32 y = w[i - 2]
		uint32 s1 = ((y >> 17) | (y << 15)) ^ ((y >> 19) | (y << 13)) ^ (y >> 10)
		uint32 t = w[i - 16] + s0 + w[i - 7] + s1
		w[i] = t
		i = i + 1
	uint32 a = w[base + 128]
	uint32 b = w[base + 129]
	uint32 c = w[base + 130]
	uint32 d = w[base + 131]
	uint32 e = w[base + 132]
	uint32 f = w[base + 133]
	uint32 g = w[base + 134]
	uint32 h = w[base + 135]
	i = base
	end = base + 64
	while (i < end):
		uint32 big1 = ((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))
		uint32 choice = g ^ (e & (f ^ g))
		# The schedule is 64 entries after the constants.
		uint32 t1 = h + big1 + choice + w[i] + w[i + 64]
		uint32 big0 = ((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10))
		uint32 majority = (a & b) | (c & (a | b))
		uint32 t2 = big0 + majority
		h = g
		g = f
		f = e
		e = d + t1
		d = c
		c = b
		b = a
		a = t1 + t2
		i = i + 1
	uint32 sum = w[base + 128] + a
	w[base + 128] = sum
	sum = w[base + 129] + b
	w[base + 129] = sum
	sum = w[base + 130] + c
	w[base + 130] = sum
	sum = w[base + 131] + d
	w[base + 131] = sum
	sum = w[base + 132] + e
	w[base + 132] = sum
	sum = w[base + 133] + f
	w[base + 133] = sum
	sum = w[base + 134] + g
	w[base + 134] = sum
	sum = w[base + 135] + h
	w[base + 135] = sum


# Byte i of the padded message of `total` bytes: the `length` bytes of
# data from `start`, one 0x80, zeros, and the length in bits as eight
# big-endian bytes.
int sha256_scan_padded[D](D data, int start, int length, int total, int i):
	if (i < length): return data[start + i] & 255
	if (i == length): return 128
	# How far from the last byte, which is the low byte of the bit
	# count. The count is length * 8 and length is below 2^31, so its
	# bytes from the sixth on are zero.
	int from_end = total - 1 - i
	if (from_end >= 5): return 0
	if (from_end == 0): return (length << 3) & 255
	return (length >> (8 * from_end - 3)) & 255


# Hashes data[start .. start + length) and leaves the digest in the
# eight hash words, first word first. The round constants must have
# been filled. A negative length is treated as zero.
void sha256_scan_run[W, D](W w, int base, D data, int start, int length):
	if (length < 0): length = 0
	w[base + 128] = sha256_scan_word(0x6a09, 0xe667)
	w[base + 129] = sha256_scan_word(0xbb67, 0xae85)
	w[base + 130] = sha256_scan_word(0x3c6e, 0xf372)
	w[base + 131] = sha256_scan_word(0xa54f, 0xf53a)
	w[base + 132] = sha256_scan_word(0x510e, 0x527f)
	w[base + 133] = sha256_scan_word(0x9b05, 0x688c)
	w[base + 134] = sha256_scan_word(0x1f83, 0xd9ab)
	w[base + 135] = sha256_scan_word(0x5be0, 0xcd19)
	int m = base + 64
	int at = 0
	while (length - at >= 64):
		int p = start + at
		for i in range(16):
			w[m + i] = ((data[p] & 255) << 24) | ((data[p + 1] & 255) << 16) | ((data[p + 2] & 255) << 8) | (data[p + 3] & 255)
			p = p + 4
		sha256_scan_block(w, base)
		at = at + 64
	# The tail with its padding is one block, or two when the tail
	# leaves no room for the nine bytes that must follow it.
	int total = at + 64
	if (length - at >= 56): total = at + 128
	while (at < total):
		for i in range(16):
			int word = 0
			for j in range(4): word = (word << 8) | sha256_scan_padded(data, start, length, total, at + i * 4 + j)
			w[m + i] = word
		sha256_scan_block(w, base)
		at = at + 64


# Byte i (0 to 31) of the digest sha256_scan_run left.
int sha256_scan_digest_byte[W](W w, int base, int i):
	return (w[base + 128 + (i >> 2)] >> (24 - 8 * (i & 3))) & 255
