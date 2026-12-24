# A checked bzip2 decompressor: standard input is bzip2 data (any
# number of concatenated streams), standard output the decompressed
# bytes. The exit status is 0, or the bzip2_*_error() that failed the
# input less 300 (1 bad magic, 2 truncated, 3 bad data, 4 block CRC,
# 5 stream CRC, 6 randomised block, 7 too large), or 9 when standard
# output failed. Compiled under --safe by
# tests/safe_bzip2_runtime_test.w and run by
# tests/safe_bzip2_diff_test.w; it contains no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# `safe_bzip2_diff_test decode` is the same filter over the unchecked
# libs/standard/compression/bzip2.w; the two are how the run-time cost
# of the checked build is measured.
import lib.safe_buffer
import lib.safe_foreign
import libs.standard.compression.bzip2_checked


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
	own bzip2_decoded* decoded = bzip2_decompress_bytes(byte_string_view(input), 0)
	if (decoded.error != 0): return decoded.error - 300
	ref WByteString* bytes = decoded.bytes
	return write_all(byte_string_view(bytes))
