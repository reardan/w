# wbuild: binary=skills_check
/*
skills_check: keep the compiler's --help output and the docs in sync.

The agent docs (AGENTS.md, README.md, .cursor/skills/) document compiler
flags as hand-verified snapshots; nothing asserted them until the
compiler grew a real --help (issue #377). This tool closes the loop:

	skills_check <help-output.txt> <doc>...

<help-output.txt> is the concatenated stdout of 'w --help' and every
'w <subcommand> --help' (the skills_test target at the end of this file
produces it). Each <doc> is scanned line by line; a line that mentions
the compiler binary (any of the anchors below) has its dash-prefixed
flag tokens extracted, and every extracted flag must appear in the help
text as a standalone token. A documented-but-unlisted flag fails the
run with a doc:line: message, so docs and the binary cannot drift.

Anchors — a line is about the compiler when it contains one of:
	"wv2", "w check", "w deps", "w symbols", "w defhash", "w reduce", "w inspect",
	"w explain", "w --debug", "w --version", "w --help"
(other tools' lines — wbuild, wtest, wdbg, git — are not scanned, so
their flags are not falsely required of the compiler's help).

Flag extraction: a '-' at a token boundary starts a flag; the token is
the maximal run of [A-Za-z0-9_-] and is truncated at '=' ('--bounds=off'
must match the help's '--bounds=on|off|trap' by its '--bounds' stem).
Tokens without a letter ('-', '->', '--') are ignored.

A hardcoded core list (every flag, selector and subcommand word the
compiler actually accepts) is also asserted against the help text, so
gutting a help paragraph fails even when no doc happens to mention the
flag.

Prints "skills_check: OK" and exits 0 on success; prints one line per
missing flag and "skills_check: FAIL" to stderr and exits 1 otherwise.
*/
import lib.lib
import lib.file
import lib.str


char* skills_help_text
int skills_failures


# Token characters for flags, selector words and subcommand words.
int skills_is_token_char(int ch):
	if (('a' <= ch) && (ch <= 'z')): return 1
	if (('A' <= ch) && (ch <= 'Z')): return 1
	if (('0' <= ch) && (ch <= '9')): return 1
	if (ch == '_'): return 1
	if (ch == '-'): return 1
	return 0


# 1 when token appears in the help text at token boundaries (so '-o'
# inside '--bool-ops' or 'arm64' inside 'arm64_darwin' do not count).
int skills_help_has_token(char* token):
	int n = strlen(token)
	int i = 0
	while (skills_help_text[i] != 0):
		int j = 0
		while ((j < n) && (skills_help_text[i + j] == token[j])): j = j + 1
		if (j == n):
			int before_ok = 1
			if (i > 0):
				if (skills_is_token_char(skills_help_text[i - 1] & 255)): before_ok = 0
			int after = skills_help_text[i + n] & 255
			# '=' after a flag stem is a boundary ('--bounds=on');
			# a token char is not ('arm64' vs 'arm64_darwin').
			if (before_ok && (skills_is_token_char(after) == 0)): return 1
		i = i + 1
	return 0


void skills_missing(char* where, int line_no, char* token):
	print_error(c"skills_check: ")
	print_error(where)
	if (line_no > 0):
		print_error(c":")
		print_error(itoa(line_no))
	print_error(c": '")
	print_error(token)
	print_error(c"' is not in the --help output\x0a")
	skills_failures = skills_failures + 1


# One line's worth of doc text (NUL-terminated scratch copy).
int skills_line_is_compiler(char* line):
	if (index_of(line, c"wv2") >= 0): return 1
	if (index_of(line, c"w check") >= 0): return 1
	if (index_of(line, c"w deps") >= 0): return 1
	if (index_of(line, c"w symbols") >= 0): return 1
	if (index_of(line, c"w defhash") >= 0): return 1
	if (index_of(line, c"w reduce") >= 0): return 1
	if (index_of(line, c"w inspect") >= 0): return 1
	if (index_of(line, c"w explain") >= 0): return 1
	if (index_of(line, c"w --debug") >= 0): return 1
	if (index_of(line, c"w --version") >= 0): return 1
	if (index_of(line, c"w --help") >= 0): return 1
	return 0


void skills_scan_line(char* doc, int line_no, char* line):
	if (skills_line_is_compiler(line) == 0): return
	int i = 0
	while (line[i] != 0):
		int ch = line[i] & 255
		int at_boundary = 1
		if (i > 0):
			if (skills_is_token_char(line[i - 1] & 255)): at_boundary = 0
		if ((ch == '-') && at_boundary):
			# Collect the dashes, then the stem up to '=' or a
			# non-token character.
			int start = i
			int has_letter = 0
			while (skills_is_token_char(line[i] & 255)):
				int tc = line[i] & 255
				if ((('a' <= tc) && (tc <= 'z')) || (('A' <= tc) && (tc <= 'Z'))): has_letter = 1
				i = i + 1
			if (has_letter):
				int len = i - start
				char* token = cast(char*, malloc(len + 1))
				for k in range(len): token[k] = line[start + k]
				token[len] = 0
				if (skills_help_has_token(token) == 0): skills_missing(doc, line_no, token)
				free(token)
		else: i = i + 1


void skills_scan_doc(char* doc):
	char* text = file_read_text(doc)
	if (text == 0):
		print_error(c"skills_check: cannot read '")
		print_error(doc)
		print_error(c"'\x0a")
		skills_failures = skills_failures + 1
		return
	int line_no = 1
	int start = 0
	int i = 0
	int scanning = 1
	while (scanning):
		int ch = text[i] & 255
		if ((ch == 10) || (ch == 0)):
			int len = i - start
			char* line = cast(char*, malloc(len + 1))
			for k in range(len): line[k] = text[start + k]
			line[len] = 0
			skills_scan_line(doc, line_no, line)
			free(line)
			line_no = line_no + 1
			start = i + 1
			if (ch == 0): scanning = 0
		i = i + 1
	free(text)


# Every flag, target selector and subcommand word the compiler accepts;
# asserted unconditionally so a gutted help paragraph fails even when no
# doc line happens to mention the flag. Grow this list with the flag
# surface (compiler/compiler.w's help_* functions).
void skills_check_core():
	char* core = c"-o -v -h --help --version --strict --quiet --stats --stats-selfcheck --verbose --bounds --pac --ptx --json --imports --bool-ops --closure --import-root --debug x64 arm64 arm64_darwin win64 wasm check deps symbols defhash reduce inspect explain --timeout-ms --max-tests --sections --symbols --disasm --list --contracts"
	int i = 0
	while (core[i] != 0):
		int start = i
		while ((core[i] != 0) && (core[i] != ' ')): i = i + 1
		int len = i - start
		char* token = cast(char*, malloc(len + 1))
		for k in range(len): token[k] = core[start + k]
		token[len] = 0
		if (skills_help_has_token(token) == 0): skills_missing(c"<core flag list>", 0, token)
		free(token)
		while (core[i] == ' '): i = i + 1


int main(int argc, int argv):
	if (argc < 3):
		println2(c"usage: skills_check <help-output.txt> <doc>...")
		return 1
	char** help_arg = argv + __word_size__
	skills_help_text = file_read_text(*help_arg)
	if (skills_help_text == 0):
		print_error(c"skills_check: cannot read '")
		print_error(*help_arg)
		print_error(c"'\x0a")
		return 1
	skills_check_core()
	for a in range(2, argc):
		char** doc_arg = argv + a * __word_size__
		skills_scan_doc(*doc_arg)
	if (skills_failures > 0):
		print_error(c"skills_check: FAIL (")
		print_error(itoa(skills_failures))
		print_error(c" missing)\x0a")
		return 1
	println(c"skills_check: OK")
	return 0
# wbuild: target=skills_test tag=tests dep=wv2 dep=skills_check data=AGENTS.md data=README.md data=.cursor/skills/w-arm64-qemu/SKILL.md data=.cursor/skills/w-c-import-debug/SKILL.md data=.cursor/skills/w-check-diagnostics/SKILL.md data=.cursor/skills/w-contracts-effects/SKILL.md data=.cursor/skills/w-debug-wdbg/SKILL.md data=.cursor/skills/w-repl-explore/SKILL.md data=.cursor/skills/w-safe-mode/SKILL.md data=.cursor/skills/w-seed-update/SKILL.md data=.cursor/skills/w-select-tests/SKILL.md
# wbuild: step="bin/wv2 --help" stdout_file=bin/skills_help_w.txt expect_stdout="usage: w [x86|x64|arm64|arm64_android|arm64_darwin|arm64_ios|arm64_ios_sim|win64|wasm]" expect_stdout="-h, --help"
# wbuild: step="bin/wv2 check --help" stdout_file=bin/skills_help_check.txt
# wbuild: step="bin/wv2 deps --help" stdout_file=bin/skills_help_deps.txt
# wbuild: step="bin/wv2 symbols --help" stdout_file=bin/skills_help_symbols.txt
# wbuild: step="bin/wv2 defhash --help" stdout_file=bin/skills_help_defhash.txt
# wbuild: step="bin/wv2 reduce --help" stdout_file=bin/skills_help_reduce.txt expect_stdout="usage: w reduce"
# wbuild: step="bin/wv2 inspect --help" stdout_file=bin/skills_help_inspect.txt expect_stdout="usage: w inspect"
# wbuild: step="bin/wv2 explain --help" stdout_file=bin/skills_help_explain.txt expect_stdout="usage: w explain"
# wbuild: step="cat bin/skills_help_w.txt bin/skills_help_check.txt bin/skills_help_deps.txt bin/skills_help_symbols.txt bin/skills_help_defhash.txt bin/skills_help_reduce.txt bin/skills_help_inspect.txt bin/skills_help_explain.txt" stdout_file=bin/skills_help.txt
# wbuild: step="bin/wv2 check -h" expect_stdout="usage: w check [--json]"
# wbuild: step="bin/skills_check bin/skills_help.txt AGENTS.md README.md .cursor/skills/w-arm64-qemu/SKILL.md .cursor/skills/w-c-import-debug/SKILL.md .cursor/skills/w-check-diagnostics/SKILL.md .cursor/skills/w-contracts-effects/SKILL.md .cursor/skills/w-debug-wdbg/SKILL.md .cursor/skills/w-repl-explore/SKILL.md .cursor/skills/w-safe-mode/SKILL.md .cursor/skills/w-seed-update/SKILL.md .cursor/skills/w-select-tests/SKILL.md" expect_stdout="skills_check: OK"
