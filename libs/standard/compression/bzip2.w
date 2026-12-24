/*
libs/standard/compression/bzip2.w: a bzip2 decoder (decode only; the
encoder is a follow-up), Python's bz2.decompress / BZ2Decompressor
subset. Chunk P3.3a of docs/projects/stdlib_python_parity.md.

Format (the bzip2 1.0.x stream layout; there is no RFC -- the reference
is libbzip2's decompress.c, which CPython's _bz2module.c wraps):

  stream  = "BZh" + '1'..'9' (block size in 100k units)
            block* + end-of-stream marker + padding to a byte
  block   = 48-bit magic 0x314159265359, 32-bit block CRC, 1 bit
            "randomised", 24-bit origPtr (BWT primary index), a 16+16x16
            bitmap of used byte values, 3-bit group count (2..6), 15-bit
            selector count, MTF-coded unary selectors, delta-coded code
            lengths per group, then Huffman-coded MTF/RUNA/RUNB symbols
            ending in EOB
  end     = 48-bit magic 0x177245385090, 32-bit combined stream CRC

Everything after the 4-byte stream header is a big-endian (MSB-first)
bit stream with no byte alignment between blocks. Decoding a block is:
Huffman -> zero-run (RUNA/RUNB bijective base 2) -> move-to-front ->
inverse BWT -> the initial run-length stage (four equal bytes followed by
a repeat count 0..255), checked against the block CRC; the stream CRC is
the rotate-left-1-then-xor fold of every block CRC.

The CRC is the MSB-first CRC-32 (polynomial 0x04C11DB7, init and final
xor all ones) -- not libs/extras/compress/crc32.w's reflected variant, so
the table lives here. Bit-31 hazards (CLAUDE.md): no literal has bit 31
set; the 32-bit mask is built at runtime, every 32-bit quantity is
masked after a left shift (x64 keeps the high bits otherwise) and every
right shift of a possibly-negative value goes through shr().

API:
  bzip2_decompress(data, length, max_output) -> wresult[bzip2_result*]*
      One shot, Python bz2.decompress semantics: decodes every
      concatenated stream; once at least one stream decoded, trailing
      bytes that are not a valid stream are ignored (as CPython does),
      but a trailing stream that is merely cut short is an error.
      max_output <= 0 means unbounded; otherwise exceeding it is
      BZIP2_ERR_TOO_LARGE (decompression-bomb guard).
  bzip2_decompressor_new(max_output) / _decompress(d, data, len) /
  _eof(d) / _unused_data(d, &len) / _needs_input(d) / _free(d)
      Incremental, one stream, like bz2.BZ2Decompressor: feed input in
      any chunking; each call returns the output of every block that
      became complete. Errors are sticky. Data after the end-of-stream
      marker is kept as unused data (a decompress call after eof is
      BZIP2_ERR_EOF, mirroring CPython's EOFError).

Resumability: the decoder is a small state machine whose units are the
stream header, one block header (bitmap, selectors, code tables), one
Huffman symbol, and the end-of-stream trailer. A unit that runs out of
input rewinds to its own start and waits for more, so a feed never
re-decodes more than one block header; the inverse BWT and output stage
run once the block's EOB symbol arrives.

Memory: the BWT array is one word per position, grown as the stream's
blocks need it up to the stream's declared block size (at most 900000
entries), kept for the decompressor's life and freed with it.
Randomised blocks (a mode no encoder
has produced since bzip2 0.9.5, rejected by Go's compress/bzip2 too)
are BZIP2_ERR_RANDOMIZED.

The decoder itself is bzip2_scan.w, the source bzip2_checked.w compiles
under --safe (docs/projects/safe_mode_adoption.md); this file is the
raw-pointer API and the buffers around it.
*/
import lib.memory
import lib.result
import libs.standard.compression.bzip2_scan


const int BZIP2_ERR_BAD_MAGIC = 301
const int BZIP2_ERR_TRUNCATED = 302
const int BZIP2_ERR_BAD_DATA = 303
const int BZIP2_ERR_BAD_BLOCK_CRC = 304
const int BZIP2_ERR_BAD_STREAM_CRC = 305
const int BZIP2_ERR_RANDOMIZED = 306
const int BZIP2_ERR_TOO_LARGE = 307
const int BZIP2_ERR_EOF = 308


char* bzip2_error_string(int code):
	if (code == 0): return c"bzip2: ok"
	if (code == BZIP2_ERR_BAD_MAGIC): return c"bzip2: invalid data stream (bad magic)"
	if (code == BZIP2_ERR_TRUNCATED):
		return c"bzip2: compressed data ended before the end-of-stream marker was reached"
	if (code == BZIP2_ERR_BAD_DATA): return c"bzip2: invalid data stream (malformed block)"
	if (code == BZIP2_ERR_BAD_BLOCK_CRC): return c"bzip2: block CRC mismatch"
	if (code == BZIP2_ERR_BAD_STREAM_CRC): return c"bzip2: stream CRC mismatch"
	if (code == BZIP2_ERR_RANDOMIZED): return c"bzip2: randomised blocks are not supported"
	if (code == BZIP2_ERR_TOO_LARGE): return c"bzip2: output exceeded the caller's max_output cap"
	if (code == BZIP2_ERR_EOF): return c"bzip2: end of stream already reached"
	return c"bzip2: unknown error"


struct bzip2_result:
	char* data
	int length


void bzip2_result_free(bzip2_result* r):
	free(r.data)
	free(r)


struct bzip2_decompressor:
	# Buffered input not yet consumed; the read cursor is the state's.
	char* in_data
	int in_len
	int in_cap
	# Output gathered during one decompress call; the state counts the
	# bytes in it.
	char* out_data
	int out_cap
	# The decoder's tables and the BWT array (bzip2_scan.w's workspace),
	# one word per entry, grown as the stream's blocks need it.
	int* work
	int work_cap
	# The decoder (bzip2_scan.w).
	bzip2_state* s


bzip2_decompressor* bzip2_decompressor_new(int max_output):
	bzip2_decompressor* d = new bzip2_decompressor
	d.in_data = cast(char*, malloc(256))
	d.in_len = 0
	d.in_cap = 256
	d.out_data = 0
	d.out_cap = 0
	d.work = 0
	d.work_cap = 0
	d.s = new bzip2_state
	bzip2_begin(d.s, max_output)
	return d


void bzip2_decompressor_free(bzip2_decompressor* d):
	if (d == 0): return
	free(d.in_data)
	if (d.out_data != 0): free(d.out_data)
	if (d.work != 0): free(d.work)
	free(d.s)
	free(d)


int bzip2_decompressor_eof(bzip2_decompressor* d):
	return d.s.eof


# Python's needs_input: more input is required before more output can be
# produced (false once the stream ended or failed).
int bzip2_decompressor_needs_input(bzip2_decompressor* d):
	if (d.s.eof || (d.s.error != 0)): return 0
	return 1


# Bytes after the end-of-stream marker (a pointer into the decompressor's
# own buffer, valid until the next call on it); 0 bytes before eof.
char* bzip2_decompressor_unused_data(bzip2_decompressor* d, int* length):
	if (!d.s.eof):
		*length = 0
		return d.in_data
	*length = d.in_len - d.s.pos
	return &d.in_data[d.s.pos]


# Drops consumed input bytes so the buffer only holds the unread tail.
void bz_compact(bzip2_decompressor* d):
	int pos = d.s.pos
	if (pos == 0): return
	int rest = d.in_len - pos
	char* buf = d.in_data
	for i in range(rest): buf[i] = buf[pos + i]
	d.in_len = rest
	d.s.pos = 0


void bz_append_input(bzip2_decompressor* d, char* data, int length):
	if (length <= 0): return
	int need = d.in_len + length
	if (need > d.in_cap):
		int cap = d.in_cap * 2
		while (cap < need): cap = cap * 2
		d.in_data = realloc(d.in_data, d.in_cap, cap)
		d.in_cap = cap
	char* buf = d.in_data
	for i in range(length): buf[d.in_len + i] = data[i]
	d.in_len = need


# Runs the decoder as far as the buffered input allows, giving it the
# workspace when the stream header has said how large, and more room
# for output whenever it fills what it has.
void bz_run(bzip2_decompressor* d):
	bzip2_state* s = d.s
	while (1):
		int asked = bzip2_run(s, d.in_data, d.in_len, d.work, d.work_cap, d.out_data, d.out_cap)
		if (asked == 1):
			# One of three sizes: room for a block of 4096 bytes, of
			# 65536, or of the stream's block size. A short stream
			# then costs what it uses and not its declared block
			# size (7 MB at level 9), a long one copies its first
			# 65536 entries once, and the allocator sees the same
			# few sizes again and again.
			int cap = bzip2_work_size(4096)
			if (cap < s.work_needed): cap = bzip2_work_size(65536)
			if (cap < s.work_needed || cap > bzip2_work_size(s.block_max)): cap = bzip2_work_size(s.block_max)
			if (d.work == 0): d.work = cast(int*, malloc(cap * __word_size__))
			else: d.work = cast(int*, realloc(d.work, d.work_cap * __word_size__, cap * __word_size__))
			d.work_cap = cap
		else if (asked == 2):
			int cap = d.out_cap * 2
			if (cap < 4096): cap = 4096
			if (d.out_data == 0): d.out_data = cast(char*, malloc(cap))
			else: d.out_data = realloc(d.out_data, d.out_cap, cap)
			d.out_cap = cap
		else: return


# Feeds `length` more bytes and returns the output of every block that
# completed. The error code is sticky: once a call fails, every later
# call fails with the same code.
wresult[bzip2_result*]* bzip2_decompressor_decompress(bzip2_decompressor* d, char* data, int length):
	bzip2_state* s = d.s
	if (s.error != 0): return result_new_error[bzip2_result*](s.error)
	if (s.eof): return result_new_error[bzip2_result*](BZIP2_ERR_EOF)
	bz_compact(d)
	bz_append_input(d, data, length)
	d.out_data = 0
	d.out_cap = 0
	s.out_len = 0
	bz_run(d)
	if (s.error != 0):
		if (d.out_data != 0): free(d.out_data)
		d.out_data = 0
		d.out_cap = 0
		s.out_len = 0
		return result_new_error[bzip2_result*](s.error)
	char* out = d.out_data
	if (out == 0): out = cast(char*, malloc(1))
	bzip2_result* r = new bzip2_result(out, s.out_len)
	d.out_data = 0
	d.out_cap = 0
	s.out_len = 0
	return result_new_ok[bzip2_result*](r)


/*
One-shot decode of every concatenated stream (Python bz2.decompress).
On success the result holds all the output; on any failure nothing is
returned but the error code. An empty input decodes to empty output, as
bz2.decompress(b"") does.
*/
wresult[bzip2_result*]* bzip2_decompress(char* data, int length, int max_output):
	if (length < 0): length = 0
	char* out = cast(char*, malloc(1))
	int out_len = 0
	int pos = 0
	int streams = 0
	while (pos < length):
		bzip2_decompressor* d = bzip2_decompressor_new(0)
		if (max_output > 0): d.s.limit = max_output - out_len
		wresult[bzip2_result*]* res = bzip2_decompressor_decompress(d, &data[pos], length - pos)
		if (result_is_error[bzip2_result*](res)):
			int code = result_code[bzip2_result*](res)
			result_free[bzip2_result*](res)
			bzip2_decompressor_free(d)
			# CPython ignores trailing data that is not a valid stream
			# once one stream decoded; truncation is still an error.
			if ((streams > 0) && (code != BZIP2_ERR_TRUNCATED) && (code != BZIP2_ERR_TOO_LARGE)): break
			free(out)
			return result_new_error[bzip2_result*](code)
		bzip2_result* part = result_value[bzip2_result*](res)
		result_free[bzip2_result*](res)
		if (!d.s.eof):
			bzip2_result_free(part)
			bzip2_decompressor_free(d)
			free(out)
			return result_new_error[bzip2_result*](BZIP2_ERR_TRUNCATED)
		if (part.length > 0):
			out = realloc(out, out_len + 1, out_len + part.length + 1)
			for i in range(part.length): out[out_len + i] = part.data[i]
			out_len = out_len + part.length
		bzip2_result_free(part)
		int unused = 0
		bzip2_decompressor_unused_data(d, &unused)
		pos = length - unused
		bzip2_decompressor_free(d)
		streams = streams + 1
	out[out_len] = 0
	bzip2_result* r = new bzip2_result(out, out_len)
	return result_new_ok[bzip2_result*](r)
