# RFC 1951 DEFLATE decoding for programs compiled under --safe: the
# checked counterpart of libs/extras/compress/inflate.w's raw-pointer
# API, with no unsafe: block (docs/projects/safe_mode_adoption.md).
#
# The decoder is the one inflate.w runs (inflate_scan.w), instantiated
# here with a borrowed `ref byte[]` input and a `refmut byte[]` view of
# the output, so every input read, every output write and every
# back-reference into the output is bounds checked, as is the Huffman
# table indexing. The decoded bytes are handed back as an owned
# WByteString.
#
# Error contract: a malformed, truncated or oversized stream is reported
# as one of the inflate_*_error() codes of inflate_scan.w, the same code
# inflate.w reports for the same bytes (its INFLATE_ERR_* values;
# tests/safe_inflate_diff_test.w compares the two). No input makes the
# decoder trap: a trap in this module would be a decoder bug caught by a
# bounds check, where the unchecked build would have read or written
# outside a buffer.
#
# Unlike inflate.w, a max_output of 0 is a real bound here (no output at
# all) and only a negative value means unbounded.
import lib.safe_buffer
import libs.extras.compress.inflate_scan


# What a decode produced.
struct inflated:
	# 0, or the inflate_*_error() that stopped the stream.
	int error
	# Input bytes read, a partly read last byte included. Meaningful on
	# error too: it is how far the decoder got.
	int consumed
	# The decoded bytes; empty on error.
	own WByteString* bytes


# The furthest back a distance can reach.
int inflate_window_size():
	return 32768


# Moves the last `keep` bytes of the output to its front and forgets
# the rest, so that decoding continues at out[keep]. The caller has
# already taken the bytes it needs, and keeps at least 32768 (or
# everything produced so far), which is as far back as a distance can
# reach.
void inflate_slide(refmut inflate_state* s, refmut byte[] out, int keep):
	int drop = s.length - keep
	for i in range(keep): out[i] = out[i + drop]
	s.length = keep
	# The cap counts s.length - s.base, so the base moves too (and may
	# go negative).
	s.base = s.base - drop


# Decodes input into the fixed buffer out, whose distances may also
# reach the bytes of window.
#
# out holds up to 32768 bytes of history, then room for new bytes. Each
# time it fills, the new bytes are appended to the result and the last
# 32768 slide to the front as the history of what follows. WByteString
# grows by a slice at a time, where WBuffer would take one push per
# byte.
own inflated* inflate_drive(refmut byte[] out, ref byte[] window, ref byte[] input, int max_output, int sync):
	own inflate_state* state = new inflate_state
	own inflate_tables* tables = new inflate_tables
	refmut inflate_state* s = state
	refmut inflate_tables* t = tables
	own WByteString* bytes = byte_string_new()
	int capacity = out.length
	# Only the window's last 32768 bytes can be reached.
	int history = window.length
	if (history > inflate_window_size()): history = inflate_window_size()
	for i in range(history): out[i] = window[window.length - history + i]
	inflate_begin(s, history, max_output, sync, 1)
	# out[taken ..] has not been appended to the result yet.
	int taken = history
	while (inflate_step(s, t, input, input.length, out, capacity) != 0):
		ref byte[] full = out[taken:capacity]
		byte_string_append(bytes, full)
		inflate_slide(s, out, inflate_window_size())
		taken = inflate_window_size()
	int error = s.status
	if (error == 0):
		ref byte[] rest = out[taken:s.length]
		byte_string_append(bytes, rest)
	else: byte_string_clear(bytes)
	int consumed = inflate_consumed(s)
	return new inflated(error, consumed, bytes)


# The working buffer lives on the stack and comes in two sizes, because
# a fixed array is zeroed when its function is entered: 64 KiB for a
# short input, which rarely decodes to more than one buffer, and
# 256 KiB for a longer one, where sliding 32768 bytes for every 229376
# decoded is cheap.
own inflated* inflate_run_short(ref byte[] window, ref byte[] input, int max_output, int sync):
	byte[65536] work
	return inflate_drive(work, window, input, max_output, sync)


own inflated* inflate_run_long(ref byte[] window, ref byte[] input, int max_output, int sync):
	byte[262144] work
	return inflate_drive(work, window, input, max_output, sync)


own inflated* inflate_run(ref byte[] window, ref byte[] input, int max_output, int sync):
	if (input.length <= 4096): return inflate_run_short(window, input, max_output, sync)
	return inflate_run_long(window, input, max_output, sync)


# Decodes the whole DEFLATE stream in input. max_output caps the
# decoded size (inflate_too_large_error beyond it); negative means
# unbounded, which is only appropriate for input whose expansion is
# bounded some other way.
own inflated* inflate_bytes(ref byte[] input, int max_output):
	byte[1] nothing
	ref byte[] whole = nothing
	return inflate_run(whole[0:0], input, max_output, 0)


# Decodes one flushed piece of a longer raw DEFLATE stream, as
# inflate.w's inflate_window does: window holds earlier output that the
# piece's distances may reach (a preset dictionary, or the sliding
# window between RFC 7692 permessage-deflate messages; its last 32768
# bytes are what is used), and input that ends on a byte-aligned block
# boundary ends the piece cleanly. The window is not part of the
# result, and max_output caps the new bytes only.
own inflated* inflate_bytes_window(ref byte[] window, ref byte[] input, int max_output):
	return inflate_run(window, input, max_output, 1)


# Decodes the whole DEFLATE stream in input into out, which the caller
# sized. Returns the number of bytes written, or the negated
# inflate_*_error(): inflate_too_large_error when the stream holds more
# than out.length bytes.
int inflate_into(ref byte[] input, refmut byte[] out):
	own inflate_state* state = new inflate_state
	own inflate_tables* tables = new inflate_tables
	refmut inflate_state* s = state
	refmut inflate_tables* t = tables
	int capacity = out.length
	inflate_begin(s, 0, capacity, 0, 1)
	# The cap equals the capacity, so the decoder reports the overflow
	# itself and never stops for room.
	if (inflate_step(s, t, input, input.length, out, capacity) != 0): return 0 - inflate_too_large_error()
	if (s.status != 0): return 0 - s.status
	return s.length
