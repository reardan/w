# The RFC 1950 container checks of libs/extras/compress/zlib.w's
# decoder, written once for unchecked and checked callers
# (docs/projects/safe_mode_adoption.md, "One source, two
# instantiations"): the bytes are a type parameter and are only
# indexed. zlib.w instantiates them with `char*`, zlib_checked.w with
# `ref byte[]`.


# zlib.w's ZLIB_ERR_* values.
int zlib_bad_header_error():
	return 101


int zlib_unsupported_method_error():
	return 102


int zlib_bad_checksum_error():
	return 103


# 0 when data starts with a header this decoder reads: CMF and FLG pass
# the mod-31 check, the method is deflate and no preset dictionary is
# set. Otherwise the error. A stream shorter than its header and
# checksum together (6 bytes) is a bad header.
int zlib_header_error[T](T data, int length):
	if (length < 6): return zlib_bad_header_error()
	int cmf = data[0] & 255
	int flg = data[1] & 255
	if (((cmf * 256 + flg) % 31) != 0): return zlib_bad_header_error()
	int cm = cmf & 15
	int fdict = (flg >> 5) & 1
	if ((cm != 8) || (fdict != 0)): return zlib_unsupported_method_error()
	return 0


# The big-endian 32-bit value at data[at]: the stored Adler-32.
int zlib_be32[T](T data, int at):
	return ((data[at] & 255) << 24) | ((data[at + 1] & 255) << 16) | ((data[at + 2] & 255) << 8) | (data[at + 3] & 255)
