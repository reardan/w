# A checked DEFLATE filter: standard input is one raw DEFLATE stream,
# standard output the bytes it decodes to, and the exit status 0 or the
# inflate_*_error() that stopped it (7: standard output failed).
# Compiled under --safe by tests/safe_inflate_runtime_test.w and run by
# tests/safe_inflate_diff_test.w; it contains no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# `safe_inflate_diff_test inflate` is the same filter over the unchecked
# libs/extras/compress/inflate.w; the two are how the run-time cost of
# the checked build is measured.
import lib.safe_buffer
import lib.safe_foreign
import libs.extras.compress.inflate_checked


int main():
	own WByteString* input = byte_string_new()
	byte[65536] chunk
	int count = foreign_read(0, chunk)
	while (count > 0):
		ref byte[] read = chunk
		byte_string_append(input, read[0:count])
		count = foreign_read(0, chunk)
	own inflated* result = inflate_bytes(byte_string_view(input), 0 - 1)
	if (result.error != 0): return result.error
	ref WByteString* bytes = result.bytes
	ref byte[] whole = byte_string_view(bytes)
	int total = 0
	while (total < whole.length):
		ref byte[] rest = whole[total:]
		int written = foreign_write(1, rest)
		if (written <= 0): return 7
		total = total + written
	return 0
