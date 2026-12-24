# The scanner half of structures/json.w, written once for unchecked and
# checked callers: whitespace, the literals, \uXXXX escapes, simple
# escapes, UTF-8 encoding and the number grammar.
#
# Every scanner is generic over the text it reads, `T text`, and touches
# it only by indexing. structures/json.w instantiates T with its raw
# `char*` input; structures/json_checked.w instantiates it with a
# `ref byte[]` view, where every index is bounds checked and the borrow
# is tracked. Nothing here names a pointer type, a global, a constant or
# a string literal, so this file compiles under --safe with no unsafe:
# block, and the pinned seed compiles it for the compiler like any other
# generic (docs/projects/safe_mode_adoption.md, "One source, two
# instantiations").
#
# The text ends with a 0 byte, as a C string does. No scanner reads past
# the first 0, so a raw caller needs no length; a checked view that
# lacks the terminator traps in the bounds check instead of reading on.
# Each byte is read as `text[i] & 255`, the same value for a signed char
# and for a byte. Results are scalars only.


int json_is_space(int c):
	return (c == ' ') | (c == '\n') | (c == '\r') | (c == '\t')


int json_is_digit(int c):
	return (c >= '0') & (c <= '9')


# Native int limits, computed by shifting a 1 into the sign bit so the
# same code is right on the 32-bit and 64-bit targets.
int json_int_min():
	int low = 1
	while (low > 0): low = low << 1
	return low


int json_int_max():
	return 0 - (json_int_min() + 1)


int json_hex_value(int c):
	if ((c >= '0') && (c <= '9')): return c - '0'
	if ((c >= 'a') && (c <= 'f')): return c - 'a' + 10
	if ((c >= 'A') && (c <= 'F')): return c - 'A' + 10
	return -1


# Index of the first byte at or after i that is not JSON whitespace.
int json_scan_ws[T](T text, int i):
	while (json_is_space(text[i] & 255)): i = i + 1
	return i


# The literals json_scan_word matches.
int json_word_true():
	return 0


int json_word_false():
	return 1


int json_word_null():
	return 2


# Byte j of literal `word`, or 0 past its end. A function because a
# string literal is a raw pointer, which checked code cannot hold.
int json_word_char(int word, int j):
	if (word == json_word_true()):
		if (j == 0): return 't'
		if (j == 1): return 'r'
		if (j == 2): return 'u'
		if (j == 3): return 'e'
		return 0
	if (word == json_word_false()):
		if (j == 0): return 'f'
		if (j == 1): return 'a'
		if (j == 2): return 'l'
		if (j == 3): return 's'
		if (j == 4): return 'e'
		return 0
	if (word == json_word_null()):
		if (j == 0): return 'n'
		if (j == 1): return 'u'
		if (j == 2): return 'l'
		if (j == 3): return 'l'
	return 0


# Index just past literal `word` when text holds it at i, else -1. Reads
# sequentially, so it never looks past a terminator.
int json_scan_word[T](T text, int i, int word):
	int j = 0
	while (json_word_char(word, j) != 0):
		if ((text[i] & 255) != json_word_char(word, j)): return 0 - 1
		i = i + 1
		j = j + 1
	return i


# The four hex digits of a \uXXXX escape starting at text[at], or -1 on
# a bad digit. Reads sequentially, so it never looks past a terminator.
int json_scan_hex4[T](T text, int at):
	int value = 0
	for i in range(4):
		int digit = json_hex_value(text[at + i] & 255)
		if (digit < 0): return -1
		value = value * 16 + digit
	return value


# Added to json_scan_u_escape's result when the escape consumed a
# directly following \uXXXX low surrogate too (12 bytes of text instead
# of 6). Above every code point.
int json_escape_pair():
	return 0x200000


# Decode one \uXXXX escape with u the index of its 'u'. A high surrogate
# grabs a directly following \uXXXX low surrogate to form a supplementary
# code point, and the result then has json_escape_pair() added; a lone or
# mispaired surrogate half yields U+FFFD. Returns the code point, or -1
# when the escape is malformed.
int json_scan_u_escape[T](T text, int u):
	int unit = json_scan_hex4(text, u + 1)
	if (unit < 0): return -1
	if ((unit < 0xd800) || (unit > 0xdfff)):
		return unit
	if (unit >= 0xdc00): return 0xfffd
	# Nested so a string ending right after the escape never reads past
	# the NUL terminator.
	if ((text[u + 5] & 255) == '\\'):
		if ((text[u + 6] & 255) == 'u'):
			int low = json_scan_hex4(text, u + 7)
			if ((low >= 0xdc00) && (low <= 0xdfff)):
				return 0x10000 + ((unit - 0xd800) << 10) + (low - 0xdc00) + json_escape_pair()
	return 0xfffd


# The byte a one-letter escape stands for (c is the letter after the
# backslash), or -1 when c is not one of " \ / b f n r t.
int json_escape_byte(int c):
	if (c == '"'): return '"'
	if (c == '\\'): return '\\'
	if (c == '/'): return '/'
	if (c == 'b'): return 8
	if (c == 'f'): return 12
	if (c == 'n'): return '\n'
	if (c == 'r'): return '\r'
	if (c == 't'): return '\t'
	return -1


# The UTF-8 encoding of code point cp is json_utf8_length(cp) bytes,
# json_utf8_byte(cp, 0) first.
int json_utf8_length(int cp):
	if (cp < 0x80): return 1
	if (cp < 0x800): return 2
	if (cp < 0x10000): return 3
	return 4


int json_utf8_byte(int cp, int k):
	int length = json_utf8_length(cp)
	if (length == 1): return cp
	int shift = (length - 1 - k) * 6
	if (k > 0): return 0x80 | ((cp >> shift) & 63)
	if (length == 2): return 0xc0 | (cp >> 6)
	if (length == 3): return 0xe0 | (cp >> 12)
	return 0xf0 | (cp >> 18)


# Scans a number starting at text[start] by the JSON grammar: -? int
# frac? exp?. Returns twice the index just past it, plus 1 when it has a
# fraction or exponent part (a float). A malformed number returns
# -1 - at, where at is the index of the byte that broke the grammar.
int json_scan_number[T](T text, int start):
	int i = start
	int is_float = 0
	if ((text[i] & 255) == '-'): i = i + 1

	if (json_is_digit(text[i] & 255) == 0): return 0 - 1 - i

	if ((text[i] & 255) == '0'):
		i = i + 1
		if (json_is_digit(text[i] & 255)): return 0 - 1 - i
	else:
		while (json_is_digit(text[i] & 255)): i = i + 1

	if ((text[i] & 255) == '.'):
		is_float = 1
		i = i + 1
		if (json_is_digit(text[i] & 255) == 0): return 0 - 1 - i
		while (json_is_digit(text[i] & 255)): i = i + 1

	if (((text[i] & 255) == 'e') || ((text[i] & 255) == 'E')):
		is_float = 1
		i = i + 1
		if (((text[i] & 255) == '+') || ((text[i] & 255) == '-')): i = i + 1
		if (json_is_digit(text[i] & 255) == 0): return 0 - 1 - i
		while (json_is_digit(text[i] & 255)): i = i + 1

	return i * 2 + is_float


# The value of the plain integer json_scan_number accepted at
# text[start]: a signed int that saturates to json_int_max() /
# json_int_min() on overflow.
int json_number_int[T](T text, int start):
	int i = start
	int negative = 0
	if ((text[i] & 255) == '-'):
		negative = 1
		i = i + 1
	int int_max = json_int_max()
	int value = 0      # exact integer value while it fits the int range
	int overflow = 0
	while (json_is_digit(text[i] & 255)):
		int digit = (text[i] & 255) - '0'
		if (overflow | (value > (int_max - digit) / 10)): overflow = 1
		else: value = value * 10 + digit
		i = i + 1
	if (overflow):
		if (negative): return json_int_min()
		return int_max
	if (negative): value = 0 - value
	return value
