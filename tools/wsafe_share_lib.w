/*
The measurement behind bin/wsafe_share (tools/wsafe_share.w): which
sources some build target compiles or checks under --safe, how many code
lines they hold, and how many unsafe: blocks
(docs/projects/safe_mode_adoption.md, "Checked share").

A source is counted when a manifest step runs the compiler with --safe
on a root whose import closure contains it, and the checker does not
trust it: the audited runtime pinned in compiler/safe_runtime.w and
modules imported with an attestation (`import m unsafe "<sha256>"`) are
excluded. A step marked expect_fail is a rejection fixture, not a
compile, and is skipped. Compiles a test program starts itself (a
process spawned from a test binary) are not manifest steps and are not
seen.
*/
import lib.lib
import lib.file
import lib.process
import lib.str
import structures.json
import structures.string


struct share_file:
	char* path
	int lines              # code lines: not blank, not comment
	int unsafe_blocks
	int attested_imports
	int counted            # 1: checked by at least one --safe step
	char* target           # first target whose --safe step reaches it


struct share_report:
	map[char*, share_file*] files
	int targets            # targets with at least one --safe step
	int roots              # distinct (target selector, root) pairs
	list[char*] unresolved # roots whose imports could not be listed
	map[char*, int] pinned_seen
	map[char*, int] attested_seen


struct share_totals:
	int files
	int lines
	int unsafe_blocks


char* share_take(string_builder* s):
	char* data = s.data
	free(s)
	return data


share_report* share_report_new():
	share_report* r = new share_report
	r.files = new map[char*, share_file*]
	r.targets = 0
	r.roots = 0
	r.unresolved = new list[char*]
	r.pinned_seen = new map[char*, int]
	r.attested_seen = new map[char*, int]
	return r


# 1 when the bytes at text[at] are `word`.
int share_at(char* text, int at, char* word):
	int i = 0
	while (word[i] != 0):
		if (text[at + i] != word[i]): return 0
		i = i + 1
	return 1


# The module of an attested import on the line text[at:end], as a source
# path ("lib.x" -> "lib/x.w"), or 0 when the line is not one.
char* share_attested_module(char* text, int at, int end):
	if (share_at(text, at, c"import ") == 0): return 0
	int name = at + 7
	while ((name < end) && (text[name] == ' ')): name = name + 1
	int stop = name
	while ((stop < end) && (text[stop] != ' ') && (text[stop] != '\t') && (text[stop] != '\r')): stop = stop + 1
	int attested = 0
	int i = stop
	while (i < end):
		if (share_at(text, i, c" unsafe \"")): attested = 1
		i = i + 1
	if ((attested == 0) || (stop == name)): return 0
	string_builder* path = string_new()
	for k in range(name, stop):
		if (text[k] == '.'): string_append_char(path, '/')
		else: string_append_char(path, text[k])
	string_append(path, c".w")
	return share_take(path)


# Counts code lines and unsafe: blocks of one source text into f, and
# appends the modules it imports with an attestation to attested.
void share_scan(char* text, share_file* f, list[char*] attested):
	int i = 0
	int in_comment = 0
	while (text[i] != 0):
		int start = i
		while ((text[i] != 0) && (text[i] != '\n')): i = i + 1
		int a = start
		while ((a < i) && ((text[a] == '\t') || (text[a] == ' ') || (text[a] == '\r'))): a = a + 1
		if (in_comment):
			for k in range(a, i):
				if (share_at(text, k, c"*/")): in_comment = 0
		else if (a == i):
			# blank
			a = i
		else if (text[a] == '#'):
			# comment
			a = i
		else if (share_at(text, a, c"/*")):
			in_comment = 1
			for k in range(a + 2, i):
				if (share_at(text, k, c"*/")): in_comment = 0
		else:
			f.lines = f.lines + 1
			if (share_at(text, a, c"unsafe:")): f.unsafe_blocks = f.unsafe_blocks + 1
			char* module = share_attested_module(text, a, i)
			if (module != 0):
				f.attested_imports = f.attested_imports + 1
				attested.push(module)
		if (text[i] == '\n'): i = i + 1


# The path suffixes compiler/safe_runtime.w pins ("/lib/lib.w", ...).
list[char*] share_pinned_suffixes(char* runtime_source):
	list[char*] out = new list[char*]
	char* needle = c"ends_with(path, c\""
	int i = 0
	while (runtime_source[i] != 0):
		if (share_at(runtime_source, i, needle)):
			int start = i + strlen(needle)
			int end = start
			while ((runtime_source[end] != 0) && (runtime_source[end] != '"')): end = end + 1
			out.push(str_copy_range(runtime_source, start, end))
			i = end
		else: i = i + 1
	return out


int share_is_pinned(list[char*] suffixes, char* path):
	char* rooted = strjoin(c"/", path)
	int found = 0
	for char* suffix in suffixes:
		if (ends_with(rooted, suffix)): found = 1
	free(rooted)
	return found


# 1 when path is a test source rather than a library or tool.
int share_is_test(char* path):
	if (starts_with(path, c"tests/") || contains(path, c"/tests/")): return 1
	return ends_with(path, c"_test.w") || ends_with(path, c"_fixture.w")


int share_is_compiler(char* word):
	if (starts_with(word, c"bin/wv") == 0): return 0
	int i = 6
	if (word[i] == 0): return 0
	while (word[i] != 0):
		if ((word[i] < '0') || (word[i] > '9')): return 0
		i = i + 1
	return 1


# A compiler subcommand that lists instead of compiling or checking.
int share_is_listing(char* word):
	return (strcmp(word, c"deps") == 0) || (strcmp(word, c"symbols") == 0) || (strcmp(word, c"defhash") == 0)


# If the manifest step compiles or checks a root under --safe, returns
# the root and fills deps_args with the arguments `deps` needs to list
# the same closure (target selectors and import roots). Otherwise 0.
char* share_step_root(json_value* step, list[char*] deps_args):
	if (step.type != json_type_object()): return 0
	json_value* cmd = json_object_get(step, c"cmd")
	if ((cmd == 0) || (cmd.type != json_type_array())): return 0
	if (json_object_has(step, c"expect_fail")): return 0
	int count = json_array_length(cmd)
	int at = 0
	if ((count > 0) && (strcmp(json_array_get(cmd, 0).string_value, c"env") == 0)):
		at = 1
		while ((at < count) && contains(json_array_get(cmd, at).string_value, c"=")): at = at + 1
	if ((at >= count) || (share_is_compiler(json_array_get(cmd, at).string_value) == 0)): return 0
	char* root = 0
	int safe = 0
	int i = at + 1
	while (i < count):
		char* word = json_array_get(cmd, i).string_value
		if (strcmp(word, c"--safe") == 0): safe = 1
		else if (strcmp(word, c"-o") == 0): i = i + 1
		else if ((strcmp(word, c"--import-root") == 0) && (i + 1 < count)):
			deps_args.push(word)
			deps_args.push(json_array_get(cmd, i + 1).string_value)
			i = i + 1
		else if (starts_with(word, c"--import-root=")): deps_args.push(word)
		else if (word[0] == '-'):
			# another flag: it does not change the import closure
			safe = safe
		else if (ends_with(word, c".w")):
			if (root == 0): root = word
		else if (share_is_listing(word)): return 0
		else if (strcmp(word, c"check") != 0): deps_args.push(word)
		i = i + 1
	if (safe == 0): return 0
	return root


share_file* share_file_for(share_report* r, char* path, list[char*] attested):
	if (path in r.files): return r.files[path]
	share_file* f = new share_file
	f.path = strclone(path)
	f.lines = 0
	f.unsafe_blocks = 0
	f.attested_imports = 0
	f.counted = 0
	f.target = 0
	r.files[f.path] = f
	char* text = file_read_text(path)
	if (text != 0):
		share_scan(text, f, attested)
		free(text)
	return f


# Adds one --safe closure: every file the checker does not trust.
void share_add_closure(share_report* r, list[char*] closure, list[char*] pinned, char* target):
	list[char*] attested = new list[char*]
	list[char*] candidates = new list[char*]
	for char* path in closure:
		if (share_is_pinned(pinned, path)):
			r.pinned_seen[path] = 1
			continue
		candidates.push(path)
		# A file scanned for an earlier closure keeps its counts; its
		# attested imports are read again for this one.
		if (path in r.files):
			share_file scratch
			scratch.lines = 0
			scratch.unsafe_blocks = 0
			scratch.attested_imports = 0
			char* text = file_read_text(path)
			if (text != 0):
				share_scan(text, &scratch, attested)
				free(text)
		else: share_file_for(r, path, attested)
	for char* path in candidates:
		int trusted = 0
		for char* module in attested:
			if (strcmp(module, path) == 0): trusted = 1
		if (trusted):
			r.attested_seen[path] = 1
			continue
		share_file* f = r.files[path]
		if (f.counted == 0):
			f.counted = 1
			f.target = strclone(target)
	candidates.free()
	attested.free()


# The import closure of root, one path per line, as `<compiler> <args>
# deps <root>` prints it; 0 when the compiler cannot list it.
list[char*] share_closure(char* compiler, list[char*] deps_args, char* root):
	char** argv = strv_new(deps_args.length + 3)
	strv_set(argv, 0, compiler)
	for i in range(deps_args.length): strv_set(argv, i + 1, deps_args[i])
	strv_set(argv, deps_args.length + 1, c"deps")
	strv_set(argv, deps_args.length + 2, root)
	process_result* result = process_run(compiler, argv, 0, 0, 120000)
	free(cast(void*, argv))
	if (result == 0): return 0
	if (result.status != 0):
		process_result_free(result)
		return 0
	list[char*] lines = split(result.stdout_text, '\n')
	list[char*] out = new list[char*]
	for char* line in lines:
		if (ends_with(line, c".w")): out.push(line)
	process_result_free(result)
	return out


# Walks every target of the manifest text. Returns 0 when it is not a
# manifest.
share_report* share_measure(char* manifest_text, char* runtime_source, char* compiler):
	json_value* manifest = json_parse(manifest_text)
	if ((manifest == 0) || (manifest.type != json_type_object())): return 0
	json_value* targets = json_object_get(manifest, c"targets")
	if ((targets == 0) || (targets.type != json_type_array())): return 0
	share_report* r = share_report_new()
	list[char*] pinned = share_pinned_suffixes(runtime_source)
	map[char*, int] seen = new map[char*, int]
	for t in range(json_array_length(targets)):
		json_value* target = json_array_get(targets, t)
		if (target.type != json_type_object()): continue
		json_value* name = json_object_get(target, c"name")
		json_value* steps = json_object_get(target, c"steps")
		if ((name == 0) || (steps == 0) || (steps.type != json_type_array())): continue
		int safe_steps = 0
		for s in range(json_array_length(steps)):
			list[char*] deps_args = new list[char*]
			char* root = share_step_root(json_array_get(steps, s), deps_args)
			if (root == 0):
				deps_args.free()
				continue
			safe_steps = safe_steps + 1
			char* joined = join(deps_args, c" ")
			char* key = strjoin(joined, c" ")
			char* full = strjoin(key, root)
			free(joined)
			free(key)
			if (full in seen):
				free(full)
				deps_args.free()
				continue
			seen[full] = 1
			r.roots = r.roots + 1
			list[char*] closure = share_closure(compiler, deps_args, root)
			if (closure == 0): r.unresolved.push(full)
			else: share_add_closure(r, closure, pinned, name.string_value)
			deps_args.free()
		if (safe_steps > 0): r.targets = r.targets + 1
	return r


share_totals share_total(share_report* r, int tests):
	share_totals total
	total.files = 0
	total.lines = 0
	total.unsafe_blocks = 0
	for char* path in r.files:
		share_file* f = r.files[path]
		if ((f.counted == 0) || (share_is_test(path) != tests)): continue
		total.files = total.files + 1
		total.lines = total.lines + f.lines
		total.unsafe_blocks = total.unsafe_blocks + f.unsafe_blocks
	return total


# unsafe: blocks per thousand lines with one decimal, "-" for no lines.
char* share_density(int blocks, int lines):
	if (lines == 0): return strclone(c"-")
	int tenths = (blocks * 10000 + lines / 2) / lines
	return f"{tenths / 10}.{tenths % 10}"


void share_append_row(string_builder* out, char* label, share_totals total):
	char* density = share_density(total.unsafe_blocks, total.lines)
	string_append(out, f"| {label} | {total.files} | {total.lines} | {total.unsafe_blocks} | {density} |\n")
	free(density)


# The report as Markdown: a summary table, and one row per file when
# list_files is set.
char* share_render(share_report* r, int list_files):
	string_builder* out = string_new()
	share_totals library = share_total(r, 0)
	share_totals tests = share_total(r, 1)
	share_totals all
	all.files = library.files + tests.files
	all.lines = library.lines + tests.lines
	all.unsafe_blocks = library.unsafe_blocks + tests.unsafe_blocks
	string_append(out, c"### Checked share (`--safe`)\n\n")
	string_append(out, c"| Sources | Files | Code lines | `unsafe:` blocks | Per 1000 lines |\n")
	string_append(out, c"|---|---:|---:|---:|---:|\n")
	share_append_row(out, c"Libraries and tools", library)
	share_append_row(out, c"Tests and fixtures", tests)
	share_append_row(out, c"All", all)
	string_append(out, f"\n{r.targets} build targets compile or check {r.roots} roots under `--safe`. ")
	string_append(out, c"Not counted, because the checker trusts them: ")
	string_append(out, f"{r.pinned_seen.length} audited runtime files and {r.attested_seen.length} attested modules.\n")
	if (r.unresolved.length > 0):
		string_append(out, f"\n{r.unresolved.length} roots could not be listed and are missing from the counts:\n\n")
		for char* root in r.unresolved: string_append(out, f"- `{root}`\n")
	if (list_files):
		list[char*] paths = new list[char*]
		for char* path in r.files:
			if (r.files[path].counted): paths.push(path)
		paths.sort()
		string_append(out, c"\n| File | Code lines | `unsafe:` blocks | Checked by |\n|---|---:|---:|---|\n")
		for char* path in paths:
			share_file* f = r.files[path]
			string_append(out, f"| `{path}` | {f.lines} | {f.unsafe_blocks} | `{f.target}` |\n")
		paths.free()
	return share_take(out)
