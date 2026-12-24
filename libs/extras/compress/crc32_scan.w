# The CRC-32 loop of libs/extras/compress/crc32.w, written once for
# unchecked and checked callers (docs/projects/safe_mode_adoption.md,
# "One source, two instantiations"). The table and the bytes are type
# parameters and are only indexed: crc32.w passes its cached `int*`
# table and a `char*`, checked callers a `ref int[]` view of a table
# they own and a `ref byte[]`. See crc32.w for the algorithm notes.


# 32 one bits, built without a bit-31 literal.
int crc32_scan_mask():
	int h = 1 << 16
	return h * h - 1


# The reflected polynomial 0xEDB88320, from two 16-bit halves.
int crc32_scan_poly():
	int high = 0xedb8
	int low = 0x8320
	return ((high << 16) | low) & crc32_scan_mask()


# Fills table[0 .. 256) with the byte-at-a-time lookup table.
void crc32_fill[C](C table):
	int poly = crc32_scan_poly()
	int mask = crc32_scan_mask()
	for n in range(256):
		int word = n
		for k in range(8):
			# A logical shift: the mask drops the sign bit a 32-bit
			# word would smear.
			if ((word & 1) != 0): word = ((word >> 1) & 0x7fffffff) ^ poly
			else: word = (word >> 1) & 0x7fffffff
		table[n] = word & mask


# Continues the checksum `crc` (0 starts one) over data[start ..
# start + length). A negative length is treated as zero.
int crc32_run[C, T](C table, int crc, T data, int start, int length):
	int mask = crc32_scan_mask()
	int c = crc ^ mask
	int at = start
	int end = start + length
	while (at < end):
		c = ((c >> 8) & 0xffffff) ^ table[(c ^ (data[at] & 255)) & 255]
		at = at + 1
	return c ^ mask
