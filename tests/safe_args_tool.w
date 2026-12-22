# A checked command-line tool: it reads its arguments through
# lib/safe_args.w, is compiled under --safe by
# tests/safe_args_runtime_test.w, and contains no unsafe: block
# (docs/projects/safe_mode_adoption.md).
#
#   safe_args_tool sum N...      prints the sum of the decimal arguments
#   safe_args_tool echo ARG...   prints the arguments separated by spaces
#   safe_args_tool json TEXT...  prints 1 or 0 per argument: is it JSON?
#                                The exit status counts the 0 lines.
#   safe_args_tool frames        reads Content-Length framed messages from
#                                standard input and prints, per message,
#                                its body length and whether it is JSON
#
# Exit status 2: no command, an unknown one, or a malformed number; 3: a
# framing error on standard input. The program has no string literals:
# checked code has no byte-string literal yet, so command names are
# compared byte by byte.
import lib.safe_args
import lib.safe_buffer
import lib.safe_owned_vector
import lib.framing_checked
import structures.json_checked


void put_number(int value):
	if (value < 0):
		put_char('-')
		# The digits of a negative value, without negating it.
		if (value <= -10): put_number(0 - (value / 10))
		put_char('0' - (value % 10))
		return
	if (value >= 10): put_number(value / 10)
	put_char('0' + value % 10)


void put_bytes(ref byte[] text):
	for i in range(text.length): put_char(text[i])


# 1 when text is exactly the bytes a to f, of which d, e and f may be 0
# to mark a shorter word.
int word_is(ref byte[] text, int a, int b, int c, int d, int e, int f):
	int length = 6
	if (f == 0): length = 5
	if (e == 0): length = 4
	if (d == 0): length = 3
	if (text.length != length): return 0
	if (text[0] != a || text[1] != b || text[2] != c): return 0
	if (length > 3 && text[3] != d): return 0
	if (length > 4 && text[4] != e): return 0
	if (length > 5 && text[5] != f): return 0
	return 1


# Parses an optionally negative decimal number into *out. Returns 0 when
# text is not one or has more than 9 digits.
int parse_number(ref byte[] text, refmut int* out):
	int i = 0
	int negative = 0
	if (text.length > 0 && text[0] == '-'):
		negative = 1
		i = 1
	if (i == text.length || text.length - i > 9): return 0
	int value = 0
	while (i < text.length):
		int c = text[i]
		if (c < '0' || c > '9'): return 0
		value = value * 10 + (c - '0')
		i = i + 1
	if (negative): value = 0 - value
	*out = value
	return 1


int run_sum(ref WArgs* args):
	int total = 0
	int number = 0
	for i in range(2, owned_buffer_length(args)):
		if (parse_number(byte_string_view(owned_buffer_get(args, i)), &number) == 0): return 2
		total = total + number
	put_number(total)
	put_char('\n')
	return 0


int run_echo(ref WArgs* args):
	for i in range(2, owned_buffer_length(args)):
		if (i > 2): put_char(' ')
		put_bytes(byte_string_view(owned_buffer_get(args, i)))
	put_char('\n')
	return 0


# 1 when text is one JSON document. The scanners need a 0 terminator, so
# the bytes are copied; a 0 byte inside the text ends it early, and what
# precedes it is then judged.
int is_json(ref byte[] text):
	own WByteString* terminated = byte_string_from(text)
	byte_string_push(terminated, cast(byte, 0))
	return json_document_valid(byte_string_view(terminated), json_default_max_depth())


int run_json(ref WArgs* args):
	int rejected = 0
	for i in range(2, owned_buffer_length(args)):
		int valid = is_json(byte_string_view(owned_buffer_get(args, i)))
		put_number(valid)
		put_char('\n')
		if (valid == 0): rejected = rejected + 1
	return rejected


int run_frames():
	own frame_stream* input = frame_stream_new(0)
	int messages = 0
	while (1):
		optown WByteString* next = frame_stream_read(input)
		if (next == 0): break
		own WByteString* body = next
		put_number(byte_string_length(body))
		put_char(' ')
		put_number(is_json(byte_string_view(body)))
		put_char('\n')
		messages = messages + 1
	if (frame_stream_error(input) != 0): return 3
	put_number(messages)
	put_char('\n')
	return 0


int safe_main(ref WArgs* args):
	if (owned_buffer_length(args) < 2): return 2
	ref byte[] command = byte_string_view(owned_buffer_get(args, 1))
	if (word_is(command, 's', 'u', 'm', 0, 0, 0)): return run_sum(args)
	if (word_is(command, 'e', 'c', 'h', 'o', 0, 0)): return run_echo(args)
	if (word_is(command, 'j', 's', 'o', 'n', 0, 0)): return run_json(args)
	if (word_is(command, 'f', 'r', 'a', 'm', 'e', 's')): return run_frames()
	return 2
