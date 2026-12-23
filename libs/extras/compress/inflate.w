/*
libs/extras/compress/inflate.w: a fully conformant RFC 1951 DEFLATE
inflater -- stored, fixed-Huffman, and dynamic-Huffman blocks, plus
back-reference copying. Stage 1 of docs/projects/compress.md (§3):
"inflate first," so this must decode any spec-legal DEFLATE stream,
including ones this package's own (initially stored-blocks-only)
deflate.w never produces -- real-world producers (git, gzip(1), zlib,
browsers) use dynamic Huffman routinely, and reading their output is the
entire point of this package (§0's "gateway to git-format interop").

Canonical Huffman decode is the puff.c (Mark Adler, public-domain zlib
contrib) construction/decode shape referenced in the design doc §2.2:
count[] per code length plus a symbols-sorted-by-code array, decoded by
comparing an accumulated bit value against per-length boundaries -- table
lookups over two flat arrays, never an explicit tree (§6.2). construct()
tolerates one specific "incomplete code" case beyond a perfectly complete
assignment: at most one used symbol, of length <= 1 (n == count[0] +
count[1]) -- the shape a real encoder emits for a distance table when a
block contains no back-references at all (HDIST's minimum declared count
is 1, so the placeholder code is unavoidable even when never used).
Every other incomplete or over-subscribed table is INFLATE_ERR_BAD_HUFFMAN.

Bit order (RFC 1951 §3.1.1): ordinary multi-bit fields (LEN, HLIT, extra
bits, ...) are read LSB-first -- the first bit off the stream becomes the
low bit of the value. Huffman codes are packed MSB-first, so a decoder
builds up the accumulated code value as `(code << 1) | next_bit` one bit
at a time, comparing against the per-length symbol-count boundaries.

The decoder itself is in inflate_scan.w, written once and instantiated
twice: here with raw `char*` input and output, and in inflate_checked.w
with checked slices for programs compiled under --safe
(docs/projects/safe_mode_adoption.md). This file is the unchecked API
around it: the result types, the growable output and the entry points.

W-specific hazards (docs/projects/compress.md §6.1, §6.2):
  - Every quantity here (Huffman codes <= 15 bits, lengths <= 258,
    distances <= 32768) fits one masked 32-bit word; no int64/hi-lo pairs
    needed anywhere (contrast lib/sha256.w's 64-bit message length).
  - The length/distance base and extra-bit tables and the code-length
    alphabet's transmission order (RFC 1951 §3.2.5, §3.2.7) are
    arithmetic in inflate_scan.w, not tables: checked code has no
    constant data. inf_length_base and its siblings below are the same
    functions under the names deflate.w uses.
  - The decoder's state is one small allocation per inflate() call, and
    the code lengths and Huffman tables of dynamic blocks are one more,
    made when the first dynamic block is met and reused for the rest of
    the stream. The tables are fixed arrays, so indexing them is bounds
    checked here too. Fixed-Huffman blocks decode arithmetically and
    need no table, so nothing is cached for the process.
  - Output grows through structures.string.string_builder (amortized
    doubling, binary-safe): the decoder writes into the builder's spare
    capacity and returns for more when it is full. The builder is
    detached into a plain char* + int pair with the "free the wrapper,
    not string_free" idiom libs/extras/vcs/cas.w's cas_fanout_dir
    already uses, to hand back inflate_result without an extra copy.

Beyond the design doc's API sketch (§5.2): inflate_ex() is the same
inflate() plus a *consumed out-parameter (bytes read from `data`, rounded
up to the next byte boundary if the stream ended mid-byte). inflate()
itself is documented and unchanged; inflate_ex() exists because zlib.w
and gzip.w need to know exactly where the compressed payload ends within
their input buffer to find the trailer (Adler-32/CRC-32 + size) that
follows it -- the doc's two-field {data, length} inflate_result has no
room for that, and adding a field to the documented public struct felt
like a bigger API change than a second, explicitly-internal-use entry
point. inflate() is a two-line wrapper that discards the count.

inflate_window() decodes raw DEFLATE that is one flushed piece of a
longer stream: back-references may reach into a caller-kept window of
earlier output (a preset dictionary / the sliding window across RFC
7692 permessage-deflate messages), and input that ends at a
byte-aligned block boundary -- right after a sync flush's empty stored
block -- ends the piece cleanly instead of reporting truncation. Its
max_output caps the new bytes only. It returns plain pointers rather
than a wresult so it can be registered as a codec hook
(libs/standard/web/websocket.w's ws_use_deflate) by a module that does
not import this package. deflate.w's deflate_window is the encoder.
*/
import lib.memory
import lib.result
import structures.string
import lib.mem
import libs.extras.compress.inflate_scan


const int INFLATE_OK = 0
const int INFLATE_ERR_BAD_BTYPE = 1
const int INFLATE_ERR_BAD_STORED_LEN = 2


int INFLATE_ERR_BAD_HUFFMAN():
	return 3


const int INFLATE_ERR_BAD_DISTANCE = 4
const int INFLATE_ERR_TRUNCATED = 5
const int INFLATE_ERR_TOO_LARGE = 6


char* inflate_error_string(int code):
	if (code == INFLATE_OK): return c"inflate: ok"
	if (code == INFLATE_ERR_BAD_BTYPE): return c"inflate: reserved block type (BTYPE == 11)"
	if (code == INFLATE_ERR_BAD_STORED_LEN):
		return c"inflate: stored block NLEN is not the one's complement of LEN"
	if (code == INFLATE_ERR_BAD_HUFFMAN()):
		return c"inflate: over-subscribed, incomplete, or invalid Huffman code"
	if (code == INFLATE_ERR_BAD_DISTANCE):
		return c"inflate: back-reference distance points before the start of output"
	if (code == INFLATE_ERR_TRUNCATED): return c"inflate: input ended mid-block"
	if (code == INFLATE_ERR_TOO_LARGE):
		return c"inflate: output exceeded the caller's max_output cap"
	return c"inflate: unknown error"


struct inflate_result:
	char* data
	int length


void inflate_result_free(inflate_result* r):
	free(r.data)
	free(r)


# RFC 1951 §3.2.5 / §3.2.7's tables for deflate.w, which encodes with the
# same ones: length symbols 257-285 (idx = symbol - 257) and distance
# symbols 0-29 as base value + extra-bit count, and the order a dynamic
# header sends the code-length alphabet in.
int inf_length_base(int idx):
	return inflate_length_base(idx)


int inf_length_extra(int idx):
	return inflate_length_extra(idx)


int inf_dist_base(int idx):
	return inflate_dist_base(idx)


int inf_dist_extra(int idx):
	return inflate_dist_extra(idx)


int inf_clc_order(int idx):
	return inflate_code_order(idx)


# Runs the shared decoder (inflate_scan.w) over data, appending to out
# until the stream ends or fails; s says which. The decoder writes into
# out's spare capacity, one byte short of all of it so the builder's
# terminator always fits, and out grows each time it fills. The Huffman
# table storage is allocated when the first dynamic block asks for it.
void inf_run(inflate_state* s, char* data, int length, string_builder* out):
	inflate_tables* tables = 0
	int more = 1
	while (more != 0):
		more = inflate_step(s, tables, data, length, out.data, out.capacity - 1)
		if (more == 1):
			out.length = s.length
			string_reserve(out, 1)
		else if (more == 2):
			tables = new inflate_tables
			s.tables = 1
	out.length = s.length
	out.data[out.length] = 0
	free(tables)


# Internal bounded variant: zero means no output, negative means unbounded.
# Wrappers with a shared budget need zero to remain a real bound.
wresult[inflate_result*]* inflate_ex_limit(char* data, int length, int max_output, int* consumed):
	if (length < 0): length = 0
	inflate_state* s = new inflate_state
	inflate_begin(s, 0, max_output, 0, 0)
	string_builder* out = string_new()
	inf_run(s, data, length, out)
	*consumed = inflate_consumed(s)

	int status = s.status
	free(s)
	if (status != 0):
		string_free(out)
		return result_new_error[inflate_result*](status)

	inflate_result* r = new inflate_result(out.data, out.length)
	free(out)
	return result_new_ok[inflate_result*](r)


# Compatibility API retains the documented <= 0 unbounded convention.
wresult[inflate_result*]* inflate_ex(char* data, int length, int max_output, int* consumed):
	if (max_output <= 0): max_output = -1
	return inflate_ex_limit(data, length, max_output, consumed)


# The documented API (docs/projects/compress.md §5.2): decodes the whole
# DEFLATE stream in `data`, capping decompressed output at `max_output`
# bytes (<= 0 means unbounded -- only appropriate for trusted input whose
# length is already bounded some other way, e.g. by a CAS object's own
# framing). See this file's header comment for inflate_ex(), used by
# zlib.w/gzip.w, which also reports how many input bytes were consumed.
wresult[inflate_result*]* inflate(char* data, int length, int max_output):
	int consumed = 0
	return inflate_ex(data, length, max_output, &consumed)


# Raw DEFLATE with a preset sliding window, for callers that decode one
# long-lived stream in flushed pieces (RFC 7692 permessage-deflate: each
# message is a sync-flushed chunk whose back-references may reach into
# earlier messages' output) or that use a preset dictionary. `window`
# (window_len bytes, may be 0/0) is the history the stream's distances
# may point into -- it is NOT part of the result; callers keep it
# themselves (the last 32 KiB of output is always enough). Decoding stops
# at a BFINAL block (anything after it is ignored) or cleanly when the
# input ends at a byte-aligned block boundary, e.g. right after a sync
# flush's empty stored block. max_output (> 0) caps the NEW output only
# (fails closed with INFLATE_ERR_TOO_LARGE; <= 0 = unbounded).
#
# Plain-pointer shape (no wresult) so it can be handed to a registration
# hook such as libs/standard/web/websocket.w's ws_use_deflate without
# that module importing this package: returns the malloc'd output
# (NUL-terminated one byte past *out_len) with *out_error = INFLATE_OK(),
# or 0 with *out_len = 0 and *out_error set to an INFLATE_ERR_* code.
char* inflate_window(char* data, int length, char* window, int window_len, int max_output, int* out_len, int* out_error):
	if (length < 0): length = 0
	if (max_output <= 0): max_output = -1
	string_builder* out = string_new()
	int base = 0
	if ((window != 0) && (window_len > 0)):
		string_append_bytes(out, window, window_len)
		base = window_len
	inflate_state* s = new inflate_state
	inflate_begin(s, base, max_output, 1, 0)
	inf_run(s, data, length, out)
	int status = s.status
	free(s)
	*out_error = status
	if (status != 0):
		*out_len = 0
		string_free(out)
		return 0
	int n = out.length - base
	char* result = mem_dup(out.data + base, n)
	*out_len = n
	string_free(out)
	return result
