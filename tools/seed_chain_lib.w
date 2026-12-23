/*
seed_chain_lib: the parsing and comparison half of tools/seed_chain.w.

Nothing here touches the network, git or a compiler, so
tests/seed_chain_test.w covers it hermetically. The tool supplies the
texts (a SEEDS file, a release's SHA256SUMS) and the rebuilt bytes; this
file says which release asset is built how, what the pins say, and
whether a link of the chain holds.

A link is one release asset: the tag it was published under, the tag of
the seed that bootstrapped that tag, and four hashes that must agree:

	expected   the asset's line in the tag's SHA256SUMS
	published  sha256 of the asset as downloaded
	pin        the SEEDS row naming (tag, asset), when SEEDS pins it
	got        sha256 of the bytes rebuilt from the tag's source
*/
import lib.lib
import lib.sha256
import structures.string


# How one release asset is reproduced on a Linux x86-64 host. Release
# binaries embed the absolute path of the checkout that compiled them
# (the auto-imported runtime everywhere, every source on the macOS and
# Windows legs), so the rebuild has to see its source tree at the path
# the release runner used. runner_path is that path; the tool makes its
# scratch tree appear there inside a private mount namespace. For the
# Windows asset, whose runner path ("Z:/home/...", under wine) cannot
# exist on Linux, it is a path of the same length, and
# rewrite_from/rewrite_to turn its spelling into the runner's in the
# output bytes.
struct sc_asset:
	char* name          # release asset name
	char* runner_path   # where the build must see the tag's source
	char* target        # the tag's own ./wbuild target for the host stage
	char* host          # the verified fixpoint that target leaves behind
	char* selector      # 0: host is the asset; else `host selector w.w -o out`
	char* rewrite_from  # 0, or the runner_path spelling to replace in the output
	char* rewrite_to    # its replacement, the same length


sc_asset* sc_asset_new(char* name, char* runner_path, char* target, char* host, char* selector):
	sc_asset* a = new sc_asset()
	a.name = name
	a.runner_path = runner_path
	a.target = target
	a.host = host
	a.selector = selector
	a.rewrite_from = 0
	a.rewrite_to = 0
	return a


# The recipe for a published asset name, or 0 for a name this tool does
# not know. The two Linux compilers are what release.yml publishes from
# `./wbuild verify_x64` (bin/wv3_64) and from the x86 chain (bin/wv3).
# The rest are cross-compiled by the Linux fixpoint whose word size
# matches the target's: a 32-bit host cannot fold a constant wider than
# its word, so a win64 compiler cross-built by the 32-bit bin/wv2 is
# correct but not byte-identical to the natively hosted one.
sc_asset* sc_asset_find(char* name):
	char* runner = c"/home/runner/work/w/w"
	if (strcmp(name, c"w-x86_64-linux") == 0): return sc_asset_new(name, runner, c"verify_x64", c"bin/wv3_64", 0)
	if (strcmp(name, c"w-x86-linux") == 0): return sc_asset_new(name, runner, c"verify", c"bin/wv3", 0)
	if (strcmp(name, c"w-wasm32-wasi.wasm") == 0): return sc_asset_new(name, runner, c"verify", c"bin/wv3", c"wasm")
	if (strcmp(name, c"w-arm64-linux") == 0): return sc_asset_new(name, runner, c"verify_x64", c"bin/wv3_64", c"arm64")
	if (strcmp(name, c"w-arm64-macos") == 0):
		return sc_asset_new(name, c"/Users/runner/work/w/w", c"verify_x64", c"bin/wv3_64", c"arm64_darwin")
	if (strcmp(name, c"w-x86_64-windows.exe") == 0):
		sc_asset* a = sc_asset_new(name, c"/Z/home/runner/work/w/w", c"verify_x64", c"bin/wv3_64", c"win64")
		a.rewrite_from = c"/Z/home/runner/work/w/w/"
		a.rewrite_to = c"Z:/home/runner/work/w/w/"
		return a
	return 0


# The word printed for how an asset was reproduced: "wbuild" is the
# release workflow's own recipe, "cross" a cross-compile by the Linux
# fixpoint (the release built it natively on another OS), "cross+path"
# a cross-compile whose embedded checkout path was respelled.
char* sc_asset_method(sc_asset* a):
	if (a.selector == 0): return c"wbuild"
	if (a.rewrite_from != 0): return c"cross+path"
	return c"cross"


char* sc_clone(char* start, int length):
	char* out = cast(char*, malloc(length + 1))
	for i in range(length): out[i] = start[i]
	out[length] = 0
	return out


# Offset of the newline or NUL that ends the line starting at start.
int sc_line_end(char* text, int start):
	int pos = start
	while (text[pos] != 0 && text[pos] != '\n'): pos = pos + 1
	return pos


int sc_is_blank(int c):
	return c == ' ' || c == 9 || c == 13


# The index-th (0-based) blank-separated field of text[start..end),
# malloc'd, or 0 when the line has fewer fields.
char* sc_field(char* text, int start, int end, int index):
	int pos = start
	int field = 0
	while (pos < end):
		while (pos < end && sc_is_blank(text[pos])): pos = pos + 1
		int begin = pos
		while (pos < end && !sc_is_blank(text[pos])): pos = pos + 1
		if (pos > begin):
			if (field == index): return sc_clone(text + begin, pos - begin)
			field = field + 1
	return 0


# 1 when s is exactly 64 lowercase hex digits.
int sc_is_sha256(char* s):
	if (s == 0): return 0
	if (strlen(s) != 64): return 0
	for i in range(64):
		int c = s[i]
		int digit = c >= '0' && c <= '9'
		int letter = c >= 'a' && c <= 'f'
		if (!digit && !letter): return 0
	return 1


# One row of SEEDS: "file tag asset sha256".
struct sc_pin:
	char* file
	char* tag
	char* asset
	char* sha256


# Every well-formed row of a SEEDS text, in file order. Comment lines,
# blank lines and rows without a valid sha256 are skipped.
list[sc_pin*] sc_seeds_rows(char* text):
	list[sc_pin*] rows = new list[sc_pin*]
	if (text == 0): return rows
	int start = 0
	while (text[start] != 0):
		int end = sc_line_end(text, start)
		char* file = sc_field(text, start, end, 0)
		if (file != 0 && file[0] != '#'):
			char* sha = sc_field(text, start, end, 3)
			if (sc_is_sha256(sha)):
				sc_pin* row = new sc_pin()
				row.file = file
				row.tag = sc_field(text, start, end, 1)
				row.asset = sc_field(text, start, end, 2)
				row.sha256 = sha
				rows.push(row)
		start = end
		if (text[start] == '\n'): start = start + 1
	return rows


# The row pinning the seed file (e.g. "w"), or 0.
sc_pin* sc_seeds_by_file(char* text, char* file):
	list[sc_pin*] rows = sc_seeds_rows(text)
	for sc_pin* row in rows:
		if (strcmp(row.file, file) == 0): return row
	return 0


# The row pinning asset at tag, or 0 when SEEDS does not pin that asset.
sc_pin* sc_seeds_by_asset(char* text, char* tag, char* asset):
	list[sc_pin*] rows = sc_seeds_rows(text)
	for sc_pin* row in rows:
		if (strcmp(row.tag, tag) == 0 && strcmp(row.asset, asset) == 0): return row
	return 0


# The tag whose seed bootstrapped a release, read from the SEEDS file at
# that release's tag: its "w" row. A tag with no SEEDS file (text 0)
# carried its seed in the tree, which is spelled "tree". 0 when the file
# exists but has no "w" row.
char* sc_prev_tag(char* seeds_text):
	if (seeds_text == 0): return c"tree"
	sc_pin* row = sc_seeds_by_file(seeds_text, c"w")
	if (row == 0): return 0
	return row.tag


# The hash sha256sum recorded for name in a SHA256SUMS text ("hash  name"
# or "hash *name" per line), or 0 when the name is absent or its hash is
# malformed.
char* sc_sums_find(char* text, char* name):
	if (text == 0): return 0
	int start = 0
	while (text[start] != 0):
		int end = sc_line_end(text, start)
		char* listed = sc_field(text, start, end, 1)
		if (listed != 0):
			if (listed[0] == '*'): listed = listed + 1
			if (strcmp(listed, name) == 0):
				char* hash = sc_field(text, start, end, 0)
				if (sc_is_sha256(hash)): return hash
				return 0
		start = end
		if (text[start] == '\n'): start = start + 1
	return 0


# sha256 of length bytes at data as 64 lowercase hex digits (malloc'd).
char* sc_sha256_hex(char* data, int length):
	char* digest = cast(char*, malloc(32))
	sha256(data, length, digest)
	char* out = cast(char*, malloc(65))
	char* digits = c"0123456789abcdef"
	for i in range(32):
		int b = digest[i] & 255
		out[i * 2] = digits[(b >> 4) & 15]
		out[i * 2 + 1] = digits[b & 15]
	out[64] = 0
	free(digest)
	return out


# Replace every occurrence of from in data[0..length) with to, in place.
# Returns the number of replacements, or -1 when the two spellings differ
# in length (the bytes would shift, so nothing is changed).
int sc_rewrite(char* data, int length, char* from, char* to):
	int n = strlen(from)
	if (n == 0 || n != strlen(to)): return 0 - 1
	int count = 0
	int pos = 0
	while (pos + n <= length):
		int same = 1
		int i = 0
		while (same && i < n):
			if (data[pos + i] != from[i]): same = 0
			i = i + 1
		if (same):
			for j in range(n): data[pos + j] = to[j]
			count = count + 1
			pos = pos + n
		else: pos = pos + 1
	return count


struct sc_link:
	char* tag
	char* prev       # the seed's tag, or "tree"
	char* asset
	char* method     # sc_asset_method
	char* expected   # SHA256SUMS line, 0 when the release lists no such asset
	char* published  # sha256 of the downloaded asset
	char* pin        # SEEDS pin for (tag, asset), 0 when not pinned
	char* got        # sha256 of the rebuilt bytes, 0 when the rebuild failed


int sc_same_hash(char* a, char* b):
	if (a == 0 || b == 0): return 0
	return strcmp(a, b) == 0


# 0 when the link holds, otherwise the first reason it does not. The
# published record is checked against itself before the rebuild is
# compared, so a tampered asset is not reported as a build difference.
char* sc_link_problem(sc_link* l):
	if (!sc_is_sha256(l.expected)): return c"no SHA256SUMS line for the asset"
	if (!sc_same_hash(l.published, l.expected)): return c"published asset differs from SHA256SUMS"
	if (l.pin != 0 && !sc_same_hash(l.pin, l.expected)): return c"SEEDS pin differs from SHA256SUMS"
	if (l.got == 0): return c"rebuild failed"
	if (!sc_same_hash(l.got, l.expected)): return c"rebuilt bytes differ from the published asset"
	return 0


char* sc_or_dash(char* s):
	if (s == 0): return c"-"
	return s


# The report line: tag, seed tag, asset, method, expected sha256, rebuilt
# sha256, then MATCH or MISMATCH with the reason. No trailing newline.
char* sc_link_line(sc_link* l):
	string_builder* out = string_new()
	string_append(out, l.tag)
	string_append_char(out, ' ')
	string_append(out, l.prev)
	string_append_char(out, ' ')
	string_append(out, l.asset)
	string_append_char(out, ' ')
	string_append(out, l.method)
	string_append_char(out, ' ')
	string_append(out, sc_or_dash(l.expected))
	string_append_char(out, ' ')
	string_append(out, sc_or_dash(l.got))
	char* problem = sc_link_problem(l)
	if (problem == 0): string_append(out, c" MATCH")
	else:
		string_append(out, c" MISMATCH (")
		string_append(out, problem)
		string_append_char(out, ')')
	return out.data
