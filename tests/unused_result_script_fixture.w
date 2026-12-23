# A program run by 'bin/wsh file.w' and 'bin/wdbg file.w'
# (lint_unused_result_test): a file is compiled as a file wherever it is
# compiled, so the discard below is reported there too. Only the entries
# typed at a prompt are exempt.
import lib.lib
import tests.unused_result_interactive_part


int main():
	interactive_reserve(4)
	println(c"script ran")
	return 0
