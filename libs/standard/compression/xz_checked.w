# .xz and .lzma decoding for programs compiled under --safe: the
# checked counterpart of libs/standard/compression/xz.w's
# xz_decompress, lzma_alone_decompress and lzma_decompress, with no
# unsafe: block (docs/projects/safe_mode_adoption.md).
#
# The decoder is the one xz.w runs (xz_scan.w), instantiated here with
# checked slices: every read of the input, every read and write of the
# LZMA probabilities and of the checksum tables, every byte a match
# copies from the dictionary and every output byte is bounds checked.
#
# Error contract: a malformed, truncated, unsupported or oversized
# input is reported as one of the xz_*_error() codes of xz_scan.w, the
# same code xz.w reports for the same bytes (its XZ_ERR_* values;
# tests/safe_xz_diff_test.w compares the two), with no bytes. No input
# makes the decoder trap.
import lib.safe_vector
import lib.safe_buffer
import libs.standard.compression.xz_scan


# What a decode produced.
struct xz_decoded:
	# 0, or the xz_*_error() that failed the input.
	int error
	# The decompressed bytes. Empty on error.
	own WByteString* bytes


own xz_decoded* xz_failed(int error):
	return new xz_decoded(error, byte_string_new())


void xz_state_begin(refmut xz_state* s, int in_len, int max_output, int mode):
	xz_begin(s, in_len, max_output, mode)


# Decodes data in the given format (xz_mode_xz(), xz_mode_alone() or
# xz_mode_auto()). The output is the LZMA dictionary too, so it is
# decoded into a buffer that stays readable and writable while it
# grows, and copied to the result at the end.
own xz_decoded* xz_decode(ref byte[] data, int max_output, int mode):
	own xz_state* state = new xz_state
	refmut xz_state* s = state
	xz_state_begin(s, data.length, max_output, mode)
	int[15040] tables
	refmut int[] work = tables
	own WBuffer[byte]* out = buffer_new[byte]()
	own WBuffer[int]* records = buffer_new[int]()
	while (1):
		int out_cap = buffer_length[byte](out)
		int records_cap = buffer_length[int](records)
		int asked = xz_step(s, data, work, buffer_view_mut[byte](out), out_cap, buffer_view_mut[int](records), records_cap)
		if (asked == 1):
			int need = s.out_len + s.room_needed
			while (out_cap < need):
				buffer_push[byte](out, cast(byte, 0))
				out_cap = out_cap + 1
		else if (asked == 2):
			buffer_push[int](records, 0)
			buffer_push[int](records, 0)
		else: break
	if (s.error != 0): return xz_failed(s.error)
	own WByteString* bytes = byte_string_new()
	ref byte[] produced = buffer_view[byte](out)
	byte_string_append(bytes, produced[0:s.out_len])
	return new xz_decoded(0, bytes)


# Decodes every concatenated .xz stream in data, as Python's
# lzma.decompress(data, format=FORMAT_XZ) does, except that stream
# padding is honored (see xz.w). max_output <= 0 means unbounded;
# otherwise more output than that is xz_too_large_error().
own xz_decoded* xz_decompress_bytes(ref byte[] data, int max_output):
	return xz_decode(data, max_output, xz_mode_xz())


# Decodes legacy .lzma streams (format=FORMAT_ALONE).
own xz_decoded* lzma_alone_decompress_bytes(ref byte[] data, int max_output):
	return xz_decode(data, max_output, xz_mode_alone())


# Decodes with per-stream format detection (format=FORMAT_AUTO): .xz
# when a stream starts with 0xFD, else a strictly validated .lzma
# header.
own xz_decoded* lzma_decompress_bytes(ref byte[] data, int max_output):
	return xz_decode(data, max_output, xz_mode_auto())
