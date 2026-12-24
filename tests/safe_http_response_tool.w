# A checked HTTP/1.1 response reader: standard input is what a server
# sent on one connection in answer to a GET, standard output the
# canonical text of the response (tests/safe_http_response_text.w). The
# exit status is 0, or the response_*_error() that ended the reading (8
# malformed response, 9 headers too large, 10 body too large, 11
# malformed chunked body, 12 body cut short), or 1 when standard output
# failed. Compiled under --safe by
# tests/safe_http_client_runtime_test.w and run by
# tests/safe_http_client_diff_test.w; it contains no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
# The bytes go through an http_response_reader as they are read, 65536
# at a time. With any argument the tool writes no text, only the
# status and how many body bytes the response had ("200 1048576"): that
# is reading alone. `safe_http_client_diff_test text` and
# `safe_http_client_diff_test count` are the same two filters over the
# unchecked libs/standard/web/http_client.w; the pairs are how the
# run-time cost of the checked build is measured.
import lib.safe_args
import lib.safe_buffer
import lib.safe_foreign
import libs.standard.web.http_scan
import libs.standard.web.http_client_checked
import tests.safe_http_response_text


# 0 when every byte was written.
int write_all(ref byte[] bytes):
	int total = 0
	while (total < bytes.length):
		ref byte[] rest = bytes[total:]
		int written = foreign_write(1, rest)
		if (written <= 0): return 1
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


int safe_main(ref WArgs* args):
	int counting = owned_buffer_length(args) > 1
	own http_response_reader* reader = http_response_reader_new(0, http_scan_max_length())
	own WByteString* out = byte_string_new()
	byte[65536] chunk
	int state = response_reader_pending()
	int got = foreign_read(0, chunk)
	while ((got > 0) && (state == response_reader_pending())):
		ref byte[] read = chunk
		state = http_response_reader_feed(reader, read[0:got])
		if (state == response_reader_pending()): got = foreign_read(0, chunk)
	if (state == response_reader_pending()): http_response_reader_end(reader)
	own http_parsed_response* response = http_response_reader_take(reader)
	if (counting != 0):
		ref WByteString* body = response.body
		put_number(out, response.status)
		byte_string_push(out, cast(byte, ' '))
		put_number(out, byte_string_length(body))
		byte_string_push(out, cast(byte, 10))
	else: response_text_append(out, response)
	if (write_all(byte_string_view(out)) != 0): return 1
	return response.error
