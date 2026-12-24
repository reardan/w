# The Adler-32 loop of libs/extras/compress/adler32.w, written once for
# unchecked and checked callers (docs/projects/safe_mode_adoption.md,
# "One source, two instantiations"): the bytes are a type parameter and
# are only indexed, so adler32.w passes a `char*` and checked callers a
# `ref byte[]`.


# Continues the checksum `adler` (1 starts one, as in zlib's adler32())
# over data[start .. start + length). A negative length is treated as
# zero.
int adler32_run[T](int adler, T data, int start, int length):
	int s1 = adler & 65535
	int s2 = (adler >> 16) & 65535
	int at = start
	int end = start + length
	while (at < end):
		s1 = (s1 + (data[at] & 255)) % 65521
		s2 = (s2 + s1) % 65521
		at = at + 1
	return (s2 << 16) | s1
