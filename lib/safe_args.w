# Audited process entry for checked command-line programs. A program that
# imports this module defines safe_main instead of main. This main copies
# the argument vector the startup code received into checked byte strings
# and lends them to safe_main for the duration of the call; safe_main's
# result is the exit status. Entry 0 is the program name, as in argv.
#
# The raw reads are the ones every unchecked main(argc, argv) performs:
# at most argc vector entries, each a NUL-terminated string, both
# guaranteed by the process start contract (lib/lib.w _main and the
# per-target startup code). The copies are built with the checked buffer
# API, so the program never sees a raw pointer, and the borrow ends before
# this frame releases them. The checker holds the program's safe_main to
# the declaration below (docs/projects/safe_mode_contracts.md, "Audited
# process entry").
import lib.lib
import lib.safe_buffer
import lib.safe_owned_vector


type WArgs = WOwnedBuffer[WByteString]


int safe_main(ref WArgs* args);


int main(int argc, int argv):
	own WArgs* args = owned_buffer_new[WByteString](-1)
	char** vector = cast(char**, argv)
	for i in range(argc):
		char* raw = vector[i]
		if raw == 0: break
		own WByteString* text = byte_string_new()
		int j = 0
		while raw[j] != 0:
			byte_string_push(text, raw[j])
			j += 1
		owned_buffer_push(args, text)
	return safe_main(args)
