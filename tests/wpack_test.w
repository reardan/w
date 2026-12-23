# wbuild: tool=tools/wpack.w
# wbuild: deps=tests/wpack_sample.w
# wbuild: step="bin/wv2 tests/wpack_sample.w -o bin/wpack_sample_elf"
# wbuild: step="bin/wpack pack bin/wpack_sample_elf bin/wpack_sample_pk"
# wbuild: step="bin/wpack unpack bin/wpack_sample_pk bin/wpack_sample_unpacked"
# wbuild: step="bin/wpack verify bin/wpack_sample_elf bin/wpack_sample_unpacked"
# wbuild: step="bin/wpack_sample_unpacked" expect_stdout="hello wpack"
/*
tools/wpack_lib.w tests (reardan/w#802; docs/projects/executable_packer.md).

The test function bodies below are the in-memory unit gate: they pack and
unpack byte buffers (empty / tiny / binary-with-embedded-NULs / larger
repetitive) straight through wpack_pack/wpack_unpack, assert the round
trip is byte-identical, assert the WPK1 header shape, and walk every
validation / corruption path (bad magic, corrupt header, corrupt payload,
truncation, unsupported method, declared-length mismatch), checking each
is rejected with the right WPACK_ERR_* code.

The compatibility gate -- that a real W-compiled ELF executable survives a
pack/unpack round trip byte-for-byte AND still RUNS with the right output
-- is the # wbuild: step= pipeline above: compile tests/wpack_sample.w to
an ELF, pack it, unpack it, `wpack verify` the two are byte-identical, and
run the unpacked binary asserting its stdout. (The self-extracting loader
-- running the *packed* file directly -- is stage 2, not this slice.)
*/
import lib.testing
import lib.memory
import lib.result
import lib.bytes
import lib.lib
import libs.extras.compress.crc32
import tools.wpack_lib
import libs.extras.compress.deflate


# Pack `data` then unpack, asserting a byte-identical round trip.
void wpack_check_roundtrip(char* data, int length):
	wpack_blob* packed = wpack_pack(data, length, DEFLATE_LEVEL_BEST())
	# The container never loses data: header (24) + at least an empty
	# zlib stream, and it begins with the WPK1 magic.
	assert_equal('W', packed.data[0] & 255)
	assert_equal('P', packed.data[1] & 255)
	assert_equal('K', packed.data[2] & 255)
	assert_equal('1', packed.data[3] & 255)
	assert_equal(WPACK_METHOD_ZLIB, load_be32(&packed.data[4]))
	assert_equal(length, load_be32(&packed.data[8]))

	wresult[wpack_blob*]* r = wpack_unpack(packed.data, packed.length)
	assert_equal(0, result_is_error[wpack_blob*](r))
	wpack_blob* out = result_value[wpack_blob*](r)
	result_free[wpack_blob*](r)
	assert_equal(length, out.length)
	assert_bytes_equal(data, out.data, length)
	wpack_blob_free(out)
	wpack_blob_free(packed)


void test_wpack_roundtrip_empty():
	wpack_check_roundtrip(c"", 0)


void test_wpack_roundtrip_tiny():
	wpack_check_roundtrip(c"W", 1)


void test_wpack_roundtrip_binary_with_nuls():
	# Embedded NUL bytes: proves the container is length-driven, not
	# strlen-driven. 0,1,2,...,255 then a NUL-sandwiched run.
	char* buf = cast(char*, malloc(300))
	for i in range(256): buf[i] = i
	buf[256] = 0
	buf[257] = 7
	buf[258] = 0
	buf[259] = 0
	for i in range(260, 300): buf[i] = 65
	wpack_check_roundtrip(buf, 300)
	free(buf)


void test_wpack_roundtrip_larger():
	# A compressible 8KiB payload (so DEFLATE actually shrinks it) that
	# spans more than one deflate block.
	int n = 8192
	char* buf = cast(char*, malloc(n))
	for i in range(n): buf[i] = 97 + (i % 13)
	wpack_check_roundtrip(buf, n)
	free(buf)


# Pack a known buffer and return the (mutable) container so each corruption
# test can flip one byte.
wpack_blob* wpack_sample_container():
	char* data = c"the quick brown fox packs over the lazy container"
	return wpack_pack(data, strlen(data), DEFLATE_LEVEL_BEST())


void wpack_expect_error(wpack_blob* c, int want_code):
	wresult[wpack_blob*]* r = wpack_unpack(c.data, c.length)
	assert_equal(1, result_is_error[wpack_blob*](r))
	assert_equal(want_code, result_code[wpack_blob*](r))
	result_free[wpack_blob*](r)


void test_wpack_reject_truncated():
	wpack_blob* c = wpack_sample_container()
	# Only the first 10 bytes -- shorter than the 24-byte header.
	wresult[wpack_blob*]* r = wpack_unpack(c.data, 10)
	assert_equal(1, result_is_error[wpack_blob*](r))
	assert_equal(WPACK_ERR_TRUNCATED, result_code[wpack_blob*](r))
	result_free[wpack_blob*](r)
	wpack_blob_free(c)


void test_wpack_reject_bad_magic():
	wpack_blob* c = wpack_sample_container()
	c.data[0] = 'X'
	wpack_expect_error(c, WPACK_ERR_BAD_MAGIC)
	wpack_blob_free(c)


void test_wpack_reject_bad_header():
	wpack_blob* c = wpack_sample_container()
	# Flip a byte of original_length: the header CRC must catch it before
	# any field is trusted.
	c.data[9] = c.data[9] ^ 0xff
	wpack_expect_error(c, WPACK_ERR_BAD_HEADER_CRC)
	wpack_blob_free(c)


void test_wpack_reject_unsupported_method():
	wpack_blob* c = wpack_sample_container()
	# Set method to 1 and repair the header CRC so the method check (not
	# the header CRC) is what rejects it.
	store_be32(&c.data[4], 1)
	store_be32(&c.data[20], crc32_of(c.data, 20))
	wpack_expect_error(c, WPACK_ERR_UNSUPPORTED_METHOD)
	wpack_blob_free(c)


void test_wpack_reject_bad_length():
	wpack_blob* c = wpack_sample_container()
	# Claim a payload one byte longer than there is, repairing the header
	# CRC so the length check is what fires.
	store_be32(&c.data[12], load_be32(&c.data[12]) + 1)
	store_be32(&c.data[20], crc32_of(c.data, 20))
	wpack_expect_error(c, WPACK_ERR_BAD_LENGTH)
	wpack_blob_free(c)


void test_wpack_reject_corrupt_payload():
	wpack_blob* c = wpack_sample_container()
	# Flip a byte inside the zlib stream (past the 24-byte header).
	c.data[WPACK_HEADER_SIZE + 3] = cast(char, c.data[WPACK_HEADER_SIZE + 3] ^ 0xff)
	wpack_expect_error(c, WPACK_ERR_BAD_PAYLOAD_CRC)
	wpack_blob_free(c)
