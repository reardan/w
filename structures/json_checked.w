# JSON reading for programs compiled under --safe: validation and a
# cursor over the text, with no value tree. This is the checked
# counterpart of the scanner half of structures/json.w and contains no
# unsafe: block (docs/projects/safe_mode_adoption.md).
#
# The scanners are the ones structures/json.w uses
# (structures/json_scan.w), instantiated here with a borrowed
# `ref byte[]` view. The grammar, the escapes, the nesting limit and the
# accept/reject decision are those of json_parse: json_document_valid is
# 1 exactly when json_parse_with_limit returns a value
# (tests/safe_json_scan_test.w compares the two).
#
# A byte is signed, so the code here masks one with `& 255` wherever it
# becomes an int, as the scanners do. The text ends with a 0 byte, as
# the scanners require. A view without one is rejected by
# json_text_terminated and json_document_valid, and traps in the bounds
# check if handed to a cursor function directly.
#
# A cursor is an index into the text. json_value_end steps over one
# value; json_object_member and json_array_element find a child of a
# container; json_string_decode and json_number_int read a leaf.
# structures/json.w's tree (json_value, its map and list, the
# serializer) is not ported: an owned type cannot contain itself, and no
# checked map owns its values.
import lib.safe_buffer
import structures.json_scan


int json_value_end(ref byte[] text, int at, int depth, int max_depth);


# Default nesting limit, json_max_depth in structures/json.w.
int json_default_max_depth():
	return 128


# 1 when text ends with the 0 byte the scanners rely on.
int json_text_terminated(ref byte[] text):
	if (text.length == 0): return 0
	return text[text.length - 1] == 0


# Scans the string whose opening quote is at text[quote], after any
# whitespace, appending its decoded bytes to out when out is present.
# Returns the index just past the closing quote, or -1 when there is no
# string there or it is malformed (out then holds a partial decoding).
int json_string_scan(ref byte[] text, int quote, optrefmut WByteString* out):
	int i = json_scan_ws(text, quote)
	if (text[i] != '"'): return -1
	i = i + 1
	while (text[i] != 0):
		int c = text[i] & 255
		if (c == '"'): return i + 1
		if (c == '\\'):
			i = i + 1
			c = text[i] & 255
			if (c == 0): return -1
			if (c == 'u'):
				int escape = json_scan_u_escape(text, i)
				if (escape < 0): return -1
				i = i + 4
				if (escape >= json_escape_pair()):
					i = i + 6
					escape = escape - json_escape_pair()
				if (out != 0):
					for k in range(json_utf8_length(escape)): byte_string_push(out, cast(byte, json_utf8_byte(escape, k)))
			else:
				int plain = json_escape_byte(c)
				if (plain < 0): return -1
				if (out != 0): byte_string_push(out, cast(byte, plain))
		else if (out != 0): byte_string_push(out, cast(byte, c))
		i = i + 1
	return -1


# Index just past the string at text[quote], or -1.
int json_string_end(ref byte[] text, int quote):
	return json_string_scan(text, quote, 0)


# The decoded bytes of the string at text[quote] (escapes resolved,
# \uXXXX as UTF-8), or nothing when it is malformed.
optown WByteString* json_string_decode(ref byte[] text, int quote):
	own WByteString* decoded = byte_string_new()
	if (json_string_scan(text, quote, decoded) < 0): return 0
	return decoded


# Index just past the object whose '{' is at text[open], or -1.
int json_object_end(ref byte[] text, int open, int depth, int max_depth):
	int i = json_scan_ws(text, open + 1)
	if (text[i] == '}'): return i + 1
	while (1):
		i = json_string_end(text, i)
		if (i < 0): return -1
		i = json_scan_ws(text, i)
		if (text[i] != ':'): return -1
		i = json_value_end(text, i + 1, depth, max_depth)
		if (i < 0): return -1
		i = json_scan_ws(text, i)
		if (text[i] == '}'): return i + 1
		if (text[i] != ','): return -1
		i = i + 1
	return -1


# Index just past the array whose '[' is at text[open], or -1.
int json_array_end(ref byte[] text, int open, int depth, int max_depth):
	int i = json_scan_ws(text, open + 1)
	if (text[i] == ']'): return i + 1
	while (1):
		i = json_value_end(text, i, depth, max_depth)
		if (i < 0): return -1
		i = json_scan_ws(text, i)
		if (text[i] == ']'): return i + 1
		if (text[i] != ','): return -1
		i = i + 1
	return -1


# Index just past the value that starts at text[at], after any
# whitespace, or -1 when it is not valid JSON. depth is the nesting
# level of the value (0 for a document); an object or array at
# max_depth or deeper is rejected.
int json_value_end(ref byte[] text, int at, int depth, int max_depth):
	int i = json_scan_ws(text, at)
	int c = text[i] & 255
	if (c == '{'):
		if (depth >= max_depth): return -1
		return json_object_end(text, i, depth + 1, max_depth)
	if (c == '['):
		if (depth >= max_depth): return -1
		return json_array_end(text, i, depth + 1, max_depth)
	if (c == '"'): return json_string_end(text, i)
	if (c == 't'): return json_scan_word(text, i, json_word_true())
	if (c == 'f'): return json_scan_word(text, i, json_word_false())
	if (c == 'n'): return json_scan_word(text, i, json_word_null())
	if ((c == '-') | json_is_digit(c)):
		int scanned = json_scan_number(text, i)
		if (scanned < 0): return -1
		return scanned >> 1
	return -1


# 1 when text is one JSON document that nests at most max_depth deep,
# with nothing but whitespace after it: what json_parse_with_limit
# accepts.
int json_document_valid(ref byte[] text, int max_depth):
	if (json_text_terminated(text) == 0): return 0
	int end = json_value_end(text, 0, 0, max_depth)
	if (end < 0): return 0
	end = json_scan_ws(text, end)
	return text[end] == 0


# Index of the value of the last member named key in the object whose
# '{' is at text[open], or -1 when there is none or the object is
# malformed. key is the decoded name, without quotes. The last member
# wins, as json_parse keeps the last of a repeated key.
int json_object_member(ref byte[] text, int open, ref byte[] key, int max_depth):
	int found = -1
	int i = json_scan_ws(text, open)
	if (text[i] != '{'): return -1
	i = json_scan_ws(text, i + 1)
	if (text[i] == '}'): return -1
	while (1):
		own WByteString* name = byte_string_new()
		i = json_string_scan(text, i, name)
		if (i < 0): return -1
		i = json_scan_ws(text, i)
		if (text[i] != ':'): return -1
		int value = json_scan_ws(text, i + 1)
		ref byte[] spelled = byte_string_view(name)
		int same = spelled.length == key.length
		if (same):
			for k in range(key.length):
				if (spelled[k] != key[k]): same = 0
		if (same): found = value
		i = json_value_end(text, value, 1, max_depth)
		if (i < 0): return -1
		i = json_scan_ws(text, i)
		if (text[i] == '}'): return found
		if (text[i] != ','): return -1
		i = i + 1
	return -1


# Index of element `index` of the array whose '[' is at text[open], or
# -1 when the array is shorter or malformed.
int json_array_element(ref byte[] text, int open, int index, int max_depth):
	int i = json_scan_ws(text, open)
	if (text[i] != '['): return -1
	i = json_scan_ws(text, i + 1)
	if (text[i] == ']'): return -1
	int at = 0
	while (1):
		int value = json_scan_ws(text, i)
		if (at == index): return value
		i = json_value_end(text, value, 1, max_depth)
		if (i < 0): return -1
		i = json_scan_ws(text, i)
		if (text[i] != ','): return -1
		i = i + 1
		at = at + 1
	return -1
