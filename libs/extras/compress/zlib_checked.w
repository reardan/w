# zlib (RFC 1950) decoding for programs compiled under --safe: the
# checked counterpart of libs/extras/compress/zlib.w's
# zlib_decompress_ex, with no unsafe: block
# (docs/projects/safe_mode_adoption.md). The header and checksum checks
# are the ones zlib.w runs (zlib_scan.w, adler32_scan.w), the payload
# goes through inflate_checked.w.
import lib.safe_buffer
import libs.extras.compress.inflate_checked
import libs.extras.compress.zlib_scan
import libs.extras.compress.adler32_scan


# Decodes the zlib stream at the start of data. The result is
# inflate_checked.w's: error is 0, a zlib_*_error() or an
# inflate_*_error(); consumed is the whole stream, header and checksum
# included, and 0 on failure (bytes after the stream are the caller's).
# max_output caps the decoded size; negative means unbounded.
own inflated* zlib_inflate_bytes(ref byte[] data, int max_output):
	int header = zlib_header_error(data, data.length)
	if (header != 0): return new inflated(header, 0, byte_string_new())
	ref byte[] payload = data[2:]
	own inflated* result = inflate_bytes(payload, max_output)
	if (result.error != 0):
		result.consumed = 0
		return result
	int trailer = 2 + result.consumed
	int error = 0
	if (data.length < trailer + 4): error = zlib_bad_header_error()
	else:
		ref WByteString* bytes = result.bytes
		ref byte[] plain = byte_string_view(bytes)
		if (adler32_run(1, plain, 0, plain.length) != zlib_be32(data, trailer)): error = zlib_bad_checksum_error()
	if (error != 0):
		refmut WByteString* dropped = result.bytes
		byte_string_clear(dropped)
		result.error = error
		result.consumed = 0
		return result
	result.consumed = trailer + 4
	return result
