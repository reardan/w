# A checked .xz and .lzma decompressor: standard input is any number of
# concatenated .xz or .lzma streams (the format is detected per stream,
# as Python's lzma.decompress does), standard output the decompressed
# bytes. The exit status is 0, or the xz_*_error() that failed the
# input (1 format not recognized, 2 unsupported options, 3 corrupt
# data, 4 check mismatch, 5 truncated, 6 too large), or 9 when standard
# output failed. Compiled under --safe by tests/safe_xz_runtime_test.w
# and run by tests/safe_xz_diff_test.w; it contains no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# `safe_xz_diff_test decode` is the same filter over the unchecked
# libs/standard/compression/xz.w; the two are how the run-time cost of
# the checked build is measured.
import lib.safe_buffer
import lib.safe_foreign
import libs.standard.compression.xz_checked


# 0 when every byte was written.
int write_all(ref byte[] bytes):
	int total = 0
	while (total < bytes.length):
		ref byte[] rest = bytes[total:]
		int written = foreign_write(1, rest)
		if (written <= 0): return 9
		total = total + written
	return 0


int main():
	own WByteString* input = byte_string_new()
	byte[65536] chunk
	int count = foreign_read(0, chunk)
	while (count > 0):
		ref byte[] read = chunk
		byte_string_append(input, read[0:count])
		count = foreign_read(0, chunk)
	own xz_decoded* decoded = lzma_decompress_bytes(byte_string_view(input), 0)
	if (decoded.error != 0): return decoded.error
	ref WByteString* bytes = decoded.bytes
	return write_all(byte_string_view(bytes))
