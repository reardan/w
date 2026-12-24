# A checked HTTP/1.1 request reader: standard input is what a client
# sent on one connection, standard output the canonical text of the
# requests in it (tests/safe_http_request_text.w). The exit status is
# 0, or the request_*_error() that ended the reading minus 100 (2
# malformed request, 3 headers too large, 4 body too large, 5 malformed
# chunked body, 6 unsupported transfer coding), or 9 when standard
# output failed. Compiled under --safe by
# tests/safe_http_server_runtime_test.w and run by
# tests/safe_http_server_diff_test.w; it contains no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# The bytes go through an http_request_reader as they are read, 65536
# at a time. With any argument the tool writes no text, only how many
# requests it read and how many body bytes they had ("50 73500"): that
# is reading alone. `safe_http_server_diff_test text` and
# `safe_http_server_diff_test count` are the same two filters over the
# unchecked libs/standard/web/http_server.w; the pairs are how the
# run-time cost of the checked build is measured.
import lib.safe_args
import lib.safe_buffer
import lib.safe_foreign
import libs.standard.web.http_server_checked
import tests.safe_http_request_text


# 0 when every byte was written.
int write_all(ref byte[] bytes):
	int total = 0
	while (total < bytes.length):
		ref byte[] rest = bytes[total:]
		int written = foreign_write(1, rest)
		if (written <= 0): return 9
		total = total + written
	return 0


void put_number(refmut WByteString* out, int value):
	byte[12] digits
	int count = 0
	if (value == 0):
		digits[0] = cast(byte, '0')
		count = 1
	while (value > 0):
		digits[count] = cast(byte, '0' + value % 10)
		count = count + 1
		value = value / 10
	while (count > 0):
		count = count - 1
		byte_string_push(out, digits[count])


# Takes every request the reader has and counts it. Returns 1 when the
# stream is over.
int count_requests(refmut http_request_reader* reader, refmut int* requests, refmut int* bytes):
	while (1):
		int status = http_request_reader_status(reader)
		if (status == http_reader_pending()): return 0
		if (status != http_reader_ready()): return 1
		own http_parsed_request* request = http_request_reader_take(reader)
		ref WByteString* body = request.body
		*requests = *requests + 1
		*bytes = *bytes + byte_string_length(body)
	return 1


int safe_main(ref WArgs* args):
	int counting = owned_buffer_length(args) > 1
	own http_request_reader* reader = http_request_reader_new()
	own WByteString* out = byte_string_new()
	int count = 0
	refmut int* taken = &count
	int total = 0
	refmut int* bytes = &total
	byte[65536] chunk
	int finished = 0
	int got = foreign_read(0, chunk)
	while ((got > 0) && (finished == 0)):
		ref byte[] read = chunk
		http_request_reader_feed(reader, read[0:got])
		if (counting != 0): finished = count_requests(reader, taken, bytes)
		else: finished = request_text_drain(reader, out, taken)
		if (finished == 0): got = foreign_read(0, chunk)
	if (finished == 0):
		http_request_reader_end(reader)
		if (counting != 0): count_requests(reader, taken, bytes)
		else: request_text_drain(reader, out, taken)
	own http_parsed_request* last = http_request_reader_take(reader)
	if (counting != 0):
		put_number(out, count)
		byte_string_push(out, cast(byte, ' '))
		put_number(out, total)
		byte_string_push(out, cast(byte, 10))
	if (write_all(byte_string_view(out)) != 0): return 9
	if (last.error != 0): return last.error - 100
	return 0
