/*
tools/wpack_lib.w: the stage-1 "WPK1" executable-packer container
(reardan/w#802; design: docs/projects/executable_packer.md).

This is a lossless, validated container: wpack_pack compresses a W-emitted
executable's bytes with the in-tree zlib codec (libs/extras/compress) and
frames them with a checksummed header; wpack_unpack validates every field
and returns the byte-identical original, rejecting any corruption. It is
NOT itself a runnable (self-extracting) executable -- that loader stub is
stage 2, specified in the design doc.

Container layout (all multi-byte fields big-endian, matching lib/bytes.w
and the zlib Adler-32 trailer convention):

  offset size field
  0      4    magic           = "WPK1"
  4      4    method          = 0 (zlib); other values reserved/rejected
  8      4    original_length uncompressed size in bytes
  12     4    payload_length  length of the zlib stream that follows
  16     4    payload_crc32   CRC-32 of the payload bytes
  20     4    header_crc32    CRC-32 of header bytes [0, 20)
  24     ...  payload         one RFC-1950 zlib stream of the original

Three independent integrity checks guard a round-trip: the header CRC
(every header field), the payload CRC (the compressed bytes), and the
Adler-32 zlib_decompress validates inside the payload.

Leaf module: nothing in w.w's seed import closure imports it, so it is
free to use current language syntax and does not gate ./wbuild verify.
*/
import lib.lib
import lib.memory
import lib.io
import lib.stream
import lib.file
import lib.result
import lib.bytes
import structures.string
import libs.extras.compress.zlib
import libs.extras.compress.crc32


const int WPACK_METHOD_ZLIB = 0
const int WPACK_HEADER_SIZE = 24

# Error codes, disjoint and ordered to match the validation sequence in
# wpack_unpack (docs/projects/executable_packer.md §2.1).
const int WPACK_ERR_TRUNCATED = 1
const int WPACK_ERR_BAD_MAGIC = 2
const int WPACK_ERR_BAD_HEADER_CRC = 3
const int WPACK_ERR_UNSUPPORTED_METHOD = 4
const int WPACK_ERR_BAD_LENGTH = 5
const int WPACK_ERR_BAD_PAYLOAD_CRC = 6
const int WPACK_ERR_INFLATE = 7
const int WPACK_ERR_LENGTH_MISMATCH = 8


char* wpack_error_string(int code):
	if (code == WPACK_ERR_TRUNCATED): return c"wpack: input shorter than the 24-byte header"
	if (code == WPACK_ERR_BAD_MAGIC): return c"wpack: bad magic (not a WPK1 container)"
	if (code == WPACK_ERR_BAD_HEADER_CRC): return c"wpack: header CRC-32 mismatch (corrupt header)"
	if (code == WPACK_ERR_UNSUPPORTED_METHOD): return c"wpack: unsupported compression method"
	if (code == WPACK_ERR_BAD_LENGTH): return c"wpack: payload length does not match the container size"
	if (code == WPACK_ERR_BAD_PAYLOAD_CRC): return c"wpack: payload CRC-32 mismatch (corrupt payload)"
	if (code == WPACK_ERR_INFLATE): return c"wpack: the compressed payload failed to inflate"
	if (code == WPACK_ERR_LENGTH_MISMATCH): return c"wpack: decompressed size does not match original_length"
	return c"wpack: unknown error"


# A malloc'd byte range the caller owns. Binary-safe: length is explicit,
# so embedded NUL bytes are fine (unlike strlen-measured C strings).
struct wpack_blob:
	char* data
	int length


void wpack_blob_free(wpack_blob* b):
	free(b.data)
	free(b)


# Pack length bytes of data into a WPK1 container at the given deflate
# level (DEFLATE_LEVEL_* in libs/extras/compress/deflate.w). Encoding
# trusted, caller-owned bytes cannot fail, so this returns a plain value.
wpack_blob* wpack_pack(char* data, int length, int level):
	if (length < 0): length = 0
	zlib_result* z = zlib_compress(data, length, level)
	int payload_crc = crc32_of(z.data, z.length)

	char* hdr = cast(char*, malloc(WPACK_HEADER_SIZE))
	hdr[0] = 'W'
	hdr[1] = 'P'
	hdr[2] = 'K'
	hdr[3] = '1'
	store_be32(&hdr[4], WPACK_METHOD_ZLIB)
	store_be32(&hdr[8], length)
	store_be32(&hdr[12], z.length)
	store_be32(&hdr[16], payload_crc)
	store_be32(&hdr[20], crc32_of(hdr, 20))

	string_builder* out = string_new_sized(WPACK_HEADER_SIZE + z.length + 1)
	string_append_bytes(out, hdr, WPACK_HEADER_SIZE)
	string_append_bytes(out, z.data, z.length)
	free(hdr)
	zlib_result_free(z)

	char* out_data = out.data
	int out_length = out.length
	free(out)
	return new wpack_blob(out_data, out_length)


# Validate a WPK1 container and return the byte-identical original, or an
# error code naming the first failed check. The checks run cheapest-first
# so no field is trusted before the header CRC has vouched for it and no
# offset is used before the length check has proven it in bounds.
wresult[wpack_blob*]* wpack_unpack(char* data, int length):
	if (length < WPACK_HEADER_SIZE): return result_new_error[wpack_blob*](WPACK_ERR_TRUNCATED)
	if ((data[0] != 'W') || (data[1] != 'P') || (data[2] != 'K') || (data[3] != '1')):
		return result_new_error[wpack_blob*](WPACK_ERR_BAD_MAGIC)
	if (crc32_of(data, 20) != load_be32(&data[20])):
		return result_new_error[wpack_blob*](WPACK_ERR_BAD_HEADER_CRC)
	if (load_be32(&data[4]) != WPACK_METHOD_ZLIB):
		return result_new_error[wpack_blob*](WPACK_ERR_UNSUPPORTED_METHOD)

	int original_length = load_be32(&data[8])
	int payload_length = load_be32(&data[12])
	if ((payload_length < 0) || (WPACK_HEADER_SIZE + payload_length != length)):
		return result_new_error[wpack_blob*](WPACK_ERR_BAD_LENGTH)

	char* payload = &data[WPACK_HEADER_SIZE]
	if (crc32_of(payload, payload_length) != load_be32(&data[16])):
		return result_new_error[wpack_blob*](WPACK_ERR_BAD_PAYLOAD_CRC)

	# original_length is trusted here (the header CRC covered it), so it is
	# a safe output cap; 0 means an empty original, which inflates trivially.
	wresult[zlib_result*]* zr = zlib_decompress(payload, payload_length, original_length)
	if (result_is_error[zlib_result*](zr)):
		result_free[zlib_result*](zr)
		return result_new_error[wpack_blob*](WPACK_ERR_INFLATE)
	zlib_result* body = result_value[zlib_result*](zr)
	result_free[zlib_result*](zr)

	if (body.length != original_length):
		zlib_result_free(body)
		return result_new_error[wpack_blob*](WPACK_ERR_LENGTH_MISMATCH)

	# Steal the decompressed bytes into our blob and free just the wrapper.
	char* out_data = body.data
	int out_length = body.length
	free(body)
	return result_new_ok[wpack_blob*](new wpack_blob(out_data, out_length))


# Read a whole file as binary (length-explicit, NUL-safe). Returns 0 when
# the file cannot be opened or a read fails.
wpack_blob* wpack_read_file(char* path):
	wstream* in = stream_open_read(path)
	if (in == 0): return 0
	string_builder* sb = string_new()
	int size = file_size(in.fd)
	if (size > 0): string_reserve(sb, size + in.capacity)
	io_result r
	int status = stream_read_all_checked(in, sb, &r)
	stream_close(in)
	if (status != IO_OK):
		string_free(sb)
		return 0
	char* d = sb.data
	int n = sb.length
	free(sb)
	return new wpack_blob(d, n)


# Write length bytes to path (binary-safe). Returns 1 on success, 0 on a
# failed open/write/close.
int wpack_write_file(char* path, char* data, int length):
	io_result r
	return file_write_text_checked(path, data, length, &r) == IO_OK
