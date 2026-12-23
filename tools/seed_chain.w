# wbuild: binary=seed_chain tag=tests
/*
seed_chain: check that a release's compiler binaries are what its tagged
source produces when bootstrapped from the seed that tag pinned.

	seed_chain [options] <tag> <prev-tag|tree> <scratch-dir>
	seed_chain [options] --chain <scratch-dir>

One link is one release asset. For each, the tool

 1. extracts the source at <tag> (`git archive`, so no worktree is
    registered) into <scratch>/build/<tag>/<asset>,
 2. installs the previous seed as ./w: the asset of release <prev-tag>
    that <tag>'s own SEEDS file names, checked against that pin and
    against <prev-tag>'s SHA256SUMS; `tree` means the seed committed in
    the tag's tree (v0.1.0, before SEEDS existed),
 3. runs the tag's own `./wbuild <target>`, as release.yml does, and for
    the assets a non-Linux runner built, cross-compiles w.w with the
    resulting fixpoint (the recipes are in tools/seed_chain_lib.w),
 4. prints one line: tag, seed tag, asset, method, expected sha256,
    rebuilt sha256, MATCH or MISMATCH.

The expected hash is the asset's line in the tag's SHA256SUMS; the
downloaded asset and any row of the pins file (--pins, default ./SEEDS)
naming the same tag and asset must agree with it.

--chain checks every row of the pins file and then follows each seed
back through the SEEDS file at its tag until it reaches a seed that was
committed in a tree.

Release binaries embed the absolute path of the checkout that compiled
them, so step 3 runs in a private mount namespace (`unshare -m`) whose
root is a tmpfs holding the host's system directories and the scratch
tree bound at the release runner's path (/home/runner/work/w/w and its
macOS and Windows counterparts). Nothing outside the scratch directory
is created or changed, and the mounts end with the build. That needs
root; --sudo runs just that step through `sudo -n`.

Options:
	--asset NAME    asset to check (repeatable; default w-x86_64-linux;
	                `all` = every asset in the tag's SHA256SUMS)
	--repo DIR      git repository holding the tags (default .)
	--pins FILE     SEEDS file whose pins are compared (default SEEDS)
	--sudo          enter the mount namespace through `sudo -n`
	--in-place      build at the scratch path, with no namespace. The
	                binaries then embed that path, so this cannot MATCH;
	                it is for looking at the difference without root
	--offline       never download; use <scratch>/assets/<tag>/<name>

Release assets and SHA256SUMS are fetched with curl from
https://github.com/reardan/w/releases/download/<tag>/<name> into
<scratch>/assets/<tag>/ and reused from there, so a pre-filled scratch
directory makes a run offline. The tool needs git, tar, curl, unshare,
mount and chroot on PATH and a Linux x86-64 host.

Exit status: 0 every link matched, 1 a link did not, 2 the run could not
be set up. docs/release.md ("Seed chain") records the last full run.
*/
import tools.host_tools
import tools.seed_chain_lib


char* sc_repo
char* sc_scratch
char* sc_pins_text
int sc_in_place
int sc_sudo
int sc_offline
int sc_links
int sc_bad
int sc_respelled  # embedded paths rewritten by the latest sc_rebuild


void sc_die(char* message, char* detail):
	print2(c"seed_chain: ")
	print2(message)
	println2(detail)
	ht_cleanup()
	exit(2)


void sc_note(char* a, char* b):
	print2(c"seed_chain: ")
	print2(a)
	println2(b)


int sc_mkdirs(char* path):
	if (strlen(path) == 0 || strcmp(path, c"/") == 0 || strcmp(path, c".") == 0): return 1
	if (shutil_is_dir(path)): return 1
	char* parent = path_dirname(path)
	int ok = sc_mkdirs(parent)
	free(parent)
	if (!ok): return 0
	mkdir(path, 493)
	return shutil_is_dir(path)


list[char*] sc_cmd(char* a, char* b, char* c, char* d):
	list[char*] command = new list[char*]
	command.push(a)
	if (b != 0): command.push(b)
	if (c != 0): command.push(c)
	if (d != 0): command.push(d)
	return command


process_result* sc_run(list[char*] command, char* cwd, int timeout_ms):
	spawn_options* options = spawn_options_new()
	options.cwd = cwd
	return ht_run(command, options, 0, timeout_ms)


void sc_require_ok(process_result* r, char* what):
	if (r.status == 0): return
	print2(r.stdout_text)
	print2(r.stderr_text)
	sc_die(c"failed: ", what)


# `git show <tag>:<path>` from the repository, or 0 when the tag has no
# such file.
char* sc_git_show(char* tag, char* path):
	list[char*] command = sc_cmd(c"git", c"show", strjoin(strjoin(tag, c":"), path), 0)
	process_result* r = sc_run(command, sc_repo, 60000)
	if (r.status != 0): return 0
	return r.stdout_text


void sc_require_tag(char* tag):
	list[char*] command = sc_cmd(c"git", c"rev-parse", c"--verify", c"--quiet")
	command.push(strjoin(tag, c"^{commit}"))
	process_result* r = sc_run(command, sc_repo, 60000)
	if (r.status != 0): sc_die(c"no such tag in the repository (git fetch origin tag <name>): ", tag)


# The local copy of a release file, downloading it on first use.
char* sc_fetch(char* tag, char* name):
	char* dir = path_join(path_join(sc_scratch, c"assets"), tag)
	char* path = path_join(dir, name)
	if (path_exists(path)): return path
	if (sc_offline): sc_die(c"--offline and no local copy of ", path)
	if (!sc_mkdirs(dir)): sc_die(c"cannot create ", dir)
	string_builder* url = string_from(c"https://github.com/reardan/w/releases/download/")
	string_append(url, tag)
	string_append_char(url, '/')
	string_append(url, name)
	char* part = strjoin(path, c".part")
	list[char*] command = sc_cmd(c"curl", c"-fsSL", c"-o", part)
	command.push(url.data)
	process_result* r = sc_run(command, 0, 600000)
	if (r.status != 0):
		unlink(part)
		print2(r.stderr_text)
		sc_die(c"cannot download ", url.data)
	if (rename(part, path) != 0): sc_die(c"cannot rename into place: ", path)
	return path


char* sc_file_sha256(char* path):
	string_builder* data = ht_read(path)
	return sc_sha256_hex(data.data, data.length)


# A release file's hash per its own release's SHA256SUMS, after checking
# the downloaded bytes against it. Dies when they disagree: nothing built
# from a seed that fails its own checksum is worth comparing.
char* sc_checked_seed(char* tag, char* name, char* pinned):
	char* sums = ht_read(sc_fetch(tag, c"SHA256SUMS")).data
	char* listed = sc_sums_find(sums, name)
	char* actual = sc_file_sha256(sc_fetch(tag, name))
	if (!sc_same_hash(listed, actual)): sc_die(c"seed does not match its release's SHA256SUMS: ", name)
	if (pinned != 0 && !sc_same_hash(pinned, actual)): sc_die(c"seed does not match the SEEDS pin at the tag being rebuilt: ", name)
	return actual


# Runs inside `unshare -m`: $1 an empty directory to mount the new root
# on, $2 the source tree, $3 the path it must appear at, then the
# command. The new root is a tmpfs with the host's system directories
# bound in, so the only writable host path the build can reach is the
# tree. The mounts are private to the namespace and end with it.
char* sc_namespace_script():
	string_builder* s = string_from(c"set -e\n")
	string_append(s, c"root=$1\ntree=$2\nat=$3\nshift 3\n")
	string_append(s, c"mount -t tmpfs none \"$root\"\n")
	string_append(s, c"for d in bin sbin lib lib32 lib64 libx32 usr etc dev proc; do\n")
	string_append(s, c"if [ -L \"/$d\" ]; then cp -P \"/$d\" \"$root/$d\"\n")
	string_append(s, c"elif [ -d \"/$d\" ]; then mkdir \"$root/$d\"; mount --rbind \"/$d\" \"$root/$d\"; fi\n")
	string_append(s, c"done\n")
	string_append(s, c"mkdir -p \"$root/tmp\" \"$root$at\"\n")
	string_append(s, c"mount --bind \"$tree\" \"$root$at\"\n")
	string_append(s, c"exec chroot \"$root\" /bin/sh -c 'cd \"$0\" && exec \"$@\"' \"$at\" \"$@\"\n")
	return s.data


# Run command with the tree as its working directory, seen at the
# release runner's path unless --in-place.
process_result* sc_run_at(char* tree, char* at, list[char*] command, int timeout_ms):
	if (sc_in_place): return sc_run(command, tree, timeout_ms)
	char* root = path_join(sc_scratch, c"root")
	if (!sc_mkdirs(root)): sc_die(c"cannot create ", root)
	list[char*] full = new list[char*]
	if (sc_sudo):
		full.push(c"sudo")
		full.push(c"-n")
	full.push(c"unshare")
	full.push(c"-m")
	full.push(c"sh")
	full.push(c"-c")
	full.push(sc_namespace_script())
	full.push(c"sh")
	full.push(root)
	full.push(tree)
	full.push(at)
	for char* word in command: full.push(word)
	return sc_run(full, 0, timeout_ms)


# A fresh scratch tree holding the tag's source.
char* sc_prepare_tree(char* tag, char* asset_name):
	char* tree = path_join(path_join(path_join(sc_scratch, c"build"), tag), asset_name)
	if (shutil_is_dir(tree) && shutil_rmtree(tree) != 0): sc_die(c"cannot empty ", tree)
	if (!sc_mkdirs(tree)): sc_die(c"cannot create ", tree)
	char* tar = path_join(sc_scratch, strjoin(tag, c".tar"))
	list[char*] archive = sc_cmd(c"git", c"archive", c"--format=tar", c"-o")
	archive.push(tar)
	archive.push(tag)
	sc_require_ok(sc_run(archive, sc_repo, 600000), c"git archive")
	list[char*] extract = sc_cmd(c"tar", c"-xf", tar, c"-C")
	extract.push(tree)
	sc_require_ok(sc_run(extract, 0, 600000), c"tar -xf")
	unlink(tar)
	return tree


# Rebuild one asset and return the sha256 of the result, or 0 when a
# build step failed (its output is printed).
char* sc_rebuild(char* tag, sc_asset* asset, char* seed_path):
	char* tree = sc_prepare_tree(tag, asset.name)
	char* seed = path_join(tree, c"w")
	if (seed_path != 0):
		if (shutil_copyfile(seed_path, seed) != 0): sc_die(c"cannot install the seed as ", seed)
	else if (!path_exists(seed)): sc_die(c"the tag's tree carries no ./w seed: ", tag)
	chmod(seed, 493)
	sc_note(strjoin(strjoin(tag, c": ./wbuild "), asset.target), strjoin(c" for ", asset.name))
	process_result* built = sc_run_at(tree, asset.runner_path, sc_cmd(c"sh", c"./wbuild", asset.target, 0), 3600000)
	if (built.status != 0):
		print2(built.stdout_text)
		print2(built.stderr_text)
		int namespace_failed = ht_contains(built.stderr_text, c"unshare") || ht_contains(built.stderr_text, c"mount")
		if (!sc_in_place && namespace_failed):
			sc_note(c"the build runs under `unshare -m`, which needs root: ", c"pass --sudo, or --in-place to build without it")
		return 0
	char* out = path_join(tree, asset.host)
	if (asset.selector != 0):
		out = path_join(tree, c"bin/seed_chain_out")
		list[char*] cross = sc_cmd(asset.host, asset.selector, c"w.w", c"-o")
		cross.push(c"bin/seed_chain_out")
		process_result* crossed = sc_run_at(tree, asset.runner_path, cross, 3600000)
		if (crossed.status != 0):
			print2(crossed.stdout_text)
			print2(crossed.stderr_text)
			return 0
	string_builder* data = ht_read(out)
	sc_respelled = 0
	if (asset.rewrite_from != 0 && !sc_in_place):
		sc_respelled = sc_rewrite(data.data, data.length, asset.rewrite_from, asset.rewrite_to)
	return sc_sha256_hex(data.data, data.length)


# Check one link, print its line, and return the seed's tag ("tree" when
# the tag carried its seed) so a chain walk can continue from it.
# prev 0 means "whatever the tag's SEEDS says".
char* sc_check(char* tag, char* prev, char* asset_name):
	sc_require_tag(tag)
	sc_asset* asset = sc_asset_find(asset_name)
	if (asset == 0): sc_die(c"unknown asset (see tools/seed_chain_lib.w): ", asset_name)
	char* seeds_at_tag = sc_git_show(tag, c"SEEDS")
	char* pinned_prev = sc_prev_tag(seeds_at_tag)
	if (pinned_prev == 0): sc_die(c"SEEDS at the tag has no row for w: ", tag)
	if (prev == 0): prev = pinned_prev
	char* seed_path = 0
	if (strcmp(prev, c"tree") != 0):
		if (seeds_at_tag == 0): sc_die(c"the tag has no SEEDS file; its seed is in its tree, pass `tree`: ", tag)
		sc_pin* row = sc_seeds_by_file(seeds_at_tag, c"w")
		char* pinned_hash = row.sha256
		if (strcmp(prev, pinned_prev) != 0):
			sc_note(strjoin(strjoin(c"note: SEEDS at ", tag), c" pins w to "), strjoin(pinned_prev, strjoin(c", not ", prev)))
			pinned_hash = 0
		sc_checked_seed(prev, row.asset, pinned_hash)
		seed_path = sc_fetch(prev, row.asset)
	else if (seeds_at_tag != 0): sc_note(c"note: building from the tree's ./w although the tag has a SEEDS file: ", tag)
	sc_link* link = new sc_link()
	link.tag = tag
	link.prev = prev
	link.asset = asset_name
	link.method = sc_asset_method(asset)
	link.expected = sc_sums_find(ht_read(sc_fetch(tag, c"SHA256SUMS")).data, asset_name)
	link.published = 0
	if (link.expected != 0): link.published = sc_file_sha256(sc_fetch(tag, asset_name))
	link.pin = 0
	sc_pin* pin = sc_seeds_by_asset(sc_pins_text, tag, asset_name)
	if (pin != 0): link.pin = pin.sha256
	link.got = sc_rebuild(tag, asset, seed_path)
	# v0.1.0 and v0.2.0 embedded no checkout path in the Windows binary,
	# so nothing was respelled there: report what was actually done.
	if (asset.rewrite_from != 0 && sc_respelled < 1): link.method = c"cross"
	println(sc_link_line(link))
	sc_links = sc_links + 1
	if (sc_link_problem(link) != 0): sc_bad = sc_bad + 1
	return prev


struct sc_todo:
	char* tag
	char* asset


int sc_todo_has(list[sc_todo*] todo, char* tag, char* asset):
	for sc_todo* t in todo:
		if (strcmp(t.tag, tag) == 0 && strcmp(t.asset, asset) == 0): return 1
	return 0


void sc_todo_add(list[sc_todo*] todo, char* tag, char* asset):
	if (sc_todo_has(todo, tag, asset)): return
	sc_todo* t = new sc_todo()
	t.tag = tag
	t.asset = asset
	todo.push(t)


# Every pinned seed, then each seed's own seed, back to a tree seed.
void sc_chain():
	list[sc_todo*] todo = new list[sc_todo*]
	list[sc_pin*] pins = sc_seeds_rows(sc_pins_text)
	if (pins.length == 0): sc_die(c"the pins file has no rows", c"")
	for sc_pin* pin in pins: sc_todo_add(todo, pin.tag, pin.asset)
	int next = 0
	while (next < todo.length):
		sc_todo* t = todo[next]
		next = next + 1
		char* prev = sc_check(t.tag, 0, t.asset)
		if (strcmp(prev, c"tree") != 0):
			sc_pin* row = sc_seeds_by_file(sc_git_show(t.tag, c"SEEDS"), c"w")
			sc_todo_add(todo, prev, row.asset)


void sc_usage():
	println2(c"usage: seed_chain [--asset NAME]... [--repo DIR] [--pins FILE] [--sudo] [--in-place] [--offline] <tag> <prev-tag|tree> <scratch-dir>")
	println2(c"       seed_chain [options] --chain <scratch-dir>")
	exit(2)


int main(int argc, int argv):
	args_init(argc, argv)
	list[char*] assets = new list[char*]
	list[char*] positional = new list[char*]
	char* pins_path = c"SEEDS"
	sc_repo = c"."
	int chain = 0
	int i = 1
	while (i < argc):
		char* arg = args_get(i)
		char* value = args_get(i + 1)
		if (strcmp(arg, c"--chain") == 0): chain = 1
		else if (strcmp(arg, c"--sudo") == 0): sc_sudo = 1
		else if (strcmp(arg, c"--in-place") == 0): sc_in_place = 1
		else if (strcmp(arg, c"--offline") == 0): sc_offline = 1
		else if (arg[0] == '-'):
			if (value == 0): sc_usage()
			if (strcmp(arg, c"--asset") == 0): assets.push(value)
			else if (strcmp(arg, c"--repo") == 0): sc_repo = value
			else if (strcmp(arg, c"--pins") == 0): pins_path = value
			else: sc_usage()
			i = i + 1
		else: positional.push(arg)
		i = i + 1
	if (chain && (positional.length != 1 || assets.length != 0)): sc_usage()
	if (!chain && positional.length != 3): sc_usage()
	sc_repo = tempfile_abspath(sc_repo)
	sc_scratch = tempfile_abspath(positional[positional.length - 1])
	if (!sc_mkdirs(sc_scratch)): sc_die(c"cannot create the scratch directory ", sc_scratch)
	sc_pins_text = file_read_text(pins_path)
	if (sc_pins_text == 0): sc_note(c"note: no pins file, so no SEEDS pin is compared: ", pins_path)
	if (chain): sc_chain()
	else:
		char* tag = positional[0]
		char* prev = positional[1]
		if (assets.length == 0): assets.push(c"w-x86_64-linux")
		if (assets.length == 1 && strcmp(assets[0], c"all") == 0):
			assets = new list[char*]
			sc_require_tag(tag)
			char* sums = ht_read(sc_fetch(tag, c"SHA256SUMS")).data
			int start = 0
			while (sums[start] != 0):
				int end = sc_line_end(sums, start)
				char* name = sc_field(sums, start, end, 1)
				if (name != 0): assets.push(name)
				start = end
				if (sums[start] == '\n'): start = start + 1
		for char* name in assets: sc_check(tag, prev, name)
	print(c"seed_chain: ")
	print(itoa(sc_links))
	print(c" links checked, ")
	print(itoa(sc_bad))
	println(c" mismatched")
	ht_cleanup()
	if (sc_bad != 0): return 1
	return 0
