# wbuild: x64
# The comparison logic of tools/seed_chain.w (docs/release.md, "Seed
# chain"): SEEDS and SHA256SUMS parsing, the per-asset recipes, the
# embedded-path respelling and the MATCH/MISMATCH verdict. Hermetic: the
# rebuild itself needs the network and several compiler builds, so it is
# a release-time step, not a test.
import lib.testing
import tools.seed_chain_lib


char* hash_a():
	return c"77bf8b5cb78db3db94e8d73ca3630bdac172532ddeb859aad400ab4df160274e"


char* hash_b():
	return c"a27106d5777c9f2579fdbb3af0cf1d0054e1adecc86cb930ac42566a413198a0"


char* seeds_text():
	string_builder* s = string_from(c"# Pinned bootstrap seeds.\n#\n# file      tag     asset                 sha256\n")
	string_append(s, c"w           v0.3.0  w-x86_64-linux        ")
	string_append(s, hash_a())
	string_append(s, c"\n\nw_darwin\tv0.3.0\tw-arm64-macos\t")
	string_append(s, hash_b())
	string_append(s, c"\r\nw.exe       v0.3.0  w-x86_64-windows.exe  not-a-hash\n")
	string_append(s, c"short row\n")
	return s.data


void test_seeds_rows():
	list[sc_pin*] rows = sc_seeds_rows(seeds_text())
	# The comment, blank, malformed-hash and short rows are skipped.
	assert_equal(2, rows.length)
	assert_strings_equal(c"w", rows[0].file)
	assert_strings_equal(c"v0.3.0", rows[0].tag)
	assert_strings_equal(c"w-x86_64-linux", rows[0].asset)
	assert_strings_equal(hash_a(), rows[0].sha256)
	# Tabs and a CRLF line end separate fields like spaces do.
	assert_strings_equal(c"w_darwin", rows[1].file)
	assert_strings_equal(hash_b(), rows[1].sha256)
	assert_equal(0, sc_seeds_rows(0).length)
	assert_equal(0, sc_seeds_rows(c"").length)


void test_seeds_lookup():
	char* text = seeds_text()
	assert_strings_equal(c"w-arm64-macos", sc_seeds_by_file(text, c"w_darwin").asset)
	assert1(sc_seeds_by_file(text, c"w.exe") == 0)
	assert1(sc_seeds_by_file(text, c"w_android") == 0)
	assert_strings_equal(hash_a(), sc_seeds_by_asset(text, c"v0.3.0", c"w-x86_64-linux").sha256)
	# The pin only counts for the tag it names.
	assert1(sc_seeds_by_asset(text, c"v0.2.0", c"w-x86_64-linux") == 0)
	assert1(sc_seeds_by_asset(text, c"v0.3.0", c"w-x86-linux") == 0)


void test_prev_tag():
	assert_strings_equal(c"v0.3.0", sc_prev_tag(seeds_text()))
	# No SEEDS file at the tag: the seed was committed in the tree.
	assert_strings_equal(c"tree", sc_prev_tag(0))
	assert1(sc_prev_tag(c"w_darwin v0.1.0 w-arm64-macos nothash\n") == 0)


void test_sums_find():
	string_builder* s = string_from(hash_b())
	string_append(s, c"  w-x86-linux\n")
	string_append(s, hash_a())
	string_append(s, c" *w-x86_64-linux\n")
	string_append(s, c"zz  w-broken\n")
	assert_strings_equal(hash_b(), sc_sums_find(s.data, c"w-x86-linux"))
	# sha256sum's binary-mode marker is not part of the name.
	assert_strings_equal(hash_a(), sc_sums_find(s.data, c"w-x86_64-linux"))
	assert1(sc_sums_find(s.data, c"w-broken") == 0)
	assert1(sc_sums_find(s.data, c"w-arm64-macos") == 0)
	assert1(sc_sums_find(0, c"w-x86-linux") == 0)


void test_is_sha256():
	assert1(sc_is_sha256(hash_a()))
	assert1(!sc_is_sha256(0))
	assert1(!sc_is_sha256(c""))
	assert1(!sc_is_sha256(c"77bf8b5c"))
	# Upper case and a 65th digit are both rejected: the pins are compared as text.
	assert1(!sc_is_sha256(c"77BF8B5CB78DB3DB94E8D73CA3630BDAC172532DDEB859AAD400AB4DF160274E"))
	assert1(!sc_is_sha256(strjoin(hash_a(), c"0")))


void test_sha256_hex():
	assert_strings_equal(c"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", sc_sha256_hex(c"abc", 3))
	assert_strings_equal(c"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", sc_sha256_hex(c"", 0))


void test_assets():
	sc_asset* x64 = sc_asset_find(c"w-x86_64-linux")
	assert_strings_equal(c"verify_x64", x64.target)
	assert_strings_equal(c"bin/wv3_64", x64.host)
	assert1(x64.selector == 0)
	assert_strings_equal(c"wbuild", sc_asset_method(x64))
	assert_strings_equal(c"/home/runner/work/w/w", x64.runner_path)
	assert_strings_equal(c"bin/wv3", sc_asset_find(c"w-x86-linux").host)
	# A 32-bit target is cross-compiled by the 32-bit fixpoint.
	assert_strings_equal(c"bin/wv3", sc_asset_find(c"w-wasm32-wasi.wasm").host)
	sc_asset* mac = sc_asset_find(c"w-arm64-macos")
	assert_strings_equal(c"arm64_darwin", mac.selector)
	assert_strings_equal(c"/Users/runner/work/w/w", mac.runner_path)
	assert_strings_equal(c"cross", sc_asset_method(mac))
	sc_asset* win = sc_asset_find(c"w-x86_64-windows.exe")
	assert_strings_equal(c"cross+path", sc_asset_method(win))
	# The stand-in path must be as long as the one wine reports.
	assert_equal(strlen(win.rewrite_to), strlen(win.rewrite_from))
	assert1(starts_with(win.rewrite_from, win.runner_path))
	assert1(sc_asset_find(c"SHA256SUMS") == 0)


void test_rewrite():
	char* data = strclone(c"x/Z/home/a.w\n/Z/home/b.w /Z/hom")
	int length = strlen(data)
	assert_equal(2, sc_rewrite(data, length, c"/Z/home/", c"Z:/home/"))
	assert_strings_equal(c"xZ:/home/a.w\nZ:/home/b.w /Z/hom", data)
	# A replacement of another length would shift the image: refused.
	assert_equal(0 - 1, sc_rewrite(data, length, c"Z:/home/", c"/home/"))
	assert_equal(0 - 1, sc_rewrite(data, length, c"", c""))
	assert_equal(0, sc_rewrite(data, length, c"absent", c"ABSENT"))
	# Bytes after an embedded NUL are still scanned.
	char* binary = strclone(c"ab.ab")
	binary[2] = 0
	assert_equal(2, sc_rewrite(binary, 5, c"ab", c"cd"))
	assert_equal('c', binary[3])


sc_link* link_new(char* expected, char* published, char* pin, char* got):
	sc_link* l = new sc_link()
	l.tag = c"v0.3.0"
	l.prev = c"v0.1.0"
	l.asset = c"w-x86_64-linux"
	l.method = c"wbuild"
	l.expected = expected
	l.published = published
	l.pin = pin
	l.got = got
	return l


void test_link_match():
	sc_link* pinned = link_new(hash_a(), hash_a(), hash_a(), hash_a())
	assert1(sc_link_problem(pinned) == 0)
	string_builder* want = string_from(c"v0.3.0 v0.1.0 w-x86_64-linux wbuild ")
	string_append(want, hash_a())
	string_append_char(want, ' ')
	string_append(want, hash_a())
	string_append(want, c" MATCH")
	assert_strings_equal(want.data, sc_link_line(pinned))
	# An asset SEEDS does not pin is judged on the other three hashes.
	assert1(sc_link_problem(link_new(hash_a(), hash_a(), 0, hash_a())) == 0)


void test_link_mismatch():
	assert_strings_equal(c"rebuilt bytes differ from the published asset", sc_link_problem(link_new(hash_a(), hash_a(), hash_a(), hash_b())))
	assert_strings_equal(c"SEEDS pin differs from SHA256SUMS", sc_link_problem(link_new(hash_a(), hash_a(), hash_b(), hash_a())))
	# A tampered download is reported as such even when the rebuild agrees with it.
	assert_strings_equal(c"published asset differs from SHA256SUMS", sc_link_problem(link_new(hash_a(), hash_b(), hash_a(), hash_b())))
	assert_strings_equal(c"no SHA256SUMS line for the asset", sc_link_problem(link_new(0, 0, 0, hash_a())))
	assert_strings_equal(c"rebuild failed", sc_link_problem(link_new(hash_a(), hash_a(), 0, 0)))
	char* line = sc_link_line(link_new(hash_a(), hash_a(), 0, 0))
	assert1(ends_with(line, c" - MISMATCH (rebuild failed)"))
	assert1(ends_with(sc_link_line(link_new(hash_a(), hash_a(), hash_a(), hash_b())), c" MISMATCH (rebuilt bytes differ from the published asset)"))
