# Safe mode adoption

This is the record of putting existing library code under `--safe`
(issue #933, `docs/projects/rust_gap_plan.md` Workstream A): what was
ported, how many `unsafe:` blocks it took, and every place the checked
subset got in the way. The language rules themselves are in
`docs/projects/safe_mode.md`; the soundness arguments are in
`docs/projects/safe_mode_contracts.md`.

## What is checked

| Module | Checked sources | Lines | `unsafe:` blocks | Still unchecked |
|---|---|---:|---:|---|
| Content-Length framing | `lib/framing_scan.w`, `lib/framing_checked.w` | 163 + 179 | 0 | `lib/framing.w` (230 lines): the raw-pointer API its 7 importers call |
| JSON | `structures/json_scan.w`, `structures/json_checked.w` | 229 + 205 | 0 | `structures/json.w` (716 lines): the value tree, the tree parser and the serializer |
| Process arguments | `tests/safe_args_tool.w` (a checked command-line tool) over the audited `lib/safe_args.w` | 138 | 0 | nothing: `lib/safe_args.w` (36 lines) is audited runtime, pinned in `compiler/safe_runtime.w` |
| DEFLATE decoding | `libs/extras/compress/inflate_scan.w`, `libs/extras/compress/inflate_checked.w` | 557 + 148 | 0 | `libs/extras/compress/inflate.w` (247 lines): the raw-pointer API and the output buffer it grows. The decoder itself is all in the checked source |
| zlib container, CRC-32, Adler-32 | `libs/extras/compress/zlib_scan.w`, `zlib_checked.w`, `crc32_scan.w`, `adler32_scan.w` | 39 + 40 + 46 + 20 | 0 | `zlib.w` (141 lines): the raw-pointer API and the compressor. `crc32.w` (88) and `adler32.w` (37): the raw-pointer API and the cached CRC table |
| PNG decoding | `graphics/image/png_scan.w`, `graphics/image/png_checked.w`, `graphics/image/image_codes.w` | 463 + 164 + 29 | 0 | `graphics/image/png.w` (150 lines): the raw-pointer API, its storage, and the PNG writer. The decoder itself is all in the checked source |
| JPEG decoding | `graphics/image/jpeg_scan.w`, `graphics/image/jpeg_checked.w` | 683 + 107 | 0 | `graphics/image/jpeg.w` (70 lines): the raw-pointer API, its storage, the `fcos` computation of the inverse DCT's basis (entry 30), and `jpeg_decode_oriented_n`, whose rotation is `image.w`'s. The decoder itself, floating point included, is all in the checked source |
| bzip2 decoding | `libs/standard/compression/bzip2_scan.w`, `libs/standard/compression/bzip2_checked.w` | 673 + 161 | 0 | `libs/standard/compression/bzip2.w` (292 lines): the raw-pointer API (one-shot and incremental) and the buffers it grows. The decoder itself is all in the checked source |
| xz and `.lzma` decoding, SHA-256 | `libs/standard/compression/xz_scan.w`, `libs/standard/compression/xz_checked.w`, `libs/standard/crypto/sha256_scan.w` | 1282 + 86 + 218 | 0 | `libs/standard/compression/xz.w` (148 lines): the raw-pointer API and the buffers it grows. The decoder itself, with its three integrity checks, is all in the checked source. `lib/sha256.w` and `libs/standard/crypto/sha2.w` are untouched: the compiler and every other caller still use them |
| HTTP/1.1 request reading | `libs/standard/web/http_scan.w`, `libs/standard/web/http_server_scan.w`, `libs/standard/web/http_server_checked.w` | 778 + 191 + 412 | 0 | `libs/standard/web/http_server.w` (1149 lines): the loop that feeds the reader from a connection and fills a `ServerRequest`, and everything that is not reading a request (responses, routing, the accept loops). The request reader itself is all in the checked source |
| HTTP/1.1 response reading | `libs/standard/web/http_client_scan.w`, `libs/standard/web/http_client_checked.w`, over the same `http_scan.w` | 294 + 532 | 0 | `libs/standard/web/http_client.w` (1383 lines): connecting, TLS, sending the request, the idle-connection cache, the loop that feeds the reader from a connection and fills an `http_response`, and following a redirect (its target is resolved by `urlparse.w`). The response reader and the decision about a redirect are in the checked source |

Lines are file lines, comments included. Before the port `lib/framing.w`
had 262 lines, `structures/json.w` 791,
`libs/extras/compress/inflate.w` 691, `graphics/image/png.w` 372,
`zlib.w` 142, `crc32.w` 98, `adler32.w` 38,
`graphics/image/jpeg.w` 523,
`libs/standard/compression/bzip2.w` 746,
`libs/standard/compression/xz.w` 1045,
`libs/standard/web/http_server.w` 1283 and
`libs/standard/web/http_client.w` 1462.

The ports follow the same shape, described under "One source, two
instantiations" below: the code that reads untrusted bytes is written
once, is compiled under `--safe` for checked programs, and is the same
code the existing unchecked API runs. No existing module changed its
API or its results (`http_server.w` and `http_client.w` check a
deadline at other moments, `http_server.w` reserves less memory, and
`http_client.w`'s `http_read_head`, which the HTTP fuzz harness
calls, takes other parameters; see the findings). The existing
tests were left alone except `lib/framing_test.w`, which gained one
test, and
`libs/standard/archive/zip_test.w` and `tar_test.w`, whose leak checks
freed the constant-table caches `inflate.w` no longer has.

### Framing

- `lib/framing_scan.w` holds the header parsers: finding the blank line
  that ends a header block, matching `Content-Length` without regard to
  case, parsing its value against a size cap, and the header-length cap.
  They are generic over the byte sequence and return scalars only.
- `lib/framing.w` keeps its API and its `frame_reader` struct, and calls
  the parsers with its `char*` buffer.
- `lib/framing_checked.w` is the checked counterpart: `frame_stream`
  owns a `WBuffer[byte]`, reads through `lib/safe_foreign.w`, calls the
  same parsers with a borrowed `ref byte[]` view, and hands each message
  body back as an owned `WByteString`. `frame_send` writes one.

Tests under `--safe`: `safe_framing_runtime_test` checks and compiles
`tests/safe_framing_runtime_fixture.w` (311 lines) with `--safe` for x86
and x64, runs both under the debug allocator, repeats that with
`--ast-required --no-regs --no-inline` and `--ast-required --inline`,
and cross-compiles for win64, arm64_darwin and arm64;
`safe_framing_arm64_runtime_test` runs the arm64 binary under qemu;
`safe_opt_diff_test` compiles the fixture under every optimization
configuration and compares the runs. The fixture covers the parsers,
a three-message round trip over a pipe including a 10,000-byte body,
incremental reads, every error path and the allocation balance.
`lib/framing_test.w` keeps exercising the same parsers through the raw
API in default mode.

The fixture has five `unsafe:` blocks, each with a comment: one holds
the test's string literals (entry 6 below), two create and close the
pipe (entry 10), two read the debug allocator's live count (entry 11).

### JSON

- `structures/json_scan.w` holds the scanner half: whitespace, the
  `true`/`false`/`null` literals, `\uXXXX` escapes with surrogate pairs,
  the simple escapes, UTF-8 encoding of a code point, the number
  grammar, and integer conversion with saturation.
- `structures/json.w` keeps `json_value`, `json_parse`,
  `json_stringify` and the rest of its API, and calls the scanners with
  the parser's `char*` input.
- `structures/json_checked.w` is what a checked program gets today:
  `json_document_valid` (the accept/reject decision of `json_parse`,
  with the same nesting limit), and a cursor over the text
  (`json_value_end`, `json_object_member`, `json_array_element`,
  `json_string_decode`, with `json_number_int` from the scanners). There
  is no checked value tree.

The value tree is not ported. Three constructs block it, and each is
recorded below: an owned type cannot contain itself (entry 14), no
checked map owns its values (entry 15), and `structures/json.w` is part
of the compiler's own import graph, which the seed compiles with the
streaming front end (entry 3).

Tests under `--safe`: `safe_json_runtime_test` checks, compiles and
runs `tests/safe_json_runtime_fixture.w` (185 lines) the same way as
the framing fixture, and `safe_opt_diff_test` includes it. The fixture
validates a 74-document corpus (`tests/safe_json_corpus.w`) against
expected verdicts, and covers the nesting limit, unterminated views,
number conversion, string decoding and cursor navigation.
`tests/safe_json_scan_test.w` runs in default mode and compares the
checked reader with `json_parse` on every corpus document and every
prefix of it, on each document at nesting limits 0 to 6, and on decoded
strings and integer values: 1,245 comparisons.

The fixture has two `unsafe:` blocks (the debug allocator's live count,
entry 11) and the corpus two (its string literals, entry 6).

### DEFLATE

- `libs/extras/compress/inflate_scan.w` holds the whole RFC 1951
  decoder: the bit reader, the canonical Huffman construction and
  decode, the stored, fixed and dynamic blocks, and the match copy. It
  is generic over four things and names no pointer type: the input
  bytes, the output bytes, and two pointer-free records passed as type
  parameters (`inflate_state*` or `refmut inflate_state*`), one holding
  the position and limits, one the code tables as fixed arrays. The
  decoder is resumable: `inflate_step` returns when the stream ends,
  when an error is found, or when the caller's output buffer is full,
  and the caller makes room and calls it again.
- `libs/extras/compress/inflate.w` keeps `inflate`, `inflate_ex`,
  `inflate_ex_limit`, `inflate_window`, its result type, its error
  codes and strings, and the table accessors `deflate.w` uses. What is
  left in it is the loop that grows a `string_builder` each time
  `inflate_step` reports a full buffer.
- `libs/extras/compress/inflate_checked.w` is the checked counterpart:
  `inflate_bytes(ref byte[] input, int max_output)` returns an owned
  `WByteString` with the error code and the input length consumed,
  `inflate_bytes_window` decodes one piece of a stream against a preset
  window, and `inflate_into` decodes into a `refmut byte[]` the caller
  owns. Nothing of the decoder was left out of the checked subset.

In the checked build every input byte read, every index into the code
length, count and symbol tables, every byte a match copies from the
window and every output write is bounds checked. In the unchecked
build the tables are bounds checked too, because they are fixed arrays
in a record, which W checks in every mode; before the port they were
`malloc`ed `int*` blocks.

Three things changed shape to fit the checked subset, and the
unchecked decoder runs the new shape as well:

- The constant tables of RFC 1951 (length and distance bases and extra
  bits, the code length order) were parsed from string literals into
  global caches. Checked code has neither (entries 5 and 6), so they
  are computed: `inflate_length_base(symbol)` and its four siblings are
  a few arithmetic lines each, compared with the RFC's tables by
  `tests/safe_inflate_diff_test.w`.
- The fixed block's Huffman tables were built once and cached in a
  global. Its codes are now decoded by arithmetic on the 7, 8 or 9 bits
  read (`inflate_fixed_literal`), and the same test decodes every
  symbol both ways.
- The output was a `string_builder` the decoder appended to and copied
  matches inside. It is now a buffer the caller owns, which is what
  lets one decoder serve a growing unchecked buffer and a fixed checked
  window.

**Error contract.** A malformed, truncated or oversized stream is
reported as one of six codes (`inflate_bad_btype_error()` 1,
`inflate_bad_stored_len_error()` 2, `inflate_bad_huffman_error()` 3,
`inflate_bad_distance_error()` 4, `inflate_truncated_error()` 5,
`inflate_too_large_error()` 6), the same code `inflate.w` reports for
the same bytes, with no output and 0 bytes consumed. No input makes
the checked decoder trap: every length, distance and table size the
stream supplies is validated before it is used as an index, so a
bounds trap would be a decoder bug, and the differential test below
would not reach its last line. `max_output` bounds the output before
it is produced; negative means unbounded.

Tests under `--safe`: `safe_inflate_runtime_test` checks, compiles and
runs `tests/safe_inflate_runtime_fixture.w` (267 lines) the same way as
the framing fixture, and `safe_opt_diff_test` includes it. The fixture
decodes a 37-stream corpus (`tests/safe_inflate_corpus.w`: the six
streams of `tests/compress/deflate_corpus.txt`, 13 more well-formed
ones covering stored, fixed, dynamic and multi-block streams, 13
malformed ones and 5 pieces of longer streams), every prefix of the
well-formed ones, every single-bit flip of the short ones, pieces
against their windows, and three streams it builds itself that are 206
to 207 kilobytes long with matches at distance 300 and 32,768, which
cross the reader's window several times. `tests/safe_inflate_tool.w`
(34 lines, no `unsafe:` block) is a checked filter from standard input
to standard output.

`tests/safe_inflate_diff_test.w` runs in default mode, for x86 and
x64, and holds both decoders: for each input it requires the same
error code, the same number of bytes consumed and the same output
bytes. It covers the corpus at several output caps and into caller
storage, every prefix and every single-bit flip of every corpus
stream, the output of this package's `deflate()` at its three levels
for four kinds of data and eight sizes up to 100,000 bytes with random
corruptions, and pieces compressed against a window: 32,915
comparisons, all equal. It also compiles the checked tool under
`--safe` and pipes a megabyte through it.

The fixture has two `unsafe:` blocks (the debug allocator's live
count, entry 11) and the corpus five (its string literals, entry 6).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `inflate.w`, decoding 4,194,304 bytes of this
repository's source text from three kinds of stream, and 1,048,576
random bytes from stored blocks. Both write identical output.

| Stream | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| zlib level 6, dynamic codes (1,430,021 bytes) | 1,055 M | 1,496 M | 1.42 | 1,177 M | 1,516 M | 1.29 |
| zlib level 1 (1,705,762 bytes) | 1,258 M | 1,736 M | 1.38 | 1,399 M | 1,753 M | 1.25 |
| fixed codes only (1,681,511 bytes) | 866 M | 1,339 M | 1.55 | 993 M | 1,343 M | 1.35 |
| stored blocks (1,048,896 bytes) | 6.9 M | 102.9 M | 15.0 | 8.1 M | 107.1 M | 13.2 |

Wall time on a shared machine, best of nine runs, gave the same
picture: 0.111 s against 0.150 s for the first row on x64, 0.137 s
against 0.189 s on x86.

Where the cost is: a bounds-checked slice index is about 17 to 20
instructions in today's code generator against 3 to 5 for a raw
pointer index, and the decoder indexes once per input byte, once or
twice per table step and twice per output byte. Appending the finished
window to the owned result costs 27 instructions a byte
(`byte_string_append`). Stored blocks show the worst case, because
there the unchecked decoder does almost nothing per byte: about 7
instructions a byte against about 98. The first version of the checked
reader was 1.74 times the unchecked one on the first row; it pushed
each output byte onto a `WBuffer` (69 instructions a push) and read
the input slice once per bit. The sliding window and one input read
per byte brought it to the numbers above.

The unchecked decoder did not get slower from sharing its source. The
benchmark `inflate_corpus` (`tests/bench/`) went from 2,983,984 to
1,873,578 thousand instructions on x86 and from 2,415,666 to 1,666,283
on x64, and `tests/bench/baseline.txt` carries the new rows. On the
megabyte streams above it executes 6% (x64) to 16% (x86) fewer
instructions than before on dynamic codes and 31% to 37% fewer on
fixed codes. Stored blocks are the exception: about 1 instruction a
byte more on x64 and 2 on x86, 6.9 M against 5.8 M and 8.1 M against
6.0 M for the megabyte.

### PNG

- `graphics/image/png_scan.w` holds the PNG decoder: the signature and
  the caller's limits, the chunk walk with each chunk's length, type
  and CRC checks, `IHDR`, `PLTE` and `tRNS`, the size arithmetic with
  its overflow checks, the five scanline filters, Adam7 pass geometry,
  and the conversion of a scanline of any color type and bit depth to
  RGBA. What the walk learns goes into `png_info`, a pointer-free
  record passed as a type parameter, with the palette and alpha table
  as fixed arrays. Storage stays with the caller: `png_next_chunk`
  stops at each `IDAT` chunk and says where its bytes are.
- Under it, `libs/extras/compress/crc32_scan.w` (table fill and the
  checksum loop), `adler32_scan.w` (the loop) and `zlib_scan.w` (the
  RFC 1950 header checks) are the shared halves of `crc32.w`,
  `adler32.w` and `zlib.w`, and `zlib_checked.w` is
  `zlib_inflate_bytes`, the checked `zlib_decompress_ex`, over
  `inflate_checked.w`.
- `graphics/image/png.w` keeps `png_decode_n`, its `rgba_image` result
  and `png_encode_rgba`. `png_decode_impl` is now the storage around
  the shared decoder: it collects the `IDAT` bytes, calls
  `zlib_decompress_ex`, and reconstructs the scanlines in place.
- `graphics/image/png_checked.w` is the checked counterpart:
  `png_decode_bytes(ref byte[] data, int max_input_bytes, int
  max_width, int max_height, int max_rgba_bytes)` and
  `png_decode_default` return an owned `png_decoded` with the error
  code, the size, and the pixels as an owned `WByteString`.
  `graphics/image/image_codes.w` gives the six error codes of
  `graphics/image/image.w` as functions, because `image.w` has raw
  pointers in its API and constants checked code cannot use (entries 1
  and 5); the differential test asserts the two sets are equal.
  Nothing of the decoder was left out of the checked subset.

In the checked build every read of the file (chunk headers, chunk
bytes under the CRC, palette and transparency), every read of the
inflated scanlines, every filter's look back at the previous scanline
and the previous pixel, every palette lookup and every pixel write is
bounds checked, on top of everything the DEFLATE reader checks.

**Error contract.** A malformed, truncated, oversized or unsupported
file is reported as one of `image_bad_format_error()` 701,
`image_truncated_error()` 702, `image_limit_error()` 703,
`image_unsupported_error()` 704, `image_checksum_error()` 705 or
`image_compressed_data_error()` 706, the same code `png.w` reports for
the same bytes, with width 0, height 0 and no pixels. No input makes
the checked decoder trap. The four limits fail a file before anything
of that size is allocated.

Tests under `--safe`: `safe_png_runtime_test` checks, compiles and runs
`tests/safe_png_runtime_fixture.w` (316 lines) the same way as the
framing fixture, and `safe_opt_diff_test` includes it. The fixture
decodes a 126-file corpus (`tests/safe_png_corpus.w`) and compares
error, size and every pixel with the corpus entry: the seven seed
images of `tools/fuzz/seeds/png/`, 56 generated images covering each
of the 15 color type and bit depth pairs plain and interlaced, the
transparency chunks, Adam7 sizes that leave passes empty, split
`IDAT` chunks and each DEFLATE block kind, and 63 files broken in one
named way each. Expected pixels come from the samples each image was
generated from and were compared with Pillow's decode for the
eight-bit files. The fixture also decodes every prefix of the valid
files (every seventh for those over 200 bytes) and every single-bit
flip of the short ones (each must be a clean error), images it builds
itself up to 300 by 200 pixels, whose scanlines inflate to several of
the DEFLATE reader's windows, files with an invalid filter type under
valid checksums, and each limit at and just below an image's size.
`tests/safe_png_tool.w` (46 lines, no `unsafe:` block) is a checked
decoder from standard input to standard output.

`tests/safe_png_diff_test.w` runs in default mode, for x86 and x64,
and holds both decoders: for each file it requires the same error
code, the same width and height and the same pixel bytes. It covers
the corpus, also under limits at and just below each image's size;
every prefix of every corpus file; every single-bit flip of the files
up to 140 bytes; every chunk length of every valid file replaced by
nine nearby and extreme values; every scanline's filter byte of every
valid file replaced by each filter type and by two invalid ones, with
the image data recompressed and the checksums made right; 600
generated files of every color type, bit depth and interlace method
with random scanline bytes, filter types, palettes and transparency,
each also with six random corruptions of its compressed data under
valid checksums and with one scanline byte too few and too many; and
five PNG files from this repository up to 720 by 1600 pixels: 106,601
comparisons, all equal. It also compiles the checked tool under
`--safe` and pipes a file through it.

The fixture has two `unsafe:` blocks (the debug allocator's live
count, entry 11) and the corpus four (its string literals, entry 6).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `png.w`, one decode each, identical output:

| File | Pixels | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---|---:|---:|---:|---:|---:|---:|
| `docs/images/android_demo_dark.png` | 720 x 1600 RGBA | 392 M | 1,110 M | 2.83 | 455 M | 1,135 M | 2.50 |
| `docs/images/ui_demo_shell_menu.png` | 900 x 600 RGB | 151 M | 486 M | 3.22 | 173 M | 494 M | 2.86 |
| `docs/images/ui_demo_dark.png` | 320 x 680 RGB | 48 M | 169 M | 3.48 | 54 M | 171 M | 3.19 |
| `tests/data/color_glyphs/bitmap.png` | 400 x 130 RGBA | 21 M | 50 M | 2.33 | 24 M | 51 M | 2.12 |

That is a larger ratio than DEFLATE's, for two reasons. The work per
byte is all indexing: the two largest compress about 60 to 1, so
inflating them is match copying, and after it come the Adler-32 loop,
the filter and the conversion, each a pass over every byte at entry
27's cost. And
the checked reader copies where the unchecked one works in place: it
reconstructs each scanline into one of two scanline buffers, because
the inflated bytes are an owned byte string with no mutable view, and
appends each finished row to the result (entry 24). An eight-bit RGBA
row is appended as reconstructed, without the conversion pass; that
took the first row from 1,289 M to 1,110 M.

The ratio is also against a faster baseline than this work started
from. Splitting the filter loop by filter type and giving eight-bit
RGB and RGBA rows their own conversion loops, done in the shared
source, made the unchecked decoder 2.6 times faster: three decodes of
the first file went from 3,259 M to 1,224 M instructions on x64 and
from 3,907 M to 1,424 M on x86, with identical pixels. The checked
build of today costs what the unchecked build cost before. `crc32.w`
and `adler32.w` moved to the shared loops without loss: 8 MiB through
both went from 329 M to 313 M instructions on x64 and from 430 M to
397 M on x86.

### JPEG

- `graphics/image/jpeg_scan.w` holds the baseline JPEG decoder: the
  caller's limits, the marker and segment walk, the quantisation and
  Huffman tables, the frame and scan headers with every check on
  component ids, sampling factors and table selectors, the entropy
  decoder with restart intervals, the inverse DCT, the conversion to
  RGBA with nearest-neighbor chroma, and the EXIF orientation lookup.
  Everything a decode keeps is in `jpeg_state`, a pointer-free record
  passed as a type parameter: the Huffman tables are `int[136] counts`
  and `byte[2048] symbols` for the eight table slots, the quantisation
  tables `int[256]`, the inverse DCT's basis `float32[64]`, and the
  blocks of the current MCU `byte[3072]`. The old decoder allocated
  each of these with `malloc` per decode and indexed them unchecked;
  they are bounds checked in both builds now. Storage stays with the
  caller: `jpeg_read_headers` stops at the scan, the caller allocates
  the pixels, and `jpeg_mcu_row` decodes one row of MCUs into them.
- `graphics/image/jpeg.w` keeps `jpeg_decode_n`,
  `jpeg_decode_orientation` and `jpeg_decode_oriented_n` with their
  results. `jpeg_decode_n` is now the storage around the shared
  decoder, and the one function that computes the basis with `fcos`.
- `graphics/image/jpeg_checked.w` is the checked counterpart:
  `jpeg_decode_bytes(ref byte[] data, int max_input_bytes, int
  max_width, int max_height, int max_rgba_bytes)` and
  `jpeg_decode_default` return an owned `jpeg_decoded` with the error
  code, the size, and the pixels as an owned `WByteString`;
  `jpeg_orientation_of(ref byte[] data)` is the checked
  `jpeg_decode_orientation`.

The floating-point parts did not fight the checker. `float32` locals,
record fields, fixed arrays, literals, casts and arithmetic all compile
under `--safe`, so the inverse DCT and the color conversion are in the
shared source and checked like the rest. Two things stayed outside:

- **The cosines.** `lib/fmath.w` does not compile under `--safe` (entry
  30), so the checked reader cannot call `fcos`. `jpeg_scan.w` carries
  the 64 basis values as literals (`jpeg_basis_value`), the values
  `jpeg.w`'s computation gives on x64, and `jpeg.w` keeps computing
  them.
- **Rotation.** `jpeg_decode_oriented_n` rotates through
  `rgba_image_apply_orientation` of `graphics/image/image.w`, which is
  raw-pointer code over `rgba_image` shared with the other decoders. A
  checked caller gets the orientation number and the upright pixels.

**Error contract.** A malformed, truncated, oversized or unsupported
file is reported as one of the six `image_*_error()` codes, the same
code `jpeg.w` reports for the same bytes, with width 0, height 0 and
no pixels. No input makes the checked decoder trap. The four limits
fail a file before anything of that size is allocated. A JPEG has no
checksum, so a damaged file can decode; the two decoders then produce
the same image.

**Pixel contract.** On one target, the checked reader's pixels are
byte for byte those of the same decoder instantiated with raw pointers
and given the same basis; the differential test holds that
instantiation. On x64 that is `jpeg_decode_n` exactly, because its
computed basis is the table (the test compares all 64 bit patterns).
On x86 it is not: x87 arithmetic gives 27 of the 64 cosines a few parts
in a million away from the x64 values, so `jpeg_decode_n`'s pixels on
x86 differ from the checked reader's where a sample rounds the other
way. Over everything the differential test decodes, damaged files
included, the largest difference is 2 per sample; the test fails above
3. This is not new with the port: `jpeg.w`'s x86 and x64 builds
already produced different pixels for the same file (findings below),
and its own golden test allows 2.

Tests under `--safe`: `safe_jpeg_runtime_test` checks, compiles and
runs `tests/safe_jpeg_runtime_fixture.w` (344 lines) the same way as
the framing fixture, and `safe_opt_diff_test` includes it. The fixture
decodes a 128-file corpus (`tests/safe_jpeg_corpus.w`) and compares
error, size, orientation and every sample (within 2) with the corpus
entry: the six seed files of `tools/fuzz/seeds/jpeg/`, of which the
progressive one must fail as unsupported, 42 more that decode (gray,
4:4:4, 4:2:2 and 4:2:0 at sizes around the MCU edges, default and
optimized Huffman tables, restart intervals, RGB and Adobe-marked
files, the eight EXIF orientations and both byte orders, malformed
EXIF segments that must read as upright, and files with segments
added), and 80 broken in one named way each
(36 bad format, 13 truncated, 4 over a limit, 19 unsupported, 8 bad
entropy-coded data). Expected pixels come from a reference decoder in
the script that wrote the corpus, the same baseline algorithm in
double precision. The fixture also cuts every valid file at every
eleventh byte, flips every bit of the files up to 150 bytes, replaces
every eighth byte of every file by 0xFF, builds flat gray images in
checked code up to 640 by 481 pixels with and without restart
intervals (the restart counter wraps many times) and one with a wrong
restart marker far into the scan, and tries each limit at and just
below an image's size. `tests/safe_jpeg_tool.w` (46 lines, no
`unsafe:` block) is a checked decoder from standard input to standard
output.

`tests/safe_jpeg_diff_test.w` runs in default mode, for x86 and x64,
and holds three decoders: `jpeg_decode_n`, the checked reader, and the
raw-pointer instantiation with the table basis. For each file it
requires what the two contracts above say, and the same orientation
from `jpeg_decode_orientation` and `jpeg_orientation_of`. It covers
the corpus, also under limits at and just below each image's size;
every prefix of every corpus file; every single-bit flip of the 22
files up to 400 bytes; every segment length of every file replaced by
twelve nearby and extreme values; every byte of every valid file
replaced twice, by a value that makes a marker, a zero count or a
large selector and by a random one; and 120 images written by
`graphics/image/jpeg_encode.w` at both subsamplings, qualities 1 to
100 and sizes up to 349 pixels a side, each also with random bytes
changed and cut short: 171,827 comparisons, all equal on x64, all
within the pixel contract on x86. Both outcomes are common among the
damaged files (the test requires more than a thousand of each), so
the comparison of images is exercised as much as the comparison of
errors. It also compiles the checked tool under `--safe` and pipes a
403 by 301 image through it.

Three deliberate faults were each caught by the fixture and by the
differential test: the checked reader not calling `jpeg_finish`, the
checked reader appending one line too few per row of MCUs, and the
shared decoder accepting any restart marker number.

The fixture has two `unsafe:` blocks (the debug allocator's live
count, entry 11) and the corpus five (its string literals, entry 6).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `jpeg.w`, one decode each. The files were written
by Pillow from two of this repository's PNG screenshots:

| File | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| 900 x 600, 4:2:0 | 401 M | 494 M | 1.23 | 404 M | 495 M | 1.23 |
| 900 x 600, 4:4:4 | 561 M | 653 M | 1.16 | 558 M | 647 M | 1.16 |
| 900 x 600, 4:2:2, restart intervals | 442 M | 533 M | 1.21 | 443 M | 532 M | 1.20 |
| 900 x 600, gray | 222 M | 312 M | 1.41 | 225 M | 314 M | 1.39 |
| 720 x 1600, 4:2:0 | 828 M | 1,021 M | 1.23 | 835 M | 1,024 M | 1.23 |

The ratio is small because most of the decoder's indexing is into
`jpeg_state`'s fixed arrays, which are bounds checked in the unchecked
build too; the checked build adds the checks on the file's bytes and
on the pixel writes, and one copy of each row of MCUs (it decodes a
row into a band buffer and appends the lines that belong to the image,
entry 24).

The unchecked decoder did not pay for its new bounds checks either.
The shared inverse DCT sums only up to the last nonzero row and column
of each block (skipped terms are exact zeros, so the result is bit for
bit the same) and the conversion loop computes its row offsets once
per line. One decode, before and after, same pixels on each target:

| File | x64 before | x64 after | x86 before | x86 after |
|---|---:|---:|---:|---:|
| 900 x 600, 4:2:0 | 1,002 M | 421 M | 1,004 M | 426 M |
| 900 x 600, 4:4:4 | 1,662 M | 580 M | 1,632 M | 578 M |
| 900 x 600, 4:2:2, restart intervals | 1,217 M | 462 M | 1,208 M | 465 M |
| 900 x 600, gray | 571 M | 246 M | 570 M | 251 M |
| 720 x 1600, 4:2:0 | 2,096 M | 872 M | 2,101 M | 883 M |

A first port without those two changes was a third slower than the
old decoder: the fixed arrays' bounds checks, inside the inverse DCT's
loops.

### bzip2

- `libs/standard/compression/bzip2_scan.w` holds the bzip2 decoder:
  the stream header, the block header with its used-byte bitmap,
  selectors and code lengths, the Huffman and zero-run decoder,
  move-to-front, the inverse Burrows-Wheeler transform, the run-length
  stage, the block and stream CRCs, and the output cap. It is
  resumable, as the old decoder was (a unit that runs out of input
  rewinds and waits), and now also in the middle of a block's output:
  `bzip2_run` returns to the caller for more input, for a larger
  workspace, or for room to write, and continues where it stopped.
- The scalars are in `bzip2_state`, a pointer-free record passed as a
  type parameter. The tables are not in it. They are one caller-owned
  sequence of ints, the workspace, laid out by offset functions: the
  move-to-front list, the byte counts and their sums, the used-byte
  map, the CRC table, the Huffman tables of the six groups, and then
  one entry per byte of the block. Entry 31 says why.
- `bzip2.w` keeps `bzip2_decompress`, the incremental
  `bzip2_decompressor` and its five functions, the error constants and
  strings. They are now the buffers around the shared decoder.
- `bzip2_checked.w` is the checked counterpart of both:
  `bzip2_decompress_bytes(ref byte[] data, int max_output)` returns an
  owned `bzip2_decoded` with the error code and the bytes as an owned
  `WByteString`; `bzip2_reader_new`, `bzip2_reader_feed(refmut
  bzip2_reader* reader, ref byte[] data)`, `bzip2_reader_eof`,
  `bzip2_reader_needs_input` and `bzip2_reader_unused` are the
  incremental decoder, an owned record holding the state, the
  workspace and the unread input. Nothing of the decoder was left out
  of the checked subset.

**Error contract.** A malformed, truncated or oversized input is
reported as one of `bzip2_bad_magic_error()` 301 to
`bzip2_too_large_error()` 307 (and `bzip2_eof_error()` 308 from a
reader fed after the end of its stream), the same code `bzip2.w`
reports for the same bytes, with no output. No input makes the checked
decoder trap. The incremental decoders agree after every piece: on the
error, the bytes that piece produced, end of stream, whether more
input is needed and how many bytes are left unused. The rules of
Python's `bz2.decompress` that `bzip2.w` follows hold for both:
concatenated streams are all decoded, trailing bytes that are not a
stream are ignored once one stream decoded, and a trailing stream that
is cut short is an error.

Tests under `--safe`: `safe_bzip2_runtime_test` checks, compiles and
runs `tests/safe_bzip2_runtime_fixture.w` (300 lines) the same way as
the framing fixture, and `safe_opt_diff_test` includes it. The fixture
decodes a 72-input corpus (`tests/safe_bzip2_corpus.w`) and compares
error, output length and a digest of the output with the corpus entry:
34 inputs that decode (streams from Python's `bz2.compress` at levels
1, 5 and 9: empty, one byte, all byte values, random bytes, text, runs
around every boundary of the run-length stage, 250,000 bytes in three
blocks, a million zero bytes; two and three streams joined; a stream
followed by bytes or by a broken stream that must be ignored) and 38
that must fail (6 bad magic, 14 truncated, 13 bad data, 2 block CRC, 2
stream CRC, 1 randomised block), most of them a stream with one named
field of its first block header or of its end changed at its bit
offset. Python's `bz2.decompress` agrees on which decode and to what,
except for randomised blocks, which libbzip2 still decodes and
`bzip2.w` refuses by design. The fixture also rebuilds the one-shot
decoder on the incremental reader and requires the same result for
every input fed 1000 bytes at a time, and for the shorter ones fed 7
and 1; checks what a reader
says before, at and after the end of a stream and after an error; cuts
the valid inputs short; flips bits of two short streams, through both
decoders; and tries the output cap at, below and far below an output's
length. `tests/safe_bzip2_tool.w` (41 lines, no `unsafe:` block) is a
checked decompressor from standard input to standard output.

`tests/safe_bzip2_diff_test.w` runs in default mode, for x86 and x64,
and holds both decoders. It covers the corpus, one-shot and fed whole,
a byte at a time and in pieces of fixed and random sizes, with and
without an output cap; every prefix of every corpus input (a dozen
prefixes of those over 1000 bytes); every single-bit flip of the valid
inputs up to 150 bytes, one-shot and in random pieces; 250 random byte
replacements in each longer stream; and 479 random pairs of corpus
inputs joined: 35,350 comparisons and 78,065 pieces fed, all equal. It
also compiles the checked tool under `--safe` and pipes the
three-block stream through it.

Five deliberate faults were each caught by the fixture and by the
differential test: the checked one-shot decoder dropping the bytes of
later streams, dropping one byte per flushed chunk, the reader
forgetting its unread input, the shared decoder not checking the block
CRC, and a repeat count off by one.

The fixture has two `unsafe:` blocks (the debug allocator's live
count, entry 11) and the corpus two (its string literals, entry 6).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `bzip2.w`, one decode each, identical output:

| Input | Output | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---|---:|---:|---:|---:|---:|---:|
| W source text, level 9 | 582,200 bytes | 196 M | 438 M | 2.24 | 228 M | 449 M | 1.97 |
| the same, level 1 (six blocks) | 582,200 bytes | 214 M | 423 M | 1.98 | 249 M | 434 M | 1.74 |
| random bytes, level 9 | 1,000,000 bytes | 2,287 M | 6,750 M | 2.95 | 2,447 M | 6,814 M | 2.78 |
| zero bytes, level 9 | 5,000,000 bytes | 170 M | 455 M | 2.67 | 213 M | 469 M | 2.20 |
| runs of 1 to 300 bytes, level 9 | 3,008,400 bytes | 195 M | 536 M | 2.75 | 225 M | 545 M | 2.42 |

Every table lookup of the decoder is an index into the workspace, so
the checked build pays entry 27's price on all of them: per bit of a
Huffman code, per step of the move-to-front shift (random bytes move a
symbol 128 places on average, which is the 2.95), several per
position of the inverse transform, and one per output byte for the
CRC. The
checked reader also grows its workspace an entry at a time and copies
each output byte twice, once into a 4096-byte array on its stack and
once into the result (entry 24).

The unchecked decoder costs what it did. One decode before and after
(a program that decodes and sums the output), same output:

| Input | x64 before | x64 after | x86 before | x86 after |
|---|---:|---:|---:|---:|
| W source text, level 9 | 218.2 M | 199.9 M | 251.9 M | 233.7 M |
| the same, level 1 | 233.7 M | 217.8 M | 271.1 M | 254.0 M |
| random bytes | 2,239.8 M | 2,281.5 M | 2,459.1 M | 2,444.6 M |
| zero bytes | 231.1 M | 230.1 M | 292.5 M | 288.1 M |
| runs | 228.8 M | 229.7 M | 272.1 M | 268.9 M |
| 59 bytes of text | 255,555 | 262,637 | 282,181 | 296,422 |

Random bytes on x64 are 1.9% slower (one more comparison per symbol,
for the workspace's room) and the smallest stream 3% to 5% (`new`
clears the 18 KB state record, entry 26). Against that, a level 9
stream no longer costs a 7 MB allocation whatever its size: `bzip2.w`
gives the decoder room for a block of 4096 bytes, then of 65536, then
of the stream's block size, as the stream turns out to need them.

### xz

- `libs/standard/compression/xz_scan.w` holds the `.xz` and `.lzma`
  decoder: the stream header and footer, block headers with their
  filter chains, the index, stream padding and concatenated streams,
  the LZMA2 chunk layer, the legacy `.lzma` header, the CRC-32 and
  CRC-64 checks, the Delta filter, and the LZMA decoder with its range
  coder. The old decoder was one pass of nested calls that grew its
  output wherever it needed room; a caller's sequence cannot be grown
  from inside shared code, so the decoder is now a state machine:
  `xz_step` runs as far as it can and returns to the caller when the
  output needs room for the next symbols or the index records for one
  more block, and continues where it stopped.
- The scalars are in `xz_state`, a pointer-free record passed as a
  type parameter. The tables are a caller-owned sequence of 15,040
  ints, the workspace, laid out by offset functions as in the bzip2
  port and for the same reason (entry 31): the LZMA probabilities,
  the CRC-32 table, the two halves of the CRC-64 table, and SHA-256's
  storage. The output is a second sequence and the index records a
  third.
- `libs/standard/crypto/sha256_scan.w` is SHA-256 written the same
  way, over 136 ints of a caller's sequence: an `.xz` block may carry a
  SHA-256 check, and `lib/sha256.w`, which `xz.w` called through
  `libs/standard/crypto/sha2.w`, is raw-pointer code in the compiler's
  own import graph.
- `xz.w` keeps `xz_decompress`, `lzma_alone_decompress`,
  `lzma_decompress`, the error constants and strings. `xz_run` is now
  the buffers around the shared decoder.
- `xz_checked.w` is the checked counterpart:
  `xz_decompress_bytes(ref byte[] data, int max_output)`,
  `lzma_alone_decompress_bytes` and `lzma_decompress_bytes` return an
  owned `xz_decoded` with the error code and the bytes as an owned
  `WByteString`. Nothing of the decoder was left out of the checked
  subset.

The checker rejected nothing in this port: the shared source was
written from the start for entries 7, 21 and 33 (state as a type
parameter, no field of the record as an argument next to the record,
a non-generic function to borrow an owner for a generic), and compiled
under `--safe` on the first attempt.

In the checked build every read of the input, every read and write of
a probability, every table lookup of the three checks, every byte a
match copies from the dictionary and every output byte is bounds
checked. LZMA's dictionary is the output itself: a match may reach
back to the first byte the dictionary produced, megabytes ago, so the
checked reader cannot decode through a window as the DEFLATE reader
does. It decodes into a `WBuffer[byte]` that it grows as the decoder
asks, and copies the bytes to the result at the end (entry 24).

**Error contract.** A malformed, truncated, unsupported or oversized
input is reported as one of `xz_format_error()` 1,
`xz_options_error()` 2, `xz_data_error()` 3, `xz_check_error()` 4,
`xz_truncated_error()` 5 or `xz_too_large_error()` 6, the same code
`xz.w` reports for the same bytes in the same format (`.xz` only,
`.lzma` only, or detected per stream), with no output. No input makes
the checked decoder trap. The rules of Python's `lzma.decompress` that
`xz.w` follows, and its documented deviations, hold for both:
concatenated streams are all decoded, stream padding is honored,
trailing bytes that are not a stream are ignored once one stream
decoded, and a trailing stream that is cut short is an error.

Tests under `--safe`: `safe_xz_runtime_test` checks, compiles and runs
`tests/safe_xz_runtime_fixture.w` (370 lines) the same way as the
framing fixture, and `safe_opt_diff_test` includes it. The fixture
decodes a 121-input corpus (`tests/safe_xz_corpus.w`) and compares
error, output length and a digest of the output with the corpus entry:
47 inputs that decode (streams from Python's `lzma.compress` with each
check type, presets 0, 6 and 9, five `lc`/`lp`/`pb` settings and one
to three Delta filters; containers assembled by hand around raw LZMA2
data, with several blocks, declared sizes, stored chunks, reserved
check ids and header padding; 250,000 bytes with matches 6,000 bytes
back, 4,200,000 bytes in three LZMA2 chunks, a million zero bytes;
`.lzma` streams with an end marker and with a known size; two and
three streams joined, in one format and mixed, with stream padding;
a stream followed by bytes or by a broken stream that must be
ignored) and 74 that must fail (8 format, 10 unsupported options, 35
corrupt data, 3 check mismatches, 17 truncated, 1 too large), most of
them a stream with one named field changed and the CRC-32 over it
made right. Python's `lzma.decompress` agrees on which decode and to
what, except for the five inputs where `xz.w` differs by design. The
fixture also decodes every input in the two formats that are not its
own; cuts the valid inputs short; flips every bit of three short
streams; tries the output cap at, below and far below an output's
length for an LZMA2 stream and for both kinds of `.lzma` stream; and
builds `.xz` streams of stored chunks in checked code, up to 200,000
random bytes, at the sizes around one chunk, then with a payload byte
changed and with a chunk's size raised. `tests/safe_xz_tool.w` (41
lines, no `unsafe:` block) is a checked decompressor from standard
input to standard output.

`tests/safe_xz_diff_test.w` runs in default mode, for x86 and x64, and
holds both decoders. It covers every corpus input in each of the three
formats, in its own also under output caps around its length; every
prefix of every corpus input (a dozen prefixes of the four that decode
megabytes); every single-bit flip of every input up to 150 bytes and
300 random ones of each longer input; every byte of every input up to
300 bytes replaced by 0x00, 0x7F, 0x80 and 0xFF, which makes every
length field of both formats small, large and over-long in turn, and
250 random replacements in each longer input; the size and dictionary
size fields of each `.lzma` header replaced by extreme values, with
and without a cap; 2,400 random pairs of corpus inputs joined, with
valid, invalid or no stream padding between; and streams of stored
chunks built in the test, each also damaged: 182,653 comparisons,
all equal. It compares `sha256_scan.w` in both instantiations with
`lib/sha256.w` for every message length from 0 to 300 and two long
ones, and compiles the checked tool under `--safe` and pipes the
250,000-byte stream through it.

Before any of this, the old `xz.w` (the file at commit `e5d7767`) and
the new one were run over 222,396 inputs made the same ways from the
same corpus by a script, on x86 and x64: every error code, output
length and output digest was the same.

Five deliberate faults were each caught by the fixture and by the
differential test: the checked reader dropping the last byte of an
output, the checked reader making room for one byte too few (the
decoder then asks again without end, and the fixture's run times
out), the shared decoder not verifying the CRC-64, ignoring the
footer's backward size, and not checking a match distance against the
dictionary. The last one is the bug class the port is for:
`libs/standard/compression/xz_test.w`, over the unchecked decoder,
dies of a segmentation fault on it, and the checked fixture stops at
`index out of range`.

The fixture has two `unsafe:` blocks (the debug allocator's live
count, entry 11) and the corpus three (its string literals, entry 6).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `xz.w`, one decode each, identical output. The
text is 3,293,964 bytes of this repository's compiler sources:

| Input | Output | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---:|---:|---:|---:|---:|---:|---:|
| text, preset 6 (663,100 bytes) | 3,293,964 | 462 M | 1,346 M | 2.91 | 545 M | 1,363 M | 2.50 |
| text, preset 0 (915,980 bytes) | 3,293,964 | 633 M | 1,666 M | 2.63 | 727 M | 1,687 M | 2.32 |
| text, preset 9, SHA-256 check (663,124 bytes) | 3,293,964 | 812 M | 1,923 M | 2.37 | 882 M | 1,933 M | 2.19 |
| text, `.lzma` (662,955 bytes) | 3,293,964 | 388 M | 1,068 M | 2.75 | 415 M | 1,088 M | 2.62 |
| random bytes, stored chunks (1,048,688 bytes) | 1,048,576 | 27.4 M | 255 M | 9.33 | 45.3 M | 262 M | 5.79 |
| zero bytes (860 bytes) | 5,000,000 | 178 M | 1,117 M | 6.27 | 272 M | 1,140 M | 4.19 |
| runs of 1 to 300 bytes (44,400 bytes) | 3,000,000 | 127 M | 711 M | 5.62 | 183 M | 724 M | 3.95 |
| 45 bytes of text (104 bytes) | 45 | 216,406 | 269,496 | 1.25 | 231,618 | 291,434 | 1.26 |

Per bit of a literal the range decoder reads and writes one
probability, and a text spends most of its bits there; every match
byte is a read and a write of the output; and the CRC-64 is two table
lookups and one read of the output per byte. Each of those is an
index at entry 27's price. On top of that the checked reader pays 69
instructions for each byte the output grows (`buffer_push`) and 27 to
copy it to the result (entry 24), which is nearly all of the ratio for
the inputs that are cheap to decode: stored chunks, zero bytes and
runs cost the unchecked decoder 26 to 42 instructions a byte on x64.

The unchecked decoder got faster from the move. One decode before and
after (a program that decodes and sums the output), same output:

| Input | x64 before | x64 after | x86 before | x86 after |
|---|---:|---:|---:|---:|
| text, preset 6 | 563.7 M | 489.6 M | 717.7 M | 585.1 M |
| text, preset 0 | 767.2 M | 657.7 M | 963.2 M | 765.2 M |
| text, preset 9, SHA-256 check | 822.0 M | 838.9 M | 935.5 M | 922.3 M |
| text, `.lzma` | 493.3 M | 415.8 M | 601.1 M | 455.3 M |
| random bytes, stored chunks | 38.4 M | 37.8 M | 57.4 M | 60.0 M |
| zero bytes | 244.9 M | 228.0 M | 366.3 M | 341.7 M |
| runs of 1 to 300 bytes | 170.1 M | 156.0 M | 246.8 M | 224.6 M |
| 45 bytes of text | 223,388 | 219,613 | 240,046 | 235,145 |

The old decoder called a function for every bit; the shared one
decodes the bits of a literal, of a length and of a distance slot in
loops that keep the range coder's two registers in locals. That is
the 13% to 24% on text. Two rows are slower. With a SHA-256 check the
x64 build executes 2% more: `sha256_scan.w` spells each rotation as
two shifts and an or, because checked code has no `rotr` (entry 34),
and `lib/sha256.w` uses the intrinsic. Stored chunks on x86 execute
5% more: the shared decoder copies them in a loop of its own, four
bytes a turn, where `xz.w` called `mem_copy`.

Two things changed besides speed, both listed under "Findings outside
the checker": `xz.w` no longer reserves the size a `.lzma` header
declares before decoding a byte, and its internal functions are gone.

### HTTP requests

- `libs/standard/web/http_scan.w` holds what reading a request and
  reading a response have in common: gathering one line, splitting a
  header field and lowercasing its name, recognizing the four fields
  that decide framing (`Host`, `Transfer-Encoding`, `Content-Length`,
  `Connection`), the list tokens `close`, `keep-alive` and `chunked`,
  the Content-Length and chunk-size numbers, the limits on a line, a
  header block and a trailer block, and the body: a counted body, the
  chunk layer with its sizes, extensions, CRLFs and trailers, and a
  body that runs to the end of the connection.
- `libs/standard/web/http_server_scan.w` holds what only a request
  has: the request line (method token, target with its path and
  query, `HTTP/1.0` or `HTTP/1.1`), the rules that pick the framing
  of a request's body, and `request_scan_step`, the reader itself.
- The old reader pulled one byte at a time from the connection and
  blocked wherever it needed more. Bytes from a socket cannot be
  fetched from inside checked code, so the reader is now a state
  machine over the bytes that have arrived:
  `request_scan_step(s, data, end, line, room)` reads on from `s.pos`
  and returns an event. `more`: every byte was used, give it more or
  tell it the bytes ended (`request_scan_end`). `start`: the request
  line is in `line`, with the offsets of its parts in the state.
  `header`: one field is in `line`. `body`: `data[s.span_start ..
  s.span_end)` are body bytes. `done`, `error` (the code is in
  `s.error`), and `closed`: the bytes ended where a request may
  begin. The state is `http_scan_state`, a pointer-free record passed
  as a type parameter; the only storage besides the input is the
  line, at most 8192 bytes, which the caller owns.
- `http_server.w` keeps `server_read_request` and everything after
  it (responses, routing, the accept loops are untouched).
  `server_read_request` is now the loop around the shared reader: it
  hands it the connection's buffer, refills the buffer when the
  reader asks for more, and copies what the events report into the
  `ServerRequest`. `http_server_threads.w` did not change.
- `http_server_checked.w` is the checked counterpart, in two forms.
  `http_parse_request(ref byte[] data)` reads one request from bytes
  that are all there and returns an owned `http_parsed_request`:
  status (`http_reader_ready()`, `http_reader_failed()`,
  `http_reader_closed()`), error code, HTTP minor version,
  keep-alive, the number of bytes the request used, and accessors for
  the method, target, path, query, each header line and
  `http_request_header(request, name)`, which joins a repeated field
  with `, ` as `ServerRequest.headers` does. `http_request_reader` is
  for a connection: `http_request_reader_feed` takes the bytes as
  they arrive, in pieces of any size, `http_request_reader_end` says
  that the peer closed, and `http_request_reader_take` hands out each
  complete request and goes on with the bytes after it (pipelined
  requests). Reading the socket stays with the caller, outside the
  checked parser. Nothing of the request reader was left out of the
  checked subset.

The checker rejected two things. `http_request_reader_take` borrowed
`reader.state` and then called a function taking `reader` (`safe:
conflicting access while a borrow is live`, W0413); restarting the
state became a function of its own. The fixture's
`buffer_set(b, i, f(buffer_get(b, i)))` is entry 21's rule again; the
value is bound to a local first.

In the checked build every read of an arriving byte, every read and
write of the line being gathered, and every byte copied into the
request text and the body is bounds checked.

**Error contract.** A malformed, oversized or cut-short request is
reported as `request_bad_request_error()` 102,
`request_headers_too_large_error()` 103,
`request_body_too_large_error()` 104, `request_bad_chunk_error()` 105
or `request_not_implemented_error()` 106: the values of
`http_server.w`'s `server_error_*` constants, and the code
`server_read_request` reports for the same bytes. No input makes the
checked reader trap. A request is refused when its request line or a
header line is malformed; when an HTTP/1.1 request has no `Host`;
when it has both `Transfer-Encoding` and `Content-Length`, or a
`Content-Length` that is not one number (102); when its
`Transfer-Encoding` is anything but `chunked` (106); when a line is
longer than 8192 bytes, or a header block has more than 100 lines or
65,536 bytes (103); when a chunk-size line is malformed or too long,
a chunk is larger than 8 MiB, a chunk does not end in CRLF, or a
trailer block exceeds the header limits (105); when a body announces
more than 1 GiB (102 by Content-Length, 104 as a sum of chunks); and
when the bytes end inside a request (102, or 105 between a chunk and
its CRLF). Bytes that end where a request may begin are not an error.
The transport's own failures (a timeout is 101) stay in
`server_read_request`: the checked reader never sees a socket.

Tests under `--safe`: `safe_http_server_runtime_test` checks, compiles
and runs `tests/safe_http_server_runtime_fixture.w` (710 lines) the
same way as the framing fixture, and `safe_opt_diff_test` includes
it. The fixture reads a 119-input corpus (`tests/safe_http_corpus.w`)
and compares the number of requests, the error, and the length and a
digest of a canonical text of every request (method, target, path,
query, version, the header fields sorted by name with repeated ones
joined, body, keep-alive, bytes used; `tests/safe_http_request_text.w`)
with the corpus entry. The entries were computed by the old
`http_server.w`, the file at commit `e5d7767`. 42 inputs are requests
that must be read (the four forms of a target, queries, bodies by
Content-Length and in chunks with extensions and trailers, bodies of
every byte value, two and three pipelined requests, repeated fields,
HTTP/1.0 with and without keep-alive, bare LF line ends, NUL and
control bytes where the old reader accepts them, and no bytes at all)
and 77 must be refused (60 with 102, 12 with 105, 5 with 106). Each
input is read whole by `http_parse_request` and by a reader fed 1, 5
and 4096 bytes at a time. The fixture also cuts inputs short (one of
them at every byte), flips bits of two inputs, and builds its own
requests in checked code at each limit and one past it: a request
line and a header line of 8191 and 8192 bytes ending in CRLF and 8192
and 8193 ending in LF, 100 and 101 header lines, a header block of
65,536 and 65,537 bytes, the same for a trailer block and a
chunk-size line, a Content-Length and a chunk size at the cap and one
over, bodies from 0 to 300,000 bytes both ways, and 50 pipelined
requests fed 333 bytes at a time. It ends with the debug allocator's
live count. `tests/safe_http_request_tool.w` (95 lines, no `unsafe:`
block) is a checked filter from standard input to the canonical text
of the requests on standard output.

`tests/safe_http_server_diff_test.w` runs in default mode, for x86
and x64, and holds both readers: `server_read_request` reading a
`ConnectionContext` whose bytes come from a scripted in-memory
transport (`lib/transport.w`), and the checked reader, whose checked
types are checked without the flag. For every input it compares the
canonical text of each reading: `server_read_request` with the bytes
arriving all at once, one at a time, and in pieces of 1 to 23 bytes;
`http_parse_request`, request after request; and an
`http_request_reader` fed one byte at a time and in steps of 2 to 62
bytes. The unchecked reader is also run with a transport that fails
at a byte of the input, with a timeout and with an I/O error, and
must report 101 and 102. It covers every corpus input, also against
its entry; every prefix of every input; every single-bit flip of
every input; every byte replaced by each of NUL, LF, CR, space,
colon, DEL, 0x80 and 0xFF, removed, and doubled; protocol tokens
(line endings, header names, sizes, versions) inserted at random
places, 80 variants per input; 30 Content-Length values, each in two
requests against five bodies, and 31 chunk sizes against six tails
(zero, small, at and past each cap, past 32 and 64 bits, signed,
spaced, hex, empty, cut by a NUL byte); lines of 8190 to 8194 bytes
and longer in each place a line can be, header and trailer blocks of
98 to 150 lines and of 65,530 to 70,000 bytes, with both line
endings; 1,500 random pairs of corpus inputs joined, which puts every
kind of broken request after a good one; 3,000 random sequences of
the tokens; bodies of up to 300,000 bytes and fifty requests back to
back: 166,707 inputs and 923,653 readings, all equal. It also
compiles the checked tool under `--safe` and pipes streams through
it, and reads twelve requests that each announce about a gigabyte
and send none of it (see the findings).

Before any of this, the old `http_server.w` and the new one were run
over 171,357 inputs made the same ways by a script, each read whole,
one byte at a time and in pieces, and with a timeout and an I/O error
injected at a position derived from the input. On x64 every request,
error code, connection error and count of bytes used was the same. On
x86 they were the same for every input the old reader survived; it
crashed on five or six of them, depending on the run (see "Findings
outside the checker": it allocated what a request announced).

Eight deliberate faults were tried. Four were caught by the fixture
and by the differential test: the checked reader dropping the last
byte of a body, no `Host` requirement, the line cap off by one, and
no cap on a chunk's size. Two were caught by the differential test
alone, because they are in `http_server.w`'s loop and not in the
shared reader: not joining a repeated field, and keeping the body of
a refused request. With the length checks on a line removed, the
checked builds stop at `index out of range: index 256, length 256`.
The eighth, removing a clamp on a header value's end, changed
nothing: the clamp could not be reached, and it was deleted.
`libs/standard/web/http_server_test.w` passed with every one of the
eight.

The fixture has three `unsafe:` blocks (its string literals, entry 6,
and the debug allocator's live count twice, entry 11) and the corpus
three (its string literals).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `http_server.w`, each reading every request on
standard input and printing how many there were and their body bytes:

| Input | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| 1000 browser GETs, ten header fields each (606,876 bytes) | 85.5 M | 118.5 M | 1.39 | 97.5 M | 123.5 M | 1.27 |
| 1000 JSON POSTs with bodies (457,664 bytes) | 50.1 M | 72.5 M | 1.45 | 58.1 M | 76.1 M | 1.31 |
| one POST, 1 MiB by Content-Length | 14.4 M | 54.7 M | 3.80 | 23.0 M | 57.9 M | 2.52 |
| one POST, 1 MiB in chunks of 8192 bytes | 14.6 M | 55.0 M | 3.78 | 23.1 M | 58.2 M | 2.51 |
| one GET of 37 bytes | 152,499 | 185,655 | 1.22 | 165,671 | 207,945 | 1.26 |

A head is read a byte at a time into the line: one checked read and
one checked write per byte, at entry 27's price. A body is where the
ratio is: the unchecked loop appends each span of the connection's
buffer to the body with one `mem_copy`, and the checked reader
appends it to its own body a byte at a time and then copies the body
again into the request it hands out (entries 24 and 32), 27
instructions a byte each.

The unchecked reader got faster from the move. A program that reads
every request of the same inputs through `server_read_request`,
before and after:

| Input | x64 before | x64 after | x86 before | x86 after |
|---|---:|---:|---:|---:|
| 1000 browser GETs | 153.2 M | 85.0 M | 177.5 M | 94.7 M |
| 1000 JSON POSTs | 83.8 M | 49.7 M | 96.1 M | 56.5 M |
| one POST, 1 MiB by Content-Length | 19.5 M | 14.4 M | 24.9 M | 19.8 M |
| one POST, 1 MiB in chunks | 19.9 M | 14.5 M | 25.4 M | 20.0 M |
| one GET of 37 bytes | 160,072 | 150,124 | 174,289 | 162,865 |

The old reader called `connection_context_read_byte` for every byte
of a head, which checked the deadline and the buffer each time, and
appended the byte to a string builder; it then copied each header
line apart with `substring` and trimmed it. The shared reader scans
the connection's buffer in place. A body was read into a buffer of
its announced size and then copied to the request; it is now copied
once.

What changed besides speed is listed under "Findings outside the
checker": memory is no longer reserved from what a request announces,
the deadline is checked at the start of a read and at each refill, a
one-byte leak is gone, and five internal functions are gone.

### HTTP responses

- `libs/standard/web/http_scan.w` gained what a response needs of
  the shared reader: the event `head` and the phase behind it (a
  header block has ended and the caller must say what request it
  answers before the framing can be picked), and four fields of
  `http_scan_state`: the status, the count of interim responses,
  whether the header block of the response itself has ended, and the
  framing. `http_scan_version_char` moved there from
  `http_server_scan.w`.
- `libs/standard/web/http_client_scan.w` holds what only a response
  has: the status line (`HTTP/1.<digit>`, three digits, 100 or more),
  skipping interim 1xx responses (at most four), the framing rules
  (`response_scan_framing`: no body for an answer to HEAD and for 204
  and 304; then `Transfer-Encoding`, which must be exactly one
  `chunked`; then `Content-Length`, which must be one number; then a
  body to the end of the connection), what the end of the bytes means
  in each phase (`response_scan_end`), `response_scan_step`, the
  reader itself, and the rules about redirects:
  `response_redirect_decision(status, has_location, followed,
  max_redirects)` says deliver, follow or refuse, and
  `response_redirect_to_get` that a 303 turns the next request into a
  GET. `response_body_fits` is the cap on a buffered body.
- `http_client.w` keeps its public API. `http_read_head` is the loop
  around the shared reader for the status line and header block,
  `http_stream_set_framing` calls `response_scan_framing`, and one
  function, `http_stream_read_body`, replaces the three body readers
  and the trailer reader: it steps the reader over the connection's
  buffer and copies each span of body bytes to the caller.
  `http_open` asks `response_redirect_decision` what to do with each
  response. The buffering of `http_request` became
  `http_stream_collect(s, limit)`, so that a stream that was not
  opened over a socket can be collected the same way (the
  differential test does). Connecting, TLS, sending the request, the
  idle-connection cache and resolving a Location against the
  request's URL are untouched.
- `http_client_checked.w` is the checked counterpart, in two forms.
  `http_parse_response(ref byte[] data, int head_request, int
  max_body)` reads one response from bytes that are all there and
  returns an owned `http_parsed_response`: state
  (`response_reader_ready()`, `response_reader_failed()`,
  `response_reader_closed()`), error code, status, HTTP minor
  version, framing, keep-alive, the number of bytes the response
  used, the body, and accessors for each header line,
  `http_parsed_header(response, name)` (a repeated field joined with
  `, ` as `http_response.headers` holds it), the Set-Cookie lines one
  by one, and the redirect: `http_parsed_has_location`,
  `http_parsed_location`, `http_parsed_redirect(response, followed,
  max_redirects)` and `http_parsed_redirect_to_get`.
  `http_response_reader` is for a connection:
  `http_response_reader_feed` takes the bytes as they arrive,
  `http_response_reader_end` says that the peer closed,
  `http_response_reader_take` copies out what the reader has (also
  while the response is incomplete: the status and fields once the
  header block has ended), `http_response_reader_drain` hands out the
  body bytes gathered so far for a caller that consumes a body as it
  arrives, and `http_response_reader_next` starts the response to the
  next request on the same connection. Reading the socket stays with
  the caller, outside the checked parser.
- Not in the checked subset: following a redirect. The checked module
  says whether to follow and gives the Location's bytes; resolving
  them against the request's URL is `urlparse.w`'s `url_resolve`,
  which is raw-pointer code (entry 38).

Entry 36 decided the files a second time: `response_scan_step` and
the status line are generics over a record that only the client
instantiates, so they cannot be in `http_scan.w`, which
`http_server.w` imports. The checker rejected nothing in the new
sources; the rules that shaped them (no field of a record passed next
to the record, entry 21; restarting the state in a function of its
own, W0413) were known from the request reader.

In the checked build every read of an arriving byte, every read and
write of the line being gathered, and every byte copied into the
response's header text and body is bounds checked.

**Error contract.** A malformed, oversized or cut-short response is
reported as `response_bad_response_error()` 8,
`response_headers_too_large_error()` 9,
`response_body_too_large_error()` 10, `response_bad_chunk_error()` 11
or `response_truncated_body_error()` 12: the values of
`http_client.w`'s `http_error_*` constants, and the code
`http_client.w` reports for the same bytes. No input makes the
checked reader trap. A response fails when its status line or a
header line is malformed, when a fifth interim response arrives, when
its `Transfer-Encoding` is anything but one `chunked`, or, without
one, its `Content-Length` is not one number of at most 1 GiB (8);
when a status, header or trailer line is longer than 8192 bytes, a
header block has more than 100 lines or 65,536 bytes, or a trailer
block more than 65,536 bytes (9); when a chunk-size line is malformed or too long, a chunk is
larger than 8 MiB or does not end in CRLF (11); when the bytes end
inside a body that a length or chunks delimit (12; between a chunk
and its CRLF it is 11, inside the head 8); and when the body is
larger than the cap the caller passed (10: when the header block
ends if a `Content-Length` announces it, otherwise at the bytes that
pass the cap). Bytes that end before the first byte of a response are
not an error but `response_reader_closed()`: a kept connection the
server closed. The transport's own failures (`http_error_timeout` 5,
`http_error_recv` 7) stay in `http_client.w`.

Tests under `--safe`: `safe_http_client_runtime_test` checks, compiles
and runs `tests/safe_http_client_runtime_fixture.w` (863 lines) the
same way as the framing fixture, and `safe_opt_diff_test` includes
it. The fixture reads a 150-input corpus
(`tests/safe_http_response_corpus.w`) and compares the error, the
status, the bytes used, and the length and a digest of a canonical
text of the response (error, status, version, framing, keep-alive,
the header fields sorted by name with repeated ones joined, the
Set-Cookie lines in order, the body;
`tests/safe_http_response_text.w`) with the corpus entry, as the
answer to a GET and to a HEAD. The entries were computed by the old
`http_client.w`, the file at commit `e5d7767`, on x86 and x64. 68
inputs are responses that must be read (status lines in every
accepted shape, interim responses, fields with their trimming and
repeats, Set-Cookie lines, NUL and control bytes where the old
reader accepts them, each framing rule, chunked bodies with
extensions and trailers, redirects with one, two and no Location,
and no bytes at all) and 82 must fail (59 with 8, 13 with 11, 10
with 12). Each input is read whole by `http_parse_response` and by a
reader fed 1, 5 and 4096 bytes at a time. The fixture also cuts
inputs short (one of them at every byte), flips bits of two inputs,
and builds its own responses in checked code at each limit and one
past it: a status line and a header line of 8191 and 8192 bytes
ending in CRLF and 8192 and 8193 ending in LF, a header line of an
interim response, 100 and 101 header lines and a header block of
65,536 and 65,537 bytes (each also behind an interim response with a
block of the same size, which is counted on its own), a chunk-size
line, a trailer line and a trailer block, four and five interim
responses, a Content-Length and a chunk size at the cap and one
over, and the caller's cap on the body at the size of a body and
one under it in each framing. It reads bodies from 0 to 300,000 bytes in the
three framings, thirty responses on one connection fed 333 bytes at
a time with every fifth the answer to a HEAD, a body drained from the
reader as it arrives with and without a cap, the reader's states
(what it has midway, bytes fed behind a complete response, a failure
that stays, the end of the input in each place), and the accessors
and redirect decisions on corpus inputs. It ends with the debug
allocator's live count. `tests/safe_http_response_tool.w` (74 lines,
no `unsafe:` block) is a checked filter from standard input to the
canonical text of the response on standard output; its exit status is
the response's error.

`tests/safe_http_client_diff_test.w` runs in default mode, for x86
and x64, and holds both readers: `http_client.w` reading an
`http_stream` whose connection gets its bytes from a scripted
in-memory transport (`lib/transport.w`), and the checked reader. For
every input it reads the response three ways and requires one
canonical text of each: as the answer to a GET (`http_client.w` with
the bytes arriving all at once, one at a time and in pieces of 1 to
23 bytes, and with the body taken 1 to 7 bytes at a time;
`http_parse_response`; an `http_response_reader` fed one byte at a
time and in steps of 2 to 62), as the answer to a HEAD (the same
readers), and under a cap on the body that the input picks between
nothing and one byte more than its body (`http_stream_collect`, at
once and in pieces; `http_parse_response`; a reader whose body is
drained after every step). Where `http_client.w` was given one byte
at a time, the number of bytes it took from the transport must be
the checked readers' `consumed`. What the two make of a redirect
(whether there is a Location, the decision when no redirect was
followed, when five were and when the caller follows none, whether
the next request becomes a GET, and the Location's bytes) is
compared as a second text, and the keep-alive flag the shared reader
computes must be what `http_response_keep_alive` says of the stored
fields. The unchecked reader is also run with a transport that fails
at a byte of the input, with a timeout and with an I/O error, and
must report 5 and 7 (or, for an I/O error before the first byte, a
connection that gave nothing). It covers every corpus input, also
against its entry; every prefix of every input; every single-bit
flip of every input; every byte replaced by each of NUL, LF, CR,
space, colon, DEL, 0x80 and 0xFF, removed, and doubled; protocol
tokens (line endings, status lines, header lines, sizes) inserted at
random places, 80 variants per input; every status from 000 to 999
in three responses; every combination of five statuses, two
versions, nine `Transfer-Encoding` values, six `Content-Length`
values, five `Connection` values and two bodies; 30 Content-Length
values, each in two responses against five bodies, and 31 chunk
sizes against six tails (zero, small, at and past each cap, past 32
and 64 bits, signed, spaced, hex, empty, cut by a NUL byte); lines
of 8190 to 8194 bytes and longer in each place a line can be, header
blocks of 98 to 150 lines and of 65,530 to 70,000 bytes, in the
response and in an interim response before it, trailer blocks
likewise, and up to seven interim responses; 1,500 random pairs of
corpus inputs joined; 3,000 random sequences of the tokens; and
bodies of up to 300,000 bytes in the three framings, whole, cut, and
under caps below, at and above their size: 197,090 inputs and
2,845,468 compared readings, all equal, on both targets. It also
compiles the checked tool under `--safe` and pipes responses through
it.

Before any of this, the old `http_client.w` and the new one were run
over 207,260 inputs made the same ways by a script, each read whole,
one byte at a time, in pieces, as the answer to a HEAD, with the body
taken five bytes at a time, and with a timeout and an I/O error
injected at a position derived from the input. Every canonical text,
error code, connection error, count of bytes taken from the
transport and sequence of read sizes was the same, on x64 and on
x86, and the two targets agreed with each other (62,248 responses
read, 121,049 failing with 8, 7,874 with 9, 9,301 with 11, 6,788
with 12). Neither reader crashed.

Thirteen deliberate faults were tried, and the differential test
failed with each. Six were in the checked module alone (a body span
short by a byte, a header value starting a byte late, `consumed` one
too high from `http_parse_response` and from the reader, drained
bytes not counted against the cap, the Location looked up under the
wrong name); the fixture caught all six. Five were in the shared
reader (five interim responses allowed, a status under 100 accepted,
a body read after a 304, two `Content-Length` lines accepted, the
keep-alive flag left on for a body to the end of the connection); the
fixture caught all five, and of the existing tests
`libs/standard/web/http_client_test.w` failed with one of them (the
status) and `http_limits_test.w` with none. Two were in
`http_client.w`'s own loop, where only the differential test and the
existing tests can see them (the cap of `http_stream_collect` off by
one, a Set-Cookie field dropped): `http_client_test.w` failed with
the second.

The fixture has three `unsafe:` blocks (its string literals, entry 6,
and the debug allocator's live count twice, entry 11) and the corpus
three (its string literals).

**Cost.** Instructions executed (valgrind) by the checked tool and by
the same filter over `http_client.w`, each reading the response on
standard input and printing its status and the size of its body:

| Input | x64 unchecked | x64 checked | Ratio | x86 unchecked | x86 checked | Ratio |
|---|---:|---:|---:|---:|---:|---:|
| 1 MiB by Content-Length, 13 header lines (1,049,080 bytes) | 19.7 M | 54.8 M | 2.78 | 28.3 M | 58.0 M | 2.05 |
| 1 MiB in chunks of 4096 bytes (1,051,136 bytes) | 20.1 M | 55.2 M | 2.75 | 28.7 M | 58.4 M | 2.04 |
| 1 MiB to the end of the connection (1,049,050 bytes) | 19.7 M | 54.8 M | 2.78 | 28.3 M | 58.0 M | 2.05 |
| 99 header lines, six of them Set-Cookie, and 1,200 bytes (8,701 bytes) | 1,178,403 | 1,375,618 | 1.17 | 1,362,156 | 1,446,396 | 1.06 |
| a JSON answer of 1,200 bytes, 13 header lines (1,701 bytes) | 277,089 | 331,599 | 1.20 | 315,971 | 361,635 | 1.14 |
| a 302 with a Location (81 bytes) | 162,753 | 190,190 | 1.17 | 177,330 | 212,530 | 1.20 |

A body is where the ratio is, as for requests. The checked reader
appends each span to its body a byte at a time (27 instructions a
byte) and `http_response_reader_take` copies the body again (25 a
byte; entries 24 and 35): 54.5 M of the 54.8 M. The unchecked filter
copies each span twice with `mem_copy`-style loops at 5 instructions
a byte (out of the connection's buffer and into the gathered body),
and its scripted transport, which stands in for the socket, copies
each byte once more at 8: without that stand-in the unchecked side
would be about 11.3 M and the ratio about 4.8. A head costs little
more checked than unchecked. Looking a field up is another matter:
`http_parsed_header` scans the header lines, because there is no
checked map to put them in (entry 15), so writing the canonical text
of the 99-line response, which sorts the names and looks each one
up, takes the checked tool 15.6 M instructions and the unchecked
filter, which reads its map, 1.6 M.

The unchecked reader got faster where it reads lines. A program that
reads one response through `http_read_head`,
`http_stream_set_framing` and `http_stream_read`, before and after:

| Input | x64 before | x64 after | x86 before | x86 after |
|---|---:|---:|---:|---:|
| 1 MiB by Content-Length | 19.69 M | 19.69 M | 25.12 M | 25.10 M |
| 1 MiB in chunks of 4096 bytes | 20.32 M | 20.01 M | 25.83 M | 25.45 M |
| 1 MiB to the end of the connection | 19.68 M | 19.68 M | 25.11 M | 25.09 M |
| 99 header lines and 1,200 bytes | 1,820,785 | 1,045,953 | 2,134,364 | 1,192,786 |
| a JSON answer of 1,200 bytes | 306,235 | 254,948 | 348,861 | 285,917 |
| a 302 with a Location | 165,565 | 154,550 | 181,399 | 168,168 |

The old reader called `connection_context_read_byte` for every byte
of a head and of a chunk-size line and appended it to a string
builder, then copied the name and the value of each field apart; the
shared reader scans the connection's buffer in place. A body was
already copied span by span, and still is.

What changed besides speed is listed under "Findings outside the
checker": `http_read_head` takes the reader's state, the deadline of
a checked transport is consulted at other moments, and five internal
functions are gone.

## How checked and unchecked code mix

These are the rules as the compiler enforces them today, each confirmed
with a small program during the port.

1. Under `--safe` every function in a source the checker does not trust
   is checked. A raw pointer in a signature is rejected: `safe:
   unsupported type or reference-bearing aggregate`.
2. Checked types are checked without the flag too, and the checking
   spreads. A function that calls a callee with checked parameters, or
   holds a local of a struct with a checked field, is checked itself,
   and then its own raw-pointer parameters are rejected with the same
   diagnostic. An unchecked function therefore cannot call a checked
   contract directly, in any mode.
3. Only an audited source bridges the two: a file pinned in
   `compiler/safe_runtime.w`, or a module imported with an attestation
   (`import m unsafe "<sha256>"`). The trust covers that file alone, not
   what it imports.
4. A program that contains any checked type cannot be compiled with
   `--streaming` (`checked pointers require the retained frontend`) or
   `--bounds=off` (`safe: checked pointers require bounds checks`), and
   is rejected for `arm64_android` and `arm64_ios` (`safe: only Linux
   x86, x64 and arm64, win64, arm64_darwin and wasm targets are
   supported`). An attested import also turns on the allocator
   provenance registry for the whole program.
5. A contract-annotated module compiles and behaves the same with and
   without `--safe`: both fixtures above are built and run both ways by
   their test targets, and `safe_opt_diff_test` compares the builds.

Rule 2 is what decides the shape of a port. A module with unchecked
callers cannot simply gain contracts on its existing functions: every
caller would become checked.

### One source, two instantiations

The pattern the ports use, for a library that serves checked and
unchecked programs:

- The code that interprets untrusted bytes is written once, as generic
  functions over the byte sequence: `int frame_header_end[T](T bytes,
  int length, int start)`. It touches `bytes` only by indexing, masks
  each byte with `& 255` (a `byte` and a `char` are signed), and in
  the framing and JSON ports takes and returns scalars. It declares no
  raw pointer types, globals, named constants or string literals,
  because checked code has none of those (entries 1, 5 and 6).
- The existing module instantiates it with `char*`. Nothing about that
  module's API, targets or front end changes, so it still builds with
  the seed, with `--streaming`, and for `arm64_android`.
- A new `*_checked.w` module instantiates it with `ref byte[]` and
  supplies checked storage and I/O. Under `--safe` each index is
  bounds-checked, so a parser bug that would read past the buffer traps
  instead (exit status 255 in the experiment that confirmed it).

A decoder with state does not have to return scalars only. The DEFLATE
port passes its state as one more type parameter: a record of integers
and fixed arrays, which is `inflate_state*` in the unchecked
instantiation and `refmut inflate_state*` in the checked one. The
shared source reads and writes its fields without naming either type.
The record must be pointer-free, and its tables must be fields of the
record that owns them: a fixed-array field cannot be handed on to a
generic helper in checked code (entry 23).

What the pattern buys: the parsing logic exists once, the checked
instantiation is the same text the unchecked API runs, and a
differential test over both is cheap to write. What it costs: a parser
that produces two values encodes them in one integer, is called twice,
or takes its out-parameter as a second type parameter (entry 7); and
storage and I/O are written twice, once per world.

### The attested façade, and why it was not used

The alternative keeps one implementation with checked contracts and
puts an attested module in front of it that offers the old raw API. It
was prototyped for `lib/framing.w` and works, but was rejected for both
modules:

- `tools/wexec_main.w`, the build executor, imports `lib/framing.w`
  through `lib/json_rpc.w` and is compiled for `arm64_android`
  (`wexec_android`, `android_build_tools_compile_test`). Checked types
  are rejected for that target (rule 4).
- `structures/json.w` is compiled by the seed with the streaming front
  end, which rejects checked types (rule 4).
- The attested file cannot import an unchecked helper such as
  `lib/mem.w` (rule 3), and legacy callers that relied on the old
  module's transitive imports stop compiling.

It remains the right tool where a module has no unchecked callers on
unsupported targets and wants a single implementation.

## Arguments for checked programs

A checked program reads its arguments through `lib/safe_args.w`. The
module defines `main`, copies the argument vector into a
`WOwnedBuffer[WByteString]`, and lends it to the function the program
defines, `int safe_main(ref WArgs* args)`. The rules for users are in
`docs/projects/safe_mode.md` ("Command-line arguments") and the
soundness argument in `docs/projects/safe_mode_contracts.md` ("Audited
process entry").

`tests/safe_args_tool.w` is the checked command-line tool
that shows it working: 138 lines, no `unsafe:` block, four subcommands.
`sum` and `echo` use only the arguments, `json` passes each argument to
`structures/json_checked.w`, and `frames` reads Content-Length messages
from standard input through `lib/framing_checked.w`. `safe_args_test`
compiles it with `--safe` and asserts its output for 14 argument
vectors; `safe_args_runtime_test` builds it for every supported target.

The mechanism needed one pin in `compiler/safe_runtime.w` and two rules
in `compiler/safe.w`, both in `safe_check_finish`:

- A function declared in an audited source and defined by the program
  must have the declared contract (`safe: definition disagrees with its
  audited declaration`). Without it, `int safe_main(own WArgs* args)`
  compiled and released the arguments twice.
- `main` cannot take or return a checked pointer (`safe: main cannot
  take or return checked pointers`). This closes a hole that predates
  the unit: `int main(own WByteString* text)` compiled under `--safe`
  with no `unsafe:` and released the address the startup code passed.

Two other designs were tried or considered and not used. An accessor
that checked code calls (`safe_args()`) needs the startup code to save
`argc` and `argv`, which means editing `lib/lib.w` and each target's
startup shim, all pinned, plus an allowlist entry. An attested module
(`import lib.safe_args unsafe "<sha256>"`) needs no pin, but its
`main(int, int)` takes only scalars and is therefore callable from
checked code with any address, and the import turns on the allocator
provenance registry.

## Checked share

`bin/wsafe_share` (`tools/wsafe_share.w`; build it with `./wbuild
wsafe_share`) reports how much of the tree is compiled under `--safe`.
`./wbuild safe_share` runs it, and is part of `tests`. On this tree it
prints, under a `### Checked share` heading:

| Sources | Files | Code lines | `unsafe:` blocks | Per 1000 lines |
|---|---:|---:|---:|---:|
| Libraries and tools | 26 | 5029 | 0 | 0.0 |
| Tests and fixtures | 48 | 8738 | 89 | 10.2 |
| All | 74 | 13767 | 89 | 6.5 |

36 build targets compile or check 110 roots under `--safe`. Not counted,
because the checker trusts them: 59 audited runtime files and 2 attested
modules.

`--files` adds a row per counted file with one target that checks it.
The output is Markdown and short enough for a CI job summary: a job
that runs `./wbuild wsafe_share` and then `bin/wsafe_share --files >>
"$GITHUB_STEP_SUMMARY"` publishes it. That workflow step is not in
`.github/workflows/ci.yml` yet.

What the numbers mean:

- A source is counted when some build target has a step that runs the
  compiler with `--safe`, to compile or to `check`, on a root whose
  import closure (`bin/wv2 deps`) contains it. A step marked
  `expect_fail` is a rejection fixture and is skipped.
- Sources the checker trusts are not counted: the audited runtime pinned
  in `compiler/safe_runtime.w`, and modules a program imports with an
  attestation.
- Code lines are lines that are neither blank nor comments. An `unsafe:`
  block is a code line that begins with `unsafe:`.
- "Tests and fixtures" are sources under a `tests/` directory or named
  `*_test.w` or `*_fixture.w`; everything else is "Libraries and tools".

What it does not see: a compile that a test program starts itself (the
`safe_*_test` drivers write and compile several hundred generated
sources, and `safe_opt_diff_test` recompiles every runtime fixture),
because those are not manifest steps; and checked types compiled
without the flag.

The row to move is "Libraries and tools". It holds twenty-six files: the
framing, JSON, DEFLATE, zlib, PNG, JPEG, bzip2, xz, HTTP request and
HTTP response sources and their checked readers described above, the shared CRC-32,
Adler-32 and SHA-256 loops, `graphics/image/image_codes.w` and
`lib/safe.w`. With
framing and JSON alone it was 5 files and 483 code lines, with DEFLATE
7 files and 900, with PNG 14 files and 1437, with JPEG 16 files and
2009, with bzip2 18 files and 2567, with xz 21 files and 3727, and
with HTTP requests 24 files and 4572.
On the
tree before this work the same report gave
1 file and 11 code lines for that row (`lib/safe.w` alone), and 22
files, 1512 code lines and 39 `unsafe:` blocks (25.8 per thousand)
overall.

## Friction log

Each entry: what was wanted, the diagnostic, the workaround used, and
the issue that owns it. "new" means none of #697, #698, #699 or #712
covers it.

1. **A raw pointer in a checked signature.** Wanted: keep `char*`
   parameters on a module's existing functions while checking their
   bodies. `safe: unsupported type or reference-bearing aggregate`.
   Workaround: the generic instantiation pattern above. Owner: #698.
2. **Unchecked callers of a checked contract.** Wanted: call
   `int length_of(ref byte[] bytes)` from a function that also takes a
   `char*`. Same diagnostic, reported at the caller's raw parameter,
   with or without `--safe`. Workaround: none inside one function; only
   an audited source can sit between the two. Owner: #698.
3. **Checked types limit the whole program.** Wanted: one framing
   implementation for every importer. `checked pointers require the
   retained frontend` under `--streaming`; `safe: checked pointers
   require bounds checks` under `--bounds=off`; `safe: only Linux x86,
   x64 and arm64, win64, arm64_darwin and wasm targets are supported`
   for `arm64_android` and `arm64_ios`. Workaround: keep the unchecked
   module free of checked types. Owner: #712 for the targets; new for
   the streaming front end, which goes away when the seed stops
   compiling with it.
4. **Trust stops at the audited file.** Wanted: an attested module that
   calls `mem_copy`. Importing `lib/mem.w` from it fails under `--safe`
   with entry 1's diagnostic, reported at `lib/mem.w:39:21`.
   Workaround: copy the loop into the attested file. Owner: #698.
5. **No named constants.** Wanted: `const int
   frame_default_max_body_bytes = 67108864` and an `enum` of error codes
   in checked code. `safe: global
   storage is not supported` for the constant; `safe: global and
   function values are not supported` at a use of an enum member.
   Workaround: a function per constant (`frame_default_body_limit()`).
   Owner: new.
6. **No checked byte-string literal.** Wanted: pass `"Content-Length"`
   to a `ref byte[]` parameter. `function 'first' argument 1 has
   incompatible checked slice types: expected 'ref byte[]', got 'string
   value'`; `b"..."` does not exist (`Cannot find symbol: 'b'`).
   Workaround in library code: compare byte by byte against character
   constants (`frame_length_name_char`, `json_word_char`). Workaround in
   tests: one `unsafe:` block around a function that indexes a literal.
   Owner: #697.
7. **Out-parameters in shared code.** Wanted: a parser that returns a
   position and a value, written once for both instantiations. An
   out-parameter is `int*` in one and `refmut int*` in the other, so it
   needs a type parameter of its own (`int scan[T, O](T bytes, int at,
   O out)`), and the checked caller must bind the reference to a typed
   local first: passing `&value` directly infers a raw pointer and fails
   with `safe: an address must initialize a checked reference`. This was
   found after the two ports, which use scalar encodings and a second
   call instead (`frame_content_length` is called once for the header
   and once for the body length; `json_scan_number` returns `end * 2 +
   is_float`). Owner: new (inference of a checked reference from an
   address argument).
8. **`check --safe` on a library.** Wanted: `bin/wv2 check --safe
   lib/framing_checked.w`. `safe: main requires a checked
   implementation`, reported at `lib/lib.w:1:1` with an excerpt of line
   1 of `lib/framing_checked.w`. `structures/json_checked.w` checks
   clean the same way; the difference is whether the closure imports
   `lib/lib.w` explicitly. Workaround: check a three-line root that
   imports the library and defines `main`. Owner: new (tooling; also in
   `docs/projects/ai_tooling_next_steps.md`).
9. **`unsafe:` cannot fill a checked buffer or return.** Wanted: a test
   helper that copies a literal into a `refmut byte[]`, and an early
   return from inside a block. `safe: unsafe blocks cannot manipulate
   checked pointers`; `safe: unsafe blocks cannot transfer control or
   defer work`. Workaround: a scalar accessor (`wire_char(which,
   index)`) whose `unsafe:` block assigns a local. Owner: #698.
10. **No audited descriptor lifecycle.** Wanted: `pipe`, `open` and
    `close` in a checked test or tool. `safe: runtime call has no
    audited ownership contract`. `lib/safe_foreign.w` reads and writes a
    descriptor but nothing creates or closes one, so `frame_stream`
    takes a descriptor number and leaves closing to the caller.
    Workaround: `unsafe:` blocks in the fixture. Owner: #698.
11. **Diagnostics and assertions are raw runtime calls.** Wanted:
    `lib/assert.w`, `print` and the debug allocator's counters in a
    checked test. `safe: runtime call has no audited ownership contract`
    for `assert_equal`; `safe: unsupported expression operation` for
    `print("...")`. A checked test cannot use `lib/testing.w`; the
    fixtures return a numbered exit status instead. Workaround: exit
    statuses, and `unsafe:` around the allocator counters. Owner: #698
    for the calls; new for a checked test harness.
12. **No bulk operations on audited buffers.** Wanted: read from a
    descriptor into a buffer's spare capacity, drop a consumed prefix,
    append a slice to a `WBuffer[byte]`. `WBuffer` has per-element
    `push`, `pop`, `get` and `set`, `clear`, and whole-buffer views, and
    `foreign_read` needs a `refmut byte[]` of existing elements.
    Workaround: `frame_stream_fill` reads into a 4,096-byte stack array
    and pushes byte by byte, and compacts by copying through
    `buffer_view_mut` and popping the tail. Owner: #697.
13. **`byte` is signed.** Wanted: compare input bytes with values above
    127. A `byte` read through a slice sign-extends (0xC3 reads as -61).
    No diagnostic; the JSON fixture failed until every read was masked.
    Workaround: `& 255` at each read (three places in
    `structures/json_checked.w`, and throughout the scanners). Owner:
    new.
14. **No recursive owned types.** Wanted: a checked `json_value` whose
    array and object variants own child values. A struct with an
    `optown node* next` field of its own type is rejected: `safe:
    checked pointers in aggregates require one named shared-reference
    group`; `docs/projects/safe_mode.md` states that recursive
    ownership type cycles are not supported. Workaround: none; the tree
    stays unchecked and checked programs get a cursor over the text.
    Owner: #697.
15. **No checked map that owns its values.** Wanted: a string-keyed map
    from member name to owned child value, for JSON objects. `WMap`
    and `WKeyedMap` values must be sized and pointer-free (`WKeyedMap`
    can own its keys, `WMap` keys are integral). Workaround: none;
    `json_object_member` scans the text for a key. Owner: #697.
16. **Scanning needs a terminator the type does not carry.** Wanted: run
    the shared scanners, written for NUL-terminated `char*`, on a
    `ref byte[]` whose length is known. The scanners stop at a 0 byte,
    so the checked reader requires one at the end of the view
    (`json_text_terminated`) and a caller copies its text to add it. A
    view without one traps in the bounds check instead of reading on.
    Workaround: the copy. Owner: new (the shared scanners follow the
    unchecked API, which has a terminator and no length).

17. **A checked tool has no text of its own.** Wanted: compare an
    argument with `"sum"` and print a usage line. Entries 6 and 11
    together leave a checked program without literals or `print`: the
    tool compares command names byte by byte (`word_is(command, 's',
    'u', 'm', 0, 0, 0)`), prints with `put_char`, and reports misuse by
    exit status alone. Workaround: as described. Owner: #697 for the
    literal; #698 for output.
18. **The environment is not readable.** Wanted: `getenv` in a checked
    tool. `lib/safe_args.w` lends the arguments only. Workaround: none
    without `unsafe:`. Owner: new (the same module can lend a second
    buffer once the entry contract carries it).
19. **`check --safe` accepts a program with no `safe_main`.** A program
    that imports `lib.safe_args` and defines no `safe_main` checks
    clean and fails only when compiled (`function 'safe_main' is
    declared but never defined`). Owner: new (tooling).

20. **`check` probes a generic over a record with `int`.** Wanted:
    `bin/wv2 check` clean on a shared source whose generics take a
    record as a type parameter. `check` instantiates every generic that
    nothing in the checked root uses with `int` for each type parameter,
    and reports `member 'byte_pos' on non-struct type 'int'` (W0019) for
    the body. A generic called only from
    another generic's body counted as unused; that part is fixed
    (`compiler/compiler.w` compiles the instantiated bodies before
    probing the rest, `tests/check_generic_nested_fixture.w`). What
    remains: `check` of a `*_scan.w` file on its own, and of any root
    that imports one without instantiating all of its record generics.
    Workaround: every such generic in a shared source is used by the
    unchecked module, and a helper only the checked reader needs lives
    in the checked module (`inflate_slide`). Owner: new (tooling; also
    in `docs/projects/ai_tooling_next_steps.md`).
21. **A field cannot be assigned from a call that borrows its record.**
    Wanted: `s.final = inflate_bits(s, input, length, 1)`, and
    `buffer_set[byte](out, last, cast(byte, buffer_get[byte](out, last)
    | bit))`. `safe: conflicting access during call argument
    evaluation` (W0413). The same diagnostic rejects a slice passed
    with its own length, `fill(out, out.length)`, and a record's field
    read as an argument of a call that takes the record,
    `jpeg_symbol(s, data, length, s.dc_table[c])`. Workaround: bind
    the call's result, the length or the field to a local first.
    Owner: new (the two accesses are sequential, not overlapping).
22. **A view cannot be advanced.** Wanted: `rest = rest[written:]` in a
    write loop, and a view of a stack buffer taken once outside a read
    loop. `safe: references cannot be reassigned`; `safe: conflicting
    access while a borrow is live` at the `foreign_read` that refills
    the buffer. Workaround: keep an index and take the view again
    inside the loop. Owner: #697 (checked iteration and cursors).
23. **A record's array field is not a slice.** Wanted: pass `t.first`,
    an `int[16]` field of a `refmut` record, to a generic helper that
    indexes its parameter, as the unchecked instantiation does. `safe:
    checked pointer/slice representation mismatch`. Workaround: the
    helper takes the record and an offset, and the two Huffman tables
    of a block share one record (`count[which * 16 + ...]`). Owner:
    #697.
24. **No bulk growth, and no mutable view, on an owned byte buffer.**
    Extends entry 12. Wanted: decode into the spare capacity of the
    result, or copy a match inside it. `WBuffer[byte]` grows by one
    `buffer_push` (69 instructions on x64); `WByteString` grows by a
    slice (`byte_string_append`, 27 instructions a byte) but has no
    mutable view, so a match cannot read back what was appended.
    Workaround: the checked reader decodes into a stack array that
    holds 32,768 bytes of history and new bytes after them, appends
    the new bytes each time it fills and slides the history down. The
    array is 65,536 bytes for inputs up to 4,096 bytes and 262,144
    above, because W zeroes a stack array on entry. The PNG reader
    meets the same wall twice: the filters need the previous
    scanline, so it reconstructs into two `WBuffer` scanlines that
    swap roles instead of in place, and an interlaced image, whose
    passes scatter their pixels, is built whole in a `WBuffer` filled
    one push per byte and then appended to the result. The xz reader
    cannot use a window at all: an LZMA match may reach back to the
    first byte of the dictionary, and the dictionary is the output.
    It decodes the whole output into a `WBuffer[byte]`, one push per
    byte of growth, and appends it to the result at the end: 96
    instructions a byte that the unchecked decoder, which decodes into
    the block it returns, does not spend. Owner: #697.
25. **Constant tables.** Extends entry 5. Wanted: the 29-entry and
    30-entry tables of RFC 1951 and the fixed Huffman code as data.
    Checked code has no globals, constants or literals to hold them.
    Workaround: arithmetic (`inflate_length_base` and its siblings,
    `inflate_fixed_literal`), which also turned out faster than the
    cached tables. A table that is not a formula has to be rebuilt by
    each caller: the PNG reader fills CRC-32's 256 entries on its
    stack for every decode, about 35,000 instructions, where `crc32.w`
    builds them once per process. Owner: new.
26. **`new` zeroes, and nothing else may allocate a record with
    arrays.** Wanted: allocate the 304-word table record without
    clearing it, since every decode fills what it reads.
    `cast(inflate_tables*, malloc(...))` is warning W0415 in unchecked
    code (the fixed-array fields' descriptors are left unset) and
    unavailable in checked code; `new` clears the record, about 1,900
    instructions for this one. Workaround: the unchecked decoder
    allocates the tables only when a stream has a dynamic block
    (`inflate_step` returns 2 to ask for them). Owner: new.
27. **Bounds-checked indexing is expensive where it is the whole
    loop.** No diagnostic. A checked slice index compiles to 17 to 20
    instructions and a call on failure, so a copy loop is several times
    its unchecked cost (the stored-block row of the DEFLATE cost table
    above). Workaround: fewer indexes (one input read per byte, not per
    bit) and bulk appends. Owner: new (code generation for checked
    indexing; hoisting a range check out of a counted loop).

28. **A checked call takes at most ten arguments.** Wanted: an
    eleventh parameter on `png_line`, which already carries the file,
    two scanlines and the output with their offsets. `safe:
    unsupported type or reference-bearing aggregate`, reported at the
    call; a function of eleven `int` parameters gets the same message,
    so it is the count and not a type. Workaround: an `out_step` of 0
    means "do not convert". Owner: new (the limit, and a diagnostic
    that names it).
29. **`shr` is not available.** Wanted: the logical right shift
    `crc32.w` used, `shr(c, 8)`. `safe: unsupported expression
    operation`. Workaround: `(c >> 8) & 0xffffff`, an arithmetic shift
    and a mask, in the shared loop both builds run. Owner: new.

30. **`lib/fmath.w` is not checked code.** Wanted: `fcos` in the
    checked JPEG reader, to compute the inverse DCT's basis as
    `jpeg.w` does. Importing `lib/fmath.w` under `--safe` is rejected
    whether or not anything is called: `safe: unsupported type or
    reference-bearing aggregate` (W0413) at `lib/fmath.w:18`, the
    `int32* p = cast(int32*, &f)` of `float_bits`, which `fcos` uses
    for its range reduction. Workaround: the 64 values as `float32`
    literals in the shared source, with the differential test
    comparing them to the computation. Owner: new (a checked way to
    read a float's bits, after which `lib/fmath.w` could be audited or
    ported; a float32 constant table is entry 25 again).

31. **A record's fixed arrays are bounds checked in the unchecked
    build, and a hot loop cannot always pay for that.** Wanted: the
    bzip2 decoder's tables as fixed-array fields of its state record,
    as in the DEFLATE, PNG and JPEG ports. No diagnostic; the
    unchecked decoder became 1.25 times slower on text and 2.9 times
    on random bytes (6,582 M instructions against 2,240 M on x64),
    where the move-to-front shift is two array accesses per step at
    roughly 17 instructions more each. DEFLATE and JPEG had room to
    win that back in the algorithm; a move-to-front shift has none.
    Workaround: the tables are a caller-owned sequence passed as a type
    parameter, unchecked in `bzip2.w` as they were and slice-checked
    under `--safe`. The price is precision: an index is checked against
    the whole workspace, not against its own table. Owner: new (the
    cost of indexing a fixed-array field; the same code generation
    question as entry 27).
32. **An owned field cannot be replaced through `refmut`.** Wanted:
    `reader.input = input` in `bzip2_reader_feed(refmut bzip2_reader*
    reader, ...)`, to swap in a buffer holding the unread tail and the
    new bytes. `safe: checked field replacement requires a stable
    unique owner path` (W0413). Workaround: change the field's value in
    place. A byte string cannot drop its front either (entry 24), so
    the tail is copied out, the string cleared, and the tail copied
    back. Owner: new.
33. **A generic over a record consumes an owner.** Wanted:
    `bzip2_begin(state, max_output)` with `own bzip2_state* state`,
    then `new bzip2_reader(state, ...)`. The type parameter is
    instantiated with the owner type, so the call moves `state`:
    `safe: use of uninitialized or moved value` (W0413) at the next
    use. Workaround: a one-line non-generic function taking `refmut
    bzip2_state*`, which the call borrows for. Owner: new (inferring a
    borrow for a type parameter that is only indexed and assigned
    through).
34. **`rotr` is not available.** Extends entry 29. Wanted: SHA-256's
    rotations as `lib/sha256.w` writes them, `rotr(x, 7)`. `safe:
    unsupported expression operation`. Workaround: `sha256_scan.w`
    keeps its words in `uint32` locals, where `>>` is a logical shift
    and a store truncates, and writes a rotation as `(x >> n) | (x <<
    (32 - n))`: three operations where the intrinsic is one
    instruction. An `.xz` stream of text with a SHA-256 check costs
    the unchecked x64 build 2% more than it did over `lib/sha256.w`
    (the xz record's second table), while every other part of that
    decode got cheaper. Owner: new (the shift and rotate intrinsics
    are pure functions of two integers; the checker could accept them
    as it accepts `>>`).
35. **A reader cannot hand out what it gathered.** Extends entry 32.
    Wanted: `http_request_reader_take(refmut http_request_reader*
    reader)` moving the reader's text, marks and body into the request
    it returns and putting empty ones in their place. A field of a
    record reached through `refmut` can neither be moved out nor
    replaced. Workaround: `take` copies the three into new owners and
    clears the reader's. For a body that is a second pass over every
    byte, 27 instructions each, after the pass that gathered it; the
    two are most of the 3.8 ratio of the HTTP record's large-body
    rows. Owner: new (a swap of an owned field with a fresh owner
    through `refmut` would cover this and entry 32).
36. **Two modules over one shared source.** Extends entry 20. Wanted:
    one `http_scan.w` for the request reader and the response reader.
    `check` of any root that imports a shared source reports every
    record generic that root does not instantiate, so a generic that
    only requests use cannot be in a file the client imports.
    Workaround: the split is by importer, not by subject:
    `http_scan.w` holds only generics that every importer uses, and
    `http_server_scan.w` those of the request reader. Owner: new
    (tooling, with entry 20).
37. **A fixture's allocations are system calls.** Wanted: the runtime
    fixture reading every prefix and every bit flip of its corpus, as
    the decoder fixtures do. The fixtures run under `W_DEBUG_ALLOC=1`
    for their leak check, where every allocation is an `mmap` and
    every release an `munmap`; a decoder allocates a few times per
    input, but a request is a dozen small owners, and the first
    fixture spent 37 seconds on x86, nearly all of it in the kernel.
    Workaround: the fixture compares canonical texts without
    allocating, cuts and flips fewer inputs (3.8 seconds), and leaves
    the exhaustive variants to the differential test, which runs
    without the debug allocator. Owner: new (a leak count that does
    not need the guarded allocator).
38. **A checked client cannot follow a redirect.** Wanted: the
    checked response reader handing its caller the URL of the next
    request. The Location is a reference to resolve against the
    request's URL, and `libs/standard/web/urlparse.w` (`url_parse`,
    `url_resolve`) is raw-pointer code over C strings, which a
    program compiled under `--safe` cannot import (entry 1's
    diagnostic). Workaround: the decision is checked code
    (`http_parsed_redirect`, the rule `http_open` runs) and the
    Location is handed out as bytes; resolving it stays with
    unchecked callers. Owner: the port of `urlparse.w`, the next
    parser of untrusted input on this path.

## Findings outside the checker

- **`Content-Length` caps below 10.** The overflow guard in the
  framing parser, `if (value > (limit - digit) / 10)`, accepts a
  one-digit length above a cap smaller than 10: with a body cap of 5,
  `Content-Length: 6` is accepted. The original `lib/framing.w` and the
  shared parser behave identically here (the port preserved it), and no
  caller sets a cap that small. Fixing it is a behaviour change and was
  left alone; the fixtures use caps of 11 and above.
- **`inflate.w` keeps no process-lifetime caches.** Its five parsed
  tables and two fixed Huffman tables were allocated on first use and
  never freed; they are gone, so a leak check no longer has to release
  them, and a first call from two threads no longer races to build
  them.
- **The `inflate_corpus` benchmark's C twin** (`tests/bench/c/
  inflate_corpus.c`) is a port of the decoder as it was before this
  work. It still decodes the same way (canonical codes, a bit at a
  time), but it is no longer a line-for-line twin.
- **`crc32_update` with a seed wider than 32 bits.** On x64 the old
  loop shifted the whole 64-bit word with `shr`, so a `crc` argument
  with bits above bit 31 set (not something `crc32_update` or
  `crc32_of` returns) leaked them into the result. The shared loop
  masks after each shift and drops them on the first byte. Results for
  seeds in range are unchanged (`compress_crc32_test`, and every PNG,
  gzip and zip test).
- **`png.w`'s helper functions changed shape.** `png_unfilter`,
  `png_sample` and `png_chunk_is` now take the sequence and an offset
  (they are `png_scan.w`'s generics); `png_paeth`, `png_adam7_start`,
  `png_adam7_step`, `png_pass_size` and `png_sample_to_8` keep their
  signatures. Nothing outside `png.w` called the three that changed.
- **`jpeg.w` decodes to different pixels on x86 and x64.** Its
  inverse DCT basis comes from `lib/fmath.w`'s `fcos`, whose x86 build
  (x87 arithmetic) returns values up to 126 units in the last place
  away from the x64 build's for 27 of the 64 entries, and the x87 sums
  and color conversion round differently as well. The two builds of
  the old decoder already disagreed (different pixels for each of the
  five files of the cost table above); `graphics/image/jpeg_test.w`
  compares with its goldens within 2. Neither build's basis is the
  correctly rounded cosines.
  The port keeps each target's pixels exactly as they were (same pixel
  hashes before and after on five 900 by 600 and larger files and the
  seeds, on both targets).
- **`jpeg.w`'s internals are gone.** `jpeg_decoder`, `jpeg_huffman`,
  `jpeg_component` and the functions over them (`jpeg_decoder_new`,
  `jpeg_scan`, `jpeg_block`, ...) were replaced by `jpeg_state` and
  `jpeg_scan.w`'s generics, several under the same names with other
  parameters. Nothing outside `jpeg.w` used them.
- **`lib/memory_freelist.w` never merges freed blocks.** A program
  that keeps allocating and freeing large blocks of different sizes
  grows its heap without bound: small requests are carved out of the
  freed large blocks, which then no longer fit the next large request.
  An early version of the bzip2 differential test reached 22 GB of
  `brk` on x64 (after which `fork` failed with ENOMEM) and ran out of
  address space on x86: the decoder then allocated 7.2 MB per level 9
  stream, as the old `bzip2.w` did, and a damaged stream can ask
  either decoder for megabytes of output. The test now
  caps the output of the streams it damages and starts its subprocess
  first, and still ends with a heap of 1.7 GB on x64 and 0.9 GB on
  x86, nearly all of it never touched. Not fixed here.
- **A damaged bzip2 stream can ask for megabytes before it fails.** A
  changed run length is only caught by the block's CRC, after the
  block's bytes have been produced: a few dozen bytes of input can
  make `bzip2_decompress` (old and new) write hundreds of megabytes
  first. `max_output` is the guard and callers reading untrusted input
  should pass it.
- **A cap equal to the output's length can fail.** When the input goes
  on after its last good stream with a broken one, that stream's bytes
  exceed the cap before its error would have had it ignored, and
  `bzip2_decompress` returns `BZIP2_ERR_TOO_LARGE`. The old decoder
  behaves the same way; the port preserved it.
- **`bzip2.w`'s internals are gone.** The fields of
  `bzip2_decompressor` other than its buffers moved into
  `bzip2_state` (`d.s`), the `bz_*` decoding functions became
  `bzip2_scan.w`'s `bzip2_*` generics, and `bzip2_crc_table_new` and
  `bzip2_crc_run` no longer exist. Nothing outside `bzip2.w` used
  them.
- **Under a cap, `xz_decompress` drops a later stream that does not
  fit.** With two streams that decode to `hello ` and `world` and
  `max_output` between 6 and 10, the result is `hello ` and success:
  the second stream fails with "too large", and a failure after one
  good stream is treated as trailing bytes to ignore. Only a cap the
  first stream exceeds is reported as `XZ_ERR_TOO_LARGE`. The old
  decoder behaves the same way and the port preserved it (the
  differential test's caps cover it); `bzip2.w` reports the error in
  the same situation. A caller that passes a cap and must know whether
  it got everything cannot tell from the result.
- **`xz.w` reserved what a `.lzma` header declares.** The old decoder
  asked the allocator for the header's uncompressed size (up to the
  cap, or up to 2 GB without one) before decoding a byte, so a
  13-byte input could request gigabytes. The new one grows the output
  as bytes are decoded, by doubling, for both formats; the declared
  size is only a limit. Results are unchanged.
- **`xz.w`'s internals are gone.** `xz_dec`, the `XZP_*` and
  `XZ_MODE_*` constants and the `xz_*`/`xzr_*` functions over raw
  pointers were replaced by `xz_state` and `xz_scan.w`'s generics,
  several under the same names with other parameters, and `xz.w` no
  longer imports `lib/mem.w`, `libs/extras/compress/crc32.w` or
  `libs/standard/crypto/sha2.w`. Its importers
  (`libs/standard/compression/xz_test.w` and `tools/wvm_image.w`) use
  only the three decompress functions, the error constants and
  `xz_error_string`, and build unchanged. A block with a SHA-256
  check no longer leaves `lib/sha256.w`'s constant table allocated
  behind it: the CRC and SHA tables a stream uses are built in the
  workspace of the call that decodes it.
- **The x86 heap and many large decodes.** The freelist finding above
  shaped the xz differential test too: decoding every prefix of an
  input whose damaged forms produce megabytes ran x86 out of address
  space (a peak of 3.19 GB), in the old decoder as in the new. The
  test caps the output of damaged inputs at 20,000 bytes where the
  original output is larger, and ends at 255 MB on x86 and 641 MB on
  x64.
- **`server_read_request` allocated what a request announced.** The
  old reader called `malloc` with the Content-Length (up to 1 GiB)
  and with each chunk's size (up to 8 MiB) before reading a byte of
  the body. A client could make a server reserve a gigabyte per
  connection with a 60-byte request. On x86 it was a crash: three
  requests on one connection announcing 1,033,741,825, 1,072,741,825
  and 1,071,741,825 bytes and then closing end the old reader with a
  segmentation fault inside the allocator (`malloc_bin_push`), and
  five or six of the 171,357 comparison inputs did the same,
  depending on the run. The new reader
  appends body bytes to the request as they arrive, so memory follows
  what was sent. `test_announced_gigabytes_cost_nothing` in
  `tests/safe_http_server_diff_test.w` reads twelve such requests in
  one process on both targets. The allocator fault itself was not
  investigated further.
- **A NUL byte ends a line's text.** The old reader handled each line
  as a C string, so `GET / HTTP/1.1\0 and more` is a valid request
  line, a header value, a Content-Length and a chunk size stop at a
  NUL byte, and `Transfer-Encoding: chunked \0gzip` is chunked. The
  port preserved this (`http_scan_text_end`; corpus inputs 31 to 35 pin
  it) rather than change what `http_server.w` accepts in the same
  commit. A server that forwards the raw header bytes elsewhere would
  disagree with this reader about them; nothing in the tree does.
  Refusing a NUL byte in a head with 102 would be the fix.
- **Header values are not validated.** A value may hold a bare CR,
  control bytes and bytes above 0x7F (corpus input "control bytes
  inside a value"); only the name is checked against the token
  characters. Preserved.
- **The deadline is checked less often.** With a checked transport
  `connection_context_fill` checks the task's deadline and
  cancellation on every call, and the old reader called it for every
  byte of a head. The new reader calls it once before the first byte
  of a request and again each time it has used every buffered byte. A
  deadline that passes while buffered bytes are being parsed is
  noticed at the next refill, or not at all when the request is
  complete in the buffer; before, it failed the request with 408.
- **A one-byte leak is gone.** `server_read_request` replaced
  `req.body`, an allocated empty string, with the body it had read
  without freeing the empty string. It is freed now.
- **`http_server.w`'s parsing internals are gone.**
  `server_parse_request_line`, `server_read_headers`,
  `server_consume_trailers`, `server_read_chunked_body` and
  `server_read_length_body` were replaced by `request_scan_step`;
  a field is stored with `http_client.w`'s `http_store_field_into`;
  `server_note_read_failure` only maps
  a transport failure now, because an oversized line is reported by
  the reader. Nothing outside `http_server.w` used the removed
  functions (`libs/standard/orm/rest/viewset.w` uses
  `server_split_target`, which stays). `http_server.w` no longer
  calls `http_client.w`'s `http_store_header_into`,
  `http_parse_content_length` or `http_parse_chunk_size`.
- **The sum of a chunked body's sizes cannot be tested with real
  input.** 104 needs more than a gigabyte of chunks. The fixture and
  `test_chunked_total_is_capped` set the state's running total just
  under the cap and feed one more chunk-size line.
- **`http_server_test` exercises little of the reader.** None of the
  eight faults of the HTTP record made it fail; it reads well-formed
  requests over a socket. The request reader's tests are now the
  corpus, the fixture and the differential test.
- **`http_client.w`'s reading internals changed.** `http_read_head(c,
  resp, st)` takes the reader's `http_scan_state*` where it took an
  `int*` for the version digit, which is now `st.minor`;
  `tools/fuzz/harness_http.w`, its one caller outside the module,
  was changed with it. `http_stream` lost `chunk_first` and gained
  `scan` (the reader's state) and `line` (a chunked body's line
  storage). `http_stream_read_length`, `http_stream_read_close`,
  `http_stream_read_chunked`, `http_stream_consume_trailers` and
  `http_trimmed_value` are gone; nothing outside the module used
  them. `http_stream_collect`, `http_stream_read_body`,
  `http_store_field` and `http_store_field_into` are new.
  `http_parse_status_line`, `http_store_header` and
  `http_store_header_into` keep their signatures and results and are
  now wrappers over the shared reader, so the WebSocket client's
  handshake (`websocket.w`) runs it too; the two `store` wrappers
  copy the line first, one allocation each, because the shared
  reader lowercases a name where it stands.
- **The client consults a checked transport's deadline less often.**
  As for requests: the old reader went through
  `connection_context_fill` for every byte of a head and of a
  chunk-size line. The new one calls it before the first byte of a
  head, once at the start of every `http_stream_read`, and each time
  it has used every buffered byte. A total timeout or a cancellation
  that arrives while buffered bytes are being parsed is noticed at
  the next of those moments.
- **What the response reader accepts was preserved, including what a
  stricter one would refuse.** A NUL byte ends a line's text here
  too: `HTTP/1.1 200 OK\0junk` is a status line, and a header value,
  a Content-Length and a chunk size stop at a NUL byte. Any digit is
  accepted after `HTTP/1.`. A response with both `Transfer-Encoding:
  chunked` and a `Content-Length` is read as chunked without an
  error. The header lines of an interim response and the lines of a
  trailer block are counted against the size limits and otherwise
  not looked at (a line with no colon passes), and trailer lines are
  not counted against the 100-line limit. Header values may hold
  control bytes. The corpus pins each of these; refusing them would
  be a change to `http_client.w` to make on its own.
- **The sum of a chunked response body is not capped by the reader.**
  A chunk is at most 8 MiB, but only the caller's cap bounds the
  body: `http_request` passes `max_body_bytes` (64 MiB by default),
  and a stream opened with `http_open` has `max_stream_bytes`, which
  is no cap unless the request sets one or belongs to a client. The
  checked reader always takes a cap from its caller.
- **`http_client_test` sees little of the reader either.** Of the
  seven faults of the HTTP response record that reach `http_client.w`
  it failed with two; `http_limits_test` with none.
- Tooling friction met during the port (`wtest`'s cached import
  failures, `wtest --available` and qemu, the excerpt of entry 8) is in
  `docs/projects/ai_tooling_next_steps.md`.

## Soundness fuzzing findings

`bin/wsafefuzz` ([safe_mode.md, "Soundness fuzzing"](safe_mode.md#soundness-fuzzing))
generates programs in the checked subset and runs every one `--safe`
accepts under the debug allocator and Memcheck. A program that is
accepted and then performs an invalid memory access is a checker bug
(or a bug in an audited runtime file, or in code generation), and it
is recorded here with its minimised reproduction until it is fixed in
`compiler/safe.w`.

None so far. The campaigns of 2026-12-23 (seeds 1 and 2, cases 0 to
7999 each: 16,000 programs generated, 12,595 accepted and run) ended
without a finding. When the nightly campaign reports
one: take the program and its `.log` from the `soundness-fuzz`
artifact, shrink it with `bin/wsafefuzz --out bin/sf --minimize
<file>` (add `--variant N` when the log's compile line has flags: 1 is
`--no-regs --no-inline`, 2 is `--inline`, 3 is the `x86` target), and
add an entry here with the minimised program, the seed and case, what
the three runs did, and whether the fault lies in the checker, in an
audited runtime file or in the generator.

## Porting the next module

1. List the module's importers and the targets and front ends they are
   built for (`bin/wtest why`, `build.base.json`). If any is seed-built,
   streaming, `arm64_android` or `arm64_ios`, the existing file must
   stay free of checked types.
2. Move the byte-reading logic into a `*_scan.w` file as generics over
   the sequence, with scalar results or an out-parameter that is a type
   parameter of its own (entry 7). State that outlives one call goes in
   a pointer-free record passed as a type parameter, with any tables as
   its fixed-array fields, unless a hot loop of the unchecked module
   indexes them: then they are a sequence the caller owns (entry 31).
   Shared code cannot grow a caller's sequence, so a decoder that
   grows its output returns to the caller with the room it needs and
   continues where it stopped (`bzip2_run`, `xz_step`). A parser that
   read from a connection becomes a state machine over the bytes that
   have arrived, which returns to the caller for more
   (`request_scan_step`, `response_scan_step`); reading the socket
   stays in the caller. When two modules share a scan file, a generic
   over a record that only one of them instantiates goes in a file of
   that module's own (entry 36).
   Rewire the existing module onto it and run
   its existing tests unchanged. Make sure the existing module uses
   every generic that takes a record, or `check` of its importers
   reports entry 20. Measure the existing module before and after: it
   now runs the shared source.
3. Write `*_checked.w` with checked storage over the same scanners.
4. Add `tests/safe_<name>_runtime_fixture.w` (a `--safe` program whose
   exit status names the failed check) and
   `tests/safe_<name>_runtime_test.w` (the `# wbuild: step=` lines that
   check, compile and run it; copy `tests/safe_framing_runtime_test.w`).
   List the fixture and the new sources in `tests/safe_opt_diff_test.w`'s
   `deps=`.
5. Add a default-mode differential test where the two instantiations
   can disagree in more than bounds checks. Where the module computes
   in floating point, state the contract per target and test it on
   each: x86 and x64 round differently, and a library function the
   checked side cannot call (entry 30) becomes a table whose values
   are one target's (the JPEG record).
6. Count the `unsafe:` blocks, justify each in a comment, and add the
   friction met here.
