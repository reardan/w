# Checked JSON reading (structures/json_checked.w over the shared
# scanners in structures/json_scan.w), compiled under --safe by
# tests/safe_json_runtime_test.w and under every optimization
# configuration by tests/safe_opt_diff_test.w. A nonzero exit status
# names the failed check.
#
# The library under test contains no unsafe: block. This program has two
# of its own, both reading the debug allocator's live count, and imports
# tests/safe_json_corpus.w, whose two hold the corpus's string literals.
import lib.safe_buffer
import lib.memory_debug
import structures.json_checked
import tests.safe_json_corpus


# Document `which` of the corpus with the 0 byte the scanners need.
own WByteString* corpus_text(int which):
	own WByteString* out = byte_string_new()
	int i = 0
	while (json_corpus_char(which, i) != 0):
		byte_string_push(out, cast(byte, json_corpus_char(which, i)))
		i = i + 1
	byte_string_push(out, cast(byte, 0))
	return out


int corpus_valid(int which, int max_depth):
	own WByteString* text = corpus_text(which)
	return json_document_valid(byte_string_view(text), max_depth)


# Byte `index` of the decoded string document `which`, -1 past its end,
# -2 when the document is not a well-formed string.
int decoded_byte(int which, int index):
	own WByteString* text = corpus_text(which)
	optown WByteString* decoded = json_string_decode(byte_string_view(text), 0)
	if (decoded == 0): return -2
	own WByteString* bytes = decoded
	if (index >= byte_string_length(bytes)): return -1
	return byte_string_get(bytes, index) & 255


int validity():
	for which in range(json_corpus_count()):
		if (corpus_valid(which, json_default_max_depth()) != json_corpus_valid(which)): return 100 + which
	# The nesting limit: four arrays deep, then five.
	if (corpus_valid(69, 4) != 1 || corpus_valid(69, 3) != 0): return 1
	if (corpus_valid(71, 5) != 1 || corpus_valid(71, 4) != 0): return 2
	if (corpus_valid(70, 4) != 1 || corpus_valid(70, 3) != 0): return 3
	if (corpus_valid(8, 0) != 1 || corpus_valid(44, 0) != 0): return 4
	# A view without the terminating 0 is rejected, not scanned.
	own WByteString* text = corpus_text(46)
	ref byte[] whole = byte_string_view(text)
	if (json_text_terminated(whole) != 1): return 5
	ref byte[] open_ended = whole[0 : whole.length - 1]
	if (json_text_terminated(open_ended) != 0): return 6
	if (json_document_valid(open_ended, 128) != 0): return 7
	if (json_document_valid(whole[0:0], 128) != 0): return 8
	return 0


int numbers():
	own WByteString* plain = corpus_text(9)
	ref byte[] text = byte_string_view(plain)
	int scanned = json_scan_number(text, 0)
	if (scanned != 12): return 10
	if (json_number_int(text, 0) != -12345): return 11
	own WByteString* high = corpus_text(15)
	if (json_number_int(byte_string_view(high), 0) != json_int_max()): return 12
	own WByteString* low = corpus_text(16)
	if (json_number_int(byte_string_view(low), 0) != json_int_min()): return 13
	own WByteString* zero = corpus_text(7)
	if (json_number_int(byte_string_view(zero), 0) != 0): return 14
	own WByteString* fraction = corpus_text(17)
	if (json_scan_number(byte_string_view(fraction), 0) != 7): return 15
	own WByteString* exponent = corpus_text(21)
	if (json_scan_number(byte_string_view(exponent), 0) != 9): return 16
	# A malformed number reports the byte that broke the grammar.
	own WByteString* leading_zero = corpus_text(10)
	if (json_scan_number(byte_string_view(leading_zero), 0) != -2): return 17
	own WByteString* no_exponent = corpus_text(22)
	if (json_scan_number(byte_string_view(no_exponent), 0) != -4): return 18
	return 0


int strings():
	# \\ \/ \b \f \n \r \t
	if (decoded_byte(30, 0) != '\\' || decoded_byte(30, 1) != '/' || decoded_byte(30, 2) != 8): return 20
	if (decoded_byte(30, 3) != 12 || decoded_byte(30, 4) != 10 || decoded_byte(30, 5) != 13): return 21
	if (decoded_byte(30, 6) != 9 || decoded_byte(30, 7) != -1): return 22
	# \u0041 \u00e9 \u20ac: one, two and three UTF-8 bytes.
	if (decoded_byte(33, 0) != 'A' || decoded_byte(33, 1) != 0xc3 || decoded_byte(33, 2) != 0xa9): return 23
	if (decoded_byte(33, 3) != 0xe2 || decoded_byte(33, 4) != 0x82 || decoded_byte(33, 5) != 0xac): return 24
	if (decoded_byte(33, 6) != -1): return 25
	# A surrogate pair is one four-byte code point.
	if (decoded_byte(34, 0) != 0xf0 || decoded_byte(34, 1) != 0x9f || decoded_byte(34, 2) != 0x98): return 26
	if (decoded_byte(34, 3) != 0x80 || decoded_byte(34, 4) != -1): return 27
	# Lone halves decode to U+FFFD.
	if (decoded_byte(35, 0) != 0xef || decoded_byte(35, 1) != 0xbf || decoded_byte(35, 2) != 0xbd): return 28
	if (decoded_byte(35, 3) != -1): return 29
	if (decoded_byte(36, 2) != 0xbd || decoded_byte(36, 3) != 'x' || decoded_byte(36, 4) != -1): return 30
	if (decoded_byte(37, 2) != 0xbd || decoded_byte(37, 3) != 'A' || decoded_byte(37, 4) != -1): return 31
	if (decoded_byte(38, 2) != 0xbd || decoded_byte(38, 3) != 10 || decoded_byte(38, 4) != -1): return 32
	# \u0000 is a byte of the string, and raw UTF-8 passes through.
	if (decoded_byte(72, 0) != 0 || decoded_byte(72, 1) != -1): return 33
	if (decoded_byte(42, 0) != 0xc3 || decoded_byte(42, 4) != 0xac || decoded_byte(42, 5) != -1): return 34
	if (decoded_byte(26, 0) != -1): return 35
	# Malformed: a bad escape, a bad hex digit, no closing quote, no string.
	if (decoded_byte(31, 0) != -2 || decoded_byte(39, 0) != -2 || decoded_byte(28, 0) != -2): return 36
	if (decoded_byte(8, 0) != -2): return 37
	return 0


# {"a":1,"a":2,"b":{"c":[10,"x",{"d":-4}]}}
int cursor():
	own WByteString* document = corpus_text(63)
	ref byte[] text = byte_string_view(document)
	byte[1] key
	key[0] = cast(byte, 'a')
	int a = json_object_member(text, 0, key, 128)
	if (a < 0): return 40
	# The last of a repeated key wins.
	if (json_number_int(text, a) != 2): return 41
	key[0] = cast(byte, 'z')
	if (json_object_member(text, 0, key, 128) != -1): return 42
	key[0] = cast(byte, 'b')
	int b = json_object_member(text, 0, key, 128)
	if (b < 0): return 43
	key[0] = cast(byte, 'c')
	int c = json_object_member(text, b, key, 128)
	if (c < 0): return 44
	int first = json_array_element(text, c, 0, 128)
	if (first < 0 || json_number_int(text, first) != 10): return 45
	int second = json_array_element(text, c, 1, 128)
	if (second < 0): return 46
	optown WByteString* maybe = json_string_decode(text, second)
	if (maybe == 0): return 47
	own WByteString* x = maybe
	if (byte_string_length(x) != 1 || byte_string_get(x, 0) != 'x'): return 48
	int third = json_array_element(text, c, 2, 128)
	if (third < 0): return 49
	key[0] = cast(byte, 'd')
	int d = json_object_member(text, third, key, 128)
	if (d < 0 || json_number_int(text, d) != -4): return 50
	if (json_array_element(text, c, 3, 128) != -1): return 51
	# A cursor on the wrong kind of value finds nothing.
	if (json_array_element(text, 0, 0, 128) != -1 || json_object_member(text, c, key, 128) != -1): return 52
	if (json_value_end(text, b, 1, 128) != text.length - 2): return 53
	# Empty containers.
	own WByteString* empty = corpus_text(52)
	ref byte[] nested = byte_string_view(empty)
	int inner = json_array_element(nested, 0, 0, 128)
	if (inner != 1 || json_array_element(nested, inner, 0, 128) != -1): return 54
	int last = json_array_element(nested, 0, 2, 128)
	if (last < 0 || json_object_member(nested, last, key, 128) != -1): return 55
	return 0


int exercise():
	for round in range(3):
		int result = validity()
		if (result): return result
		result = numbers()
		if (result): return result
		result = strings()
		if (result): return result
		result = cursor()
		if (result): return result
	return 0


int live_allocations():
	int live = 0
	unsafe:
		live = debug_alloc_report_leaks()
	return live


int main():
	unsafe:
		malloc_force_debug_mode()
	int before = live_allocations()
	int result = exercise()
	if (result): return result
	return live_allocations() - before
