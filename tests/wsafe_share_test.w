# wbuild: x64
# wbuild: deps=tests/safe_cli_fixture.w deps=compiler/safe_runtime.w
# The checked-share measurement (tools/wsafe_share_lib.w, bin/wsafe_share;
# docs/projects/safe_mode_adoption.md "Checked share").
import lib.testing
import lib.file
import structures.json
import tools.wsafe_share_lib


share_file* scanned(char* text, list[char*] attested):
	share_file* f = new share_file
	f.lines = 0
	f.unsafe_blocks = 0
	f.attested_imports = 0
	share_scan(text, f, attested)
	return f


void test_scan_counts_code_lines_and_unsafe_blocks():
	list[char*] attested = new list[char*]
	char* text = c"# a comment about unsafe: blocks\nimport lib.safe_buffer\nimport tests.audited_module unsafe \"00ff\"\n\n/*\nunsafe:\n*/\nint f():\n\tint x = 0\n\tunsafe:\n\t\tx = 1\n\t# unsafe:\n\t\n\tunsafe: x = 2\n\treturn x\n/* one line */\nint g(): return 0"
	share_file* f = scanned(text, attested)
	# import, import, int f, int x, unsafe:, x = 1, unsafe: x = 2, return, int g
	assert_equal(9, f.lines)
	assert_equal(2, f.unsafe_blocks)
	assert_equal(1, f.attested_imports)
	assert_equal(1, attested.length)
	assert_strings_equal(c"tests/audited_module.w", attested[0])
	free(f)

	share_file* empty = scanned(c"", attested)
	assert_equal(0, empty.lines)
	free(empty)
	share_file* open_comment = scanned(c"/* never closed\nint f(): return 0\n", attested)
	assert_equal(0, open_comment.lines)
	free(open_comment)
	# The word inside an expression or a name is not a block.
	share_file* names = scanned(c"int unsafe_count():\n\treturn 0\nimport lib.unsafe_things\n", attested)
	assert_equal(3, names.lines)
	assert_equal(0, names.unsafe_blocks)
	assert_equal(0, names.attested_imports)
	free(names)
	assert_equal(1, attested.length)


void test_pinned_runtime_is_read_from_the_compiler():
	list[char*] suffixes = share_pinned_suffixes(c"char* safe_runtime_digest(char* path):\n\tif (ends_with(path, c\"/lib/lib.w\")): return c\"aa\"\n\t# note\n\tif (ends_with(path, c\"/lib/__arch__/x64/syscalls.w\")): return c\"bb\"\n\treturn 0\n")
	assert_equal(2, suffixes.length)
	assert_strings_equal(c"/lib/lib.w", suffixes[0])
	assert_strings_equal(c"/lib/__arch__/x64/syscalls.w", suffixes[1])
	assert_equal(1, share_is_pinned(suffixes, c"lib/lib.w"))
	assert_equal(1, share_is_pinned(suffixes, c"lib/__arch__/x64/syscalls.w"))
	assert_equal(0, share_is_pinned(suffixes, c"lib/liblib.w"))
	assert_equal(0, share_is_pinned(suffixes, c"tests/lib.w"))
	assert_equal(0, share_is_pinned(suffixes, c"lib/framing_checked.w"))

	char* runtime = file_read_text(c"compiler/safe_runtime.w")
	assert1(runtime != 0)
	list[char*] real = share_pinned_suffixes(runtime)
	assert1(real.length > 40)
	assert_equal(1, share_is_pinned(real, c"lib/lib.w"))
	assert_equal(1, share_is_pinned(real, c"lib/safe_buffer.w"))
	assert_equal(0, share_is_pinned(real, c"lib/framing_checked.w"))
	free(runtime)


char* step_root(char* step_text, list[char*] deps_args):
	json_value* step = json_parse(step_text)
	assert1(step != 0)
	char* root = share_step_root(step, deps_args)
	if (root != 0): root = strclone(root)
	return root


void test_step_selection():
	list[char*] args = new list[char*]
	assert_strings_equal(c"tests/a.w", step_root(c"{\"cmd\": [\"bin/wv2\", \"x64\", \"--safe\", \"--strict\", \"tests/a.w\", \"-o\", \"bin/a\"]}", args))
	assert_equal(1, args.length)
	assert_strings_equal(c"x64", args[0])
	args.clear()
	assert_strings_equal(c"tests/a.w", step_root(c"{\"cmd\": [\"bin/wv2\", \"check\", \"--json\", \"--safe\", \"arm64_darwin\", \"tests/a.w\"]}", args))
	assert_equal(1, args.length)
	assert_strings_equal(c"arm64_darwin", args[0])
	args.clear()
	assert_strings_equal(c"tests/a.w", step_root(c"{\"cmd\": [\"env\", \"A=1\", \"bin/wv3\", \"--import-root\", \"bin/r\", \"tests/a.w\", \"--safe\", \"-o\", \"bin/o.w\"]}", args))
	assert_equal(2, args.length)
	assert_strings_equal(c"--import-root", args[0])
	assert_strings_equal(c"bin/r", args[1])
	args.clear()
	# Not --safe, a rejection fixture, another tool, another subcommand.
	assert1(step_root(c"{\"cmd\": [\"bin/wv2\", \"tests/a.w\", \"-o\", \"bin/a\"]}", args) == 0)
	assert1(step_root(c"{\"cmd\": [\"bin/wv2\", \"--safe\", \"tests/a.w\"], \"expect_fail\": true}", args) == 0)
	assert1(step_root(c"{\"cmd\": [\"bin/wvm\", \"--safe\", \"tests/a.w\"]}", args) == 0)
	assert1(step_root(c"{\"cmd\": [\"bin/wfixture\", \"bin/wv2\", \"--safe\", \"tests/a.w\"]}", args) == 0)
	assert1(step_root(c"{\"cmd\": [\"bin/wv2\", \"deps\", \"--safe\", \"tests/a.w\"]}", args) == 0)
	assert1(step_root(c"{\"cmd\": [\"bin/a\"]}", args) == 0)
	assert1(step_root(c"{\"stdin\": \"x\"}", args) == 0)


void test_density_and_kinds():
	assert_strings_equal(c"-", share_density(0, 0))
	assert_strings_equal(c"0.0", share_density(0, 500))
	assert_strings_equal(c"24.5", share_density(48, 1963))
	assert_strings_equal(c"1000.0", share_density(3, 3))
	assert_equal(1, share_is_test(c"tests/safe_cli_fixture.w"))
	assert_equal(1, share_is_test(c"lib/framing_test.w"))
	assert_equal(1, share_is_test(c"libs/standard/x/tests/helper.w"))
	assert_equal(0, share_is_test(c"lib/framing_checked.w"))
	assert_equal(0, share_is_test(c"tools/wsafe_share.w"))


# End to end over a two-target manifest: the closure comes from bin/wv2.
void test_measure_counts_checked_sources_only():
	char* runtime = file_read_text(c"compiler/safe_runtime.w")
	assert1(runtime != 0)
	char* manifest = c"{\"targets\": [{\"name\": \"plain\", \"steps\": [{\"cmd\": [\"bin/wv2\", \"tests/safe_cli_fixture.w\", \"-o\", \"bin/x\"]}]}, {\"name\": \"checked\", \"steps\": [{\"cmd\": [\"bin/wv2\", \"--safe\", \"tests/safe_cli_fixture.w\", \"-o\", \"bin/x\"]}, {\"cmd\": [\"bin/wv2\", \"check\", \"--safe\", \"tests/safe_cli_fixture.w\"]}, {\"cmd\": [\"bin/wv2\", \"x64\", \"--safe\", \"tests/no_such_wsafe_share_root.w\"]}]}]}"
	share_report* r = share_measure(manifest, runtime, c"bin/wv2")
	assert1(r != 0)
	assert_equal(1, r.targets)
	# The compile and the check name one root; the missing file is another.
	assert_equal(2, r.roots)
	assert_equal(1, r.unresolved.length)
	assert_strings_equal(c"x64 tests/no_such_wsafe_share_root.w", r.unresolved[0])
	assert1(c"tests/safe_cli_fixture.w" in r.files)
	share_file* fixture = r.files[c"tests/safe_cli_fixture.w"]
	assert_equal(1, fixture.counted)
	assert_strings_equal(c"checked", fixture.target)
	assert1(fixture.lines > 0)
	assert_equal(0, fixture.unsafe_blocks)
	# The runtime it links is trusted, not checked.
	assert1((c"lib/lib.w" in r.files) == 0)
	assert1(r.pinned_seen.length > 0)
	share_totals tests = share_total(r, 1)
	assert_equal(1, tests.files)
	assert_equal(fixture.lines, tests.lines)
	share_totals library = share_total(r, 0)
	assert_equal(0, library.files)
	char* text = share_render(r, 1)
	assert_contains(text, c"### Checked share (`--safe`)")
	assert_contains(text, c"| Libraries and tools | 0 | 0 | 0 | - |")
	assert_contains(text, c"1 build targets compile or check 2 roots under `--safe`.")
	assert_contains(text, c"1 roots could not be listed")
	assert_contains(text, c"| `tests/safe_cli_fixture.w` |")
	free(text)
	free(runtime)
	assert1(share_measure(c"[1, 2]", c"", c"bin/wv2") == 0)
	assert1(share_measure(c"{\"targets\": 3}", c"", c"bin/wv2") == 0)
	assert1(share_measure(c"{", c"", c"bin/wv2") == 0)
