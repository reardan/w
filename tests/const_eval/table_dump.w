/*
Compile-time evaluation prototype: the run-time side. Prints the tables of
tests/const_eval/tables.w as this program's target computes them, in the
format tools/wconsteval.w prints for the same functions:

	crc32 <index> <8 hex digits>
	lcg <index> <one hex digit pair per byte of the target's int>
	mix <index> <the same>
*/
import lib.lib
import structures.string
import tests.const_eval.tables


void dump_hex_byte(string_builder* out, int b):
	char* digits = c"0123456789abcdef"
	string_append_char(out, digits[(b >> 4) & 15])
	string_append_char(out, digits[b & 15])


# The bytes of v, most significant first
void dump_word(string_builder* out, int v, int bytes):
	int i = bytes - 1
	while (i >= 0):
		dump_hex_byte(out, (v >> (8 * i)) & 255)
		i = i - 1


void dump_row(string_builder* out, char* name, int index):
	string_append(out, name)
	string_append_char(out, ' ')
	string_append_int(out, index)
	string_append_char(out, ' ')


int main():
	string_builder* out = string_new()
	for i in range(256):
		dump_row(out, c"crc32", i)
		dump_word(out, crc32_half(i, 1), 2)
		dump_word(out, crc32_half(i, 0), 2)
		string_append_char(out, '\n')
	for i in range(64):
		dump_row(out, c"lcg", i)
		dump_word(out, lcg_entry(i), __word_size__)
		string_append_char(out, '\n')
	for i in range(64):
		dump_row(out, c"mix", i)
		dump_word(out, mix_entry(i), __word_size__)
		string_append_char(out, '\n')
	_ := write(1, out.data, out.length)
	return 0
