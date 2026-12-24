# wbuild: x64
# The checked JSON reader against json_parse (issue #933, unit A1b).
# structures/json.w and structures/json_checked.w run the same scanners
# (structures/json_scan.w), one instantiated with char* and one with
# ref byte[]; everything around the scanners exists twice. This program
# is compiled in default mode and holds both: the legacy_* functions are
# ordinary unchecked code, the checked_* functions use checked types and
# are therefore checked without --safe, and main, which only passes
# scalars between them, stays unchecked.
#
# For every document of tests/safe_json_corpus.w, and every prefix of
# it, json_document_valid must agree with json_parse_with_limit, at the
# default nesting limit and at limits 0 to 6; decoded strings and
# integer values must agree too.
import lib.lib
import lib.assert
import lib.safe_buffer
import structures.json
import structures.json_checked
import tests.safe_json_corpus


int corpus_length(int which):
	int n = 0
	while (json_corpus_char(which, n) != 0): n = n + 1
	return n


# The first `length` bytes of document `which`; the caller frees it.
char* legacy_text(int which, int length):
	char* text = cast(char*, malloc(length + 1))
	for i in range(length): text[i] = json_corpus_char(which, i)
	text[length] = 0
	return text


int legacy_valid(int which, int length, int max_depth):
	char* text = legacy_text(which, length)
	json_value* value = json_parse_with_limit(text, max_depth)
	free(text)
	if (value == 0): return 0
	json_free(value)
	return 1


# Byte `index` of the string document `which` as json_parse decodes it,
# -1 at its end (the first 0 byte: string_value is a C string).
int legacy_string_byte(int which, int index):
	char* text = legacy_text(which, corpus_length(which))
	json_value* value = json_parse(text)
	free(text)
	asserts(c"corpus string must parse", value != 0)
	int found = -1
	if (index < strlen(value.string_value)): found = value.string_value[index] & 255
	json_free(value)
	return found


# The int document `which` parses to, with *is_int cleared for a float.
int legacy_int(int which, int* is_int):
	char* text = legacy_text(which, corpus_length(which))
	json_value* value = json_parse(text)
	free(text)
	asserts(c"corpus number must parse", value != 0)
	*is_int = value.type == json_type_int()
	int result = value.int_value
	json_free(value)
	return result


own WByteString* checked_text(int which, int length):
	own WByteString* out = byte_string_new()
	for i in range(length): byte_string_push(out, cast(byte, json_corpus_char(which, i)))
	byte_string_push(out, cast(byte, 0))
	return out


int checked_valid(int which, int length, int max_depth):
	own WByteString* text = checked_text(which, length)
	return json_document_valid(byte_string_view(text), max_depth)


int checked_string_byte(int which, int index):
	own WByteString* text = checked_text(which, corpus_length(which))
	optown WByteString* decoded = json_string_decode(byte_string_view(text), 0)
	if (decoded == 0): return -2
	own WByteString* bytes = decoded
	ref byte[] view = byte_string_view(bytes)
	for i in range(view.length):
		if (view[i] == 0): return -1
		if (i == index): return view[i] & 255
	return -1


int checked_is_float(int which):
	own WByteString* text = checked_text(which, corpus_length(which))
	return json_scan_number(byte_string_view(text), 0) & 1


int checked_int(int which):
	own WByteString* text = checked_text(which, corpus_length(which))
	return json_number_int(byte_string_view(text), 0)


int main():
	int compared = 0
	for which in range(json_corpus_count()):
		int length = corpus_length(which)
		int whole = legacy_valid(which, length, json_max_depth)
		assert_equal(json_corpus_valid(which), whole)
		for prefix in range(length + 1):
			assert_equal(legacy_valid(which, prefix, json_max_depth), checked_valid(which, prefix, json_default_max_depth()))
			compared = compared + 1
		for depth in range(7):
			assert_equal(legacy_valid(which, length, depth), checked_valid(which, length, depth))
			compared = compared + 1
		if (whole == 0): continue
		int first = json_corpus_char(which, 0)
		if (first == '"'):
			int index = 0
			while (1):
				int expected = legacy_string_byte(which, index)
				assert_equal(expected, checked_string_byte(which, index))
				compared = compared + 1
				if (expected < 0): break
				index = index + 1
		if ((first == '-') || json_is_digit(first)):
			int is_int = 0
			int expected = legacy_int(which, &is_int)
			assert_equal(1 - is_int, checked_is_float(which))
			if (is_int): assert_equal(expected, checked_int(which))
			compared = compared + 1
	assert_equal(json_max_depth, json_default_max_depth())
	asserts(c"the corpus must exercise the comparison", compared > 1000)
	print(c"safe_json_scan: ")
	print(itoa(compared))
	println(c" comparisons agree")
	return 0
