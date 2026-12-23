/*
libs/standard/compression/xz.w: a one-shot decoder for the .xz container
with the LZMA2 filter (plus the Delta filter), and for the legacy raw
`.lzma` (LZMA_alone) format, which shares the LZMA core -- Python's
lzma.decompress for those formats (stdlib parity P3.3b; decode only).

	int n = 0
	int err = 0
	char* out = lzma_decompress(data, len, 0, &n, &err)   # FORMAT_AUTO
	if (out == 0): println(xz_error_string(err))
	...
	free(out)

All three entry points take (data, len, max_output, &out_len, &out_error)
and return a malloc'd buffer of out_len bytes (with a NUL one byte past
the end, so an empty result is still a non-zero pointer), or 0 with
*out_len = 0 and *out_error set to an XZ_ERR_* code. max_output <= 0
means unbounded; otherwise decoding fails closed with XZ_ERR_TOO_LARGE
once the output would exceed it (a decompression-bomb guard). Corrupt
or truncated input never reads outside `data` and never crashes.

  xz_decompress          .xz only            (Python FORMAT_XZ)
  lzma_alone_decompress  .lzma only          (Python FORMAT_ALONE)
  lzma_decompress        detect per stream   (Python FORMAT_AUTO, the
                                              lzma.decompress default)

.xz container (tukaani xz-file-format 1.2.1): stream header/footer with
their CRC32s, block headers (CRC32, optional compressed/uncompressed
sizes, filter chain), block padding, the index (records checked against
the blocks actually decoded, CRC32), the footer's backward size, and
any number of concatenated streams separated by stream padding (zero
bytes in multiples of four). Integrity checks: None, CRC32 and CRC64
are verified, SHA-256 is verified through libs/standard/crypto/sha2.w;
the other check ids the format reserves are skipped unverified with
their declared sizes, as liblzma does without LZMA_TELL_UNSUPPORTED_CHECK.
Filters: LZMA2 (last, required) and Delta before it; BCJ and every other
filter id fail with XZ_ERR_OPTIONS.

Python parity notes. Like Python's lzma.decompress, after the first
stream has decoded, trailing bytes that are not a further valid stream
are ignored (the second stream's output is dropped), except that a
further stream that is merely truncated fails. Two documented
deviations: stream padding between/after .xz streams is honored per the
xz spec (`xz -d` behavior), where CPython stops at the first padding
byte; and an LZMA_alone header with a known uncompressed size stops at
that size without looking for an end marker.

32/64-bit portability: the range coder's range/code, the CRC64 halves
and every other 32-bit quantity live in uint32 locals (an unsigned word
on x86, a zero-extended register on x64/arm64), so comparisons and
shifts are unsigned on every target and no literal with bit 31 set
appears. Sizes in the format are 63-bit VLIs; values that do not fit in
31 bits are rejected as corrupt (no such block can be held in memory on
the 32-bit target anyway).

The CRC tables and SHA-256's constants are built per call, in the
decoder's workspace, and freed with it (no lazy process-lifetime
global), so W_TEST_LEAKS stays meaningful for callers.

The decoder itself is xz_scan.w, the source xz_checked.w compiles under
--safe (docs/projects/safe_mode_adoption.md); this file is the
raw-pointer API and the buffers around it.
*/
import lib.memory
import libs.standard.compression.xz_scan


const int XZ_OK = 0
const int XZ_ERR_FORMAT = 1
const int XZ_ERR_OPTIONS = 2
const int XZ_ERR_DATA = 3
const int XZ_ERR_CHECK = 4
const int XZ_ERR_TRUNCATED = 5
const int XZ_ERR_TOO_LARGE = 6


char* xz_error_string(int code):
	if (code == XZ_OK): return c"xz: ok"
	if (code == XZ_ERR_FORMAT): return c"xz: input format not recognized"
	if (code == XZ_ERR_OPTIONS): return c"xz: unsupported options (filter, flags or properties)"
	if (code == XZ_ERR_DATA): return c"xz: corrupt input data"
	if (code == XZ_ERR_CHECK): return c"xz: integrity check mismatch"
	if (code == XZ_ERR_TRUNCATED):
		return c"xz: compressed data ended before the end-of-stream marker was reached"
	if (code == XZ_ERR_TOO_LARGE): return c"xz: output exceeded the caller's max_output cap"
	return c"xz: unknown error"


# Runs the decoder (xz_scan.w) over data in the given format
# (xz_mode_*), growing the output and the index records as it asks.
char* xz_run(char* data, int len, int max_output, int mode, int* out_len, int* out_error):
	*out_len = 0
	*out_error = XZ_OK
	xz_state* s = new xz_state
	xz_begin(s, len, max_output, mode)
	# The output always has room for one byte more than the decoder is
	# told about: the trailing NUL.
	int out_cap = 64
	char* out = cast(char*, malloc(out_cap))
	int* work = cast(int*, malloc(xz_work_size() * __word_size__))
	int* records = 0
	int records_cap = 0
	while (1):
		int asked = xz_step(s, data, work, out, out_cap - 1, records, records_cap)
		if (asked == 1):
			int need = s.out_len + s.room_needed + 1
			int cap = out_cap * 2
			if (cap < need): cap = need
			out = realloc(out, out_cap, cap)
			out_cap = cap
		else if (asked == 2):
			int cap = records_cap * 2
			if (cap < 16): cap = 16
			int* grown = cast(int*, malloc(cap * __word_size__))
			for i in range(s.record_count * 2): grown[i] = records[i]
			if (records != 0): free(records)
			records = grown
			records_cap = cap
		else: break
	int error = s.error
	int produced = s.out_len
	free(s)
	free(work)
	if (records != 0): free(records)
	if (error != 0):
		*out_error = error
		free(out)
		return 0
	out[produced] = 0
	*out_len = produced
	return out


# One-shot .xz decode (Python lzma.decompress(data, format=FORMAT_XZ)).
char* xz_decompress(char* data, int len, int max_output, int* out_len, int* out_error):
	return xz_run(data, len, max_output, xz_mode_xz(), out_len, out_error)


# One-shot legacy .lzma decode (format=FORMAT_ALONE).
char* lzma_alone_decompress(char* data, int len, int max_output, int* out_len, int* out_error):
	return xz_run(data, len, max_output, xz_mode_alone(), out_len, out_error)


# One-shot decode with per-stream format detection (format=FORMAT_AUTO,
# lzma.decompress's default): .xz when a stream starts with 0xFD, else
# a strictly validated .lzma header.
char* lzma_decompress(char* data, int len, int max_output, int* out_len, int* out_error):
	return xz_run(data, len, max_output, xz_mode_auto(), out_len, out_error)
